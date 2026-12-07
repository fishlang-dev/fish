import type { Declarations, SqlSchemaFile, Tables } from "./compilation.fsh";
import { checkQuery, parseSchema, type SqlType } from "./sql.fsh";
import { definedClasses, readStylesheet } from "./css.fsh";
import { stdModuleAt, textAt } from "./program.fsh";
import { rustClassOf, type RustClass } from "./rust.fsh";
import { abstractIn, cloneSignature, copyFor, inherited, inheritedId, selfTyped, shownName, isLifetime, type Body, type ClassInfo } from "./classes.fsh";
import { openParam } from "./typefns.fsh";
import { unsatisfied, type Members } from "./interfaces.fsh";
import type { Direct } from "./overloads.fsh";
import { CompileError, withFixes, type Fix } from "./diag.fsh";
import { didYouMean, suggestion } from "./suggest.fsh";
import { binaryType, SUPPORTED_OPERATORS } from "./operators.fsh";
import type { AssignOp, BinaryOp, Expr, Func, Id, Interface, MatchArm, ObjectProp, Param, PropertyName, Pattern, Span, Stmt, TypeMember, TypeNode, TypeParam } from "./parser.fsh";
import { bindings, literalOf, made, missing, objectFields, uncovered, type PatternInfo, type PatternTest, type Shape } from "./match.fsh";
import { channel, collection, fields, COUNTED_UNLOCKED, counted, interior, shareable, tagStrings } from "./resolve.fsh";
import { infer, substituted } from "./generics.fsh";
import { ASYNC_DISPOSE, DISPOSE, EMBEDDED, ITERATOR, LIVE, MAP_METHODS, SET_METHODS, TypeMap, tupleElements, type ParamRecord, type FunctionRecord, type FutureType, type ParamType, type InteriorRecord, TypeSet, SLEEP, YIELD_NOW, integerInfo, isFloat, isInteger, isNumeric, redundantBang, bare as bareOf, type Bang, range, type DynType, type HandleType, type BlockType, type SharedType, INTERIORS, type InteriorType, type InterfaceType, type Method, type Typing, TYPED_ARRAYS, isTypedName, typedSize, type TypedName, type Hole } from "./typing.fsh";
import type { DynRecord, Access, ArrayType, FixedType, MapType, GeneratorType, LiteralType, PointerType, VariantType, Bound, Integer, Numeric, UnionType, ClassType, ClosureType, Field, FunctionType, ObjectType, RefType, RegexType, Type } from "./typing.fsh";
import { reverseMapping, type EnumInfo, type EnumInstance } from "./enums.fsh";
import { EXPRESSION_FORMS, IMPORT_META_MEMBERS, unsupported } from "./unsupported.fsh";
import { isAsyncDisposeKey, isDisposeKey, isIteratorKey, keyParts, leafOf, unknownKey } from "./keys.fsh";
import { compile as compileRegex, parsePattern, RegexSyntaxError } from "./regex.fsh";
import { BUFFER_ENCODINGS, BUFFER_READS, BUFFER_REFUSED, BUFFER_STATICS, BUFFER_WRITES, JSON_VALUE_NAME, STD_BASE } from "./std.fsh";
import { parseArgsArgs, typedParseArgs, writtenFields } from "./parseargs.fsh";
import { parseExpression } from "./parser.fsh";
import { inferredRef } from "./ownership.fsh";
import { holesOf, quoted, type Category } from "./quote.fsh";
import { holdsNull } from "./defaults.fsh";
import { bodyOf, type Arenas, type BodyId, type ClassId, type InstanceId, type LocalId } from "./arenas.fsh";
import type { Instance, Local } from "./check.fsh";
import { isEmpty, literalValue, typeofTest, type Facts, type Guard } from "./narrow.fsh";
import { bothSides, comparable, holdsArgument, objectsMeet, instanceofCheck, intoMember, intoUnion, keyCheck, applyShape, literalShape, typeofComparison, unionComparison, unionField, type Union } from "./unions.fsh";
import { forEachChild, nextId, NodeMap, NodeSet, reborrowNode, renumberExpr, respanExpr, Rewrites, someNode, walk, walkWhile, type AnyNode, type Ids, type SiteTable } from "./nodes.fsh";
import { cloneExpr, cloneJsName, cloneObjectProp, cloneParam, clonePattern, cloneStmt, cloneTypeMember, cloneTypeNode, cloneTypeParam, idOfExpr, idOfObjectProp, rebuiltExpr, withIdExpr } from "./rebuild.fsh";
import { SIMD_MASKS, SIMD_TYPES, simdTypeNamed, typedNamed, refinementHolds, refinementWants, type BrandType } from "./typing.fsh";

// Expression checking inside one function body: every value gets a type, every name its
// binding, and every value meeting a narrower declared type its coercion.

type Call = Extract<Expr, { kind: "call" }>;
type Elements = Extract<Expr, { kind: "array" }>["elements"];

const I64_MAX = (1n << 63n) - 1n;
// The methods of std's Router that add a route for one path and one handler.
const ROUTE_METHODS = ["get", "post", "put", "patch", "delete", "all"];
// What a route's handler says beyond a plain one: how many parameters it takes, the type it reads
// the request's body as, what it gives when that isn't a Response, each as the handler wrote it
// when it is an arrow, whether its call is awaited, and whether it says it throws.
type RouteHandler = { params: usize; body?: TypeNode; reads?: Type; answer?: TypeNode; gives?: Type; awaits: boolean; throws: boolean };
// Stands in for an argument's mismatch message until an error needs the real one.
const ARGUMENT_MISMATCH = "\u0000argument mismatch\u0000";
// What `coerceAs` passes for the message it makes only when the value doesn't fit: this, then the
// renames `coerceNow` made of the message's start, each "\u0001<from>\u0002<to>", then "\u0000".
const MISMATCH = "\u0000mismatch";

// `String.raw`'s text: the parts as written, each value between two, as a template; a literal
// value is folded into the text, so a template of literals is a constant.
function rawTemplate(parts: Ref<string[]>, values: Ref<Expr[]>, at: Span): Expr {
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
  return { id: 0, kind: "template", quasis, raw, exprs, start: at.start, end: at.end };
}

// The text of a literal as a template would splice it in.
function literalText(x: Ref<Expr>): string | undefined {
  if (x.kind === "string") return x.value;
  if (x.kind === "bool") return String(x.value);
  if (x.kind === "int" && x.value <= I64_MAX) return x.value.toString();
  if (x.kind === "template" && x.exprs.length === 0) return x.quasis[0];
  return undefined;
}

const isConstAssertion = (e: Expr) => e.kind === "as" && e.type.kind === "ref" && e.type.name === "const" && e.type.args.length === 0;

// The operators an expression of only literals may use and still take its type from context.
const LITERAL_OPERATORS = new Set<string>(["+", "-", "*", "/", "%", "**", "&", "|", "^", "<<", ">>", ">>>"]);
const BITWISE_OPERATORS = new Set<string>(["&", "|", "^", "<<", ">>", ">>>"]);

// The console methods that print their arguments as `console.log` does, and those writing to stdout.
const CONSOLE_PRINTS = new Set(["log", "error", "warn", "debug", "info", "group", "assert", "trace"]);
const CONSOLE_STDOUT = new Set(["log", "debug", "info", "group"]);
// The console methods taking a label, or nothing: what they print the runtime writes.
const CONSOLE_LABELS = new Set(["time", "timeEnd", "count", "groupEnd"]);

export function isPrint(callee: Ref<Expr>): boolean {
  if (callee.kind === "ident") return callee.name === "print";
  return callee.kind === "member" && CONSOLE_PRINTS.has(callee.name) && callee.object.kind === "ident" && callee.object.name === "console";
}

// Where a print writes: stdout, or stderr for `console.error`, `warn`, `assert` and `trace`.
export const printStream = (callee: Ref<Expr>): 1 | 2 => (callee.kind === "member" && !CONSOLE_STDOUT.has(callee.name) ? 2 : 1);

// The name a place is read through: `a` for `a`, `a.b` and `a[i]`, and `this` for `this.x`.
function placeRoot(x: Ref<Expr>): string | undefined {
  if (x.kind === "ident") return x.name;
  if (x.kind === "this") return "this";
  if (x.kind === "member" || x.kind === "index") return placeRoot(x.object);
  return undefined;
}

// The type names of a generic function's scope with those a call binds, the call's winning.
function joinedScope(scope: Ref<Map<string, Type>>, bindings: Ref<Map<string, Type>>): Map<string, Type> {
  let out = new Map<string, Type>();
  for (const [k, v] of scope) out.set(k, v);
  for (const [k, v] of bindings) out.set(k, v);
  return out;
}

// Whether a place is a name or `this`, or fields read from one without `?.`.
function namedPlace(x: Ref<Expr>): boolean {
  if (x.kind === "member" && !x.optional) return namedPlace(x.object);
  return x.kind === "this" || x.kind === "ident";
}

// The method `signal.onabort = f` is checked and compiled as, a name no program can write.
export const ONABORT = "set onabort";

// How many arguments a std block's method takes, before any AbortSignal, when it has the method;
// some are the std's own, which only its code calls.
function blockArity(which: string, name: string, std: boolean): usize | undefined {
  if (which === "Semaphore") return name === "acquire" || name === "available" || name === "tryAcquire" ? 0 : name === "acquireMany" || name === "addPermits" ? 1 : undefined;
  if (which === "Channel") return name === "send" || name === "trySend" || (name === "settle" && std) ? 1 : name === "receive" || name === "tryReceive" || name === "close" ? 0 : undefined;
  if (which === "AbortController") return name === "abort" ? 0 : undefined;
  if (which === "AbortSignal") return name === "throwIfAborted" ? 0 : undefined;
  if (which === "TaskGroup") return name === "spawn" ? 1 : undefined;
  if (which === "TcpListener" || which === "UnixListener") return name === "accept" ? 0 : (name === "listenTls" || name === "reloadTls") && std ? 2 : undefined;
  if (which === "TcpStream" || which === "UnixStream") return name === "read" || name === "write" ? 1 : name === "startTls" && std ? 3 : (name === "protocol" || name === "tlsSession") && std ? 0 : undefined;
  return undefined;
}

// An Atomic's read-modify-write methods besides 'exchange', each giving the value it held before.
const ATOMIC_UPDATES = new Set(["add", "sub", "max", "min", "and", "or", "xor"]);

// A UdpSocket's socket options, in the order fsh_rt_udp_option numbers them.
const TRIES = ["tryAcquire", "trySend", "tryReceive", "tryLock"];
export const UDP_OPTIONS = ["setBroadcast", "setMulticastTtl", "setMulticastLoop", "joinMulticast", "leaveMulticast"];
// A TcpStream's socket options, in the order fsh_rt_tcp_option numbers them.
export const TCP_OPTIONS = ["setNoDelay", "setKeepAlive", "setReadTimeout", "setWriteTimeout"];

// Whether a type holds an Atomic, a Lock, a Semaphore or a JoinHandle, whose state a copy splits.
function holdsPinned(typing: Ref<Typing>, t: Type): boolean {
  return typing.holdsPart(t, (u) => {
    if (typeof u === "string") return false;
    const r = typing.rec(u);
    return (r.kind === "interior" && r.which !== "Cell") || (r.kind === "block" && (r.which === "Semaphore" || r.which === "Permit")) || r.kind === "handle";
  });
}

// What expression checking needs from the program and the function it is in.
// What a body's check knows of it as a whole, which its expressions read and change.
export class ContextState {
  // Whether this is a closure owning what it captures: async, or `move`.
  owning: boolean = false;
  self: Body["self"] = undefined;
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
  // Whether the body is a closure written inside `unsafe`.
  unsafe: boolean = false;
}

export interface Context {
  // Infers type arguments from a written type and the argument it meets, as generics' infer does.
  /** @throws {CompileError} */
  inferArgs(this: Mut<this>, node: Ref<TypeNode>, arg: Type, names: Ref<Set<string>>, bindings: Mut<Map<string, Type>>, at: Ref<Span>): void;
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
  locals(this: Mut<this>): Mut<NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>>;
  coercions(this: Mut<this>): Mut<SiteTable<Type>>;
  calls(this: Mut<this>): Mut<SiteTable<InstanceId>>;
  setters(this: Mut<this>): Mut<NodeMap<Expr, InstanceId>>;
  byName(): Ref<Map<string, BodyId>>;
  classes(): Ref<Map<string, ClassId>>;
  enums(): Ref<Map<string, EnumInfo>>;
  // A C-like enum's member, and its members' names, read once the enum is settled.
  /** @throws {CompileError} */
  enumMember(this: Mut<this>, name: string, member: string): LiteralType | undefined;
  /** @throws {CompileError} */
  enumMemberNames(this: Mut<this>, name: string): string[];
  // A data-carrying enum made with these type arguments.
  /** @throws {CompileError} */
  enumInstance(this: Mut<this>, name: string, args: Type[], at: Ref<Span>): EnumInstance;
  /** @throws {CompileError} */
  construct(this: Mut<this>, name: string, typeArgs: Ref<TypeNode[]>, argTypes: Type[], at: Ref<Span>): ClassId | undefined;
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
  // What a call returns as the calling body sees it: in terms of the calling instance's own
  // type parameters, where it passed them.
  /** @throws {CompileError} */
  resultOf(this: Mut<this>, instance: InstanceId, at: Ref<Span & { id: usize }>): Type;
  // What a call's returned reference borrows from, and the record of it for each call.
  /** @throws {CompileError} */
  sourcesOf(this: Mut<this>, instance: InstanceId, args: Ref<Expr[]>, receiver: Ref<Expr> | undefined, at: Ref<Span>, lent: Ref<boolean[]>): Expr[];
  borrowsFrom(this: Mut<this>): Mut<NodeMap<Expr, Expr[]>>;
  /** @throws {CompileError} */
  classOf(this: Mut<this>, t: ClassType): ClassId;
  /** @throws {CompileError} */
  instanceOf(this: Mut<this>, f: BodyId, bindings: Map<string, Type> | undefined): InstanceId;
  /** @throws {CompileError} */
  instantiate(this: Mut<this>, f: BodyId, typeArgs: Ref<TypeNode[]>, args: Ref<Expr[]>, argTypes: Type[], at: Ref<Span & Id>): InstanceId;
  /** @throws {CompileError} */
  paramTypes(this: Mut<this>, instance: InstanceId): Type[];
  // The binding a name refers to; `at`, the use, is where a closure first captures it.
  lookup(this: Mut<this>, name: string, at: Ref<Expr | ObjectProp> | undefined): LocalId | undefined;
  // The binding a name refers to, without capturing it, and this body's binding for a variable
  // of a body around it, captured if need be.
  peek(name: string): LocalId | undefined;
  reach(this: Mut<this>, l: LocalId, at: Ref<Expr | ObjectProp> | undefined): LocalId;
  // The names a use at `at` reaches, its bindings in scope then top-level values, for suggesting one.
  names(this: Mut<this>, at: usize): string[];
  // The names of the classes, generic ones included, a use at `at` reaches.
  classNames(at: usize): string[];
  // Records the bindings a call of a nested function builds its environment from.
  envOf(this: Mut<this>, e: Ref<Expr>, of: InstanceId, env: LocalId[]): void;
  dynOf(this: Mut<this>, e: Ref<Expr>, table: DynTable): void;
  // Whether a binding is the one a sync nested function's declaration makes.
  nestedLocal(l: LocalId): boolean;
  // Notes a closure's use of `this`, which it captures.
  noteThis(this: Mut<this>, e: Ref<Expr>): void;
  // A nested function calling itself by name, typed by its own signature.
  /** @throws {CompileError} */
  selfCall(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } | undefined;
  // Whether this `this` may be used: a constructor's can't until every field is assigned.
  thisReady(this: Mut<this>, e: Ref<Expr>): boolean;
  // Narrowing: what a condition proves, checking under what was proven, and a variable's
  // type where something narrowed it.
  /** @throws {CompileError} */
  proves(this: Mut<this>, e: Ref<Expr>): Guard;
  // Checks under facts proven, until `forgetFacts` is called.
  assumeFacts(this: Mut<this>, proven: Facts): void;
  forgetFacts(this: Mut<this>): void;
  // Runs a match arm in a scope of its own, holding the names its pattern binds.
  enterArm(this: Mut<this>): void;
  leaveArm(this: Mut<this>): void;
  // Checks a match arm's block, whose `return`s give the arm its value: each value and its type.
  /** @throws {CompileError} */
  block(this: Mut<this>, arm: Ref<Extract<Stmt, { kind: "block" }>>, wanted: boolean): [Expr, Type][];
  // What each match pattern tests, for codegen.
  patterns(this: Mut<this>): Mut<NodeMap<Pattern, PatternInfo>>;
  copiesOut(this: Mut<this>): Mut<NodeSet<Expr>>;
  // Declares a name a pattern binds, read-only, in the arm's scope.
  /** @throws {CompileError} */
  bind(this: Mut<this>, name: string, type: Type, node: Ref<Expr>): LocalId;
  narrowed(this: Mut<this>, l: LocalId): Type | undefined;
  forget(this: Mut<this>, l: LocalId, at: Ref<Span>): void;
  /** @throws {CompileError} */
  lendsWhole(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // Notes a read of a variable as narrowed.
  narrowRead(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // A field's type where a check narrowed its path, noting the read; and a change at a path
  // inside a binding or `this`, which forgets what was known below it.
  narrowedField(this: Mut<this>, e: Ref<Expr>): Type | undefined;
  // Whether a check proved an interface's optional method there on a value.
  present(this: Mut<this>, object: Ref<Expr>, name: string): boolean;
  /** @throws {CompileError} */
  changesPath(this: Mut<this>, root: LocalId | "this", path: string, action: string, at: Ref<Expr>): void;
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
  // Checks the body as written first, when this is an instance of a generic one, so what that
  // check decides holds for every instance.
  /** @throws {CompileError} */
  asWritten(this: Mut<this>): void;
  // Whether a binding stands for a variable a closure captures, and whether this is a closure;
  // and a change to a capture, `this` when undefined, which makes it mutable.
  captured(l: LocalId): boolean;
  /** @throws {CompileError} */
  yielding(this: Mut<this>, e: Ref<Extract<Expr, { kind: "yield" }>>): Type;
  /** @throws {CompileError} */
  changesCapture(this: Mut<this>, l: LocalId | undefined, path: string, action: string, target: Ref<Expr>, throughMut: boolean): void;
  // Records a whole write through a narrowed mutable reference that may change its member.
  /** @throws {CompileError} */
  rewritten(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // How deeply nested the scope declaring a binding is.
  depthOf(l: LocalId): usize;
  // A written type, as this body sees it.
  /** @throws {CompileError} */
  resolveType(this: Mut<this>, t: Ref<TypeNode>): Type;
  // An arrow function's type, its body checked; and the instance a closure type runs.
  // A closure written inside `unsafe` is checked inside it too.
  /** @throws {CompileError} */
  closure(this: Mut<this>, e: Ref<Extract<Expr, { kind: "arrow" }>>, expected: FunctionType | undefined, unsafe: boolean | undefined, owning: boolean | undefined): ClosureType;
  // Makes a generic arrow written as a value a generic function of its own, the arrow its name.
  /** @throws {CompileError} */
  liftArrow(this: Mut<this>, e: Ref<Extract<Expr, { kind: "arrow" }>>): Expr;
  // A type node resolved with type parameters bound, as a generic function type's for a call.
  /** @throws {CompileError} */
  resolveWith(this: Mut<this>, t: Ref<TypeNode>, scope: Map<string, Type>): Type;
  closureBody(this: Mut<this>, t: ClosureType): InstanceId;
  // The bounds of a body's implicit type parameters, by parameter index.
  /** @throws {CompileError} */
  implicitOf(this: Mut<this>, f: BodyId): Map<usize, Bound>;
  // The type an arrow argument of a generic body is checked against, once the others are known.
  /** @throws {CompileError} */
  callbackType(this: Mut<this>, f: BodyId, typeArgs: Ref<TypeNode[]>, argTypes: (Type | undefined)[], i: usize, at: Ref<Span>): FunctionType | undefined;
  // Rejects a constructor call lending a value mutably as a type parameter that would let its
  // read-only fields be written.
  /** @throws {CompileError} */
  constructs(this: Mut<this>, f: BodyId, args: Ref<Expr[]>, argTypes: Type[]): void;
  // Whether a variable whose type is still open takes `to`, for a use needing it.
  infer(this: Mut<this>, e: Ref<Expr>, to: Type): boolean;
}

// The ways several Promises are awaited at once.
type Combiner = "all" | "race" | "allSettled" | "any";
const COMBINERS: string[] = ["all", "race", "allSettled", "any"];
// The timer globals, Node's and the browser's.
const TIMER_CALLS = new Set(["setTimeout", "setInterval", "clearTimeout", "clearInterval"]);

// What a literal format does with the arguments after it, as the runtime's routine reads it:
// the specifier each one it takes is given to, and where those left, appended, start.
export function formatPlan(format: string, count: usize): { specs: string[]; rest: usize } {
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
// What each explicit panic says before its message.
const PANICS: Record<string, string> = { panic: "", todo: "not yet implemented", unreachable: "internal error: entered unreachable code" };
const REGEX_METHODS = new Set(["replace", "replaceAll", "split", "match", "matchAll", "search"]);

// What a string method given a regex gives, from the regex: one whose captures aren't known may
// have one that takes no part. Each instance of a generic body works it out from its own regex.
export function regexStringType(typing: Mut<Typing>, name: string, rx: RegexType, unknown: boolean): Type {
  if (name === "search") return "i64";
  if (name === "match") {
    const each: Type = typing.rec(rx).flags.includes("g") ? typing.arrayType("string") : typing.matchType(rx);
    return typing.unionType([each, "null"]);
  }
  if (name === "matchAll") {
    const each = typing.matchType(rx);
    return typing.arrayType(each);
  }
  if (name === "split") {
    const each: Type = typing.rec(rx).captures.some((c) => c.optional) || unknown ? typing.unionType(["string", "null"]) : "string";
    return typing.arrayType(each);
  }
  return "string";
}
// A regex's flag properties, by the flag each reads.
export const REGEX_FLAGS: Record<string, string> = { hasIndices: "d", global: "g", ignoreCase: "i", multiline: "m", dotAll: "s", unicode: "u", unicodeSets: "v", sticky: "y" };
// The integer methods named for how they overflow, as Rust's are: `checkedAdd`, `wrappingShl`,
// `saturatingPow`, `overflowingMul` and the rest, by family then operation.
const INTEGER_METHODS: Record<string, string[]> = {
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
    return INTEGER_METHODS[family]!.includes(operation) ? [family, operation] : undefined;
  }
  return undefined;
}
// `Math`'s functions on f64, by how many numbers each takes.
export const MATH_FLOAT: Record<string, usize> = {
  floor: 1, ceil: 1, round: 1, trunc: 1, sqrt: 1, cbrt: 1, exp: 1, expm1: 1, log: 1, log1p: 1, log2: 1, log10: 1,
  sin: 1, cos: 1, tan: 1, asin: 1, acos: 1, atan: 1, sinh: 1, cosh: 1, tanh: 1, asinh: 1, acosh: 1, atanh: 1,
  pow: 2, atan2: 2, hypot: 2,
};
// Number's constants, as the literals they stand for: the safe integers adapt to the integer
// type around them as a written literal does, and the rest are f64.
const NUMBER_CONSTANTS = ["MAX_SAFE_INTEGER", "MIN_SAFE_INTEGER", "EPSILON", "MAX_VALUE", "MIN_VALUE", "POSITIVE_INFINITY", "NEGATIVE_INFINITY", "NaN"];
function numberConstant(name: string, id: usize, at: Ref<Span>): Expr | undefined {
  const { start, end } = at;
  if (name === "MAX_SAFE_INTEGER") return { id, kind: "int", value: 9007199254740991n, start, end };
  if (name === "MIN_SAFE_INTEGER") return { id, kind: "int", value: -9007199254740991n, start, end };
  if (name === "EPSILON") return { id, kind: "float", value: 2.220446049250313e-16, start, end };
  if (name === "MAX_VALUE") return { id, kind: "float", value: 1.7976931348623157e308, start, end };
  if (name === "MIN_VALUE") return { id, kind: "float", value: 5e-324, start, end };
  if (name === "POSITIVE_INFINITY") return { id, kind: "float", value: 1 / 0, start, end };
  if (name === "NEGATIVE_INFINITY") return { id, kind: "float", value: -1 / 0, start, end };
  if (name === "NaN") return { id, kind: "float", value: 0 / 0, start, end };
  return undefined;
}
// The sized integer type a name is, if it is one.
export function integerNamed(name: string): Integer | undefined {
  switch (name) {
    case "i8": return "i8";
    case "i16": return "i16";
    case "i32": return "i32";
    case "i64": return "i64";
    case "i128": return "i128";
    case "isize": return "isize";
    case "u8": return "u8";
    case "u16": return "u16";
    case "u32": return "u32";
    case "u64": return "u64";
    case "u128": return "u128";
    case "usize": return "usize";
  }
  return undefined;
}

// Number's predicates, each the prelude helper it calls.
const NUMBER_PREDICATES: Record<string, string> = { isNaN: "number is nan", isFinite: "number is finite", isInteger: "number is integer", isSafeInteger: "number is safe integer" };
export const MATH_CONSTANTS: Record<string, f64> = {
  PI: 3.141592653589793, E: 2.718281828459045, LN2: 0.6931471805599453, LN10: 2.302585092994046, LOG2E: 1.4426950408889634, LOG10E: 0.4342944819032518, SQRT2: 1.4142135623730951, SQRT1_2: 0.7071067811865476,
};


// How a rest tuple's element or its array reads in a message, as written: `t[2]` and `t[1...]`,
// the tuple read printed before `restSuffix`. Callers test `e` with the same two conditions,
// `t.rest[0]` reading its base `t` from `e.object.object` and `t.rest` from `e.object`.
export function restSuffix(restStarts: Ref<Tables["restStarts"]>, e: Ref<Expr>): string {
  if (e.kind === "index" && e.index.kind === "int") return `[${BigInt(restStarts.get(e.object)!) + e.index.value}]`;
  return `[${restStarts.get(e)!}...]`;
}

// What a type's Dyn runs: each method's instance, each field's getter and setter (none for a
// field), and what '.clone()' runs: the class's own `clone`, the compiler's copy, or nothing when
// the type can't be cloned.
export type DynTable = { methods: (InstanceId | undefined)[]; fields: (InstanceId | undefined)[]; clone: InstanceId | "copy" | undefined; setters?: (InstanceId | undefined)[] };

// A class's static property, `C.x`: a `static readonly` field, the const `C.x`, or a static
// accessor, the static methods `get x` and `set x`. Reads and writes of one are rewritten in
// place into a read of that const or a call of those methods, forms the rest of the compiler knows.
type Static = { declaring: ClassId; field?: Access; getter?: BodyId; setter?: BodyId };

// What checking a body's expressions keeps between uses of its expression checker.
// Whether a parameter is written as an optional function, `f?: () => void` or `f: (() => void) | undefined`.
function optionalFunction(p: Ref<Param>): boolean {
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
  // The assignment an expression statement is, whose value nothing uses.
  statementAssign: usize | undefined = undefined;
  // The `matches` test an `if` is checking as its condition, whose names its consequent binds.
  bindingTest: usize | undefined = undefined;
  // Objects of index expressions already checked, which their next read takes as checked.
  once = new Set<usize>();
  // A typed array's `subarray` calls, each by the place it copies, which a write can't reach.
  subarrays = new NodeMap<Expr, string>();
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

export class Expressions<C extends Context> implements Union<C> {
  ctx: Mut<C>;

  constructor(ctx: Mut<C>) {
    this.ctx = ctx;
  }
  private recOf<T extends Type>(t: T | undefined) {
    return t === undefined || typeof t === "string" ? undefined : this.ctx.typing().rec(t as Exclude<T, string>);
  }
  private kindOf(t: Type | undefined) {
    return this.ctx.typing().kindOf(t);
  }
  private isRefType(t: Type): t is RefType {
    return this.kindOf(t) === "ref";
  }
  private isArray(t: Type): t is ArrayType {
    return this.kindOf(t) === "array";
  }
  // Whether a value holds an array of references, growable or fixed.
  private holdsRefArray(t: Type): boolean {
    return this.ctx.typing().holdsPart(t, (u) => (this.isArray(u) && this.ctx.typing().holdsRef(this.ctx.typing().rec(u).element)) || (this.isFixed(u) && this.ctx.typing().holdsRef(this.ctx.typing().rec(u).element)), true);
  }
  private isFixed(t: Type): t is FixedType {
    return this.kindOf(t) === "fixed";
  }
  private printable(t: Type): boolean {
    const r = this.recOf(t);
    return r === undefined || r.kind === "literal" || r.kind === "pattern" || (r.kind === "union" && r.members.every((m) => this.printable(m)));
  }
  // The function type a type parameter is bounded by, if it is.
  private boundFunction(t: Type) {
    const r = this.recOf(t);
    const bound = r?.kind === "param" ? r.bound : undefined;
    return this.kindOf(bound) === "function" ? (bound as FunctionType) : undefined;
  }
  // A type parameter no instance has given a type yet, as a generic body's definition holds.
  private placeholder(t: Type) {
    const r = this.recOf(t);
    return r?.kind === "param" && r.concrete === undefined;
  }
  private isCallable(this: Mut<this>, t: Type) {
    const r = this.recOf(t);
    return r?.kind === "dyn" && this.ctx.typing().callableOf.has(r.of);
  }
  // Whether a value holds a future, which an array element or a sort's order can't be.
  private holdsFuture(this: Mut<this>, t: Type): boolean {
    return typeof t !== "string" && (this.ctx.typing().kindOf(t) === "future" || this.ctx.typing().promiseElement(t) !== undefined);
  }
  private localAt(this: Mut<this>, n: Expr | Stmt | Param | ObjectProp) {
    const arg551_1 = this.ctx.held().locals.get(n);
    return this.ctx.view().arenas.localOf(arg551_1);
  }
  // An expression as checking has it so far, its redundant `!`s taken off.
  private bare(this: Mut<this>, e: Ref<Expr>): Expr {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return this.bareOwned(now !== undefined ? now : cloneExpr(e));
  }
  private bareOwned(this: Mut<this>, now: Expr): Expr {
    const id = now.id;
    const off = bareOf(now);
    return off.id === id ? off : this.bare(off);
  }
  // An expression's value checked under what a condition proved: its value, or as an operand.
  /** @throws {CompileError} */
  private valueAssuming(this: Mut<this>, proven: Facts, e: Ref<Expr>, operand: boolean): Type {
    this.ctx.assumeFacts(proven);
    try {
      return operand ? this.operand(e) : this.value(e);
    } finally {
      this.ctx.forgetFacts();
    }
  }
  // What a value is, through a reference to it, lowered.
  private heldBy(this: Mut<this>, t: Type | undefined): Type | undefined {
    if (t === undefined) return undefined;
    const to = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    return this.ctx.tables().typing.lower(to);
  }
  // The body a class or a base it embeds declares under `name` in one of its tables.
  private inheritedIn(this: Mut<this>, id: ClassId, table: "methods" | "statics" | "getters" | "setters", name: string): Ref<Body> | undefined {
    const tb = this.ctx.tables();
    return inherited(tb.arenas, tb.arenas.classOf(id), table, name);
  }
  // The body a class or a base it embeds declares under `name` in one of its tables.
  /** @throws {CompileError} */
  private inheritedOf(this: Mut<this>, t: ClassType, table: "methods" | "statics" | "getters" | "setters", name: string): Ref<Body> | undefined {
    const id = this.ctx.classOf(t);
    return this.inheritedIn(id, table, name);
  }
  private inst(this: Mut<this>, id: InstanceId): Ref<Instance> {
    return this.ctx.view().arenas.instanceOf(id);
  }
  // Which of a call's arguments each lends to it.
  private lent(this: Mut<this>, args: Ref<Expr[]>): boolean[] {
    let out: boolean[] = [];
    for (const a of args) out.push(this.lends(a));
    return out;
  }
  // The generic function a local stands for, when it is one lifted from a body.
  private localGeneric(this: Mut<this>, name: string): Ref<Body> | undefined {
    const local = this.ctx.lookup(name, undefined);
    if (local === undefined) return undefined;
    const generic = this.lc(local).generic;
    return generic === undefined ? undefined : this.ctx.view().arenas.bodyOf(generic);
  }
  private lc(this: Mut<this>, id: LocalId): Ref<Local> {
    return this.ctx.view().arenas.localOf(id);
  }
  // A class's record, made first if it hasn't been.
  /** @throws {CompileError} */
  private cls(this: Mut<this>, t: ClassType): Ref<ClassInfo> {
    const id = this.ctx.classOf(t);
    return this.ctx.view().arenas.classOf(id);
  }
  private className(this: Mut<this>, id: ClassId): string {
    const tb = this.ctx.tables();
    return tb.typing.rec(tb.arenas.classOf(id).type).name;
  }
  private bodyNamed(this: Mut<this>, name: string) {
    return this.ctx.view().arenas.bodyOf(this.ctx.byName().get(name));
  }

  // Refuses an operation outside \`unsafe\`.
  /** @throws {CompileError} */
  private needsUnsafe(what: string, at: Ref<Span>, why = "the compiler can't check what a raw pointer points to") {
    if (this.ctx.exprsState.unsafeDepth === 0) throw new CompileError("E1001", `${what} can only happen inside 'unsafe { }': ${why}, so you vouch for it there`, at.start, at.end);
  }

  // Literals too large for an i64 that nothing gave a wider type.
  /** @throws {CompileError} */
  finish(this: Mut<this>) {
    for (const [power, exponent] of [...this.ctx.exprsState.powers]) {
      if (isInteger(this.ctx.held().types.get(power)!)) throw new CompileError("E0110", "the exponent of '**' on an integer is a 'u32', which can't hold this; write the power as a float, like '2.0 ** -1'", exponent.start, exponent.end);
    }
    for (const e of [...this.ctx.exprsState.oversized]) {
      if (this.ctx.held().types.get(e) === "i64" && !this.ctx.exprsState.fitted.has(e.id)) throw new CompileError("E0110", "integer literal does not fit in i64", e.start, e.end);
    }
  }

  // An expression of only number literals and operators takes the number type it meets where
  // it is written, as `1` does in `let a: u8 = 1` or `a + 1`.
  // A float literal only becomes a float type.
  /** @throws {CompileError} */
  adapt(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.adaptNow(now, to) : this.adaptNow(given, to);
  }
  /** @throws {CompileError} */
  private adaptNow(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    // A loose brand takes its base's literals, which fit it.
    const brand = this.recOf(to);
    if (brand?.kind === "brand" && brand.loose === true) to = brand.base;
    if (!isNumeric(to)) return false;
    if (e.kind === "unsafe" || e.kind === "comptime") {
      if (!this.adapt(e.expr, to)) return false;
      this.ctx.types().set(e, to);
      return true;
    }
    // A `?:` or match whose every branch is a number literal gives the number type it meets.
    if (e.kind === "conditional") {
      const floats = isFloat(to);
      const then = this.ctx.held().types.has(e.then);
      const otherwise = this.ctx.held().types.has(e.else);
      if ((then && !this.literalOnly(e.then, floats)) || (otherwise && !this.literalOnly(e.else, floats))) return false;
      if (then) this.retype(e.then, to, false);
      if (otherwise) this.retype(e.else, to, false);
      this.ctx.types().set(e, to);
      return true;
    }
    if (e.kind === "match") {
      const floats = isFloat(to);
      for (const a of e.arms) if (!this.literalArm(a, floats)) return false;
      for (const a of e.arms) this.retypeArm(a, to);
      this.ctx.types().set(e, to);
      return true;
    }
    if (!this.literalOnly(e, isFloat(to))) return this.ctx.infer(e, to);
    this.retype(e, to, false);
    return true;
  }

  literalOnly(this: Mut<this>, given: Ref<Expr>, floats: boolean): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.literalOnlyNow(now, floats) : this.literalOnlyNow(given, floats);
  }
  private literalOnlyNow(this: Mut<this>, e: Ref<Expr>, floats: boolean): boolean {
    if (e.kind === "unsafe" || e.kind === "comptime") return this.literalOnly(e.expr, floats);
    if (e.kind === "int" || (e.kind === "float" && floats)) return true;
    if (e.kind === "unary") return (e.op === "-" || (e.op === "~" && !floats)) && this.literalOnly(e.operand, floats);
    return e.kind === "binary" && LITERAL_OPERATORS.has(e.op) && (!floats || !BITWISE_OPERATORS.has(e.op)) && this.literalOnly(e.left, floats) && this.literalOnly(e.right, floats);
  }

  // A match arm's body as `adapt` reads it: a block is never only literals.
  private literalArm(this: Mut<this>, arm: Ref<MatchArm>, floats: boolean): boolean {
    return arm.body.kind !== "block" && this.literalOnly(arm.body, floats);
  }
  /** @throws {CompileError} */
  private retypeArm(this: Mut<this>, arm: Ref<MatchArm>, to: Numeric): void {
    if (arm.body.kind !== "block") this.retype(arm.body, to, false);
  }

  /** @throws {CompileError} */
  private retype(this: Mut<this>, given: Ref<Expr>, to: Numeric, negated: boolean): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.retypeNow(now, to, negated);
    else this.retypeNow(given, to, negated);
  }
  /** @throws {CompileError} */
  private retypeNow(this: Mut<this>, e: Ref<Expr>, to: Numeric, negated: boolean): void {
    this.ctx.types().set(e, to);
    if (e.kind === "unary") {
      if (e.op === "-" && isInteger(to) && !integerInfo(to).signed) {
        throw new CompileError("E0110", `'${this.ctx.typing().show(to)}' is unsigned, so it can't be negative; use a signed type like 'i64'`, e.start, e.end);
      }
      this.retype(e.operand, to, e.op === "-" && !negated);
      return;
    }
    if (e.kind === "binary") {
      this.retype(e.left, to, false);
      // An integer's exponent stays a `u32`.
      this.retype(e.right, e.op === "**" && isInteger(to) ? "u32" : to, false);
      return;
    }
    if (e.kind !== "int" || !isInteger(to)) return;
    const [min, max] = range(to);
    const value = negated ? -e.value : e.value;
    if (value < min || value > max) {
      throw new CompileError("E0110", `'${negated ? "-" : ""}${e.value}' doesn't fit in '${this.ctx.typing().show(to)}', which holds ${min} to ${max}`, e.start, e.end);
    }
    this.ctx.exprsState.fitted.add(e.id);
  }

  // What a closure or a generic enum's member is expected to be, from where it goes, since
  // neither can always tell its own type: a closure its parameters', an enum its type arguments.
  /** @throws {CompileError} */
  expect(this: Mut<this>, given: Ref<Expr>, t: Type): void {
    // Callers pass what a parameter list has, which may run out.
    if ((t as Type | undefined) === undefined) return;
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.expectKeyed(now, t);
    else this.expectKeyed(given, t);
  }

  // An object literal's computed keys are known first, but a dictionary's are read as it runs.
  /** @throws {CompileError} */
  private expectKeyed(this: Mut<this>, e: Ref<Expr>, t: Type): void {
    if (e.kind === "object" && this.computesKeys(e) && this.literalDict(t) === undefined) {
      const keyed = this.keyed(e);
      this.expectNow(keyed, t);
    } else this.expectNow(e, t);
  }

  /** @throws {CompileError} */
  private expectNow(this: Mut<this>, e: Ref<Expr>, given: Type): void {
    let t = this.ctx.tables().typing.unfolded(given);
    // A literal lent to a reference is a temporary of the type it refers to.
    if ((e.kind === "object" || e.kind === "array") && this.isRefType(t)) {
      const to = this.ctx.typing().rec(t).to;
      t = this.ctx.tables().typing.unfolded(to);
    }
    if (e.kind === "object") {
      const dict = this.literalDict(t);
      if (dict !== undefined) {
        this.dictLiteral(e, dict);
        return;
      }
    }
    // A generic function value meeting a function type that isn't generic is the one instance
    // that type gives it: an arrow calling it, its parameters typed from there.
    const r = this.recOf(t);
    let instance = r?.kind === "function" && r.generic === undefined;
    if (r?.kind === "dyn" && this.isCallable(t)) {
      const callable = this.recOf(this.ctx.typing().callableOf.get(r.of));
      instance = callable === undefined || callable.generic === undefined;
    }
    const made = instance ? this.instanceArrow(e) : undefined;
    if (made !== undefined) this.expectMade(made, t);
    else this.expectMade(e, t);
  }

  /** @throws {CompileError} */
  private expectMade(this: Mut<this>, e: Ref<Expr>, given: Type): void {
    let t = given;
    const r = this.recOf(t);
    if (e.kind === "arrow" && r?.kind === "function") this.ctx.exprsState.expecting.setId(e.id, t as FunctionType);
    // An object literal meeting a JS shape, or an Option of one, takes the types of its fields.
    if (e.kind === "object") {
      let shapes: (InterfaceType | ObjectType)[] = [];
      if (r?.kind === "union") {
        for (const m of r.members) {
          const shape = this.ctx.typing().jsShape(m);
          if (shape !== undefined) shapes.push(shape);
        }
      } else {
        const shape = this.ctx.typing().jsShape(t);
        if (shape !== undefined) shapes.push(shape);
      }
      if (shapes.length === 1) {
        for (const p of e.props) {
          if (p.kind !== "property") continue;
          const declared = this.ctx.typing().rec(shapes[0]!).fields.find((f) => f.name === keyText(p.key));
          if (declared !== undefined) this.expect(p.value, declared.type);
        }
      }
    }
    // A `new Promise`, `Promise.resolve` or `Promise.reject` meeting a `Promise<T>`, or awaited
    // where a T is wanted, takes its T from there.
    if (makesPromise(e) && this.promiseMet(t) !== undefined) this.ctx.exprsState.wanted.setId(e.id, t);
    if (e.kind === "unary" && e.op === "await" && makesPromise(e.operand)) this.ctx.exprsState.awaitedAs.setId(e.operand.id, t);
    // An arrow for a union holding one callable, like an optional callback, is stored as that
    // callable.
    if (e.kind === "arrow" && r?.kind === "union") {
      let callables: Type[] = [];
      for (const m of r.members) if (this.isCallable(m)) callables.push(m);
      if (callables.length === 1) t = callables[0]!;
    }
    // A value written where a Dyn is wanted, as an object literal's field, is boxed into it there.
    const box = this.boxedIn(t);
    if (e.kind !== "arrow" && box !== undefined) this.ctx.exprsState.wanted.setId(e.id, box);
    // An arrow written where a callable is stored captures by move: the callable owns it all.
    const stored = this.recOf(t);
    if (e.kind === "arrow" && stored?.kind === "dyn" && this.ctx.typing().callableOf.has(stored.of)) {
      const arg826_1 = this.ctx.typing().callableOf.get(stored.of)!;
      this.ctx.exprsState.expecting.setId(e.id, arg826_1);
      this.ctx.exprsState.owning.add(e.id);
      this.ctx.exprsState.wanted.setId(e.id, t);
    }
    // An array literal where a union is expected is expected to be its one array, tuple or fixed
    // array member of a length the literal could have.
    const union = this.recOf(t);
    if (e.kind === "array" && union?.kind === "union") {
      let fitting: Type[] = [];
      for (const m of union.members) if (this.couldHold(m, e)) fitting.push(m);
      if (fitting.length === 1) t = fitting[0]!;
    }
    // An array literal's elements are expected to be its element type, and an object literal's
    // properties their fields'.
    if (e.kind === "array" && this.isArray(t)) {
      const element = this.ctx.typing().rec(t as ArrayType).element;
      this.ctx.exprsState.wanted.setId(e.id, element);
      for (const x of e.elements) {
        if (x === undefined) continue;
        if (x.kind === "spread") this.expect(x.value, t);
        else this.expect(x, element);
      }
    }
    // A literal where a fixed array is expected is that fixed array; an Option or union holding
    // one fixed array expects that one.
    const holdingFixed = this.recOf(t);
    if ((e.kind === "array" || e.kind === "call") && holdingFixed?.kind === "union") {
      let fixed: Type[] = [];
      for (const m of holdingFixed.members) if (this.isFixed(m)) fixed.push(m);
      if (fixed.length === 1) t = fixed[0]!;
    }
    if (e.kind === "array" && this.isFixed(t)) {
      const expanded = this.fixedSpreads(e);
      if (expanded !== undefined) {
        this.expect(expanded, t);
        return;
      }
      this.ctx.exprsState.fixedLiterals.setId(e.id, t as FixedType);
      const element = this.ctx.typing().rec(t as FixedType).element;
      for (const x of e.elements) if (x !== undefined) this.expect(x, element);
    }
    if (e.kind === "call" && this.isFixed(t)) this.ctx.exprsState.wanted.setId(e.id, t);
    // A literal where a tuple is expected is that tuple, each element expected to be its own; an
    // Option or union holding one tuple expects that tuple.
    const tupled = e.kind === "array" || this.ctx.view().tupleLiterals.has(e);
    const holdingTuple = this.recOf(t);
    if (tupled && holdingTuple?.kind === "union") {
      let tuples: Type[] = [];
      for (const m of holdingTuple.members) if (this.ctx.typing().isTuple(m)) tuples.push(m);
      if (tuples.length === 1) t = tuples[0]!;
    }
    if (tupled && this.ctx.typing().isTuple(t)) {
      this.ctx.exprsState.tuples.setId(e.id, t as ObjectType);
      const elements = this.ctx.typing().elementsOf(t as ObjectType);
      this.expectParts(e, elements);
    }
    if (e.kind === "conditional") {
      this.expect(e.then, t);
      this.expect(e.else, t);
    }
    if (e.kind === "unsafe") this.expect(e.expr, t);
    if (e.kind === "match") for (const arm of e.arms) this.expectArm(arm, t);
    if (e.kind === "pipe") this.expect(e.body, t);
    // An object literal where a union is expected is expected to be the member it names: the one
    // with all its names whose literal fields its literals match.
    if (e.kind === "object") {
      const named = this.memberNamed(e, t);
      if (named !== undefined) t = named;
      if (typeof t !== "string" && (this.ctx.typing().kindOf(t) === "object" || this.ctx.typing().kindOf(t) === "class")) {
        for (const p of e.props) {
          if (p.kind !== "property" || typeof p.key !== "string") continue;
          const f = this.ctx.typing().field(t, p.key);
          if (f !== undefined) this.expect(p.value, f.type);
        }
      }
    }
    const held = this.kindOf(t);
    if (e.kind === "new" && (held === "interior" || held === "block" || held === "map" || held === "shared")) this.ctx.exprsState.wanted.setId(e.id, t);
    if (e.kind === "call" && e.callee.kind === "ident" && e.callee.name === "shared" && held === "shared") this.ctx.exprsState.wanted.setId(e.id, t);
    if (e.kind === "call") this.expectEnumBuilt(e.callee, t);
    else this.expectEnumBuilt(e, t);
  }

  // A data-carrying enum's member, written or called, takes its type arguments from `t`.
  private expectEnumBuilt(this: Mut<this>, built: Ref<Expr>, t: Type): void {
    if (built.kind !== "member" || built.object.kind !== "ident" || this.ctx.lookup(built.object.name, undefined) !== undefined) return;
    const named = this.ctx.enums().get(built.object.name);
    if (named !== undefined && named.data !== undefined) this.ctx.exprsState.wanted.setId(built.id, t);
  }

  // The elements of a tuple literal, written as an array or an object, each expected to be its own.
  /** @throws {CompileError} */
  private expectParts(this: Mut<this>, given: Ref<Expr>, elements: Ref<Type[]>): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.expectPartsNow(now, elements);
    else this.expectPartsNow(given, elements);
  }
  /** @throws {CompileError} */
  private expectPartsNow(this: Mut<this>, e: Ref<Expr>, elements: Ref<Type[]>): void {
    if (e.kind === "array") {
      let i: usize = 0;
      for (const x of e.elements) {
        if (x !== undefined && i < elements.length) this.expect(x, elements[i]!);
        i++;
      }
    } else if (e.kind === "object") {
      let i: usize = 0;
      for (const p of e.props) {
        if (p.kind === "property" && i < elements.length) this.expect(p.value, elements[i]!);
        i++;
      }
    }
  }

  // Each value a match arm gives is expected to be `t`: its body, or each `return` in its block,
  // leaving out those of the functions and arrows inside it.
  /** @throws {CompileError} */
  private expectArm(this: Mut<this>, arm: Ref<MatchArm>, t: Type): void {
    if (arm.body.kind === "block") this.expectReturns(arm.body.body, t);
    else this.expect(arm.body, t);
  }
  /** @throws {CompileError} */
  private expectReturns(this: Mut<this>, list: Ref<Stmt[]>, t: Type): void {
    for (const s of list) this.expectReturn(s, t);
  }
  /** @throws {CompileError} */
  private expectReturn(this: Mut<this>, s: Ref<Stmt>, t: Type): void {
    switch (s.kind) {
      case "return":
        if (s.value !== undefined) this.expect(s.value, t);
        return;
      case "if":
        this.expectReturns(s.then, t);
        if (s.else !== undefined) this.expectReturns(s.else, t);
        return;
      case "while":
      case "doWhile":
      case "forIn":
      case "forOf":
      case "block":
      case "comptime":
      case "unsafe":
        this.expectReturns(s.body, t);
        return;
      case "for":
        this.expectReturns(s.body, t);
        return;
      case "labeled":
        this.expectReturn(s.body, t);
        return;
      case "try":
        this.expectReturns(s.block, t);
        if (s.handler !== undefined) this.expectReturns(s.handler, t);
        if (s.finalizer !== undefined) this.expectReturns(s.finalizer, t);
        return;
      case "switch":
        for (const c of s.cases) this.expectReturns(c.body, t);
        return;
      default:
        return;
    }
  }

  // The member of a union an object literal names: the one with all its names whose literal
  // fields its literals match.
  private memberNamed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, t: Type): ObjectType | undefined {
    const union = this.recOf(t);
    if (union?.kind !== "union") return undefined;
    let matching: ObjectType[] = [];
    for (const member of union.members) {
      const m = this.ctx.typing().unfold(member);
      if (this.kindOf(m) === "object" && this.namesMember(e, m as ObjectType)) matching.push(m as ObjectType);
    }
    return matching.length === 1 ? matching[0] : undefined;
  }

  // Whether an object literal's string-keyed properties are all fields of `m`, each literal field
  // matching: a field of one literal, or of a union of literals as `kind: "as" | "satisfies"` is,
  // names the member only for a string among them.
  private namesMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, m: ObjectType): boolean {
    for (const p of e.props) {
      if (p.kind !== "property" || typeof p.key !== "string") continue;
      if (this.ctx.typing().field(m, p.key) === undefined) return false;
    }
    for (const p of e.props) {
      if (p.kind !== "property" || typeof p.key !== "string") continue;
      const f = this.ctx.typing().field(m, p.key)!.type;
      let literals: LiteralType[] = [];
      const r = this.recOf(f);
      if (r?.kind === "literal") literals.push(f as LiteralType);
      else if (r?.kind === "union") {
        let all = true;
        for (const u of r.members) if (this.kindOf(u) !== "literal") all = false;
        if (all) for (const u of r.members) literals.push(u as LiteralType);
      }
      if (literals.length === 0) continue;
      const value = p.value.kind === "string" ? p.value.value : undefined;
      let some = false;
      for (const l of literals) if (this.ctx.typing().rec(l).value === value) some = true;
      if (!some) return false;
    }
    return true;
  }

  // A fixed array literal's spreads, `[...a, x]`, as the elements each spread fixed array or
  // fixed-length tuple has, read from its variable, so the literal's length is known while
  // compiling and checked against the fixed array's.
  /** @throws {CompileError} */
  private fixedSpreads(this: Mut<this>, e: Ref<Extract<Expr, { kind: "array" }>>): Expr | undefined {
    if (!e.elements.some((x) => x !== undefined && x.kind === "spread")) return undefined;
    let elements: Elements = [];
    for (const x of e.elements) {
      if (x === undefined || x.kind !== "spread") {
        elements.push(x === undefined ? undefined : cloneExpr(x));
        continue;
      }
      if (x.value.kind !== "ident") throw new CompileError("E0408", "a fixed array or tuple spreads into a fixed array from a variable, since each element reads it again; name it first, as in 'const t = pair(); [...t]'", x.start, x.end);
      const t = this.value(x.value);
      this.ctx.exprsState.once.add(x.value.id);
      const held = this.heldBy(t)!;
      const at = { start: x.start, end: x.end };
      if (this.isFixed(held)) {
        for (let i: usize = 0; i < this.ctx.typing().rec(held).size; i++) {
          const object = withIdExpr(cloneExpr(x.value), nextId(this.ctx.tables().ids), 0);
          elements.push({ id: nextId(this.ctx.tables().ids), kind: "index", object, index: { id: nextId(this.ctx.tables().ids), kind: "int", value: BigInt(i), ...at }, optional: false, ...at });
        }
        continue;
      }
      const tuple = this.ctx.typing().isTuple(held) ? this.ctx.typing().rec(held as ObjectType) : undefined;
      if (tuple === undefined || tuple.rest !== undefined || tuple.required !== undefined) throw new CompileError("E0117", `a fixed array literal's length is known while compiling, so it spreads only a fixed array or a tuple of fixed length, not '${this.ctx.typing().show(t)}'`, x.value.start, x.value.end);
      const count = this.ctx.typing().elementsOf(held as ObjectType).length;
      for (let n: usize = 0; n < count; n++) elements.push(this.tupleElement(x.value, `${n}`, at));
    }
    return this.ctx.tables().rewrites.replace(e, { id: e.id, kind: "array", elements, start: e.start, end: e.end });
  }

  // Whether an array literal's length suits `t`: any array's, or a tuple's or fixed array's count.
  private couldHold(this: Mut<this>, t: Type, e: Ref<Extract<Expr, { kind: "array" }>>): boolean {
    if (this.isArray(t)) return true;
    const n = e.elements.length;
    let spread = false;
    for (const x of e.elements) if (x !== undefined && x.kind === "spread") spread = true;
    if (this.isFixed(t)) return spread || n === this.ctx.typing().rec(t).size;
    if (!this.ctx.typing().isTuple(t)) return false;
    const tuple = t as ObjectType;
    const count = this.ctx.typing().elementsOf(tuple).length;
    return spread || (n >= (this.ctx.typing().rec(tuple).required ?? count) && (this.ctx.typing().rec(tuple).rest !== undefined || n <= count));
  }

  // A call's type, `void` included, or any other expression's.
  /** @throws {CompileError} */
  result(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.resultNow(now) : this.resultNow(given);
  }
  /** @throws {CompileError} */
  private resultNow(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "tagged" && !this.isQuote(e)) {
      const untagged = this.untag(e);
      return this.resultUntagged(untagged);
    }
    return this.resultUntagged(e);
  }
  /** @throws {CompileError} */
  private resultUntagged(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind !== "call") return this.value(e);
    // A call returning a value records it, as reading any other value does.
    const { type } = this.call(e);
    if (type !== "void") this.ctx.types().set(e, type);
    return type;
  }

  // Only a statement may call a function that returns nothing.
  /** @throws {CompileError} */
  effect(this: Mut<this>, given: Ref<Expr>): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.effectNow(now);
    else this.effectNow(given);
  }
  /** @throws {CompileError} */
  private effectNow(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "tagged" && !this.isQuote(e)) {
      const untagged = this.untag(e);
      this.effectUntagged(untagged);
    } else this.effectUntagged(e);
  }
  /** @throws {CompileError} */
  private effectUntagged(this: Mut<this>, e: Ref<Expr>): void {
    if ((e.kind === "assign" || e.kind === "update") && (this.staticWrite(e) || (e.kind === "assign" && this.abortHandler(e)))) {
      const written = this.ctx.tables().rewrites.rewritten(e);
      if (written !== undefined) {
        this.effectWritten(written);
        return;
      }
    }
    this.effectWritten(e);
  }
  /** @throws {CompileError} */
  private effectWritten(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "call") {
      const { type } = this.call(e);
      // A parse read only to check the text still makes its value, which is then dropped.
      if (this.ctx.view().jsonCalls.get(e) === "parse") this.ctx.types().set(e, type);
      // A call that never returns ends the statements it is in.
      if (type === "never") this.ctx.types().set(e, type);
      // A try's lowering reads the Option it gives, and a trySend's value handed back is dropped.
      if (type !== "void" && e.callee.kind === "member" && TRIES.includes(e.callee.name)) this.ctx.types().set(e, type);
      const r = this.recOf(type);
      if (r?.kind === "future" && this.ctx.tables().typing.leafOf.has(type as FutureType)) {
        throw new CompileError("E0302", "this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await'", e.start, e.end);
      }
    } else if (e.kind === "match") this.match(e, false);
    else if (e.kind === "pipe") this.pipe(e, false);
    else if (e.kind === "unary" && e.op === "await") {
      const gives = this.awaited(e);
      if (gives !== "void") this.ctx.types().set(e, gives);
    }
    else {
      if (e.kind === "assign") this.ctx.exprsState.statementAssign = e.id;
      this.value(e);
    }
  }

  // `match`: the subject is read once, then each arm's pattern is tried in order, binding names
  // in the arm's own scope, then its guard. Every value of the subject's type must be covered.
  // Used as a statement, its arms may give nothing. Matching a value just made, the bindings own
  // its parts; matching a place, they borrow them. A block arm gives what its `return`s do.
  /** @throws {CompileError} */
  private match(this: Mut<this>, e: Ref<Extract<Expr, { kind: "match" }>>, wanted: boolean): Type {
    const subject = this.read(e.subject);
    const checkingNow = this.ctx.checking();
    const tbNow = this.ctx.tables();
    const instNow = tbNow.arenas.instanceOf(checkingNow);
    const owning = made(tbNow.typing, instNow.types, instNow.coercions, instNow.calls, instNow.copiesOut, tbNow.computed, tbNow.jsMembers, tbNow.jsStatics, tbNow.jsExports, tbNow.rewrites, cloneExpr(e.subject));
    let given: [Expr, Type][] = [];
    for (const arm of e.arms) {
      this.ctx.enterArm();
      try {
        this.pattern(arm.pattern, subject, !owning, arm.guard !== undefined);
        if (arm.guard !== undefined) this.condition(arm.guard);
        if (arm.body.kind === "block") {
          let gives = this.ctx.block(arm.body, wanted);
          while (gives.length > 0) given.push(gives.shift()!);
        } else {
          const body = cloneExpr(arm.body);
          given.push([body, wanted ? this.value(arm.body) : this.result(arm.body)]);
        }
      } finally {
        this.ctx.leaveArm();
      }
    }
    let rows: Pattern[][] = [];
    for (const a of e.arms) if (a.guard === undefined) rows.push([clonePattern(a.pattern)]);
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    const example = uncovered(tb.typing, tb.ids, rows, [subject], tb.arenas.instanceOf(checking).patterns);
    if (example !== undefined) throw new CompileError("E0607", missing(this.ctx.tables().typing, example[0]!, subject), e.start, e.subject.end + 1);
    if (!wanted) return "void";
    // Arms that only throw give nothing, so some other arm has to.
    if (given.length === 0) throw new CompileError("E0601", "no arm of this match gives a value; 'return' one from an arm", e.start, e.subject.end + 1);
    // Number literals in an arm take the number type another arm gives, as a conditional's do.
    let types: Type[] = [];
    for (const [, t] of given) types.push(t);
    let numeric: Type | undefined = undefined;
    for (const t of types) {
      if (numeric !== undefined || !isNumeric(t)) continue;
      let all = true;
      for (const [v, u] of given) if (u !== t && !this.literalOnly(v, isFloat(t))) all = false;
      if (all) numeric = t;
    }
    if (numeric !== undefined) {
      for (let i = 0; i < given.length; i++) if (given[i]![1] !== numeric && this.adapt(given[i]![0], numeric)) types[i] = numeric;
    }
    for (let i = 0; i < given.length; i++) given[i]![1] = types[i]!;
    let same = true;
    for (const t of types) if (t !== types[0]) same = false;
    const type = same ? types[0]! : this.ctx.tables().typing.unionType([...types]);
    let closures = false;
    for (const t of types) if (typeof t !== "string" && this.ctx.typing().kindOf(t) === "closure") closures = true;
    if (type !== types[0] && closures) throw unsupported("unions holding functions", e);
    if (this.ctx.typing().holdsRef(type)) throw new CompileError("E0801", `a match can't give a reference it binds yet; ${this.ctx.typing().holdsHandle(type, true) ? "match on a value just made to move its parts out" : "give a copy with '.clone()', or a field of it"}`, e.start, e.subject.end + 1);
    for (const [v, t] of given) if (t !== type) this.coerceAs(v, t, type, "this arm's ", " doesn't fit the match's ", "");
    return type;
  }

  // `x |> f(%)`. Over a place, the pipe means its right side with the place written for each
  // `%`, so it reads, borrows and moves as that would: the node becomes that expression, and
  // later stages never see a pipe. Over anything else, or a place the right side assigns, the
  // value is made once, as JavaScript reads it, and kept in a hidden read-only binding each `%`
  // names, dropped when the pipe ends unless moved out.
  /** @throws {CompileError} */
  private pipe(this: Mut<this>, e: Ref<Extract<Expr, { kind: "pipe" }>>, wanted: boolean): Type {
    const type = this.value(e.value);
    const hidden = this.steady(e.value) ? this.hides(e.body, e.value) : undefined;
    if (hidden?.kind === "ident") {
      throw new CompileError("E0004", `this '${hidden.name}' hides the '${hidden.name}' the pipe reads for '%'; rename it`, hidden.start, hidden.end);
    }
    if (!this.steady(e.value) || this.assigns(e.body, e.value)) {
      // A place the right side writes is read once, as JavaScript reads it: a copy, or else a
      // shared borrow, so the write must wait until the topic's last use.
      const borrowed = this.steady(e.value) && !this.ctx.typing().isCopy(type);
      const topic = borrowed ? this.ctx.tables().typing.refType(type, false) : type;
      if (borrowed) this.coerce(e.value, type, topic, "");
      this.ctx.enterArm();
      try {
        this.ctx.bind("%", topic, e);
        const body = this.pipeBody(e, undefined);
        if (!wanted) {
          this.effect(body);
          return "void";
        }
        const given = this.value(body);
        if (this.ctx.typing().holdsRef(given)) throw new CompileError("E0801", "a pipe over a value can't give a reference yet, since the value is dropped once the pipe ends; give a copy with '.clone()'", e.start, e.end);
        return given;
      } finally {
        this.ctx.leaveArm();
      }
    }
    const body = this.pipeBody(e, e.value);
    const became = this.ctx.tables().rewrites.replace(e, body);
    if (wanted) return this.value(became);
    this.effect(became);
    return "void";
  }

  // A place as a path: its variable or `this`, then its fields, cut where an element is read,
  // since writing any element of an array may change any other. A redundant `!` is no step.
  private path(this: Mut<this>, e: Ref<Expr>): string[] | undefined {
    let steps: PlaceStep[] = [];
    const root = this.placeRoot(e, steps);
    if (root.kind !== "ident" && root.kind !== "this") return undefined;
    let all: string[] = [root.kind === "this" ? "this" : root.name];
    for (let i = steps.length; i > 0; i--) {
      const name = steps[i - 1]!.name;
      if (name === "[]") break;
      all.push(name);
    }
    return all;
  }

  // The steps from a place to its root, a rewrite followed and a redundant `!` read through at
  // each: `steps` gets each field or element read, outermost first. Gives the root.
  private placeRoot(this: Mut<this>, given: Ref<Expr>, steps: Mut<PlaceStep[]>): PlaceRoot {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.placeRootNow(now, steps) : this.placeRootNow(given, steps);
  }
  private placeRootNow(this: Mut<this>, e: Ref<Expr>, steps: Mut<PlaceStep[]>): PlaceRoot {
    if (e.kind === "nonNull" && e.redundant === true) return this.placeRoot(e.expr, steps);
    if (e.kind === "member") {
      steps.push({ name: e.name, index: "", indexName: "" });
      return this.placeRoot(e.object, steps);
    }
    if (e.kind === "index") {
      steps.push({ name: "[]", index: e.index.kind, indexName: e.index.kind === "ident" ? e.index.name : "" });
      return this.placeRoot(e.object, steps);
    }
    return { kind: e.kind, name: e.kind === "ident" ? e.name : "" };
  }

  // The names an index in a place reads.
  private indexNames(this: Mut<this>, place: Ref<Expr>): Set<string> {
    let names = new Set<string>();
    let steps: PlaceStep[] = [];
    this.placeRoot(place, steps);
    for (const step of steps) if (step.indexName !== "") names.add(step.indexName);
    return names;
  }

  // Whether an expression assigns something the place is, holds or is held in, or an index name.
  private assigns(this: Mut<this>, body: Ref<Expr>, place: Ref<Expr>): boolean {
    const own = this.path(place)!;
    const names = this.indexNames(place);
    return someNode({ of: "expr", node: body }, (n) => n.of === "expr" && ((n.node.kind === "assign" && this.overlaps(n.node.target, own, names)) || (n.node.kind === "update" && this.overlaps(n.node.operand, own, names))));
  }

  // Whether an assignment's target is the place at `own`, holds it or is held in it, or is one of
  // the index names it reads.
  private overlaps(this: Mut<this>, target: Ref<Expr>, own: Ref<string[]>, names: Ref<Set<string>>): boolean {
    const p = this.path(target);
    if (p === undefined) return false;
    if (p.length === 1 && names.has(p[0]!)) return true;
    const n = Math.min(own.length, p.length);
    for (let i = 0; i < n; i++) if (own[i] !== p[i]) return false;
    return true;
  }

  // A binding the right side declares with a name the place reads, which would capture the
  // place written in for `%`.
  private hides(this: Mut<this>, body: Ref<Expr>, place: Ref<Expr>): Expr | undefined {
    const root = this.path(place)![0]!;
    let names = this.indexNames(place);
    if (root !== "this") names.add(root);
    let found: Expr[] = [];
    this.hidesIn({ of: "expr", node: body }, { of: "expr", node: body }, names, found);
    return found.length > 0 ? found.shift() : undefined;
  }

  // A declaration's scope is the closest arrow, match arm, block, loop or `try` around it; it
  // captures the place only where a `%` is inside that scope.
  private hidesIn(n: AnyNode, scope: AnyNode, names: Ref<Set<string>>, found: Mut<Expr[]>): void {
    if (found.length > 0) return;
    const kind = n.of === "stmt" ? n.node.kind : n.of === "expr" ? n.node.kind : "";
    const opens = n.of === "matchArm" || (n.of === "expr" && kind === "arrow") || (n.of === "stmt" && (kind === "block" || kind === "for" || kind === "forOf" || kind === "forIn" || kind === "try"));
    const within = opens ? reborrowNode(n) : reborrowNode(scope);
    // Parameters, `let` declarators, match patterns, catch parameters and destructuring declare names.
    const declares = n.of === "param" || n.of === "matchArm" || n.of === "declarator" || (n.of === "stmt" && kind === "try") || (n.of === "expr" && kind === "destructure");
    const topical = n.of !== "stmts" && declares && someNode(reborrowNode(within), (c) => c.of === "expr" && c.node.kind === "topic");
    forEachChild(reborrowNode(n), (c) => {
      if (declares && c.of === "pattern") {
        if (topical) declaredIn(c.node, names, found);
      } else this.hidesIn(c, reborrowNode(within), names, found);
    });
  }

  // A place reading it again reads the same value: no part of it runs code.
  private steady(this: Mut<this>, e: Ref<Expr>): boolean {
    if (!this.place(e)) return false;
    let steps: PlaceStep[] = [];
    this.placeRoot(e, steps);
    for (const step of steps) if (step.index !== "" && step.index !== "int" && step.index !== "ident") return false;
    return true;
  }

  // Replaces a pipe's every `%`, in its right side and in the left side of a pipe inside it, whose
  // own right side has a topic of its own: with a name `%` the pipe binds, or with a fresh copy of
  // `place`, whose fields are noted as substituted. As in TC39, the topic itself is never assigned.
  // Replacements are made in the order the topics are written, nested pipes where they stand.
  /** @throws {CompileError} */
  private topics(this: Mut<this>, body: Ref<Expr>, place: Ref<Expr> | undefined): void {
    const events = topicEvents(body, this.ctx.tables().rewrites);
    for (const event of events) {
      if (event.assigned) throw new CompileError("E0004", "'%' can't be assigned; it stands for the pipe's value, so assign to what you piped instead", event.node.start, event.node.end);
      if (event.walk) this.topics(event.node, place);
      else if (place === undefined) {
        const tb = this.ctx.tables();
        tb.rewrites.replace({ id: idOfExpr(event.node) }, { id: nextId(tb.ids), kind: "ident", name: "%", start: event.node.start, end: event.node.end });
      }
      else {
        const fresh = this.freshCopy(place);
        const copy = this.spanned(fresh, event.node);
        const placed = this.ctx.tables().rewrites.replace({ id: idOfExpr(event.node) }, copy);
        this.substitutedIn(placed);
      }
    }
  }

  // Notes each field read of a copy standing for `%`, down to its root.
  private substitutedIn(this: Mut<this>, m: Ref<Expr>): void {
    if (m.kind === "member") {
      this.ctx.tables().substituted.add(cloneExpr(m));
      this.substitutedIn(m.object);
    } else if (m.kind === "index") this.substitutedIn(m.object);
  }

  // A pipe's right side with each `%` replaced: a copy, made once, each node of which replaces the
  // node it copies, so the checker reads the right side whole, as it does any other node.
  /** @throws {CompileError} */
  private pipeBody(this: Mut<this>, e: Ref<Extract<Expr, { kind: "pipe" }>>, place: Ref<Expr> | undefined): Expr {
    const made = this.ctx.tables().rewrites.rewritten(e.body);
    if (made !== undefined) return made;
    this.topics(e.body, place);
    const body = rebuiltExpr(cloneExpr(e.body), this.ctx.tables().rewrites);
    const tables = this.ctx.tables();
    return tables.rewrites.replace({ id: idOfExpr(e.body) }, body);
  }

  // A copy of `e` with fresh ids, as checking has left it so far.
  private freshCopy(this: Mut<this>, e: Ref<Expr>): Expr {
    return renumbered(cloneExpr(rebuiltExpr(cloneExpr(e), this.ctx.tables().rewrites)), this.ctx.tables().ids);
  }

  // A copy of an expression standing where `at` was, for messages and for keys by position.
  private spanned(e: Expr, at: Ref<Expr>): Expr {
    return respanExpr(e, { start: at.start, end: at.end });
  }

  // Records what a match pattern tests, for codegen.
  private recordPattern(this: Mut<this>, p: Ref<Pattern>, type: Type, test: PatternTest): void {
    if (this.ctx.tables().session.plain === true) this.ctx.patterns().setId(p.id, infoOf(type, test));
    else this.ctx.patterns().set(clonePattern(p), infoOf(type, test));
  }

  // Records what `e`'s value borrows from. A plain build keeps no copy of `e`, which is only
  // looked up.
  private borrowsAt(this: Mut<this>, e: Ref<Expr>, from: Expr[]): void {
    if (this.ctx.tables().session.plain === true) this.ctx.borrowsFrom().setId(e.id, from);
    else this.ctx.borrowsFrom().setId(e.id, from);
  }
  private neverMatches(this: Mut<this>, p: Ref<Pattern>, type: Type): CompileError {
    return new CompileError("E0607", `this pattern can never match a '${this.ctx.typing().show(type)}'`, p.start, p.end);
  }

  // Checks a pattern against the type of the value it meets, declaring what it binds and
  // recording what it tests. A name is a unit member of the matched enum, or an Option's
  // `None`, before it is a binding. A borrowing binding of a part that isn't Copy is a shared
  // reference to it.
  /** @throws {CompileError} */
  private pattern(this: Mut<this>, p: Ref<Pattern>, type: Type, borrowing: boolean, noMove: boolean): void {
    const whole = this.recOf(type);
    const members: Type[] = whole?.kind === "union" ? whole.members.slice() : [type];
    const optional = members.includes("null");
    switch (p.kind) {
      case "wildcard":
        { this.recordPattern(p, type, { kind: "any" }); return; }
      case "ident": {
        const unit = this.variantNamed(members, p.name);
        if (unit !== undefined && this.ctx.typing().rec(unit).fields.length === 0) { this.recordPattern(p, type, { kind: "variant", variant: unit, args: [] }); return; }
        if (p.name === "None" && optional) { this.recordPattern(p, type, { kind: "none" }); return; }
        // A C-like enum's member may be named bare too, as a data enum's unit member may.
        let named: LiteralType[] = [];
        for (const m of members) {
          const r = this.recOf(m);
          if (r?.kind === "literal" && r.owner?.member === p.name) named.push(m as LiteralType);
        }
        if (named.length > 1) {
          throw new CompileError("E0607", `'${p.name}' is a member of ${named.map((m) => `'${this.ctx.typing().rec(m).owner!.enum}'`).join(" and ")}; name which, as '${this.ctx.typing().rec(named[0]!).owner!.enum}.${p.name}'`, p.start, p.end);
        }
        if (named.length > 0) {
          const value = this.ctx.typing().rec(named[0]!).value;
          this.recordPattern(p, type, { kind: "literal", value, member: named[0]! });
          return;
        }
        const typingNow = this.ctx.typing();
        const nonCopyable = typingNow.holdsMoveOnly(type) || typingNow.holdsPart(type, (u) => {
          const r = typingNow.recOf(u);
          return r !== undefined && (r.kind === "unknown" || r.kind === "dyn" || (r.kind === "union" && r.unknown === true));
        }, false, true);
        const mustBorrow = borrowing || (noMove && nonCopyable);
        const bound = mustBorrow && !this.ctx.typing().isCopy(type) ? this.ctx.tables().typing.refType(type, false) : type;
        this.ctx.bind(p.name, bound, { id: p.id, kind: "ident", name: p.name, start: p.start, end: p.end });
        { this.recordPattern(p, type, { kind: "any" }); return; }
      }
      case "literal": {
        if (p.value.kind === "null") {
          if (!optional) throw this.neverMatches(p, type);
          this.value(p.value);
          { this.recordPattern(p, type, { kind: "none" }); return; }
        }
        let t = this.value(p.value);
        // A number takes the matched type's number type, as a literal operand does.
        const numeric = members.find(isNumeric);
        if (isNumeric(t) && members.filter(isNumeric).length > 1) {
          throw new CompileError("E0607", `a number can't be matched against '${this.ctx.typing().show(type)}', which holds several number types; convert the value with 'as' first`, p.start, p.end);
        }
        if (isNumeric(t) && (numeric !== undefined) && t !== numeric) {
          this.coerceAs(p.value, t, numeric, "", " can't match a ", "");
          t = numeric;
        }
        if (!comparable(this.ctx.tables().typing, type, t)) throw this.neverMatches(p, type);
        { this.recordPattern(p, type, { kind: "literal", value: literalOf(p.value) }); return; }
      }
      // `low..=high` tests an integer, or a string of one character, between its two ends.
      case "range": {
        const text = p.low.kind === "string";
        if (!text && members.filter(isInteger).length > 1) {
          throw new CompileError("E0607", `a range can't be matched against '${this.ctx.typing().show(type)}', which holds several number types; convert the value with 'as' first`, p.start, p.end);
        }
        const member = text ? members.find((m) => m === "string") : members.find(isInteger);
        if (member === undefined) throw this.neverMatches(p, type);
        const low = this.rangeEnd(p.low, text);
        const high = this.rangeEnd(p.high, text);
        if (low > high) throw new CompileError("E0607", "this range matches nothing, since its start is above its end", p.start, p.end);
        if (!text) {
          const [least, most] = range(member as Integer);
          if (low < least || high > most) throw new CompileError("E0607", `this range reaches past what a '${this.ctx.typing().show(member)}' holds, ${least}..=${most}`, p.start, p.end);
        }
        { this.recordPattern(p, type, { kind: "range", member, low, high }); return; }
      }
      // A template tests a string's pieces, and each hole binds the text between them as a
      // string of its own.
      case "template": {
        if (!members.includes("string")) throw this.neverMatches(p, type);
        for (let k: usize = 1; k + 1 < p.quasis.length; k++) {
          if (p.quasis[k] === "") throw new CompileError("E0607", "two holes in a template pattern need text between them, to know where one ends", p.start, p.end);
        }
        let holes: Pattern[] = [];
        for (const hole of p.holes) {
          this.pattern(hole, "string", false, false);
          holes.push(clonePattern(hole));
        }
        { this.recordPattern(p, type, { kind: "template", quasis: p.quasis.slice(), holes }); return; }
      }
      // `n: i64` tests for the members of the matched union that are the written type, and binds
      // the value as the union of them.
      case "typed": {
        const wanted = this.ctx.resolveType(p.type);
        let held: Type[] = [];
        for (const m of members) if (this.ctx.tables().typing.fits(m, wanted)) held.push(m);
        if (held.length === 0) throw this.neverMatches(p, type);
        const inner = this.ctx.tables().typing.unionType(held.slice());
        this.pattern(p.target, inner, borrowing, noMove);
        { this.recordPattern(p, type, { kind: "typed", held, inner, arg: clonePattern(p.target) }); return; }
      }
      // `code @ 400..=499` binds the whole value the pattern after `@` tests. Both binding a value
      // that isn't Copy would move it twice, so only a borrowing match may.
      case "at": {
        this.pattern(p.pattern, type, borrowing, noMove);
        if (bindings(p.pattern).length > 0 && !borrowing && !this.ctx.typing().isCopy(type)) {
          throw new CompileError("E0607", `'${this.ctx.typing().show(type)}' isn't Copy, so it can't be bound by '@' and by names inside the pattern both; match a reference to it, or bind only one`, p.start, p.end);
        }
        this.pattern(p.target, type, borrowing, noMove);
        { this.recordPattern(p, type, { kind: "at", target: clonePattern(p.target), pattern: clonePattern(p.pattern) }); return; }
      }
      case "variant": {
        if (p.name === "Some" && optional && p.args?.length === 1) {
          const inner = this.ctx.tables().typing.unionType(members.filter((m) => m !== "null"));
          this.pattern(p.args[0]!, inner, borrowing, noMove);
          { this.recordPattern(p, type, { kind: "some", inner, arg: clonePattern(p.args[0]!) }); return; }
        }
        const member = this.enumMember(p);
        if ((member !== undefined)) {
          if (!comparable(this.ctx.tables().typing, type, member)) throw this.neverMatches(p, type);
          { this.recordPattern(p, type, { kind: "literal", value: this.ctx.typing().rec(member).value, member }); return; }
        }
        const v = this.variantNamed(members, p.name);
        const named = v === undefined ? this.classAmong(members, p.name) : undefined;
        if (named !== undefined) {
          // `Circle({ radius })` is an object pattern that tests for one class of the union.
          const count: usize = p.args !== undefined ? p.args.length : 0;
          if (count === 0 || (count === 1 && p.args![0]!.kind === "wildcard")) { this.recordPattern(p, type, { kind: "object", shapes: [named], fields: [] }); return; }
          const shape = `a class pattern takes the fields it tests as one object pattern, as in '${p.name}({ x })'`;
          if (count > 1) throw new CompileError("E0607", shape, p.start, p.end);
          const inner: Ref<Pattern> = p.args![0]!;
          if (inner.kind !== "object") throw new CompileError("E0607", shape, p.start, p.end);
          const test = this.objectTest(inner, [named], type, borrowing, noMove);
          { this.recordPattern(p, type, test); return; }
        }
        if (v === undefined) throw this.neverMatches(p, type);
        const count: usize = p.args !== undefined ? p.args.length : 0;
        if (count !== this.ctx.typing().rec(v).fields.length) {
          throw new CompileError("E0607", `'${this.ctx.typing().rec(v).name}' holds ${this.ctx.typing().rec(v).fields.length} value${this.ctx.typing().rec(v).fields.length === 1 ? "" : "s"}, so its pattern takes ${this.ctx.typing().rec(v).fields.length}`, p.start, p.end);
        }
        let args: Pattern[] = [];
        if (p.args !== undefined) {
          for (let i: usize = 0; i < p.args.length; i++) {
            this.pattern(p.args[i]!, this.ctx.typing().rec(v).fields[i]!.type, borrowing, noMove);
            args.push(clonePattern(p.args[i]!));
          }
        }
        { this.recordPattern(p, type, { kind: "variant", variant: v, args }); return; }
      }
      // An object pattern tests the members that hold every field it names; each field's pattern
      // meets that field's type across them.
      case "object": {
        const test = this.objectTest(p, members, type, borrowing, noMove);
        { this.recordPattern(p, type, test); return; }
      }
      case "array": {
        if (p.rest !== undefined) throw unsupported("rest patterns", p.rest);
        for (const x of p.elements) if (x === undefined) throw unsupported("holes in array patterns", p);
        let array: ArrayType | undefined = undefined;
        for (const m of members) if (array === undefined && this.isArray(m)) array = m as ArrayType;
        for (const t of members) if (this.ctx.typing().isTuple(t)) throw new CompileError("E0801", "array patterns over tuples in 'match' are not supported yet; take the tuple apart first, as in 'const [a, b] = t'", p.start, p.end);
        if (array === undefined || members.length > 1) throw this.neverMatches(p, type);
        const element = this.ctx.typing().rec(array).element;
        let items: Pattern[] = [];
        for (const item of p.elements) {
          if (item === undefined) continue;
          this.pattern(item, element, borrowing, noMove);
          items.push(clonePattern(item));
        }
        { this.recordPattern(p, type, { kind: "array", element, items }); return; }
      }
      case "or": {
        for (const alt of p.patterns) this.pattern(alt, type, borrowing, noMove);
        for (const alt of p.patterns) for (const b of bindings(alt)) if (this.ctx.held().locals.getById(b.id) !== undefined) throw unsupported("alternatives binding names", p);
        let alternatives: Pattern[] = [];
        for (const alt of p.patterns) alternatives.push(clonePattern(alt));
        { this.recordPattern(p, type, { kind: "or", alternatives }); return; }
      }
      default:
        throw unsupported(`${p.kind} patterns`, p);
    }
  }

  // A range's end: an integer, or a one-character string's code point.
  /** @throws {CompileError} */
  private rangeEnd(e: Ref<Expr>, text: boolean): bigint {
    if (text && e.kind === "string" && [...e.value].length === 1) return BigInt(e.value.codePointAt(0)!);
    if (!text && e.kind === "int") return e.value;
    if (!text && e.kind === "unary" && e.op === "-" && e.operand.kind === "int") return -e.operand.value;
    const wanted = text ? "a string of one character, as in 'a'..='z'" : "an integer, as in 0..=9";
    throw new CompileError("E0607", `each end of this range must be ${wanted}`, e.start, e.end);
  }

  // What an object pattern tests among the members it may meet: those that hold every field it
  // names, each field's pattern meeting that field's type across them.
  /** @throws {CompileError} */
  private objectTest(this: Mut<this>, p: Ref<Extract<Pattern, { kind: "object" }>>, members: Ref<Type[]>, type: Type, borrowing: boolean, noMove: boolean): PatternTest {
    if (p.rest !== undefined) throw unsupported("rest patterns", p.rest);
    let keys: string[] = [];
    for (const prop of p.props) {
      if (typeof prop.key !== "string") throw unsupported("computed keys in patterns", prop);
      keys.push(prop.key);
    }
    // A member is ruled out by a field it lacks, or by a literal field the pattern's literal
    // contradicts, as a discriminant does.
    let shapes: Type[] = [];
    for (const m of members) if (this.shapeMatches(m, p, keys)) shapes.push(m);
    if (shapes.length === 0) throw this.neverMatches(p, type);
    let cantMove = noMove || shapes.length > 1;
    if (!cantMove && shapes.length === 1) {
      const lowShape = this.ctx.tables().typing.lower(shapes[0]!);
      const lowKind = this.kindOf(lowShape);
      if ((lowKind !== "object" && lowKind !== "class") || this.ctx.typing().disposable(lowShape)) cantMove = true;
    }
    let fields: [string, Pattern, Type][] = [];
    for (let i: usize = 0; i < p.props.length; i++) {
      let held: Type[] = [];
      for (const m of shapes) held.push(objectFields(this.ctx.tables().typing, m as Shape).find((f) => f.name === keys[i])!.type);
      const ft = this.ctx.tables().typing.unionType(held);
      this.pattern(p.props[i]!.value, ft, borrowing, cantMove);
      fields.push([keys[i]!, clonePattern(p.props[i]!.value), ft]);
    }
    return { kind: "object", shapes, fields };
  }

  // The class among a type's members that a pattern names.
  private classAmong(members: Ref<Type[]>, name: string): ClassType | undefined {
    for (const m of members) {
      const r = this.recOf(m);
      if (r?.kind === "class" && (r.name === name || r.generic?.name === name)) return m as ClassType;
    }
    return undefined;
  }

  // Whether a member of a matched union can meet an object pattern: it holds every field the
  // pattern names, none a literal the pattern's literal contradicts.
  private shapeMatches(this: Mut<this>, m: Type, p: Ref<Extract<Pattern, { kind: "object" }>>, keys: Ref<string[]>): boolean {
    const r = this.recOf(m);
    const bound = r?.kind === "param" ? this.recOf(r.bound) : undefined;
    const boxed = r?.kind === "recursive" ? this.recOf(r.of) : undefined;
    if (!(r?.kind === "object" || r?.kind === "class" || bound?.kind === "object" || bound?.kind === "interface" || boxed?.kind === "object" || boxed?.kind === "class")) return false;
    const fields = objectFields(this.ctx.tables().typing, m as Shape);
    for (let i: usize = 0; i < p.props.length; i++) {
      const field = fields.find((f) => f.name === keys[i]);
      if (field === undefined || this.contradicts(p.props[i]!.value, field.type)) return false;
    }
    return true;
  }
  // Whether a literal pattern can never match a field of a literal type.
  private contradicts(x: Ref<Pattern>, field: Type): boolean {
    const r = this.recOf(field);
    if (r?.kind !== "literal" || x.kind !== "literal") return false;
    return literalOf(x.value) !== r.value;
  }

  // A C-like enum's member named by a pattern, `Color.Red`.
  /** @throws {CompileError} */
  private enumMember(this: Mut<this>, p: Ref<Extract<Pattern, { kind: "variant" }>>): LiteralType | undefined {
    const parts = p.name.split(".");
    if (p.args !== undefined || parts.length < 2) return undefined;
    const owner = parts[0]!;
    return this.ctx.lookup(owner, undefined) === undefined && this.ctx.enums().has(owner) ? this.ctx.enumMember(owner, parts[1]!) : undefined;
  }

  // The variant among a type's members that a pattern names: `Circle`, or `Shape.Circle`.
  private variantNamed(members: Ref<Type[]>, name: string): VariantType | undefined {
    const parts = name.split(".");
    const member = parts.at(-1)!;
    const owner = parts.length > 1 ? parts.slice(0, -1).join(".") : undefined;
    for (const m of members) {
      const r = this.recOf(m);
      if (r?.kind === "variant" && r.member === member && (owner === undefined || r.enum === owner)) return m as VariantType;
    }
    return undefined;
  }

  // Checks a call: what it returns, and how a message names what it calls. A method called in
  // an optional chain gives an Option.
  /** @throws {CompileError} */
  private call(this: Mut<this>, given: Ref<Call>): { type: Type; what: string } {
    const spread = this.spreadTuples(given);
    if (spread !== undefined && spread.kind === "call") return this.callSpread(spread);
    return this.callSpread(given);
  }
  /** @throws {CompileError} */
  private callSpread(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    // The catch made around a route's handler answers with the helper its error's type picks.
    if (e.callee.kind === "ident" && e.callee.name === "router caught" && e.args.length === 1) {
      const name = this.caughtBy(e.args[0]!);
      const tables = this.ctx.tables();
      const named = tables.rewrites.replace({ id: idOfExpr(e.callee) }, { id: 0, kind: "ident", name, start: e.callee.start, end: e.callee.end });
      const made = this.ctx.tables().rewrites.replace(e, { ...callNode(e), callee: cloneExpr(named) });
      if (made.kind === "call") return this.callNamed(made);
    }
    const variant = this.ctx.view().promiseVariants.get(e);
    if (variant !== undefined) {
      const given = this.ctx.resolveType(variant.typeArgs[0]!);
      const nothing = this.ctx.tables().typing.lower(given) === "void";
      const tables = this.ctx.tables();
      const named = tables.rewrites.replace({ id: idOfExpr(e.callee) }, { id: 0, kind: "ident", name: nothing ? `${variant.name} void` : variant.name, start: e.callee.start, end: e.callee.end });
      const later = this.ctx.tables();
      const made = later.rewrites.replace(e, { ...callNode(e), callee: cloneExpr(named), typeArgs: cloneTypeNodes(nothing ? variant.typeArgs.slice(1) : variant.typeArgs) });
      if (made.kind === "call") return this.callNamed(made);
    }
    return this.callNamed(e);
  }
  /** @throws {CompileError} */
  private callNamed(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const result = this.callee(e);
    // A call checked as another form, as `isDeepStrictEqual` is, has its own type already.
    const now = this.ctx.tables().rewrites.rewritten(e);
    if (now === undefined) return this.callResult(e, result);
    return now.kind === "call" ? this.callResult(now, result) : result;
  }
  /** @throws {CompileError} */
  private callResult(this: Mut<this>, e: Ref<Call>, result: { type: Type; what: string }): { type: Type; what: string } {
    if (this.ctx.view().optionalCallables.has(e)) return { type: result.type === "void" ? "void" : this.optional(result.type, { start: e.start, end: e.end }), what: result.what };
    if (e.optional && !this.ctx.view().optionalCalls.has(e)) throw unsupported("optional calls", e);
    if (e.callee.kind !== "member" || !(this.linked(e.callee) || e.optional) || result.type === "void") return result;
    return { type: this.optional(result.type, { start: e.start, end: e.end }), what: result.what };
  }

  // `super(...)`: the base class's constructor run on this object.
  /** @throws {CompileError} */
  private superCalled(this: Mut<this>, e: Ref<Call>, constructor: BodyId): { type: Type; what: string } {
    this.expectFrom(constructor, e.args);
    let argTypes: Type[] = [];
    for (const a of e.args) argTypes.push(this.value(a));
    const noTypeArgs: TypeNode[] = [];
    const instance = this.ctx.instantiate(constructor, noTypeArgs, e.args, argTypes.slice(), e);
    this.args(e.args, argTypes, instance, e);
    this.ctx.calls().set(e, instance);
    const error = this.ctx.errorOf(instance);
    if (error !== undefined) this.ctx.raise(e, error, "'super'");
    return { type: "void", what: "'super'" };
  }

  // The call `spawnBlocking` makes of a function it was given by name or value must take no
  // arguments and give no Promise.
  /** @throws {CompileError} */
  private blockingRun(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "ident" }>>): void {
    const sync = "'spawnBlocking' runs a synchronous function on a thread of its own; run async work with 'spawn' instead";
    const declared = (this.ctx.lookup(callee.name, undefined) === undefined) ? this.bodyNamed(callee.name) : undefined;
    let wrong: string | undefined;
    if ((declared !== undefined)) {
      let needed: usize = 0;
      for (const p of declared.params) if (!p.optional && p.default === undefined && !p.rest) needed++;
      wrong = declared.async === true ? sync : needed > 0 ? `'spawnBlocking' calls its function with no arguments, but this one takes ${needed}; wrap it, as in 'spawnBlocking(() => f(x))'` : undefined;
    } else {
      const t = this.value(callee);
      const through = this.heldBy(t)!;
      const r = this.recOf(through);
      const callable = this.isCallable(through);
      const stored = callable ? this.ctx.typing().callableOf.get((r as DynRecord).of) : undefined;
      const fn = callable ? this.recOf(stored) : r?.kind === "closure" || r?.kind === "function" ? r : undefined;
      wrong = fn?.kind !== "closure" && fn?.kind !== "function" ? `'spawnBlocking' needs a function taking no arguments, like 'spawnBlocking(() => work())', not '${this.ctx.typing().show(t)}'`
        : fn.params.length > 0 ? `'spawnBlocking' calls its function with no arguments, but this one takes ${fn.params.length}; wrap it, as in 'spawnBlocking(() => f(x))'`
        : this.kindOf(fn.returns) === "future" ? sync
        : undefined;
    }
    if (wrong !== undefined) throw new CompileError("E0305", wrong, callee.start, callee.end);
  }

  /** @throws {CompileError} */
  private callee(this: Mut<this>, given: Ref<Call>): { type: Type; what: string } {
    // `c[Symbol.iterator]()` calls the method that key names.
    const now = this.ctx.tables().rewrites.rewritten(given.callee);
    if (now !== undefined) notByHand(now);
    else notByHand(given.callee);
    const keyed = now !== undefined ? this.iteratorCallee(given, now) : this.iteratorCallee(given, given.callee);
    if (keyed !== undefined && keyed.kind === "call") return this.calleeKeyed(keyed);
    return this.calleeKeyed(given);
  }
  // A call whose callee is `c[Symbol.iterator]`, made a call of the method that key names.
  private iteratorCallee(this: Mut<this>, e: Ref<Call>, key: Ref<Expr>): Expr | undefined {
    if (key.kind !== "index" || !isIteratorKey(key.index)) return undefined;
    const tables = this.ctx.tables();
    const member = tables.rewrites.replace(key, { id: 0, kind: "member", object: cloneExpr(key.object), name: ITERATOR, optional: key.optional, start: key.start, end: key.end });
    const later = this.ctx.tables();
    return later.rewrites.replace(e, { ...callNode(e), callee: cloneExpr(member) });
  }
  /** @throws {CompileError} */
  private calleeKeyed(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    // `t[0](x)` calls a tuple's element, as a field holding a callable is called.
    this.untuple(e.callee);
    const now = this.ctx.tables().rewrites.rewritten(e.callee);
    if (now !== undefined) {
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, { ...callNode(e), callee: cloneExpr(now) });
      if (made.kind === "call") return this.calleeNow(made);
    }
    return this.calleeNow(e);
  }
  /** @throws {CompileError} */
  private calleeNow(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const callee: Ref<Expr> = e.callee;
    if (this.ctx.view().blockingRuns.has(e) && callee.kind === "ident") this.blockingRun(callee);
    if (e.optional && callee.kind === "ident" && this.ctx.lookup(callee.name, undefined) !== undefined) {
      const read = this.value(callee);
      const optional = this.optionalCallable(read);
      if (optional !== undefined) return this.optionalCallableCall(e, callee, read as UnionType, optional);
    }
    if (e.optional && callee.kind !== "member") throw unsupported("optional calls", e);
    if (callee.kind === "super") {
      if (this.ctx.st.superCall === undefined || idOfExpr(this.ctx.st.superCall!) !== e.id) throw new CompileError("E0703", "'super(...)' can only be the first statement of a derived class's constructor", e.start, e.end);
      const base = this.cls(this.ctx.typing().rec(this.ctx.st.self!.type).base!);
      const constructor = base.constructor;
      const baseType = base.type;
      this.ctx.types().set(callee, baseType);
      const params = this.ctx.view().arenas.bodyOf(constructor).params;
      if (params.length > 0 && params[params.length - 1]!.rest) {
        const packed = this.packRest(e, e.args, params);
        if (packed !== undefined && packed.kind === "call") return this.superCalled(packed, constructor);
      } else this.refuseSpread(e.args);
      return this.superCalled(e, constructor);
    }
    // A program's own `console` or `print` keeps its meaning.
    const printer = callee.kind === "ident" ? callee.name : callee.kind === "member" && callee.object.kind === "ident" ? callee.object.name : "";
    if (isPrint(callee) && (this.ctx.lookup(printer, undefined) === undefined) && !this.ctx.classes().has(printer) && !this.ctx.byName().has(printer) && !this.ctx.byName().has(`const ${printer}`) && !this.ctx.enums().has(printer)) {
      if (e.optional || (callee.kind === "member" && callee.optional)) throw new CompileError("E0505", `'${printer}' is always there, so it is called without '?.'`, e.start, e.end);
      // `console.assert(condition, ...message)` prints its message only when the condition fails.
      const asserting = callee.kind === "member" && callee.name === "assert";
      if (asserting) {
        if (e.args.length === 0 || e.args[0]!.kind === "spread") throw new CompileError("E0504", "'console.assert' takes a condition, then what to print when it fails", e.start, e.end);
        this.condition(e.args[0]!);
      }
      this.ctx.tables().printCalls.addId(e.id);
      if (callee.kind === "member" && callee.name === "group") this.ctx.tables().consoleGroups.addId(e.id);
      this.shown(e.args, asserting ? 1 : 0);
      this.unformattable(e.args, asserting ? 1 : 0);
      return { type: "void", what: "printing" };
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "console" && CONSOLE_LABELS.has(callee.name) && this.ctx.lookup("console", undefined) === undefined && !this.ctx.classes().has("console") && !this.ctx.byName().has("console") && !this.ctx.byName().has("const console")) {
      return this.consoleCall(e, callee.name);
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Promise" && COMBINERS.includes(callee.name) && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      const combiner = combinerNamed(callee.name);
      if (combiner !== undefined) return this.combined(e, combiner);
    }
    // A static method of a package's class.
    const jsClass = callee.kind === "member" && callee.object.kind === "ident" && (this.ctx.lookup(callee.object.name, undefined) === undefined) ? this.ctx.view().jsClasses.get(callee.object.name) : undefined;
    if (jsClass !== undefined && callee.kind === "member") {
      let found = this.jsStatics(jsClass, callee.name, e);
      if (found[0]!.kind !== "method") throw new CompileError("E0503", `'${callee.name}' is a property of '${jsClass.name}', not a method`, callee.start, callee.end);
      let signatures: Type[][] = [];
      let generic: boolean[] = [];
      for (const x of found) if (x.kind === "method") {
        signatures.push(this.jsParams(x.params));
        generic.push(x.typeParams.length > 0);
      }
      const k = found.length > 1 ? this.jsSignature(e, signatures, generic, `'${jsClass.name}.${callee.name}'`) : 0;
      const m = cloneTypeMember(found[k]!);
      if (m.kind !== "method") throw new CompileError("E0503", `'${callee.name}' is a property of '${jsClass.name}', not a method`, callee.start, callee.end);
      if (m.typeParams.length > 0) throw unsupported("generic methods of a package's types", callee);
      const params = this.jsParams(m.params);
      params.forEach((p) => this.crossing(p, `'${jsClass.name}.${callee.name}' takes a`, e));
      this.jsArgs(e, params, m.params.map((p) => p.optional));
      const returns = m.returns !== undefined ? this.ctx.resolveType(m.returns) : this.ctx.tables().typing.blockType("JsValue");
      const viewed = returns === "void" ? "void" : this.ctx.tables().typing.jsView(returns);
      return { type: this.crossing(viewed, `'${jsClass.name}.${callee.name}' gives a`, e), what: `'${callee.name}'` };
    }
    if (callee.kind === "ident" && TIMER_CALLS.has(callee.name) && (this.ctx.lookup(callee.name, undefined) === undefined) && !this.ctx.byName().has(callee.name)) {
      const timer = this.timerCall(e, callee.name);
      return this.call(timer);
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Promise" && callee.name === "withResolvers" && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      const inner = this.promiseResolvers(e);
      return this.call(inner);
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Promise" && (callee.name === "resolve" || callee.name === "reject") && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      const settled = callee.name === "resolve" ? this.promiseSettled(e, "resolve") : this.promiseSettled(e, "reject");
      return this.call(settled);
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "AbortSignal" && (this.ctx.lookup("AbortSignal", undefined) === undefined) && !this.ctx.classes().has("AbortSignal")) {
      return this.signalStatic(e, callee);
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && (callee.object.name === "TcpListener" || callee.object.name === "TcpStream" || callee.object.name === "UnixListener" || callee.object.name === "UnixStream" || callee.object.name === "UdpSocket") && (this.ctx.lookup(callee.object.name, undefined) === undefined) && !this.ctx.classes().has(callee.object.name)) {
      const which = socketNamed(callee.object.name);
      if (which !== undefined) return this.socketStatic(e, callee, which);
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "FixedArray" && (this.ctx.lookup("FixedArray", undefined) === undefined) && !this.ctx.classes().has("FixedArray")) return this.filled(e, callee);
    const simdNamed = callee.kind === "ident" ? callee.name : callee.kind === "member" && callee.object.kind === "ident" ? callee.object.name : undefined;
    if (simdNamed !== undefined && (SIMD_TYPES.has(simdNamed) || SIMD_MASKS.has(simdNamed)) && (this.ctx.lookup(simdNamed, undefined) === undefined) && !this.ctx.classes().has(simdNamed) && !this.ctx.byName().has(simdNamed)) return this.simdStatic(e, callee, simdNamed);
    if (callee.kind === "ident" && callee.name === "parsePattern" && (this.ctx.lookup("parsePattern", undefined) === undefined) && !this.ctx.byName().has("parsePattern")) return this.parsePattern(e);
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Array" && (this.ctx.lookup("Array", undefined) === undefined) && !this.ctx.classes().has("Array")) return this.arrayStatic(e, callee);
    if (callee.kind === "member" && callee.object.kind === "ident") {
      const typed = typedNamed(callee.object.name);
      if (typed !== undefined && (this.ctx.lookup(callee.object.name, undefined) === undefined) && !this.ctx.classes().has(callee.object.name)) return typed === "Buffer" ? this.bufferStatic(e, callee) : this.typedStatic(e, callee, typed);
    }
    // `u8.fromBase64(s, options?)` and `u8.fromHex(s)`, TC39's Uint8Array statics on the byte type.
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "u8" && callee.name !== "from" && callee.name !== "saturate" && (this.ctx.lookup("u8", undefined) === undefined) && !this.ctx.byName().has("u8") && !this.ctx.byName().has("const u8")) {
      const helper = Object.keys(BYTE_DECODERS).includes(callee.name) ? BYTE_DECODERS[callee.name] : undefined;
      if (helper === undefined) throw new CompileError("E0502", `'u8' has no static '${callee.name}'; decode text into a 'u8[]' with 'u8.fromBase64' or 'u8.fromHex'`, callee.start, callee.end);
      if (callee.optional || e.optional) throw new CompileError("E0505", `'u8.${callee.name}' is always there, so it is called without '?.'`, e.start, e.end);
      if (e.typeArgs.length > 0) throw new CompileError("E0106", `'u8.${callee.name}' takes no type arguments`, e.start, e.end);
      const most: usize = callee.name === "fromBase64" ? 2 : 1;
      if (e.args.length < 1 || e.args.length > most) throw new CompileError("E0504", most === 1 ? "'u8.fromHex' takes one string of hex digits" : "'u8.fromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'", e.start, e.end);
      const named: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: helper, start: callee.start, end: callee.end };
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, { ...e, callee: named });
      return this.callMade(made);
    }
    if (callee.kind === "ident" && callee.name === "__htmlAttrs" && (this.ctx.lookup("__htmlAttrs", undefined) === undefined) && !this.ctx.byName().has("__htmlAttrs")) return this.htmlAttrs(e);
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Object" && (this.ctx.lookup("Object", undefined) === undefined) && !this.ctx.classes().has("Object") && !this.ctx.byName().has("Object") && !this.ctx.byName().has("const Object") && !this.ctx.enums().has("Object")) return this.objectStatic(e, callee);
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "BigInt" && (callee.name === "asIntN" || callee.name === "asUintN") && (this.ctx.lookup("BigInt", undefined) === undefined) && !this.ctx.classes().has("BigInt") && !this.ctx.byName().has("BigInt") && !this.ctx.byName().has("const BigInt")) return this.bigWrap(e, callee);
    if (callee.kind === "member" && this.isString(callee.object)) return this.stringStatic(e, callee);
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Rc" && (this.ctx.lookup("Rc", undefined) === undefined) && !this.ctx.classes().has("Rc") && !this.ctx.byName().has("Rc")) return this.ptrEq(e, callee);
    if (callee.kind === "member" && this.isNumberGlobal(callee.object) && NUMBER_PREDICATES[callee.name] !== undefined) return this.numberPredicate(e, callee);
    if (callee.kind === "member" && this.isMath(callee.object)) {
      if (callee.optional || e.optional) throw new CompileError("E0505", "'Math' is always there, so its functions are called without '?.'", e.start, e.end);
      return this.mathCall(e, callee.name);
    }
    const clock = this.clockOf(callee);
    if (clock !== undefined) {
      if (e.optional || (callee.kind === "member" && callee.optional)) throw new CompileError("E0505", `'${clock.split(".")[0]}' is always there, so '${clock}()' is called without '?.'`, e.start, e.end);
      if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${clock}' takes no type arguments`, e.start, e.end);
      if (e.args.length > 0) throw new CompileError("E0504", `'${clock}' takes no arguments`, e.start, e.end);
      this.ctx.tables().clocks.setId(e.id, clock);
      const type: Type = clock === "Date.now" ? "i64" : "f64";
      return { type, what: `'${clock}'` };
    }
    const json = this.jsonOf(callee);
    if (json !== undefined && (e.optional || (callee.kind === "member" && callee.optional))) throw new CompileError("E0505", "'JSON' is always there, so its functions are called without '?.'", e.start, e.end);
    if (json === "stringify") return this.stringify(e);
    if (json === "parse") return this.jsonParse(e);
    if (callee.kind === "member" && callee.object.kind === "ident" && (callee.name === "from" || callee.name === "saturate")) {
      const target = integerNamed(callee.object.name);
      if (target !== undefined && this.unhidden(callee.object.name)) return this.integerConversion(e, callee, target);
    }
    const parser = this.parserOf(callee);
    if (parser !== undefined && (e.optional || (callee.kind === "member" && callee.optional))) throw new CompileError("E0505", `'${parser}' is always there, so it is called without '?.'`, e.start, e.end);
    if (parser !== undefined) return this.parse(e, parser);
    if (callee.kind === "ident" && PANICS[callee.name] !== undefined && this.unhidden(callee.name)) return this.explicitPanic(e, callee.name);
    if (callee.kind === "ident" && callee.name === "assert" && (e.start >= STD_BASE || ((this.ctx.lookup("assert", undefined) === undefined) && !this.ctx.classes().has("assert") && !this.ctx.byName().has("assert") && !this.ctx.byName().has("const assert")))) return this.assertion(e);
    // `new Array(n).fill(x)`: n copies of x, the only form `new Array(n)` takes.
    if (callee.kind === "member" && callee.name === "fill" && callee.object.kind === "new" && callee.object.callee.kind === "ident" && callee.object.callee.name === "Array" && (this.ctx.lookup("Array", undefined) === undefined) && !this.ctx.classes().has("Array")) {
      const made: Ref<Extract<Expr, { kind: "new" }>> = callee.object;
      if (e.typeArgs.length > 0) throw new CompileError("E0106", "'fill' takes no type argument; write the element type on the array, as in 'new Array<u8>(n).fill(0)'", e.start, e.end);
      if (made.args === undefined || made.args.length !== 1 || e.args.length !== 1) throw new CompileError("E0504", "'new Array(n).fill(x)' makes n copies of x; it takes one length and one value", e.start, e.end);
      const n: Ref<Expr> = made.args![0]!;
      const x: Ref<Expr> = e.args[0]!;
      const calleeId = nextId(this.ctx.tables().ids);
      const length = this.arrayLength(n, true);
      const named: Expr = { id: calleeId, kind: "ident", name: "array filled", start: callee.start, end: callee.end };
      const tables = this.ctx.tables();
      const filled = tables.rewrites.replace(e, { ...e, callee: named, args: [length, cloneExpr(x)], typeArgs: cloneTypeNodes(made.typeArgs) });
      this.ctx.tables().fills.addId(filled.id);
      return this.callMade(filled);
    }
    // The rewritten fill, checked again in each generic instance: what the prelude can't do with
    // the value is said at the value, not inside the prelude.
    if (this.ctx.view().fills.has(e) && !this.ctx.view().filling.has(e)) {
      const x: Ref<Expr> = e.args[1]!;
      this.ctx.tables().filling.addId(e.id);
      let result: { type: Type; what: string } | undefined = undefined;
      try {
        result = this.call(e);
      } catch (err) {
        if (err instanceof CompileError && err.start >= STD_BASE) throw new CompileError(err.code, `'new Array(n).fill(x)' can't be made from this value: ${err.message}`, x.start, x.end);
        throw err;
      } finally {
        this.ctx.tables().filling.delete(e);
      }
      // Every slot would hold a clone, and a clone of a reference is another reference.
      if (result !== undefined && this.holdsRefArray(result.type)) throw unsupported("arrays filled with references", x);
      const given = this.ctx.held().types.get(x)!;
      const t = this.ctx.tables().typing.lower(given);
      if (typeof t !== "string" && this.ctx.typing().kindOf(t) === "generator") throw new CompileError("E0213", "'new Array(n).fill(x)' puts a clone of x in every slot, and a generator can't be cloned: it runs once", x.start, x.end);
      this.clonable(t, { start: x.start, end: x.end });
      return result!;
    }
    // A length the user wrote, an `i64` or a `usize`; a fill's panics when negative, as JavaScript throws.
    if (callee.kind === "ident" && callee.name === "fill length") {
      const t = this.read(e.args[0]!);
      if (t !== "i64" && t !== "usize") throw new CompileError("E0504", `an array's length is an 'i64' or a 'usize', not '${this.ctx.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
      return { type: "i64", what: "an array length" };
    }
    // `super.m(...)` the bases don't declare runs on the Map or Set the class embeds.
    if (callee.kind === "member" && callee.object.kind === "super" && this.superDelegated(callee.name)) {
      const through = this.throughEmbedded(callee);
      const made = this.become(e, { ...e, callee: through });
      return this.callMade(made);
    }
    // The receiver is checked once, however its call is resolved.
    const receiver = callee.kind === "member" ? this.receiverType(callee) : undefined;
    // A method a class extending Map or Set doesn't declare is the embedded collection's.
    if (callee.kind === "member" && this.delegated(receiver, callee.name)) {
      const through = this.throughEmbedded(callee);
      const made = this.become(e, { ...e, callee: through });
      return this.callMade(made);
    }
    if (callee.kind === "member" && callee.name === "clone" && receiver !== undefined && this.copies(receiver)) return this.cloned(e, callee, receiver);
    if (callee.kind === "member" && receiver !== undefined && stringLike(this.ctx.tables().typing, receiver)) return this.stringCall(e, callee, receiver);
    // A bigint's digits, in base 10 or the radix given.
    if (callee.kind === "member" && receiver === "bigint") {
      if (callee.name !== "toString") throw new CompileError("E0502", `'bigint' has no method '${callee.name}'`, callee.start, callee.end);
      if (e.args.length > 1) throw new CompileError("E0504", "'toString' takes at most a radix", e.start, e.end);
      if (e.args.length > 0) {
        const radix = this.value(e.args[0]!);
        this.coerce(e.args[0]!, radix, "i64", "a radix is an 'i64' from 2 to 36");
      }
      return { type: "string", what: "'toString'" };
    }
    if (callee.kind === "member" && receiver !== undefined && this.isArray(receiver)) return this.arrayCall(e, callee, receiver);
    const recv = this.recOf(receiver);
    if (callee.kind === "member" && recv?.kind === "map" && recv.dict === true && callee.name !== "clone" && !this.ctx.view().dictCalls.has(e)) {
      throw new CompileError("E0502", `a dictionary has no methods, as a plain object has none; its keys are read as properties, like '${this.placeText(callee.object)}[k]'`, callee.start, callee.end);
    }
    if (callee.kind === "member" && recv?.kind === "map" && callee.name !== "clone") {
      const result = this.mapCall(e, callee, receiver as MapType);
      // A class extending Map or Set gets itself back from `set` and `add`, as JavaScript's
      // `this`: the collection is its first field, so a pointer to one points at the other.
      const holder = callee.object.kind === "member" && callee.object.name === EMBEDDED ? cloneExpr(callee.object.object) : undefined;
      if (holder === undefined || (callee.name !== "set" && callee.name !== "add")) return result;
      this.borrowsAt(e, [cloneExpr(holder)]);
      const held = this.ctx.held().types.get(holder)!;
      const embedding = this.isRefType(held) ? this.ctx.typing().rec(held).to : held;
      return { type: this.ctx.tables().typing.refType(embedding, true), what: result.what };
    }
    if (callee.kind === "member" && receiver !== undefined) {
      const yields = this.ctx.typing().yieldsOf(receiver);
      if (yields !== undefined) return this.generatorCall(e, callee, receiver, yields);
      const awaits = this.ctx.typing().yieldsOf(receiver, true);
      if (awaits !== undefined && recv?.kind !== "dyn") return this.generatorCall(e, callee, receiver, awaits, true);
    }
    if (callee.kind === "member" && recv?.kind === "pointer") return this.pointerCall(e, callee, receiver as PointerType);
    if (callee.kind === "member" && recv?.kind === "interior") return this.interiorCall(e, callee, receiver as InteriorType);
    if (callee.kind === "member" && recv?.kind === "shared") return this.sharedCall(e, callee, receiver as SharedType);
    if (callee.kind === "member" && recv?.kind === "block") return this.blockCall(e, callee, receiver as BlockType);
    if (callee.kind === "member" && recv?.kind === "handle" && callee.name !== "clone") return this.handleCall(e, callee, receiver as HandleType);
    if (callee.kind === "member" && callee.name !== "clone" && recv?.kind === "dyn") return this.dynCall(e, callee, receiver as DynType);
    if (callee.kind === "ident" && callee.name === "shared" && (this.ctx.lookup(callee.name, undefined) === undefined) && !this.ctx.byName().has("shared")) return this.sharedNew(e);
    if (callee.kind === "member" && callee.name === "toString" && receiver !== undefined && isNumeric(this.ctx.tables().typing.lower(receiver))) return this.numberText(e);
    if (callee.kind === "member" && callee.name === "toFixed" && receiver !== undefined && isNumeric(this.ctx.tables().typing.lower(receiver))) return this.toFixed(e);
    if (callee.kind === "member" && receiver !== undefined) {
      const lowered = this.ctx.tables().typing.lower(receiver);
      if (isInteger(lowered) && integerMethod(callee.name) !== undefined) return this.integerCall(e, callee, lowered as Integer);
    }
    const rx = receiver === undefined ? undefined : this.asRegex(receiver);
    if (callee.kind === "member" && rx !== undefined) {
      const other = this.ctx.tables().typing.lower(receiver!) !== rx;
      return this.regexCall(e, callee, rx, other);
    }
    const lowered = receiver !== undefined ? this.ctx.tables().typing.lower(receiver) : undefined;
    const vector = callee.kind === "member" && lowered !== undefined ? this.ctx.typing().simd(lowered) : undefined;
    if (callee.kind === "member" && vector !== undefined) return this.simdMethod(e, callee, lowered!, vector);
    if (callee.kind === "member" && receiver !== undefined && this.isFixed(receiver)) {
      throw new CompileError("E0502", `a FixedArray has no method '${callee.name}' yet; loop over it with 'for...of', or read 'length'`, callee.start, callee.end);
    }
    // A field holding a stored callable, through an object-typed parameter's bound too.
    const bound = recv?.kind === "param" ? this.recOf(recv.bound) : undefined;
    if (callee.kind === "member" && bound?.kind === "object") {
      const stored = this.ctx.typing().field(bound.kind === "object" ? (this.ctx.typing().rec(receiver as ParamType).bound as ObjectType) : (receiver as ObjectType), callee.name);
      const held = (stored === undefined ? undefined : this.heldBy(stored.type));
      if (held !== undefined && this.isCallable(held)) return this.callableCall(e, callee, held as DynType);
      const optional = held !== undefined ? this.recOf(held) : undefined;
      if (optional !== undefined && optional.kind === "union" && optional.members.some((m) => this.isCallable(m))) return this.optionalFieldCall(e, callee);
    }
    if (callee.kind === "member" && (recv?.kind === "param" || recv?.kind === "interface")) {
      return this.traitCall(e, callee, receiver as InterfaceType | ParamType);
    }
    // A nested function's call of itself comes before any outer name it shares.
    const itself = callee.kind === "ident" ? this.ctx.selfCall(e) : undefined;
    if (itself !== undefined) return itself;
    if (callee.kind === "ident") {
      const nested = this.nestedFunction(callee.name);
      if (nested !== undefined) return this.nestedCall(e, callee, nested);
    }
    // A local generic function is called as the generic function it was lifted to, and a generic
    // function value read from a name or a field as the function it names.
    let lifted: BodyId | undefined = undefined;
    if (callee.kind === "ident") {
      const local = this.localGeneric(callee.name);
      if (local !== undefined) lifted = local.bodyId;
    }
    if (lifted === undefined) {
      const target = this.genericTarget(callee, receiver);
      if (target !== undefined) lifted = target.bodyId;
    }
    if (callee.kind === "ident" && lifted === undefined && this.ctx.lookup(callee.name, undefined) !== undefined) return this.closureCall(e, callee);
    // A field holding a stored callable, `this.onClick(e)`, when no method has that name.
    if (callee.kind === "member" && receiver !== undefined && (recv?.kind === "class" || recv?.kind === "object")) {
      const stored = this.ctx.typing().field(receiver as ClassType | ObjectType, callee.name);
      const storedType = stored === undefined ? undefined : stored.type;
      const method = recv.kind === "class" && this.inheritedOf(receiver as ClassType, "methods", callee.name) !== undefined;
      const held = (storedType === undefined ? undefined : this.heldBy(storedType));
      if (held !== undefined && !method && this.isCallable(held)) return this.callableCall(e, callee, held as DynType);
      // An optional one narrowed to present, after `if (o.onClick !== undefined)`.
      const optional = held !== undefined && !method ? this.recOf(held) : undefined;
      if (optional !== undefined && optional.kind === "union" && optional.members.some((m) => this.isCallable(m))) return this.optionalFieldCall(e, callee);
    }
    if (callee.kind !== "ident" && callee.kind !== "member") {
      const given = this.value(callee);
      const held = this.heldBy(given)!;
      if (this.isCallable(held)) return this.callableCall(e, callee, held as DynType);
      if (typeof held !== "string" && this.ctx.typing().kindOf(held) === "closure") return this.closureCall(e, callee, given);
    }
    // `Shape.Circle(1.5)` builds a variant from its payload.
    const named = callee.kind === "member" && callee.object.kind === "ident" && (this.ctx.lookup(callee.object.name, undefined) === undefined) ? this.ctx.enums().get(callee.object.name) : undefined;
    if (named !== undefined && named.data !== undefined && callee.kind === "member") {
      const ahead = this.expectedVariant(callee, named);
      if (ahead !== undefined) {
        for (let i: usize = 0; i < e.args.length; i++) {
          const fields = this.ctx.typing().rec(ahead).fields;
          if (i < fields.length) {
            const wanted = fields[i]!.type;
            this.expect(e.args[i]!, wanted);
          }
        }
      }
      let given: Type[] = [];
      for (const a of e.args) given.push(this.value(a));
      const v = this.variant(callee, named, false, [...given], cloneTypeNodes(e.typeArgs));
      if (e.args.length !== this.ctx.typing().rec(v).fields.length) {
        throw new CompileError("E0501", `'${this.ctx.typing().rec(v).name}' holds ${this.ctx.typing().rec(v).fields.length} value${this.ctx.typing().rec(v).fields.length === 1 ? "" : "s"}, but ${e.args.length} ${e.args.length === 1 ? "was" : "were"} given`, e.start, e.end);
      }
      for (let i: usize = 0; i < e.args.length; i++) {
        const t = given[i]!;
        const held = this.ctx.typing().rec(v).fields[i]!.type;
        this.coerce(e.args[i]!, t, held, `argument of type '${this.ctx.typing().show(t)}' is not assignable to '${this.ctx.typing().rec(v).name}', which holds '${this.ctx.typing().show(held)}'`);
      }
      this.ctx.types().set(callee, v);
      return { type: v, what: `'${this.ctx.typing().rec(v).name}'` };
    }
    // `ptrOf(r)` and `mutPtrOf(m)`: a raw pointer to what a reference, or a place, holds. Making
    // one is safe; the borrow lasts only for the call.
    if (callee.kind === "ident" && (callee.name === "ptrOf" || callee.name === "mutPtrOf") && !this.ctx.byName().has(callee.name)) {
      const mutable = callee.name === "mutPtrOf";
      if (e.args.length !== 1) throw new CompileError("E0504", `'${callee.name}' takes 1 argument`, e.start, e.end);
      const a: Ref<Expr> = e.args[0]!;
      const t = this.value(a);
      // A type parameter may stand for a reference in one instance and a value in another, and
      // the two point at different things.
      if (typeof t !== "string" && this.ctx.typing().kindOf(t) === "param") throw unsupported(`'${callee.name}' calls on values whose type is a type parameter`, { start: a.start, end: a.end });
      if (this.isRefType(t)) {
        if (mutable && !this.ctx.typing().rec(t).mutable) throw new CompileError("E1006", "'mutPtrOf' needs a 'Mut' reference, or a place that may change", a.start, a.end);
        const pointee = this.ctx.typing().rec(t).to;
        return { type: this.ctx.tables().typing.pointerType(pointee, mutable), what: `'${callee.name}'` };
      }
      if (!this.place(a)) throw new CompileError("E1006", `'${callee.name}' needs a variable or a field to point at; a temporary is gone once its statement ends`, a.start, a.end);
      if (mutable) this.changeable(a, "point mutably at");
      const lent = this.ctx.tables().typing.refType(t, mutable);
      this.coerce(a, t, lent, "");
      return { type: this.ctx.tables().typing.pointerType(t, mutable), what: `'${callee.name}'` };
    }
    // The literal classes a program's JSX writes, checked against the stylesheet fish.toml names.
    if (callee.kind === "ident" && (callee.name === "__htmlOf" || callee.name === "__htmlClass") && e.start < STD_BASE && this.ctx.tables().css !== undefined && stdModuleAt(this.ctx.tables().files, e.start) === undefined) this.cssChecked(cloneExpr(e));
    // `Html.stylesheet()`'s text, shaken to those classes while compiling.
    if (callee.kind === "ident" && callee.name === "__htmlStylesheet" && e.start >= STD_BASE && e.args.length === 0) return { type: "string", what: "'__htmlStylesheet'" };
    // `spawn(p)`: the future runs as a task of its own, on any thread, and its handle awaits it.
    // The std library's code calls the built-ins, whatever a program names its own functions.
    const inStd = e.start >= STD_BASE;
    // `spawnBlocking(f)` is `spawn(async () => f())` with the task polled on the blocking pool, so
    // f may block or compute for long without holding up the async workers. An `f` that is neither
    // an arrow nor a name is made here, on the caller's thread, as `f |> spawn(async () => %())`.
    if (callee.kind === "ident" && callee.name === "spawnBlocking" && (!this.ctx.byName().has("spawnBlocking") || inStd)) {
      if (!this.ctx.st.async) throw new CompileError("E0301", "'spawnBlocking' can only be used inside an 'async' function, where the runtime is running", callee.start, callee.end);
      if (e.args.length !== 1) throw new CompileError("E0305", "'spawnBlocking' takes the function to run, like 'spawnBlocking(() => hash(data))'", e.start, e.end);
      const f: Ref<Expr> = e.args[0]!;
      if (f.kind === "arrow" && f.async) throw new CompileError("E0305", "'spawnBlocking' runs a synchronous function on a thread of its own; run async work with 'spawn' instead", f.start, f.end);
      if (f.kind === "arrow" && f.params.length > 0) throw new CompileError("E0305", "'spawnBlocking' calls its function with no arguments, so it can't take parameters; capture what it needs instead", f.start, f.end);
      const made = f.kind !== "arrow" && f.kind !== "ident";
      const fn: Expr = made ? { id: nextId(this.ctx.tables().ids), kind: "topic", start: f.start, end: f.end } : cloneExpr(f);
      const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: fn, typeArgs: [], args: [], optional: false, start: f.start, end: f.end };
      if (f.kind !== "arrow") this.ctx.tables().blockingRuns.addId(run.id);
      this.ctx.tables().blockingTasks.add(f.start);
      const arrow: Expr = { id: nextId(this.ctx.tables().ids), kind: "arrow", move: false, async: true, typeParams: [], params: [], returnType: undefined, body: run, start: f.start, end: f.end };
      const task: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(arrow), typeArgs: [], args: [], optional: false, start: f.start, end: f.end };
      const spawned: Expr = made ? { id: nextId(this.ctx.tables().ids), kind: "pipe", value: cloneExpr(f), body: task, start: f.start, end: f.end } : arrow;
      const blocking: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "blocking spawn", start: callee.start, end: callee.end };
      const later = this.ctx.tables();
      const replaced = later.rewrites.replace(e, { ...e, callee: blocking, args: [spawned] });
      return this.callMade(replaced);
    }
    // std's `timer spawn` is `spawn` with the task's first poll run at once; `blocking spawn` is
    // what `spawnBlocking` becomes.
    const spawning = callee.kind === "ident" && callee.name === "blocking spawn" ? "spawnBlocking" : "spawn";
    if (callee.kind === "ident" && ((callee.name === "spawn" && (!this.ctx.byName().has("spawn") || inStd)) || (callee.name === "timer spawn" && inStd) || callee.name === "blocking spawn")) {
      if (!this.ctx.st.async && !(spawning === "spawn" && this.ctx.library())) throw new CompileError("E0301", "'spawn' can only be used inside an 'async' function, where the runtime is running", callee.start, callee.end);
      if (e.args.length !== 1) throw new CompileError("E0305", "'spawn' takes the Promise to run, like 'spawn(save(user))'", e.start, e.end);
      // `spawn(async () => ...)` runs the arrow's body as the task: its call is what is spawned.
      const given: Ref<Expr> = e.args[0]!;
      if (given.kind === "arrow" && given.async && given.params.length === 0) {
        const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(given), typeArgs: [], args: [], optional: false, start: given.start, end: given.end };
        const then = this.ctx.tables();
        const made = then.rewrites.replace(e, { ...e, args: [run] });
        if (made.kind === "call") return this.spawnOf(made, spawning);
      }
      return this.spawnOf(e, spawning);
    }
    if (callee.kind === "ident" && callee.name === "taskGroup" && !this.ctx.byName().has("taskGroup") && (this.ctx.lookup("taskGroup", undefined) === undefined)) return this.taskGroup(e);
    // The group a `taskGroup` call hands its closure.
    if (callee.kind === "ident" && callee.name === "task group") {
      if (e.args.length === 1) {
        this.expect(e.args[0]!, "i64");
        const n = this.value(e.args[0]!);
        this.coerce(e.args[0]!, n, "i64", `'maxConcurrent' is an 'i64', not '${this.ctx.typing().show(n)}'`);
      }
      return { type: this.ctx.tables().typing.blockType("TaskGroup"), what: "'taskGroup'" };
    }
    // `sleep(ms)`: a future done once that many milliseconds have passed, holding no thread.
    if (callee.kind === "ident" && callee.name === "sleep" && (!this.ctx.byName().has("sleep") || inStd)) {
      if (e.args.length !== 1 && e.args.length !== 2) throw new CompileError("E0504", "'sleep' takes how many milliseconds to wait, like 'sleep(250)', and may take an AbortSignal", e.start, e.end);
      this.expect(e.args[0]!, "i64");
      const t = this.value(e.args[0]!);
      this.coerce(e.args[0]!, t, "i64", `'sleep' takes milliseconds as an 'i64', not '${this.ctx.typing().show(t)}'`);
      if (e.args.length === 1) return { type: SLEEP, what: "'sleep'" };
      this.signalArgument(e.args[1]!, "'sleep'");
      const abort = this.abortError();
      return { type: this.ctx.tables().typing.leafFuture("sleep", "void", abort, true), what: "'sleep'" };
    }
    // `fileRead(path)` and `fileWrite(path, bytes)`: the futures std:fs/promises is written over,
    // each a job on the runtime's blocking pool.
    if (callee.kind === "ident" && (callee.name === "fileRead" || callee.name === "fileWrite") && (inStd || stdModuleAt(this.ctx.tables().files, e.start) !== undefined)) {
      const reading = callee.name === "fileRead";
      if (e.args.length !== (reading ? 1 : 2)) throw new CompileError("E0504", `'${callee.name}' takes ${reading ? "a path" : "a path and the bytes"}`, e.start, e.end);
      const path = this.value(e.args[0]!);
      this.coerce(e.args[0]!, path, "string", `a path is a 'string', not '${this.ctx.typing().show(path)}'`);
      if (!reading) {
        const bytes = this.value(e.args[1]!);
        const wanted = this.ctx.tables().typing.arrayType("u8");
        this.coerce(e.args[1]!, bytes, wanted, `the bytes are a 'u8[]', not '${this.ctx.typing().show(bytes)}'`);
      }
      this.ctx.tables().fileCalls.addId(e.id);
      const io = this.ioError();
      return { type: this.ctx.tables().typing.leafFuture(reading ? "readFile" : "writeFile", "void", io), what: `'${callee.name}'` };
    }
    // The blocking calls std:fs is written over, as `fileReadSync(path)`, run on the calling
    // thread.
    const sync = callee.kind === "ident" && (inStd || stdModuleAt(this.ctx.tables().files, e.start) !== undefined) ? syncFileSignatures(this.ctx.tables().typing)[callee.name] : undefined;
    if (sync !== undefined) {
      const params = sync[0];
      const returns = sync[1];
      const throws = sync[2];
      const name = callee.kind === "ident" ? callee.name : "";
      if (e.args.length !== params.length) throw new CompileError("E0504", `'${name}' takes ${params.length} argument${params.length === 1 ? "" : "s"}`, e.start, e.end);
      for (let i: usize = 0; i < e.args.length; i++) {
        const t = this.value(e.args[i]!);
        this.coerceAs(e.args[i]!, t, params[i]!, "argument of type ", " is not assignable to parameter of type ", "");
      }
      if (throws) {
        const error = this.ioError();
        this.ctx.raise(e, error, `'${name}'`);
      }
      this.ctx.tables().syncFileCalls.setId(e.id, name);
      return { type: returns, what: `'${name}'` };
    }
    // The std's timers: `timerSet(callback, ms, repeat, loop)` hands a callable to the runtime,
    // starting the timer task `loop` once; `timerNext()` waits for the next one due, and
    // `timerClear(id)` drops one.
    if (callee.kind === "ident" && (inStd || this.ctx.view().timerSets.has(e)) && (callee.name === "timerSet" || callee.name === "timerNext" || callee.name === "timerClear")) {
      this.ctx.tables().timerCalls.setId(e.id, callee.name === "timerNext" ? "timerNext" : callee.name === "timerClear" ? "timerClear" : "timerSet");
      const callback = this.ctx.tables().typing.timerCallback();
      if (callee.name === "timerNext") return { type: this.ctx.tables().typing.leafFuture("timerNext", callback), what: "'timerNext'" };
      if (callee.name === "timerClear") {
        this.coerceValue(e.args[0]!, "i64", "a timer's id is an 'i64'");
        return { type: "void", what: "'timerClear'" };
      }
      this.expect(e.args[0]!, callback);
      this.coerceValue(e.args[0]!, callback, "a timer runs an async function");
      const delay = this.value(e.args[1]!);
      this.coerce(e.args[1]!, delay, "i64", `a delay is milliseconds as an 'i64', not '${this.ctx.typing().show(delay)}'`);
      this.coerceValue(e.args[2]!, "boolean", "whether it repeats is a 'boolean'");
      this.value(e.args[3]!);
      return { type: "i64", what: "'timerSet'" };
    }
    if (callee.kind === "ident" && callee.name === "jsEvaluate" && stdModuleAt(this.ctx.tables().files, e.start) === "std:engine") {
      this.coerceValue(e.args[0]!, "string", "a module's source is a 'string'");
      this.ctx.tables().jsEvaluations.addId(e.id);
      return { type: this.ctx.tables().typing.blockType("JsValue"), what: "'jsEvaluate'" };
    }
    // `yieldNow()`: a future that is pending once, letting other tasks run.
    if (callee.kind === "ident" && callee.name === "yieldNow" && (!this.ctx.byName().has("yieldNow") || inStd)) {
      if (e.args.length > 0) throw new CompileError("E0504", "'yieldNow' takes no arguments", e.start, e.end);
      return { type: YIELD_NOW, what: "'yieldNow'" };
    }
    // `cString(s)`: a pointer to a NUL-terminated copy of `s` for C, which the enclosing block
    // owns and frees when it ends.
    if (callee.kind === "ident" && callee.name === "cString" && !this.ctx.byName().has("cString")) {
      if (e.args.length !== 1) throw new CompileError("E1006", "'cString' takes 1 argument", e.start, e.end);
      if (this.ctx.st.generator) throw unsupported("'cString' inside generators", { start: callee.start, end: callee.end });
      if (this.ctx.st.async) throw unsupported("'cString' inside async functions", { start: callee.start, end: callee.end });
      const t = this.value(e.args[0]!);
      this.coerce(e.args[0]!, t, "string", `'cString' takes a string, not '${this.ctx.typing().show(t)}'`);
      return { type: this.ctx.tables().typing.pointerType("u8", false), what: "'cString'" };
    }
    // `copyFrom(p, n)`: an array of its own holding a copy of the `n` elements at `p`. `viewFrom(p,
    // n)`: those elements read where they are, as an array borrowed for as long as the variable
    // holding `p`, which nothing frees.
    if (callee.kind === "ident" && (callee.name === "copyFrom" || callee.name === "viewFrom") && this.ctx.lookup(callee.name, undefined) === undefined && !this.ctx.byName().has(callee.name)) {
      const name = callee.name;
      this.needsUnsafe(`'${name}'`, { start: callee.start, end: callee.end }, "the compiler can't check that the pointer points at that many elements");
      if (e.args.length !== 2) throw new CompileError("E1006", `'${name}' takes a pointer and a count of elements, like '${name}(p, n)'`, e.start, e.end);
      const pointer: Ref<Expr> = e.args[0]!;
      const count: Ref<Expr> = e.args[1]!;
      const p = this.value(pointer);
      if (this.kindOf(p) !== "pointer") throw new CompileError("E1006", `'${name}' takes a raw pointer like 'Ptr<u8>' first, not '${this.ctx.typing().show(p)}'`, pointer.start, pointer.end);
      const element = this.ctx.typing().rec(p as PointerType).to;
      const r = this.recOf(element);
      const laidOut = isNumeric(element) || element === "boolean" || r?.kind === "pointer" || (r?.kind === "class" && r.c === true);
      if (!laidOut) throw new CompileError("E1006", `'${name}' reads elements as C lays them out: numbers, booleans, raw pointers and '@c' structs, not '${this.ctx.typing().show(element)}'`, pointer.start, pointer.end);
      const n = this.value(count);
      this.coerce(count, n, "usize", `'${name}' takes its count of elements as a 'usize', not '${this.ctx.typing().show(n)}'`);
      const array = this.ctx.tables().typing.arrayType(element);
      if (name === "copyFrom") return { type: array, what: "'copyFrom'" };
      if (!this.place(pointer)) throw new CompileError("E1006", "'viewFrom' borrows the variable holding its pointer, for as long as the view is used; put the pointer in a variable first", pointer.start, pointer.end);
      this.borrowsAt(e, [cloneExpr(pointer)]);
      return { type: this.ctx.tables().typing.refType(array, false), what: "'viewFrom'" };
    }
    // `fromCString(p)`: a new string from a C string's bytes, read up to its NUL.
    if (callee.kind === "ident" && callee.name === "fromCString" && !this.ctx.byName().has("fromCString")) {
      this.needsUnsafe("'fromCString'", { start: callee.start, end: callee.end });
      if (e.args.length !== 1) throw new CompileError("E1006", "'fromCString' takes 1 argument", e.start, e.end);
      const want = this.ctx.tables().typing.pointerType("u8", false);
      const t = this.value(e.args[0]!);
      this.coerce(e.args[0]!, t, want, `'fromCString' takes a 'Ptr<u8>', not '${this.ctx.typing().show(t)}'`);
      return { type: "string", what: "'fromCString'" };
    }
    // The time as an HTTP Date header gives it, for the std HTTP server alone.
    if (callee.kind === "ident" && callee.name === "httpDate" && e.start >= STD_BASE && e.args.length === 0) return { type: "string", what: "'httpDate'" };
    // Removes serve's socket file once it stops listening.
    if (callee.kind === "ident" && callee.name === "unixUnlink" && e.start >= STD_BASE && e.args.length === 1) {
      this.value(e.args[0]!);
      return { type: "void", what: "'unixUnlink'" };
    }
    // A Map key's hash, for std's ConcurrentMap to pick a shard by.
    if (callee.kind === "ident" && callee.name === "__keyHash" && e.start >= STD_BASE && e.args.length === 1) {
      this.value(e.args[0]!);
      return { type: "u64", what: "'__keyHash'" };
    }
    // Milliseconds on a clock that only goes forward, for the std HTTP server's deadlines.
    if (callee.kind === "ident" && callee.name === "nowMs" && e.start >= STD_BASE && e.args.length === 0) return { type: "i64", what: "'nowMs'" };
    // The signal the first SIGINT or SIGTERM aborts, for std:process's 'shutdown' and the HTTP server.
    if (callee.kind === "ident" && callee.name === "shutdownSignal" && (e.start >= STD_BASE || stdModuleAt(this.ctx.tables().files, e.start) !== undefined) && e.args.length === 0) return { type: this.ctx.tables().typing.blockType("AbortSignal"), what: "'shutdownSignal'" };
    // The signal a request budget of the std HTTP server's aborts when a limit goes over.
    if (callee.kind === "ident" && callee.name === "__budgetSignal" && e.start >= STD_BASE && e.args.length === 1) {
      this.value(e.args[0]!);
      return { type: this.ctx.tables().typing.blockType("AbortSignal"), what: "'__budgetSignal'" };
    }
    // The UTF-8 conversions behind the prelude's TextEncoder and TextDecoder, which only they call.
    if (callee.kind === "ident" && (callee.name === "utf8Encode" || callee.name === "utf8Decode") && this.ctx.st.owner !== undefined && this.ctx.typing().rec(this.ctx.st.owner!).name === (callee.name === "utf8Encode" ? "TextEncoder" : "TextDecoder")) {
      this.value(e.args[0]!);
      const type: Type = callee.name === "utf8Encode" ? this.ctx.tables().typing.arrayType("u8") : "string";
      return { type, what: `'${callee.name}'` };
    }
    // `lazy(() => ...)` makes a top-level const; anywhere else, a value is simply computed in place.
    if (callee.kind === "ident" && callee.name === "lazy" && this.ctx.lookup("lazy", undefined) === undefined && !this.ctx.byName().has("lazy") && !this.ctx.byName().has("const lazy") && !this.ctx.byName().has("lazy lazy")) {
      throw new CompileError("E0801", "'lazy' makes a top-level const initialised on its first use, as in 'const config = lazy(() => load())'", e.start, e.end);
    }
    // `sizeOf<T>()` and `alignOf<T>()`: T's size and alignment in bytes as laid out, which codegen
    // bakes in. The type measured is kept as the callee's, where codegen and comptime read it.
    if (callee.kind === "ident" && (callee.name === "sizeOf" || callee.name === "alignOf") && this.ctx.lookup(callee.name, undefined) === undefined && !this.ctx.byName().has(callee.name) && !this.ctx.byName().has(`const ${callee.name}`)) {
      if (e.typeArgs.length !== 1 || e.args.length > 0) throw new CompileError("E0504", `'${callee.name}' takes the type it measures and no arguments, like '${callee.name}<i64>()'`, e.start, e.end);
      const measured = this.ctx.resolveType(e.typeArgs[0]!);
      if (this.kindOf(measured) === "interface") throw new CompileError("E0504", `'${this.ctx.typing().show(measured)}' is an interface, which describes values rather than being laid out, so it has no ${callee.name === "sizeOf" ? "size" : "alignment"}`, e.typeArgs[0]!.start, e.typeArgs[0]!.end);
      this.ctx.types().set(callee, measured);
      return { type: "usize", what: `'${callee.name}'` };
    }
    // `nullPtr<T>()`: a pointer to nothing, which may be used as either kind.
    if (callee.kind === "ident" && callee.name === "nullPtr" && !this.ctx.byName().has("nullPtr")) {
      this.needsUnsafe("'nullPtr'", { start: callee.start, end: callee.end });
      if (e.typeArgs.length !== 1 || e.args.length > 0) throw new CompileError("E1006", "'nullPtr' takes the type it points to, like 'nullPtr<u8>()'", e.start, e.end);
      const pointee = this.ctx.resolveType(e.typeArgs[0]!);
      return { type: this.ctx.tables().typing.pointerType(pointee, true), what: "'nullPtr'" };
    }
    // `BigInt(x)`: an integer of any size as a bigint. A float is refused rather than checked
    // for a fraction while the program runs.
    if (callee.kind === "ident" && callee.name === "BigInt" && !this.ctx.byName().has("BigInt")) {
      if (e.args.length !== 1) throw new CompileError("E0504", "'BigInt' takes 1 argument", e.start, e.end);
      const t = this.operand(e.args[0]!);
      if (t !== "bigint" && !isInteger(t)) throw new CompileError("E0504", `'BigInt' takes an integer, not '${this.ctx.typing().show(t)}'${isFloat(t) ? "; convert the float with 'as i64' first" : ""}`, e.args[0]!.start, e.args[0]!.end);
      return { type: "bigint", what: "'BigInt'" };
    }
    // `String(x)`: a string, number or boolean written as JavaScript writes it.
    if (callee.kind === "ident" && callee.name === "String" && (!this.ctx.byName().has("String") || inStd)) {
      if (e.args.length !== 1) throw new CompileError("E0504", "'String' takes 1 argument", e.start, e.end);
      const given = this.operand(e.args[0]!);
      if (this.displays(given)) {
        const shown = this.displayed(e.args[0]!, given);
        const made = this.ctx.tables().rewrites.replace(e, shown);
        return this.callMade(made);
      }
      this.joined(e.args[0]!, given, "'String'");
      return { type: "string", what: "'String'" };
    }
    let foundId: BodyId | undefined = lifted;
    if (foundId === undefined && callee.kind === "ident") {
      const named = this.bodyNamed(callee.name);
      if (named !== undefined) foundId = named.bodyId;
    } else if (foundId === undefined && callee.kind === "member") {
      foundId = this.method(callee, receiver).bodyId;
      const routed = this.routeArgs(e, foundId);
      if (routed !== undefined) {
        const tb = this.ctx.tables();
        const made = tb.rewrites.replace(e, withArgs(e, routed));
        if (made.kind === "call") return this.calleeFound(made, foundId);
      }
    }
    return this.calleeFound(e, foundId);
  }

  /** @throws {CompileError} */
  private calleeFound(this: Mut<this>, e: Ref<Call>, foundId: BodyId | undefined): { type: Type; what: string } {
    const callee: Ref<Expr> = e.callee;
    // A package's function declared with several signatures is checked against the first that
    // takes the arguments, as TypeScript picks one.
    const targetId = this.targetFor(e, foundId);
    const target = targetId === undefined ? undefined : cloneSignature(this.ctx.view().arenas.bodyOf(targetId));
    // A package's const is a value; one holding a function would be a function crossing from JS.
    if (target !== undefined && target.js?.const === true) {
      const held = this.ctx.resolveType(target.returnType!);
      const kind = this.kindOf(held);
      const callable = kind === "function" || kind === "closure" || this.boundFunction(held) !== undefined;
      const viewed = this.ctx.tables().typing.jsView(held);
      throw new CompileError(callable ? "E1005" : "E0503", callable ? `'${target.js.name}' from '${target.js.module}' holds a function, and functions crossing between Fish and JS aren't supported yet` : `this expression is not callable: type '${this.ctx.typing().show(viewed)}' has no call signatures`, e.start, e.end);
    }
    if (target !== undefined && target.name.replace(/-fsh\d+$/, "") === "ok" && stdModuleAt(this.ctx.tables().files, target.start) === "std:assert") return this.assertion(e);
    // std:util's functions that take any values, as Node's do, given their meaning here.
    const util = target !== undefined && callee.kind === "ident" && stdModuleAt(this.ctx.tables().files, target.start) === "std:util" ? target.name.replace(/-fsh\d+$/, "") : undefined;
    if (util === "format") {
      if (e.optional) throw new CompileError("E0505", "'format' is always there, so it is called without '?.'", e.start, e.end);
      this.refuseSpread(e.args);
      this.shown(e.args);
      this.unformattable(e.args);
      this.ctx.tables().formatCalls.addId(e.id);
      return { type: "string", what: "'format'" };
    }
    if (util === "inspect") {
      if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError(e.args.length > 1 ? "E0801" : "E0504", e.args.length > 1 ? "'inspect' takes the value alone; its options aren't supported yet" : "'inspect' takes 1 argument", e.start, e.end);
      this.shown(e.args);
      this.ctx.tables().inspectCalls.addId(e.id);
      return { type: "string", what: "'inspect'" };
    }
    // `parseArgs<T>()` reads the arguments into T, through std's port with specs from its fields.
    if (util === "parseArgs" && e.typeArgs.length === 1 && !this.ctx.view().parsedArgs.has(e)) {
      if (e.optional) throw new CompileError("E0505", "'parseArgs' is always there, so it is called without '?.'", e.start, e.end);
      const members = writtenFields(e.typeArgs[0]!, this.ctx.decls());
      const tb = this.ctx.tables();
      const typed = typedParseArgs(tb.ids, e, members, tb.files, target!.name);
      tb.parsedArgs.add(typed.inner);
      const made = this.ctx.tables().rewrites.replace(e, typed.call);
      return { type: this.value(made), what: "'parseArgs'" };
    }
    // `parseArgs(config)` calls std's port with the arguments its literal says, once.
    if (util === "parseArgs" && !this.ctx.view().parsedArgs.has(e)) {
      if (e.optional) throw new CompileError("E0505", "'parseArgs' is always there, so it is called without '?.'", e.start, e.end);
      this.refuseSpread(e.args);
      const tb = this.ctx.tables();
      const made = tb.rewrites.replace(e, withArgs(e, parseArgsArgs(tb.ids, e)));
      this.ctx.tables().parsedArgs.addId(made.id);
      if (made.kind === "call") return this.calleeUtil(made, target?.bodyId, util);
    }
    return this.calleeUtil(e, target?.bodyId, util);
  }

  // A package's function declared with several signatures is checked against the first that
  // takes the arguments, as TypeScript picks one; an overloaded function against its overloads.
  /** @throws {CompileError} */
  private targetFor(this: Mut<this>, e: Ref<Call>, foundId: BodyId | undefined): BodyId | undefined {
    if (foundId === undefined) return undefined;
    // A copy, since checking the arguments may change the arenas.
    const body = { ...this.ctx.view().arenas.bodyOf(foundId) };
    if (body.js !== undefined && body.js.overloads !== undefined) return this.jsOverload(e, body).bodyId;
    if (body.overloads !== undefined && e.implementation !== true) return this.overload(e, body).bodyId;
    return foundId;
  }

  /** @throws {CompileError} */
  private calleeUtil(this: Mut<this>, e: Ref<Call>, targetId: BodyId | undefined, util: string | undefined): { type: Type; what: string } {
    const callee: Ref<Expr> = e.callee;
    const target = targetId === undefined ? undefined : cloneSignature(this.ctx.view().arenas.bodyOf(targetId));
    // Fish's value equality, which `===` already is.
    if (util === "isDeepStrictEqual") {
      if (e.args.length !== 2) throw new CompileError("E0504", "'isDeepStrictEqual' takes 2 arguments", e.start, e.end);
      this.refuseSpread(e.args);
      const left: Ref<Expr> = e.args[0]!;
      const right: Ref<Expr> = e.args[1]!;
      const compared: Expr = { id: 0, kind: "binary", op: "===", left: cloneExpr(left), right: cloneExpr(right), start: e.start, end: e.end };
      const equality = this.ctx.tables().rewrites.replace(e, compared);
      this.ctx.tables().sameValues.addId(equality.id);
      return { type: this.value(equality), what: "'isDeepStrictEqual'" };
    }
    if (target !== undefined && this.ctx.macroBody(target.bodyId)) throw new CompileError("E0503", `'${target.name}' is a macro, applied to a declaration as '@${target.name}'; it isn't called as a function`, e.start, e.end);
    // The prelude holds std's TLS helper, so a program would otherwise reach it; only std calls it.
    const stdOnly = callee.kind === "ident" && callee.name === "__tlsClient" && e.start < STD_BASE && stdModuleAt(this.ctx.tables().files, e.start) === undefined;
    if (target === undefined || stdOnly) {
      const name = callee.kind === "ident" ? `'${callee.name}'` : "this expression";
      if (callee.kind === "ident" && this.ctx.byName().has(`const ${callee.name}`)) throw new CompileError("E0801", `'${callee.name}' is a top-level const, and calling a function value one holds isn't supported yet; write its value as an arrow, as in 'const ${callee.name} = (x: i64) => ...', or declare it with 'function'`, callee.start, callee.end);
      throw new CompileError("E0401", `unknown function ${name}${callee.kind === "ident" ? didYouMean(callee.name, this.ctx.names(callee.start)) : ""}`, callee.start, callee.end);
    }
    if (target.foreign === true && target.rust === undefined) this.needsUnsafe(`calling the C function '${target.name}'`, { start: callee.start, end: callee.end }, "the compiler can't check what C code does");
    if (target.js !== undefined) this.ctx.tables().jsCalls.set(cloneExpr(e), { ...target.js });
    const query = target.name.replace(/-fsh\d+$/, "") === "sql" && stdModuleAt(this.ctx.tables().files, target.start) === "std:query";
    if (query && !this.ctx.view().tagCalls.has(e)) throw new CompileError("E1109", "std:query's 'sql' is written as a tagged template, as in sql`select ...`, so its text is checked while compiling", e.start, e.end);
    if (target.foreign === true && target.rust === undefined) {
      const called = this.cCall(e, target.bodyId);
      if (called !== undefined) return called;
    }
    if (target.variadic === true) return this.variadicCall(e, target.bodyId);
    if (target.params.length > 0 && target.params[target.params.length - 1]!.rest && !this.ctx.view().tagCalls.has(e)) {
      const packed = this.packRest(e, e.args, target.params);
      if (packed !== undefined && packed.kind === "call") return this.calleeArgs(packed, target.bodyId);
    } else this.refuseSpread(e.args);
    const made = this.calleeArgs(e, target.bodyId);
    if (query) this.sqlChecked(cloneExpr(e));
    return made;
  }

  // A call of a C function taking a function pointer, whose arguments are each checked here: one
  // for a function pointer names a top-level function rather than making a closure of it. None
  // for a C function taking no function pointer, whose call is checked as any call is.
  /** @throws {CompileError} */
  private cCall(this: Mut<this>, e: Ref<Call>, targetId: BodyId): { type: Type; what: string } | undefined {
    const instance = this.ctx.instanceOf(targetId, undefined);
    const params = this.ctx.paramTypes(instance);
    if (!params.some((t) => this.kindOf(t) === "function")) return undefined;
    this.refuseSpread(e.args);
    const body = cloneSignature(this.ctx.view().arenas.bodyOf(targetId));
    const variadic = body.variadic === true;
    if (e.args.length < params.length || (!variadic && e.args.length > params.length)) {
      throw new CompileError("E0501", `expected ${variadic ? "at least " : ""}${params.length} argument${params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    }
    for (let i: usize = 0; i < params.length; i++) {
      const a: Ref<Expr> = e.args[i]!;
      const p = params[i]!;
      if (this.kindOf(p) === "function") {
        this.cCallback(a, p as FunctionType);
        continue;
      }
      this.expect(a, p);
      const t = this.value(a);
      this.coerceArg(a, t, p, p);
    }
    this.variadicArgs(e.args, params.length);
    this.ctx.calls().set(e, instance);
    return { type: this.ctx.resultOf(instance, e), what: `'${body.name}'` };
  }

  // A function pointer given to C: a top-level Fish function named here, taking and giving
  // exactly what the pointer's type says, which C calls through a C function made for it.
  /** @throws {CompileError} */
  private cCallback(this: Mut<this>, a: Ref<Expr>, wanted: FunctionType): void {
    const shown = this.ctx.typing().show(wanted);
    const declared = a.kind === "ident" && this.ctx.lookup(a.name, undefined) === undefined ? this.bodyNamed(a.name) : undefined;
    if (declared === undefined || a.kind !== "ident") throw new CompileError("E1002", `C takes a function pointer here, which is the name of a top-level function of type '${shown}'; an arrow or a local function has no C function to point at`, a.start, a.end);
    const f = cloneSignature(declared!);
    if (genericIn(f) || f.foreign === true || f.async === true || f.generator === true || f.throws !== undefined || f.js !== undefined || f.comptime !== undefined || f.overloads !== undefined || f.self !== undefined) {
      throw new CompileError("E1002", `'${a.name}' can't be called from C: a C function pointer names a plain top-level Fish function, not a generic, async, throwing, overloaded or C function, or a generator`, a.start, a.end);
    }
    for (const p of f.params) if (this.ctx.view().defaulted.has(p) || p.optional || p.rest || p.comptime) throw new CompileError("E1002", `'${a.name}' can't be called from C, which passes every argument and has no defaults`, a.start, a.end);
    const called = this.ctx.instanceOf(f.bodyId, undefined);
    const params = this.ctx.paramTypes(called);
    const returns = this.ctx.returnOf(called, a);
    const r = this.ctx.typing().rec(wanted);
    let same = params.length === r.params.length && returns === r.returns;
    for (let i: usize = 0; same && i < params.length; i++) if (params[i]! !== r.params[i]!) same = false;
    if (!same) throw new CompileError("E1002", `'${a.name}' doesn't match the C function pointer type '${shown}': its parameters and result must be those types exactly`, a.start, a.end);
    this.ctx.tables().cCallbacks.setId(a.id, called);
    this.ctx.types().set(a, wanted);
  }

  // The arguments after a variadic C function's fixed ones, each on its own type, which crosses to
  // C as it is.
  /** @throws {CompileError} */
  private variadicArgs(this: Mut<this>, args: Ref<Expr[]>, fixed: usize): void {
    for (let i: usize = fixed; i < args.length; i++) {
      const a: Ref<Expr> = args[i]!;
      const type = this.value(a);
      const widened = this.ctx.typing().widenLet(type);
      if (widened !== type) this.coerce(a, type, widened, "");
      if (!isNumeric(widened) && widened !== "boolean" && this.kindOf(widened) !== "pointer") {
        throw new CompileError("E1002", `a C function's variadic argument can't be a '${this.ctx.typing().show(widened)}'; C takes numbers, booleans and raw pointers like 'Ptr<u8>' there`, a.start, a.end);
      }
    }
  }

  // A variadic C function's call: its fixed arguments checked as any call's, through a copy of the
  // call holding only them, then each argument after them on its own type, which crosses to C
  // as it is.
  /** @throws {CompileError} */
  private variadicCall(this: Mut<this>, e: Ref<Call>, targetId: BodyId): { type: Type; what: string } {
    this.refuseSpread(e.args);
    const fixed = this.ctx.view().arenas.bodyOf(targetId).params.length;
    if (e.args.length < fixed) throw new CompileError("E0501", `expected at least ${fixed} argument${fixed === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    if (e.args.length === fixed) return this.calleeArgs(e, targetId);
    let args: Expr[] = [];
    for (let i: usize = 0; i < fixed; i++) args.push(cloneExpr(e.args[i]!));
    const made = this.calleeArgs({ ...callNode(e), args }, targetId);
    this.variadicArgs(e.args, fixed);
    return made;
  }

  // A std:query `sql` template checked against the schema fish.toml names: its text, each value's
  // type against what the query does with it, and each field of the row type against the column
  // of its name.
  /** @throws {CompileError} */
  private sqlChecked(this: Mut<this>, e: Expr): void {
    if (e.kind !== "call") return;
    const strings: Ref<Expr> = e.args[0]!;
    const values: Ref<Expr> = e.args[1]!;
    if (strings.kind !== "array" || values.kind !== "array") return;
    const at: Span = { start: strings.start, end: strings.end };
    const file = this.schemaFile();
    if (file === undefined) throw new CompileError("E1109", "a sql template is checked against the tables in the file fish.toml names under [sql], and this package names none; add [sql] schema = \"schema.sql\"", at.start, at.end);
    if (file!.text === undefined) throw new CompileError("E1109", `the schema '${file!.written}' that fish.toml names under [sql] can't be read`, at.start, at.end);
    const tables = parseSchema(file!.text!, file!.written, at);
    let parts: string[] = [];
    for (const s of strings.elements) if (s !== undefined && s.kind === "string") parts.push(s.value);
    let spans: Span[] = [];
    for (const v of values.elements) if (v !== undefined) spans.push({ start: v.start, end: v.end });
    const shape = checkQuery(tables, parts, at, spans);
    for (let i: usize = 0; i < values.elements.length && i < shape.params.length; i++) {
      const v: Ref<Expr | undefined> = values.elements[i]!;
      if (v === undefined) continue;
      const given = this.ctx.types().get(v!);
      if (given === undefined || this.recOf(given)?.kind === "param") continue;
      const wanted = this.sqlValueType(shape.params[i]!.type, shape.params[i]!.nullable);
      const fits = this.ctx.tables().typing.fits(given!, wanted) || (shape.params[i]!.type === "real" && this.ctx.tables().typing.fits(given!, "i64"));
      if (!fits) throw new CompileError("E1109", `this value is a '${this.ctx.typing().show(this.ctx.typing().widenLet(given!))}', and the query takes a '${this.ctx.typing().show(wanted)}' here, ${shape.params[i]!.why}`, v!.start, v!.end);
    }
    if (e.typeArgs.length === 0) return;
    const written = { start: e.typeArgs[0]!.start, end: e.typeArgs[0]!.end };
    const row = this.ctx.resolveType(e.typeArgs[0]!);
    const lowered = this.ctx.tables().typing.lower(row);
    const r = this.recOf(lowered);
    if (r?.kind === "param") return;
    if (r === undefined || r.kind !== "object" || r.tuple === true) throw new CompileError("E1109", `a sql template's row type is an object type with a field per column, not '${this.ctx.typing().show(row)}'`, written.start, written.end);
    let fields: { name: string; type: Type; optional: boolean }[] = [];
    for (const f of r.fields) fields.push({ name: f.name, type: f.type, optional: f.optional !== undefined });
    let names: string[] = [];
    for (const c of shape.columns) names.push(c.name);
    for (const f of fields) {
      const found = names.indexOf(f.name);
      if (found < 0) {
        if (f.optional) continue;
        throw new CompileError("E1109", `the row type's field '${f.name}' isn't a column the query gives; ${names.length === 0 ? "it gives no rows: add RETURNING" : `it gives ${names.join(", ")}`}`, written.start, written.end);
      }
      const column = this.sqlValueType(shape.columns[found as usize]!.type, shape.columns[found as usize]!.nullable);
      if (!this.ctx.tables().typing.fits(column, f.type)) throw new CompileError("E1109", `the column '${f.name}' is a '${this.ctx.typing().show(column)}', which the row type's field '${f.name}: ${this.ctx.typing().show(f.type)}' can't hold; type it '${this.ctx.typing().show(column)}'`, written.start, written.end);
    }
  }

  // A JSX element's markup, whose literal parts hold its class attributes folded in as
  // ` class="..."` (a quote in text or a value is escaped, so that is only ever an attribute), or a
  // class array's string literals: each class checked against the stylesheet and noted as used.
  /** @throws {CompileError} */
  private cssChecked(this: Mut<this>, e: Expr): void {
    if (e.kind !== "call" || e.args.length !== 1) return;
    this.cssClasses({ start: e.start, end: e.end });
    const markup = e.callee.kind === "ident" && e.callee.name === "__htmlOf";
    let args = e.args;
    let pieces: Expr[] = [args.pop()!];
    while (pieces.length > 0) {
      const p = pieces.pop()!;
      if (p.kind === "binary" && p.op === "+") {
        pieces.push(p.left);
        pieces.push(p.right);
      } else if (p.kind === "array" && !markup) {
        for (const x of p.elements) if (x !== null && x.kind === "string") this.cssNames(x.value, { start: x.start, end: x.end }, "");
      } else if (p.kind === "string" && markup) {
        const written = textAt(this.ctx.tables().files, { start: p.start, end: p.end });
        let from: i64 = 0;
        for (const m of p.value.matchAll(/ class="([^"]*)"/g)) {
          from = written.indexOf("class", from);
          if (from < 0) from = 0;
          const names = m[1]!.replaceAll("&lt;", "<").replaceAll("&gt;", ">").replaceAll("&quot;", "\"").replaceAll("&#39;", "'").replaceAll("&amp;", "&");
          from = this.cssNames(names, { start: p.start, end: p.end }, written, from);
        }
      }
    }
  }

  // Each of `names`, split on spaces, refused unless `defined` has it, else noted as used. A name
  // is pointed at where `written`, the source of `at`, has it from `from`, else at all of `at`;
  // gives where the search goes on from.
  /** @throws {CompileError} */
  private cssNames(this: Mut<this>, names: string, at: Ref<Span>, written: string, from: i64 = 0): i64 {
    let next = from;
    for (const name of names.split(/\s+/)) {
      if (name.length === 0) continue;
      const found = written.length > 0 ? written.indexOf(name, next) : -1;
      if (found >= 0) next = found + (name.length as i64);
      if (this.ctx.tables().cssDefined!.has(name)) {
        this.ctx.tables().cssUsed.add(name);
        continue;
      }
      const start: usize = found >= 0 ? at.start + (found as usize) : at.start;
      const end: usize = found >= 0 ? start + (name.length as usize) : at.end;
      let near: string[] = [];
      for (const d of this.ctx.tables().cssDefined!) near.push(d.replaceAll("-", "_"));
      const close = suggestion(name.replaceAll("-", "_"), near);
      const hint = close === undefined ? "" : `; did you mean '${close!.replaceAll("_", "-")}'?`;
      const sheet = this.ctx.tables().css!.written;
      throw new CompileError("E1110", `'${name}' isn't a class the stylesheet '${sheet}' that fish.toml names under [jsx] defines${hint}`, start, end);
    }
    return next;
  }

  // The classes the stylesheet fish.toml names under [jsx] defines, read once.
  /** @throws {CompileError} */
  private cssClasses(this: Mut<this>, at: Ref<Span>): void {
    if (this.ctx.tables().cssDefined !== undefined) return;
    const file: Ref<SqlSchemaFile> = this.ctx.tables().css!;
    if (file.text === undefined) throw new CompileError("E1110", `the stylesheet '${file.written}' that fish.toml names under [jsx] can't be read`, at.start, at.end);
    const defined = definedClasses(readStylesheet(file.text!, file.written, at));
    this.ctx.tables().cssDefined = defined;
  }

  // The schema fish.toml names under [sql], as written and its text.
  private schemaFile(this: Mut<this>): { written: string; text?: string } | undefined {
    const named: Ref<SqlSchemaFile | undefined> = this.ctx.tables().sql;
    if (named === undefined) return undefined;
    return { written: named!.written, text: named!.text };
  }

  // The Fish type a column of `type` gives, and a value for one takes.
  private sqlValueType(this: Mut<this>, type: SqlType, nullable: boolean): Type {
    let base: Type = "i64";
    if (type === "real") base = "f64";
    else if (type === "text") base = "string";
    else if (type === "blob") base = this.ctx.tables().typing.arrayType("u8");
    return nullable ? this.ctx.tables().typing.unionType([base, "null"]) : base;
  }

  /** @throws {CompileError} */
  private calleeArgs(this: Mut<this>, e: Ref<Call>, targetId: BodyId): { type: Type; what: string } {
    this.expectFrom(targetId, e.args);
    // An arrow given to a generic body is checked once the other arguments decide its types.
    const consts: usize[] = e.typeArgs.length === 0 ? constParams(this.ctx.view().arenas.bodyOf(targetId)) : [];
    let given: (Type | undefined)[] = [];
    for (let i: usize = 0; i < e.args.length; i++) {
      const a: Ref<Expr> = e.args[i]!;
      given.push(this.isArrowNow(a) ? undefined : consts.includes(i) ? this.constArg(a) : this.value(a));
    }
    const bounds = this.ctx.implicitOf(targetId);
    for (let i: usize = 0; i < e.args.length; i++) {
      // A function named as a value became an arrow as it was checked.
      if (!this.isArrowNow(e.args[i]!)) continue;
      // A generic function type's parameter takes the arrow as the family it is.
      const r = this.recOf(bounds.get(i));
      const want = r?.kind === "function" && r.generic !== undefined ? undefined : this.ctx.callbackType(targetId, e.typeArgs, given.slice(), i, e);
      given[i] = this.arrowArg(e.args[i]!, want);
    }
    let argTypes: Type[] = [];
    for (const t of given) argTypes.push(t!);
    const target = { name: this.ctx.view().arenas.bodyOf(targetId).name, js: this.ctx.view().arenas.bodyOf(targetId).js !== undefined, async: this.ctx.view().arenas.bodyOf(targetId).async === true, generator: this.ctx.view().arenas.bodyOf(targetId).generator === true };
    // The array iterators clone elements: a generic body's instance checks the real element.
    if ((target.name === "array entries" || target.name === "array values") && argTypes.length > 0) {
      const arg2237_1 = this.isRefType(argTypes[0]!) ? this.ctx.typing().rec(argTypes[0] as RefType).to : argTypes[0]!;
      const array = this.ctx.tables().typing.lower(arg2237_1);
      if (this.isArray(array)) {
        const element = this.ctx.typing().rec(array as ArrayType).element;
        this.clonable(element, e, target.name.slice("array ".length as i64));
      }
    }
    if (target.js) this.ctx.tables().jsCrossings.addId(e.id);
    if (target.js && !this.ctx.view().jsCalledAt.has(targetId)) this.ctx.tables().jsCalledAt.set(targetId, cloneExpr(e));
    // Its declaration was refused before a call reached it: this call is where that counts.
    const tb = this.ctx.tables();
    let refused = target.js ? tb.typing.jsUncalled.get(tb.arenas.bodyOf(targetId)) : undefined;
    if (refused !== undefined) {
      if (refused.note === undefined) refused.note = { message: `'${this.ctx.view().arenas.bodyOf(targetId).js!.name}' is called here`, start: e.start, end: e.end };
      throw refused;
    }
    const instance = this.ctx.instantiate(targetId, e.typeArgs, e.args, argTypes.slice(), e);
    this.args(e.args, argTypes, instance, e);
    this.ctx.calls().set(e, instance);
    if (target.js) for (const a of e.args) this.givenToJs(a, this.ctx.held().types.get(a)!);
    // An async function's call only makes its future; its error comes at the `await`.
    // The error a call raises is the implementation's own, since that is what it gives, or what
    // an abstract declaration says it may.
    const declared = e.callee.kind === "member" ? this.abstractDeclaration(e.callee, "methods")?.bodyId : undefined;
    let error = this.ctx.errorOf(instance);
    if (error === undefined && declared !== undefined) {
      const declaredInstance = this.ctx.instanceOf(declared, undefined);
      error = this.ctx.errorOf(declaredInstance);
    }
    if (error !== undefined && !target.async && !target.generator) this.ctx.raise(e, error, `'${target.name}'`);
    const resulting = declared !== undefined ? this.ctx.instanceOf(declared, undefined) : instance;
    const type = this.ctx.resultOf(resulting, e);
    // A returned reference borrows what its lifetime says; a value holding references, what
    // was lent to the call, its receiver included.
    if (this.ctx.typing().holdsRef(type)) {
      const lent = this.lent(e.args);
      const selfBody = this.inst(instance).body;
      const self = this.ctx.view().arenas.bodyOf(selfBody).self !== undefined;
      const sources = e.callee.kind === "member" && self ? this.ctx.sourcesOf(instance, e.args, e.callee.object, e, lent) : this.ctx.sourcesOf(instance, e.args, undefined, e, lent);
      this.borrowsAt(e, sources);
    }
    return { type, what: `'${target.name}'` };
  }

  // Whether an expression, as checking has it so far, is an arrow.
  private isArrowNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return now !== undefined ? now.kind === "arrow" : e.kind === "arrow";
  }

  // An arrow argument's type, checked against the callback type it is given for, if any.
  /** @throws {CompileError} */
  private arrowArg(this: Mut<this>, written: Ref<Expr>, want: FunctionType | undefined): Type {
    const now = this.ctx.tables().rewrites.rewritten(written);
    if (now !== undefined) return this.arrowArgNow(now, want);
    return this.arrowArgNow(written, want);
  }
  /** @throws {CompileError} */
  private arrowArgNow(this: Mut<this>, a: Ref<Expr>, want: FunctionType | undefined): Type {
    if (want !== undefined) this.expect(a, want);
    return this.value(a);
  }

  // Whether a tagged template is a quote rather than a call of a tag the program declares.
  private isQuote(this: Mut<this>, e: Ref<Extract<Expr, { kind: "tagged" }>>): boolean {
    return e.tag.kind === "ident" && (e.tag.name === "quote" || e.tag.name === "quoteType") && (this.ctx.lookup(e.tag.name, undefined) === undefined) && !this.ctx.byName().has(e.tag.name);
  }

  // `` quote`a + ${x}` ``: the Ast value of the text, an expression's or a statement's, and of
  // `quoteType`, a type's; each splice takes a node of the category its place holds.
  /** @throws {CompileError} */
  private quote(this: Mut<this>, e: Ref<Extract<Expr, { kind: "tagged" }>>, asType: boolean): Type {
    if (e.typeArgs.length > 0) throw new CompileError("E1105", "a quote takes no type arguments", e.start, e.end);
    let q = quoted(this.ctx.tables(), e, asType);
    q.asExpressions.clear();
    q.names.clear();
    q.listed.clear();
    q.lists.clear();
    const astExpr = this.astType("AstExpr", e);
    const astStmt = this.astType("AstStmt", e);
    const astType = this.astType("AstType", e);
    const types: Record<Category, Type> = { AstExpr: astExpr, AstStmt: astStmt, AstType: astType };
    const categories = holesOf(this.ctx.tables().typing, q, types, { start: e.start, end: e.end });
    for (let i: usize = 0; i < categories.length; i++) {
      let category = categories[i]!;
      const t = this.value(q.holes[i]!);
      // An `AstStmt[]` where a statement goes in a list of them puts its statements there.
      const statements = this.ctx.tables().typing.arrayType(astStmt);
      if (category === "AstStmt" && !this.ctx.tables().typing.fits(t, astStmt) && this.ctx.tables().typing.fits(t, statements)) {
        if (!q.listed.has(i)) throw new CompileError("E1105", "a splice of an 'AstStmt[]' goes where a list of statements does, as in a block's or a function's body", q.holes[i]!.start, q.holes[i]!.end);
        q.lists.add(i);
        this.coerce(q.holes[i]!, t, statements, "");
        continue;
      }
      // An expression where a statement goes is the statement `e;`.
      if (category === "AstStmt" && !this.ctx.tables().typing.fits(t, astStmt) && this.ctx.tables().typing.fits(t, astExpr)) {
        q.asExpressions.add(i);
        category = "AstExpr";
      }
      const wanted = category === "AstExpr" ? astExpr : category === "AstStmt" ? astStmt : astType;
      const arg2317_1 = `a splice where ${category === "AstExpr" ? "an expression" : category === "AstStmt" ? "a statement" : "a type"} goes takes an '${category}', not '${this.ctx.typing().show(t)}'`;
      this.coerce(q.holes[i]!, t, wanted, arg2317_1);
    }
    const given = q.category === "AstExpr" ? astExpr : q.category === "AstStmt" ? astStmt : astType;
    const tables = this.ctx.tables();
    // What this check found of its splices is kept with the quote, which the rest read from there.
    tables.parsedQuotes.setId(e.id, q);
    tables.quotes.setId(e.id, { AstExpr: astExpr, AstStmt: astStmt, AstType: astType });
    return given;
  }

  // One of the Ast types a quote's splices take, as std declares it.
  /** @throws {CompileError} */
  private astType(this: Mut<this>, name: Category, at: Ref<Span>): Type {
    const id2327_1 = nextId(this.ctx.tables().ids);
    return this.ctx.resolveType({ id: id2327_1, kind: "ref", name, args: [], start: at.start, end: at.end });
  }

  // `` tag`a ${x} b` `` calls the tag with the template's text, known while compiling, then an
  // array of its values for the tag's rest parameter.
  /** @throws {CompileError} */
  private untag(this: Mut<this>, e: Ref<Extract<Expr, { kind: "tagged" }>>): Expr {
    if (e.tag.kind === "member" && e.tag.name === "raw" && this.isString(e.tag.object)) {
      if (e.typeArgs.length > 0) throw new CompileError("E0106", "'String.raw' takes no type arguments", e.start, e.end);
      if (e.template.kind !== "template") throw new CompileError("E1107", "a tag is followed by a template literal", e.template.start, e.template.end);
      const tables = this.ctx.tables();
      return tables.rewrites.replace(e, rawTemplate(e.template.raw, e.template.exprs, { start: e.start, end: e.end }));
    }
    const unbound = e.tag.kind === "ident" && this.ctx.lookup(e.tag.name, undefined) === undefined;
    const named = unbound && e.tag.kind === "ident" ? this.bodyNamed(e.tag.name) : undefined;
    const target = named === undefined ? undefined : cloneSignature(named);
    if (unbound && e.tag.kind === "ident" && target === undefined) throw new CompileError("E0401", `unknown function '${e.tag.name}'${didYouMean(e.tag.name, this.ctx.names(e.tag.start))}`, e.tag.start, e.tag.end);
    if (target === undefined || e.tag.kind !== "ident") throw new CompileError("E1107", "a tag has to be the name of a top-level function; methods, closures and other values as tags aren't supported yet", e.tag.start, e.tag.end);
    const shape = `'comptime strings: TemplateStringsArray, ...values: T[]'`;
    if (!tagStrings(target.params[0])) {
      throw new CompileError("E1107", `'${e.tag.name}' can't be a tag: its first parameter has to be 'comptime strings: TemplateStringsArray', so the template's text is known while compiling; tags that run on the text at run time aren't supported yet`, e.tag.start, e.tag.end);
    }
    if (target.params.length !== 2 || !target.params[1]!.rest) throw new CompileError("E1107", `'${e.tag.name}' can't be a tag: a tag takes ${shape}`, e.tag.start, e.tag.end);
    if (e.template.kind !== "template") throw new CompileError("E1107", "a tag is followed by a template literal", e.template.start, e.template.end);
    const at = { start: e.template.start, end: e.template.end };
    const stringsId = nextId(this.ctx.tables().ids);
    let texts: Elements = [];
    for (const value of e.template.quasis) texts.push({ id: nextId(this.ctx.tables().ids), kind: "string", value, start: at.start, end: at.end });
    const strings: Expr = { id: stringsId, kind: "array", elements: texts, start: at.start, end: at.end };
    let given: Elements = [];
    for (const x of e.template.exprs) given.push(cloneExpr(x));
    const values: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements: given, start: at.start, end: at.end };
    const tables = this.ctx.tables();
    const called = tables.rewrites.replace(e, { id: 0, kind: "call", callee: cloneExpr(e.tag), typeArgs: cloneTypeNodes(e.typeArgs), args: [strings, values], optional: false, start: e.start, end: e.end });
    this.ctx.tables().tagCalls.addId(called.id);
    return called;
  }

  // Whether `e` names the global `String`, which nothing in the program shadows.
  private isString(this: Mut<this>, e: Ref<Expr>): boolean {
    return e.kind === "ident" && e.name === "String" && (this.ctx.lookup("String", undefined) === undefined) && !this.ctx.classes().has("String") && !this.ctx.byName().has("String") && !this.ctx.byName().has("const String") && !this.ctx.enums().has("String");
  }

  // An arrow passed where a function type is declared takes its parameter types from it.
  /** @throws {CompileError} */
  private expectFrom(this: Mut<this>, target: BodyId, list: Ref<Expr[]>): void {
    const bounds = this.ctx.implicitOf(target);
    const f = this.ctx.view().arenas.bodyOf(target);
    let generic = (f.typeParams?.length ?? 0) > 0 || (f.scope?.size ?? 0) > 0 || bounds.size > 0;
    for (const p of f.params) if (p.comptime) generic = true;
    let known: Type[] = [];
    if (!generic) {
      const instance = this.ctx.instanceOf(target, undefined);
      known = this.ctx.paramTypes(instance);
    }
    for (let i: usize = 0; i < list.length; i++) this.expectArg(target, list[i]!, i, bounds, known, !generic);
  }

  // What `expectFrom` expects of the argument at `i`.
  /** @throws {CompileError} */
  private expectArg(this: Mut<this>, target: BodyId, a: Ref<Expr>, i: usize, bounds: Ref<Map<usize, Bound>>, known: Ref<Type[]>, isKnown: boolean): void {
    const js = this.ctx.view().arenas.bodyOf(target).js !== undefined;
    const t = bounds.get(i);
    const r = this.recOf(t);
    if (r?.kind === "function") {
      const want = js ? this.ctx.tables().typing.jsTakes(t as FunctionType) : t!;
      this.expect(a, want);
    }
    // A `new Promise` given for a `Promise<T>` parameter takes its T from there.
    if (r?.kind === "interface" && this.ctx.typing().promiseElement(t as InterfaceType) !== undefined) this.expect(a, t as InterfaceType);
    // An arrow in an object literal given for an object-typed parameter takes its field's type,
    // and a value for a Dyn field is boxed into it.
    if (t !== undefined && r?.kind === "object" && a.kind === "object") {
      for (const p of a.props) {
        if (p.kind !== "property") continue;
        const declared = this.ctx.typing().field(t as ObjectType, keyText(p.key))?.type;
        const boxes = declared !== undefined && this.boxedIn(declared) !== undefined;
        const dict = p.value.kind === "object" && declared !== undefined && (this.dictOf(declared) !== undefined || this.optionalDict(declared) !== undefined);
        if (declared !== undefined && (p.value.kind === "arrow" || boxes || dict)) this.expect(p.value, declared);
      }
    }
    // A parameter of a function that isn't generic has its type before the call; an arrow
    // given to a package is a callback JS keeps, so it owns what it captures.
    const param = isKnown && i < known.length ? known[i] : undefined;
    if (a.kind !== "arrow" && param !== undefined) {
      const want = js ? this.ctx.tables().typing.jsTakes(param) : param;
      this.expect(a, want);
    }
    if (a.kind === "arrow" && param !== undefined && js) {
      const want = this.ctx.tables().typing.jsTakes(param);
      this.expect(a, want);
    }
    // An arrow for an optional callback is stored as the callable the Option holds.
    const optional = param !== undefined && !js ? this.recOf(param) : undefined;
    if (a.kind === "arrow" && optional !== undefined && optional.kind === "union" && optional.members.some((m) => this.isCallable(m))) this.expect(a, param!);
    // In a generic function, an arrow for a parameter written as an optional function is stored,
    // so it owns what it captures.
    if (!isKnown && a.kind === "arrow") {
      const params = this.ctx.view().arenas.bodyOf(target).params;
      if (i < params.length && optionalFunction(params[i]!)) this.ctx.exprsState.owning.add(a.id);
    }
    // A literal for a tuple parameter is a tuple of its parts, in the parameter's shape.
    if (!isKnown && (a.kind === "array" || this.ctx.view().tupleLiterals.has(a))) {
      const params = this.ctx.view().arenas.bodyOf(target).params;
      const written = i < params.length && params[i]!.type !== undefined ? cloneTypeNode(params[i]!.type!) : undefined;
      if (written !== undefined) this.expectShaped(a, written);
    }
  }

  // A literal given for a parameter written as a tuple, `readonly` or not, takes its shape.
  private expectShaped(this: Mut<this>, a: Ref<Expr>, written: Ref<TypeNode>): void {
    if (written.kind === "operator" && written.op === "readonly") {
      this.expectShaped(a, written.type);
      return;
    }
    if (written.kind !== "tuple") return;
    this.ctx.exprsState.shaped.add(a.id);
    let odd = false;
    for (const n of written.elements) if (n.optional || n.rest) odd = true;
    if (odd) this.ctx.exprsState.shapedBy.setId(a.id, { id: written.id, kind: "tuple", elements: cloneElements(written.elements), start: written.start, end: written.end });
  }

  // A call gives every parameter but the optional ones it leaves out, which come last.
  /** @throws {CompileError} */
  private arity(given: usize, params: Ref<Param[]>, at: Ref<Span>) {
    // A rest parameter's array is packed from what follows the others, when they are all given.
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    if (params.length > 0 && params[params.length - 1]!.rest && given + 1 < params.length) {
      if (given < required) throw new CompileError("E0501", `expected at least ${required} argument${required === 1 ? "" : "s"}, but got ${given}`, at.start, at.end);
    }
    if (given >= required && given <= params.length) return;
    const expected = required === params.length ? `${required}` : `${required}-${params.length}`;
    throw new CompileError("E0501", `expected ${expected} argument${expected === "1" ? "" : "s"}, but got ${given}`, at.start, at.end);
  }

  // A callback given as a declared function's name becomes the closure calling it. A local
  // function given by name isn't converted yet.
  /** @throws {CompileError} */
  private namedFunction(this: Mut<this>, callback: Ref<Expr>): Expr | undefined {
    if (callback.kind === "instantiation") return this.instantiationArrow(callback);
    if (callback.kind === "member") {
      const object: Ref<Expr> = callback.object;
      const onThis = object.kind === "this";
      const held = object.kind === "ident" ? `${object.name}` : "";
      const name = `${callback.name}`;
      const method = onThis || held !== "" ? this.methodNamed(onThis, held, name) : undefined;
      if (method === undefined) return undefined;
      return this.methodValue(callback.id, { start: callback.start, end: callback.end }, { start: object.start, end: object.end }, onThis, held, name, method);
    }
    if (callback.kind !== "ident") return undefined;
    const local = this.ctx.lookup(callback.name, undefined);
    if (local !== undefined) {
      const written = this.lc(local).type;
      const held = this.ctx.tables().typing.lower(written);
      const kind = this.kindOf(held);
      if (kind === "closure" || kind === "function" || this.isCallable(held) || this.boundFunction(held) !== undefined) {
        throw new CompileError("E0801", `a local function passed by name isn't supported yet; write an arrow calling it, as in '(x) => ${callback.name}(x)'`, callback.start, callback.end);
      }
      return undefined;
    }
    const declared = this.bodyNamed(callback.name);
    return declared !== undefined && declared.comptime === undefined ? this.functionValue(callback, declared.bodyId) : undefined;
  }

  // A call through a generic function type, in a body checked before it knows the function: its
  // type parameters are inferred from the arguments, or written, and its signature resolved
  // with them.
  /** @throws {CompileError} */
  private familyCall(this: Mut<this>, e: Ref<Call>, type: Pick<FunctionRecord, "generic">, name: string): { type: Type; throws: Type | undefined; what: string } {
    const generic = type.generic!;
    const names = generic.names;
    const written = generic.node;
    const scope = generic.scope;
    if (e.args.length !== written.params.length) throw new CompileError("E0501", `expected ${written.params.length} argument${written.params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    let argTypes: Type[] = [];
    for (const a of e.args) argTypes.push(this.value(a));
    let bindings = new Map<string, Type>();
    if (e.typeArgs.length > 0) {
      const least = written.typeParams.filter((p) => p.default === undefined).length;
      if (e.typeArgs.length < least || e.typeArgs.length > names.length) {
        const expected = least === names.length ? `${least}` : `${least}-${names.length}`;
        throw new CompileError("E0106", `expected ${expected} type argument${expected === "1" ? "" : "s"}, but got ${e.typeArgs.length}`, e.start, e.end);
      }
      for (let i: usize = 0; i < e.typeArgs.length; i++) bindings.set(names[i]!, this.ctx.resolveType(e.typeArgs[i]!));
    } else {
      let i: usize = 0;
      for (const p of written.params) {
        if (p.type !== undefined) this.ctx.inferArgs(p.type, argTypes[i]!, new Set(names.slice()), bindings, { start: e.args[i]!.start, end: e.args[i]!.end });
        i++;
      }
    }
    // A parameter neither written nor inferred takes its default, seeing those before it.
    for (let i: usize = 0; i < names.length; i++) {
      const d: Ref<TypeNode | undefined> = written.typeParams[i]!.default;
      if (!bindings.has(names[i]!) && d !== undefined) bindings.set(names[i]!, this.ctx.resolveWith(cloneTypeNode(d), joinedScope(scope, bindings)));
    }
    for (let i: usize = 0; i < names.length; i++) {
      const n = names[i]!;
      const bound = bindings.get(n);
      if ((bound === undefined)) throw new CompileError("E0104", `can't infer a type for '${n}' in this call of ${name}; pass it, as in '${(e.callee as { name?: string }).name ?? "f"}<i64>(...)'`, e.start, e.end);
      const constraint = written.typeParams[i]!.constraint !== undefined ? cloneTypeNode(written.typeParams[i]!.constraint!) : undefined;
      if (constraint !== undefined) {
        const limit = this.ctx.resolveWith(constraint, joinedScope(scope, bindings));
        const reason = typeof limit !== "string" && this.ctx.typing().kindOf(limit) === "interface" ? unsatisfied(bound, limit as InterfaceType, this.ctx.members(), { start: e.start, end: e.end }) : this.ctx.tables().typing.fits(bound, limit) ? undefined : `'${this.ctx.typing().show(bound)}' is not a '${this.ctx.typing().show(limit)}'`;
        if (reason !== undefined) throw new CompileError("E0107", `type '${this.ctx.typing().show(bound)}' does not satisfy the constraint '${this.ctx.typing().show(limit)}' of '${n}' in ${name}: ${reason}`, e.start, e.end);
      }
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      const declared = this.ctx.resolveWith(written.params[i]!.type!, joinedScope(scope, bindings));
      // An optional parameter is an Option, as a call may leave it empty.
      const want = written.params[i]!.optional ? this.ctx.tables().typing.unionType([declared, "null"]) : declared;
      this.coerceAs(e.args[i]!, argTypes[i]!, want, "argument of type ", " is not assignable to parameter of type ", "");
    }
    const returns = this.ctx.resolveWith(written.returns, joinedScope(scope, bindings));
    const throws = written.throws !== undefined ? this.ctx.resolveWith(written.throws, joinedScope(scope, bindings)) : undefined;
    return { type: returns, throws, what: name };
  }

  // A generic function value, or a generic arrow, rewritten as an arrow calling it with its
  // arguments: given a function type, its parameters take that type's, and the call inside
  // infers the generic function's types from them.
  /** @throws {CompileError} */
  private instanceArrow(this: Mut<this>, e: Ref<Expr>): Expr | undefined {
    if (e.kind === "arrow" && e.typeParams.some((p) => !isLifetime(p))) {
      const lifted = this.ctx.liftArrow(e);
      return this.identArrow(lifted) ?? lifted;
    }
    return this.identArrow(e);
  }
  /** @throws {CompileError} */
  private identArrow(this: Mut<this>, e: Ref<Expr>): Expr | undefined {
    if (e.kind !== "ident") return undefined;
    const name = this.genericNamed(e);
    const named = name === undefined ? undefined : this.bodyNamed(name);
    if (named === undefined) return undefined;
    const f = cloneSignature(named);
    const at = { start: e.start, end: e.end };
    this.plainParams(f, e);
    // Its parameters keep the names it declares, unless one would hide it.
    const names = f.params.map((p, i) => (p.pattern.kind === "ident" && p.pattern.name !== name ? p.pattern.name : `arg${i}`));
    const params: Param[] = names.map((n): Param => ({ ...at, id: nextId(this.ctx.tables().ids), pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: n, ...at }, type: undefined, optional: false, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false }));
    const call: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: name!, ...at }, typeArgs: [], args: names.map((n): Expr => ({ id: nextId(this.ctx.tables().ids), kind: "ident", name: n, ...at })), optional: false, ...at };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replace(e, { id: 0, kind: "arrow", move: false, async: false, typeParams: [], params, returnType: undefined, body: call, ...at });
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // The generic function a name used as a value stands for: a top-level one, or a generic
  // arrow or nested function lifted out of its body, under the name it was lifted to.
  private genericNamed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>): string | undefined {
    const local = this.ctx.lookup(e.name, undefined);
    const written = local === undefined ? undefined : this.lc(local).type;
    const held = this.heldBy(written);
    const r = this.recOf(held);
    const generic = local !== undefined ? this.lc(local).generic : undefined;
    let name: string | undefined = local !== undefined ? this.ctx.view().arenas.bodyOf(generic)?.name : undefined;
    if (name === undefined && r?.kind === "closure") name = r.generic;
    if (name === undefined && local === undefined && genericIn(this.bodyNamed(e.name))) name = e.name;
    return name;
  }

  // An arrow passes each of its arguments on, so a parameter a call may leave out or spread
  // into has nothing to take it from.
  /** @throws {CompileError} */
  private plainParams(this: Mut<this>, f: Ref<Body>, e: Ref<Expr>): void {
    let oddAt: i64 = -1;
    for (let k: usize = 0; k < f.params.length; k++) if (oddAt < 0 && (this.ctx.view().defaulted.has(f.params[k]!) || f.params[k]!.comptime || f.params[k]!.rest)) oddAt = k as i64;
    if (oddAt >= 0) {
      const odd: Ref<Param> = f.params[oddAt as usize]!;
      throw unsupported(odd.comptime ? "generic functions with comptime parameters used as values" : odd.rest ? "generic functions with rest parameters used as values" : "generic functions with defaulted parameters used as values", e);
    }
  }

  // `f<T>` as a value: an arrow taking f's parameters with its type arguments put in, calling
  // `f<T>` with them, so it is the one instance of f those arguments make.
  /** @throws {CompileError} */
  private instantiationArrow(this: Mut<this>, e: Ref<Extract<Expr, { kind: "instantiation" }>>): Expr {
    const base: Ref<Expr> = e.expr;
    const name = base.kind === "ident" ? this.genericNamed(base) : undefined;
    const named = name === undefined ? undefined : this.bodyNamed(name);
    if (named === undefined) throw unsupported("instantiation expressions of anything but a generic function's name", e);
    const f = cloneSignature(named!);
    this.plainParams(f, e);
    let typeParams: TypeParam[] = [];
    if (f.typeParams !== undefined) for (const p of f.typeParams!) if (!isLifetime(p)) typeParams.push(cloneTypeParam(p));
    const counted = `expected ${typeParams.length} type argument${typeParams.length === 1 ? "" : "s"}, but got ${e.typeArgs.length}`;
    if (e.typeArgs.length > typeParams.length) throw new CompileError("E0106", counted, e.start, e.end);
    let given = new Map<string, TypeNode>();
    for (let k: usize = 0; k < typeParams.length; k++) {
      const p: Ref<TypeParam> = typeParams[k]!;
      if (k < e.typeArgs.length) given.set(p.name, cloneTypeNode(e.typeArgs[k]!));
      else if (p.default !== undefined) given.set(p.name, cloneTypeNode(p.default!));
      else throw new CompileError("E0106", counted, e.start, e.end);
    }
    const at = { start: e.start, end: e.end };
    const names = f.params.map((p, i) => (p.pattern.kind === "ident" && p.pattern.name !== name ? p.pattern.name : `arg${i}`));
    let params: Param[] = [];
    for (let k: usize = 0; k < f.params.length; k++) {
      const written: Ref<Param> = f.params[k]!;
      const type = written.type === undefined ? undefined : substituted(this.ctx.tables().ids, written.type!, given);
      params.push({ ...at, id: nextId(this.ctx.tables().ids), pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: names[k]!, ...at }, type, optional: written.optional, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false });
    }
    let typeArgs: TypeNode[] = [];
    for (const t of e.typeArgs) typeArgs.push(cloneTypeNode(t));
    const call: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: name!, ...at }, typeArgs, args: names.map((n): Expr => ({ id: nextId(this.ctx.tables().ids), kind: "ident", name: n, ...at })), optional: false, ...at };
    const returnType = f.returnType === undefined ? undefined : substituted(this.ctx.tables().ids, f.returnType!, given);
    const throws = f.throws === undefined ? undefined : substituted(this.ctx.tables().ids, f.throws!, given);
    let made: Extract<Expr, { kind: "arrow" }> = { id: 0, kind: "arrow", move: false, async: false, typeParams: [], params, returnType, throws, body: call, ...at };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replace(e, made);
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // The Dyn of an interface a value meeting `t` is boxed into: `t` itself, or the one in an
  // Option, as an optional field's.
  private boxedIn(this: Mut<this>, t: Type): DynType | undefined {
    if (this.boxesInto(t)) return t as DynType;
    const r = this.recOf(t);
    if (r?.kind === "union" && r.members.length === 2 && r.members.includes("null")) {
      const other = r.members.find((m) => m !== "null")!;
      return this.boxesInto(other) ? (other as DynType) : undefined;
    }
    return undefined;
  }

  // Whether a value meeting `u` is boxed into it: a Dyn of an interface, not of a function or a
  // promise.
  private boxesInto(this: Mut<this>, u: Type): boolean {
    const r = this.recOf(u);
    if (r?.kind !== "dyn") return false;
    const of = r.of;
    return !this.ctx.typing().callableOf.has(of) && this.ctx.typing().promiseElement(of) === undefined;
  }

  // A generic function named as a value: its own type, each call of which instantiates it.
  /** @throws {CompileError} */
  private genericValue(this: Mut<this>, f: Ref<Body>, e: Ref<Expr>): Type {
    if ((f.foreign === true)) throw unsupported(`${(f.rust !== undefined) ? "Rust" : "C"} functions used as values`, e);
    return this.ctx.tables().typing.genericFunctionType(f.name, "a generic function");
  }

  // The generic function a generic function value names, when the callee is a local or a field
  // holding one; read for nothing else, it is called directly, in this instance.
  /** @throws {CompileError} */
  private genericTarget(this: Mut<this>, callee: Ref<Expr>, receiver: Type | undefined): Ref<Body> | undefined {
    let held: Type | undefined = undefined;
    if (callee.kind === "ident") {
      const localId = this.ctx.lookup(callee.name, undefined);
      const local = localId === undefined ? undefined : this.lc(localId);
      if ((local === undefined)) return undefined;
      held = local.type;
      const localKey = local.localId;
      if (this.ctx.tables().session.plain === true) this.ctx.locals().setId(callee.id, localKey);
      else this.ctx.locals().set(cloneExpr(callee), localKey);
    } else if (callee.kind === "member" && this.pure(callee) && receiver !== undefined && (this.kindOf(receiver) === "class" || this.kindOf(receiver) === "object")) {
      if (this.kindOf(receiver) === "class" && (this.inheritedOf(receiver as ClassType as ClassType, "methods", callee.name) !== undefined)) return undefined;
      held = this.ctx.typing().field(receiver as ObjectType | ClassType as ClassType | ObjectType, callee.name)?.type;
      // A getter on the way runs code the direct call would skip.
      const t = this.heldBy(held);
      const r = this.recOf(t);
      if (r?.kind === "closure" && (r.generic !== undefined) && this.throughGetter(callee)) throw unsupported("calls of a generic function value read through a getter", callee);
    }
    if (held === undefined) return undefined;
    const t = this.heldBy(held)!;
    const r = this.recOf(t);
    return r?.kind === "closure" && (r.generic !== undefined) ? this.bodyNamed(r.generic) : undefined;
  }

  // A name or `this`, or fields read from one, which reading has no effect of its own unless a
  // getter is on the way.
  private pure(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.pureNow(now) : this.pureNow(given);
  }
  private pureNow(this: Mut<this>, e: Ref<Expr>): boolean {
    return e.kind === "ident" || e.kind === "this" || (e.kind === "member" && !e.optional && this.pure(e.object));
  }

  /** @throws {CompileError} */
  private throughGetter(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.throughGetterNow(now) : this.throughGetterNow(given);
  }
  /** @throws {CompileError} */
  private throughGetterNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "member") return false;
    const object = this.ctx.held().types.get(e.object);
    const held = this.heldBy(object);
    const getter = this.kindOf(held) === "class" && this.inheritedOf(held as ClassType, "getters", e.name) !== undefined;
    return getter || this.throughGetter(e.object);
  }

  // `double` named where a value is wanted becomes `(x) => double(x)`, its parameters and their
  // types its declaration's, capturing nothing, so it passes, stores and boxes as any closure.
  /** @throws {CompileError} */
  private functionValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>, fId: BodyId): Expr | undefined {
    const written = e.name;
    // A generic one given as a callback is the instance the callback's types make.
    if (genericIn(this.ctx.view().arenas.bodyOf(fId))) return this.instanceArrow(e);
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: written, start: e.start, end: e.end };
    return this.callingArrow(e.id, { start: e.start, end: e.end }, written, [written], fId, callee);
  }

  // A method named as a value, `c.get` or `this.handle`, is the closure calling it on that
  // receiver, which it borrows as any closure does. The receiver is `this` or a variable, so the
  // closure reads the same one each time.
  /** @throws {CompileError} */
  private methodValue(this: Mut<this>, id: usize, at: Span, from: Span, onThis: boolean, held: string, name: string, mId: BodyId): Expr {
    if (genericIn(this.ctx.view().arenas.bodyOf(mId))) throw unsupported("generic methods used as values", at);
    const receiver: Expr = onThis ? { id: nextId(this.ctx.tables().ids), kind: "this", start: from.start, end: from.end } : { id: nextId(this.ctx.tables().ids), kind: "ident", name: held, start: from.start, end: from.end };
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: receiver, name, optional: false, start: at.start, end: at.end };
    const avoid = onThis ? [name] : [name, held];
    return this.callingArrow(id, at, onThis ? `this.${name}` : `${held}.${name}`, avoid, mId, callee)!;
  }

  // The method `name` read on `this`, or on the variable `held`, names: one of the class of its
  // instance, which has no field of that name.
  /** @throws {CompileError} */
  private methodNamed(this: Mut<this>, onThis: boolean, held: string, name: string): BodyId | undefined {
    let t: Type | undefined = undefined;
    if (onThis) t = this.ctx.st.self?.type;
    else {
      const local = this.ctx.lookup(held, undefined);
      if (local !== undefined) {
        const written = this.lc(local).type;
        t = this.ctx.tables().typing.lower(written);
      }
    }
    if (t === undefined || typeof t === "string") return undefined;
    const r = this.recOf(t);
    const plain = r?.kind === "ref" ? r.to : t;
    if (typeof plain === "string" || this.recOf(plain)?.kind !== "class") return undefined;
    if (this.ctx.typing().field(plain, name) !== undefined) return undefined;
    const classId = this.ctx.classOf(plain as ClassType);
    return this.inheritedIn(classId, "methods", name)?.bodyId;
  }

  // The closure calling `callee` with the parameters of the function `fId`, in place of the node
  // `id` at `e`; `written` is how the function is named in messages, and `avoid` the names its
  // parameters can't take.
  /** @throws {CompileError} */
  private callingArrow(this: Mut<this>, id: usize, e: Span, written: string, avoid: Ref<string[]>, fId: BodyId, callee: Expr): Expr | undefined {
    const f = this.ctx.view().arenas.bodyOf(fId);
    if (f.foreign === true) throw unsupported(`${f.rust !== undefined ? "Rust" : "C"} functions used as values`, e);
    // A package's function Fish couldn't type is refused where it is used as a value too.
    let refused = f.js !== undefined ? this.ctx.tables().typing.jsUncalled.get(f) : undefined;
    if (refused !== undefined) {
      if (refused.note === undefined) refused.note = { message: `'${f.js!.name}' is used here`, start: e.start, end: e.end };
      throw refused;
    }
    if (f.throws !== undefined) throw unsupported("functions that throw used as values", e);
    for (const p of f.params) {
      if (this.ctx.view().defaulted.has(p) || p.comptime || p.rest) throw unsupported(p.comptime ? "functions with comptime parameters used as values" : p.rest ? "functions with rest parameters used as values" : "functions with defaulted parameters used as values", e);
    }
    // Typed where it is declared, so a type name means what it means there.
    // A function it takes is a stored callable, as a function type's parameters are.
    let types: Type[] = [];
    const fnInstance = this.ctx.instanceOf(fId, undefined);
    for (const t of this.ctx.paramTypes(fnInstance)) {
      const bound = this.boundFunction(t);
      const fn = bound !== undefined ? bound : t;
      const r = this.recOf(fn);
      const stored = r?.kind === "function" && r.generic === undefined ? this.ctx.tables().typing.stored(fn as FunctionType) : t;
      if (this.kindOf(stored) === "function" || this.kindOf(stored) === "closure" || this.boundFunction(stored) !== undefined) throw unsupported("functions taking functions used as values", e);
      types.push(stored);
    }
    const at = { start: e.start, end: e.end };
    // A parameter keeps its name unless it would hide the function, or has none of its own.
    const declared = this.ctx.view().arenas.bodyOf(fId);
    let names: string[] = [];
    let optional: boolean[] = [];
    let i: usize = 0;
    for (const p of declared.params) {
      names.push(p.pattern.kind === "ident" && !avoid.includes(p.pattern.name) && p.pattern.name !== declared.name ? p.pattern.name : `${avoid[0]!}-arg${i}`);
      optional.push(p.optional);
      i++;
    }
    let clones: boolean[] = [];
    for (const t of types) clones.push(!this.ctx.typing().isCopy(t));
    let params: Param[] = [];
    for (let i: usize = 0; i < names.length; i++) {
      const id = nextId(this.ctx.tables().ids);
      const p: Param = { start: at.start, end: at.end, id, pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: names[i]!, start: at.start, end: at.end }, type: undefined, optional: optional[i]!, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false };
      this.ctx.tables().presetParams.set(cloneParam(p), types[i]!);
      const tables = this.ctx.tables();
      tables.namedParams.set(cloneParam(p), { fn: written, names: names.slice(), clones: clones.slice() });
      params.push(p);
    }
    let args: Expr[] = [];
    for (const n of names) args.push({ id: nextId(this.ctx.tables().ids), kind: "ident", name: n, start: at.start, end: at.end });
    const callId = nextId(this.ctx.tables().ids);
    const call: Expr = { id: callId, kind: "call", callee, typeArgs: [], args, optional: false, start: at.start, end: at.end };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replaceAt(id, { id: 0, kind: "arrow", move: false, async: false, typeParams: [], params, returnType: undefined, body: call, start: at.start, end: at.end });
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // The nested function a name calls, unless it is async, whose future holds what it uses. A
  // closure owning what it captures, async or `move`, takes the function as made where it is.
  private nestedFunction(this: Mut<this>, name: string): LocalId | undefined {
    if (this.ctx.st.owning) return undefined;
    const local = this.ctx.peek(name);
    return local !== undefined && this.ctx.nestedLocal(local) ? local : undefined;
  }

  // `name(...)` on a nested function builds its environment for the call from this body's
  // bindings for what it captures, so a closure calling it captures those, not the function,
  // and changes what the function changes.
  /** @throws {CompileError} */
  private nestedCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "ident" }>>, local: LocalId): { type: Type; what: string } {
    this.nestedEnv(e, local, callee);
    const type = this.lc(local).type;
    return this.closureCall(e, callee, type);
  }

  // Records this body's bindings for what a nested function captures, captured if need be,
  // each changing where the function changes it.
  /** @throws {CompileError} */
  private nestedEnv(this: Mut<this>, e: Ref<Expr>, local: LocalId, at: Ref<Extract<Expr, { kind: "ident" }>>): void {
    const written = this.lc(local).type;
    const lowered = this.ctx.tables().typing.lower(written);
    const called = this.ctx.closureBody(lowered as ClosureType);
    const captures = [...this.inst(called).captures!.entries()];
    let env: LocalId[] = [];
    for (const [alias, id] of captures) {
      // A closure captures it here, where the variable is named only through the function.
      const from = id as LocalId;
      const name = this.lc(from).name;
      const id2714_1 = nextId(this.ctx.tables().ids);
      const mine = this.ctx.reach(from, { id: id2714_1, kind: "ident", name, start: at.start, end: at.end });
      const changed = this.inst(called).changed;
      if (changed !== undefined && changed.has(alias)) this.changesLocal(mine, "", "change", at, false);
      env.push(mine);
    }
    this.ctx.envOf(e, called, env);
  }

  // A call of a closure held by a variable runs the closure's body.
  /** @throws {CompileError} */
  private closureCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, known?: Type): { type: Type; what: string } {
    const held = known ?? this.value(callee);
    const name = callee.kind === "ident" ? `'${callee.name}'` : "this function";
    const through = this.heldBy(held)!;
    // A generic function value reached here isn't a name or a field, which `callee` calls.
    const r = this.recOf(through);
    if (r?.kind === "closure" && (r.generic !== undefined)) throw unsupported("calls of a generic function value that isn't a name or a field", callee);
    if (this.isCallable(through)) return this.callableCall(e, callee, through as DynType);
    // A parameter of a function type calls it through its signature; its instance, the
    // closure it was given.
    const bound = this.boundFunction(held);
    const type = this.recOf(bound !== undefined ? bound : held);
    if (type === undefined || (type.kind !== "closure" && type.kind !== "function")) {
      const bound = this.boundFunction(held);
      throw new CompileError("E0503", `this expression is not callable: type '${this.ctx.typing().show(bound !== undefined ? bound : held)}' has no call signatures`, callee.start, callee.end);
    }
    if (type.kind === "function" && (type.generic !== undefined)) {
      const got = this.familyCall(e, type, name);
      if (got.throws !== undefined) this.ctx.raise(e, got.throws, name);
      return got;
    }
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${name} takes no type arguments`, e.start, e.end);
    const params: Type[] = type.params.slice();
    const declaredThrows = type.throws;
    const declaredReturns = type.returns;
    const closure = type.kind === "closure" ? this.ctx.closureBody((bound !== undefined ? bound : held) as ClosureType) : undefined;
    if (closure !== undefined) {
      const closureBody = this.inst(closure).body;
      const params = this.ctx.view().arenas.bodyOf(closureBody).params.map((p) => cloneParam(p));
      this.arity(e.args.length, params, e);
    }
    else if (e.args.length !== params.length) {
      throw new CompileError("E0501", `expected ${params.length} argument${params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    }
    let i: usize = 0;
    for (const a of e.args) {
      if (a.kind !== "arrow" || this.isCallable(params[i]!)) this.expect(a, params[i]!);
      const t = this.value(a);
      let shown: Type = params[i]!;
      if (closure !== undefined) {
        const closureBody = this.inst(closure).body;
        const written = this.ctx.view().arenas.bodyOf(closureBody).params;
        const param = i < written.length ? cloneParam(written[i]!) : undefined;
        const defaulted = param !== undefined ? this.defaultedArg(a, t, param) : undefined;
        if (defaulted !== undefined) shown = defaulted;
      }
      this.coerceArg(a, t, params[i]!, shown);
      i++;
    }
    const given = this.ctx.tables().typing.lower(held);
    const run = this.recOf(given);
    if (run?.kind === "closure") {
      const body = this.ctx.closureBody(given as ClosureType);
      this.ctx.calls().set(e, body);
    }
    // The closure it runs throws what it throws, which its function type may only widen.
    const error = run?.kind === "closure" ? run.throws : declaredThrows;
    if (error !== undefined) this.ctx.raise(e, error, name);
    // Where the signature says `Promise<T>`, the call gives the future of the closure it was given.
    const returns = run?.kind === "closure" && this.ctx.typing().promiseElement(declaredReturns) !== undefined ? run.returns : declaredReturns;
    // An async arrow's future holds a copy of what it captured, references too.
    if (this.kindOf(returns) === "future" && this.ctx.typing().holdsRef(returns)) this.borrowsAt(e, [cloneExpr(callee)]);
    return { type: returns, what: name };
  }

  // `String.fromCharCode(...units)` and `String.fromCodePoint(...points)`: the arguments, spreads
  // of arrays among them, become one array of `u16` or `u32`.
  /** @throws {CompileError} */
  private stringStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name === "raw") return this.rawCall(e);
    if (callee.name !== "fromCharCode" && callee.name !== "fromCodePoint") throw new CompileError("E0502", `'String' has no '${callee.name}' yet; it has 'fromCharCode', 'fromCodePoint' and 'raw'`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'String.${callee.name}' takes no type arguments`, e.start, e.end);
    if (e.args.length === 1 && this.ctx.view().stringBuilds.has(e)) return this.stringBuilt(e, callee.name, e.args[0]!);
    const at = e.args.length > 0 ? { start: e.args[0]!.start, end: e.args[e.args.length - 1]!.end } : { start: e.end, end: e.end };
    let elements: Elements = [];
    for (const a of e.args) elements.push(cloneExpr(a));
    const gathered: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements, start: at.start, end: at.end };
    return this.stringBuilt(e, callee.name, gathered);
  }

  // `String.fromCharCode` and `fromCodePoint` over the array of units or points they gather.
  /** @throws {CompileError} */
  private stringBuilt(this: Mut<this>, e: Ref<Call>, name: string, gathered: Ref<Expr>): { type: Type; what: string } {
    const each: Type = name === "fromCharCode" ? "u16" : "u32";
    const many = this.ctx.tables().typing.arrayType(each);
    this.expect(gathered, many);
    const t = this.value(gathered);
    const arg2811_1 = `'String.${name}' takes ${name === "fromCharCode" ? "u16" : "u32"} values, and these are '${this.ctx.typing().show(t)}'`;
    this.coerce(gathered, t, many, arg2811_1);
    const tables = this.ctx.tables();
    const made = tables.rewrites.replace(e, { ...e, args: [cloneExpr(gathered)] });
    this.ctx.tables().stringBuilds.setId(made.id, name === "fromCharCode" ? "units" : "points");
    return { type: "string", what: `'String.${name}'` };
  }

  // `String.raw({ raw: ["a", "b"] }, x)`: the strings with the values between them, as the tag
  // gives them, missing values empty as in JavaScript.
  /** @throws {CompileError} */
  private rawCall(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'String.raw' takes no type arguments", e.start, e.end);
    const strings = e.args.length > 0 ? rawStrings(e.args[0]!) : undefined;
    if (strings === undefined) {
      const at = e.args.length > 0 ? { start: e.args[0]!.start, end: e.args[0]!.end } : { start: e.start, end: e.end };
      throw new CompileError("E0504", "'String.raw' called as a function takes '{ raw: [...] }' holding an array of string literals first, so its text is known while compiling", at.start, at.end);
    }
    // JavaScript evaluates the values it drops, so a value past the last string is refused rather than left out.
    const allowed = strings.length > 0 ? strings.length - 1 : 0;
    if (e.args.length - 1 > allowed) throw new CompileError("E0504", `'String.raw' has ${strings.length} string(s) here, so it takes at most ${allowed} value(s) after them`, e.args[allowed + 1]!.start, e.args[e.args.length - 1]!.end);
    let values: Expr[] = [];
    for (let i: usize = 1; i < e.args.length; i++) {
      if (e.args[i]!.kind === "spread") throw new CompileError("E0504", "'String.raw' takes its values one by one, not spread", e.args[i]!.start, e.args[i]!.end);
      values.push(cloneExpr(e.args[i]!));
    }
    const made = this.ctx.tables().rewrites.replace(e, rawTemplate(strings, values, { start: e.start, end: e.end }));
    return { type: this.typeOf(made), what: "'String.raw'" };
  }

  // A call of one of a string's methods, which takes its arguments as the method's parameters.
  /** @throws {CompileError} */
  private stringCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, receiver: Type): { type: Type; what: string } {
    const linked = this.linked(callee);
    this.text(callee.object, receiver, linked);
    // A method that may take a regex looks at its first argument to see which it was given.
    const first = REGEX_METHODS.has(callee.name) && e.args.length > 0 ? this.value(e.args[0]!) : undefined;
    const rx = first === undefined ? undefined : this.asRegex(first);
    if (rx !== undefined) {
      const other = this.ctx.tables().typing.lower(first!) !== rx;
      return this.regexStringCall(e, callee, rx, other);
    }
    if (first !== undefined && stringMethods(this.ctx.tables().typing)[callee.name] === undefined) throw new CompileError("E0508", `'${callee.name}' takes a regex, like '${callee.name}(/x/${callee.name === "matchAll" ? "g" : ""})'; Fish doesn't turn a string into one`, e.args[0]!.start, e.args[0]!.end);
    // `concat` takes any number of strings, as `+` joins them.
    if (callee.name === "concat") {
      for (const a of e.args) {
        if (a.kind === "spread") throw new CompileError("E0801", "a spread into 'concat' isn't supported yet; join the array instead, as in 's + parts.join(\"\")'", a.start, a.end);
        const t = this.value(a);
        const lowered = this.ctx.tables().typing.lower(t);
        if (!stringLike(this.ctx.tables().typing, lowered)) throw new CompileError("E0504", `'concat' takes strings, and this is '${this.ctx.typing().show(t)}'; convert it with 'String(x)'`, a.start, a.end);
        this.coerce(a, t, "string", "");
      }
      return { type: "string", what: "'concat'" };
    }
    const method = stringMethods(this.ctx.tables().typing)[callee.name];
    if (method === undefined) throw new CompileError("E0502", `strings have no method '${callee.name}' yet${didYouMean(callee.name, Object.keys(stringMethods(this.ctx.tables().typing)))}`, callee.start, callee.end);
    const [params, returns, required] = method;
    if (e.args.length < required || e.args.length > params.length) {
      const count = required === params.length ? `${required}` : `${required} or ${params.length}`;
      throw new CompileError("E0504", `'${callee.name}' takes ${count} argument${params.length === 1 ? "" : "s"}`, e.start, e.end);
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      const t = i === 0 && first !== undefined ? first : this.value(e.args[i]!);
      this.coerceAs(e.args[i]!, t, params[i]!, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: returns, what: `'${callee.name}'` };
  }

  // A string method taking a regex: `g` decides whether \`replace\`, \`match\` and \`split\` use
  // every match or the first, and \`matchAll\` and \`replaceAll\` need it, as JavaScript requires.
  /** @throws {CompileError} */
  private regexStringCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, rx: RegexType, generic: boolean): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    const global = this.ctx.typing().rec(rx).flags.includes("g");
    const typed = (this.ctx.typing().rec(rx).any === undefined) || generic;
    if (e.optional || callee.optional) throw new CompileError("E0508", `${what} with a regex is called without '?.'`, e.start, e.end);
    const most: usize = name === "search" || name === "match" || name === "matchAll" ? 1 : 2;
    if (e.args.length > most || (name.startsWith("replace") && e.args.length < 2)) {
      throw new CompileError("E0508", name.startsWith("replace") ? `${what} takes a regex and what replaces each match: a string, or an arrow function` : name === "split" ? "'split' takes a regex and an optional limit" : `${what} takes one regex`, e.start, e.end);
    }
    // What these give, or whether they may run, depends on the flags, which a 'RegExp' kept here
    // doesn't show.
    if (!typed && (name === "match" || name === "matchAll" || name === "replaceAll")) throw this.untypedMatches(what, e);
    if ((name === "matchAll" || name === "replaceAll") && !global) throw new CompileError("E0508", `${what} needs a regex with the 'g' flag, as JavaScript requires`, e.args[0]!.start, e.args[0]!.end);
    if (name === "matchAll" && !typed) throw this.untypedMatches(what, e);
    if (name === "split" && e.args.length > 1) {
      const t = this.value(e.args[1]!);
      if (t !== "i64" && t !== "usize" && !this.adapt(e.args[1]!, "i64")) throw new CompileError("E0504", `a limit is an 'i64', not '${this.ctx.typing().show(t)}'`, e.args[1]!.start, e.args[1]!.end);
    }
    if (name.startsWith("replace")) this.replacement(e, rx, typed, what);
    this.ctx.tables().regexStringCalls.setId(e.id, name);
    return { type: regexStringType(this.ctx.tables().typing, name, rx, !typed), what };
  }

  // What replaces each match: a string with $ patterns, or an arrow function given the match,
  // each capture, the offset, the string and, when the pattern names them, the groups.
  /** @throws {CompileError} */
  private replacement(this: Mut<this>, e: Ref<Call>, rx: RegexType, typed: boolean, what: string): Type {
    return this.replacementBy(e.args[1]!, rx, typed, what, e);
  }
  /** @throws {CompileError} */
  private replacementBy(this: Mut<this>, given: Ref<Expr>, rx: RegexType, typed: boolean, what: string, call: Ref<Call>): Type {
    if (given.kind !== "arrow") {
      const t = this.read(given);
      if (!stringLike(this.ctx.tables().typing, t)) throw new CompileError("E0508", `what replaces each match is a string or an arrow function, not '${this.ctx.typing().show(t)}'`, given.start, given.end);
      // With named groups, $<name> must name one, as JavaScript's early check would if it had one.
      let names = new Set<string>();
      const captures = this.ctx.typing().rec(rx).captures;
      for (const c of captures) if (c.name !== undefined) names.add(c.name);
      if (given.kind === "string" && names.size > 0) {
        for (const m of given.value.matchAll(/\$\$|\$<([^>]*)>/g)) {
          const group = m[1];
          if (group !== undefined && !names.has(group)) throw new CompileError("E0508", `the regex has no group named '${group}' for '${m[0]}'${didYouMean(group, names)}`, given.start, given.end);
        }
      }
      if (t !== "string") this.coerce(given, t, "string", "");
      return "string";
    }
    if (!typed) throw this.untypedMatches(what, call);
    const match = this.ctx.tables().typing.matchType(rx);
    const groups = this.ctx.typing().field(match, "groups")?.type;
    let params: Type[] = ["string"];
    const elements = this.ctx.typing().elementsOf(match);
    for (let i: usize = 1; i < elements.length; i++) params.push(elements[i]!);
    params.push("i64");
    params.push("string");
    if (groups !== undefined) params.push(this.ctx.tables().typing.refType(groups, false));
    let names: string[] = ["match"];
    const count = this.ctx.typing().rec(rx).captures.length;
    for (let i: usize = 0; i < count; i++) names.push(`p${i + 1}`);
    names.push("offset");
    names.push("string");
    if (groups !== undefined) names.push("groups");
    if (given.params.length > params.length) throw new CompileError("E0508", `the replacing function is given ${names.join(", ")}`, given.params[params.length]!.start, given.params[params.length]!.end);
    const fn = this.ctx.tables().typing.functionType(names.slice(), params.slice(), "string");
    this.expect(given, fn);
    const called = this.value(given);
    const c = this.recOf(called);
    if (c?.kind !== "closure") throw new CompileError("E0508", "what replaces each match is a string or an arrow function", given.start, given.end);
    const takes = c.params.slice();
    const returns = c.returns;
    this.runsOften(called as ClosureType, "replace", "its function once per match", given);
    for (let i: usize = 0; i < takes.length; i++) {
      if (i < given.params.length) this.passedExactly("replace", params[i]!, takes[i]!, given.params[i]!, given.params[i]!);
      else this.passedExactly("replace", params[i]!, takes[i]!, undefined, given);
    }
    if (!this.ctx.tables().typing.fits(returns, "string")) throw new CompileError("E0508", `the replacing function gives the string each match becomes, not '${this.ctx.typing().show(returns)}'`, given.start, given.end);
    return "string";
  }
  // Why a string method can't take a 'RegExp' kept where its pattern isn't known.
  private untypedMatches(what: string, at: Ref<Span>): CompileError {
    return new CompileError("E0508", `${what} types its matches from the regex's pattern, which isn't known for a 'RegExp' kept here; call it where the regex is written, or pass the regex as a parameter`, at.start, at.end);
  }

  // An array's method: `push` moves a value in at the end; `pop` takes the last one out, or
  // gives an empty Option. Both change the array.
  /** @throws {CompileError} */
  private arrayCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedName(array);
    if ((typed !== undefined) && (callee.name === "subarray" || callee.name === "set")) this.ctx.exprsState.once.add(callee.object.id);
    // `subarray` is a copy, as `slice` is: a typed array owns its elements, so a write to it
    // doesn't reach the array it came from.
    // Its positions, like set's offset, may be an `i64` or a `usize`, as JavaScript code holding
    // positions in either ports as written.
    if ((typed !== undefined) && callee.name === "subarray") {
      const id = nextId(this.ctx.tables().ids);
      let args: Expr[] = [];
      for (const a of e.args) args.push(this.arrayLength(a, false));
      const slice: Expr = { ...callee, id, name: "slice" };
      const made = this.become(e, { ...e, callee: slice, args });
      const from = this.placeText(callee.object);
      this.ctx.exprsState.subarrays.setId(made.id, from);
      return this.callMade(made);
    }
    if (typed === "Buffer" && (BUFFER_METHODS.has(callee.name) || BUFFER_WIDTHS.has(callee.name) || BUFFER_WRITE_WIDTHS.has(callee.name) || this.bufferSearch(e, callee))) return this.bufferCall(e, callee);
    if (typed === "Buffer" && BUFFER_REFUSED.has(callee.name)) throw new CompileError("E0801", `'buf.${callee.name}' isn't supported yet; a Buffer has toString, equals, compare, write, copy, the swaps and the read and write methods, and the methods of a Uint8Array`, callee.start, callee.end);
    if (SUBARRAY_WRITES.has(callee.name)) this.readOnlySubarray(callee.object);
    // `set(source, offset?)` copies the source's elements in at the offset. The source comes
    // first, so one made from the target, as in `a.set(a.subarray(0, 3), 1)`, is made before the
    // target is borrowed to change; the target itself as the source is copied first.
    if (typed !== undefined && callee.name === "set") {
      if (e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", "'set' takes the array to copy in, and an optional offset", e.start, e.end);
      const at = { start: e.start, end: e.end };
      const written: Ref<Expr> = e.args[0]!;
      const root = placeRoot(written);
      const same = root !== undefined && root === placeRoot(callee.object);
      const source: Expr = same ? { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(written), name: "slice", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at } : cloneExpr(written);
      this.expect(source, array);
      const helper = `array typed set ${this.typedElement(this.ctx.typing().rec(array).element)}`;
      const offset = e.args.length > 1 ? this.arrayLength(e.args[1]!, false) : this.intAt(0n, at);
      const bytes = this.intAt(BigInt(typedSize(typed)), at);
      const call = this.typedCall(helper, [source, cloneExpr(callee.object), offset, bytes], at);
      const made = this.become(e, call);
      return this.callMade(made);
    }
    if (!ARRAY_METHODS.has(callee.name)) throw new CompileError("E0502", `arrays have no method '${callee.name}' yet${didYouMean(callee.name, [...ARRAY_METHODS])}`, callee.start, callee.end);
    if (REF_ARRAY_REFUSED.has(callee.name) && this.ctx.typing().holdsRef(this.ctx.typing().rec(array).element)) throw unsupported(`calls to '${callee.name}' on arrays of references`, callee);
    // Any other method would hand out a second copy of a mutable reference the array keeps.
    if (!MUT_ARRAY_ALLOWED.has(callee.name) && this.ctx.typing().holdsMut(this.ctx.typing().rec(array).element)) throw unsupported(`calls to '${callee.name}' on arrays of mutable references`, callee);
    if (this.linked(callee)) throw unsupported("optional chains calling array methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${callee.name}' takes no type arguments`, e.start, e.end);
    // Methods giving clones of the elements refuse elements that can't be cloned.
    if (["at", "find", "findLast", "filter", "slice", "concat", "fill", "entries", "values", "copyWithin", ...COPYING_METHODS].includes(callee.name) || ((callee.name === "reduce" || callee.name === "reduceRight") && e.args.length === 1)) this.clonable(this.ctx.typing().rec(array).element, callee, callee.name);
    if (callee.name === "flat") {
      const nested = this.ctx.tables().typing.lower(this.ctx.typing().rec(array).element);
      if (this.isArray(nested)) {
        const element = this.ctx.typing().rec(nested as ArrayType).element;
        this.clonable(element, { start: callee.start, end: callee.end }, "flat");
      }
    }
    // `entries()`, `keys()` and `values()` call the prelude's generators, which borrow the array
    // while they live and give `[i, element]` pairs, indexes and elements, each element a clone.
    if (Object.keys(ITERATORS).includes(callee.name)) {
      if (e.args.length > 0) throw new CompileError("E0504", `'${callee.name}' takes no arguments`, e.start, e.end);
      const helper: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: ITERATORS[callee.name]!, start: callee.start, end: callee.end };
      const none: TypeNode[] = [];
      const by: Expr = { ...e, callee: helper, args: [cloneExpr(callee.object)], typeArgs: none };
      const inner = this.ctx.tables().rewrites.replace(e, by);
      return this.callMade(inner);
    }
    // `toBase64(options?)` and `toHex()` on bytes call the prelude's encoders, which borrow them,
    // and `setFromBase64(s, options?)` and `setFromHex(s)` its decoders, which change them.
    if (Object.keys(BYTE_METHODS).includes(callee.name)) {
      const bytes = this.ctx.typing().rec(array).element;
      if (this.ctx.tables().typing.lower(bytes) !== "u8") throw new CompileError("E0504", `'${callee.name}' encodes bytes, a 'u8[]', not '${this.ctx.typing().show(array)}'`, callee.start, callee.end);
      const most: usize = callee.name === "toBase64" || callee.name === "setFromHex" ? 1 : callee.name === "setFromBase64" ? 2 : 0;
      const least: usize = callee.name.startsWith("set") ? 1 : 0;
      if (e.args.length > most || e.args.length < least) {
        const usage = callee.name === "toBase64" ? "'toBase64' takes an optional options object, as in '{ alphabet: \"base64url\", omitPadding: true }'"
          : callee.name === "setFromBase64" ? "'setFromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'"
          : callee.name === "setFromHex" ? "'setFromHex' takes one string of hex digits" : `'${callee.name}' takes no arguments`;
        throw new CompileError("E0504", usage, e.start, e.end);
      }
      const helper: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: BYTE_METHODS[callee.name]!, start: callee.start, end: callee.end };
      const none: TypeNode[] = [];
      let args: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) args.push(cloneExpr(a));
      const by: Expr = { ...e, callee: helper, args, typeArgs: none };
      const inner = this.ctx.tables().rewrites.replace(e, by);
      return this.callMade(inner);
    }
    if (this.readCopy(callee.object) && ["push", "pop", "sort", "shift", "unshift", "splice", "reverse", "fill", "copyWithin", "reserve", "shrinkToFit"].includes(callee.name)) {
      throw new CompileError("E0211", `'${callee.name}' changes its array, and this one is read through a Dyn, which gives a copy; change it through a method`, callee.start, callee.end);
    }
    const held = this.ctx.held().types.get(callee.object)!;
    if (this.isRefType(held)) this.ctx.coercions().set(callee.object, array);
    if (CALLBACK_METHODS.has(callee.name)) return this.callbackCall(e, callee, array);
    if (READING_METHODS.has(callee.name)) return this.readingCall(e, callee, array);
    if (callee.name === "sort" || callee.name === "toSorted") return this.sortCall(e, callee, array);
    if (COPYING_METHODS.has(callee.name)) return this.copyingCall(e, callee, array);
    // `at(i)`: a clone of the element at a position counted from either end, or nothing.
    if (callee.name === "at") {
      if (e.args.length !== 1) throw new CompileError("E0504", "'at' takes a position, like 'at(-1)' for the last element", e.start, e.end);
      const i: Ref<Expr> = e.args[0]!;
      this.expect(i, "i64");
      const t = this.value(i);
      this.coerceAs(i, t, "i64", "argument of type ", " is not assignable to parameter of type ", "");
      const element = this.ctx.typing().rec(array).element;
      return { type: this.ctx.tables().typing.unionType([element, "null"]), what: "'at'" };
    }
    if (CHANGING_METHODS.has(callee.name)) return this.changingCall(e, callee, array);
    const count: usize = callee.name === "push" ? 1 : 0;
    if (e.args.length !== count) throw new CompileError("E0504", `'${callee.name}' takes ${count === 1 ? "1 argument" : "no arguments"}`, e.start, e.end);
    if (!this.place(callee.object)) throw new CompileError("E0212", `'${callee.name}' changes its array, so call it on a variable or a field`, callee.start, callee.end);
    this.changeable(callee.object, callee.name === "push" ? "push to" : "pop from");
    const element = this.ctx.typing().rec(array).element;
    if (callee.name === "pop") return { type: this.ctx.tables().typing.unionType([element, "null"]), what: "'pop'" };
    this.expect(e.args[0]!, element);
    const t = this.value(e.args[0]!);
    this.coerceAs(e.args[0]!, t, element, "argument of type ", " is not assignable to parameter of type ", "");
    return { type: "void", what: "'push'" };
  }

  // `map`, `filter`, `find`, `some`, `every` and `reduce` run the callback on each element in
  // turn, given it as a shared borrow, or a copy when it copies, and its index. `filter` and
  // `find` give clones of what they keep, and `reduce` without an initial value starts from a
  // clone of the first element.
  /** @throws {CompileError} */
  private callbackCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce" || name === "reduceRight";
    if (reducing ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) {
      throw new CompileError("E0506", `'${name}' takes ${reducing ? "a callback and an optional initial value" : "1 argument, a callback like 'x => ...'"}`, e.start, e.end);
    }
    const made = this.namedFunction(e.args[0]!);
    if (made !== undefined) return this.callbackWith(e, callee, array, made);
    return this.callbackWith(e, callee, array, e.args[0]!);
  }

  /** @throws {CompileError} */
  private callbackWith(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType, callback: Ref<Expr>): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce" || name === "reduceRight";
    if (callback.kind !== "arrow") throw new CompileError("E0506", `'${name}' takes an arrow function written in place, or a function by name`, callback.start, callback.end);
    const init = e.args.length > 1 ? this.value(e.args[1]!) : undefined;
    const arg3102_1 = this.ctx.typing().rec(array).element;
    const element = this.ctx.typing().isCopy(this.ctx.typing().rec(array).element) ? this.ctx.typing().rec(array).element : this.ctx.tables().typing.refType(arg3102_1, false);
    const acc = !reducing ? undefined : init !== undefined ? this.ctx.typing().widenLet(init) : this.ctx.typing().rec(array).element;
    const params: Type[] = acc !== undefined ? [acc, element, "i64"] : [element, "i64"];
    if (callback.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${acc !== undefined ? "the accumulator, " : ""}the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed`, callback.params[params.length]!.start, callback.params[params.length]!.end);
    }
    const signature = this.ctx.tables().typing.functionType(acc !== undefined ? ["accumulator", "value", "index"] : ["value", "index"], params.slice(), "void");
    this.ctx.tables().typing.openThrows.add(signature);
    if (name === "map" || reducing) this.ctx.tables().elementArrows.addId(callback.id);
    this.expect(callback, signature);
    const called = this.value(callback);
    const c = this.recOf(called);
    if (c?.kind !== "closure") throw new CompileError("E0506", `'${name}' takes a callback like 'x => ...'`, callback.start, callback.end);
    if (c.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${acc !== undefined ? "the accumulator, " : ""}the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed`, callback.start, callback.end);
    }
    this.runsOften(called as ClosureType, name, "its callback once per element", callback);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < callback.params.length) this.passedExactly(name, params[i]!, c.params[i]!, callback.params[i]!, { start: callback.params[i]!.start, end: callback.params[i]!.end }, i + 1 !== params.length);
      else this.passedExactly(name, params[i]!, c.params[i]!, undefined, { start: callback.start, end: callback.end }, i + 1 !== params.length);
    }
    const gives = c.returns;
    if (this.holdsFuture(gives)) throw new CompileError("E0801", `'${name}' with a callback giving a Promise isn't supported yet; await each value in a 'for...of' loop instead`, callback.start, callback.end);
    if (PREDICATES.has(name) && gives !== "boolean") {
      throw new CompileError("E0506", `'${name}''s callback has to give a 'boolean', since Fish has no truthiness; this one gives '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    }
    if (acc !== undefined && !this.ctx.tables().typing.fits(gives, acc)) throw new CompileError("E0506", `'${name}''s callback gives the next accumulator, a '${this.ctx.typing().show(acc)}', but this one gives '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    if (name === "map" && gives === "void") throw new CompileError("E0506", `'map''s callback has to give a value to keep, not '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    const many = this.ctx.tables().typing.lower(gives);
    if (name === "flatMap" && (typeof many === "string" || this.ctx.typing().kindOf(many) !== "array")) {
      throw new CompileError("E0506", `'flatMap''s callback gives an array for each element, whose elements make up the result; this one gives '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    }
    const type = name === "map" ? this.ctx.tables().typing.arrayType(gives) : name === "flatMap" ? many : name === "filter" ? array : name === "find" || name === "findLast" ? this.ctx.tables().typing.unionType([this.ctx.typing().rec(array).element, "null"])
      : name === "findIndex" || name === "findLastIndex" ? "i64" : name === "forEach" ? "void" : acc ?? "boolean";
    if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
    return { type, what: `'${name}'` };
  }

  // `sort()` orders numbers numerically and strings by UTF-16 code units; `sort(compare)` by
  // the sign of what the comparator gives for two elements. Stable, and in place, so it gives
  // nothing.
  // `toSorted` checks as `sort` does, and gives the sorted copy.
  /** @throws {CompileError} */
  private sortCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    const copying = name === "toSorted";
    if (e.args.length > 1) throw new CompileError("E0506", `'${name}' takes an optional comparator like '(a, b) => a - b'`, e.start, e.end);
    if (!copying && !this.place(callee.object)) throw new CompileError("E0212", "'sort' sorts its array in place, so call it on a variable or a field", callee.start, callee.end);
    if (!copying) this.changeable(callee.object, "sort");
    const gives: { type: Type; what: string } = { type: copying ? array : "void", what: copying ? "'toSorted'" : "'sort', which sorts its array in place," };
    if (e.args.length === 0) {
      const arg3152_1 = this.ctx.typing().rec(array).element;
      const element = this.ctx.tables().typing.lower(arg3152_1);
      if (!isNumeric(element) && element !== "string") {
        throw new CompileError("E0506", `'${name}()' without a comparator orders numbers and strings, not '${this.ctx.typing().show(this.ctx.typing().rec(array).element)}'; give a comparator like '(a, b) => a.n - b.n'`, callee.start, callee.end);
      }
      return gives;
    }
    const made = this.namedFunction(e.args[0]!);
    if (made !== undefined) return this.sortWith(name, array, made, gives);
    return this.sortWith(name, array, e.args[0]!, gives);
  }

  /** @throws {CompileError} */
  private sortWith(this: Mut<this>, name: string, array: ArrayType, compare: Ref<Expr>, gives: { type: Type; what: string }): { type: Type; what: string } {
    if (compare.kind !== "arrow") throw new CompileError("E0506", `'${name}' takes a comparator written in place, like '(a, b) => a - b', or a function by name`, compare.start, compare.end);
    if (compare.params.length > 2) throw new CompileError("E0506", `'${name}' passes its comparator two elements`, compare.params[2]!.start, compare.params[2]!.end);
    const held = this.ctx.typing().rec(array).element;
    const element = this.ctx.typing().isCopy(held) ? held : this.ctx.tables().typing.refType(held, false);
    const comparator = this.ctx.tables().typing.functionType(["a", "b"], [element, element], "void");
    this.expect(compare, comparator);
    const called = this.value(compare);
    const c = this.recOf(called);
    if (c?.kind !== "closure") throw new CompileError("E0506", `'${name}' takes a comparator like '(a, b) => a - b'`, compare.start, compare.end);
    this.runsOften(called as ClosureType, name, "its comparator many times", compare);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < compare.params.length) this.passedExactly(name, element, c.params[i]!, compare.params[i]!, { start: compare.start, end: compare.end });
      else this.passedExactly(name, element, c.params[i]!, undefined, { start: compare.start, end: compare.end });
    }
    const order = this.ctx.tables().typing.lower(c.returns);
    if (isInteger(order) && !integerInfo(order).signed) {
      throw new CompileError("E0506", `a comparator's number has to be able to be negative, and '${this.ctx.typing().show(c.returns)}' can't; convert with 'as i64', or compare: 'a < b ? -1 : a > b ? 1 : 0'`, compare.start, compare.end);
    }
    if (!isNumeric(order)) {
      throw new CompileError("E0506", `a comparator gives a number: negative when 'a' comes first, positive when 'b' does, zero to keep their order; this one gives '${this.ctx.typing().show(c.returns)}'`, compare.start, compare.end);
    }
    return gives;
  }

  // `toReversed()`, `toSpliced(start?, count?, ...items)` and `with(i, v)` give a copy of the
  // array changed as `reverse`, `splice` and a write at `i` change theirs; values given move in.
  /** @throws {CompileError} */
  private copyingCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    const element = this.ctx.typing().rec(array).element;
    const wrong = name === "toReversed" ? e.args.length !== 0 : name === "with" ? e.args.length !== 2 : false;
    const takes = name === "toReversed" ? "no arguments" : name === "toSpliced" ? "an optional start, an optional count to remove and the values to put in their place" : "a position, like 'with(-1, x)' for the last element, and the value to put there";
    if (wrong) throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const target: Type = i === 0 || (i === 1 && name === "toSpliced") ? "i64" : element;
      this.expect(e.args[i]!, target);
      const given = this.value(e.args[i]!);
      this.coerceAs(e.args[i]!, given, target, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: array, what: `'${name}'` };
  }

  // `shift` moves the first element out; `unshift` moves values in at the front; `splice`
  // moves a run out and values in where it was; `reverse`, `fill` and `copyWithin` change the
  // array in place.
  // What they give, JavaScript's new length for `unshift` and the array itself for `reverse`
  // and `fill`, they don't.
  /** @throws {CompileError} */
  private changingCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    if (!this.place(callee.object)) throw new CompileError("E0212", `'${name}' changes its array, so call it on a variable or a field`, callee.start, callee.end);
    this.changeable(callee.object, name);
    const element = this.ctx.typing().rec(array).element;
    // `unshift` and `splice` take any number of values after their positions.
    const bounded = name !== "unshift" && name !== "splice";
    let least: usize = 0;
    let most: usize = 0;
    let takes = "no arguments";
    if (name === "unshift") takes = "the values to put at the front";
    else if (name === "splice") {
      least = 1;
      takes = "a start, an optional count to remove and the values to put in their place";
    } else if (name === "fill") {
      least = 1;
      most = 3;
      takes = "a value and an optional start and end";
    } else if (name === "copyWithin") {
      least = 2;
      most = 3;
      takes = "a position to copy to, a start and an optional end";
    } else if (name === "reserve") {
      least = 1;
      most = 1;
      takes = "a count of elements to make room for";
    }
    if (e.args.length < least || (bounded && e.args.length > most)) throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      if (name === "unshift" || (name === "splice" && i >= 2) || (name === "fill" && i === 0)) this.argument(e.args[i]!, element);
      else if (name === "splice" || name === "fill" || name === "reserve" || name === "copyWithin") this.argument(e.args[i]!, "i64");
    }
    const what = `'${name}', which changes its array in place,`;
    if (name === "shift") return { type: this.ctx.tables().typing.unionType([element, "null"]), what: "'shift'" };
    if (name === "splice") return { type: array, what: "'splice'" };
    return { type: "void", what };
  }

  // `x as const`: a literal checked as its literal type, deeply, as TypeScript gives it.
  /** @throws {CompileError} */
  private constAssertion(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.constAssertionNow(now) : this.constAssertionNow(given);
  }
  /** @throws {CompileError} */
  private constAssertionNow(this: Mut<this>, x: Ref<Expr>): Type {
    if (!this.constable(x)) throw new CompileError("E0111", "a 'const' assertion can only be applied to an enum member, or a string, number, boolean, array or object literal", x.start, x.end);
    const t = this.constType(x);
    this.expect(x, t);
    const given = this.value(x);
    const arg3257_1 = `type '${this.ctx.typing().show(this.ctx.held().types.get(x) ?? t)}' is not assignable to type '${this.ctx.typing().show(t)}'`;
    this.coerce(x, given, t, arg3257_1);
    return t;
  }

  // Whether `as const` applies to an expression: an enum member, or a literal.
  private constable(this: Mut<this>, x: Ref<Expr>): boolean {
    const enumMember = x.kind === "member" && x.object.kind === "ident" && (this.ctx.lookup(x.object.name, undefined) === undefined) && this.ctx.enums().has(x.object.name);
    return x.kind === "string" || x.kind === "template" || x.kind === "int" || x.kind === "float" || x.kind === "bool" || x.kind === "array" || x.kind === "object" || (x.kind === "unary" && x.op === "-" && (x.operand.kind === "int" || x.operand.kind === "float")) || enumMember;
  }

  // An argument for a parameter typed with a `const` type parameter: checked as if written
  // `as const`, so the parameter is inferred as its literal type, as TypeScript 5 does.
  /** @throws {CompileError} */
  private constArg(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    const literal = now !== undefined ? this.constable(now) : this.constable(given);
    return literal ? this.constAssertion(given) : this.value(given);
  }

  // The type `as const` gives an expression: a literal's own, an array of strings the array of
  // their union, a mixed array a tuple, and an object's fields readonly. Anything else is
  // checked here, once, and keeps its type.
  /** @throws {CompileError} */
  private constType(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.constKeyed(now) : this.constKeyed(given);
  }
  /** @throws {CompileError} */
  private constKeyed(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "object" && this.computesKeys(e)) {
      const keyed = this.keyed(e);
      return this.constTypeNow(keyed);
    }
    return this.constTypeNow(e);
  }
  /** @throws {CompileError} */
  private constTypeNow(this: Mut<this>, x: Ref<Expr>): Type {
    if (x.kind === "string") return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "template" && x.exprs.length === 0) return this.ctx.tables().typing.literalType(x.quasis[0]!);
    if (x.kind === "int" && x.value <= I64_MAX) return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "unary" && x.op === "-" && x.operand.kind === "int" && x.operand.value <= I64_MAX) return this.ctx.tables().typing.literalType(-x.operand.value);
    if (x.kind === "bool") return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "array" && x.elements.length === 0) return this.ctx.tables().typing.tupleType([]);
    if (x.kind === "array") {
      let plain = true;
      for (const y of x.elements) if (y === undefined || y.kind === "spread") plain = false;
      if (plain) {
        let parts: Type[] = [];
        for (const y of x.elements) parts.push(this.constType(y!));
        const first = this.constWide(parts[0]!);
        let same = true;
        for (const p of parts) if (this.constWide(p) !== first) same = false;
        if (same) {
          const joined = this.constJoin(parts);
          return this.ctx.tables().typing.arrayType(joined);
        }
        const count = parts.length;
        return this.ctx.tables().typing.tupleType(parts, count, undefined, true);
      }
    }
    if (x.kind === "object") {
      let plain = true;
      for (const p of x.props) if (p.kind !== "property" || typeof p.key !== "string") plain = false;
      if (plain) {
        let fields: Field[] = [];
        for (const p of x.props) if (p.kind === "property") fields.push({ name: keyText(p.key), type: this.constType(p.value), readonly: true });
        return this.ctx.tables().typing.objectType(fields);
      }
    }
    const t = this.value(x);
    this.ctx.exprsState.once.add(x.id);
    return t;
  }

  // A const type with its literals widened to their base types, so parts that agree on it join.
  private constWide(this: Mut<this>, t: Type): Type {
    const r = this.recOf(t);
    if (r?.kind === "literal" && (r.owner === undefined)) return this.ctx.typing().baseOf(t as LiteralType);
    if (r?.kind === "object" && (r.tuple !== undefined)) {
      let parts: Type[] = [];
      for (const p of this.ctx.typing().elementsOf(t as ObjectType)) parts.push(this.constWide(p));
      return this.ctx.tables().typing.tupleType(parts);
    }
    if (r?.kind === "object") {
      const given = r.fields.slice();
      let fields: Field[] = [];
      for (const f of given) fields.push({ ...f, type: this.constWide(f.type) });
      return this.ctx.tables().typing.objectType(fields);
    }
    return t;
  }

  // One type holding each of parts, which widen alike: the union of their literals or objects, as
  // TypeScript gives, so an object's fields stay linked; tuples are joined position by position,
  // since a union of tuples can't be destructured.
  private constJoin(this: Mut<this>, parts: Ref<Type[]>): Type {
    const r = this.recOf(parts[0]!);
    if (r?.kind === "object" && (r.tuple !== undefined)) {
      const count = this.ctx.typing().elementsOf(parts[0] as ObjectType).length;
      let joined: Type[] = [];
      for (let i: usize = 0; i < count; i++) {
        let column: Type[] = [];
        for (const p of parts) column.push(this.ctx.typing().elementsOf(p as ObjectType)[i]!);
        joined.push(this.constJoin(column));
      }
      return this.ctx.tables().typing.tupleType(joined);
    }
    return this.ctx.tables().typing.unionType(parts.slice());
  }

  // `[a, b]` written where a tuple is expected: each element checked against its own type, then
  // the literal becomes the object of fields `0`, `1` and on that the tuple is laid out as.
  /** @throws {CompileError} */
  private tupleLiteral(this: Mut<this>, e: Ref<Expr>, tuple: ObjectType): Type {
    const elements = this.ctx.typing().elementsOf(tuple);
    // Once a literal became an object, its rest elements are its field `...`, checked again.
    let parts: Expr[] = [];
    let given = this.tupleParts(e);
    while (given.length > 0) {
      const x = given.shift();
      if (x !== undefined && x !== null) parts.push(x);
    }
    const restLast = this.ctx.typing().rec(tuple).rest !== undefined && e.kind === "object";
    let last: Expr[] = [];
    if (restLast && parts.length > 0) last.push(parts.pop()!);
    let fixed: Expr[] = [];
    let beyond: Elements = [];
    const count = parts.length;
    while (parts.length > 0) {
      const x = parts.shift()!;
      if (fixed.length < elements.length) fixed.push(x);
      else beyond.push(x);
    }
    const least = this.ctx.typing().rec(tuple).required ?? elements.length;
    for (const x of fixed) if (x.kind === "spread") throw unsupported("spread elements in tuple literals", x);
    if (count < least || (count > elements.length && this.ctx.typing().rec(tuple).rest === undefined)) {
      const counted = this.ctx.typing().rec(tuple).rest !== undefined ? `at least ${least}` : least === elements.length ? `${least}` : `${least} to ${elements.length}`;
      throw new CompileError("E0117", `type '${this.ctx.typing().show(tuple)}' has ${counted} element${elements.length === 1 ? "" : "s"}, but this literal has ${count}`, e.start, e.end);
    }
    // Optional elements left out are empty.
    for (let i = fixed.length; i < elements.length; i++) fixed.push({ id: nextId(this.ctx.tables().ids), kind: "null", start: e.end, end: e.end });
    for (let i: usize = 0; i < fixed.length; i++) {
      const t = this.value(fixed[i]!);
      this.coerceAs(fixed[i]!, t, elements[i]!, "type ", " is not assignable to type ", "");
    }
    // A rest tuple's further elements are an array literal of its rest type, spreads allowed.
    if (this.ctx.typing().rec(tuple).rest !== undefined) {
      const arg3400_1 = this.ctx.typing().rec(tuple).rest!;
      const rest = this.ctx.tables().typing.arrayType(arg3400_1);
      const extra: Expr = last.length > 0 ? last.pop()! : { id: nextId(this.ctx.tables().ids), kind: "array", elements: beyond, start: e.start, end: e.end };
      this.expect(extra, rest);
      const t = this.value(extra);
      this.coerceAs(extra, t, rest, "type ", " is not assignable to type ", "");
      fixed.push(extra);
    }
    if (e.kind === "array") {
      let props: ObjectProp[] = [];
      let i: usize = 0;
      while (fixed.length > 0) {
        const value = fixed.shift()!;
        const id = nextId(this.ctx.tables().ids);
        props.push({ id, kind: "property", key: i < elements.length ? `${i}` : "...", start: value.start, end: value.end, value });
        i++;
      }
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, { id: 0, kind: "object", props, start: e.start, end: e.end });
      this.ctx.tables().tupleLiterals.addId(made.id);
    }
    return tuple;
  }

  // The types a tuple literal's parts have, widened as a `let` widens them.
  /** @throws {CompileError} */
  private partTypes(this: Mut<this>, e: Ref<Expr>): Type[] {
    let out: Type[] = [];
    for (const x of this.tupleParts(e)) {
      const t = this.value(x!);
      out.push(this.ctx.typing().widenLet(t));
    }
    return out;
  }

  // The tuple a literal of these parts' types is where a generic function takes one: its parts in
  // order, or in the shape its parameter writes, an optional element left out being empty and the
  // parts past the fixed ones its rest.
  private shapedTuple(this: Mut<this>, e: Ref<Expr>, parts: Type[]): ObjectType {
    const node = this.ctx.exprsState.shapedBy.get(e);
    if ((node === undefined)) return this.ctx.tables().typing.tupleType(parts);
    // Checked once already, the literal's last part is its rest's array.
    let rests = false;
    for (const n of node.elements) if (n.rest) rests = true;
    const again = e.kind === "object" && rests;
    const given = again ? parts.slice(0, -1) : parts.slice();
    let optional: boolean[] = [];
    for (const n of node.elements) if (!n.rest) optional.push(n.optional);
    let required = -1;
    for (let i: usize = 0; i < optional.length; i++) if (required < 0 && optional[i]!) required = i as i64;
    let elements: Type[] = [];
    for (let i: usize = 0; i < optional.length; i++) elements.push(i >= given.length ? "null" : optional[i]! ? this.ctx.tables().typing.unionType([given[i]!, "null"]) : given[i]!);
    if (!rests) {
      if (given.length > optional.length) return this.ctx.tables().typing.tupleType(given);
      const count: usize = required < 0 ? elements.length : required as usize;
      return this.ctx.tables().typing.tupleType(elements, count);
    }
    const fixed = optional;
    // No parts past the fixed ones say nothing about the rest, as an empty array literal doesn't.
    const extra = given.slice(fixed.length as i64);
    const rest = again ? this.ctx.typing().rec(parts.at(-1) as ArrayType).element : extra.length === 0 ? "never" : this.ctx.tables().typing.unionType(extra);
    const count = elements.length;
    return this.ctx.tables().typing.tupleType(elements, count, rest);
  }

  // `t[0]` on a tuple reads its field `0`: the index is a number written in place naming one of
  // its elements, and the expression becomes that field's read.
  /** @throws {CompileError} */
  private untuple(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.untupleNow(now) : this.untupleNow(given);
  }
  /** @throws {CompileError} */
  private untupleNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    // Named as the object of an index, as the index's own check would name it.
    if (e.object.kind === "ident") this.ctx.exprsState.objects.add(e.object.id);
    const through = this.value(e.object);
    // Whatever reads the object next, the index's check or the field's, takes this type, so a
    // chain of indexes is checked once, not once per level and again for each.
    this.ctx.exprsState.once.add(e.object.id);
    const held = this.isRefType(through) ? this.ctx.typing().rec(through).to : through;
    const r = this.recOf(held);
    const object = r?.kind === "shared" ? this.ctx.tables().typing.lower(r.of) : held;
    if (!this.ctx.typing().isTuple(object)) return this.keyRead(e, object);
    // Parts of the index the read is made of, copied, since the read is built from them.
    const parts = { ...e };
    const count = this.ctx.typing().elementsOf(object as ObjectType).length;
    if (e.index.kind !== "int") throw new CompileError("E0117", `a tuple's element is named by a number written in place, like '[0]'; '${this.ctx.typing().show(object)}' has no element for a computed index`, e.index.start, e.index.end);
    const n = e.index.value;
    // Past a rest tuple's fixed elements, an index reads its array, panicking past the end.
    if (n >= BigInt(count) && this.ctx.typing().rec(object as ObjectType).rest !== undefined) {
      const at = { start: e.index.start, end: e.index.end };
      const array: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: parts.object, name: "...", optional: false, start: e.object.start, end: e.object.end };
      this.ctx.tables().restStarts.setId(array.id, count);
      const tb = this.ctx.tables();
      tb.rewrites.replace(e, { ...e, object: array, index: { id: nextId(tb.ids), kind: "int", value: n - BigInt(count), ...at } });
      return true;
    }
    if (n >= BigInt(count)) throw new CompileError("E0117", `tuple type '${this.ctx.typing().show(object)}' of length ${count} has no element at index ${n}`, e.index.start, e.index.end);
    if (e.optional) throw unsupported("optional index expressions", e);
    const tables = this.ctx.tables();
    tables.rewrites.replace(e, { id: 0, kind: "member", object: parts.object, name: String(n), optional: false, start: e.start, end: e.end });
    return true;
  }

  // `o[K]` on an object or an instance, with a key known while compiling, reads the field it names.
  /** @throws {CompileError} */
  private keyRead(this: Mut<this>, e: Ref<Extract<Expr, { kind: "index" }>>, object: Type): boolean {
    const r = this.recOf(object);
    const shaped = (k: string | undefined) => k === "object" || k === "class";
    // A type parameter, an object-typed parameter's included, reads its fields as a member does.
    if (!shaped(r?.kind) && r?.kind !== "param" && !(r?.kind === "union" && r.members.every((m) => shaped(this.kindOf(m))))) return false;
    notByHand(e);
    const name = this.knownKey(e.index);
    if (name === DISPOSE || name === ASYNC_DISPOSE) throw disposedByHand(e, name === ASYNC_DISPOSE);
    if (name.startsWith("#")) throw new CompileError("E0502", `'${name}' names no field: a private field is read as '${this.placeText(e.object)}.${name}'`, e.index.start, e.index.end);
    if (e.optional) throw unsupported("optional index expressions", e);
    const parts = { ...e };
    const tables = this.ctx.tables();
    tables.rewrites.replace(e, { id: 0, kind: "member", object: parts.object, name, optional: false, start: e.start, end: e.end });
    return true;
  }

  // A tuple literal's elements, as written or once it became an object.
  private tupleParts(this: Mut<this>, given: Ref<Expr>): (Expr | undefined)[] {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.tuplePartsNow(now) : this.tuplePartsNow(given);
  }
  private tuplePartsNow(e: Ref<Expr>): (Expr | undefined)[] {
    let out: (Expr | undefined)[] = [];
    if (e.kind === "array") {
      for (const x of e.elements) out.push(x === undefined ? undefined : cloneExpr(x));
    } else if (e.kind === "object") {
      for (const p of e.props) out.push(p.kind === "property" ? cloneExpr(p.value) : undefined);
    }
    return out;
  }

  // `parsePattern<T>(s)`: `s` as a T when it is one of a template literal type's strings, and
  // null when it isn't. A call of std's parser, whose `string | null` is held as a `T | null` is.
  /** @throws {CompileError} */
  private parsePattern(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length !== 1 || e.args.length !== 1) throw new CompileError("E0504", "'parsePattern' takes the type to parse as and the string, as in 'parsePattern<`${number}px`>(s)'", e.start, e.end);
    const wanted = this.ctx.resolveType(e.typeArgs[0]!);
    const made = this.patternCall(e, e.args[0]!, e.typeArgs[0]!, wanted, "__patternParse");
    if (made.kind === "call") this.callNamed(made);
    return { type: this.ctx.tables().typing.unionType([wanted, "null"]), what: "'parsePattern'" };
  }

  // A call of std's `helper` with `subject` and the strings `wanted` takes, each alternative written
  // as its pieces in `quasis` and its holes in `holes`, ended by an empty one. A hole is `string`,
  // `number` for a float, or an integer type's least and greatest values.
  /** @throws {CompileError} */
  private patternCall(this: Mut<this>, e: Ref<Expr>, subject: Ref<Expr>, written: Ref<TypeNode>, wanted: Type, helper: string): Expr {
    let alternatives: Type[] = [];
    const r = this.ctx.typing().recOf(wanted);
    if (r !== undefined && r.kind === "union") for (const m of r.members) alternatives.push(m);
    else alternatives.push(wanted);
    let quasis: string[] = [];
    let holes: string[] = [];
    for (const m of alternatives) {
      const a = this.ctx.typing().recOf(m);
      if (a !== undefined && a.kind === "literal" && typeof a.value === "string" && a.owner === undefined) quasis.push(a.value);
      else if (a !== undefined && a.kind === "pattern") {
        for (const q of a.quasis) quasis.push(q);
        for (const h of a.holes) holes.push(holeText(h));
      } else throw new CompileError("E0101", `'matches' and 'parsePattern' test a string against a template literal type like \`\${number}px\` or string literals, not '${this.ctx.typing().show(wanted)}'`, written.start, written.end);
      holes.push("");
    }
    let tables = this.ctx.tables();
    let quasiArray: Extract<Expr, { kind: "array" }> = { id: nextId(tables.ids), kind: "array", elements: [], start: written.start, end: written.end };
    for (const q of quasis) quasiArray.elements.push({ id: nextId(tables.ids), kind: "string", value: q, start: written.start, end: written.end });
    let holeArray: Extract<Expr, { kind: "array" }> = { id: nextId(tables.ids), kind: "array", elements: [], start: written.start, end: written.end };
    for (const h of holes) holeArray.elements.push({ id: nextId(tables.ids), kind: "string", value: h, start: written.start, end: written.end });
    const callee: Expr = { id: nextId(tables.ids), kind: "ident", name: helper, start: e.start, end: e.end };
    const args: Expr[] = [cloneExpr(subject), quasiArray, holeArray];
    return tables.rewrites.replace({ id: idOfExpr(e) }, { id: idOfExpr(e), kind: "call", callee, typeArgs: [], args, optional: false, start: e.start, end: e.end });
  }

  // A SIMD type's constructor, `f32x4(a, b, c, d)`, and its statics `splat(x)` and `load(a, i)`;
  // `load` is std's helper, which borrows the array as any function does.
  /** @throws {CompileError} */
  private simdStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, name: string): { type: Type; what: string } {
    const type = simdTypeNamed(this.ctx.tables().typing, name)!;
    const lanes = this.ctx.typing().simd(type)!;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type argument`, e.start, e.end);
    const op = callee.kind === "member" ? callee.name : "make";
    const mask = lanes.element === "boolean";
    if (op === "load" && !mask) {
      const tables = this.ctx.tables();
      const helper: Expr = { id: nextId(tables.ids), kind: "ident", name: `__simd_${name}_load`, start: callee.start, end: callee.end };
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      const made = tables.rewrites.replace(e, { ...callNode(e), callee: helper, args });
      if (made.kind === "call") return this.callNamed(made);
    }
    if (op !== "make" && op !== "splat") throw new CompileError("E0502", `'${name}' has no '${op}'; make one with '${name}(...)' with its ${lanes.size} lanes, '${name}.splat(x)'${mask ? "" : ` or '${name}.load(array, index)'`}`, callee.start, callee.end);
    const count: usize = op === "make" ? lanes.size : 1;
    if (e.args.length !== count) throw new CompileError("E0504", op === "make" ? `'${name}' takes its ${lanes.size} lanes, each a '${this.ctx.typing().show(lanes.element)}'` : `'${name}.splat' takes the '${this.ctx.typing().show(lanes.element)}' every lane holds`, e.start, e.end);
    for (const a of e.args) this.simdLane(a, lanes.element, `'${name}'`);
    this.ctx.tables().simdCalls.setId(e.id, op);
    return { type, what: `'${name}'` };
  }

  // An argument giving one lane's value, its literal taking the lane's type.
  /** @throws {CompileError} */
  private simdLane(this: Mut<this>, a: Ref<Expr>, lane: Type, what: string) {
    this.expect(a, lane);
    const t = this.read(a);
    if (t !== lane && !this.adapt(a, lane)) throw new CompileError("E0111", `${what} takes a '${this.ctx.typing().show(lane)}' here, not '${this.ctx.typing().show(t)}'; convert it with 'as', as in 'x as ${this.ctx.typing().show(lane)}'`, a.start, a.end);
  }

  // A SIMD vector's or mask's methods, lane by lane: reductions, comparisons giving a mask, a
  // mask's select, any and all, and `store`, std's helper, which borrows the array mutably.
  /** @throws {CompileError} */
  private simdMethod(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, type: Type, lanes: { element: Type; size: usize }): { type: Type; what: string } {
    const name = this.ctx.typing().show(type);
    const what = `'${name}.${callee.name}'`;
    if (callee.optional || this.linked(callee)) throw new CompileError("E0801", `${what} can't be called through an optional chain yet; check for null first`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    const mask = lanes.element === "boolean";
    const methods = mask ? ["any", "all", "select", "toArray"] : ["sum", "min", "max", "lt", "le", "gt", "ge", "eq", "ne", "store", "toArray"];
    if (!methods.includes(callee.name)) throw new CompileError("E0502", `'${name}' has no method '${callee.name}'${didYouMean(callee.name, methods.clone())}; it has ${methods.map((m) => `'${m}'`).join(", ")}`, callee.start, callee.end);
    if (callee.name === "store") {
      const tables = this.ctx.tables();
      const helper: Expr = { id: nextId(tables.ids), kind: "ident", name: `__simd_${name}_store`, start: callee.start, end: callee.end };
      let args: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) args.push(cloneExpr(a));
      const made = tables.rewrites.replace(e, { ...callNode(e), callee: helper, args });
      if (made.kind === "call") return this.callNamed(made);
    }
    const arg3568_1 = this.ctx.held().types.get(callee.object)!;
    this.loaded(callee.object, arg3568_1);
    let result: Type = type;
    if (callee.name === "sum" || callee.name === "min" || callee.name === "max" || callee.name === "any" || callee.name === "all" || callee.name === "toArray") {
      if (e.args.length !== 0) throw new CompileError("E0504", `${what} takes no argument`, e.start, e.end);
      result = callee.name === "toArray" ? this.ctx.tables().typing.fixedType(lanes.element, lanes.size) : callee.name === "any" || callee.name === "all" ? "boolean" : lanes.element;
    } else if (callee.name === "select") {
      if (e.args.length !== 2) throw new CompileError("E0504", `${what} takes the vector whose lanes it takes where the mask is true, then the one for where it is false`, e.start, e.end);
      const a = this.read(e.args[0]!);
      const b = this.read(e.args[1]!);
      const chosen = this.ctx.typing().simd(a);
      if (chosen === undefined || chosen.element === "boolean" || chosen.size !== lanes.size || a !== b) throw new CompileError("E0111", `${what} takes two vectors of one type with ${lanes.size} lanes, not '${this.ctx.typing().show(a)}' and '${this.ctx.typing().show(b)}'`, e.start, e.end);
      result = a;
    } else {
      if (e.args.length !== 1) throw new CompileError("E0504", `${what} takes the '${name}' to compare with`, e.start, e.end);
      this.expect(e.args[0]!, type);
      const other = this.read(e.args[0]!);
      if (other !== type) throw new CompileError("E0111", `${what} compares with another '${name}', not '${this.ctx.typing().show(other)}'`, e.args[0]!.start, e.args[0]!.end);
      result = this.ctx.tables().typing.fixedType("boolean", lanes.size, true);
    }
    this.ctx.tables().simdCalls.setId(e.id, callee.name);
    return { type: result, what };
  }

  // `FixedArray.filled<T, N>(v)`: N copies of `v`, its type written or the one expected.
  /** @throws {CompileError} */
  private filled(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name !== "filled") throw new CompileError("E0502", `'FixedArray' has no '${callee.name}'; make one with 'FixedArray.filled<T, N>(value)' or a literal`, callee.start, callee.end);
    let written: Type | undefined;
    if (e.typeArgs.length > 0) {
      const refId = nextId(this.ctx.tables().ids);
      written = this.ctx.resolveType({ id: refId, kind: "ref", name: "FixedArray", args: cloneTypeNodes(e.typeArgs), start: e.start, end: e.end });
    } else written = this.ctx.exprsState.wanted.get(e);
    if ((written === undefined) || !this.isFixed(written)) throw new CompileError("E0104", "say which fixed array to fill, as in 'FixedArray.filled<i64, 4>(0)'", e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", "'FixedArray.filled' takes the value to fill it with", e.start, e.end);
    this.clonable(this.ctx.typing().rec(written).element, { start: e.start, end: e.end }, "FixedArray.filled");
    this.expect(e.args[0]!, this.ctx.typing().rec(written).element);
    const t = this.value(e.args[0]!);
    this.coerceAs(e.args[0]!, t, this.ctx.typing().rec(written).element, "argument of type ", " is not assignable to parameter of type ", "");
    // Each instance's own type, as a generic body's differ, and a statement keeps it too.
    this.ctx.tables().fixedFills.addId(e.id);
    this.ctx.types().set(e, written);
    return { type: written, what: "'FixedArray.filled'" };
  }

  // `Array.of(a, b)` is the array literal `[a, b]`; `Array.from(x, f?)` is the array of what x
  // holds, clones of an array's elements, a string's code points or a generator's values, or of
  // `0` to `n - 1` from `{ length: n }`, mapped by f when there is one.
  // `x.toFixed(digits)` prints a number with that many digits after the point, as JavaScript does.
  /** @throws {CompileError} */
  private toFixed(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1) throw new CompileError("E0504", "'toFixed' takes how many digits to print after the point, 0 when not given", e.start, e.end);
    if (e.callee.kind === "member") this.loaded(e.callee.object, this.ctx.held().types.get(e.callee.object)!);
    this.ctx.tables().fixedPrints.addId(e.id);
    if (e.args.length === 0) return { type: "string", what: "'toFixed'" };
    const t = this.value(e.args[0]!);
    if (t !== "i64" && !this.adapt(e.args[0]!, "i64")) throw new CompileError("E0504", `'toFixed' takes its digits as an 'i64', not '${this.ctx.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
    return { type: "string", what: "'toFixed'" };
  }

  // `x.toString(radix?)`: String(x), or its digits in the radix given, as JavaScript prints them.
  /** @throws {CompileError} */
  private numberText(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1) throw new CompileError("E0504", "'toString' takes at most a radix", e.start, e.end);
    if (e.callee.kind === "member") this.loaded(e.callee.object, this.ctx.held().types.get(e.callee.object)!);
    if (e.args.length > 0) {
      const radix = this.value(e.args[0]!);
      this.coerce(e.args[0]!, radix, "i64", "a radix is an 'i64' from 2 to 36");
    }
    return { type: "string", what: "'toString'" };
  }

  // `x.checkedAdd(y)` and its kin: the other operand is x's type, or a `u32` for a shift or a
  // power; checked gives an Option, overflowing a tuple with whether it overflowed.
  /** @throws {CompileError} */
  private integerCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, type: Integer): { type: Type; what: string } {
    const named = integerMethod(callee.name)!;
    const family = named[0];
    const operation = named[1];
    const what = `'${callee.name}'`;
    if (callee.optional || this.linked(callee)) throw new CompileError("E0801", `${what} can't be called through an optional chain yet; check for null first`, callee.start, callee.end);
    if (operation === "Neg" && family === "saturating" && !integerInfo(type).signed) throw new CompileError("E0502", `'${this.ctx.typing().show(type)}' has no method ${what}: an unsigned number is never negated past its range; use 'checkedNeg' or 'wrappingNeg'`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    const arg3568_1 = this.ctx.held().types.get(callee.object)!;
    this.loaded(callee.object, arg3568_1);
    const other: Integer = operation === "Shl" || operation === "Shr" || operation === "Pow" ? "u32" : type;
    const arity: usize = operation === "Neg" ? 0 : 1;
    if (e.args.length !== arity) throw new CompileError("E0504", arity === 0 ? `${what} takes no argument` : `${what} takes one '${this.ctx.typing().show(other)}'`, e.start, e.end);
    for (const a of e.args) {
      const t = this.read(a);
      if (t !== other && !this.adapt(a, other)) throw new CompileError("E0111", `${what} on '${this.ctx.typing().show(type)}' takes a '${this.ctx.typing().show(other)}', not '${this.ctx.typing().show(t)}'; convert it with 'as', as in 'n as ${this.ctx.typing().show(other)}'`, a.start, a.end);
    }
    this.ctx.tables().integerCalls.addId(e.id);
    const result = family === "checked" ? this.ctx.tables().typing.unionType([type, "null"]) : family === "overflowing" ? this.ctx.tables().typing.tupleType([type, "boolean"]) : type;
    return { type: result, what };
  }

  // `u8.from(x)`, x when it fits in a `u8` and null when it doesn't, and `u8.saturate(x)`, x
  // clamped to the range, where `x as u8` keeps the low bits.
  /** @throws {CompileError} */
  private integerConversion(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, target: Integer): { type: Type; what: string } {
    const what = `'${target}.${callee.name}'`;
    if (e.optional || callee.optional) throw new CompileError("E0505", `'${target}' is always there, so ${what} is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", `${what} takes one integer`, e.start, e.end);
    const read = this.read(e.args[0]!);
    const t = this.ctx.tables().typing.lower(read);
    if (!isInteger(t)) throw new CompileError("E0111", `${what} takes an integer, not '${this.ctx.typing().show(t)}'; a float converts with 'as', which rounds toward zero and saturates`, e.args[0]!.start, e.args[0]!.end);
    this.ctx.tables().integerConversions.addId(e.id);
    const type: Type = callee.name === "from" ? this.ctx.tables().typing.unionType([target, "null"]) : target;
    return { type, what };
  }

  // The global `parseInt`, `parseFloat`, `Number` and `Number.parse...` a call makes, unless a
  // name of the program's hides it.
  private parserOf(this: Mut<this>, callee: Ref<Expr>): "parseInt" | "parseFloat" | "Number" | undefined {
    if (callee.kind === "ident" && this.unhidden(callee.name)) {
      if (callee.name === "parseInt") return "parseInt";
      if (callee.name === "parseFloat") return "parseFloat";
      if (callee.name === "Number") return "Number";
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Number" && this.unhidden("Number")) {
      if (callee.name === "parseInt") return "parseInt";
      if (callee.name === "parseFloat") return "parseFloat";
    }
    return undefined;
  }

  // Whether a global's name is the global's: no name of the program's hides it.
  private unhidden(this: Mut<this>, name: string): boolean {
    return this.ctx.lookup(name, undefined) === undefined && !this.ctx.classes().has(name) && !this.ctx.byName().has(name) && !this.ctx.byName().has(`const ${name}`) && !this.ctx.enums().has(name);
  }

  // Parsing a number gives an Option where JavaScript would give NaN.
  /** @throws {CompileError} */
  private parse(this: Mut<this>, e: Ref<Call>, name: "parseInt" | "parseFloat" | "Number"): { type: Type; what: string } {
    const what = `'${name}'`;
    const most: usize = name === "parseInt" ? 2 : 1;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (e.args.length < 1 || e.args.length > most) throw new CompileError("E0504", name === "parseInt" ? "'parseInt' takes a string and an optional radix" : `${what} takes one string`, e.start, e.end);
    const t = this.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, t)) {
      const hint = name === "Number" && isNumeric(t) ? "; to convert a number, write 'x as f64'" : "";
      throw new CompileError("E0504", `${what} parses a string, not '${this.ctx.typing().show(t)}'${hint}`, e.args[0]!.start, e.args[0]!.end);
    }
    if (t !== "string") this.coerce(e.args[0]!, t, "string", "");
    if (e.args.length > 1) {
      const r = this.value(e.args[1]!);
      if (r !== "i64" && !this.adapt(e.args[1]!, "i64")) throw new CompileError("E0504", `a radix is an 'i64', not '${this.ctx.typing().show(r)}'`, e.args[1]!.start, e.args[1]!.end);
    }
    this.ctx.tables().parses.setId(e.id, name);
    return { type: this.ctx.tables().typing.unionType([name === "parseInt" ? "i64" : "f64", "null"]), what };
  }

  // `assert(cond, message?)`, checked here so its panic can name the call's place.
  /** @throws {CompileError} */
  private assertion(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0 || e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", "'assert' takes a condition and an optional message, as in 'assert(n > 0, \"n is positive\")'", e.start, e.end);
    this.condition(e.args[0]!);
    if (e.args.length > 1) {
      const t = this.read(e.args[1]!);
      // A message read where narrowing left nothing (a value narrowed to never) is code that can't run.
      if (t !== "never" && !stringLike(this.ctx.tables().typing, t)) throw new CompileError("E0504", `an assertion's message is a string, not '${this.ctx.typing().show(t)}'`, e.args[1]!.start, e.args[1]!.end);
      if (t !== "string" && t !== "never") this.coerce(e.args[1]!, t, "string", "");
    }
    const tb = this.ctx.tables();
    tb.asserts.setId(e.id, textAt(tb.files, { start: e.args[0]!.start, end: e.args[0]!.end }));
    return { type: "void", what: "'assert'" };
  }

  // `panic(message?)`, `todo(message?)` and `unreachable(message?)`, Rust's: a panic at the call,
  // typed `never`.
  /** @throws {CompileError} */
  private explicitPanic(this: Mut<this>, e: Ref<Call>, name: string): { type: Type; what: string } {
    if (e.typeArgs.length > 0 || e.args.length > 1) throw new CompileError("E0504", `'${name}' takes an optional message, as in '${name}("why")'`, e.start, e.end);
    if (e.args.length > 0) {
      const t = this.read(e.args[0]!);
      if (t !== "never" && !stringLike(this.ctx.tables().typing, t)) throw new CompileError("E0504", `a panic's message is a string, not '${this.ctx.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
      if (t !== "string" && t !== "never") this.coerce(e.args[0]!, t, "string", "");
    }
    this.ctx.tables().panics.setId(e.id, PANICS[name]!);
    return { type: "never", what: `'${name}'` };
  }

  // A regex's pattern, parsed and compiled here so its errors come while compiling.
  /** @throws {CompileError} */
  private regexLiteral(this: Mut<this>, source: string, flags: string, at: Ref<Span>, shown: string = source): RegexType {
    try {
      const pattern = parsePattern(source, flags, this.ctx.tables().regex);
      compileRegex(pattern, this.ctx.tables().regex);
      return this.ctx.tables().typing.regexType(source, flags, pattern.captures, shown);
    } catch (err) {
      throw new CompileError("E0508", (err as RegexSyntaxError).message, at.start, at.end);
    }
  }

  // `new RegExp(pattern, flags?)` with both known while compiling is a regex like a literal's.
  /** @throws {CompileError} */
  private regexNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Type {
    if (list.length < 1 || list.length > 2) throw new CompileError("E0508", "'new RegExp' takes a pattern and optional flags", e.start, e.end);
    const known = list.map((a) => (a.kind === "string" ? a.value : a.kind === "template" && a.exprs.length === 0 ? a.quasis[0]! : undefined));
    if (known.some((k) => k === undefined)) {
      throw new CompileError("E0508", "a regex is compiled while compiling, so 'new RegExp' takes its pattern and flags as string literals; for a pattern known only when the program runs, Fish has no regex", e.start, e.end);
    }
    this.ctx.tables().regexNews.addId(e.id);
    return this.regexLiteral(known[0]!, (known.length > 1 ? known[1] : undefined) ?? "", e, this.shownSource(known[0]!));
  }

  // `re.test(s)` and `re.exec(s)`. A regex keeps no `lastIndex`, so on a `g` or `y` regex they
  // would loop forever where JavaScript moves on; `matchAll` goes through every match instead.
  // `re.testAt(s, i)` and `re.execAt(s, i)` match from i as JavaScript's do from `lastIndex`,
  // anchored there under `y`, with the position passed in rather than kept.
  /** @throws {CompileError} */
  private regexCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: RegexType, generic: boolean): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    const at = callee.name === "testAt" || callee.name === "execAt";
    if (callee.name !== "test" && callee.name !== "exec" && !at) throw new CompileError("E0508", `'RegExp' has no method '${callee.name}' in Fish; it has 'test', 'exec', 'testAt' and 'execAt', and strings take regexes in 'replace', 'split', 'match' and 'matchAll'`, callee.start, callee.end);
    if (callee.optional || e.optional) throw new CompileError("E0505", `a regex is always there, so ${what} is called without '?.'`, e.start, e.end);
    const flags = this.ctx.typing().rec(t).flags;
    if (at && flags.includes("g")) throw new CompileError("E0508", `${what} matches once from the position it is given, so it takes a regex without the 'g' flag; use 'matchAll' to go through every match`, e.start, e.end);
    if (!at && /[gy]/.test(flags)) {
      throw new CompileError("E0508", `a Fish regex keeps no 'lastIndex', so ${what} on a regex with the '${flags.includes("g") ? "g" : "y"}' flag would start at 0 every time; ${callee.name === "exec" ? "use 'matchAll' to go through every match, or" : ""} drop the flag${flags.includes("g") ? "" : `, or call '${callee.name}At' with the position to match at`}`, e.start, e.end);
    }
    if (e.args.length !== (at ? 2 : 1)) throw new CompileError("E0504", at ? `${what} takes the string to match and the position to match from` : `${what} takes the string to match`, e.start, e.end);
    const s = this.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, s)) throw new CompileError("E0504", `${what} matches a string, not '${this.ctx.typing().show(s)}'`, e.args[0]!.start, e.args[0]!.end);
    if (s !== "string") this.coerce(e.args[0]!, s, "string", "");
    if (at) {
      const i = this.value(e.args[1]!);
      if (i !== "i64" && !this.adapt(e.args[1]!, "i64")) throw new CompileError("E0504", `a position is an 'i64', not '${this.ctx.typing().show(i)}'`, e.args[1]!.start, e.args[1]!.end);
    }
    const arg3675_1 = this.ctx.held().types.get(callee.object)!;
    this.loaded(callee.object, arg3675_1);
    const exec = callee.name === "exec" || callee.name === "execAt";
    if (exec && (this.ctx.typing().rec(t).any !== undefined) && !generic) {
      throw new CompileError("E0508", `${what} types its match from the regex's pattern, which isn't known for a 'RegExp' kept here; call it where the regex is written, or pass the regex as a parameter`, e.start, e.end);
    }
    this.ctx.tables().regexCalls.setId(e.id, callee.name === "testAt" ? "testAt" : callee.name === "execAt" ? "execAt" : callee.name === "test" ? "test" : "exec");
    if (!exec) return { type: "boolean", what };
    const match = this.ctx.tables().typing.matchType(t);
    return { type: this.ctx.tables().typing.unionType([match, "null"]), what };
  }

  // The regex a value is: its own type, or, for a `RegExp` parameter in a generic body's
  // definition, any regex.
  private asRegex(this: Mut<this>, t: Type): RegexType | undefined {
    const held = this.ctx.tables().typing.lower(t);
    if (typeof held === "string") return undefined;
    const r = this.ctx.typing().rec(held);
    if (r.kind === "regex") return held as RegexType;
    return r.kind === "param" && this.kindOf(r.bound) === "regex" ? r.bound as RegexType : undefined;
  }

  // How JavaScript shows a pattern given as a string: a '/' not already escaped, outside a class,
  // and line terminators escaped, and an empty one as '(?:)'.
  private shownSource(pattern: string): string {
    if (pattern === "") return "(?:)";
    let out = "", inClass = false;
    for (let i = 0; i < pattern.length; i++) {
      const c = pattern[i]!;
      if (c === "\\" && i + 1 < pattern.length) {
        out += c + pattern[++i];
        continue;
      }
      if (c === "[") inClass = true;
      else if (c === "]") inClass = false;
      out += c === "/" && !inClass ? "\\/" : c === "\n" ? "\\n" : c === "\r" ? "\\r" : c === "\u2028" ? "\\u2028" : c === "\u2029" ? "\\u2029" : c;
    }
    return out;
  }

  // `re.source`, `re.flags` and the flag properties, known from its type.
  /** @throws {CompileError} */
  private regexMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: RegexType, generic: boolean): Type {
    if ((this.ctx.typing().rec(t).any !== undefined) && !generic && (e.name === "source" || e.name === "flags" || e.name in REGEX_FLAGS)) {
      throw new CompileError("E0508", `'${e.name}' is known from a regex's pattern, which isn't known for a 'RegExp' kept here; read it where the regex is written, or pass the regex as a parameter`, e.start, e.end);
    }
    if (e.name === "source" || e.name === "flags") return "string";
    if (e.name in REGEX_FLAGS) return "boolean";
    if (e.name === "lastIndex") throw new CompileError("E0508", "a Fish regex keeps no state, so it has no 'lastIndex'; use 'matchAll' to go through every match", e.start, e.end);
    throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(t)}'`, e.start, e.end);
  }

  // `Date.now()` and `performance.now()`, unless a name of the program's hides `Date` or
  // `performance`; their other members, but `Date.UTC`, aren't there yet. std's Date class, under its own name or
  // the one it takes beside a program's own Date, is the clock's owner rather than a hiding name.
  /** @throws {CompileError} */
  private clockOf(this: Mut<this>, callee: Ref<Expr>): "Date.now" | "performance.now" | undefined {
    if (callee.kind !== "member" || callee.object.kind !== "ident") return undefined;
    const std = callee.object.name === "std Date" && callee.start >= STD_BASE;
    const owner = std ? "Date" : callee.object.name;
    const declared = this.ctx.classes().get(owner);
    const hidden = declared !== undefined && !(owner === "Date" && this.ctx.view().arenas.classOf(declared).node.start >= STD_BASE);
    if ((owner !== "Date" && owner !== "performance") || (!std && ((this.ctx.lookup(owner, undefined) !== undefined) || hidden || this.ctx.byName().has(owner) || this.ctx.byName().has(`const ${owner}`) || this.ctx.enums().has(owner)))) return undefined;
    // std's Date has UTC as a static method of its own.
    if (owner === "Date" && callee.name === "UTC") return undefined;
    if (owner === "Date" && callee.name === "parse") throw new CompileError("E0801", "'Date.parse' isn't supported yet, as reading dates from strings isn't; give 'new Date(ms)' milliseconds since the epoch", callee.start, callee.end);
    if (callee.name !== "now") throw new CompileError("E0801", `'${owner}.${callee.name}' isn't supported yet; '${owner}.now()' is`, callee.start, callee.end);
    return owner === "Date" ? "Date.now" : "performance.now";
  }

  // std's Date is made from milliseconds alone: reading a string and the year, month, day form,
  // which counts in local time, aren't there yet.
  /** @throws {CompileError} */
  private dateNew(this: Mut<this>, e: Ref<Expr>, list: Ref<Expr[]>, argTypes: Type[]) {
    if (list.length > 1) throw new CompileError("E0801", "'new Date(year, month, ...)' isn't supported yet, as local time isn't; give 'new Date(ms)' milliseconds since the epoch", e.start, e.end);
    const t = argTypes.length > 0 ? argTypes[0]! : "void";
    if (t === "string" || (this.kindOf(t) === "literal" && typeof this.ctx.typing().rec(t as LiteralType).value === "string")) {
      throw new CompileError("E0801", "'new Date(text)' isn't supported yet, as reading dates from strings isn't; give 'new Date(ms)' milliseconds since the epoch", e.start, e.end);
    }
  }

  // `JSON.stringify` and `JSON.parse`, unless a name of the program's hides `JSON`.
  private jsonOf(this: Mut<this>, callee: Ref<Expr>): "stringify" | "parse" | undefined {
    if (callee.kind !== "member" || callee.object.kind !== "ident" || callee.object.name !== "JSON") return undefined;
    if ((this.ctx.lookup("JSON", undefined) !== undefined) || this.ctx.classes().has("JSON") || this.ctx.byName().has("JSON") || this.ctx.byName().has("const JSON") || this.ctx.enums().has("JSON")) return undefined;
    return callee.name === "stringify" ? "stringify" : callee.name === "parse" ? "parse" : undefined;
  }

  // `JSON.stringify(x)`: x written as JSON text, which its type decides.
  /** @throws {CompileError} */
  private stringify(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'JSON.stringify' takes no type argument; the value's type decides how it is written", e.start, e.end);
    if (e.args.length > 1) throw unsupported("'JSON.stringify' replacer and indent arguments", e.args[1]!);
    if (e.args.length === 0) throw new CompileError("E0509", "'JSON.stringify' takes the value to write", e.start, e.end);
    const read = this.read(e.args[0]!);
    this.jsonable(read, { start: e.args[0]!.start, end: e.args[0]!.end }, "written as");
    this.ctx.tables().jsonCalls.set(cloneExpr(e), "stringify");
    return { type: "string", what: "'JSON.stringify'" };
  }

  // `JSON.parse<T>(s)`: s read as a T, throwing a JsonError when it isn't one.
  /** @throws {CompileError} */
  private jsonParse(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    // Without a type it reads the dynamic `Json` value, as TypeScript's gives `any`.
    if (e.typeArgs.length > 1) throw new CompileError("E0106", "'JSON.parse' takes one type argument, the type to read", e.start, e.end);
    if (e.args.length > 1) throw unsupported("'JSON.parse' revivers", e.args[1]!);
    if (e.args.length === 0) throw new CompileError("E0509", "'JSON.parse' takes the text to read", e.start, e.end);
    const written: TypeNode = e.typeArgs.length > 0 ? cloneTypeNode(e.typeArgs[0]!) : { id: nextId(this.ctx.tables().ids), kind: "ref", name: JSON_VALUE_NAME, args: [], start: e.start, end: e.end };
    const t = this.ctx.resolveType(written);
    this.jsonable(t, { start: written.start, end: written.end }, "read from");
    if (this.ctx.typing().holdsRef(t)) throw new CompileError("E0509", `'JSON.parse' makes owned values, so '${this.ctx.typing().show(t)}' can't hold references`, written.start, written.end);
    if (this.ctx.tables().typing.holdsPattern(t)) throw unsupported("template literal pattern types in 'JSON.parse'", written);
    if (this.ctx.typing().holdsPart(t, (u) => typeof u !== "string" && this.ctx.typing().kindOf(u) === "fixed")) throw unsupported("fixed-size arrays in 'JSON.parse'", written);
    // Reading builds an instance without its constructor, so nothing would say it is one to dispose.
    if (this.ctx.typing().holdsPart(t, (u) => this.ctx.typing().disposable(u))) throw new CompileError("E0509", "a class with a '[Symbol.dispose]' method can't be read from JSON, which would make one without running its constructor; read its fields and make it with 'new'", written.start, written.end);
    const hidden = this.ctx.typing().holdsPart(t, (u) => typeof u !== "string" && this.ctx.typing().kindOf(u) === "class" && this.ctx.typing().rec(u).fields.some((f) => f.name.startsWith("#")));
    if (hidden) throw new CompileError("E0509", "a class with '#private' fields can't be read from JSON, since JSON doesn't hold them", written.start, written.end);
    const s = this.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, s)) throw new CompileError("E0509", `'JSON.parse' reads a string, not '${this.ctx.typing().show(s)}'`, e.args[0]!.start, e.args[0]!.end);
    if (s !== "string") this.coerce(e.args[0]!, s, "string", "");
    const error = this.ctx.view().arenas.classOf(this.ctx.classes().get("JsonError")!).type;
    this.ctx.raise(e, error, "'JSON.parse'");
    this.ctx.tables().jsonCalls.set(cloneExpr(e), "parse");
    return { type: t, what: "'JSON.parse'" };
  }

  // Refuses a type with a part JSON can't hold, saying why.
  /** @throws {CompileError} */
  private jsonable(this: Mut<this>, t: Type, at: Ref<Span>, verb: string) {
    // What an unknown holds is known once the whole program is checked, and checked then.
    if (this.ctx.typing().holdsPart(t, (u) => this.ctx.typing().isUnknown(u), true)) {
      if (verb !== "written as") throw new CompileError("E0509", "'JSON.parse' can't read into an 'unknown', which holds only what the program puts in one; read into 'Json' to take any JSON", at.start, at.end);
      this.ctx.tables().unknownJson.push({ start: at.start, end: at.end });
    }
    const part = this.unjsonPart(t);
    // A 'never' holds no value, so there is nothing to write: an optional parameter of an
    // implicit type parameter is 'never' in a call leaving it out.
    if (part === undefined || (part === "never" && verb === "written as")) return;
    const r = this.recOf(part);
    const why = r === undefined ? "it has no JSON form"
      : r.kind === "class" ? `a class is ${verb} JSON when it has '@derive(Json)', which '${r.name}' doesn't`
      : r.kind === "variant" ? `an enum holding values is ${verb} JSON when it has '@derive(Json)', which '${r.enum}' doesn't`
      : r.kind === "map" ? (r.set ? "a Set has no JSON form; use an array of its members" : "only a Map with string keys has a JSON form, an object")
      : "it has no JSON form";
    throw new CompileError("E0509", `values of type '${this.ctx.typing().show(part)}' can't be ${verb} JSON: ${why}`, at.start, at.end);
  }

  // The first part of t JSON can't hold. Whether a class or a data enum derives Json is asked
  // outside the walk, which can't lend the checker: the walk stops at the first not yet known,
  // which is asked and the walk run again, so they are asked in the order the walk reaches them.
  /** @throws {CompileError} */
  private unjsonPart(this: Mut<this>, t: Type): Type | undefined {
    let known = new TypeMap<ClassType | VariantType, boolean>();
    for (;;) {
      const part = this.ctx.tables().typing.unjson(t, (c) => known.get(c) === true);
      const kind = this.kindOf(part);
      if (part === undefined || (kind !== "class" && kind !== "variant") || known.has(part as ClassType)) return part;
      known.set(part as ClassType, this.derivesJson(part as ClassType));
    }
  }

  /** @throws {CompileError} */
  private derivesJson(this: Mut<this>, t: ClassType | VariantType): boolean {
    const r = this.ctx.typing().rec(t);
    if (r.kind === "variant") {
      const name = r.enum;
      for (const info of this.ctx.enums().values()) if (info.data !== undefined && info.data.name === name && info.data.json) return true;
      return false;
    }
    const derives = this.cls(t as ClassType).node.derives;
    return derives !== undefined && derives.includes("Json");
  }

  // The global `Number`, unless a name of the program's hides it.
  private isNumberGlobal(this: Mut<this>, e: Ref<Expr>): boolean {
    return e.kind === "ident" && e.name === "Number" && this.unhidden("Number");
  }

  // `Number.isNaN(x)` and the other predicates call the prelude's on the number as an 'f64', which
  // every sized integer converts to.
  /** @throws {CompileError} */
  private numberPredicate(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const what = `'Number.${callee.name}'`;
    if (callee.optional || e.optional) throw new CompileError("E0505", "'Number' is always there, so its functions are called without '?.'", e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", `${what} takes one number`, e.start, e.end);
    const a: Ref<Expr> = e.args[0]!;
    const f64: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: "f64", args: [], start: a.start, end: a.end };
    const arg: Expr = { id: nextId(this.ctx.tables().ids), kind: "as", expr: cloneExpr(a), type: f64, start: a.start, end: a.end };
    this.ctx.tables().numericAs.addId(arg.id);
    const by = this.stdHelper(`Number.${callee.name}`, NUMBER_PREDICATES[callee.name]!, [arg], e);
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.callMade(made);
  }

  // The global `Math`, unless a name of the program's hides it.
  private isMath(this: Mut<this>, e: Ref<Expr>): boolean {
    return e.kind === "ident" && e.name === "Math" && (this.ctx.lookup("Math", undefined) === undefined) && !this.ctx.classes().has("Math") && !this.ctx.byName().has("Math") && !this.ctx.byName().has("const Math") && !this.ctx.enums().has("Math");
  }

  // `Math.abs`, `sign`, `min` and `max` keep the numeric type they are given, a literal taking
  // the type of the numbers beside it as with an operator; the rest take and give `f64`.
  /** @throws {CompileError} */
  private mathCall(this: Mut<this>, e: Ref<Call>, name: string): { type: Type; what: string } {
    const what = `'Math.${name}'`;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (name === "random") {
      if (e.args.length > 0) throw new CompileError("E0504", "'Math.random' takes no arguments", e.start, e.end);
      this.ctx.tables().clocks.setId(e.id, "Math.random");
      return { type: "f64", what };
    }
    const arity = MATH_FLOAT[name];
    if (arity !== undefined) {
      if (e.args.length !== arity) throw new CompileError("E0504", `${what} takes ${arity === 1 ? "one number" : "two numbers"}`, e.start, e.end);
      for (const a of e.args) {
        const read = this.read(a);
        const t = this.brandBase(read);
        if (t === "f64" || this.adapt(a, "f64")) continue;
        throw new CompileError("E0111", isNumeric(t) ? `${what} takes a '${this.ctx.typing().show("f64")}', an f64, not '${this.ctx.typing().show(t)}'; convert it with 'as', as in 'n as f64'` : `${what} takes a number, not '${this.ctx.typing().show(t)}'`, a.start, a.end);
      }
      this.ctx.tables().maths.addId(e.id);
      return { type: "f64", what };
    }
    if (!["abs", "sign", "min", "max"].includes(name)) throw new CompileError("E0801", `'Math' has no '${name}' in Fish yet`, e.start, e.end);
    const many = name === "min" || name === "max";
    if (many ? e.args.length === 0 : e.args.length !== 1) throw new CompileError("E0504", many ? `${what} takes one or more numbers` : `${what} takes one number`, e.start, e.end);
    let given: Type[] = [];
    for (const a of e.args) {
      const read = this.read(a);
      given.push(this.brandBase(read));
    }
    for (let i: usize = 0; i < given.length; i++) {
      if (!isNumeric(given[i]!)) throw new CompileError("E0504", `${what} takes numbers, not '${this.ctx.typing().show(given[i]!)}'`, e.args[i]!.start, e.args[i]!.end);
    }
    let to: Type = "i64";
    let chosen = false;
    for (let i: usize = 0; i < e.args.length; i++) {
      if (!this.literalOnly(e.args[i]!, true)) {
        to = given[i]!;
        chosen = true;
        break;
      }
    }
    if (!chosen) for (const g of given) if (isFloat(g)) to = "f64";
    for (let i: usize = 0; i < e.args.length; i++) {
      if (given[i] !== to && !this.adapt(e.args[i]!, to)) throw new CompileError("E0111", `${what} takes numbers of one type, but got '${this.ctx.typing().show(to)}' and '${this.ctx.typing().show(given[i]!)}'; convert one with 'as'`, e.args[i]!.start, e.args[i]!.end);
    }
    this.ctx.tables().maths.addId(e.id);
    return { type: to, what };
  }

  // `new Uint8Array(...)` and its siblings: an empty one, n zeros, a copy of an array's elements,
  // or the elements an ArrayBuffer holds, which it takes, as every typed array owns its own.
  /** @throws {CompileError} */
  private typedNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, name: TypedName, list: Ref<Expr[]>): Type {
    const typed = this.ctx.tables().typing.typedArray(name);
    const element = this.ctx.typing().rec(typed).element;
    const at = { start: e.start, end: e.end };
    const usage = name === "ArrayBuffer" ? "'new ArrayBuffer(n)' takes its length in bytes" : `'new ${name}' takes a length, an array to copy, or an ArrayBuffer with an optional byte offset and length`;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    this.refuseSpread(list);
    if (list.length === 0) {
      const empty: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements: [], ...at };
      return this.typedAs(e, empty, typed);
    }
    const source: Ref<Expr> = list[0]!;
    const rest: usize = list.length - 1;
    if (rest > (name === "ArrayBuffer" ? 0 : 2)) throw new CompileError("E0504", usage, e.start, e.end);
    if (source.kind === "array" && rest === 0 && name !== "ArrayBuffer") return this.typedAs(e, cloneExpr(source), typed);
    const t = this.value(source);
    this.ctx.exprsState.once.add(source.id);
    const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    if (isInteger(t) && rest === 0) {
      const length = this.arrayLength(source, false);
      const zero = this.typedZero(name, { start: source.start, end: source.end });
      const zeros = this.typedCall("array typed zeros", [length, zero], at);
      return this.typedAs(e, zeros, typed);
    }
    if (this.ctx.tables().typing.typedName(held) === "ArrayBuffer" && name !== "ArrayBuffer") {
      const size = BigInt(typedSize(name));
      const helper = `array from buffer ${this.typedElement(element)}`;
      const offset = rest >= 1 ? this.arrayLength(list[1]!, false) : this.intAt(0n, at);
      const count = rest >= 2 ? this.arrayLength(list[2]!, false) : this.intAt(-1n, at);
      const bytes = this.intAt(size, at);
      const label: Expr = { id: nextId(this.ctx.tables().ids), kind: "string", value: name, ...at };
      const made = this.typedCall(helper, [cloneExpr(source), offset, count, bytes, label], at);
      return this.typedAs(e, made, typed);
    }
    if (this.isArray(held) && rest === 0 && name !== "ArrayBuffer") {
      const inner = this.ctx.typing().rec(held).element;
      const got = this.ctx.tables().typing.lower(inner);
      if (got !== element) throw new CompileError("E0101", `'new ${name}' copies elements of type '${this.ctx.typing().show(element)}', not '${this.ctx.typing().show(got)}'; convert them first, as in 'xs.map((x) => x as ${this.ctx.typing().show(element)})'${floatInto(got, element)}`, source.start, source.end);
      const callId = nextId(this.ctx.tables().ids);
      const memberId = nextId(this.ctx.tables().ids);
      const sliced: Expr = { id: callId, kind: "call", callee: { id: memberId, kind: "member", object: cloneExpr(source), name: "slice", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
      return this.typedAs(e, sliced, typed);
    }
    throw new CompileError("E0504", usage, e.start, e.end);
  }

  // `e` rewritten as `to`, which makes a typed array's elements, typed as that typed array.
  /** @throws {CompileError} */
  private typedAs(this: Mut<this>, e: Ref<Expr>, to: Expr, typed: ArrayType, mapped = false): Type {
    const made = this.become(e, to);
    this.expect(made, typed);
    const t = this.value(made);
    const name = this.ctx.tables().typing.typedName(typed)!;
    const want = this.ctx.typing().rec(typed).element;
    let element: Type | undefined = undefined;
    if (this.isArray(t)) {
      const inner = this.ctx.typing().rec(t).element;
      element = this.ctx.tables().typing.lower(inner);
    }
    // A map function giving another number type is told how to convert what it gives.
    if (mapped && element !== undefined && isNumeric(element) && !this.ctx.tables().typing.fits(t, typed)) {
      throw new CompileError("E0101", `'${name}.from' holds elements of type '${this.ctx.typing().show(want)}', and this function gives '${this.ctx.typing().show(element)}'; convert what it gives, as in '(x) => (...) as ${this.ctx.typing().show(want)}'${floatInto(element, want)}`, e.start, e.end);
    }
    this.coerceAs(made, t, typed, "type ", " is not assignable to type ", "");
    return typed;
  }

  // A typed array's byte length, byte offset, element size and buffer. It owns its elements from
  // the start of its own buffer, so its offset is 0 and its buffer is a copy of its bytes.
  /** @throws {CompileError} */
  private typedMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, name: TypedName): Type {
    const at = { start: e.start, end: e.end };
    const size = typedSize(name);
    if (this.linked(e)) throw unsupported("optional chains reading a typed array's properties", e);
    this.ctx.exprsState.once.add(e.object.id);
    let to: Expr;
    if (e.name === "BYTES_PER_ELEMENT") to = this.intAt(BigInt(size), at);
    else if (e.name === "byteOffset") {
      const id = nextId(this.ctx.tables().ids);
      const zero = this.intAt(0n, at);
      const usize: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: "usize", args: [], ...at };
      to = { id, kind: "as", expr: zero, type: usize, ...at };
    } else if (e.name === "buffer") {
      const typed = this.ctx.tables().typing.typedArray(name);
      const element = this.ctx.typing().rec(typed).element;
      const helper = `array typed buffer ${this.typedElement(element)}`;
      const bytes = this.intAt(BigInt(size), at);
      to = this.typedCall(helper, [cloneExpr(e.object), bytes], at);
    } else {
      const length: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(e.object), name: "length", optional: false, ...at };
      if (size === 1) to = length;
      else {
        const id = nextId(this.ctx.tables().ids);
        to = { id, kind: "binary", op: "*", left: length, right: this.intAt(BigInt(size), at), ...at };
      }
    }
    const made = this.become(e, to);
    return this.typeOf(made);
  }

  private intAt(this: Mut<this>, value: bigint, at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "int", value, start: at.start, end: at.end };
  }

  // A `subarray` is a copy, so a write to it would be lost where JavaScript's reaches the array
  // it views: it is read, and never bound with 'let', assigned, lent mutably or changed.
  /** @throws {CompileError} */
  readOnlySubarray(this: Mut<this>, e: Ref<Expr>) {
    const now = this.ctx.tables().rewrites.rewritten(e);
    const from = now !== undefined ? this.ctx.exprsState.subarrays.get(now) : this.ctx.exprsState.subarrays.get(e);
    if (from === undefined) return;
    const named = from === "(...)" ? "the array it came from" : `'${from}'`;
    throw new CompileError("E0212", `subarray copies in Fish, so writes would not reach ${named}; use 'slice()' for a copy you'll change, or write through ${named} at an offset`, e.start, e.end);
  }

  private typedCall(this: Mut<this>, name: string, args: Expr[], at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name, start: at.start, end: at.end }, args, typeArgs: [], optional: false, start: at.start, end: at.end };
  }

  // A typed array's element as std's helpers for it are named, f64 by its own name rather than
  // as the 'number' a diagnostic shows.
  private typedElement(element: Type): string {
    const shown = this.ctx.typing().show(element);
    return shown === "number" ? "f64" : shown;
  }

  // A zero of a typed array's element, which picks the helper's instance.
  private typedZero(this: Mut<this>, name: TypedName, at: Ref<Span>): Expr {
    const span = { start: at.start, end: at.end };
    const typed = this.ctx.tables().typing.typedArray(name);
    const element = this.ctx.typing().rec(typed).element;
    return { id: nextId(this.ctx.tables().ids), kind: "as", expr: { id: nextId(this.ctx.tables().ids), kind: "int", value: 0n, ...span }, type: { id: nextId(this.ctx.tables().ids), kind: "ref", name: this.ctx.typing().show(element), args: [], ...span }, ...span };
  }

  // `Uint8Array.from(xs, f?)` and `Uint8Array.of(...)`: a typed array of the elements given, or of
  // what f makes of each; `Uint8Array.BYTES_PER_ELEMENT` is its element's size.
  /** @throws {CompileError} */
  private typedStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, name: TypedName): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedArray(name);
    const at = { start: e.start, end: e.end };
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}.${callee.name}' takes no type arguments`, e.start, e.end);
    // `Uint8Array.fromBase64(s, options?)` and `Uint8Array.fromHex(s)`, as `u8`'s are, giving a
    // Uint8Array.
    if (name === "Uint8Array" && BYTE_DECODERS[callee.name] !== undefined) {
      const most: usize = callee.name === "fromBase64" ? 2 : 1;
      if (e.args.length < 1 || e.args.length > most) throw new CompileError("E0504", most === 1 ? "'Uint8Array.fromHex' takes one string of hex digits" : "'Uint8Array.fromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'", e.start, e.end);
      this.refuseSpread(e.args);
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      const call = this.typedCall(BYTE_DECODERS[callee.name]!, args, at);
      return { type: this.typedAs(e, call, typed), what: `'Uint8Array.${callee.name}'` };
    }
    if (name === "ArrayBuffer" || (callee.name !== "from" && callee.name !== "of")) throw new CompileError("E0502", `'${name}' has no static '${callee.name}'${name === "ArrayBuffer" ? "" : `; make one with 'new ${name}(...)', '${name}.from(xs)' or '${name}.of(...)'`}`, callee.start, callee.end);
    this.refuseSpread(e.args);
    if (callee.name === "of") {
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements, ...at };
      return { type: this.typedAs(e, made, typed), what: `'${name}.of'` };
    }
    if (e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", `'${name}.from' takes the array to copy, and an optional function mapping each value`, e.start, e.end);
    if (e.args.length > 1) {
      const mapped: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(e.args[0]!), name: "map", optional: false, ...at }, args: [cloneExpr(e.args[1]!)], typeArgs: [], optional: false, ...at };
      return { type: this.typedAs(e, mapped, typed, true), what: `'${name}.from'` };
    }
    const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "new", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name, ...at }, args: [cloneExpr(e.args[0]!)], typeArgs: [], ...at };
    return { type: this.typedAs(e, made, typed), what: `'${name}.from'` };
  }

  // Node's Buffer statics, through std's Buffer helpers: `from` text in an encoding or bytes to
  // copy, `alloc` zeros or a fill, `concat`, `byteLength` of text in UTF-8, and `compare`.
  /** @throws {CompileError} */
  private bufferStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedArray("Buffer");
    const at = { start: e.start, end: e.end };
    const what = `'Buffer.${callee.name}'`;
    const args: Ref<Expr[]> = e.args;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type arguments`, e.start, e.end);
    this.refuseSpread(args);
    if (callee.name === "from") {
      this.bufferArity(e, 1, 2, "'Buffer.from' takes a string and an optional encoding, or the bytes to copy");
      const source: Ref<Expr> = args[0]!;
      const t = this.value(source);
      this.ctx.exprsState.once.add(source.id);
      const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
      if (stringLike(this.ctx.tables().typing, held)) {
        const encoding = this.bufferEncoding(args.length > 1 ? args[1]! : undefined, at);
        const call = this.typedCall("array buffer from", [cloneExpr(source), encoding], at);
        return { type: this.typedAs(e, call, typed), what };
      }
      if (args.length > 1) throw new CompileError("E0504", "'Buffer.from' takes an encoding only with a string; bytes are copied as they are", args[1]!.start, args[1]!.end);
      const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "new", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "Buffer", ...at }, args: [cloneExpr(source)], typeArgs: [], ...at };
      return { type: this.typedAs(e, made, typed), what };
    }
    if (callee.name === "alloc" || callee.name === "allocUnsafe") {
      this.bufferArity(e, 1, 2, `${what} takes a size and an optional number to fill it with`);
      const fill = args.length > 1 ? this.arrayLength(args[1]!, false) : this.intAt(0n, at);
      const size = this.arrayLength(args[0]!, true);
      const call = this.typedCall("array buffer alloc", [size, fill], at);
      return { type: this.typedAs(e, call, typed), what };
    }
    if (callee.name === "concat") {
      this.bufferArity(e, 1, 2, "'Buffer.concat' takes an array of Buffers and an optional total length");
      const total = args.length > 1 ? this.arrayLength(args[1]!, false) : this.intAt(-1n, at);
      const call = this.typedCall("array buffer concat", [cloneExpr(args[0]!), total], at);
      return { type: this.typedAs(e, call, typed), what };
    }
    let call: Expr;
    if (callee.name === "byteLength") {
      this.bufferArity(e, 1, 2, "'Buffer.byteLength' takes a string, and an optional encoding");
      const source: Ref<Expr> = args[0]!;
      const t = this.value(source);
      this.ctx.exprsState.once.add(source.id);
      const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
      const encoding: Ref<Expr> | undefined = args.length > 1 ? args[1]! : undefined;
      if (encoding !== undefined && !(encoding.kind === "string" && (encoding.value === "utf8" || encoding.value === "utf-8"))) throw new CompileError("E0504", "'Buffer.byteLength' counts UTF-8 here; leave the encoding out, or take the length of 'Buffer.from(s, encoding)'", encoding.start, encoding.end);
      call = this.isArray(held) ? { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: "length", optional: false, ...at } : this.typedCall("array buffer byte length", [cloneExpr(source)], at);
    } else if (callee.name === "compare") {
      this.bufferArity(e, 2, 2, "'Buffer.compare' takes the two Buffers to compare");
      call = this.typedCall("array buffer compare", [cloneExpr(args[0]!), cloneExpr(args[1]!)], at);
    } else throw new CompileError("E0801", `${what} isn't supported yet; Buffer has ${BUFFER_STATICS.join(", ")}`, callee.start, callee.end);
    const made = this.become(e, call);
    return this.callMade(made);
  }

  /** @throws {CompileError} */
  private bufferArity(e: Ref<Call>, least: usize, most: usize, usage: string): void {
    if (e.args.length < least || e.args.length > most) throw new CompileError("E0504", usage, e.start, e.end);
  }

  // A Buffer's own methods, through std's Buffer helpers, which borrow it.
  /** @throws {CompileError} */
  private bufferCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    const args: Ref<Expr[]> = e.args;
    if (this.linked(callee)) throw unsupported("optional chains calling Buffer methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${callee.name}' takes no type arguments`, e.start, e.end);
    this.refuseSpread(args);
    const object = cloneExpr(callee.object);
    let call: Expr;
    const read = BUFFER_WIDTHS.get(callee.name);
    if (read !== undefined) {
      if (args.length > 1) throw new CompileError("E0504", `'${callee.name}' takes an optional offset`, e.start, e.end);
      const offset = args.length > 0 ? this.arrayLength(args[0]!, false) : this.intAt(0n, at);
      const little: Expr = { id: nextId(this.ctx.tables().ids), kind: "bool", value: callee.name.endsWith("LE"), ...at };
      call = this.typedCall(`array buffer read ${read}`, [object, offset, little], at);
    } else if (BUFFER_WRITE_WIDTHS.get(callee.name) !== undefined) {
      const width = BUFFER_WRITE_WIDTHS.get(callee.name)!;
      if (args.length < 1 || args.length > 2) throw new CompileError("E0504", `'${callee.name}' takes the value to write and an optional offset`, e.start, e.end);
      const offset = args.length > 1 ? this.arrayLength(args[1]!, false) : this.intAt(0n, at);
      const little: Expr = { id: nextId(this.ctx.tables().ids), kind: "bool", value: callee.name.endsWith("LE"), ...at };
      // A 64-bit write takes a bigint as Node's does; the others any number, made the helper's.
      const value = width === "u64" || width === "i64" ? cloneExpr(args[0]!) : this.numberAs(args[0]!, width === "f32" || width === "f64" ? "f64" : "i64");
      call = this.typedCall(`array buffer write ${width}`, [object, value, offset, little], at);
    } else if (callee.name === "write") {
      call = this.bufferWrite(e, object, at);
    } else if (callee.name === "copy") {
      if (args.length < 1 || args.length > 4) throw new CompileError("E0504", "'copy' takes the Buffer to copy into, and an optional target start, source start and source end", e.start, e.end);
      const targetStart = args.length > 1 ? this.arrayLength(args[1]!, false) : this.intAt(0n, at);
      const sourceStart = args.length > 2 ? this.arrayLength(args[2]!, false) : this.intAt(0n, at);
      const sourceEnd = args.length > 3 ? this.arrayLength(args[3]!, false) : this.intAt(9223372036854775807n, at);
      call = this.typedCall("array buffer copy", [object, cloneExpr(args[0]!), targetStart, sourceStart, sourceEnd], at);
    } else if (callee.name === "swap16" || callee.name === "swap32" || callee.name === "swap64") {
      if (args.length > 0) throw new CompileError("E0504", `'${callee.name}' takes no arguments`, e.start, e.end);
      call = this.typedCall(`array buffer ${callee.name}`, [object], at);
    } else if (callee.name === "indexOf" || callee.name === "includes") {
      if (args.length > 2) throw new CompileError("E0504", `'${callee.name}' takes the text to find and an optional offset`, e.start, e.end);
      const from = args.length > 1 ? this.arrayLength(args[1]!, false) : this.intAt(0n, at);
      call = this.typedCall(`array buffer ${callee.name === "indexOf" ? "index of" : "includes"}`, [object, cloneExpr(args[0]!), from], at);
    } else if (callee.name === "toString") {
      if (args.length > 3) throw new CompileError("E0504", "'toString' takes an optional encoding, start and end", e.start, e.end);
      const start = args.length > 1 ? this.arrayLength(args[1]!, false) : this.intAt(0n, at);
      const end = args.length > 2 ? this.arrayLength(args[2]!, false) : this.intAt(9223372036854775807n, at);
      const encoding = this.bufferEncoding(args.length > 0 ? args[0]! : undefined, at);
      call = this.typedCall("array buffer text", [object, encoding, start, end], at);
    } else {
      if (args.length !== 1) throw new CompileError("E0504", `'${callee.name}' takes the Buffer to compare with`, e.start, e.end);
      call = this.typedCall(callee.name === "equals" ? "array buffer equals" : "array buffer compare", [object, cloneExpr(args[0]!)], at);
    }
    const made = this.become(e, call);
    return this.callMade(made);
  }

  // A number given to std as an 'i64' or an 'f64', which every sized number converts to.
  private numberAs(this: Mut<this>, a: Ref<Expr>, to: "i64" | "f64"): Expr {
    const type: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: to, args: [], start: a.start, end: a.end };
    const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "as", expr: cloneExpr(a), type, start: a.start, end: a.end };
    this.ctx.tables().numericAs.addId(made.id);
    return made;
  }

  // `buf.write(s, offset?, length?, encoding?)`, the encoding also taken second or third as Node
  // takes it, told apart by being a string.
  /** @throws {CompileError} */
  private bufferWrite(this: Mut<this>, e: Ref<Call>, object: Expr, at: Ref<Span>): Expr {
    const args: Ref<Expr[]> = e.args;
    const usage = "'write' takes a string, then an optional offset, length and encoding";
    if (args.length < 1 || args.length > 4) throw new CompileError("E0504", usage, e.start, e.end);
    let numbers: Expr[] = [];
    let encodingAt: usize = 0;
    for (let i: usize = 1; i < args.length; i++) {
      const t = this.value(args[i]!);
      this.ctx.exprsState.once.add(args[i]!.id);
      const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
      if (stringLike(this.ctx.tables().typing, held) || i === 3) {
        if (i + 1 !== args.length) throw new CompileError("E0504", usage, args[i]!.start, args[i]!.end);
        encodingAt = i;
      } else numbers.push(this.arrayLength(args[i]!, false));
    }
    const offset = numbers.length > 0 ? cloneExpr(numbers[0]!) : this.intAt(0n, at);
    const length = numbers.length > 1 ? cloneExpr(numbers[1]!) : this.intAt(-1n, at);
    const encoding = this.bufferEncoding(encodingAt > 0 ? args[encodingAt]! : undefined, at);
    return this.typedCall("array buffer write text", [object, cloneExpr(args[0]!), offset, length, encoding], at);
  }

  // Whether a Buffer's `indexOf` or `includes` looks for text, as Node's do, rather than a byte.
  /** @throws {CompileError} */
  private bufferSearch(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): boolean {
    if ((callee.name !== "indexOf" && callee.name !== "includes") || e.args.length === 0 || e.args[0]!.kind === "spread") return false;
    const t = this.value(e.args[0]!);
    this.ctx.exprsState.once.add(e.args[0]!.id);
    const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    return stringLike(this.ctx.tables().typing, held);
  }

  // A Buffer method's encoding, utf8 when left out; a literal one Buffer lacks is refused here,
  // and any other is checked against BufferEncoding.
  /** @throws {CompileError} */
  private bufferEncoding(this: Mut<this>, given: Ref<Expr> | undefined, at: Ref<Span>): Expr {
    if (given === undefined) return { id: nextId(this.ctx.tables().ids), kind: "string", value: "utf8", start: at.start, end: at.end };
    if (given.kind === "string" && !BUFFER_ENCODINGS.includes(given.value)) throw new CompileError("E0504", `Buffer has no encoding '${given.value}' here; use one of ${BUFFER_ENCODINGS.map((n) => `'${n}'`).join(", ")}`, given.start, given.end);
    return cloneExpr(given);
  }

  /** @throws {CompileError} */
  private arrayStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const at = { start: callee.start, end: callee.end };
    if (callee.name === "of") {
      if (e.typeArgs.length > 1) throw new CompileError("E0106", "'Array.of' takes one type argument, its element type", e.start, e.end);
      if (e.typeArgs.length > 0) this.ctx.tables().ofElements.setId(e.id, cloneTypeNode(e.typeArgs[0]!));
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      const tables = this.ctx.tables();
      const literal = tables.rewrites.replace(e, { id: 0, kind: "array", elements, start: e.start, end: e.end });
      return { type: this.value(literal), what: "'Array.of'" };
    }
    // `Array.isArray(v)`: whether v holds an array, which narrows a union to its array members.
    if (callee.name === "isArray") {
      if (e.typeArgs.length > 0 || e.args.length !== 1) throw new CompileError("E0504", "'Array.isArray' takes the value to test", e.start, e.end);
      this.read(e.args[0]!);
      this.ctx.tables().kindTests.setId(e.id, "Array");
      return { type: "boolean", what: "'Array.isArray'" };
    }
    if (callee.name !== "from") throw new CompileError("E0502", `'Array' has no '${callee.name}'; arrays are made with 'Array.of', 'Array.from' or 'new Array(n).fill(x)'`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'Array.from' takes no type argument; its element type is what the source holds, or what the map function gives", e.start, e.end);
    if (e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", "'Array.from' takes what to make the array from, and an optional function mapping each value", e.start, e.end);
    const source: Ref<Expr> = e.args[0]!;
    const mapping = e.args.length > 1;
    let length: Expr | undefined = undefined;
    if (source.kind === "object" && source.props.length === 1) {
      const prop: Ref<ObjectProp> = source.props[0]!;
      if (prop.kind === "property" && prop.key === "length") length = this.arrayLength(prop.value, false);
      else if (prop.kind === "shorthand" && prop.name === "length" && prop.default === undefined) {
        const named: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "length", start: prop.start, end: prop.end };
        length = this.arrayLength(named, false);
      }
    }
    let made: Expr;
    if (length !== undefined) {
      if (!mapping) throw new CompileError("E0504", "'Array.from({ length: n })' alone would hold n undefined values, which Fish has no way to make; give it a function, as in 'Array.from({ length: n }, (_, i) => i)'", e.start, e.end);
      made = this.typedCall("array range", [length], at);
    } else {
      const t = this.value(source);
      const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
      const inner = this.embeddedIterated(source, held);
      if (inner !== undefined) {
        const id = nextId(this.ctx.tables().ids);
        const calleeId = nextId(this.ctx.tables().ids);
        const listing = this.embeddedOf(held)!.embedded === "Set" ? "values" : "entries";
        const listed: Expr = { id, kind: "call", callee: { id: calleeId, kind: "member", object: inner, name: listing, optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
        let args: Expr[] = [listed];
        for (let i: usize = 1; i < e.args.length; i++) args.push(cloneExpr(e.args[i]!));
        const replaced = this.ctx.tables().rewrites.replace(e, { ...e, args });
        return this.callMade(replaced);
      }
      if (this.ctx.typing().iterableElement(held) !== undefined) made = this.typedCall(this.isRefType(t) ? "array from iterable ref" : "array from iterable", [cloneExpr(source)], at);
      else if (this.isArray(held)) made = mapping ? cloneExpr(source) : { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: "slice", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
      else if (stringLike(this.ctx.tables().typing, held)) made = this.typedCall("array chars", [cloneExpr(source)], at);
      else if (this.ctx.typing().yieldsOf(held) !== undefined) made = this.typedCall("array collect", [cloneExpr(source)], at);
      // Asked twice, as the ids each asking makes are kept in step with the code before.
      else if (this.iteratorCall(source, held) !== undefined) {
        const iterated = this.iteratorCall(source, held)!;
        made = this.typedCall("array collect", [iterated], at);
      } else throw new CompileError("E0119", `'Array.from' makes an array from an array, a string, a generator, an iterable class or '{ length: n }', not '${this.ctx.typing().show(t)}'`, source.start, source.end);
    }
    if (mapping) {
      const id = nextId(this.ctx.tables().ids);
      const calleeId = nextId(this.ctx.tables().ids);
      const object = made;
      made = { id, kind: "call", callee: { id: calleeId, kind: "member", object, name: "map", optional: false, ...at }, args: [cloneExpr(e.args[1]!)], typeArgs: [], optional: false, ...at };
    }
    const madeId = idOfExpr(made);
    const replaced = this.ctx.tables().rewrites.replace(e, withIdExpr(made, madeId, 0, [e.start, e.end]));
    return this.callMade(replaced);
  }

  // An object literal meeting a dictionary: the Map it is, made from its entries in order. A
  // spread dictionary's entries go in where it is written, and a key written again keeps its first
  // place with its last value, as a JavaScript object's does.
  /** @throws {CompileError} */
  private dictLiteral(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, t: MapType) {
    const at = { start: e.start, end: e.end };
    let entries: Elements = [];
    for (const p of e.props) {
      if (p.kind === "spread") {
        entries.push({ id: nextId(this.ctx.tables().ids), kind: "spread", value: this.dictSpread(p.value), start: p.start, end: p.end });
        continue;
      }
      if (p.kind !== "property" && p.kind !== "shorthand") throw unsupported("methods and accessors in a dictionary", p);
      const key: Expr = p.kind === "property" ? this.dictPropKey(p.key, { start: p.start, end: p.end }) : { id: nextId(this.ctx.tables().ids), kind: "string", value: propName(p), start: p.start, end: p.end };
      const value: Expr = p.kind === "property" ? cloneExpr(p.value) : { id: nextId(this.ctx.tables().ids), kind: "ident", name: p.name, start: p.start, end: p.end };
      entries.push({ id: nextId(this.ctx.tables().ids), kind: "array", elements: [key, value], start: p.start, end: p.end });
    }
    const args: Expr[] = entries.length > 0 ? [{ id: nextId(this.ctx.tables().ids), kind: "array", elements: entries, ...at }] : [];
    const map: Expr = { id: nextId(this.ctx.tables().ids), kind: "new", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "Map", ...at }, args, typeArgs: [], ...at };
    const made = this.become(e, map);
    this.ctx.exprsState.wanted.setId(made.id, t);
  }

  // `...d` in a dictionary literal: d's entries, read without taking d.
  /** @throws {CompileError} */
  private dictSpread(this: Mut<this>, from: Ref<Expr>): Expr {
    if (from.kind === "ident") this.ctx.exprsState.objects.add(from.id);
    const t = this.value(from);
    this.ctx.exprsState.once.add(from.id);
    if (this.dictOf(t) === undefined) throw new CompileError("E0119", `only a dictionary spreads into a dictionary, not '${this.ctx.typing().show(t)}'`, from.start, from.end);
    return this.dictMethod(from, "entries", [], { start: from.start, end: from.end });
  }

  // A dictionary literal's key: a name as the string it is, a computed one checked to be a string.
  /** @throws {CompileError} */
  private dictPropKey(this: Mut<this>, key: Ref<PropertyName>, at: Ref<Span>): Expr {
    const name = keyText(key);
    if (typeof key !== "string") return this.dictKey(key, true);
    return { id: nextId(this.ctx.tables().ids), kind: "string", value: name, start: at.start, end: at.end };
  }

  // `Object.keys(o)`, `Object.values(o)` and `Object.entries(o)`: o's fields are known while
  // compiling, so each becomes an array literal reading them, the values cloned. A dictionary's
  // become calls of its Map's own, which give its entries in the order they were made.
  /** @throws {CompileError} */
  private objectStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    if (name !== "keys" && name !== "values" && name !== "entries" && name !== "is" && name !== "hasOwn") throw new CompileError("E0502", `'Object' has no '${name}' yet; it has 'keys', 'values', 'entries', 'is' and 'hasOwn'`, callee.start, callee.end);
    if (callee.optional || e.optional) throw new CompileError("E0505", `'Object' is always there, so 'Object.${name}' is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'Object.${name}' takes no type arguments`, e.start, e.end);
    if (name === "is") return this.objectIs(e);
    if (name === "hasOwn") return this.objectHasOwn(e);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0504", `'Object.${name}' takes the object to read`, e.start, e.end);
    return this.objectStaticOf(e, name, e.args[0]!);
  }
  // `BigInt.asIntN(bits, n)` and `BigInt.asUintN(bits, n)`: n wrapped to a signed or unsigned
  // integer of that many bits, still a bigint.
  /** @throws {CompileError} */
  private bigWrap(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const what = `'BigInt.${callee.name}'`;
    if (callee.optional || e.optional) throw new CompileError("E0505", `'BigInt' is always there, so ${what} is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type arguments`, e.start, e.end);
    if (e.args.length !== 2) throw new CompileError("E0504", `${what} takes a bit count and a bigint`, e.start, e.end);
    this.refuseSpread(e.args);
    const bits = this.value(e.args[0]!);
    if (bits !== "i64" && !this.adapt(e.args[0]!, "i64")) throw new CompileError("E0504", `a bit count is an 'i64', not '${this.ctx.typing().show(bits)}'`, e.args[0]!.start, e.args[0]!.end);
    const n = this.operand(e.args[1]!);
    if (n !== "bigint") throw new CompileError("E0504", `${what} wraps a bigint, not '${this.ctx.typing().show(n)}'${isInteger(n) ? "; make one with 'BigInt(x)'" : ""}`, e.args[1]!.start, e.args[1]!.end);
    this.ctx.tables().bigWraps.addId(e.id);
    return { type: "bigint", what };
  }

  // `Object.is(a, b)`: the `===` Fish's values already have, but with floats compared as SameValue
  // does, NaN equal to NaN and -0 apart from 0. JavaScript's compares objects by identity, which
  // Fish values don't have, so they are refused rather than compared by value.
  /** @throws {CompileError} */
  private objectIs(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 2) throw new CompileError("E0504", "'Object.is' takes 2 arguments", e.start, e.end);
    this.refuseSpread(e.args);
    const compared: Expr = { id: 0, kind: "binary", op: "===", left: cloneExpr(e.args[0]!), right: cloneExpr(e.args[1]!), start: e.start, end: e.end };
    const equality = this.ctx.tables().rewrites.replace(e, compared);
    this.ctx.tables().sameValues.addId(equality.id);
    const type = this.value(equality);
    if (equality.kind === "binary") {
      this.identityless(equality.left);
      this.identityless(equality.right);
    }
    return { type, what: "'Object.is'" };
  }

  // `Object.hasOwn(o, key)` is `key in o`: a dictionary's `has`, or, on an object or a class
  // instance, the key known while compiling, an optional field having it when it holds a value.
  // Unlike `in`, a class's methods and accessors aren't its own.
  /** @throws {CompileError} */
  private objectHasOwn(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 2) throw new CompileError("E0504", "'Object.hasOwn' takes the object and the key to look for", e.start, e.end);
    this.refuseSpread(e.args);
    const test: Expr = { id: 0, kind: "binary", op: "in", left: cloneExpr(e.args[1]!), right: cloneExpr(e.args[0]!), start: e.start, end: e.end };
    const made = this.ctx.tables().rewrites.replace(e, test);
    this.ctx.tables().ownKeyTests.addId(made.id);
    return { type: this.value(made), what: "'Object.hasOwn'" };
  }

  /** @throws {CompileError} */
  private identityless(this: Mut<this>, side: Ref<Expr>): void {
    const t = this.ctx.tables().typing.lower(this.ctx.held().types.get(side) ?? "null");
    const kind = this.kindOf(t);
    if (kind === "object" || kind === "class" || kind === "array" || kind === "fixed" || kind === "recursive" || kind === "variant") {
      throw new CompileError("E0504", `'Object.is' compares by identity, which Fish's values don't have; compare '${this.ctx.typing().show(t)}' by value with '==='`, side.start, side.end);
    }
  }

  /** @throws {CompileError} */
  private objectStaticOf(this: Mut<this>, e: Ref<Call>, name: string, o: Ref<Expr>): { type: Type; what: string } {
    const probe = this.spannedCopy(o);
    const probed = this.value(probe);
    if (this.dictOf(probed) !== undefined) {
      const call = this.dictCall(e, o, name, []);
      return this.callMade(call);
    }
    const which: "keys" | "values" | "entries" = name === "keys" ? "keys" : name === "values" ? "values" : "entries";
    const fields = this.objectRead(which, o).fields;
    const at = { start: e.start, end: e.end };
    let elements: Elements = [];
    for (const f of fields) {
      if (name === "keys") elements.push(this.fieldKey(f, at));
      else if (name === "values") elements.push(this.fieldRead(o, f, at));
      else {
        const id = nextId(this.ctx.tables().ids);
        const key = this.fieldKey(f, at);
        const value = this.fieldRead(o, f, at);
        elements.push({ id, kind: "array", elements: [key, value], ...at });
      }
    }
    const array = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "array", elements, ...at });
    this.ctx.tables().objectReads.setId(array.id, { name: which, object: cloneExpr(o) });
    return { type: this.value(array), what: `'Object.${name}'` };
  }
  // A copy of `e` with fresh ids, standing where `e` is.
  private spannedCopy(this: Mut<this>, e: Ref<Expr>): Expr {
    const copy = renumbered(cloneExpr(e), this.ctx.tables().ids);
    return this.spanned(copy, e);
  }
  // A field's name, as `Object.keys` gives it.
  private fieldKey(this: Mut<this>, f: Ref<Field>, at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "string", value: f.name, start: at.start, end: at.end };
  }
  // A field of o read again, cloned unless it copies, as `Object.values` gives it.
  private fieldRead(this: Mut<this>, o: Ref<Expr>, f: Ref<Field>, at: Ref<Span>): Expr {
    const id = nextId(this.ctx.tables().ids);
    const object = this.spannedCopy(o);
    const member: Expr = { id, kind: "member", object, name: f.name, optional: false, start: at.start, end: at.end };
    if (this.ctx.typing().isCopy(f.type)) return member;
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: member, name: "clone", optional: false, start: at.start, end: at.end }, args: [], typeArgs: [], optional: false, start: at.start, end: at.end };
  }

  // The fields `Object.keys`, `values` or `entries` reads from o, and the array it gives. An
  // instance gives its public fields, bases' first, in declaration order; an object type has only
  // its sorted order, which printing and JSON use too. Values are typed as the union of the fields'.
  /** @throws {CompileError} */
  private objectRead(this: Mut<this>, name: "keys" | "values" | "entries", o: Ref<Expr>): { fields: Field[]; type: ArrayType } {
    // The object is read once per field, so it has to be a place reading it again gives.
    const notPlace = `'Object.${name}' reads a variable or a field; store this value in a 'const' first`;
    if (!namedPlace(o)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const probe = this.spannedCopy(o);
    const read = this.read(probe);
    const t = this.ctx.tables().typing.unfolded(read);
    if (!this.rooted(probe)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const r = this.recOf(t);
    if (r?.kind === "map") {
      const which = r.set ? "Set" : "Map";
      throw new CompileError("E0504", `'Object.${name}' reads an object's fields, and a ${which} has none; use the ${which}'s own '${name}()'`, o.start, o.end);
    }
    // A parameter typed with an object type gives that type's fields, as TypeScript types them.
    const shape: Type = r?.kind === "param" && r.bound !== undefined && this.kindOf(r.bound) === "object" ? r.bound : t;
    const sr = this.recOf(shape);
    if (sr === undefined || !((sr.kind === "object" && !this.ctx.typing().isTuple(shape)) || sr.kind === "class")) throw new CompileError("E0504", `'Object.${name}' reads the fields of an object or a class instance, not '${this.ctx.typing().show(t)}'`, o.start, o.end);
    let all: Field[] = [];
    if (sr.kind === "class") all = this.ctx.typing().allFields(shape as ClassType);
    else if (sr.kind === "object") for (const f of sr.fields) all.push({ ...f });
    let fields: Field[] = [];
    for (const f of all) if ((f.access ?? "public") === "public") fields.push({ ...f });
    if (name !== "keys" && fields.length === 0) throw new CompileError("E0504", `'${this.ctx.typing().show(t)}' has no fields, so 'Object.${name}' would give an array of nothing`, o.start, o.end);
    let widened: Type[] = [];
    for (const f of fields) widened.push(this.ctx.typing().widenLet(f.type));
    const held = this.ctx.tables().typing.unionType(widened);
    const element = name === "keys" ? "string" : name === "values" ? held : this.ctx.tables().typing.tupleType(["string", held]);
    return { fields, type: this.ctx.tables().typing.arrayType(element) };
  }

  // An HTML element's attributes once a spread is among them, as the JSX parser hands them over:
  // names and values in order, and spreads. Each name is one `__htmlAttr` call where it was first
  // written, with the value written last, as React's props object holds them; a value written over
  // is checked and never run.
  /** @throws {CompileError} */
  private htmlAttrs(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    let names: string[] = [];
    let values: Expr[] = [];
    let i: usize = 0;
    while (i < e.args.length) {
      const a: Ref<Expr> = e.args[i]!;
      if (a.kind === "spread") {
        const object: Ref<Expr> = a.value;
        for (const f of this.spreadFields(object)) {
          names.push(f.name);
          values.push({ id: nextId(this.ctx.tables().ids), kind: "member", object: this.spannedCopy(object), name: f.name, optional: false, start: a.start, end: a.end });
        }
        i += 1;
        continue;
      }
      names.push(a.kind === "string" ? a.value : "");
      values.push(cloneExpr(e.args[i + 1]!));
      i += 2;
    }
    let calls: Expr[] = [];
    for (let k: usize = 0; k < names.length; k++) {
      const last = names.lastIndexOf(names[k]!) as usize;
      if (last !== k) {
        const over = this.spannedCopy(values[k]!);
        this.value(over);
      }
      if (names.indexOf(names[k]!) as usize !== k) continue;
      const value: Ref<Expr> = values[last]!;
      const named: Expr = { id: nextId(this.ctx.tables().ids), kind: "string", value: names[k]!, start: value.start, end: value.end };
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "__htmlAttr", start: value.start, end: value.end };
      const call: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee, typeArgs: [], args: [named, cloneExpr(value)], optional: false, start: value.start, end: value.end };
      calls.push(call);
    }
    let out: Expr = calls.length === 0 ? { id: 0, kind: "string", value: "", start: e.start, end: e.end } : calls.pop()!;
    while (calls.length > 0) {
      const left: Expr = calls.pop()!;
      const right: Expr = out;
      out = { id: nextId(this.ctx.tables().ids), kind: "binary", op: "+", left, right, start: e.start, end: e.end };
    }
    const made = this.ctx.tables().rewrites.replace(e, out);
    return { type: this.value(made), what: "the element's attributes" };
  }
  // The public fields a spread on an HTML element writes as attributes, each a string, a number, a
  // boolean or null (an optional field holds null when it is left out).
  /** @throws {CompileError} */
  private spreadFields(this: Mut<this>, o: Ref<Expr>): Field[] {
    // The object is read once per field, so it has to be a place reading it again gives.
    const notPlace = "a spread on an HTML element reads a variable or a field; store this value in a 'const' first";
    if (!namedPlace(o)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const probe = this.spannedCopy(o);
    const read = this.read(probe);
    const t = this.ctx.tables().typing.unfolded(read);
    if (!this.rooted(probe)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const r = this.recOf(t);
    const shape: Type = r?.kind === "param" && r.bound !== undefined && this.kindOf(r.bound) === "object" ? r.bound : t;
    const sr = this.recOf(shape);
    if (sr === undefined || !((sr.kind === "object" && !this.ctx.typing().isTuple(shape)) || sr.kind === "class")) throw new CompileError("E0504", `a spread on an HTML element writes the fields of an object or a class instance as attributes, not '${this.ctx.typing().show(t)}'`, o.start, o.end);
    let all: Field[] = [];
    if (sr.kind === "class") all = this.ctx.typing().allFields(shape as ClassType);
    else if (sr.kind === "object") for (const f of sr.fields) all.push({ ...f });
    const allowed = this.ctx.tables().typing.unionType(["string", "i8", "i16", "i32", "i64", "isize", "u8", "u16", "u32", "u64", "usize", "f32", "f64", "boolean", "null"]);
    let fields: Field[] = [];
    for (const f of all) {
      if ((f.access ?? "public") !== "public") continue;
      if (!this.ctx.tables().typing.fits(f.type, allowed)) throw new CompileError("E0101", `the field '${f.name}' of '${this.ctx.typing().show(t)}' is a '${this.ctx.typing().show(f.type)}', which an HTML attribute can't be; an attribute is a string, a number, a boolean or null`, o.start, o.end);
      fields.push({ ...f });
    }
    return fields;
  }

  // `n` as the `i64` an array's length is made from, checked to be an i64 or a usize, and with
  // `panics` a negative one ending the program at n.
  private arrayLength(this: Mut<this>, n: Ref<Expr>, panics: boolean): Expr {
    const checked: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "fill length", start: n.start, end: n.end }, args: [cloneExpr(n)], typeArgs: [], optional: false, start: n.start, end: n.end };
    if (panics) this.ctx.tables().lengthChecks.addId(checked.id);
    return checked;
  }

  // A method calling a callback converts each value it passes to the parameter's type, so a
  // literal may widen, except a reference or, with `converted` false, an index, which it passes
  // as it is. The argument always comes, so the parameter can't be optional.
  /** @throws {CompileError} */
  private passedExactly(this: Mut<this>, name: string, given: Type, written: Type, p: Ref<Param> | undefined, at: Ref<Span>, converted = true) {
    const optional = p !== undefined && (p.optional || this.ctx.view().defaulted.has(p));
    if (optional && !this.ctx.tables().typing.sameLowered(given, written)) throw new CompileError("E0506", `'${name}' always passes its callback this argument, so the parameter can't be optional or have a default`, at.start, at.end);
    if (this.ctx.tables().typing.sameLowered(given, written) || (converted && !this.isRefType(given) && this.ctx.tables().typing.fits(given, written))) return;
    if (optional) throw new CompileError("E0506", `'${name}' always passes its callback this argument, so the parameter can't be optional or have a default`, at.start, at.end);
    // A declared function given by name takes its own value, which a lent element isn't.
    const named = p !== undefined ? this.ctx.view().namedParams.get(p) : undefined;
    if (named !== undefined && this.isRefType(given)) {
      const to = this.ctx.typing().rec(given).to;
      if (this.ctx.tables().typing.sameLowered(to, written)) {
        let passed: string[] = [];
        for (let i: usize = 0; i < named.names.length; i++) passed.push(named.clones[i] === true ? `${named.names[i]!}.clone()` : named.names[i]!);
        const arrow = `(${named.names.join(", ")}) => ${named.fn}(${passed.join(", ")})`;
        throw new CompileError("E0506", `'${name}' lends its callback ${article(this.ctx.typing().show(given))}, and '${named.fn}' takes its own '${this.ctx.typing().show(written)}'; write '${arrow}', or have '${named.fn}' take a '${this.ctx.typing().show(given)}'`, at.start, at.end);
      }
    }
    throw new CompileError("E0506", `'${name}' passes its callback ${article(this.ctx.typing().show(given))} here, not ${article(this.ctx.typing().show(written))}`, at.start, at.end);
  }

  // The element type of a spread, `...x`. An array spreads its elements, cloned unless it was made
  // for the spread; a string, a generator, a Map or a Set is first made into the array
  // `Array.from` would make of it.
  /** @throws {CompileError} */
  private spreadElements(this: Mut<this>, x: Ref<Extract<Expr, { kind: "spread" }>>): Type {
    return this.spreadFrom(x, x.value);
  }
  /** @throws {CompileError} */
  private spreadFrom(this: Mut<this>, x: Ref<Extract<Expr, { kind: "spread" }>>, source: Ref<Expr>): Type {
    const t = this.value(source);
    const held = this.heldBy(t)!;
    const at = { start: source.start, end: source.end };
    let from: Expr | undefined = undefined;
    if ((this.dictOf(held) !== undefined)) throw this.notIterable(at);
    const inner = this.embeddedIterated(source, held);
    if (inner !== undefined) {
      const replaced = this.ctx.tables().rewrites.replace(x, { ...x, value: inner });
      if (replaced.kind === "spread") return this.spreadElements(replaced);
    }
    if (this.ctx.typing().iterableElement(held) !== undefined) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: this.isRefType(t) ? "array from iterable ref" : "array from iterable", ...at };
      from = this.callOf(callee, [cloneExpr(source)], at);
    } else if (stringLike(this.ctx.tables().typing, held)) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "array chars", ...at };
      from = this.callOf(callee, [cloneExpr(source)], at);
    } else if (this.ctx.typing().yieldsOf(held) !== undefined) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "array collect", ...at };
      from = this.callOf(callee, [cloneExpr(source)], at);
    }
    // Asked twice, as the ids each asking makes are kept in step with the code before.
    else if (this.iteratorCall(source, held) !== undefined) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "array collect", ...at };
      const iterated = this.iteratorCall(source, held)!;
      from = this.callOf(callee, [iterated], at);
    } else if (this.kindOf(held) === "map") {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: this.ctx.typing().rec(held as MapType).set ? "values" : "entries", optional: false, ...at };
      from = this.callOf(callee, [], at);
    }
    else if (!this.isArray(held)) throw new CompileError("E0119", `'...' spreads an array, a string, a generator, a Map, a Set or an iterable class, not '${this.ctx.typing().show(t)}'`, source.start, source.end);
    if (from !== undefined) {
      this.ctx.exprsState.once.add(source.id);
      const replaced = this.ctx.tables().rewrites.replace(x, { ...x, value: from });
      if (replaced.kind === "spread") {
        const array = this.value(replaced.value);
        return this.spreadTyped(replaced, array);
      }
    }
    return this.spreadTyped(x, t);
  }
  // The element type of a spread of an array, or of a reference to one, of type `array`.
  /** @throws {CompileError} */
  private spreadTyped(this: Mut<this>, x: Ref<Extract<Expr, { kind: "spread" }>>, array: Type): Type {
    const held = this.isRefType(array) ? this.ctx.typing().rec(array).to : array;
    const lowered = this.ctx.tables().typing.lowerKeepingBrands(held) as ArrayType;
    if (this.isRefType(array)) this.ctx.coercions().set(x.value, lowered);
    const element = this.ctx.typing().rec(lowered).element;
    this.clonable(element, { start: x.start, end: x.end }, "a spread");
    // Codegen converts each element from this type.
    this.ctx.types().set(x, element);
    return element;
  }
  // A call of `callee`, made after it so their ids come in that order.
  private callOf(this: Mut<this>, callee: Expr, args: Expr[], at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee, args, typeArgs: [], optional: false, start: at.start, end: at.end };
  }

  // A call's arguments after the fixed parameters fill its rest parameter, as one array literal,
  // where a spread argument spreads as in any literal. Packed once, as a generic body is
  // checked again for each instance.
  /** @throws {CompileError} */
  private packRest(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>, list: Ref<Expr[]>, params: Ref<Param[]>): Expr | undefined {
    if (this.ctx.view().packed.has(e)) return undefined;
    const fixed: usize = params.length - 1;
    this.refuseSpread(list.slice(0, fixed as i64));
    if (list.length < fixed) return undefined;
    let args: Expr[] = [];
    let rest: Elements = [];
    for (let i: usize = 0; i < list.length; i++) {
      if (i < fixed) args.push(cloneExpr(list[i]!));
      else rest.push(cloneExpr(list[i]!));
    }
    const at = fixed < list.length ? { start: list[fixed]!.start, end: list[list.length - 1]!.end } : { start: e.end - 1, end: e.end - 1 };
    args.push({ id: nextId(this.ctx.tables().ids), kind: "array", elements: rest, ...at });
    const made = e.kind === "call" ? this.ctx.tables().rewrites.replace(e, { ...callNode(e), args }) : this.ctx.tables().rewrites.replace(e, { ...newNode(e), args });
    this.ctx.tables().packed.addId(made.id);
    return made;
  }

  // `f(...t)` over a tuple named by a variable passes its elements, as `f(t[0], t[1])` would,
  // a rest tuple's array spreading after them. Each element reads the variable again, so a
  // tuple made for the call has to be named first.
  /** @throws {CompileError} */
  private spreadTuples(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>): Expr | undefined {
    if (e.kind === "call") return this.spreadTuplesIn(e, e.args);
    if (e.args === undefined) return undefined;
    return this.spreadTuplesIn(e, e.args);
  }
  /** @throws {CompileError} */
  private spreadTuplesIn(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>, args: Ref<Expr[]>): Expr | undefined {
    let tuples: (ObjectType | undefined)[] = [];
    let any = false;
    for (const a of args) {
      const t = a.kind === "spread" ? this.spreadTuple(a.value) : undefined;
      if (t !== undefined) any = true;
      tuples.push(t);
    }
    if (!any) return undefined;
    let parts: Expr[] = [];
    for (let i: usize = 0; i < args.length; i++) this.spreadParts(args[i]!, tuples[i], parts);
    return this.ctx.tables().rewrites.replace({ id: e.id }, withArgs(e, parts));
  }

  // An argument as `spreadTuples` passes it: itself, or a tuple's elements read from its variable.
  private spreadParts(this: Mut<this>, a: Ref<Expr>, t: ObjectType | undefined, parts: Mut<Expr[]>): void {
    if (t === undefined || a.kind !== "spread") {
      parts.push(cloneExpr(a));
      return;
    }
    const now = this.ctx.tables().rewrites.rewritten(a.value);
    const source = now !== undefined ? now : cloneExpr(a.value);
    const at = { start: a.start, end: a.end };
    const count = this.ctx.typing().elementsOf(t).length;
    for (let n: usize = 0; n < count; n++) parts.push(this.tupleElement(source, `${n}`, at));
    if (this.ctx.typing().rec(t).rest !== undefined) {
      const id = nextId(this.ctx.tables().ids);
      parts.push({ id, kind: "spread", value: this.tupleElement(source, "...", at), start: at.start, end: at.end });
    }
  }
  private tupleElement(this: Mut<this>, source: Ref<Expr>, name: string, at: Ref<Span>): Expr {
    const id = nextId(this.ctx.tables().ids);
    const object = withIdExpr(cloneExpr(source), nextId(this.ctx.tables().ids), 0);
    return { id, kind: "member", object, name, optional: false, start: at.start, end: at.end };
  }

  // The tuple a spread argument's variable holds, if it holds one.
  /** @throws {CompileError} */
  private spreadTuple(this: Mut<this>, given: Ref<Expr>): ObjectType | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.spreadTupleNow(now) : this.spreadTupleNow(given);
  }
  /** @throws {CompileError} */
  private spreadTupleNow(this: Mut<this>, source: Ref<Expr>): ObjectType | undefined {
    if (source.kind !== "ident") return undefined;
    const t = this.value(source);
    this.ctx.exprsState.once.add(source.id);
    const held = this.heldBy(t)!;
    return this.ctx.typing().isTuple(held) && this.ctx.typing().rec(held as ObjectType).match !== true ? (held as ObjectType) : undefined;
  }

  // A spread argument fills only a rest parameter, since an array's length isn't known while compiling.
  /** @throws {CompileError} */
  private refuseSpread(this: Mut<this>, list: Ref<Expr[]>) {
    const spread = list.find((a) => a.kind === "spread");
    if (spread?.kind !== "spread") return;
    // A tuple reached any other way than by a variable would be read again for each element.
    const t = this.value(spread.value);
    const held = this.heldBy(t)!;
    if (this.ctx.typing().isTuple(held)) throw new CompileError("E0408", "a tuple spreads into parameters from a variable, since each element reads it again; name it first, as in 'const t = pair(); f(...t)'", spread.start, spread.end);
    throw new CompileError("E0408", "a spread argument fills only a rest parameter, as in 'function f(...xs: T[])', since an array's length isn't known while compiling; a tuple spreads into parameters from a variable, as in 'const t = pair(); f(...t)'", spread.start, spread.end);
  }

  // A closure that moves a capture out of itself can run only once, which a method calling it
  // again and again can't allow.
  /** @throws {CompileError} */
  private runsOften(this: Mut<this>, c: ClosureType, name: string, calls: string, at: Ref<Span>) {
    const once = this.ctx.typing().rec(c).once;
    if (once !== undefined) throw new CompileError("E0210", `'${name}' calls ${calls}, but this closure moves '${once}' out, so it can run only once; clone it inside instead`, at.start, at.end);
  }

  // `includes` and `indexOf` compare elements by value, as `===` does; `join` writes each as
  // `String(x)` would; `slice` gives clones of a range, its positions as JavaScript reads them.
  /** @throws {CompileError} */
  private readingCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    if (name === "concat") {
      // Each array given is read, as this one is, and its elements cloned.
      for (const a of e.args) {
        this.expect(a, array);
        const t = this.value(a);
        const given = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
        // A literal, `[]` and `[2]` among them, takes the element type as an annotated one does.
        if (!(a.kind === "array" && this.literalArray(a, t, array)) && !this.ctx.tables().typing.fits(given, array)) throw new CompileError("E0504", `'concat' joins arrays of the same element type, '${this.ctx.typing().show(array)}', not '${this.ctx.typing().show(t)}'; to add single values, push them`, a.start, a.end);
        const lent = this.ctx.tables().typing.refType(array, false);
        this.ctx.coercions().set(a, lent);
      }
      return { type: array, what: "'concat'" };
    }
    if (name === "flat") {
      if (e.args.length > 0) throw new CompileError("E0504", "'flat' flattens one level so far, so it takes no depth", e.args[0]!.start, e.args[0]!.end);
      const arg4463_1 = this.ctx.typing().rec(array).element;
      const inner = this.ctx.tables().typing.lower(arg4463_1);
      if (typeof inner === "string" || this.ctx.typing().kindOf(inner) !== "array") throw new CompileError("E0504", `'flat' flattens an array of arrays, not '${this.ctx.typing().show(array)}'`, callee.start, callee.end);
      return { type: inner, what: "'flat'" };
    }
    const finds = name === "includes" || name === "indexOf" || name === "lastIndexOf";
    const most: usize = name === "join" && !finds ? 1 : 2;
    const takes = finds ? "a value to look for and an optional position to start from" : name === "join" ? "an optional separator" : "an optional start and end";
    const least: usize = finds ? 1 : 0;
    if (e.args.length < least || e.args.length > most) throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    const element = this.ctx.typing().rec(array).element;
    if (name === "join") {
      const lowered = this.ctx.tables().typing.lower(element);
      if (!this.joinable(lowered)) {
        throw new CompileError("E0504", `'join' writes each element as 'String(x)' does, which works for numbers, booleans and strings, not '${this.ctx.typing().show(element)}'`, callee.start, callee.end);
      }
      if (e.args.length > 0) this.argument(e.args[0]!, "string");
      return { type: "string", what: "'join'" };
    }
    if (name === "slice") {
      for (const a of e.args) this.argument(a, "i64");
      return { type: array, what: "'slice'" };
    }
    const sought: Ref<Expr> = e.args[0]!;
    this.expect(sought, element);
    const t = this.value(sought);
    if (objectsMeet(this.ctx.tables().typing, element, t)) throw new CompileError("E0112", `'${name}' compares elements by value, which objects and instances can't do until they derive 'Eq'; use 'some' with a callback comparing a field`, callee.start, callee.end);
    // A value that fits the element type, a literal of a sized number too, is one.
    if (this.ctx.tables().typing.fits(t, element) || (isNumeric(this.ctx.typing().widenLet(t)) && isNumeric(element) && isFloat(this.ctx.typing().widenLet(t)) === isFloat(element))) {
      if (e.args.length > 1) this.argument(e.args[1]!, "i64");
      this.coerceAs(sought, t, element, "argument of type ", " is not assignable to parameter of type ", "");
      const gives: Type = name === "includes" ? "boolean" : "i64";
      return { type: gives, what: `'${name}'` };
    }
    if (objectsMeet(this.ctx.tables().typing, element, t)) throw new CompileError("E0112", `'${name}' compares elements by value, which objects and instances can't do until they derive 'Eq'; use 'some' with a callback comparing a field`, callee.start, callee.end);
    if (!comparable(this.ctx.tables().typing, element, t)) throw new CompileError("E0112", `'${name}' can never find a '${this.ctx.typing().show(this.ctx.typing().widenLet(t))}' among elements of type '${this.ctx.typing().show(element)}'`, sought.start, sought.end);
    if (e.args.length > 1) this.argument(e.args[1]!, "i64");
    const gives: Type = name === "includes" ? "boolean" : "i64";
    return { type: gives, what: `'${name}'` };
  }
  // An argument checked as a `want`, converted to it where it fits.
  /** @throws {CompileError} */
  private argument(this: Mut<this>, a: Ref<Expr>, want: Type): void {
    this.expect(a, want);
    const t = this.value(a);
    this.coerceAs(a, t, want, "argument of type ", " is not assignable to parameter of type ", "");
  }
  // Literals, and unions of them, are written as their values.
  private joinable(t: Type): boolean {
    const r = this.recOf(t);
    if (isNumeric(t) || t === "boolean" || t === "string" || r?.kind === "literal") return true;
    if (r?.kind !== "union") return false;
    for (const m of r.members) if (!this.joinable(m)) return false;
    return true;
  }

  // A raw pointer's methods, all inside `unsafe`: reading and writing what it points at, which
  // must be a plain value a raw write can't leave dangling, volatile for a device's registers,
  // moving along by elements, and telling whether it points anywhere.
  /** @throws {CompileError} */
  private pointerCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, p: PointerType): { type: Type; what: string } {
    const reads = callee.name === "read" || callee.name === "readVolatile";
    const writes = callee.name === "write" || callee.name === "writeVolatile";
    const count: usize | undefined = reads || callee.name === "isNull" ? 0 : writes || callee.name === "offset" ? 1 : undefined;
    if (count === undefined) throw new CompileError("E1006", `raw pointers have no method '${callee.name}'; they have 'read', 'write', 'readVolatile', 'writeVolatile', 'offset' and 'isNull'`, callee.start, callee.end);
    this.needsUnsafe(`'${callee.name}' on a raw pointer`, { start: callee.start, end: callee.end });
    if (this.linked(callee)) throw unsupported("optional chains calling raw pointer methods", callee);
    const held = this.ctx.held().types.get(callee.object)!;
    if (this.isRefType(held)) this.ctx.coercions().set(callee.object, p);
    if (e.args.length !== count) throw new CompileError("E0504", `'${callee.name}' takes ${count === 1 ? "1 argument" : "no arguments"}`, e.start, e.end);
    const { to } = this.ctx.typing().rec(p);
    const plain = isNumeric(to) || to === "boolean" || this.kindOf(to) === "pointer";
    if ((reads || writes) && !plain) throw unsupported(`raw reads and writes of '${this.ctx.typing().show(to)}'`, callee);
    if (reads) return { type: to, what: `'${callee.name}'` };
    if (callee.name === "isNull") return { type: "boolean", what: "'isNull'" };
    const want = writes ? to : "i64";
    if (writes && !this.ctx.typing().rec(p).mutable) throw new CompileError("E1006", `'${callee.name}' needs a 'MutPtr'; a 'Ptr' only reads what it points at`, callee.start, callee.end);
    this.expect(e.args[0]!, want);
    const t = this.value(e.args[0]!);
    this.coerceAs(e.args[0]!, t, want, "argument of type ", " is not assignable to parameter of type ", "");
    return { type: writes ? "void" : p, what: `'${callee.name}'` };
  }

  // `new Atomic(v)`, `new Lock(v)`, `new Cell(v)`: one holding v, of its type argument, the type
  // expected of it, or else v's own type.
  /** @throws {CompileError} */
  private interiorNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, which: InteriorRecord["which"], list: Ref<Expr[]>): Type {
    if (list.length !== 1 || e.typeArgs.length > 1) throw new CompileError("E0504", `'${which}' takes the value it starts with, as in 'new ${which}(0)'`, e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = this.recOf(expected);
    const offered = r?.kind === "interior" && r.which === which ? r.of : undefined;
    const given = this.heldGiven(e, offered);
    if (given !== undefined) this.expect(list[0]!, given);
    const t = this.value(list[0]!);
    const of = given !== undefined ? given : this.heldWidened(t);
    this.coerceAs(list[0]!, t, of, "argument of type ", " is not assignable to parameter of type ", "");
    return interior(this.ctx.tables().typing, which, of, e);
  }
  // What a `new` of a holder holds: its type argument, or else what was expected of it.
  /** @throws {CompileError} */
  private heldGiven(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, offered: Type | undefined): Type | undefined {
    if (e.typeArgs.length === 0) return offered;
    const written = this.ctx.resolveType(e.typeArgs[0]!);
    return this.ctx.tables().typing.heldArgument(written);
  }
  // What a holder made from a value of type t holds.
  private heldWidened(this: Mut<this>, t: Type): Type {
    const wide = this.ctx.typing().widenLet(t);
    return this.ctx.tables().typing.heldArgument(wide);
  }

  // `new Rc(v)`: v moved into a new block with one count. `new Weak<T>()` reaches no value, so it
  // never upgrades, for a back-reference made before what it points to.
  /** @throws {CompileError} */
  private countedNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, which: "Rc" | "Weak", list: Ref<Expr[]>): Type {
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = this.recOf(expected);
    const offered = r?.kind === "shared" && r.which === which ? r.of : undefined;
    const given = this.heldGiven(e, offered);
    if (which === "Weak") {
      if (list.length !== 0 || e.typeArgs.length > 1 || given === undefined) throw new CompileError("E0504", "'new Weak<T>()' takes no value and reaches none; make a Weak that reaches one with 'rc.downgrade()'", e.start, e.end);
      return counted(this.ctx.tables().typing, given, which, e);
    }
    if (list.length !== 1 || e.typeArgs.length > 1) throw new CompileError("E0504", "'Rc' takes the value it starts with, as in 'new Rc(node)'", e.start, e.end);
    if (given !== undefined) this.expect(list[0]!, given);
    const t = this.value(list[0]!);
    const of = given !== undefined ? given : this.heldWidened(t);
    this.coerceAs(list[0]!, t, of, "argument of type ", " is not assignable to parameter of type ", "");
    return counted(this.ctx.tables().typing, of, which, e);
  }

  // An Atomic's methods, JavaScript's `Atomics` on one value: each changes it in one step, seen
  // the same by every thread, and gives what it held before, except `store`.
  /** @throws {CompileError} */
  private interiorCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType): { type: Type; what: string } {
    this.where(callee, t);
    if (this.ctx.typing().rec(t).which === "Cell") return this.cellCall(e, callee, t);
    if (this.ctx.typing().rec(t).which === "Lock" || this.ctx.typing().rec(t).which === "RwLock") return this.lockCall(e, callee, t);
    if (this.ctx.typing().rec(t).which !== "Atomic") throw new CompileError("E0502", `'${this.ctx.typing().rec(t).which}' has no method '${callee.name}'`, callee.start, callee.end);
    const takes: usize | undefined = callee.name === "load" ? 0 : callee.name === "compareExchange" ? 2 : ATOMIC_UPDATES.has(callee.name) || callee.name === "store" || callee.name === "exchange" ? 1 : undefined;
    if (takes === undefined) throw new CompileError("E0502", `'Atomic' has no method '${callee.name}'; it has 'load', 'store', 'add', 'sub', 'max', 'min', 'and', 'or', 'xor', 'exchange' and 'compareExchange'`, callee.start, callee.end);
    if (this.linked(callee)) throw unsupported("optional chains calling 'Atomic' methods", callee);
    if (e.args.length !== takes) throw new CompileError("E0504", `'${callee.name}' takes ${takes === 1 ? "1 argument" : `${takes} arguments`}`, e.start, e.end);
    const arg4607_1 = this.ctx.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(arg4607_1);
    // 'and', 'or' and 'xor' are bitwise on an integer and logical on a boolean, as Rust's
    // fetch_and, fetch_or and fetch_xor are on AtomicBool.
    const bitwise = callee.name === "and" || callee.name === "or" || callee.name === "xor";
    if (ATOMIC_UPDATES.has(callee.name) && !isInteger(of) && !(bitwise && of === "boolean")) throw new CompileError("E0504", `'${callee.name}' needs an integer ${bitwise ? "or boolean " : ""}'Atomic', not '${this.ctx.typing().show(t)}'`, callee.start, callee.end);
    for (const a of e.args) {
      this.expect(a, of);
      const given = this.value(a);
      this.coerceAs(a, given, of, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: callee.name === "store" ? "void" : of, what: `'${callee.name}'` };
  }

  // An Atomic's, Cell's or Lock's method changes it where it lives, so it is called on a place,
  // a reference, or a value just made; anything else would change a copy.
  /** @throws {CompileError} */
  private where(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType) {
    if (this.changesInPlace(callee.object)) return;
    const hint = this.bare(callee.object).kind === "nonNull" ? "; narrow the Option with a check like 'if (x !== null)' instead of '!'" : "; narrow a union to one member first";
    throw new CompileError("E0212", `'${callee.name}' works on the '${this.ctx.typing().rec(t).which}' where it lives, so call it on a variable or a field${hint}`, callee.start, callee.end);
  }
  private changesInPlace(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.changesInPlaceNow(now) : this.changesInPlaceNow(given);
  }
  private changesInPlaceNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const type = this.ctx.held().types.get(e);
    if (this.kindOf(type) === "ref") return true;
    if (e.kind === "ident" || e.kind === "this" || e.kind === "call" || e.kind === "new") return true;
    if (e.kind === "member") {
      // A field shared by a union's members is read from a copy of the union.
      const arg4617_1 = this.ctx.held().types.get(e.object);
      const holder = this.recOf(arg4617_1);
      const held = holder?.kind === "ref" ? this.recOf(holder.to) : holder;
      const inside = held?.kind === "object" || held?.kind === "class" || held?.kind === "shared";
      return inside && !this.ctx.held().calls.has(e) && !this.ctx.copiesOut().has(e) && this.changesInPlace(e.object);
    }
    return e.kind === "index" && this.element(e) && this.changesInPlace(e.object);
  }

  // A Cell's methods, Rust's: `get` copies out what it holds, `set` puts a value in, dropping
  // the old one, and `replace` puts one in and gives the old one back.
  /** @throws {CompileError} */
  private cellCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType): { type: Type; what: string } {
    const takes: usize | undefined = callee.name === "get" ? 0 : callee.name === "set" || callee.name === "replace" || callee.name === "update" || callee.name === "swap" ? 1 : undefined;
    if (takes === undefined) throw new CompileError("E0502", `'Cell' has no method '${callee.name}'; it has 'get', 'set', 'replace', 'update' and 'swap'`, callee.start, callee.end);
    if (this.linked(callee)) throw unsupported("optional chains calling 'Cell' methods", callee);
    if (e.args.length !== takes) throw new CompileError("E0504", `'${callee.name}' takes ${takes === 1 ? "1 argument" : "no arguments"}`, e.start, e.end);
    const arg4652_1 = this.ctx.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(arg4652_1);
    if (callee.name === "get" && !this.ctx.typing().isCopy(of)) throw new CompileError("E0504", `'get' copies what a Cell holds, which a '${this.ctx.typing().show(of)}' can't be; use 'replace' to take it out and put another in`, callee.start, callee.end);
    if (callee.name === "update") return this.cellUpdate(e, callee, of);
    // `swap(other)` exchanges what two Cells of one type hold, both only lent, so a Cell swapped
    // with itself is left as it was.
    if (callee.name === "swap") {
      const lent = this.ctx.tables().typing.refType(t, false);
      const given = this.value(e.args[0]!);
      const message = `'swap' takes another '${this.ctx.typing().show(t)}' to exchange values with, not '${this.ctx.typing().show(given)}'`;
      this.coerce(e.args[0]!, given, lent, message);
      return { type: "void", what: "'swap'" };
    }
    for (const a of e.args) {
      this.expect(a, of);
      const given = this.value(a);
      this.coerceAs(a, given, of, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: callee.name === "set" ? "void" : of, what: `'${callee.name}'` };
  }

  // `cell.update(f)`, for a Cell of a Copy type: written as `cell.set(__cellUpdate(cell.get(), f))`,
  // so f is checked as a callback taking and giving what the Cell holds. The receiver is read
  // twice, as a place.
  /** @throws {CompileError} */
  private cellUpdate(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, of: Type): { type: Type; what: string } {
    if (!this.ctx.typing().isCopy(of)) throw new CompileError("E0504", `'update' passes its callback a copy of what the Cell holds, which a '${this.ctx.typing().show(of)}' can't be; use 'replace' to take it out and put another in`, callee.start, callee.end);
    const at = { start: e.start, end: e.end };
    const read: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(callee.object), name: "get", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
    const updated = this.typedCall("cell update", [read, cloneExpr(e.args[0]!)], at);
    const set: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(callee.object), name: "set", optional: false, ...at }, args: [updated], typeArgs: [], optional: false, ...at };
    const made = this.become(e, set);
    return this.callMade(made);
  }

  // `new Semaphore(n)` with n slots, and `new Channel<T>(capacity)`, of its type argument or the
  // type expected of it.
  /** @throws {CompileError} */
  private blockNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, which: "Semaphore" | "Channel", list: Ref<Expr[]>): Type {
    const what = which === "Semaphore" ? "the number of slots it hands out, as in 'new Semaphore(4)'" : "how many values it holds before 'send' waits, as in 'new Channel<string>(8)'";
    if (list.length !== 1 || e.typeArgs.length > (which === "Channel" ? 1 : 0)) throw new CompileError("E0504", `'${which}' takes ${what}`, e.start, e.end);
    this.expect(list[0]!, "i64");
    const t = this.value(list[0]!);
    this.coerceAs(list[0]!, t, "i64", "argument of type ", " is not assignable to parameter of type ", "");
    if (which === "Semaphore") return this.ctx.tables().typing.blockType("Semaphore");
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = this.recOf(expected);
    const offered = r?.kind === "block" && r.which === "Channel" ? r.of : undefined;
    const of = e.typeArgs.length > 0 ? this.ctx.resolveType(e.typeArgs[0]!) : offered;
    if (of === undefined) throw new CompileError("E0104", "'Channel' needs the type it carries, as in 'new Channel<string>(8)'", e.start, e.end);
    return channel(this.ctx.tables().typing, of, e);
  }

  // Whether a place is read through a Dyn, or a runtime-computed property, anywhere along its
  // path: such a read gives a copy, which a change would be lost in.
  private readCopy(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.readCopyNow(now) : this.readCopyNow(given);
  }
  private readCopyNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (this.ctx.view().computed.has(e)) return true;
    if (e.kind === "member" || e.kind === "index") return this.readCopyNow(e.object);
    if (e.kind === "nonNull") return this.readCopyNow(e.expr);
    return false;
  }

  // A Map's and a Set's methods. Those changing it need it in a place that may change, or a
  // `Mut` borrow of it, which `set` and `add` give for chaining. What they give out are clones.
  /** @throws {CompileError} */
  private mapCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: MapType): { type: Type; what: string } {
    const name = callee.name;
    const isSet = this.ctx.typing().rec(t).set;
    const kind = isSet ? "Set" : "Map";
    if (isSet ? !SET_METHODS.has(name) : !MAP_METHODS.has(name)) throw new CompileError("E0502", `'${kind}' has no method '${name}' yet${didYouMean(name, isSet ? [...SET_METHODS] : [...MAP_METHODS])}`, callee.start, callee.end);
    if (this.linked(callee)) throw unsupported(`optional chains calling '${kind}' methods`, callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    const count = MAP_ARGUMENTS[name]!;
    if (e.args.length !== count) throw new CompileError("E0504", `'${name}' takes ${count === 0 ? "no arguments" : count === 1 ? "1 argument" : `${count} arguments`}`, e.start, e.end);
    const held = this.ctx.held().types.get(callee.object)!;
    if (this.isRefType(held)) this.ctx.coercions().set(callee.object, t);
    if (MAP_CHANGES.has(name)) {
      if (this.readCopy(callee.object)) throw new CompileError("E0211", `'${name}' changes its ${kind}, and this one is read through a Dyn, which gives a copy; change it through a method`, callee.start, callee.end);
      // A class extending Map or Set lends its collection where it is lent.
      const holder = callee.object.kind === "member" && callee.object.name === EMBEDDED ? this.ctx.held().types.get(callee.object.object) : undefined;
      const lent = (this.isRefType(held) && this.ctx.typing().rec(held).mutable) || (holder !== undefined && this.isRefType(holder) && this.ctx.typing().rec(holder).mutable);
      if (!this.place(callee.object) && !lent) throw new CompileError("E0212", `'${name}' changes its ${kind}, so call it on a variable or a field`, callee.start, callee.end);
      if (!lent) this.changeable(callee.object, name === "clear" ? "clear" : name === "delete" ? "delete from" : name === "update" ? "update" : "add to");
    }
    if (count > 0 && name !== "forEach") {
      const key = this.ctx.typing().rec(t).key;
      this.argumentTo(e.args[0]!, key);
    }
    switch (name) {
      case "set":
      case "add":
        if (name === "set") {
          const value = this.ctx.typing().rec(t).value;
          this.argumentTo(e.args[1]!, value);
        }
        this.borrowsAt(e, [cloneExpr(callee.object)]);
        return { type: this.ctx.tables().typing.refType(t, true), what: `'${name}'` };
      case "get":
        const arg4710_1 = this.ctx.typing().rec(t).value;
        this.clonable(arg4710_1, callee, undefined, true);
        return { type: this.ctx.tables().typing.unionType([this.ctx.typing().rec(t).value, "null"]), what: "'get'" };
      case "has":
      case "delete":
        return { type: "boolean", what: `'${name}'` };
      case "clear":
        return { type: "void", what: "'clear'" };
      case "keys":
        return { type: this.ctx.tables().typing.arrayType(this.ctx.typing().rec(t).key), what: "'keys'" };
      case "values":
        if (this.ctx.typing().rec(t).set) return { type: this.ctx.tables().typing.arrayType(this.ctx.typing().rec(t).key), what: "'values'" };
        this.clonable(this.ctx.typing().rec(t).value, callee, undefined, true);
        return { type: this.ctx.tables().typing.arrayType(this.ctx.typing().rec(t).value), what: "'values'" };
      case "entries":
        this.clonable(this.ctx.typing().rec(t).value, callee, undefined, true);
        const key = this.ctx.typing().rec(t).key;
        const value = this.ctx.typing().rec(t).value;
        const pair = this.ctx.tables().typing.tupleType(this.ctx.typing().rec(t).set ? [key, key] : [key, value]);
        return { type: this.ctx.tables().typing.arrayType(pair), what: "'entries'" };
    }
    // `update(k, f)` and `forEach(f)` call an arrow written in place: `update`'s gets the value
    // to change, once, and `forEach`'s each value and its key in turn, borrowed or copied.
    const callback: Ref<Expr> = e.args[name === "update" ? 1 : 0]!;
    this.namedFunction(callback);
    if (callback.kind !== "arrow") throw new CompileError("E0506", `'${name}' takes an arrow function written in place, or a function by name`, callback.start, callback.end);
    // A Set's forEach passes each member twice, as JavaScript's does.
    const key = this.ctx.typing().rec(t).key;
    const entry = this.ctx.typing().rec(t).value;
    const set = this.ctx.typing().rec(t).set;
    let params: Type[] = [];
    if (name === "update") params.push(this.ctx.tables().typing.refType(entry, true));
    else {
      params.push(lentType(this.ctx.tables().typing, set ? key : entry));
      params.push(lentType(this.ctx.tables().typing, key));
    }
    const passes = name === "update" ? "the value to change" : set ? "each member" : "each value and its key";
    let names: string[] = [];
    for (let i: usize = 0; i < params.length; i++) names.push(i === 0 ? "value" : "key");
    const signature = this.ctx.tables().typing.functionType(names, [...params], "void");
    this.ctx.tables().typing.openThrows.add(signature);
    this.expect(callback, signature);
    const called = this.value(callback);
    const c = this.recOf(called);
    if (c?.kind !== "closure" || c.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${passes}${name === "forEach" ? "; JavaScript's last argument, the collection, isn't passed, since it is already borrowed" : ""}`, callback.start, callback.end);
    }
    if (name === "forEach") this.runsOften(called as ClosureType, name, "its callback once per entry", callback);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < callback.params.length) this.passedExactly(name, params[i]!, c.params[i]!, callback.params[i]!, { start: callback.params[i]!.start, end: callback.params[i]!.end });
      else this.passedExactly(name, params[i]!, c.params[i]!, undefined, { start: callback.start, end: callback.end });
    }
    if (this.holdsFuture(c.returns)) throw new CompileError("E0801", `'${name}' with a callback giving a Promise isn't supported yet`, callback.start, callback.end);
    if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
    const type: Type = name === "update" ? "boolean" : "void";
    return { type, what: `'${name}'` };
  }

  // `new Map<K, V>()` and `new Set<T>()`, their types written or taken from where they're expected.
  /** @throws {CompileError} */
  private mapNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, set: boolean, list: Ref<Expr[]>): Type {
    const name = set ? "Set" : "Map";
    const shape = set ? "an array of members, as in 'new Set([\"a\", \"b\"])'" : "an array of key and value pairs, as in 'new Map([[\"a\", 1]])'";
    if (list.length > 1) throw new CompileError("E0504", `'new ${name}' takes ${shape}, or nothing`, e.start, e.end);
    if (e.typeArgs.length > 0 && e.typeArgs.length !== (set ? 1 : 2)) throw new CompileError("E0116", set ? "'Set' takes the type of its members, like 'new Set<string>()'" : "'Map' takes its key and value types, like 'new Map<string, i64>()'", e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    let made: MapType | undefined = undefined;
    if (e.typeArgs.length > 0) {
      const key = this.ctx.resolveType(e.typeArgs[0]!);
      const value: Type = set ? "void" : this.ctx.resolveType(e.typeArgs[1]!);
      made = collection(this.ctx.tables().typing, key, value, set, e);
    } else if (this.kindOf(expected) === "map" && this.ctx.typing().rec(expected as MapType).set === set) made = expected as MapType;
    // The entries or members are moved in from an array, which gives the types when nothing else does.
    const entries = made !== undefined ? this.entriesOf(made, set) : undefined;
    if (list.length > 0) return this.mapNewFrom(e, set, list[0]!, made, entries);
    if (made !== undefined) return made;
    throw new CompileError("E0104", set ? "'new Set()' needs the type of its members, as in 'new Set<string>()'" : "'new Map()' needs its key and value types, as in 'new Map<string, i64>()'", e.start, e.end);
  }
  // `new Map(entries)` and `new Set(members)`, typed as written or expected when they were, or
  // else by the array's elements.
  /** @throws {CompileError} */
  private mapNewFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, set: boolean, from: Ref<Expr>, made: MapType | undefined, entries: Type | undefined): Type {
    const name = set ? "Set" : "Map";
    const shape = set ? "an array of members, as in 'new Set([\"a\", \"b\"])'" : "an array of key and value pairs, as in 'new Map([[\"a\", 1]])'";
    if (entries !== undefined) {
      const wanted = this.ctx.tables().typing.arrayType(entries);
      this.expect(from, wanted);
    } else if (!set && from.kind === "array") for (const x of from.elements) if (x !== undefined && x.kind === "array" && x.elements.length === 2) this.ctx.tables().pairs.addId(x.id);
    const t = this.value(from);
    if (made !== undefined && entries !== undefined) {
      const wants = this.ctx.tables().typing.arrayType(entries);
      const arg4800_1 = `'new ${name}' takes ${shape}, not '${this.ctx.typing().show(t)}'`;
      this.coerce(from, t, wants, arg4800_1);
      return made;
    }
    let element: Type | undefined = undefined;
    if (this.isArray(t)) {
      const inner = this.ctx.typing().rec(t).element;
      element = this.ctx.tables().typing.lower(inner);
    }
    let pair: Type[] | undefined = undefined;
    if (element !== undefined && this.ctx.typing().isTuple(element)) {
      const r = this.ctx.typing().rec(element as ObjectType);
      const two = r.fields.length === 2 && r.rest === undefined && r.required === undefined;
      if (two) pair = this.ctx.typing().elementsOf(element as ObjectType);
    }
    if (element === undefined || (!set && pair === undefined)) throw new CompileError("E0504", `'new ${name}' takes ${shape}, not '${this.ctx.typing().show(t)}'`, from.start, from.end);
    // Each closure is its own type, so which callable type the values share must be written.
    const v = set ? undefined : this.ctx.tables().typing.lower(pair![1]!);
    const fn = this.recOf(v);
    if (fn?.kind === "closure") throw new CompileError("E0104", `a 'Map' of functions needs its types written, as in 'new Map<${this.ctx.typing().show(this.ctx.typing().widenLet(pair![0]!))}, ${fn.name}>(...)'`, e.start, e.end);
    const key = this.ctx.typing().widenLet(set ? element : pair![0]!);
    const value: Type = set ? "void" : this.ctx.typing().widenLet(pair![1]!);
    const result = collection(this.ctx.tables().typing, key, value, set, e);
    const listed = this.entriesOf(result, set);
    const wants = this.ctx.tables().typing.arrayType(listed);
    this.coerceAs(from, t, wants, "argument of type ", " is not assignable to parameter of type ", "");
    return result;
  }
  // What a Map's entries are, or a Set's members, as an array gives them.
  private entriesOf(this: Mut<this>, t: MapType, set: boolean): Type {
    const key = this.ctx.typing().rec(t).key;
    if (set) return key;
    const value = this.ctx.typing().rec(t).value;
    return this.ctx.tables().typing.tupleType([key, value]);
  }

  // `handle.join()`: the task's handle, awaited as giving its value or throwing a TaskPanic.
  // `handle.abort()` drops the task where it waits, through a borrow of the handle.
  /** @throws {CompileError} */
  private handleCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: HandleType): { type: Type; what: string } {
    if (callee.name === "abort" && this.ctx.typing().rec(t).joined === undefined) {
      if (this.linked(callee)) throw unsupported("optional chains calling 'abort'", callee);
      if (e.args.length !== 0) throw new CompileError("E0305", "'abort' takes no arguments", e.start, e.end);
      const held = this.ctx.held().types.get(callee.object)!;
      this.loaded(callee.object, held);
      this.ctx.tables().abortCalls.addId(e.id);
      return { type: "void", what: "'abort'" };
    }
    if (callee.name !== "join") throw new CompileError("E0305", `'${this.ctx.typing().show(t)}' has no method '${callee.name}'; ${(this.ctx.typing().rec(t).joined !== undefined) ? "await it" : "it has 'join', 'abort' and 'isFinished', and awaiting it gives what the task gave"}`, callee.start, callee.end);
    if ((this.ctx.typing().rec(t).joined !== undefined)) throw new CompileError("E0305", "this is already the task's 'join()'; await it", callee.start, callee.end);
    if (this.linked(callee)) throw unsupported("optional chains calling 'join'", callee);
    if (e.args.length !== 0) throw new CompileError("E0305", "'join' takes no arguments", e.start, e.end);
    if (this.isRefType(this.ctx.held().types.get(callee.object)!)) throw new CompileError("E0305", "'join' takes the handle over, so it needs the handle itself, not a borrow of it", callee.object.start, callee.object.end);
    this.ctx.tables().joinCalls.addId(e.id);
    const panic = this.ctx.view().arenas.classOf(this.ctx.classes().get("TaskPanic")!).type;
    return { type: this.ctx.tables().typing.joinedType(t, panic), what: "'join'" };
  }

  // A Semaphore's `acquire()` and `available()`, and a Channel's `send(v)`, `receive()` and
  // `close()`. A Permit has no methods: dropping it gives its slot back.
  /** @throws {CompileError} */
  private blockCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): { type: Type; what: string } {
    const which = this.ctx.typing().rec(t).which;
    if (which === "JsValue") return this.jsMethodCall(e, callee, t);
    if (callee.name === "shutdown" && (which === "TcpStream" || which === "UnixStream")) return this.shutdownCall(e, callee);
    if ((callee.name === "localAddr" && (which === "TcpListener" || which === "TcpStream" || which === "UdpSocket")) || (callee.name === "peerAddr" && (which === "TcpStream" || which === "UdpSocket"))) return this.addressCall(e, callee);
    if (which === "UdpSocket") return this.udpCall(e, callee);
    if (which === "TcpStream" && TCP_OPTIONS.includes(callee.name)) return this.tcpOption(e, callee);
    if (which === "TaskGroup" && callee.name === "spawn") return this.groupSpawn(e, callee);
    if (which === "AbortSignal" && (callee.name === "addEventListener" || callee.name === ONABORT)) return this.abortListener(e, callee);
    // A wait may also take an AbortSignal, as its last argument.
    const sockets = callee.name === "accept" || callee.name === "read" || callee.name === "write";
    const waits = callee.name === "acquire" || callee.name === "acquireMany" || callee.name === "send" || callee.name === "receive" || sockets;
    const count = blockArity(which, callee.name, e.start >= STD_BASE);
    if (count === undefined) {
      const has = which === "Semaphore" ? "it has 'acquire', 'acquireMany', 'tryAcquire', 'addPermits' and 'available'" : which === "Channel" ? "it has 'send', 'receive', 'trySend', 'tryReceive', 'close' and 'clone'"
        : which === "AbortController" ? "it has 'abort' and 'signal'" : which === "AbortSignal" ? "it has 'throwIfAborted', 'addEventListener', 'aborted', 'reason' and 'onabort'" : which === "TaskGroup" ? "it has 'spawn' and 'signal'"
        : which === "TcpListener" ? "it has 'accept', 'localAddr' and 'port'" : which === "UnixListener" ? "it has 'accept', and dropping it stops listening but leaves its socket file" : which === "TcpStream" || which === "UnixStream" ? "it has 'read', 'write', 'shutdown', 'clone'" + (which === "TcpStream" ? ", 'localAddr', 'peerAddr', 'setNoDelay', 'setKeepAlive', 'setReadTimeout' and 'setWriteTimeout'" : "") + ", and dropping it closes it" : "dropping it gives its slot back";
      throw new CompileError("E0502", `'${this.ctx.typing().show(t)}' has no method '${callee.name}'; ${has}`, callee.start, callee.end);
    }
    if (this.linked(callee)) throw unsupported(`optional chains calling '${which}' methods`, callee);
    const signalled = waits && e.args.length === count + 1;
    // `abort(reason?)`: the reason is a string, and may be left out.
    if (which === "AbortController" && callee.name === "abort" && e.args.length > 0) {
      if (e.args.length > 1) throw new CompileError("E0504", "'abort' takes at most a reason, as in 'controller.abort(\"timed out\")'", e.start, e.end);
      this.reasonArgument(e.args[0]!, "'abort'");
      return { type: "void", what: "'abort'" };
    }
    if (e.args.length !== count && !signalled) throw new CompileError("E0504", `'${callee.name}' takes ${count === 1 ? "1 argument" : "no arguments"}${waits ? ", and may take an AbortSignal" : ""}`, e.start, e.end);
    if (signalled) this.signalArgument(e.args[e.args.length - 1]!, `'${callee.name}'`);
    // The std's own non-waiting send, which a promise's resolve and reject make.
    if (callee.name === "send" || callee.name === "trySend" || callee.name === "settle") {
      const held = this.ctx.typing().rec(t).of;
      const of = this.ctx.tables().typing.lowerKeepingBrands(held);
      this.expect(e.args[0]!, of);
      const given = this.value(e.args[0]!);
      this.coerceAs(e.args[0]!, given, of, "argument of type ", " is not assignable to parameter of type ", "");
    }
    if (callee.name === "available") return { type: "i64", what: "'available'" };
    // The tries never wait: 'tryAcquire' gives a Permit or null when no slot is free,
    // 'tryReceive' a value or null when none is waiting, and 'trySend' null once the value is in,
    // or the value back when the channel is full or closed, as Tokio's try_send gives it back.
    if (callee.name === "tryAcquire") {
      const permit = this.ctx.tables().typing.blockType("Permit");
      return { type: this.ctx.tables().typing.unionType([permit, "null"]), what: "'tryAcquire'" };
    }
    if (callee.name === "trySend" || callee.name === "tryReceive") {
      const of = this.ctx.tables().typing.lowerKeepingBrands(this.ctx.typing().rec(t).of);
      return { type: this.ctx.tables().typing.unionType([of, "null"]), what: `'${callee.name}'` };
    }
    // `acquireMany(slots)` waits for that many slots at once, under one Permit, and
    // `addPermits(slots)` adds slots.
    if (callee.name === "acquireMany" || callee.name === "addPermits") {
      this.expect(e.args[0]!, "i64");
      const given = this.value(e.args[0]!);
      const message = `'${callee.name}' takes a number of slots as an 'i64', not '${this.ctx.typing().show(given)}'`;
      this.coerce(e.args[0]!, given, "i64", message);
      if (callee.name === "addPermits") return { type: "void", what: "'addPermits'" };
    }
    // std's own TLS setup, `startTls(serverName, ca, alpn)` on a stream and `listenTls(cert, key)`
    // and `reloadTls(cert, key)` on a listener, giving why it failed, or an empty string;
    // `protocol()` gives what ALPN chose, and `tlsSession()` what the session agreed, as
    // `fsh_rt_tls_session` lays it out.
    if (callee.name === "protocol" || callee.name === "tlsSession") return { type: "string", what: `'${callee.name}'` };
    if (callee.name === "startTls" || callee.name === "listenTls" || callee.name === "reloadTls") {
      for (const arg of e.args) {
        this.expect(arg, "string");
        const given = this.value(arg);
        const arg4915_1 = `'${callee.name}' takes strings, not '${this.ctx.typing().show(given)}'`;
        this.coerce(arg, given, "string", arg4915_1);
      }
      return { type: "string", what: `'${callee.name}'` };
    }
    if (callee.name === "accept") {
      const gives: Type = which === "UnixListener" ? this.ctx.tables().typing.blockType("UnixStream") : "void";
      const error = this.socketError(signalled);
      return { type: this.ctx.tables().typing.leafFuture("accept", gives, error, signalled), what: "'accept'" };
    }
    // `read(max)` gives at most max bytes, and `write(bytes)` takes its bytes to send them all.
    if (callee.name === "read" || callee.name === "write") {
      const want = callee.name === "read" ? "i64" : this.ctx.tables().typing.arrayType("u8");
      this.expect(e.args[0]!, want);
      const given = this.value(e.args[0]!);
      const arg4934_1 = callee.name === "read" ? `'read' takes the most bytes to read as an 'i64', not '${this.ctx.typing().show(given)}'` : `'write' takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '${this.ctx.typing().show(given)}'`;
      this.coerce(e.args[0]!, given, want, arg4934_1);
      const error = this.socketError(signalled);
      return { type: this.ctx.tables().typing.leafFuture(callee.name === "read" ? "read" : "write", "void", error, signalled), what: `'${callee.name}'` };
    }
    if (callee.name === "abort") return { type: "void", what: "'abort'" };
    if (callee.name === "throwIfAborted") {
      const error = this.abortError();
      this.ctx.raise(e, error, "'throwIfAborted'");
      return { type: "void", what: "'throwIfAborted'" };
    }
    if (callee.name === "close" || callee.name === "settle") return { type: "void", what: `'${callee.name}'` };
    const waited: "acquire" | "send" | "receive" = callee.name === "acquire" || callee.name === "acquireMany" ? "acquire" : callee.name === "send" ? "send" : "receive";
    const held = this.ctx.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(held);
    const error = signalled ? this.abortError() : undefined;
    return { type: this.ctx.tables().typing.leafFuture(waited, of, error, signalled), what: `'${callee.name}'` };
  }

  // A stream's `shutdown(how?)`: its "write" half by default, as Node's end() half-closes, or its
  // "read" half or "both", the stream itself staying open, as Rust's TcpStream::shutdown does. A
  // literal names a half or is refused here; any other string is checked when it runs.
  /** @throws {CompileError} */
  private shutdownCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (this.linked(callee)) throw unsupported("optional chains calling 'shutdown'", callee);
    if (e.args.length > 1) throw new CompileError("E0504", "'shutdown' takes which half to close, \"read\", \"write\" or \"both\", or nothing for \"write\"", e.start, e.end);
    if (e.args.length === 1) {
      const arg: Ref<Expr> = e.args[0]!;
      if (arg.kind === "string" && arg.value !== "read" && arg.value !== "write" && arg.value !== "both") throw new CompileError("E0504", `'shutdown' closes "read", "write" or "both", not "${arg.value}"`, arg.start, arg.end);
      this.expect(arg, "string");
      const given = this.value(arg);
      const said = `'shutdown' takes "read", "write" or "both", not '${this.ctx.typing().show(given)}'`;
      this.coerce(arg, given, "string", said);
    }
    return { type: "void", what: "'shutdown'" };
  }

  // `localAddr()` on a listener, a stream or a UDP socket, and `peerAddr()` on a stream or a
  // connected UDP socket: the address as `{ host, port }`, or an IoError when the system has
  // none to give, as Rust's local_addr and peer_addr give an Err.
  /** @throws {CompileError} */
  private addressCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    if (this.linked(callee)) throw unsupported(`optional chains calling ${what}`, callee);
    if (e.args.length !== 0) throw new CompileError("E0504", `${what} takes no arguments`, e.start, e.end);
    const error = this.ioError();
    this.ctx.raise(e, error, what);
    return { type: this.ctx.tables().typing.address(), what };
  }

  // A UdpSocket's `sendTo(bytes, host, port)`, `receiveFrom()`, `connect(host, port)`, `send(bytes)`
  // and `receive()`. Each but connect, which never waits, may take an AbortSignal last.
  /** @throws {CompileError} */
  private udpCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (UDP_OPTIONS.includes(name)) return this.udpOption(e, callee);
    const count: usize | undefined = name === "sendTo" ? 3 : name === "connect" ? 2 : name === "send" ? 1 : name === "receiveFrom" || name === "receive" ? 0 : undefined;
    if (count === undefined) throw new CompileError("E0502", `'UdpSocket' has no method '${name}'; it has 'sendTo', 'receiveFrom', 'connect', 'send', 'receive', 'setBroadcast', 'setMulticastTtl', 'setMulticastLoop', 'joinMulticast', 'leaveMulticast', 'clone', 'localAddr', 'peerAddr' and 'port', and dropping it closes it`, callee.start, callee.end);
    if (this.linked(callee)) throw unsupported("optional chains calling 'UdpSocket' methods", callee);
    const signalled = name !== "connect" && e.args.length === count + 1;
    const usage = name === "sendTo" ? "the bytes, a host address and a port, like 'sendTo(bytes, \"127.0.0.1\", 8080)'" : name === "connect" ? "a host address and a port, like 'connect(\"127.0.0.1\", 8080)'" : name === "send" ? "the bytes to send" : "no arguments";
    if (e.args.length !== count && !signalled) throw new CompileError("E0504", `${what} takes ${usage}${name === "connect" ? "" : ", and may take an AbortSignal"}`, e.start, e.end);
    if (signalled) this.signalArgument(e.args[e.args.length - 1]!, what);
    const sends = name === "sendTo" || name === "send";
    if (sends) {
      const bytes = this.ctx.tables().typing.arrayType("u8");
      this.expect(e.args[0]!, bytes);
      const given = this.value(e.args[0]!);
      const arg4956_1 = `${what} takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '${this.ctx.typing().show(given)}'`;
      this.coerce(e.args[0]!, given, bytes, arg4956_1);
    }
    if (name === "sendTo" || name === "connect") {
      const at: usize = name === "sendTo" ? 1 : 0;
      this.expect(e.args[at]!, "string");
      const host = this.value(e.args[at]!);
      const arg4972_1 = `the host is a 'string' like "127.0.0.1", not '${this.ctx.typing().show(host)}'`;
      this.coerce(e.args[at]!, host, "string", arg4972_1);
      this.expect(e.args[at + 1]!, "i64");
      const port = this.value(e.args[at + 1]!);
      const arg4981_1 = `the port is an 'i64', not '${this.ctx.typing().show(port)}'`;
      this.coerce(e.args[at + 1]!, port, "i64", arg4981_1);
    }
    const method: "sendTo" | "udpConnect" | "receiveFrom" = sends ? "sendTo" : name === "connect" ? "udpConnect" : "receiveFrom";
    const gives = name === "receive" ? this.ctx.tables().typing.arrayType("u8") : "void";
    const error = this.socketError(signalled);
    return { type: this.ctx.tables().typing.leafFuture(method, gives, error, signalled), what };
  }

  // A UdpSocket's options, set at once, each throwing an IoError the system gives:
  // `setBroadcast(on)`, `setMulticastTtl(hops)`, `setMulticastLoop(on)`, and
  // `joinMulticast(group, iface?)` and `leaveMulticast(group, iface?)`.
  /** @throws {CompileError} */
  private udpOption(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (this.linked(callee)) throw unsupported("optional chains calling 'UdpSocket' methods", callee);
    const group = name === "joinMulticast" || name === "leaveMulticast";
    const want: Type = group ? "string" : name === "setMulticastTtl" ? "i64" : "boolean";
    const usage = group ? `a multicast group's address and may take the interface to use, like '${name}("239.1.2.3")'` : name === "setMulticastTtl" ? "a TTL from 0 to 255 as an 'i64'" : "a 'boolean'";
    if (group ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) throw new CompileError("E0504", `${what} takes ${usage}`, e.start, e.end);
    for (const arg of e.args) {
      this.expect(arg, want);
      const given = this.value(arg);
      const message = `${what} takes ${usage}, not '${this.ctx.typing().show(given)}'`;
      this.coerce(arg, given, want, message);
    }
    const error = this.ioError();
    this.ctx.raise(e, error, what);
    return { type: "void", what };
  }

  // A TcpStream's option, set at once, as Node's net.Socket takes them: `setNoDelay(on = true)`,
  // `setKeepAlive(on = false, initialDelay = 0)` with the delay in milliseconds, and
  // `setReadTimeout(ms)` and `setWriteTimeout(ms)`, 0 for none, after which a read or write waiting
  // that long fails with an IoError, as Rust's set_read_timeout makes it. A failure raises an IoError.
  /** @throws {CompileError} */
  private tcpOption(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (this.linked(callee)) throw unsupported("optional chains calling 'TcpStream' methods", callee);
    const timeout = name === "setReadTimeout" || name === "setWriteTimeout";
    const wants: Type[] = timeout ? ["i64"] : name === "setKeepAlive" ? ["boolean", "i64"] : ["boolean"];
    const usage = timeout ? "the milliseconds a wait may take as an 'i64', or 0 for no limit" : name === "setKeepAlive" ? "whether to send keepalive probes and may take the milliseconds before the first, like 'setKeepAlive(true, 60000)'" : "whether to send small writes at once, like 'setNoDelay(true)', or nothing for true";
    if (e.args.length > wants.length || (timeout && e.args.length === 0)) throw new CompileError("E0504", `${what} takes ${usage}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const arg: Ref<Expr> = e.args[i]!;
      const want = wants[i]!;
      this.expect(arg, want);
      const given = this.value(arg);
      const message = `${what} takes ${usage}, not '${this.ctx.typing().show(given)}'`;
      this.coerce(arg, given, want, message);
    }
    const error = this.ioError();
    this.ctx.raise(e, error, what);
    return { type: "void", what };
  }

  // `AbortSignal.timeout(ms)`: a new signal that aborts itself after ms milliseconds. And
  // `AbortSignal.any(signals)`: one that aborts with the first of them, each lent to it.
  /** @throws {CompileError} */
  private signalStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name === "any") return this.signalAny(e);
    // `AbortSignal.abort(reason?)`: a signal aborted already.
    if (callee.name === "abort") {
      if (e.args.length > 1) throw new CompileError("E0504", "'AbortSignal.abort' takes at most a reason, as in 'AbortSignal.abort(\"cancelled\")'", e.start, e.end);
      if (e.args.length > 0) this.reasonArgument(e.args[0]!, "'AbortSignal.abort'");
      return { type: this.ctx.tables().typing.blockType("AbortSignal"), what: "'AbortSignal.abort'" };
    }
    if (callee.name !== "timeout") throw new CompileError("E0502", `'AbortSignal' has no static method '${callee.name}'; it has 'timeout', 'any' and 'abort'`, callee.start, callee.end);
    // The std library's own code is compiled whatever main is; a sync main never reaches it.
    if (!this.ctx.st.runtime && e.start < STD_BASE) throw new CompileError("E0301", "'AbortSignal.timeout' needs the async runtime's timer, which runs when 'main' is an async function", e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", "'AbortSignal.timeout' takes how many milliseconds until it aborts, like 'AbortSignal.timeout(5000)'", e.start, e.end);
    this.expect(e.args[0]!, "i64");
    const t = this.value(e.args[0]!);
    const arg4962_1 = `'AbortSignal.timeout' takes milliseconds as an 'i64', not '${this.ctx.typing().show(t)}'`;
    this.coerce(e.args[0]!, t, "i64", arg4962_1);
    return { type: this.ctx.tables().typing.blockType("AbortSignal"), what: "'AbortSignal.timeout'" };
  }

  // `signal.addEventListener("abort", f)` and `signal.onabort = f`: f runs once as the signal
  // aborts, on whichever thread aborts it, so it owns everything it uses.
  /** @throws {CompileError} */
  private abortListener(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const handler = callee.name === ONABORT;
    const what = handler ? "'onabort'" : "'addEventListener'";
    if (this.linked(callee)) throw unsupported("optional chains calling 'AbortSignal' methods", callee);
    if (!handler) {
      const usage = "'addEventListener' takes \"abort\" and the function to run, as in 'signal.addEventListener(\"abort\", () => cleanup())'";
      if (e.args.length !== 2) throw new CompileError("E0504", usage, e.start, e.end);
      const event: Ref<Expr> = e.args[0]!;
      if (event.kind !== "string" || event.value !== "abort") throw new CompileError("E0504", `an AbortSignal only sends "abort"; ${usage}`, event.start, event.end);
      this.value(event);
    }
    const listener: Ref<Expr> = e.args[e.args.length - 1]!;
    const signature = this.ctx.tables().typing.functionType([], [], "void");
    const fn = this.ctx.tables().typing.callableType(signature);
    this.expect(listener, fn);
    const given = this.value(listener);
    const blocker = this.unsent(given);
    if (blocker !== undefined) throw new CompileError("E0303", `${what} runs its function on whichever thread aborts the signal, so it must own everything it uses; it holds a '${this.ctx.typing().show(blocker)}', which may not cross to another thread; pass an owned value, or a clone`, listener.start, listener.end);
    const message = `${what} takes a function of no arguments that gives nothing, not '${this.ctx.typing().show(given)}'`;
    this.coerce(listener, given, fn, message);
    return { type: "void", what };
  }

  // `signal.onabort = f`, rewritten as the call that sets the handler, which the statement then
  // checks as it does a static setter's.
  /** @throws {CompileError} */
  private abortHandler(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" }>>): boolean {
    const place = this.bare(e.target);
    if (place.kind !== "member" || place.name !== "onabort" || place.optional) return false;
    const name = identName(place.object);
    if (name !== undefined && (this.ctx.lookup(name, undefined) === undefined)) return false;
    const t = this.value(place.object);
    this.ctx.exprsState.once.add(place.object.id);
    const r = this.recOf(t);
    if (r?.kind !== "block" || r.which !== "AbortSignal") return false;
    if (e.op !== "=") throw new CompileError("E0801", "'onabort' can only be set, as in 'signal.onabort = () => cleanup()'", e.start, e.end);
    const at = { start: e.start, end: e.end };
    const call: Call = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(place.object), name: ONABORT, optional: false, start: at.start, end: at.end }, args: [cloneExpr(e.value)], typeArgs: [], optional: false, start: at.start, end: at.end };
    this.become(e, call);
    return true;
  }

  // An abort's reason: a string.
  /** @throws {CompileError} */
  private reasonArgument(this: Mut<this>, x: Ref<Expr>, what: string): void {
    this.expect(x, "string");
    const given = this.value(x);
    const message = `${what} takes its reason as a 'string', not '${this.ctx.typing().show(given)}'`;
    this.coerce(x, given, "string", message);
  }

  // A literal list lends each signal, as a wait's is, so 'req.signal' stays the request's.
  /** @throws {CompileError} */
  private signalAny(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const example = "like 'AbortSignal.any([a, b])'";
    if (e.args.length !== 1) throw new CompileError("E0504", `'AbortSignal.any' takes one list of signals, ${example}`, e.start, e.end);
    return this.signalsOf(e.args[0]!, example);
  }
  /** @throws {CompileError} */
  private signalsOf(this: Mut<this>, list: Ref<Expr>, example: string): { type: Type; what: string } {
    const signal = this.ctx.tables().typing.blockType("AbortSignal");
    if (list.kind === "array") {
      for (const x of list.elements) {
        if (x === undefined) throw new CompileError("E0504", `'AbortSignal.any' takes its signals listed one by one, ${example}`, list.start, list.end);
        if (x.kind === "spread") throw new CompileError("E0504", `'AbortSignal.any' takes its signals listed one by one, ${example}`, x.start, x.end);
        this.signalArgument(x, "'AbortSignal.any'");
      }
    } else {
      const given = this.value(list);
      const signals = this.ctx.tables().typing.arrayType(signal);
      const wanted = this.ctx.tables().typing.refType(signals, false);
      const arg5009_1 = `'AbortSignal.any' takes a list of 'AbortSignal's, not '${this.ctx.typing().show(given)}'`;
      this.coerce(list, given, wanted, arg5009_1);
    }
    return { type: signal, what: "'AbortSignal.any'" };
  }

  // `TcpListener.bind(host, port)` and `TcpStream.connect(host, port)`, and the Unix ones taking a
  // socket path: futures the async runtime's reactor completes, throwing an `IoError` when the
  // system says no. std's own `TcpListener.unix(path)` and `TcpStream.unix(path)` give a socket on a
  // path typed as TCP's, so serve and fetch share their HTTP code.
  /** @throws {CompileError} */
  // A value read and coerced to `to`.
  /** @throws {CompileError} */
  private coerceValue(this: Mut<this>, e: Ref<Expr>, to: Type, message: string): void {
    const given = this.value(e);
    this.coerce(e, given, to, message);
  }

  // An argument checked against the parameter type it is passed as.
  /** @throws {CompileError} */
  private argumentTo(this: Mut<this>, x: Ref<Expr>, to: Type): void {
    this.expect(x, to);
    const got = this.value(x);
    this.coerceAs(x, got, to, "argument of type ", " is not assignable to parameter of type ", "");
  }

  // A `spawn` of a Promise: the task runs on any thread, so it must own all it uses.
  /** @throws {CompileError} */
  private spawnOf(this: Mut<this>, e: Ref<Call>, spawning: string): { type: Type; what: string } {
    const t = this.value(e.args[0]!);
    const r = this.recOf(t);
    if (r?.kind !== "future" || t === YIELD_NOW || t === SLEEP || this.ctx.tables().typing.leafOf.has(t as FutureType)) throw new CompileError("E0305", `'spawn' needs a Promise from an async function's call, not '${this.ctx.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
    const blocker = this.unsent(t);
    if (blocker !== undefined) {
      throw new CompileError("E0303", `'${spawning}' runs this ${spawning === "spawn" ? "Promise" : "function"} on another thread, so it must own everything it uses; it holds a '${this.ctx.typing().show(blocker)}', which ${typeof blocker !== "string" && this.ctx.typing().kindOf(blocker) === "pointer" ? "is a raw pointer no thread can vouch for; pass an owned value, or a clone" : typeof blocker !== "string" && this.ctx.typing().kindOf(blocker) === "interior" ? "changes without a lock, so only one thread may use it; use an 'Atomic' or a 'Lock' instead" : typeof blocker !== "string" && this.ctx.typing().kindOf(blocker) === "shared" ? COUNTED_UNLOCKED : "borrows from this function; pass an owned value, or a clone"}`, e.args[0]!.start, e.args[0]!.end);
    }
    return { type: this.ctx.tables().typing.handleType(r.gives, r.throws), what: "'spawn'" };
  }

  // `taskGroup(async (group) => ...)`: the closure's call with a new group, whose future is done
  // once the closure and every task spawned into the group are. It is awaited where it is made,
  // as a combined future is.
  /** @throws {CompileError} */
  private taskGroup(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const example = "as in 'await taskGroup(async (group) => { group.spawn(work()); })'";
    if (!this.ctx.st.async) throw new CompileError("E0301", "'taskGroup' can only be used inside an 'async' function, where the runtime is running", e.callee.start, e.callee.end);
    if (!this.ctx.view().awaitedNow.has(e)) throw new CompileError("E0305", `'taskGroup' is awaited where it is called, ${example}`, e.start, e.end);
    if (e.args.length !== 1 && e.args.length !== 2) throw new CompileError("E0305", `'taskGroup' takes one async arrow function, after '{ maxConcurrent: n }' when its tasks are limited, ${example}`, e.start, e.end);
    const given: Ref<Expr> = e.args[e.args.length - 1]!;
    const limit = e.args.length === 2 ? this.groupLimit(e.args[0]!) : undefined;
    if (given.kind !== "arrow" || !given.async || given.params.length !== 1) throw new CompileError("E0305", `'taskGroup' takes an async arrow function written in place, which takes the group, ${example}`, given.start, given.end);
    const group = this.ctx.tables().typing.blockType("TaskGroup");
    const signature = this.ctx.tables().typing.functionType(["group"], [group], "void");
    this.ctx.tables().typing.groupCallbacks.add(signature);
    this.ctx.tables().typing.openThrows.add(signature);
    const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "task group", start: given.start, end: given.start };
    const limited: Expr[] = limit === undefined ? [] : [limit];
    const fresh: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: made, typeArgs: [], args: limited, optional: false, start: given.start, end: given.start };
    const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(given), typeArgs: [], args: [fresh], optional: false, start: given.start, end: given.end };
    this.expect(given, signature);
    const later = this.ctx.tables();
    const replaced = later.rewrites.replace(e, { ...e, args: [run] });
    const t = replaced.kind === "call" ? this.value(replaced.args[0]!) : "void";
    const r = this.recOf(t);
    if (r?.kind !== "future") throw new CompileError("E0305", `'taskGroup' takes an async arrow function written in place, which takes the group, ${example}`, given.start, given.end);
    this.ctx.tables().groupCalls.addId(replaced.id);
    return { type: this.ctx.tables().typing.groupFuture(t as FutureType, { start: e.start, end: e.end }), what: "'taskGroup'" };
  }

  // The `n` of `taskGroup({ maxConcurrent: n }, ...)`, the argument the group is made with.
  /** @throws {CompileError} */
  private groupLimit(this: Mut<this>, options: Ref<Expr>): Expr {
    const message = "'taskGroup' takes its options as '{ maxConcurrent: n }' written in place, as in 'await taskGroup({ maxConcurrent: 4 }, async (group) => { ... })'";
    if (options.kind !== "object" || options.props.length !== 1) throw new CompileError("E0305", message, options.start, options.end);
    const p: Ref<ObjectProp> = options.props[0]!;
    if (p.kind === "property" && p.key === "maxConcurrent") return cloneExpr(p.value);
    if (p.kind === "shorthand" && p.name === "maxConcurrent" && p.default === undefined) return { id: nextId(this.ctx.tables().ids), kind: "ident", name: p.name, start: p.start, end: p.end };
    throw new CompileError("E0305", message, p.start, p.end);
  }

  // `group.spawn(p)`: the Promise runs as a task the group waits for. What it throws surfaces
  // where the group is awaited, so it joins what the group's closure throws; only that closure's
  // own body, spawning into its own group, can say so.
  /** @throws {CompileError} */
  private groupSpawn(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (this.linked(callee)) throw unsupported("optional chains calling 'TaskGroup' methods", callee);
    if (e.args.length !== 1) throw new CompileError("E0305", "'spawn' takes the Promise to run, like 'group.spawn(save(user))'", e.start, e.end);
    const given: Ref<Expr> = e.args[0]!;
    if (given.kind === "arrow" && given.async && given.params.length === 0) {
      const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(given), typeArgs: [], args: [], optional: false, start: given.start, end: given.end };
      const then = this.ctx.tables();
      const made = then.rewrites.replace(e, { ...e, args: [run] });
      if (made.kind === "call") return this.groupSpawned(made, callee);
    }
    return this.groupSpawned(e, callee);
  }

  /** @throws {CompileError} */
  private groupSpawned(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const handle = this.spawnOf(e, "spawn").type as HandleType;
    const throws = this.ctx.typing().rec(handle).throws;
    if (throws !== undefined) {
      const local = callee.object.kind === "ident" ? this.ctx.held().locals.getById(callee.object.id) : undefined;
      const own = this.ctx.st.grouping && local !== undefined && this.ctx.view().arenas.localOf(local).param;
      if (!own) throw new CompileError("E0306", `this task can throw '${this.ctx.typing().show(throws)}', which only the group's own closure can pass to its 'await taskGroup'; spawn it in that closure's body, or catch the error inside the task with try/catch`, e.args[0]!.start, e.args[0]!.end);
      this.ctx.raisePast(e, throws);
    }
    return { type: "void", what: "'spawn'" };
  }

  /** @throws {CompileError} */
  private socketStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, which: "TcpListener" | "TcpStream" | "UnixListener" | "UnixStream" | "UdpSocket"): { type: Type; what: string } {
    const listens = which === "TcpListener" || which === "UnixListener" || which === "UdpSocket";
    const internal = e.start >= STD_BASE && (which === "TcpListener" || which === "TcpStream") && callee.name === "unix";
    const unix = internal || which === "UnixListener" || which === "UnixStream";
    const method: "bind" | "connect" = listens ? "bind" : "connect";
    if (callee.name !== method && !internal) throw new CompileError("E0502", `'${which}' has no static method '${callee.name}'; it has '${method}'`, callee.start, callee.end);
    const name = `'${which}.${callee.name}'`;
    if (!this.ctx.st.runtime && e.start < STD_BASE) throw new CompileError("E0301", `${name} works only when 'main' is an async function, whose runtime waits on sockets`, e.start, e.end);
    // Connecting waits, so it may take an AbortSignal; binding doesn't.
    const most: usize = unix ? 1 : 2;
    const signalled = method === "connect" && e.args.length === most + 1;
    const example = unix ? `like '${which}.${method}("/tmp/app.sock")'` : `like '${which}.${method}("127.0.0.1", 8080)'`;
    if (e.args.length !== most && !signalled) throw new CompileError("E0504", `${name} takes ${unix ? "a socket path" : "a host address and a port"}, ${example}${method === "connect" ? ", and may take an AbortSignal" : ""}`, e.start, e.end);
    if (signalled) this.signalArgument(e.args[most]!, name);
    this.expect(e.args[0]!, "string");
    const h = this.value(e.args[0]!);
    const arg5065_1 = unix ? `the socket path is a 'string' like "/tmp/app.sock", not '${this.ctx.typing().show(h)}'` : `the host is a 'string' like "127.0.0.1", not '${this.ctx.typing().show(h)}'`;
    this.coerce(e.args[0]!, h, "string", arg5065_1);
    if (!unix) {
      this.expect(e.args[1]!, "i64");
      const p = this.value(e.args[1]!);
      const arg5081_1 = `the port is an 'i64', not '${this.ctx.typing().show(p)}'`;
      this.coerce(e.args[1]!, p, "i64", arg5081_1);
    }
    const gives: Type = unix || which === "UdpSocket" ? this.ctx.tables().typing.blockType(which) : "void";
    const error = this.socketError(signalled);
    return { type: this.ctx.tables().typing.leafFuture(method, gives, error, signalled), what: name };
  }

  // The std `IoError` class, which failed socket calls throw.
  private ioError(this: Mut<this>): Type {
    return this.ctx.view().arenas.classOf(this.ctx.classes().get("IoError")!).type;
  }

  // What a socket's wait throws: an IoError, or an AbortError too when it was given a signal.
  private socketError(this: Mut<this>, signalled: boolean): Type {
    if (!signalled) return this.ioError();
    const io = this.ioError();
    const abort = this.abortError();
    return this.ctx.tables().typing.unionType([io, abort]);
  }

  // A wait's AbortSignal, lent to it: the wait keeps a count on it of its own.
  /** @throws {CompileError} */
  private signalArgument(this: Mut<this>, a: Ref<Expr>, what: string) {
    const signal = this.ctx.tables().typing.blockType("AbortSignal");
    const given = this.value(a);
    const lent = this.ctx.tables().typing.refType(signal, false);
    const arg5071_1 = `${what} takes an 'AbortSignal' to stop waiting early, not '${this.ctx.typing().show(given)}'`;
    this.coerce(a, given, lent, arg5071_1);
  }

  // `new Promise<T>(executor)`, rewritten as the prelude's cell its executor settles, awaited.
  // T is written or the `Promise<T>` it meets; reject's error is its annotation's, or what the
  // function declares it throws, or `Error`.
  /** @throws {CompileError} */
  private promiseNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Expr {
    const example = "as in 'new Promise<i64>((resolve, reject) => resolve(1))'";
    if (list.length !== 1 || list[0]!.kind === "spread") throw new CompileError("E0305", `'new Promise' takes one executor, ${example}`, e.start, e.end);
    if (e.typeArgs.length > 1) throw new CompileError("E0305", "'Promise' takes one type argument, what it gives", e.start, e.end);
    return this.promiseFrom(e, list[0]!, example);
  }
  /** @throws {CompileError} */
  private promiseFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, executor: Ref<Expr>, example: string): Expr {
    const expected = this.ctx.exprsState.wanted.get(e);
    // A stored `Promise<T>`, or one a parameter takes, gives its T and can't throw; one awaited
    // where a T is wanted gives that T and may.
    const stored = expected === undefined ? undefined : this.promiseMet(expected);
    let gives: Type | undefined = undefined;
    if (e.typeArgs.length > 0) gives = this.ctx.resolveType(e.typeArgs[0]!);
    else gives = stored !== undefined ? stored : this.ctx.exprsState.awaitedAs.get(e);
    if (gives === undefined) throw new CompileError("E0305", `can't tell what this Promise gives; write it, ${example}`, e.start, e.end);
    // The executor as declared, an arrow or a function: whether it is async, how many parameters
    // it takes and how reject's is annotated.
    let declared = false;
    let declaredAsync = false;
    let declaredTakes: usize = 0;
    let annotated: TypeNode | undefined = undefined;
    if (executor.kind === "arrow") {
      declared = true;
      declaredAsync = executor.async;
      declaredTakes = executor.params.length;
      if (executor.params.length > 1 && executor.params[1]!.type !== undefined) annotated = cloneTypeNode(executor.params[1]!.type!);
    } else if (executor.kind === "ident" && (this.ctx.lookup(executor.name, undefined) === undefined)) {
      const body = this.bodyNamed(executor.name);
      if (body !== undefined) {
        declared = true;
        declaredAsync = body.async === true;
        declaredTakes = body.params.length;
        if (body.params.length > 1 && body.params[1]!.type !== undefined) annotated = cloneTypeNode(body.params[1]!.type!);
      }
    }
    let raw: Type | undefined = undefined;
    if (!declared) {
      const t = this.value(executor);
      raw = this.ctx.tables().typing.lower(t);
    }
    const bound = raw !== undefined ? this.boundFunction(raw) : undefined;
    const held = bound !== undefined ? bound : raw;
    const r = this.recOf(held);
    // Its signature, when it is a value of a function type.
    let typed = false;
    let fnReturns: Type = "void";
    let fnParams: Type[] = [];
    if (r?.kind === "closure" || r?.kind === "function") {
      typed = true;
      fnReturns = r.returns;
      fnParams = r.params.slice();
    } else if (held !== undefined && this.isCallable(held)) {
      const arg5156_1 = this.ctx.typing().rec(held as DynType).of;
      const callable = this.ctx.typing().callableOf.get(arg5156_1);
      const cr = this.recOf(callable);
      if (cr?.kind === "function") {
        typed = true;
        fnReturns = cr.returns;
        fnParams = cr.params.slice();
      }
    }
    if (!declared && !typed) throw new CompileError("E0305", `'new Promise' takes an executor, a function given 'resolve' and 'reject', ${example}; not '${this.ctx.typing().show(held!)}'`, executor.start, executor.end);
    const returned = typed ? this.recOf(fnReturns) : undefined;
    let async = declaredAsync;
    if (!async && returned !== undefined) {
      const inner = returned.kind === "dyn" ? returned.of : fnReturns;
      async = returned.kind === "future" || this.ctx.typing().promiseElement(inner) !== undefined;
    }
    if (async) throw new CompileError("E0305", "an executor runs at once, so it can't be async; call an async function that awaits and then calls 'resolve' instead", executor.start, executor.end);
    const takes = declared ? declaredTakes : fnParams.length;
    const rejects = takes >= 2;
    if (rejects && stored !== undefined) throw new CompileError("E0305", `a Promise stored as a '${this.ctx.typing().show(expected!)}' can't throw yet, so its executor can't take 'reject'; await it where it is made, or resolve it with a value saying it failed`, executor.start, executor.end);
    // Reject's own type, written on the executor's parameter or in its signature.
    const reason = annotated !== undefined ? this.ctx.resolveType(annotated) : fnParams.length > 1 ? fnParams[1]! : undefined;
    const rejecting = this.recOf(reason);
    let signature: Type[] | undefined = undefined;
    if (rejecting?.kind === "function") signature = rejecting.params.slice();
    else if (reason !== undefined && this.isCallable(reason)) {
      const arg5194_1 = this.ctx.typing().rec(reason as DynType).of;
      const callable = this.ctx.typing().callableOf.get(arg5194_1);
      const cr = this.recOf(callable);
      if (cr?.kind === "function") signature = cr.params.slice();
    }
    if (reason !== undefined && (signature === undefined || signature.length !== 1)) throw new CompileError("E0305", `'reject' takes the error it fails with, as in 'reject: (reason: Error) => void', not '${this.ctx.typing().show(reason)}'`, annotated !== undefined ? annotated.start : executor.start, annotated !== undefined ? annotated.end : executor.end);
    let error: Type;
    if (signature !== undefined && signature.length > 0) error = signature[0]!;
    else {
      const thrown = this.ctx.throwsDeclared();
      error = thrown !== undefined ? thrown : this.ctx.view().arenas.classOf(this.ctx.classes().get("Error")!).type;
    }
    const variant = `${rejects ? "" : " resolve"}${gives === "void" ? " void" : ""}`;
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    if (rejects) typeArgs.push(this.presetNode(error, e));
    const at = { start: e.start, end: e.end };
    const cell: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: `promise cell${variant}`, ...at }, typeArgs: cloneTypeNodes(typeArgs), args: [cloneExpr(executor)], optional: false, ...at };
    const awaitId = nextId(this.ctx.tables().ids);
    const tables = this.ctx.tables();
    const awaited = tables.rewrites.replace(e, { id: 0, kind: "call", callee: { id: awaitId, kind: "ident", name: `promise await${variant}`, ...at }, typeArgs: cloneTypeNodes(typeArgs), args: [cloneExpr(cell)], optional: false, ...at });
    if (gives !== "void") {
      const resolves = rejects ? "" : " resolve";
      const tables = this.ctx.tables();
      tables.promiseVariants.set(cell, { name: `promise cell${resolves}`, typeArgs: cloneTypeNodes(typeArgs) });
      const later = this.ctx.tables();
      later.promiseVariants.setId(awaited.id, { name: `promise await${resolves}`, typeArgs });
    }
    return awaited;
  }

  // The T of a `Promise<T>` a value meets, stored or taken by a parameter.
  private promiseMet(this: Mut<this>, t: Type): Type | undefined {
    const r = this.recOf(t);
    const held = this.recOf(r?.kind === "param" ? r.bound : t);
    return held?.kind === "dyn" ? this.ctx.typing().promiseElement(held.of) : held?.kind === "interface" ? this.ctx.typing().promiseElement((r?.kind === "param" ? r.bound! : t) as InterfaceType) : undefined;
  }

  // A type argument for a rewritten call, standing for a type already known.
  private presetNode(this: Mut<this>, t: Type, at: Ref<Span>): TypeNode {
    const made: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: this.ctx.typing().show(t), args: [], start: at.start, end: at.end };
    this.ctx.tables().presetTypes.set(cloneTypeNode(made), t);
    return made;
  }

  // `setTimeout(callback, ms)`, `setInterval` and their clears, rewritten as the std's timers.
  /** @throws {CompileError} */
  private timerCall(this: Mut<this>, e: Ref<Call>, name: string): Call {
    const at = { start: e.start, end: e.end };
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    if (e.args.some((a) => a.kind === "spread")) throw new CompileError("E0504", `'${name}' takes its arguments written out, not spread`, e.start, e.end);
    if (name === "clearTimeout" || name === "clearInterval") {
      if (e.args.length > 1) throw new CompileError("E0504", `'${name}' takes the timer to clear`, e.start, e.end);
      const cleared: Expr = e.args.length > 0 ? cloneExpr(e.args[0]!) : { id: nextId(this.ctx.tables().ids), kind: "null", start: at.start, end: at.end };
      return this.timerHelper(e, "timeout clear", [cleared]);
    }
    if (e.args.length === 0) throw new CompileError("E0504", `'${name}' takes the function to run, then the milliseconds to wait`, e.start, e.end);
    if (!this.ctx.st.runtime && !this.ctx.st.async && e.start < STD_BASE && stdModuleAt(this.ctx.tables().files, e.start) === undefined) throw new CompileError("E0301", `'${name}' can only be used inside an 'async' function here, where the runtime is running`, e.callee.start, e.callee.end);
    this.ctx.tables().timerNames.setId(e.id, name);
    if (e.args.length > 4) throw new CompileError("E0504", `'${name}' passes at most two arguments on to its function so far; pass the rest through an arrow, as in '${name}(() => f(a, b, c), ms)'`, e.args[4]!.start, e.args[e.args.length - 1]!.end);
    // What it passes on is captured when the timer is set, so each is a name or a literal, which
    // capturing then and reading later can't tell apart.
    let passed: Expr[] = [];
    for (let i: usize = 2; i < e.args.length; i++) passed.push(cloneExpr(e.args[i]!));
    for (const x of passed) if (!plainArg(x)) throw new CompileError("E0504", `'${name}' passes on a name or a literal; give this value a name first, as in 'const v = ...; ${name}(f, ms, v)'`, x.start, x.end);
    // The callback runs inside an async arrow the timer keeps, which owns what it captures. It is
    // named or written in place, so making that arrow evaluates nothing early or late.
    const callback = this.timerCallback(e.args[0]!, passed, name);
    const span = { start: callback.start, end: callback.end };
    // Each run passes its own copy of a value that doesn't copy, as each of node's runs passes it.
    let given: Expr[] = [];
    for (let i: usize = 0; i < passed.length; i++) given.push(this.timerPassed(passed[i]!));
    const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(callback), args: given, typeArgs: [], optional: false, start: span.start, end: span.end };
    const body: Expr = this.givesPromise(callback) ? { id: nextId(this.ctx.tables().ids), kind: "unary", op: "await", operand: run, start: span.start, end: span.end } : run;
    // An async arrow taking nothing is what the timer keeps, so its captures are made once.
    const own = callback.kind === "arrow" && callback.async && callback.params.length === 0 && Array.isArray(callback.body);
    const promised = this.givesPromise(callback);
    const kept: Expr = own ? callback
      : { id: nextId(this.ctx.tables().ids), kind: "arrow", move: false, async: true, typeParams: [], params: [], returnType: undefined, body: [{ id: nextId(this.ctx.tables().ids), kind: "expr", expr: body, start: span.start, end: span.end }], start: span.start, end: span.end };
    this.ctx.tables().timerWrappers.addId(kept.id);
    if (!own) this.ctx.tables().madeArrows.addId(kept.id);
    const wrapper: Expr = promised ? { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "timer detached", start: span.start, end: span.end }, args: [kept], typeArgs: [], optional: false, start: span.start, end: span.end } : kept;
    const loop: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "timer loop", start: at.start, end: at.end }, args: [], typeArgs: [], optional: false, start: at.start, end: at.end };
    const ms: Expr = e.args.length > 1 ? cloneExpr(e.args[1]!) : { id: nextId(this.ctx.tables().ids), kind: "int", value: 0n, start: at.start, end: at.end };
    this.ctx.tables().timerSets.addId(e.id);
    const interval: Expr = { id: nextId(this.ctx.tables().ids), kind: "bool", value: name === "setInterval", start: at.start, end: at.end };
    return this.timerHelper(e, "timerSet", [wrapper, ms, interval, loop]);
  }

  // A call of the std's timer helper `named` in place of `e`.
  private timerHelper(this: Mut<this>, e: Ref<Call>, named: string, args: Expr[]): Call {
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: named, start: e.callee.start, end: e.callee.end };
    return this.replacedCall(e, { ...callNode(e), callee, args, typeArgs: [] });
  }

  // A timer's callback, named or written in place; an arrow's unwritten parameters take the types
  // of what is passed, as TypeScript infers.
  /** @throws {CompileError} */
  private timerCallback(this: Mut<this>, callback: Ref<Expr>, passed: Ref<Expr[]>, name: string): Expr {
    if (callback.kind === "ident") return cloneExpr(callback);
    if (callback.kind !== "arrow") throw new CompileError("E0504", `'${name}' takes a function written here or named, as in '${name}(() => tick(), ms)'; give this one a name first`, callback.start, callback.end);
    let params: Param[] = [];
    for (let i: usize = 0; i < callback.params.length; i++) {
      if (callback.params[i]!.type === undefined && i < passed.length) {
        const v = this.value(passed[i]!);
        const widened = this.ctx.typing().widenLet(v);
        const type = this.presetNode(widened, callback.params[i]!);
        const tables = this.ctx.tables();
        params.push(tables.rewrites.replaceParam(callback.params[i]!, { ...cloneParam(callback.params[i]!), type }));
      } else params.push(cloneParam(callback.params[i]!));
    }
    const arrow = cloneExpr(callback);
    if (arrow.kind !== "arrow") return arrow;
    return this.ctx.tables().rewrites.replace(callback, { ...arrow, params });
  }

  // What a timer passes its callback on each run: a name of a value that doesn't copy is cloned.
  /** @throws {CompileError} */
  private timerPassed(this: Mut<this>, x: Ref<Expr>): Expr {
    if (x.kind !== "ident") return cloneExpr(x);
    const t = this.value(x);
    if (this.ctx.typing().isCopy(t)) return cloneExpr(x);
    const id = nextId(this.ctx.tables().ids);
    return { id, kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(x), name: "clone", optional: false, start: x.start, end: x.end }, args: [], typeArgs: [], optional: false, start: x.start, end: x.end };
  }

  // Whether a timer's callback gives a Promise to await: an async arrow or one whose body calls a
  // function that does, or a function or value that does.
  private givesPromise(this: Mut<this>, callback: Ref<Expr>): boolean {
    if (callback.kind === "arrow") {
      if (callback.async) return true;
      // A block body gives what its last statement returns.
      if (!Array.isArray(callback.body)) return callback.body.kind === "call" && this.givesPromise(callback.body.callee);
      const n = callback.body.length;
      return n > 0 && this.returnsPromise(callback.body[n - 1]!);
    }
    if (callback.kind !== "ident") return false;
    const localId = this.ctx.lookup(callback.name, undefined);
    if (localId === undefined) {
      const f = this.bodyNamed(callback.name);
      if (f === undefined) return false;
      if (f.async === true) return true;
      return f.returnType !== undefined && f.returnType.kind === "ref" && f.returnType.name === "Promise";
    }
    const declared = this.lc(localId).type;
    const held = this.ctx.tables().typing.lower(declared);
    const r = this.recOf(held);
    const fn = r?.kind === "closure" || r?.kind === "function" ? r : this.isCallable(held) ? this.recOf(this.ctx.typing().callableOf.get(this.ctx.typing().rec(held as DynType).of)) : undefined;
    const returns = fn?.returns;
    return returns !== undefined && (this.kindOf(returns) === "future" || this.promiseMet(returns) !== undefined);
  }

  // Whether a block's last statement returns a call giving a Promise.
  private returnsPromise(this: Mut<this>, s: Ref<Stmt>): boolean {
    return s.kind === "return" && s.value !== undefined && s.value.kind === "call" && this.givesPromise(s.value.callee);
  }

  // `Promise.withResolvers<T>()`, rewritten as the prelude's cell with its promise and the
  // closures settling it; reject's error is what the function declares it throws, or `Error`.
  /** @throws {CompileError} */
  private promiseResolvers(this: Mut<this>, e: Ref<Call>): Call {
    if (e.args.length > 0) throw new CompileError("E0305", "'Promise.withResolvers' takes no arguments", e.start, e.end);
    if (e.typeArgs.length > 1) throw new CompileError("E0305", "'Promise.withResolvers' takes one type argument, what its Promise gives", e.start, e.end);
    if (e.typeArgs.length === 0) throw new CompileError("E0305", "can't tell what this Promise gives; write it, as in 'Promise.withResolvers<i64>()'", e.start, e.end);
    const gives = this.ctx.resolveType(e.typeArgs[0]!);
    const declared = this.ctx.throwsDeclared();
    const error = declared !== undefined ? declared : this.ctx.view().arenas.classOf(this.ctx.classes().get("Error")!).type;
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? "promise with resolvers void" : "promise with resolvers", start: e.start, end: e.end };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    typeArgs.push(this.presetNode(error, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void") tables.promiseVariants.setId(made.id, { name: "promise with resolvers", typeArgs: cloneTypeNodes(made.typeArgs) });
    return made;
  }

  // `e` replaced by `call`, a call made from it.
  private replacedCall(this: Mut<this>, e: Ref<Call>, call: Call): Call {
    const made = this.ctx.tables().rewrites.replace(e, cloneExpr(call));
    if (made.kind === "call") return made;
    return call;
  }

  // The arguments of a route added to std's Router or StateRouter whose handler says its body's
  // type or what it answers with, can throw, or is async: the handler becomes a plain one,
  // `handler |> (async (req) => ...)`, whose arrow reads the body as JSON, answers 400 with why
  // when it isn't that, calls the handler, answers with what it gives as JSON or as its own
  // response, and answers what it throws by the error's type. As the pipe's value the handler
  // keeps what it captures, so the arrow captures nothing of its own. Its helpers are std's, under
  // names no program can write. A StateRouter's handler takes its state second, before the body.
  /** @throws {CompileError} */
  private routeArgs(this: Mut<this>, e: Ref<Call>, found: BodyId): Expr[] | undefined {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || e.start >= STD_BASE) return undefined;
    const added = ROUTE_METHODS.includes(callee.name) && e.args.length === 2;
    const mounted = callee.name === "route" && e.args.length === 2;
    if (!added && !mounted && (callee.name !== "route" || e.args.length !== 3)) return undefined;
    const method = this.ctx.view().arenas.bodyOf(found);
    const owner = method.start >= STD_BASE ? method.owner : undefined;
    if (owner === undefined) return undefined;
    const named = this.ctx.typing().rec(owner).name;
    const state = this.routerState(owner);
    if (named !== "Router" && state === undefined) return undefined;
    const skip: usize = state === undefined ? 1 : 2;
    // Each call is recorded once, as written: checked again, its handler is the one made here.
    const record = !this.ctx.view().routes.has(e);
    const router = callee.object.kind === "ident" ? this.ctx.lookup(callee.object.name, undefined) : undefined;
    const first: Ref<Expr> = e.args[0]!;
    const given: Ref<Expr> = e.args[e.args.length - 1]!;
    if (mounted) {
      const child = given.kind === "ident" ? this.ctx.lookup(given.name, undefined) : undefined;
      if (record) this.ctx.tables().routes.set(cloneExpr(e), { mount: true, path: first.kind === "string" ? first.value : undefined, router, child });
      return undefined;
    }
    const where: Ref<Expr> = e.args[e.args.length - 2]!;
    const reading = where.kind === "string" ? this.paramsRead(given, where.value) : undefined;
    const rewrote = reading !== undefined;
    const handler: Expr = reading ?? cloneExpr(given);
    const at: Span = { start: handler.start, end: handler.end };
    const typed = this.typedHandler(handler, skip);
    const into = typed !== undefined && typed.gives !== undefined && typed.gives !== "void" && this.intoResponse(typed.gives!, at.start, at.end);
    const verb = added ? callee.name : first.kind === "string" ? first.value.toLowerCase() : undefined;
    if (record) this.ctx.tables().routes.set(cloneExpr(e), { mount: false, method: verb === undefined ? undefined : verb.toUpperCase(), path: where.kind === "string" ? where.value : undefined, router, body: typed?.reads, response: into ? undefined : typed?.gives });
    if (typed === undefined) {
      if (!rewrote) return undefined;
      let plain: Expr[] = [];
      for (let i: usize = 0; i + 1 < e.args.length; i++) plain.push(cloneExpr(e.args[i]!));
      plain.push(handler);
      return plain;
    }
    const takes = state === undefined ? "the request" : "the request, the router's state";
    if (typed.params > skip + 1) throw new CompileError("E0511", `a route's handler takes ${takes} and, to have its body read as JSON, a parameter of the body's type, not ${typed.params} parameters`, at.start, at.end);
    if (typed.params > skip && typed.reads === undefined) throw new CompileError("E0511", `a route's handler's parameter after ${takes} is its body, read as JSON, so it needs the body's type written, as in 'body: NewUser'`, at.start, at.end);
    if (typed.reads !== undefined && verb === "get") throw new CompileError("E0511", `a GET request carries no body, so its handler can't take one after ${takes}; take ${takes} alone, or add the route with 'post', 'put' or 'patch'`, at.start, at.end);
    if (typed.reads !== undefined) this.jsonable(typed.reads, at, "read from");
    if (typed.gives !== undefined && typed.gives !== "void" && !into) this.jsonable(typed.gives, at, "written as");
    const request = this.ctx.view().arenas.classOf(this.ctx.classes().get("Request")!).type;
    // As a pipe's value the handler meets no function type to take its parameters' types from.
    if (handler.kind === "arrow" && handler.params.length > 0 && handler.params[0]!.type === undefined) this.ctx.tables().presetParams.set(cloneParam(handler.params[0]!), request);
    if (state !== undefined && handler.kind === "arrow" && handler.params.length > 1 && handler.params[1]!.type === undefined) this.ctx.tables().presetParams.set(cloneParam(handler.params[1]!), state!);
    const count = typed.params;
    const passed = (state === undefined ? ["req", "body"] : ["req", "state", "body"]).slice(0, count as i64).join(", ");
    // A named function is called by its name, since one that throws can't be a pipe's value.
    const byName = handler.kind === "ident";
    const run = `${typed.awaits ? "await " : ""}${byName ? "fsh_handler" : "%"}(${passed})`;
    const head = `${count === 0 ? "_req" : "req"}${state === undefined ? "" : count < 2 ? ", _state" : ", state"}`;
    const read = typed.reads === undefined ? "" : "let body: fsh_body; try { body = await req.json<fsh_body>(); } catch (e) { return fsh_refused(e.message); } ";
    const answer = typed.gives === undefined ? `return ${run};` : typed.gives === "void" ? `${run}; return fsh_empty();` : `const out: fsh_out = ${run}; return ${into ? "fsh_into" : "fsh_json"}(out);`;
    const made = `(async (${head}) => { ${read}try { ${answer} } catch (fsh_error) { return fsh_caught(fsh_error); } })`;
    const text = byName ? made : `fsh_handler |> ${made}`;
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let slots: TypeNode[] = [];
    let names: Expr[] = [];
    let caught: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (n.of === "typeNode" && n.node.kind === "ref" && n.node.name.startsWith("fsh_")) slots.push(cloneTypeNode(n.node));
      else if (n.of === "expr" && n.node.kind === "ident" && n.node.name.startsWith("fsh_")) names.push(cloneExpr(n.node));
      else if (n.of === "pattern" && n.node.kind === "ident" && n.node.name.startsWith("fsh_")) caught.push(clonePattern(n.node));
    });
    // An arrow's types are read as it wrote them; a named function's are its declaration's. What
    // the handler gives is held as that type, so a field written `name?: T` is left out while empty.
    let rewrites = new Rewrites();
    for (const slot of slots) {
      if (slot.kind !== "ref") continue;
      if (slot.name === "fsh_body") {
        if (typed.body !== undefined) rewrites.replaceTypeNode(slot, cloneTypeNode(typed.body!));
        else this.ctx.tables().presetTypes.set(cloneTypeNode(slot), typed.reads!);
      } else if (typed.answer !== undefined) rewrites.replaceTypeNode(slot, cloneTypeNode(typed.answer!));
      else this.ctx.tables().presetTypes.set(cloneTypeNode(slot), typed.gives!);
    }
    for (const name of names) {
      if (name.kind !== "ident") continue;
      if (name.name === "fsh_handler") rewrites.replace(name, typed.gives === undefined ? this.answering(cloneExpr(handler), at.start, at.end) : cloneExpr(handler));
      else rewrites.replace(name, { ...name, name: `router ${name.name.slice(4)}` });
    }
    // The check makes this try a plain block when the handler throws nothing.
    for (const p of caught) if (p.kind === "ident") rewrites.replacePattern(p, { ...p, name: "router error" });
    const wrapped = rebuiltExpr(parsed, rewrites);
    const arrow = wrapped.kind === "pipe" ? cloneExpr(wrapped.body) : cloneExpr(wrapped);
    if (arrow.kind === "arrow") {
      this.ctx.tables().presetParams.set(cloneParam(arrow.params[0]!), request);
      if (state !== undefined) this.ctx.tables().presetParams.set(cloneParam(arrow.params[1]!), state!);
      this.ctx.tables().madeArrows.addId(arrow.id);
    }
    let args: Expr[] = [];
    for (let i: usize = 0; i + 1 < e.args.length; i++) args.push(cloneExpr(e.args[i]!));
    args.push(wrapped);
    return args;
  }

  // A handler arrow reading `.params` of its request, added at a path written as a literal, made
  // to read the path's :params instead: its body first binds them, typed by std's RouteParams of
  // the path, under a name no program can write, and each `req.params` reads that binding. A
  // function inside that takes a parameter of the request's name is left as it is.
  /** @throws {CompileError} */
  private paramsRead(this: Mut<this>, handler: Ref<Expr>, path: string): Expr | undefined throws CompileError {
    if (handler.kind !== "arrow" || handler.params.length === 0) return undefined;
    const first: Ref<Pattern> = handler.params[0]!.pattern;
    if (first.kind !== "ident") return undefined;
    const req = first.name;
    const root = handler.id;
    let reads: Expr[] = [];
    walkWhile({ of: "expr", node: handler }, (n) => {
      if (n.of !== "expr") return true;
      const x = n.node;
      if ((x.kind === "arrow" || x.kind === "function") && x.id !== root) return !x.params.some((q) => q.pattern.kind === "ident" && q.pattern.name === req);
      if (x.kind === "member" && x.name === "params" && !x.optional && x.object.kind === "ident" && x.object.name === req) reads.push(cloneExpr(x));
      return true;
    });
    if (reads.length === 0) return undefined;
    let names: string[] = [];
    for (const s of path.split("/")) if (s.startsWith(":") && !names.includes(s.slice(1))) names.push(s.slice(1));
    const props = names.map((n) => `${JSON.stringify(n)}: ${req}.param(${JSON.stringify(n)})`).join(", ");
    const text = `(() => { const fsh_params: RouteParams<${JSON.stringify(path)}> = { ${props} }; return fsh_value; })`;
    const at: Span = { start: handler.start, end: handler.end };
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let named: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (n.of === "pattern" && n.node.kind === "ident" && n.node.name === "fsh_params") named.push(clonePattern(n.node));
    });
    let hidden = new Rewrites();
    for (const p of named) if (p.kind === "ident") hidden.replacePattern(p, { ...p, name: "route params" });
    const made = rebuiltExpr(parsed, hidden);
    let rewrites = new Rewrites();
    for (const r of reads) rewrites.replace({ id: idOfExpr(r) }, { id: nextId(this.ctx.tables().ids), kind: "ident", name: "route params", start: r.start, end: r.end });
    const rewritten = rebuiltExpr(cloneExpr(handler), rewrites);
    if (made.kind !== "arrow" || rewritten.kind !== "arrow" || !Array.isArray(made.body)) return undefined;
    const bind = cloneStmt(made.body[0]!);
    const ret = cloneStmt(made.body[1]!);
    let body: Stmt[] = [bind];
    if (Array.isArray(rewritten.body)) for (const s of rewritten.body) body.push(cloneStmt(s));
    else if (ret.kind === "return") body.push({ ...ret, value: cloneExpr(rewritten.body) });
    return { ...rewritten, body };
  }

  // A handler arrow written with no return type gives a Response, as the router's own handler
  // type says: as a pipe's value it meets no type to take that from, and one that only throws
  // would otherwise give nothing.
  private answering(this: Mut<this>, handler: Expr, start: usize, end: usize): Expr {
    if (handler.kind !== "arrow" || handler.returnType !== undefined) return handler;
    const response: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: "Response", args: [], start, end };
    const returnType: TypeNode = handler.async ? { id: nextId(this.ctx.tables().ids), kind: "ref", name: "Promise", args: [response], start, end } : response;
    return { ...handler, returnType };
  }

  // The state a StateRouter's handlers take, for a method of one.
  private routerState(owner: Type): Type | undefined {
    if (typeof owner === "string") return undefined;
    const r = this.ctx.typing().rec(owner);
    if (r.kind !== "class") return undefined;
    const g = r.generic;
    return g !== undefined && g.name === "StateRouter" ? g.args[0]! : undefined;
  }

  // Whether a type makes its own response, satisfying std's IntoResponse.
  /** @throws {CompileError} */
  private intoResponse(this: Mut<this>, t: Type, start: usize, end: usize): boolean {
    if (typeof t === "string") return false;
    const refId = nextId(this.ctx.tables().ids);
    const trait = this.ctx.resolveType({ id: refId, kind: "ref", name: "IntoResponse", args: [], start, end });
    return this.isInterface(trait) && unsatisfied(t, trait, this.ctx.members(), { start, end }) === undefined;
  }

  // The std helper a route's made catch answers its error with, by the error's type: its own
  // response, a thrown Response as it is, a string as a 500's text, and anything else, unions of
  // errors included, as a 500 that says nothing of it.
  // ponytail: a union is never asked for each member's own response; match on its members when
  // a handler throwing several kinds of IntoResponse error needs that.
  /** @throws {CompileError} */
  private caughtBy(this: Mut<this>, error: Ref<Expr>): string {
    const id = error.kind === "ident" ? this.ctx.peek(error.name) : undefined;
    if (id === undefined) return "router failed";
    const t = this.ctx.view().arenas.localOf(id).type;
    if (t === "string") return "router text";
    if (t === this.ctx.view().arenas.classOf(this.ctx.classes().get("Response")!).type) return "router given";
    return this.intoResponse(t, error.start, error.end) ? "router into" : "router failed";
  }

  // What a route's handler says, for an arrow written in place or a function named there, or
  // undefined for one that says nothing a wrapper is needed for. `skip` is how many parameters
  // come before the body's.
  /** @throws {CompileError} */
  private typedHandler(this: Mut<this>, handler: Ref<Expr>, skip: usize): RouteHandler | undefined {
    if (handler.kind === "arrow") {
      if (handler.typeParams.length > 0) return undefined;
      const returns = handler.returnType === undefined ? undefined : cloneTypeNode(handler.returnType);
      return this.handlerTypes(handler.params, returns, handler.async, handler.throws !== undefined, undefined, skip);
    }
    if (handler.kind !== "ident" || this.ctx.lookup(handler.name, undefined) !== undefined) return undefined;
    const id = this.ctx.byName().get(handler.name);
    if (id === undefined || genericIn(this.ctx.view().arenas.bodyOf(id))) return undefined;
    const f = cloneSignature(this.ctx.view().arenas.bodyOf(id));
    if (f.foreign === true || f.js !== undefined) return undefined;
    const returns = f.returnType === undefined ? undefined : cloneTypeNode(f.returnType);
    return this.handlerTypes(f.params, returns, f.async === true, f.throws !== undefined, id, skip);
  }

  // The parameter after the first `skip` is the body's type, and a written return type that
  // isn't a Response is what the handler answers with. A function `named` is typed where it is
  // declared. An async handler is wrapped whatever it says, since only its check finds whether
  // it throws.
  /** @throws {CompileError} */
  private handlerTypes(this: Mut<this>, params: Ref<Param[]>, returns: TypeNode | undefined, async: boolean, throws: boolean, named: BodyId | undefined, skip: usize): RouteHandler | undefined {
    let awaits = async;
    let given: TypeNode | undefined = undefined;
    if (returns !== undefined && returns.kind === "ref" && returns.name === "Promise" && returns.args.length === 1) {
      given = cloneTypeNode(returns.args[0]!);
      awaits = true;
    } else if (returns !== undefined && !async) given = cloneTypeNode(returns);
    const gives = given === undefined ? undefined : this.ctx.resolveType(cloneTypeNode(given!));
    const response = this.ctx.view().arenas.classOf(this.ctx.classes().get("Response")!).type;
    const answers = gives !== response ? gives : undefined;
    const answer = named === undefined && answers !== undefined ? given : undefined;
    let body: TypeNode | undefined = undefined;
    let reads: Type | undefined = undefined;
    if (params.length > skip && named !== undefined) {
      const declared = this.ctx.instanceOf(named, undefined);
      reads = this.ctx.paramTypes(declared)[skip]!;
    } else if (params.length > skip && params[skip]!.type !== undefined) {
      body = cloneTypeNode(params[skip]!.type!);
      reads = this.ctx.resolveType(cloneTypeNode(params[skip]!.type!));
    }
    if (reads === undefined && answers === undefined && !throws && !awaits) return undefined;
    return { params: params.length, body, reads, answer, gives: answers, awaits, throws };
  }

  // `Promise.resolve(v)` and `Promise.reject(e)`, rewritten as the prelude's async functions
  // giving v or throwing e. Each gives the T it is written with or meets; a rejected one with
  // neither gives nothing.
  /** @throws {CompileError} */
  private promiseSettled(this: Mut<this>, e: Ref<Call>, name: "resolve" | "reject"): Call {
    if (e.args.length > 1 || (e.args.length > 0 && e.args[0]!.kind === "spread")) throw new CompileError("E0305", `'Promise.${name}' takes ${name === "resolve" ? "the value it gives" : "the error it throws"}`, e.start, e.end);
    if (e.typeArgs.length > 1) throw new CompileError("E0305", `'Promise.${name}' takes one type argument, what it gives`, e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    const promised = expected === undefined ? undefined : this.promiseMet(expected);
    const met = promised !== undefined ? promised : this.ctx.exprsState.awaitedAs.get(e);
    const written = e.typeArgs.length > 0 ? this.ctx.resolveType(e.typeArgs[0]!) : undefined;
    if (name === "resolve") {
      const gives = written !== undefined ? written : e.args.length === 0 ? "void" : met;
      if (gives === "void" && e.args.length > 0) throw new CompileError("E0305", "a 'Promise<void>' gives nothing, so 'Promise.resolve' takes no value for it", e.args[0]!.start, e.args[0]!.end);
      if (gives !== "void" && e.args.length === 0) throw new CompileError("E0305", `'Promise.resolve' takes the value it gives, of type '${this.ctx.typing().show(gives!)}'`, e.start, e.end);
      const given = e.args.length > 0 ? this.value(e.args[0]!) : undefined;
      const r = this.recOf(given);
      if (r !== undefined && (r.kind === "future" || r.kind === "handle" || (r.kind === "dyn" && this.ctx.typing().promiseElement(r.of) !== undefined))) {
        throw new CompileError("E0305", "'Promise.resolve' of a Promise would hold one Promise inside another, which Fish doesn't flatten; await it first, or use the Promise itself", e.args[0]!.start, e.args[0]!.end);
      }
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? "promise resolve void" : "promise resolve", start: e.start, end: e.end };
      let typeArgs: TypeNode[] = [];
      if (gives !== "void" && gives !== undefined) typeArgs.push(this.presetNode(gives, e));
      return this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    }
    if (e.args.length === 0) throw new CompileError("E0305", "'Promise.reject' takes the error it throws, as in 'Promise.reject(new Error(\"failed\"))'", e.start, e.end);
    const gives = written !== undefined ? written : met !== undefined ? met : "void";
    const reason = this.value(e.args[0]!);
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? "promise reject void" : "promise reject", start: e.start, end: e.end };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    const widened = this.ctx.typing().widenLet(reason);
    typeArgs.push(this.presetNode(widened, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void") tables.promiseVariants.setId(made.id, { name: "promise reject", typeArgs: cloneTypeNodes(made.typeArgs) });
    return made;
  }

  // The std `AbortError` class, which aborted work throws.
  private abortError(this: Mut<this>): Type {
    return this.ctx.view().arenas.classOf(this.ctx.classes().get("AbortError")!).type;
  }

  // Whether a value passes where a JS shape is wanted: a handle of a shape with its fields, or a
  // Fish value with them, converted; methods only a handle has.
  private takesShape(this: Mut<this>, from: Type, shape: InterfaceType | ObjectType): boolean {
    return this.missingField(from, shape) === undefined;
  }

  // Why a value doesn't pass where a JS shape is wanted, said of the first field that fails.
  private missingField(this: Mut<this>, from: Type, shape: InterfaceType | ObjectType): string | undefined {
    // A borrowed handle is the handle, counted again where it goes.
    if (this.isRefType(from) && (this.ctx.typing().jsShape(this.ctx.typing().rec(from).to) !== undefined)) from = this.ctx.typing().rec(from).to;
    // A package's interface met inside a handle's shape is that handle's, as a JsValue of it is.
    const own: InterfaceType | ObjectType | undefined = this.ctx.typing().jsShape(from) ?? (this.isInterface(from) ? from : undefined);
    if (own === shape) return undefined;
    // A pair of types met again while it is compared: handles' shapes referring to themselves
    // fit; a Fish type referring to itself has no value JS could take yet. Object types are
    // interned, so a nested value of another type is a pair of its own.
    const source: Type = own !== undefined ? own : from;
    const pairs = this.ctx.exprsState.comparing.get(source);
    if (pairs !== undefined && pairs.has(shape)) return own !== undefined ? undefined : `'${this.ctx.typing().show(from)}' refers to itself, which can't cross between Fish and JS yet`;
    if (!this.ctx.exprsState.comparing.has(source)) this.ctx.exprsState.comparing.set(source, new TypeSet<Type>());
    this.ctx.exprsState.comparing.get(source)!.add(shape);
    try {
      return this.shapeMisses(from, own, shape);
    } finally {
      this.ctx.exprsState.comparing.get(source)!.delete(shape);
    }
  }

  private isInterface(t: Type): t is InterfaceType {
    return this.kindOf(t) === "interface";
  }

  private shapeMisses(this: Mut<this>, from: Type, own: InterfaceType | ObjectType | undefined, shape: InterfaceType | ObjectType): string | undefined {
    const kind = this.kindOf(from);
    const source: Type | undefined = own !== undefined ? own : (kind === "object" || kind === "class") && !this.ctx.typing().isTuple(from) ? from : undefined;
    if (source === undefined) return `a '${this.ctx.typing().show(from)}' isn't an object`;
    if (own === undefined && this.isInterface(shape) && this.ctx.typing().rec(shape).methods.length > 0) return `its methods come only with a value JS made`;
    // A handle of another shape has the methods this one declares, by name and types.
    if (own !== undefined && this.isInterface(shape)) {
      const wanted = this.ctx.typing().rec(shape).methods.slice();
      const methods: Method[] = this.isInterface(own) ? this.ctx.typing().rec(own).methods.slice() : [];
      for (const m of wanted) {
        let fits = false;
        for (const n of methods) if (!fits && n.name === m.name && this.jsMethodFits(n, m)) fits = true;
        if (fits) continue;
        let named = false;
        for (const n of methods) if (n.name === m.name) named = true;
        return named ? `method '${m.name}' takes or gives other types` : `property '${m.name}' is missing`;
      }
    }
    // A member Fish couldn't type that the shape declares is one only a handle of it has.
    let aside: string[] = [];
    if (this.isInterface(shape)) {
      const held = this.ctx.tables().typing.jsUntyped.get(shape);
      const optional = this.ctx.tables().typing.jsOptional.get(shape);
      if (held !== undefined) for (const n of held.keys()) if (optional === undefined || !optional.has(n)) aside.push(n);
    }
    let unseen: string | undefined = undefined;
    if (own !== undefined && this.isInterface(own)) {
      const kept = this.ctx.tables().typing.jsUntyped.get(own);
      for (const n of aside) if (unseen === undefined && (kept === undefined || !kept.has(n))) unseen = n;
    } else if (aside.length > 0) unseen = aside[0]!;
    if (unseen !== undefined) return unseen.startsWith("[") ? `its ${unseen === "[index]" ? "index" : "call"} signature comes only with a value JS made` : `property '${unseen}' is missing`;
    // A Fish class's private fields stay its own.
    let fields: Field[] = [];
    if (typeof source !== "string") {
      const r = this.ctx.typing().rec(source);
      for (const g of r.fields) if (r.kind !== "class" || g.access === undefined || g.access === "public") fields.push({ ...g });
    }
    const wantedFields = this.ctx.typing().rec(shape).fields.slice();
    for (const f of wantedFields) {
      let found: Field | undefined = undefined;
      for (const g of fields) if (found === undefined && g.name === f.name) found = { ...g };
      if (found === undefined) {
        if (this.ctx.typing().isOption(f.type)) continue;
        return `property '${f.name}' is missing`;
      }
      if (!this.passesJs(found.type, f.type)) return `property '${f.name}' is a '${this.ctx.typing().show(found.type)}', not a '${this.ctx.typing().show(f.type)}'`;
      const why = own !== undefined ? undefined : this.ctx.typing().uncrossable(found.type);
      if (why !== undefined && why !== "") return `property '${f.name}' is a '${this.ctx.typing().show(found.type)}', which can't cross between Fish and JS yet: ${why}`;
    }
    return undefined;
  }

  // Whether a handle's method `a` fits a wanted one `b` as TypeScript's do: it may take fewer
  // parameters, an extra one of its own is optional, the wanted one's arguments pass for those it
  // has, and what it gives passes for what is wanted; a generic one is matched by its parameters'
  // count.
  private jsMethodFits(this: Mut<this>, a: Ref<Method>, b: Ref<Method>): boolean {
    for (let i: usize = b.params.length; i < a.params.length; i++) if (!this.ctx.typing().isOption(a.params[i]!)) return false;
    if (a.generic !== undefined || b.generic !== undefined) return a.params.length === b.params.length;
    for (let i: usize = 0; i < a.params.length && i < b.params.length; i++) if (!this.passesJs(b.params[i]!, a.params[i]!)) return false;
    return b.returns === "void" || this.passesJs(a.returns, b.returns);
  }

  // Whether a value passes where a package declares a type: as it fits it, or as a value JS takes
  // for it, inside unions and arrays too.
  private passesJs(this: Mut<this>, from: Type, to: Type): boolean {
    // A pair met again while it is compared: a handle referring to itself fits, as in
    // `with(o: R): R`; a Fish value referring to itself has no value JS could take yet.
    const key = `${this.ctx.typing().keyId(from)} ${this.ctx.typing().keyId(to)}`;
    if (this.ctx.exprsState.passing.has(key)) {
      return this.handleHeld(from);
    }
    this.ctx.exprsState.passing.add(key);
    try {
      return this.passesJsOnce(from, to);
    } finally {
      this.ctx.exprsState.passing.delete(key);
    }
  }
  // Whether a value is a package's handle, or arrays and unions of them: inside a handle's shape
  // its fields are the package's interfaces themselves, which no Fish value is typed as.
  private handleHeld(this: Mut<this>, t: Type): boolean {
    const held = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    if (held === "null") return true;
    if (this.ctx.typing().jsShape(held) !== undefined || this.isInterface(held)) return true;
    const r = this.recOf(held);
    if (r?.kind === "array") return this.handleHeld(r.element);
    if (r?.kind === "union") return r.members.every((m) => this.handleHeld(m));
    return false;
  }
  private passesJsOnce(this: Mut<this>, from: Type, to: Type): boolean {
    const referred = this.isRefType(from) ? this.recOf(this.ctx.typing().rec(from).to) : undefined;
    if (this.isRefType(from) && referred?.kind === "block" && referred.which === "JsValue") from = this.ctx.typing().rec(from).to;
    if (this.ctx.tables().typing.fits(from, to)) return true;
    // An integer is a number in JS, as a literal in an object for one is written.
    // ponytail: past 2^53 an integer loses precision, as it would in JS; refuse if that matters
    if (isInteger(from) && to === "f64") return true;
    const source = this.recOf(from);
    if (source?.kind === "union") return source.members.every((m) => this.passesJs(m, to));
    if (typeof to === "string") return false;
    const r = this.ctx.typing().rec(to);
    if (r.kind === "union") return r.members.some((m) => this.passesJs(from, m));
    if (r.kind === "array") return source?.kind === "array" && this.passesJs(source.element, r.element);
    // A nested object becomes a new JS object as the one holding it does, so it takes a Fish value
    // of its shape the same way.
    const shape = this.ctx.typing().jsShape(to) ?? (r.kind === "object" && (r.tuple === undefined) ? (to as ObjectType) : undefined);
    if ((shape !== undefined)) return this.takesShape(from, shape);
    return r.kind === "block" && r.which === "JsValue" && this.ctx.typing().uncrossable(from) === undefined;
  }

  // Whether a type holds a JS handle or an any, where Fish values of other types pass.
  private holdsJs(this: Mut<this>, t: Type): boolean {
    return this.ctx.typing().holdsPart(t, (u) => {
      const r = this.recOf(u);
      return r?.kind === "block" && r.which === "JsValue";
    });
  }

  // A shape's member Fish couldn't type, as the refusal of its declaration, noting this use.
  private untyped(this: Mut<this>, shape: InterfaceType | ObjectType | undefined, name: string, at: Ref<Span>): CompileError | undefined {
    if (shape === undefined || !this.isInterface(shape)) return undefined;
    const errors = this.ctx.tables().typing.jsUntyped.get(shape);
    const why = errors === undefined ? undefined : errors.get(name);
    if (why === undefined) return undefined;
    let out = why.clone();
    if (out.note !== undefined) return out;
    // The first use found is the one noted, each time the refusal is given.
    out.note = { message: `'${name}' is used here`, start: at.start, end: at.end };
    let noted = new Map<string, CompileError>();
    for (const [k, v] of errors!) noted.set(k, k === name ? out.clone() : v.clone());
    this.ctx.tables().typing.jsUntyped.set(shape, noted);
    return out;
  }

  // A type a handle's member gives or takes, refused when it can't cross between Fish and JS.
  /** @throws {CompileError} */
  private crossing(this: Mut<this>, t: Type, what: string, at: Ref<Span>): Type {
    // A generic body's definition holds placeholders, which each instance checks as what they are.
    if (this.ctx.typing().holdsPart(t, (p) => this.placeholder(p))) return t;
    const why = t === "void" ? undefined : this.ctx.typing().uncrossable(t);
    if ((why !== undefined)) throw new CompileError("E1005", `${what} '${this.ctx.typing().show(t)}', which can't cross between Fish and JS yet: ${why}`, at.start, at.end);
    return t;
  }

  // A JS handle's property, as its shape declares it, read from JS.
  /** @throws {CompileError} */
  private jsProperty(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): Type {
    if (this.ctx.typing().rec(t).of === "void") {
      if (this.ctx.exprsState.writing === e.id) throw new CompileError("E1005", "writing a JS value's properties isn't supported yet; a 'JsValue' is read with 'get'", e.start, e.end);
      if (["get", "at", "has"].includes(e.name)) throw new CompileError("E1005", `'${e.name}' is a method of a 'JsValue'; call it, as in '${this.placeText(e)}(...)'`, e.start, e.end);
      throw new CompileError("E1005", `a 'JsValue' could be anything, as an 'unknown' could, so it has no property '${e.name}' to use; read one with '${this.placeText(e.object)}.get("${e.name}")'`, e.start, e.end);
    }
    const shape = this.ctx.typing().jsShape(t);
    let found: Field | undefined = undefined;
    if (shape !== undefined) {
      const fields = this.ctx.typing().rec(shape).fields;
      for (const f of fields) if (found === undefined && f.name === e.name) found = { ...f };
    }
    if (found !== undefined) {
      this.ctx.tables().jsMembers.addId(e.id);
      // A callback or a Promise goes to JS when written, but Fish has no reading of one back.
      if (this.ctx.exprsState.writing !== e.id && this.keptByJsIn(found.type, false)) {
        const promise = this.keptByJsIn(found.type, true);
        throw new CompileError("E0801", `reading property '${e.name}' of '${this.ctx.typing().show(t)}' isn't supported yet: it holds a ${promise ? "Promise" : "function"}, which Fish can give JS but not read back`, e.start, e.end);
      }
      const view = this.ctx.tables().typing.jsView(found.type);
      const what = `property '${e.name}' of '${this.ctx.typing().show(t)}' is a`;
      return this.crossing(view, what, e);
    }
    const r = this.recOf(shape);
    let method = false;
    if (r !== undefined && r.kind === "interface") for (const m of r.methods) if (m.name === e.name) method = true;
    if (method) throw new CompileError("E0503", `'${e.name}' is a method of '${this.ctx.typing().show(t)}'; call it, as in '${this.placeText(e)}(...)'`, e.start, e.end);
    const why = this.untyped(shape, e.name, e);
    throw why !== undefined ? why : new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(t)}'`, e.start, e.end);
  }

  // Whether a type holds a callback or a Promise JS keeps, or with `promised` a Promise only.
  private keptByJsIn(this: Mut<this>, t: Type, promised: boolean): boolean {
    for (const u of this.ctx.typing().partsOf(t)) {
      if (typeof u === "string") continue;
      const r = this.ctx.typing().rec(u);
      if (r.kind !== "dyn" || !this.ctx.typing().keptByJs(u)) continue;
      if (!promised || this.ctx.typing().promiseElement(r.of) !== undefined) return true;
    }
    return false;
  }

  // `v.get(key)` and `v.at(i)` read a property or an element of a JsValue, and `v.has(key)` tests
  // for one.
  /** @throws {CompileError} */
  private jsAccessor(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const takes: Type | undefined = name === "get" || name === "has" ? "string" : name === "at" ? "i64" : undefined;
    if (takes === undefined) throw new CompileError("E1005", `a 'JsValue' has no method '${name}': its own are 'get', 'at' and 'has', and it is narrowed with 'typeof' to read it`, callee.start, callee.end);
    const what = takes === "i64" ? "an index, as an 'i64'" : "a key, as a 'string'";
    if (e.args.length !== 1) throw new CompileError("E0504", `'${name}' takes ${what}`, e.start, e.end);
    this.expect(e.args[0]!, takes);
    const given = this.value(e.args[0]!);
    const message = `'${name}' takes ${what}, not '${this.ctx.typing().show(given)}'`;
    this.coerce(e.args[0]!, given, takes, message);
    this.ctx.tables().jsAccessors.addId(e.id);
    return { type: name === "has" ? "boolean" : this.ctx.tables().typing.blockType("JsValue"), what: `'${name}'` };
  }

  // A JS handle's method, called with its declared parameters.
  /** @throws {CompileError} */
  private jsMethodCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): { type: Type; what: string } {
    if (this.ctx.typing().rec(t).of === "void") return this.jsAccessor(e, callee);
    const shape = this.ctx.typing().jsShape(t);
    const r = this.recOf(shape);
    let candidates: Method[] = [];
    let field = false;
    if (r !== undefined && r.kind === "interface") for (const m of r.methods) if (m.name === callee.name) candidates.push({ ...m });
    if (r !== undefined) for (const f of r.fields) if (f.name === callee.name) field = true;
    let method: Method | undefined = undefined;
    if (candidates.length > 1) {
      let signatures: Type[][] = [];
      let generic: boolean[] = [];
      for (const m of candidates) {
        let params: Type[] = [];
        for (const p of m.params) params.push(this.ctx.tables().typing.jsTakes(p));
        signatures.push(params);
        generic.push(m.generic !== undefined);
      }
      const k = this.jsSignature(e, signatures, generic, `'${callee.name}' of '${this.ctx.typing().show(t)}'`);
      method = { ...candidates[k]! };
    } else if (candidates.length === 1) method = candidates.pop();
    if (method === undefined) {
      const why = this.untyped(shape, callee.name, callee);
      throw why !== undefined ? why : new CompileError(field ? "E0503" : "E0502", field ? `'${callee.name}' is a property of '${this.ctx.typing().show(t)}', not a method` : `property '${shownName(callee.name)}' does not exist on type '${this.ctx.typing().show(t)}'`, callee.start, callee.end);
    }
    this.ctx.tables().jsMethods.addId(e.id);
    // A generic one is typed for the call's type arguments, written or inferred.
    if (method.generic !== undefined) {
      // An optional parameter left out is undefined, as JS gives it.
      let nulls: Expr[] = [];
      for (let i: usize = e.args.length; i < method.params.length && this.ctx.typing().isOption(method.params[i]!); i++) nulls.push({ id: nextId(this.ctx.tables().ids), kind: "null", start: e.end, end: e.end });
      if (nulls.length === 0) return this.jsGenericCall(e, callee.name, t, method);
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      while (nulls.length > 0) args.push(nulls.shift()!);
      const made = this.replacedCall(e, { ...callNode(e), args });
      return this.jsGenericCall(made, callee.name, t, method);
    }
    // A callback or a Promise it takes is one JS keeps, and an object type a JS object's shape.
    let params: Type[] = [];
    for (const p of method.params) params.push(this.ctx.tables().typing.jsTakes(p));
    const takes = `'${callee.name}' of '${this.ctx.typing().show(t)}' takes a`;
    for (const p of params) this.crossing(p, takes, e);
    this.jsArgs(e, params, method.optional !== undefined ? method.optional : []);
    const returns = method.returns === "void" ? "void" : this.ctx.tables().typing.jsView(method.returns);
    const gives = `'${callee.name}' of '${this.ctx.typing().show(t)}' gives a`;
    return { type: this.crossing(returns, gives, e), what: `'${callee.name}'` };
  }

  // A JS handle's generic method, typed for the call's type arguments, written or inferred.
  /** @throws {CompileError} */
  private jsGenericCall(this: Mut<this>, e: Ref<Call>, name: string, t: BlockType, method: Method): { type: Type; what: string } {
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsOptionalOf.setId(e.id, method.optional !== undefined ? method.optional : []);
    const typed = this.familyCall(e, { generic: method.generic }, `'${name}'`);
    const given = `'${name}' of '${this.ctx.typing().show(t)}' is given a`;
    for (const a of e.args) {
      const at = this.ctx.held().types.get(a);
      this.crossing(at !== undefined ? at : "void", given, { start: a.start, end: a.end });
    }
    const returns = typed.type === "void" ? "void" : this.ctx.tables().typing.jsView(typed.type);
    const gives = `'${name}' of '${this.ctx.typing().show(t)}' gives a`;
    return { type: this.crossing(returns, gives, e), what: typed.what };
  }

  // Which of a package's method's signatures a call takes: the first, in the order declared, whose
  // parameters its arguments pass for, as TypeScript picks an overload. One with an arrow or a
  // spread takes the first, and a generic one is taken on the count of its arguments.
  /** @throws {CompileError} */
  private jsSignature(this: Mut<this>, e: Ref<Call>, signatures: Ref<Type[][]>, generic: Ref<boolean[]>, named: string): usize {
    for (const a of e.args) if (a.kind === "arrow" || a.kind === "spread") return 0;
    let given: Type[] = [];
    for (const a of e.args) given.push(this.value(a));
    let open = false;
    for (const t of given) {
      const parts = this.ctx.typing().partsOf(t);
      for (const p of parts) if (this.placeholder(p)) open = true;
    }
    for (let k: usize = 0; k < signatures.length; k++) {
      const params: Ref<Type[]> = signatures[k]!;
      let required = params.length;
      while (required > 0 && this.ctx.typing().isOption(params[required - 1]!)) required--;
      if (given.length < required || given.length > params.length) continue;
      let fits = true;
      if (!generic[k]! && !open) for (let i: usize = 0; i < given.length; i++) if (fits && !this.passesJs(given[i]!, params[i]!)) fits = false;
      if (fits) return k;
    }
    let shown: string[] = [];
    for (const params of signatures) {
      let parts: string[] = [];
      for (const p of params) parts.push(this.ctx.typing().show(p));
      shown.push(`(${parts.join(", ")})`);
    }
    let args: string[] = [];
    for (const t of given) args.push(this.ctx.typing().show(t));
    throw new CompileError("E0507", `no signature of ${named} takes (${args.join(", ")}); it takes ${shown.join(", ")}`, e.start, e.end);
  }

  // The signature of a package's function a call takes: the first, in the order declared, whose
  // parameters the arguments pass for; a generic one is taken on the count of its arguments.
  /** @throws {CompileError} */
  private jsOverload(this: Mut<this>, e: Ref<Call>, first: Ref<Body>): Body {
    let ids: BodyId[] = [first.bodyId];
    if (first.js !== undefined && first.js.overloads !== undefined) for (const f of first.js.overloads) ids.push(this.ctx.view().jsBodies.get(f)!);
    for (const a of e.args) if (a.kind === "arrow" || a.kind === "spread") return { ...first };
    let given: Type[] = [];
    for (const a of e.args) given.push(this.value(a));
    // In a generic body's definition an argument may be a placeholder: each instance picks again.
    let open = false;
    for (const t of given) {
      const parts = this.ctx.typing().partsOf(t);
      for (const p of parts) if (this.placeholder(p)) open = true;
    }
    for (const id of ids) if (this.jsFits(id, given, open)) return { ...this.ctx.view().arenas.bodyOf(id) };
    let shown: string[] = [];
    for (const id of ids) {
      const params = this.bodyParams(id);
      let parts: string[] = [];
      for (const p of params) {
        let type = "any";
        if (p.type !== undefined) {
          const t = this.ctx.resolveType(p.type);
          type = this.ctx.typing().show(t);
        }
        parts.push(`${patternName(p.pattern)}${p.optional ? "?" : ""}: ${type}`);
      }
      shown.push(`(${parts.join(", ")})`);
    }
    let args: string[] = [];
    for (const t of given) args.push(this.ctx.typing().show(t));
    throw new CompileError("E0507", `no signature of '${first.js!.name}' takes (${args.join(", ")}); it takes ${shown.join(", ")}`, e.start, e.end);
  }

  // Copies of a body's parameters, for reading while the checker changes.
  private bodyParams(this: Mut<this>, id: BodyId): Param[] {
    const body = this.ctx.view().arenas.bodyOf(id);
    let out: Param[] = [];
    for (const p of body.params) out.push(cloneParam(p));
    return out;
  }

  // Whether a package's signature takes arguments of these types.
  /** @throws {CompileError} */
  private jsFits(this: Mut<this>, id: BodyId, given: Ref<Type[]>, open: boolean): boolean {
    const params = this.bodyParams(id);
    const body = this.ctx.view().arenas.bodyOf(id);
    const generic = body.typeParams !== undefined && body.typeParams.length > 0;
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (given.length < required || (given.length > params.length && !restLast)) return false;
    if (generic || open) return true;
    for (let i: usize = 0; i < given.length; i++) {
      const j = i < params.length - 1 ? i : params.length - 1;
      const declared = params[j]!.type !== undefined ? this.ctx.resolveType(params[j]!.type!) : this.ctx.tables().typing.blockType("JsValue");
      const to = params[j]!.optional ? this.ctx.tables().typing.unionType([declared, "null"]) : declared;
      if (!this.passesJs(given[i]!, to)) return false;
    }
    return true;
  }

  // The overload a call takes: the first, in the order declared, whose parameters its arguments
  // pass for, as TypeScript picks one. A generic one is taken on the count of its arguments. A
  // tuple spread from a variable is its elements by now; an array's spread passes for a rest
  // parameter by its element type.
  /** @throws {CompileError} */
  private overload(this: Mut<this>, e: Ref<Call>, impl: Ref<Body>): Body {
    let given: (Type | undefined)[] = [];
    for (const a of e.args) given.push(a.kind === "arrow" ? undefined : a.kind === "spread" ? this.spreadElement(a.value) : this.tried(a));
    const ids = impl.overloads!.slice();
    for (const id of ids) if (this.overloadFits(e, id, given)) return { ...this.ctx.view().arenas.bodyOf(id) };
    let shown: string[] = [];
    for (const id of ids) {
      const types = this.signatureTypes(id);
      const params = this.bodyParams(id);
      // A destructured parameter, named only to be passed on, shows as its type alone.
      let parts: string[] = [];
      for (let i: usize = 0; i < params.length; i++) {
        const name = patternName(params[i]!.pattern);
        const type = types !== undefined ? this.ctx.typing().show(types[i]!) : "_";
        parts.push(name.startsWith("argument ") ? type : `${params[i]!.rest ? "..." : ""}${name}${params[i]!.optional ? "?" : ""}: ${type}`);
      }
      const body = this.ctx.view().arenas.bodyOf(id);
      const node = body.returnType !== undefined ? cloneTypeNode(body.returnType) : undefined;
      let returns = "_";
      if (node !== undefined) {
        const t = this.ctx.resolveType(node);
        returns = this.ctx.typing().show(t);
      }
      shown.push(`(${parts.join(", ")}): ${returns}`);
    }
    let args: string[] = [];
    for (let i: usize = 0; i < given.length; i++) {
      const t = given[i];
      if (e.args[i]!.kind === "spread" && t !== undefined) {
        const array = this.ctx.tables().typing.arrayType(t);
        args.push(`...${this.ctx.typing().show(array)}`);
      } else if (e.args[i]!.kind === "spread") args.push("a spread");
      else args.push(t === undefined ? "a function" : this.ctx.typing().show(t));
    }
    throw new CompileError("E0507", `no overload of '${writtenAs(impl.name)}' takes (${args.join(", ")}); its overloads are ${shown.join(", ")}`, e.start, e.end);
  }

  // Whether an overload's parameters take a call's arguments.
  /** @throws {CompileError} */
  private overloadFits(this: Mut<this>, e: Ref<Call>, id: BodyId, given: Ref<(Type | undefined)[]>): boolean {
    const params = this.bodyParams(id);
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (e.args.length < required || (e.args.length > params.length && !restLast)) return false;
    // A spread fills the rest parameter, so it comes no earlier than it.
    for (let i: usize = 0; i < e.args.length; i++) if (e.args[i]!.kind === "spread" && (!restLast || i + 1 < params.length)) return false;
    const types = this.signatureTypes(id);
    if (types === undefined) return true;
    for (let i: usize = 0; i < e.args.length; i++) {
      const t = i < types.length - 1 ? i : types.length - 1;
      const p = i < params.length - 1 ? i : params.length - 1;
      if (!this.passes(e.args[i]!, given[i], types[t]!, params[p]!)) return false;
    }
    return true;
  }

  // What an overload's body gives back: the implementation's value, as the members of its type the
  // signature's return type takes; codegen panics on any other.
  /** @throws {CompileError} */
  private narrowedReturn(this: Mut<this>, call: Ref<Expr>, node: Ref<TypeNode>): Type {
    const from = this.value(call);
    const to = this.ctx.resolveType(node);
    if (this.ctx.tables().typing.fits(from, to)) return from;
    const r = this.recOf(from);
    let kept: Type[] = [];
    if (r !== undefined && r.kind === "union") for (const m of r.members) if (this.ctx.tables().typing.fits(m, to)) kept.push(m);
    if (kept.length === 0 && this.ctx.tables().typing.fits(to, from)) throw new CompileError("E0410", `it returns '${this.ctx.typing().show(to)}', narrower than the implementation's '${this.ctx.typing().show(from)}', which isn't a union whose members it could be narrowed to; give the implementation a union return type, as in '${this.ctx.typing().show(to)} | ...'`, node.start, node.end);
    if (kept.length === 0) throw new CompileError("E0410", `this overload signature is not compatible with its implementation, which returns '${this.ctx.typing().show(from)}', never a '${this.ctx.typing().show(to)}'`, node.start, node.end);
    return kept.length === 1 ? kept[0]! : this.ctx.tables().typing.unionType(kept);
  }

  // The element type of an array spread as an argument, or nothing when it isn't an array.
  /** @throws {CompileError} */
  private spreadElement(this: Mut<this>, a: Ref<Expr>): Type | undefined {
    const t = this.tried(a);
    const held = this.heldBy(t);
    return held !== undefined && this.isArray(held) ? this.ctx.typing().rec(held).element : undefined;
  }

  // An argument's type before it meets a parameter, or nothing when it needs one to be typed.
  /** @throws {CompileError} */
  private tried(this: Mut<this>, a: Ref<Expr>): Type | undefined {
    try {
      return this.value(a);
    } catch (err) {
      if (err instanceof CompileError) return undefined;
      throw err;
    }
  }

  // A signature's parameter types, unless it is generic, when each call's instance decides them.
  /** @throws {CompileError} */
  private signatureTypes(this: Mut<this>, id: BodyId): Type[] | undefined {
    const body = this.ctx.view().arenas.bodyOf(id);
    let generic = false;
    if (body.typeParams !== undefined) for (const p of body.typeParams) if (!isLifetime(p)) generic = true;
    let optional: boolean[] = [];
    let rest: boolean[] = [];
    for (const p of body.params) {
      if (p.comptime) generic = true;
      optional.push(p.optional);
      rest.push(p.rest);
    }
    if (generic) return undefined;
    const bounds = this.ctx.implicitOf(id);
    // With an implicit parameter, an instance would check the signature's body against bounds,
    // so the others are read as declared.
    let known: Type[] = [];
    if (bounds.size > 0) known = this.ctx.members().paramTypesOf(id);
    else {
      const instance = this.ctx.instanceOf(id, undefined);
      known = this.ctx.paramTypes(instance);
    }
    let out: Type[] = [];
    for (let i: usize = 0; i < optional.length; i++) {
      const bound = bounds.get(i);
      const t = bound !== undefined ? bound : known[i]!;
      if (optional[i]!) out.push(this.ctx.tables().typing.unionType([t, "null"]));
      else if (rest[i]!) {
        const lowered = this.ctx.tables().typing.lower(t);
        const r = this.recOf(lowered);
        out.push(r !== undefined && r.kind === "array" ? r.element : t);
      } else out.push(t);
    }
    return out;
  }

  // Whether an argument passes for a parameter, as choosing an overload asks before the call
  // checks it against the one chosen.
  /** @throws {CompileError} */
  private passes(this: Mut<this>, a: Ref<Expr>, given: Type | undefined, to: Type, p: Ref<Param>): boolean {
    if (a.kind === "arrow") return this.arrowPasses(a, to);
    if (given === undefined) return true;
    if (this.ctx.tables().typing.fits(given, to)) return true;
    if (this.isRefType(to)) return this.passes(a, this.isRefType(given) ? this.ctx.typing().rec(given).to : given, this.ctx.typing().rec(to).to, p);
    if (this.isRefType(given)) return this.passes(a, this.ctx.typing().rec(given).to, to, p);
    const n = this.numberLiteral(a);
    if (typeof to === "string") {
      if (n === undefined || !isNumeric(to)) return false;
      if (isFloat(to)) return true;
      return typeof n === "bigint" && isInteger(to) && n >= range(to)[0] && n <= range(to)[1];
    }
    const r = this.ctx.typing().rec(to);
    if (r.kind === "union") {
      const members = r.members.slice();
      for (const m of members) if (this.passes(a, given, m, p)) return true;
      return false;
    }
    if (this.isInterface(to)) return unsatisfied(given, to, this.ctx.members(), { start: a.start, end: a.end }) === undefined;
    if (r.kind === "object" && a.kind === "object") return this.objectPasses(a, given, r.fields.slice(), p);
    if (r.kind === "literal") {
      if (a.kind === "string") return a.value === r.value;
      if (a.kind === "bool") return a.value === r.value;
      return n !== undefined && n === r.value;
    }
    return false;
  }

  // An object literal passes field by field, as TypeScript reads one, so `{ withFileTypes: true }`
  // takes the overload wanting `true` where its type alone, widened to boolean, takes none.
  /** @throws {CompileError} */
  private objectPasses(this: Mut<this>, a: Ref<Extract<Expr, { kind: "object" }>>, given: Type, fields: Ref<Field[]>, p: Ref<Param>): boolean {
    const r = this.recOf(given);
    if (r === undefined || r.kind !== "object") return false;
    for (const prop of a.props) if (prop.kind !== "property") return false;
    for (const f of fields) {
      const prop = a.props.find((q) => q.kind === "property" && q.key === f.name);
      const held = r.fields.find((g) => g.name === f.name);
      if (prop === undefined || prop.kind !== "property" || held === undefined) {
        if (f.optional === undefined) return false;
        continue;
      }
      if (!this.passes(prop.value, held.type, f.type, p)) return false;
    }
    return true;
  }

  // Whether an arrow passes for a function type: no more parameters than it takes, each one
  // written with a type taking what it is given. Without a function type, the call decides.
  /** @throws {CompileError} */
  private arrowPasses(this: Mut<this>, a: Ref<Extract<Expr, { kind: "arrow" }>>, to: Type): boolean {
    const r = this.recOf(to);
    if (r !== undefined && r.kind === "union") {
      const members = r.members.slice();
      for (const m of members) if (this.arrowPasses(a, m)) return true;
      return false;
    }
    if (r === undefined || r.kind !== "function" || r.generic !== undefined) return true;
    const takes = r.params.slice();
    if (a.params.length > takes.length) return false;
    for (let i: usize = 0; i < a.params.length; i++) {
      if (a.params[i]!.type === undefined) continue;
      const written = this.tryType(a.params[i]!.type!);
      if (written !== undefined && !this.ctx.tables().typing.fits(takes[i]!, written)) return false;
    }
    return true;
  }

  /** @throws {CompileError} */
  private tryType(this: Mut<this>, t: Ref<TypeNode>): Type | undefined {
    try {
      return this.ctx.resolveType(t);
    } catch (err) {
      if (err instanceof CompileError) return undefined;
      throw err;
    }
  }

  // A numeric literal's value, negated or not: a bigint for an integer, a number for a float.
  private numberLiteral(a: Ref<Expr>): bigint | f64 | undefined {
    if (a.kind === "int") return a.value;
    if (a.kind === "float") return a.value;
    if (a.kind === "unary" && a.op === "-") {
      const n = this.numberLiteral(a.operand);
      if (typeof n === "bigint") return -n;
      return n === undefined ? undefined : -n;
    }
    return undefined;
  }

  // A call's arguments against a JS declaration's parameters: a trailing Option may be left out,
  // as an optional parameter.
  /** @throws {CompileError} */
  private jsArgs(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>, params: Ref<Type[]>, optional: boolean[]): void {
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsOptionalOf.setId(e.id, optional);
    const count = argCount(e);
    let required = params.length;
    while (required > 0 && this.ctx.typing().isOption(params[required - 1]!)) required--;
    if (count < required || count > params.length) {
      const expected = required === params.length ? `${required}` : `${required}-${params.length}`;
      throw new CompileError("E0501", `expected ${expected} argument${expected === "1" ? "" : "s"}, but got ${count}`, e.start, e.end);
    }
    for (let i: usize = 0; i < count; i++) this.jsArg(e.kind === "call" ? e.args[i]! : e.args![i]!, params[i]!);
  }

  // An argument given to a JS declaration's parameter.
  /** @throws {CompileError} */
  private jsArg(this: Mut<this>, a: Ref<Expr>, param: Type): void {
    if (a.kind === "spread") throw new CompileError("E1005", "spreading arguments into a package's functions isn't supported yet", a.start, a.end);
    this.expect(a, param);
    const given = this.value(a);
    this.coerceAs(a, given, param, "argument of type ", " is not assignable to parameter of type ", "");
    this.givenToJs(a, given);
  }

  // A value given to JS, which the call or write converts: refused when it has no JS form.
  /** @throws {CompileError} */
  private givenToJs(this: Mut<this>, a: Ref<Expr>, written: Type): void {
    this.ctx.tables().jsGiven.addId(a.id);
    // A type parameter is what it stands for in this instance.
    let given = written;
    while (true) {
      const r = this.recOf(given);
      if (r === undefined || r.kind !== "param" || r.concrete === undefined) break;
      given = r.concrete;
    }
    // A callback given to JS is kept by JS, which may call it later from whichever task calls
    // into JS next, so what it holds goes with it to any thread.
    // A future given to JS is a promise, running as a task from when it is given.
    const kind = this.kindOf(given);
    if (kind === "future" || kind === "handle") {
      if (!this.ctx.st.async) throw new CompileError("E1005", "a Promise given to JS starts running as a task when it is given, so it is given only inside an 'async' function", a.start, a.end);
      const blocker = this.unsent(given);
      if (blocker !== undefined) throw new CompileError("E1005", `a Promise given to JS runs as a task of its own, so it must own everything it uses; it holds a '${this.ctx.typing().show(blocker)}'`, a.start, a.end);
      return;
    }
    if (kind === "closure" || kind === "function" || kind === "dyn") {
      const blocker = this.unsent(given);
      if (blocker !== undefined) throw new CompileError("E1005", `a callback given to JS must own everything it uses, as JS may keep it and call it from another task; it holds a '${this.ctx.typing().show(blocker)}'`, a.start, a.end);
      return;
    }
    // JS keeps a callback or a future, so one only borrowed here can't be given; one inside
    // another value would be dropped by Fish as well as kept by JS.
    if (this.isRefType(given) && this.ctx.typing().keptByJs(this.ctx.typing().rec(given).to)) throw new CompileError("E1005", "JS keeps a callback or a Promise given to it, so it is given owned, not borrowed; give it a clone, or take it owned", a.start, a.end);
    const parts = this.ctx.typing().partsOf(given);
    let inside = false;
    let open = false;
    for (const u of parts) {
      if (u !== given && this.ctx.typing().keptByJs(u)) inside = true;
      if (this.placeholder(u)) open = true;
    }
    if (inside) throw new CompileError("E1005", "a callback or a Promise inside another value isn't supported yet; give it to JS on its own", a.start, a.end);
    if (!open && !this.ctx.typing().jsConverts(given)) throw new CompileError("E1005", `a '${this.ctx.typing().show(given)}' has no JS form yet, so it can't be given to JS`, a.start, a.end);
  }

  // A package's declared parameters as Fish types: an optional one is an Option.
  /** @throws {CompileError} */
  private jsParams(this: Mut<this>, params: Ref<Param[]>): Type[] {
    let out: Type[] = [];
    for (const p of params) {
      const written = p.type !== undefined ? this.ctx.resolveType(p.type) : this.ctx.tables().typing.blockType("JsValue");
      const declared = this.ctx.tables().typing.jsTakes(written);
      out.push(p.optional ? this.ctx.tables().typing.unionType([declared, "null"]) : declared);
    }
    return out;
  }

  // `new C(...)` of a package's class: its constructor's parameters, giving a handle.
  /** @throws {CompileError} */
  private jsNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, c: Ref<Interface>): Type {
    if (c.typeParams.length > 0) throw unsupported("generic classes of a package", e);
    // A class without its own constructor takes its base's, as in JS.
    let constructor: Param[] = [];
    let found = false;
    if (c.jsClass !== undefined && c.jsClass.constructors.length > 0) {
      for (const p of c.jsClass.constructors[0]!) constructor.push(cloneParam(p));
      found = true;
    }
    if (!found) for (const name of this.jsBases(c)) {
      const k = this.ctx.view().jsClasses.get(name)!;
      if (found || k.jsClass === undefined || k.jsClass.constructors.length === 0) continue;
      for (const p of k.jsClass.constructors[0]!) constructor.push(cloneParam(p));
      found = true;
    }
    const params = this.jsParams(constructor);
    const takes = `'${c.name}''s constructor takes a`;
    for (const p of params) this.crossing(p, takes, e);
    let optional: boolean[] = [];
    for (const p of constructor) optional.push(p.optional);
    this.jsArgs(e, params, optional);
    this.ctx.tables().jsNews.setId(e.id, cloneJsName(c.js!));
    const refId = nextId(this.ctx.tables().ids);
    return this.ctx.resolveType({ id: refId, kind: "ref", name: c.name, args: [], start: e.start, end: e.end });
  }

  // The names of the classes a package's class extends, nearest first: it inherits its bases'
  // statics, as in JS.
  private jsBases(this: Mut<this>, c: Ref<Interface>): string[] {
    let names: string[] = [];
    let at = c.extends.length > 0 ? refName(c.extends[0]!) : undefined;
    while (at !== undefined) {
      const base = this.ctx.view().jsClasses.get(at);
      if (base === undefined || base.id === c.id || names.includes(at)) return names;
      names.push(at);
      at = base.extends.length > 0 ? refName(base.extends[0]!) : undefined;
    }
    return names;
  }

  // A property or method of an `unknown`, which has none until a check says what it holds.
  private unnarrowed(e: Ref<Extract<Expr, { kind: "member" }>>): CompileError {
    return new CompileError("E0502", `an 'unknown' could hold anything, so it has no property '${shownName(e.name)}' until it is narrowed; check what it holds first, with 'typeof', 'instanceof' or a type predicate`, e.start, e.end);
  }

  // A package's class's static member: a property read, or a method called.
  /** @throws {CompileError} */
  private jsStatic(this: Mut<this>, c: Ref<Interface>, name: string, at: Ref<Expr>): TypeMember {
    let all = this.jsStatics(c, name, at);
    return all.shift()!;
  }

  // Every signature of a package's class's static member, in the order declared, from the class
  // nearest that declares it.
  /** @throws {CompileError} */
  private jsStatics(this: Mut<this>, c: Ref<Interface>, name: string, at: Ref<Expr>): TypeMember[] {
    let found: TypeMember[] = [];
    if (c.jsClass !== undefined) for (const m of c.jsClass.statics) if (memberName(m) === name) found.push(cloneTypeMember(m));
    if (found.length === 0) for (const base of this.jsBases(c)) {
      const k = this.ctx.view().jsClasses.get(base)!;
      if (found.length === 0 && k.jsClass !== undefined) for (const m of k.jsClass.statics) if (memberName(m) === name) found.push(cloneTypeMember(m));
    }
    if (found.length === 0) throw new CompileError("E0502", `property '${name}' does not exist on '${c.name}'`, at.start, at.end);
    this.ctx.tables().jsStatics.setId(at.id, cloneJsName(c.js!));
    return found;
  }

  // `c.signal` on a controller, another handle to its signal, and `signal.aborted`, whether
  // its controller has aborted: values computed by the runtime, not fields.
  /** @throws {CompileError} */
  private blockProperty(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): Type {
    if (this.linked(e)) throw unsupported(`optional chains through '${this.ctx.typing().rec(t).which}' values`, e);
    this.ctx.tables().computed.addId(e.id);
    if (this.ctx.typing().rec(t).which === "JsValue") return this.jsProperty(e, t);
    if (this.ctx.typing().rec(t).which === "AbortController" && e.name === "signal") return this.ctx.tables().typing.blockType("AbortSignal");
    if (this.ctx.typing().rec(t).which === "AbortSignal" && e.name === "aborted") return "boolean";
    if (this.ctx.typing().rec(t).which === "AbortSignal" && e.name === "reason") return this.ctx.tables().typing.unionType(["string", "null"]);
    if (this.ctx.typing().rec(t).which === "TaskGroup" && e.name === "signal") return this.ctx.tables().typing.blockType("AbortSignal");
    if ((this.ctx.typing().rec(t).which === "TcpListener" || this.ctx.typing().rec(t).which === "UdpSocket") && e.name === "port") return "i64";
    throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(t)}'`, e.start, e.end);
  }

  // `shared(v)`: v moved into a new counted block, of its type argument, the type expected of
  // it, or else v's own type.
  /** @throws {CompileError} */
  private sharedNew(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 1 || e.typeArgs.length > 1) throw new CompileError("E0504", "'shared' takes the value it starts with, as in 'shared({ hits: 0 })'", e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    let given: Type | undefined = undefined;
    if (e.typeArgs.length > 0) {
      const written = this.ctx.resolveType(e.typeArgs[0]!);
      given = this.ctx.tables().typing.heldArgument(written);
    } else if (expected !== undefined && typeof expected !== "string") {
      const r = this.ctx.typing().rec(expected);
      if (r.kind === "shared") given = r.of;
    }
    if (given !== undefined) this.expect(e.args[0]!, given);
    const t = this.value(e.args[0]!);
    let of: Type = t;
    if (given !== undefined) of = given;
    else {
      const widened = this.ctx.typing().widenLet(t);
      of = this.ctx.tables().typing.heldArgument(widened);
    }
    this.coerceAs(e.args[0]!, t, of, "argument of type ", " is not assignable to parameter of type ", "");
    return { type: shareable(this.ctx.tables().typing, of, e), what: "'shared'" };
  }

  // A shared value's `update`, a Lock's: the callback changes the value under the block's lock.
  /** @throws {CompileError} */
  private sharedCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: SharedType): { type: Type; what: string } {
    const which = this.ctx.typing().rec(t).which;
    const of = this.ctx.typing().rec(t).of;
    if (which === "Weak") return this.weakCall(e, callee, t);
    if (which === "Rc" && callee.name === "downgrade") {
      if (e.args.length > 0) throw new CompileError("E0504", "'downgrade' takes no arguments", e.start, e.end);
      return { type: this.ctx.tables().typing.sharedType(of, "Weak"), what: "'downgrade'" };
    }
    const inner = this.ctx.tables().typing.lowerKeepingBrands(of);
    let stored: Type | undefined = undefined;
    if (typeof inner !== "string") {
      const kind = this.ctx.typing().kindOf(inner);
      const f = kind === "object" || kind === "class" ? this.ctx.typing().field(inner, callee.name) : undefined;
      if (f !== undefined) stored = f.type;
    }
    if (stored !== undefined) {
      const lowered = this.ctx.tables().typing.lower(stored);
      if (this.isCallable(lowered) && this.isDyn(lowered)) return this.callableCall(e, callee, lowered);
    }
    if (which === "Rc" && callee.name === "read") {
      const lock = this.ctx.tables().typing.interiorType("RwLock", of);
      return this.lockCall(e, callee, lock, true, true);
    }
    if (which === "Rc" && this.isClassType(inner)) {
      const method = this.inheritedOf(inner, "methods", callee.name);
      if (method !== undefined) {
        const changes = method.self !== undefined && (method.self.mutable || method.self.owned === true);
        return this.rcMethod(e, callee, changes);
      }
    }
    if (callee.name !== "update") throw new CompileError("E0502", `'${which}' has no method '${callee.name}'; read its fields, change it with 'update', ${which === "Rc" ? "read it in place with 'read', share it again with 'clone', or reach it weakly with 'downgrade'" : "or share it again with 'clone'"}`, callee.start, callee.end);
    const lock = this.ctx.tables().typing.interiorType("Lock", of);
    return this.lockCall(e, callee, lock, true, which === "Rc");
  }

  private isDyn(t: Type): t is DynType {
    return this.kindOf(t) === "dyn";
  }

  private isClassType(t: Type): t is ClassType {
    return this.kindOf(t) === "class";
  }

  // `rc.m(args)` for a method that only reads: `rc.read((v) => v.m(args))`, so its call counts as
  // a read of the value, which nested reads may share and an update may not.
  /** @throws {CompileError} */
  private rcMethod(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, changes: boolean): { type: Type; what: string } {
    if (changes) {
      const object = this.bare(callee.object);
      const shown = this.placeText(object);
      throw new CompileError("E0304", `'${callee.name}' changes its object, so on an Rc it runs inside 'update', as in '${shown}.update((v) => v.${callee.name}(...))'`, callee.start, callee.end);
    }
    if (this.linked(callee)) throw unsupported("optional chains calling methods through an Rc", callee);
    const name = "rc value";
    const paramId = nextId(this.ctx.tables().ids);
    const pattern: Pattern = { id: nextId(this.ctx.tables().ids), kind: "ident", name, start: e.start, end: e.end };
    const param: Param = { id: paramId, pattern, type: undefined, optional: false, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false, start: e.start, end: e.end };
    const innerId = nextId(this.ctx.tables().ids);
    const calleeId = nextId(this.ctx.tables().ids);
    const object: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name, start: callee.object.start, end: callee.object.end };
    const member: Expr = { id: calleeId, kind: "member", object, name: callee.name, optional: callee.optional, start: callee.start, end: callee.end };
    const inner: Expr = { ...callNode(e), id: innerId, callee: member };
    const arrow: Expr = { id: nextId(this.ctx.tables().ids), kind: "arrow", move: false, async: false, typeParams: [], params: [param], returnType: undefined, body: inner, start: e.start, end: e.end };
    const reading: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(callee.object), name: "read", optional: callee.optional, start: callee.start, end: callee.end };
    const read = this.replacedCall(e, { ...callNode(e), callee: reading, args: [arrow], typeArgs: [] });
    return this.call(read);
  }

  // `Rc.ptrEq(a, b)`: whether two Rcs share one block, which `===` doesn't ask, since it
  // compares values. Each is borrowed for the test.
  /** @throws {CompileError} */
  private ptrEq(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name !== "ptrEq") throw new CompileError("E0502", `'Rc' has no '${callee.name}'; it has 'ptrEq', which tells whether two Rcs share one value`, callee.start, callee.end);
    if (callee.optional || e.optional) throw new CompileError("E0505", "'Rc' is always there, so 'Rc.ptrEq' is called without '?.'", e.start, e.end);
    if (e.args.length !== 2 || e.typeArgs.length > 0 || e.args.some((a) => a.kind === "spread")) throw new CompileError("E0504", "'Rc.ptrEq' takes the two Rcs to compare, as in 'Rc.ptrEq(a, b)'", e.start, e.end);
    const first = this.rcHeld(e.args[0]!);
    const second = this.rcHeld(e.args[1]!);
    if (first !== second) throw new CompileError("E0504", `'Rc.ptrEq' compares two Rcs of one type, not '${this.ctx.typing().show(this.ctx.held().types.get(e.args[0]!)!)}' and '${this.ctx.typing().show(this.ctx.held().types.get(e.args[1]!)!)}'`, e.start, e.end);
    return { type: "boolean", what: "'Rc.ptrEq'" };
  }

  // What an Rc given to `Rc.ptrEq` holds, the Rc borrowed for the test.
  /** @throws {CompileError} */
  private rcHeld(this: Mut<this>, a: Ref<Expr>): Type {
    const t = this.value(a);
    const to = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    const r = this.recOf(to);
    if (r === undefined || r.kind !== "shared" || r.which !== "Rc") throw new CompileError("E0504", `'Rc.ptrEq' compares two Rcs, not '${this.ctx.typing().show(t)}'`, a.start, a.end);
    const of = r.of;
    if (!this.isRefType(t)) {
      const lent = this.ctx.tables().typing.refType(t, false);
      this.coerce(a, t, lent, "");
    }
    return this.ctx.tables().typing.lower(of);
  }

  // `w.upgrade()`: an Rc of the value a Weak reaches while any Rc of it is left, or else null.
  /** @throws {CompileError} */
  private weakCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: SharedType): { type: Type; what: string } {
    if (callee.name !== "upgrade") throw new CompileError("E0502", `'Weak' has no method '${callee.name}'; reach its value with 'upgrade', which gives an 'Rc' or null, or copy it with 'clone'`, callee.start, callee.end);
    if (this.linked(callee)) throw unsupported("optional chains calling 'Weak' methods", callee);
    if (e.args.length > 0) throw new CompileError("E0504", "'upgrade' takes no arguments", e.start, e.end);
    const of = this.ctx.typing().rec(t).of;
    const rc = this.ctx.tables().typing.sharedType(of, "Rc");
    return { type: this.ctx.tables().typing.unionType([rc, "null"]), what: "'upgrade'" };
  }

  // `s.f` on a shared value: an interior-mutable field is borrowed where it lives, unlocked,
  // since it changes only through its own methods; any other is copied out under the lock.
  /** @throws {CompileError} */
  private sharedField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: SharedType): Type {
    if (this.linked(e)) throw unsupported("optional chains through shared values", e);
    const object = this.bare(e.object);
    const shown = this.placeText(object);
    if (this.ctx.typing().rec(t).which === "Weak") throw new CompileError("E0502", `a 'Weak' reaches its value only through 'upgrade()', which gives an 'Rc' while one is left, as in 'const p = ${shown}.upgrade()'`, e.start, e.end);
    const of = this.ctx.typing().rec(t).of;
    const inner = this.ctx.tables().typing.lowerKeepingBrands(of);
    if (this.isClassType(inner)) this.cls(inner);
    const kind = this.kindOf(inner);
    const found = typeof inner === "string" || kind === "closure" ? undefined : this.ctx.typing().field(inner, e.name);
    if (found === undefined) {
      const names = this.memberNames(inner);
      throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(t)}'${didYouMean(e.name, names)}`, e.start, e.end);
    }
    if (this.isClassType(inner)) {
      const declaring = this.declaring(inner, e.name);
      this.visible(found.access, declaring, e.name, { start: e.start, end: e.end });
    }
    // A Rust value is reached only under the lock, and a read here would copy its handle out.
    let rust: RustClass | undefined = undefined;
    const parts = this.ctx.typing().partsOf(found.type);
    for (const u of parts) if (rust === undefined) rust = rustClassOf(this.ctx.typing(), u);
    if (rust !== undefined) {
      throw new CompileError("E1004", `'${e.name}' holds a Rust '${rust.name}', which a shared value gives only inside 'update', as in 's.update((v) => v.${e.name}...)'`, e.start, e.end);
    }
    if (this.ctx.typing().holdsPart(found.type, (u) => this.ctx.typing().disposable(u))) {
      throw new CompileError("E0214", `'${e.name}' holds a value with a '[Symbol.dispose]' method, which reading it out of a shared value would copy; use it inside 'update', as in 's.update((v) => v.${e.name}...)'`, e.start, e.end);
    }
    if (!this.ctx.typing().interiorMutable(found.type)) this.ctx.copiesOut().addId(e.id);
    return found.type;
  }

  // `lock.update(v => ...)`: the callback changes what the lock holds while it is locked, and
  // gives what the callback gives; an RwLock's `read` lends it read-only, beside other readers.
  // A closure can't return a reference, so nothing it gives borrows from the value once the
  // lock is released.
  /** @throws {CompileError} */
  private lockCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType, sharing = false, counting = false): { type: Type; what: string } {
    const method = callee.name;
    const which = this.ctx.typing().rec(t).which;
    const trying = method === "tryLock" && !sharing;
    if (method !== "update" && !(method === "read" && which === "RwLock") && !trying) {
      const has = which === "RwLock" ? "'read' runs a callback with a read-only view of what it holds, 'update' with a mutable one, and 'tryLock' as 'update' does unless it would wait" : "'update' runs a callback with what it holds, and 'tryLock' does unless it would wait";
      throw new CompileError("E0502", `'${which}' has no method '${method}'; ${has}`, callee.start, callee.end);
    }
    if (this.linked(callee)) throw unsupported(`optional chains calling '${which}' methods`, callee);
    if (e.args.length !== 1) throw new CompileError("E0506", `'${method}' takes 1 argument, a callback like 'v => ...'`, e.start, e.end);
    if (e.args[0]!.kind !== "arrow") throw unsupported(`callbacks passed to '${method}' by name; write the arrow function in place`, e.args[0]!);
    const of = this.ctx.typing().rec(t).of;
    const kept = this.ctx.tables().typing.lowerKeepingBrands(of);
    const held = this.ctx.tables().typing.refType(kept, method !== "read");
    const signature = this.ctx.tables().typing.functionType(["value"], [held], "void");
    this.ctx.tables().typing.lockCallbacks.set(signature, method);
    if (sharing) this.ctx.tables().typing.sharedCallbacks.add(signature);
    if (counting) this.ctx.tables().typing.rcCallbacks.add(signature);
    this.expect(e.args[0]!, signature);
    const ran = this.lockCallback(method, held, e.args[0]!);
    return trying ? this.lockTried(ran.type, e.args[0]!) : ran;
  }

  // What 'tryLock' gives: null when the lock is held, as Rust's try_lock gives WouldBlock, or else
  // what its callback gave, or for a callback giving nothing, whether it ran.
  /** @throws {CompileError} */
  private lockTried(this: Mut<this>, returns: Type, callback: Ref<Expr>): { type: Type; what: string } {
    if (returns === "void") return { type: "boolean", what: "'tryLock'" };
    if (returns === "null" || this.ctx.typing().isOption(returns)) throw new CompileError("E0504", `'tryLock' gives null when the lock is held, so its callback can't give '${this.ctx.typing().show(returns)}', which a null from it would look the same as; wrap it, as in '{ value: ... }'`, callback.start, callback.end);
    return { type: this.ctx.tables().typing.unionType([returns, "null"]), what: "'tryLock'" };
  }

  // A lock's callback, passed a borrow of what the lock holds.
  /** @throws {CompileError} */
  private lockCallback(this: Mut<this>, method: string, held: Type, callback: Ref<Expr>): { type: Type; what: string } {
    const got = this.value(callback);
    const c = this.recOf(got);
    if (c === undefined || c.kind !== "closure" || c.params.length > 1) throw new CompileError("E0506", `'${method}' passes its callback a '${this.ctx.typing().show(held)}'`, callback.start, callback.end);
    const returns = c.returns;
    if (c.params.length > 0) {
      const written = c.params[0]!;
      if (callback.kind === "arrow" && callback.params.length > 0) this.passedExactly(method, held, written, callback.params[0]!, { start: callback.start, end: callback.end });
      else this.passedExactly(method, held, written, undefined, { start: callback.start, end: callback.end });
    }
    return { type: returns, what: `'${method}'` };
  }

  // `await p`: the future runs to completion, the async function stopping while it is pending,
  // and gives its value, or raises its error as a call would. It moves into the await.
  /** @throws {CompileError} */
  private awaited(this: Mut<this>, e: Ref<Extract<Expr, { kind: "unary" }>>): Type {
    const locked = this.ctx.st.locked;
    if (locked !== undefined && this.ctx.st.counting) throw new CompileError("E0304", `an Rc's '${locked}' callback can't 'await': the value stays marked as ${locked === "read" ? "read" : "changed"} until the callback returns, and code running meanwhile would find it so; finish the ${locked}, then await`, e.start, e.end);
    if (locked !== undefined && locked !== "") throw new CompileError("E0304", `'${locked}' holds its lock while the callback runs, so the callback can't 'await': every task needing the lock would wait too; finish the ${locked}, then await`, e.start, e.end);
    if (!this.ctx.st.async || this.ctx.st.syncMain) throw new CompileError("E0301", "'await' can only be used inside an 'async' function", e.start, e.end);
    if (!this.ctx.st.awaitable.has(e)) throw new CompileError("E0801", "'await' isn't supported here yet: past a '&&', '||', '??', '?:' or '?.', in a loop's condition or a match, or after a call or an assignment in the same statement; give its value a name first, as in 'const x = await ...;'", e.start, e.end);
    this.ctx.tables().awaitedNow.addId(e.operand.id);
    let t = this.value(e.operand);
    // Through a bound: in an instance, the concrete method's own future; in the definition, what
    // the bound's `Promise<T>` gives.
    const p = this.recOf(t);
    if (p !== undefined && p.kind === "param" && p.concrete !== undefined) t = p.concrete;
    const r = this.recOf(t);
    const promise = r !== undefined && r.kind === "param" ? r.bound : t;
    const described = promise !== undefined && this.kindOf(promise) === "interface" ? this.ctx.typing().promiseElement(promise) : undefined;
    if (described !== undefined && r !== undefined && (r.kind === "interface" || r.kind === "param")) return described;
    if (r !== undefined && (r.kind === "param" || r.kind === "interface")) throw unsupported("awaits of 'Promise<T>' parameters", e.operand);
    if (r !== undefined && r.kind === "dyn" && this.ctx.typing().promiseElement(r.of) !== undefined) return this.ctx.typing().promiseElement(r.of)!;
    if (r === undefined || (r.kind !== "future" && r.kind !== "handle")) throw new CompileError("E0305", `'await' needs a Promise, like an async function's call, not '${this.ctx.typing().show(t)}'`, e.operand.start, e.operand.end);
    const gives = r.gives;
    const throws = r.throws;
    if (throws !== undefined) this.ctx.raise(e, throws, "this Promise");
    return gives;
  }

  // `Promise.all`, `race`, `allSettled` and `any`: one future awaiting those in the list at once,
  // in this task. It is awaited where it is made, so the futures' borrows end with the await.
  /** @throws {CompileError} */
  private combined(this: Mut<this>, e: Ref<Call>, kind: Combiner): { type: Type; what: string } {
    const name = `'Promise.${kind}'`;
    if (e.optional) throw new CompileError("E0505", `${name} is always there, so it is called without '?.'`, e.start, e.end);
    if (!this.ctx.view().awaitedNow.has(e)) throw new CompileError("E0305", `${name} is awaited where it is called, as in 'await Promise.${kind}([a(), b()])'`, e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0305", `${name} takes an array of Promises, as in 'Promise.${kind}([a(), b()])'`, e.start, e.end);
    return this.combinedOf(e, e.args[0]!, kind, name);
  }

  /** @throws {CompileError} */
  private combinedOf(this: Mut<this>, e: Ref<Call>, list: Ref<Expr>, kind: Combiner, name: string): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    // An array of `Promise<T>` values gives a `T[]`, or for `race` a `T`.
    if (list.kind !== "array") {
      // Lowered, so one in a generic body keeps what its type parameters stand for.
      const read = this.value(list);
      const t = this.ctx.tables().typing.lower(read);
      const lr = this.recOf(t);
      const element = lr !== undefined && lr.kind === "array" ? lr.element : undefined;
      const er = this.recOf(element);
      if (er === undefined || er.kind !== "dyn" || this.ctx.typing().promiseElement(er.of) === undefined || !this.isArray(t)) throw new CompileError("E0305", `${name} takes an array of Promises, as in 'Promise.${kind}([a(), b()])' or a 'Promise<T>[]', not '${this.ctx.typing().show(t)}'`, list.start, list.end);
      this.ctx.tables().combinedCalls.addId(e.id);
      // Boxed futures throw nothing, so an `any` over them fails only when the array is empty,
      // with no errors, typed as null.
      const aggregate = kind === "any" ? this.aggregateOf("null", e) : undefined;
      const tables = this.ctx.tables();
      return { type: tables.typing.combinedFuture({ kind, futures: [], array: t, aggregate, at }), what: name };
    }
    if (list.elements.length === 0) throw new CompileError("E0305", `${name} needs a Promise to wait for${kind === "race" ? "; an empty race never settles" : ""}`, list.start, list.end);
    let futures: (FutureType | HandleType | DynType)[] = [];
    for (const x of list.elements) {
      if (x === undefined) throw new CompileError("E0305", `${name} takes each Promise written in the list`, list.start, list.end);
      futures.push(this.combinedPart(x, name));
    }
    // An `any` fails only when every future can, with all their errors.
    let thrown: Type[] = [];
    let every = true;
    for (const f of futures) {
      const r = this.ctx.typing().rec(f);
      const throws = r.kind !== "dyn" ? r.throws : undefined;
      if (throws !== undefined) thrown.push(throws);
      else every = false;
    }
    let aggregate: ClassType | undefined = undefined;
    if (kind === "any" && every) {
      const errors = this.ctx.tables().typing.unionType(thrown);
      aggregate = this.aggregateOf(errors, e);
    }
    const type = this.ctx.tables().typing.combinedFuture({ kind, futures, aggregate, at });
    this.ctx.tables().combinedCalls.addId(e.id);
    return { type, what: name };
  }

  // One Promise written in the list `Promise.all` and the others take.
  /** @throws {CompileError} */
  private combinedPart(this: Mut<this>, x: Ref<Expr>, name: string): FutureType | HandleType | DynType {
    if (x.kind === "spread") throw new CompileError("E0305", `${name} takes each Promise written in the list`, x.start, x.end);
    if (x.kind === "call" && x.callee.kind === "member" && x.callee.object.kind === "ident" && x.callee.object.name === "Promise" && COMBINERS.includes(x.callee.name) && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      throw new CompileError("E0305", `'Promise.${x.callee.name}' can't be in another Promise's list; give it an async function of its own, as in 'async function both() { return await Promise.all([...]); }', and put its call in the list`, x.start, x.end);
    }
    let t = this.value(x);
    const p = this.recOf(t);
    if (p !== undefined && p.kind === "param" && p.concrete !== undefined) t = p.concrete;
    const r = this.recOf(t);
    if (r !== undefined && r.kind === "dyn" && this.ctx.typing().promiseElement(r.of) !== undefined && this.isDyn(t)) return t;
    if (this.isFutureOrHandle(t)) return t;
    throw new CompileError("E0305", `${name} takes Promises, like an async function's call, not '${this.ctx.typing().show(t)}'`, x.start, x.end);
  }

  private isFutureOrHandle(t: Type): t is FutureType | HandleType {
    const kind = this.kindOf(t);
    return kind === "future" || kind === "handle";
  }

  // The prelude's `AggregateError<E>` for errors of type `E`.
  /** @throws {CompileError} */
  private aggregateOf(this: Mut<this>, errors: Type, at: Ref<Span>): ClassType {
    const none: TypeNode[] = [];
    const array = this.ctx.tables().typing.arrayType(errors);
    const made = this.ctx.construct("AggregateError", none, [array], at);
    return this.ctx.view().arenas.classOf(made!).type;
  }

  // What keeps a value from moving to another thread: a reference, which borrows from the
  // thread that made it, a raw pointer, which nothing checks, a Cell, which changes unlocked, or
  // an Rc or a Weak, whose counts do.
  private unsent(this: Mut<this>, t: Type): Type | undefined {
    let seen = new TypeSet<Type>();
    return this.unsentIn(t, seen);
  }

  private unsentIn(this: Mut<this>, t: Type, seen: Mut<TypeSet<Type>>): Type | undefined {
    // A type holding itself is looked into once.
    if (typeof t === "string" || seen.has(t)) return undefined;
    seen.add(t);
    const r = this.ctx.typing().rec(t);
    if (r.kind === "ref" || r.kind === "pointer" || (r.kind === "interior" && r.which === "Cell") || (r.kind === "shared" && r.which !== "shared") || (r.kind === "dyn" && this.ctx.tables().typing.borrowing.has(r.of))) return t;
    // A Rust type is Send, which the shim asserts.
    if ((rustClassOf(this.ctx.tables().typing, t) !== undefined)) return undefined;
    let parts: Type[] = [];
    if (r.kind === "interior") parts.push(r.of);
    else if (r.kind === "future" || r.kind === "generator") for (const f of r.params) parts.push(f.type);
    else if (r.kind === "union") for (const m of r.members) parts.push(m);
    else if (r.kind === "array" || r.kind === "fixed") parts.push(r.element);
    else if (r.kind === "map") {
      parts.push(r.key);
      parts.push(r.value);
    } else if (r.kind === "class" && r.base !== undefined) {
      parts.push(r.base);
      for (const f of r.fields) parts.push(f.type);
    } else for (const f of this.ctx.typing().fieldsOf(t)) parts.push(f.type);
    for (const part of parts) {
      const found = this.unsentIn(part, seen);
      if (found !== undefined) return found;
    }
    return undefined;
  }

  // `g.next()` runs a generator to its next `yield`, changing it, so it needs a place. An async
  // generator's gives a future borrowing it, awaited where it is made so the borrow ends there.
  /** @throws {CompileError} */
  private generatorCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, generator: Type, yields: Type, async = false): { type: Type; what: string } {
    const helpers = Object.keys(GENERATOR_HELPERS);
    if (!async && helpers.includes(callee.name)) return this.helperCall(e, callee, yields);
    if (!async && callee.name === "return") return this.generatorReturn(e, callee, generator, yields);
    if (callee.name !== "next") throw new CompileError("E0502", `generators have no method '${callee.name}' yet${didYouMean(callee.name, async ? ["next"] : ["next", "return", ...helpers])}`, callee.start, callee.end);
    if (async && !this.ctx.view().awaitedNow.has(e)) throw new CompileError("E0305", "an async generator's 'next()' is awaited where it is called, as in 'await g.next()'", e.start, e.end);
    if (this.linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    const sends = this.ctx.typing().generatorSends(generator);
    if (e.args.length > 0 && async) throw unsupported("values sent into an async generator's 'next'", e.args[0]!);
    if (e.args.length > 0 && sends === undefined) throw new CompileError("E0606", `this generator takes nothing through 'next'; to send it values, declare what it takes, as in 'Generator<${this.ctx.typing().show(yields)}, void, string>'`, e.args[0]!.start, e.args[0]!.end);
    if (e.args.length > 1) throw new CompileError("E0606", "'next' takes at most 1 argument, the value the generator's 'yield' gives", e.args[1]!.start, e.args[1]!.end);
    // Like JavaScript, `next()` with nothing sent is allowed; a `yield` whose value is used panics.
    if (e.args.length > 0 && sends !== undefined) {
      this.expect(e.args[0]!, sends);
      const t = this.value(e.args[0]!);
      if (this.ctx.typing().holdsRef(t)) throw unsupported("references sent into generators", e.args[0]!);
      this.coerceAs(e.args[0]!, t, sends, "argument of type ", " is not assignable to parameter of type ", "");
    }
    const held = this.ctx.held().types.get(callee.object)!;
    if (this.isRefType(held)) this.ctx.coercions().set(callee.object, generator);
    if (!this.place(callee.object)) throw new CompileError("E0212", "'next' changes its generator, so call it on a variable or a field", callee.start, callee.end);
    this.changeable(callee.object, "advance");
    const error = this.ctx.typing().generatorThrows(generator);
    if (!async && error !== undefined) this.ctx.raise(e, error, "'next'");
    if (!async) return { type: this.ctx.tables().typing.nextResult(yields, this.ctx.typing().generatorReturns(generator)), what: "'next'" };
    const g = this.recOf(generator);
    const concrete = g !== undefined && g.kind === "param" && g.concrete !== undefined ? g.concrete : generator;
    if (this.kindOf(concrete) === "generator") return { type: this.ctx.tables().typing.leafFuture("next", concrete), what: "'next'" };
    const result = this.ctx.tables().typing.nextResult(yields);
    return { type: this.ctx.tables().typing.promiseInterface(result), what: "'next'" };
  }

  // `g.return()` ends a generator where it stopped, running its `finally` blocks, and gives
  // `{ done: true }`. One returning a value would need that value passed back in.
  /** @throws {CompileError} */
  private generatorReturn(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, generator: Type, yields: Type): { type: Type; what: string } {
    if (this.linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    if (this.ctx.typing().generatorReturns(generator) !== undefined) throw unsupported("'return()' on a generator that returns a value", e);
    if (e.args.length > 0) throw new CompileError("E0606", "'return' here takes no argument: this generator returns no value", e.args[0]!.start, e.args[0]!.end);
    const held = this.ctx.held().types.get(callee.object)!;
    if (this.isRefType(held)) this.ctx.coercions().set(callee.object, generator);
    if (!this.place(callee.object)) throw new CompileError("E0212", "'return' ends its generator, so call it on a variable or a field", callee.start, callee.end);
    this.changeable(callee.object, "end");
    const error = this.ctx.typing().generatorThrows(generator);
    if (error !== undefined) this.ctx.raise(e, error, "'return'");
    return { type: this.ctx.tables().typing.nextResult(yields, undefined), what: "'return'" };
  }

  // The iterator helpers call std's generators and functions over the generator, which they take
  // over. `map`, `filter`, `take`, `drop` and `flatMap` give a generator that pulls from it only
  // when pulled; the rest run it at once. Callbacks get each value and its index, the predicates
  // a borrow of the value.
  /** @throws {CompileError} */
  private helperCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, yields: Type): { type: Type; what: string } {
    const name = callee.name;
    if (this.linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    if (this.isRefType(this.ctx.held().types.get(callee.object)!)) throw new CompileError("E0202", `'${name}' takes its generator over, and this one is borrowed; call it on a generator this code owns`, callee.object.start, callee.object.end);
    this.ctx.exprsState.once.add(callee.object.id);
    const counted = name === "take" || name === "drop";
    if (name === "toArray" ? e.args.length !== 0 : name === "reduce" ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) {
      const takes = name === "toArray" ? "no arguments" : counted ? "1 argument, a count" : name === "reduce" ? "a callback and an optional initial value" : "1 argument, a callback like 'x => ...'";
      throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    }
    if (name === "toArray") {
      const collect = this.stdHelper(name, "array collect", [cloneExpr(callee.object)], e);
      const made = this.ctx.tables().rewrites.replace(e, collect);
      return this.callMade(made);
    }
    if (counted) {
      const counting = this.stdHelper(name, "iter count", [cloneExpr(e.args[0]!)], e);
      const count = this.panicking(counting, `'${name}''s count can't be negative`, e);
      const helper = this.stdHelper(name, GENERATOR_HELPERS[name]!, [cloneExpr(callee.object), count], e);
      const made = this.ctx.tables().rewrites.replace(e, helper);
      return this.callMade(made);
    }
    // A declared function given by name becomes an arrow calling it, as for array methods.
    const made = this.namedFunction(e.args[0]!);
    if (made !== undefined) return this.helperNamed(e, callee, yields, made);
    return this.helperNamed(e, callee, yields, e.args[0]!);
  }

  // A call of one of std's helpers, shown as the method `name` in messages.
  private stdHelper(this: Mut<this>, name: string, helperName: string, args: Expr[], at: Ref<Span>): Expr {
    const id = nextId(this.ctx.tables().ids);
    return { id, kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: helperName, start: at.start, end: at.end }, args, typeArgs: [], optional: false, shown: name, start: at.start, end: at.end };
  }

  // A count or a fold that can't give a value panics at the call, with JavaScript's reason.
  private panicking(this: Mut<this>, expr: Expr, reason: string, at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "nonNull", expr, reason, start: at.start, end: at.end };
  }

  /** @throws {CompileError} */
  private helperNamed(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, yields: Type, callback: Ref<Expr>): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce";
    const lent = PREDICATES.has(name);
    const each = lent ? this.ctx.tables().typing.refType(yields, false) : yields;
    const init = e.args.length > 1 ? this.value(e.args[1]!) : undefined;
    const acc = !reducing ? undefined : init !== undefined ? this.ctx.typing().widenLet(init) : yields;
    if (e.args.length > 1) this.ctx.exprsState.once.add(e.args[1]!.id);
    const params: Type[] = acc !== undefined ? [acc, each, "i64"] : [each, "i64"];
    if (callback.kind === "arrow" && callback.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${acc !== undefined ? "the accumulator, " : ""}the value and its index`, callback.params[params.length]!.start, callback.params[params.length]!.end);
    }
    // std calls the callback with every argument, so an arrow leaving some out takes them under
    // names no program can write.
    if (callback.kind === "arrow" && callback.params.length < params.length) {
      const names = acc !== undefined ? ["accumulator", "value", "index"] : ["value", "index"];
      const at = { start: callback.start, end: callback.start };
      let all: Param[] = [];
      for (const p of callback.params) all.push(cloneParam(p));
      for (let i = callback.params.length; i < params.length; i++) {
        const id = nextId(this.ctx.tables().ids);
        all.push({ id, pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: `_ ${names[i]!}`, start: at.start, end: at.end }, type: undefined, optional: false, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false, start: at.start, end: at.end });
      }
      const widened = this.ctx.tables().rewrites.replace(callback, { ...callback, params: all });
      return this.helperWith(e, callee, yields, widened, params, acc);
    }
    return this.helperWith(e, callee, yields, callback, params, acc);
  }

  /** @throws {CompileError} */
  private helperWith(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, yields: Type, callback: Ref<Expr>, params: Ref<Type[]>, acc: Type | undefined): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce";
    const lent = PREDICATES.has(name);
    const names = acc !== undefined ? ["accumulator", "value", "index"] : ["value", "index"];
    // std lends a predicate even a value that copies; a function taking the copy reads it there.
    if (callback.kind === "arrow" && lent && this.ctx.typing().isCopy(yields) && callback.params.length > 0 && this.ctx.view().presetParams.get(callback.params[0]!) === yields) this.ctx.tables().presetParams.delete(callback.params[0]!);
    const signature = this.ctx.tables().typing.functionType(names, params.slice(), "void");
    this.expect(callback, signature);
    const called = this.value(callback);
    const c = this.recOf(called);
    this.ctx.exprsState.once.add(callback.id);
    if (c?.kind !== "closure") throw new CompileError("E0506", `'${name}' takes a callback like 'x => ...'`, callback.start, callback.end);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (callback.kind === "arrow" && i < callback.params.length) this.passedExactly(name, params[i]!, c.params[i]!, callback.params[i]!, { start: callback.start, end: callback.end }, i + 1 !== params.length);
      else this.passedExactly(name, params[i]!, c.params[i]!, undefined, { start: callback.start, end: callback.end }, i + 1 !== params.length);
    }
    this.runsOften(called as ClosureType, name, "its callback once per value", { start: callback.start, end: callback.end });
    const gives = c.returns;
    if (lent && gives !== "boolean") {
      throw new CompileError("E0506", `'${name}''s callback has to give a 'boolean', since Fish has no truthiness; this one gives '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    }
    if (acc !== undefined && !this.ctx.tables().typing.fits(gives, acc)) throw new CompileError("E0506", `'${name}''s callback gives the next accumulator, a '${this.ctx.typing().show(acc)}', but this one gives '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    if (name === "map" && (gives === "void" || this.ctx.typing().holdsRef(gives))) throw new CompileError("E0506", `'map''s callback has to give a value to keep, not '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
    let target = GENERATOR_HELPERS[name]!;
    if (name === "flatMap") {
      const lowered = this.ctx.tables().typing.lower(gives);
      if (this.ctx.typing().yieldsOf(lowered) !== undefined) target = "iter flat map generator";
      else if (!this.isArray(lowered)) throw new CompileError("E0506", `'flatMap''s callback gives a generator or an array for each value, whose values make up the result; this one gives '${this.ctx.typing().show(gives)}'`, callback.start, callback.end);
      else this.clonable(this.ctx.typing().rec(lowered as ArrayType).element, { start: callback.start, end: callback.end }, "flatMap");
    }
    const at = { start: e.start, end: e.end };
    if (reducing && e.args.length < 2) {
      // std gives the fold in a one-element tuple, or nothing when the generator was empty.
      const first = this.stdHelper(name, "iter reduce first", [cloneExpr(callee.object), cloneExpr(callback)], e);
      const folded = this.panicking(first, "reduce of empty generator with no initial value", e);
      const index: Expr = { id: nextId(this.ctx.tables().ids), kind: "int", value: 0n, start: at.start, end: at.end };
      const tables = this.ctx.tables();
      const read = tables.rewrites.replace(e, { id: 0, kind: "index", object: folded, index, optional: false, start: at.start, end: at.end });
      return { type: this.typeOf(read), what: "'reduce'" };
    }
    const args: Expr[] = e.args.length > 1 ? [cloneExpr(callee.object), cloneExpr(callback), cloneExpr(e.args[1]!)] : [cloneExpr(callee.object), cloneExpr(callback)];
    const helper = this.stdHelper(name, target, args, e);
    const made = this.ctx.tables().rewrites.replace(e, helper);
    return this.callMade(made);
  }

  // Whether an expression is an index into an array, a place inside it.
  private element(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.elementNow(now) : this.elementNow(given);
  }
  private elementNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    const object = this.ctx.held().types.get(e.object);
    if (object === undefined) return false;
    const held = this.isRefType(object) ? this.ctx.typing().rec(object).to : object;
    return this.isArray(held) || this.isFixed(held);
  }

  // A string read where a string's property or method is used: a literal becomes its string,
  // and a reference is read through. In an optional chain the chain reads the Option, and what
  // it holds, a string literal or a union of them, is read as a string.
  /** @throws {CompileError} */
  private text(this: Mut<this>, object: Ref<Expr>, type: Type, chained: boolean): void {
    const held = this.ctx.held().types.get(object);
    if (held !== undefined && this.isRefType(held)) this.ctx.coercions().set(object, "string");
    else if (type === "string") return;
    else if (chained && held !== undefined && this.ctx.typing().isOption(held)) this.ctx.coercions().set(object, "string");
    else this.coerce(object, type, "string", "");
  }

  // A member of a data-carrying enum: a variant, read on its own only when it holds nothing.
  // A generic enum's type arguments come from those written, then from the payload, then from
  // the type expected where the value goes.
  /** @throws {CompileError} */
  private variant(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, named: Ref<EnumInfo>, alone: boolean, given: Type[] = [], typeArgs: TypeNode[] = []): VariantType {
    const enumName = named.data!.name;
    const params = named.data!.params.slice();
    let payload: TypeNode[] = [];
    let member = false;
    let names: string[] = [];
    for (const m of named.data!.members) {
      names.push(m.name);
      if (member || m.name !== e.name) continue;
      member = true;
      if (m.payload !== undefined) payload = cloneTypeNodes(m.payload);
    }
    if (!member) throw new CompileError("E0502", `property '${e.name}' does not exist on enum '${enumName}'${didYouMean(e.name, names)}`, e.start, e.end);
    if (typeArgs.length > 0 && typeArgs.length !== params.length) {
      const n = params.length;
      throw new CompileError("E0707", `enum '${enumName}' takes ${n} type argument${n === 1 ? "" : "s"}`, e.start, e.end);
    }
    let bindings = new Map<string, Type>();
    const expected = typeArgs.length > 0 ? undefined : this.expectedVariant(e, named, given.slice());
    if (typeArgs.length > 0) for (let i: usize = 0; i < params.length; i++) bindings.set(params[i]!, this.ctx.resolveType(typeArgs[i]!));
    else if (expected !== undefined) {
      const args = this.ctx.typing().rec(expected).args.slice();
      for (let i: usize = 0; i < params.length; i++) bindings.set(params[i]!, args[i]!);
    } else {
      const unknown = new Set(params.slice());
      for (let i: usize = 0; i < payload.length && i < given.length; i++) {
        const widened = this.ctx.typing().widenLet(given[i]!);
        this.ctx.inferArgs(payload[i]!, widened, unknown, bindings, e);
      }
    }
    let missing: string | undefined = undefined;
    for (const p of params) if (missing === undefined && !bindings.has(p)) missing = p;
    if (missing !== undefined) {
      throw new CompileError("E0104", `can't tell what '${missing}' is for '${enumName}.${e.name}'; give it a declared type, like 'const x: ${enumName}<${params.join(", ")}> = ...' with real types`, e.start, e.end);
    }
    let args: Type[] = [];
    for (const p of params) args.push(bindings.get(p)!);
    const instance = this.ctx.enumInstance(enumName, args, e);
    const found = instance.variants.get(e.name)!;
    if (alone && this.ctx.typing().rec(found).fields.length > 0) throw new CompileError("E0503", `'${this.ctx.typing().rec(found).name}' holds ${this.ctx.typing().rec(found).fields.length === 1 ? "a value" : "values"}; build it with '${this.ctx.typing().rec(found).name}(...)'`, e.start, e.end);
    if (!alone && this.ctx.typing().rec(found).fields.length === 0) throw new CompileError("E0503", `'${this.ctx.typing().rec(found).name}' holds nothing, so it isn't called; write '${this.ctx.typing().rec(found).name}'`, e.start, e.end);
    return found;
  }

  // The variant of this enum the type expected here holds: of the instances it names, one whose
  // fields the payload fits, if it is given, or else the first.
  /** @throws {CompileError} */
  private expectedVariant(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, named: Ref<EnumInfo>, given: Type[] = []): VariantType | undefined {
    const want = this.ctx.exprsState.wanted.get(e);
    if (want === undefined) return undefined;
    const wr = this.recOf(want);
    const members: Type[] = wr !== undefined && wr.kind === "union" ? wr.members.slice() : [want];
    const enumName = named.data!.name;
    let candidates: VariantType[] = [];
    for (const t of members) {
      const m = this.recOf(t);
      if (m === undefined || m.kind !== "variant" || m.enum !== enumName) continue;
      const args = m.args.slice();
      const instance = this.ctx.enumInstance(enumName, args, e);
      const v = instance.variants.get(e.name);
      if (v !== undefined) candidates.push(v);
    }
    // A payload that fits exactly decides first; then a number takes a number type of its own
    // kind, an integer an integer type and a float a float type. With no payload given, the first
    // fits.
    for (const v of candidates) if (this.variantSuits(v, given, true)) return v;
    for (const v of candidates) if (this.variantSuits(v, given, false)) return v;
    return candidates.length > 0 ? candidates[0]! : undefined;
  }

  // Whether a payload of these types fits a variant's fields, exactly or by its kind of number.
  private variantSuits(this: Mut<this>, v: VariantType, given: Ref<Type[]>, exact: boolean): boolean {
    const fields = this.ctx.typing().rec(v).fields;
    for (let i: usize = 0; i < fields.length && i < given.length; i++) {
      const g = given[i]!;
      const f = fields[i]!.type;
      if (this.ctx.tables().typing.fits(g, f)) continue;
      if (exact || !isNumeric(g) || !isNumeric(f) || isFloat(g) !== isFloat(f)) return false;
    }
    return true;
  }

  // Whether `x.clone()` is the compiler's copy: for any value whose class doesn't declare a
  // `clone` method of its own. A base's `clone` makes a base, so it doesn't count.
  /** @throws {CompileError} */
  private copies(this: Mut<this>, t: Type): boolean {
    if (typeof t === "string") return true;
    const kind = this.ctx.typing().kindOf(t);
    if (kind === "literal" || kind === "pattern") return true;
    // A generator's frame may hold a view into what it iterates, which a copy would share.
    if (kind === "generator") return false;
    if (this.isClassType(t)) return !this.cls(t).methods.has("clone");
    const r = this.ctx.typing().rec(t);
    const bound = this.recOf(r.kind === "param" ? r.bound : r.kind === "interface" ? t : undefined);
    if (bound === undefined || bound.kind !== "interface") return true;
    for (const m of bound.methods) if (m.name === "clone") return false;
    return true;
  }

  // The compiler's copy of a value, or in an instance, the concrete class's own `clone()`.
  /** @throws {CompileError} */
  private cloned(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, receiver: Type): { type: Type; what: string } {
    if (e.args.length > 0 || e.typeArgs.length > 0) throw new CompileError("E0213", "'clone' takes no arguments", e.start, e.end);
    const stored = this.ctx.tables().typing.lower(receiver);
    // A generator runs once, through its frame, so there is no second one to make.
    if (this.kindOf(stored) === "generator") throw new CompileError("E0213", "a generator can't be cloned: it runs once, and a copy would share its place in the run", e.start, e.end);
    // A copy of a value holding references borrows what it does.
    if (this.ctx.typing().holdsRef(receiver)) this.borrowsAt(e, [cloneExpr(callee.object)]);
    if (stored !== receiver && this.isClassType(stored) && this.cls(stored).methods.has("clone")) {
      return { type: this.concreteMethod(e, callee, stored, receiver), what: "'clone'" };
    }
    this.clonable(receiver, { start: e.start, end: e.end });
    // A clone of what a recursive type's block holds is a value of its own.
    return { type: this.ctx.typing().unfold(receiver), what: "'clone'" };
  }

  // Refuses a value that can't be cloned, for `clone()` and for the array methods that give
  // clones of elements, named by `by`; `dyns` copies Dyns one by one, as those methods do.
  /** @throws {CompileError} */
  private clonable(this: Mut<this>, type: Type, at: Ref<Span>, by?: string, dyns: boolean = by !== undefined): void {
    const stored = this.ctx.tables().typing.lower(type);
    const parts = this.ctx.typing().partsOf(stored);
    let permit = false;
    let dyn = false;
    let promised = false;
    for (const u of parts) {
      const r = this.recOf(u);
      if (r === undefined) continue;
      if (r.kind === "block" && (r.which === "Semaphore" || r.which === "Permit")) permit = true;
      if (r.kind === "dyn") dyn = true;
      if (r.kind === "future" && r.name.startsWith("promise await")) promised = true;
    }
    if (permit) throw cloneRefused("can't clone a 'Semaphore' or a 'Permit', or a value holding one: a semaphore's slots are counted, so share it inside a shared value or a class instead", at, by);
    let rust: ClassType | undefined = undefined;
    const behind = this.isRefType(stored) ? this.ctx.typing().rec(stored).to : stored;
    const reached = this.ctx.typing().partsOf(behind);
    for (const u of reached) if (rust === undefined && rustClassOf(this.ctx.typing(), u) !== undefined && this.isClassType(u)) rust = u;
    if (rust !== undefined) {
      const name = rustClassOf(this.ctx.tables().typing, rust)!.name;
      if (this.cls(rust).methods.has("clone")) throw cloneRefused(`can't clone a value holding a Rust '${name}' as a whole; clone each '${name}' with its 'clone()'`, at, by);
      throw cloneRefused(`can't clone a Rust '${name}'${rustClassOf(this.ctx.tables().typing, behind) !== undefined ? "" : ", or a value holding one,"} unless its class declares 'clone(): ${name}', which calls its Clone`, at, by);
    }
    // An instance with a disposer is copied only as its class says, or two would be disposed.
    let disposed: ClassType | undefined = undefined;
    for (const u of reached) if (disposed === undefined && this.ctx.typing().disposable(u) && this.isClassType(u)) disposed = u;
    if (disposed !== undefined) {
      const name = this.ctx.typing().rec(disposed).name;
      if (this.cls(disposed).methods.has("clone")) throw cloneRefused(`can't clone a value holding a '${name}' as a whole, since a '${name}' has a '[Symbol.dispose]' method and is copied only by its own 'clone()'; clone each '${name}' with its 'clone()'`, at, by);
      throw cloneRefused(`can't clone a '${name}'${behind === disposed ? "" : ", or a value holding one"}: it has a '[Symbol.dispose]' method, which would then run for the copy too; declare 'clone(): ${name}' on the class to say what a copy is`, at, by);
    }
    // An array method's copy of a Dyn may panic, which unwinds as a Dyn's own copy does; only
    // `clone()` written on a value holding one asks for its Dyns to be cloned one by one.
    if (!dyns && this.kindOf(stored) !== "dyn" && dyn) throw cloneRefused("can't clone a value holding a Dyn, whose clone may fail at run time; clone its Dyns one by one", at, by);
    const inner = this.ctx.typing().holdsInterior(stored);
    if (inner !== undefined) {
      const which = this.ctx.typing().rec(inner).which;
      throw cloneRefused(`can't clone ${inner === stored ? "" : "a value holding "}${article(which)}, which is changed in place wherever it is shared; make a new one from what it holds`, at, by);
    }
    if (this.ctx.typing().holdsHandle(stored)) throw cloneRefused("can't clone a JoinHandle, or a value holding one: only one place can await a task's result, so pass the handle itself", at, by);
    // Its value is given once, so a copy awaited after the first would find nothing to give.
    if (promised) throw cloneRefused("can't clone a Promise made with 'new Promise', or a value holding one: its value is given once, to one await; await it once and share the value", at, by);
    // Two mutable references to one thing can't be.
    if (this.ctx.typing().holdsMut(type)) throw cloneRefused("can't clone a value holding a mutable reference ('Mut'), since the copy would change the same thing", at, by);
  }

  // The type of a member call's receiver, unless it is `super` or a class's name.
  /** @throws {CompileError} */
  private receiverType(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "member" }>>): Type | undefined {
    if (callee.object.kind === "super" || (callee.object.kind === "ident" && (this.ctx.lookup(callee.object.name, undefined) === undefined) && (this.ctx.classes().has(callee.object.name) || (this.ctx.definedClass(callee.object.name) !== undefined) || this.ctx.enums().has(callee.object.name)))) return undefined;
    if (callee.object.kind === "ident") this.ctx.exprsState.objects.add(callee.object.id);
    const type = this.linked(callee) ? this.unwrapped(callee.object, callee.optional) : this.value(callee.object);
    // A method called through a reference gets the pointer itself.
    const r = this.recOf(type);
    const plain = r !== undefined && r.kind === "ref" ? r.to : this.plainOf(type);
    return this.ctx.typing().unfold(plain);
  }

  // Whether a field read or method call is a link of an optional chain: written `?.`, or after
  // one in the same chain. Such a link reads what the Option holds, and gives an Option, empty
  // when the chain was.
  private linked(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): boolean {
    return e.optional || this.chained(e.object);
  }

  private chained(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.chainedNow(now) : this.chainedNow(given);
  }
  private chainedNow(e: Ref<Expr>): boolean {
    if (e.kind === "member") return e.optional || this.chainedNow(e.object);
    if (e.kind === "call") return this.chainedNow(e.callee);
    return false;
  }

  // What a link of an optional chain gives: an Option of what it reads.
  /** @throws {CompileError} */
  private optional(this: Mut<this>, t: Type, at: Ref<Span>): Type {
    if (this.ctx.typing().holdsRef(t) && !this.isRefType(t)) throw unsupported("Options holding references", at);
    return this.ctx.tables().typing.unionType([t, "null"]);
  }

  // The object a link reads, as what its Option holds.
  /** @throws {CompileError} */
  private unwrapped(this: Mut<this>, object: Ref<Expr>, written: boolean): Type {
    const option = this.value(object);
    if (!this.ctx.typing().isOption(option)) {
      if (written) throw new CompileError("E0108", `'?.' reads through an Option, and this is a '${this.ctx.typing().show(option)}', which is never empty; use '.'`, object.start, object.end);
      return option;
    }
    const inner = this.held(option);
    this.ctx.coercions().set(object, inner);
    return inner;
  }

  // A method of an interface, called while checking a generic body at its definition on a
  // value of a type parameter bounded by it, or of an interface a call returned. Each
  // instance resolves the call to its concrete type's method.
  /** @throws {CompileError} */
  private traitCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, receiver: ParamType | InterfaceType): { type: Type; what: string } {
    const r = this.ctx.typing().rec(receiver);
    const shown = r.name;
    const stored = r.kind === "param" ? r.concrete : undefined;
    const trait = this.recOf(r.kind === "param" ? r.bound : receiver);
    let found: Method | undefined = undefined;
    if (trait !== undefined && trait.kind === "interface") for (const m of trait.methods) if (found === undefined && m.name === callee.name) found = { ...m };
    if (found === undefined) {
      const names = this.memberNames(receiver);
      throw new CompileError("E0502", `property '${shownName(callee.name)}' does not exist on type '${shown}'${didYouMean(callee.name, names)}`, callee.start, callee.end);
    }
    this.omittableCall(e, callee, found, shown);
    const what = `'${callee.name}'`;
    // An instance whose type leaves an optional method out never calls it.
    const absent = found.omittable === true && this.lacks(stored, callee.name);
    if (absent) this.markAbsent(e);
    const concrete = !absent && stored !== undefined && this.isClassType(stored) ? stored : undefined;
    // A generic method's call infers its types, then in an instance runs the concrete method's.
    if (found.generic !== undefined) {
      const typed = this.familyCall(e, { generic: found.generic }, what);
      const throws = typed.throws;
      if (concrete !== undefined) return { type: this.concreteMethod(e, callee, concrete, typed.type, throws), what };
      if (!absent && throws !== undefined) this.ctx.raise(e, throws, what);
      return { type: typed.type, what };
    }
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "expected 0 type arguments", e.start, e.end);
    if (e.args.length !== found.params.length) {
      throw new CompileError("E0501", `expected ${found.params.length} argument${found.params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      const type = this.value(e.args[i]!);
      this.coerceAs(e.args[i]!, type, found.params[i]!, "argument of type ", " is not assignable to parameter of type ", "");
    }
    // A reference an interface's method returns borrows from its receiver, as may the future a
    // `Promise<T>` describes, which in the definition is checked as one borrowing it.
    const returns = found.returns;
    const throws = found.throws;
    const promised = this.ctx.typing().promiseElement(returns);
    if (this.ctx.typing().holdsRef(returns) || promised !== undefined) {
      let lent: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) if (this.lends(a)) lent.push(cloneExpr(a));
      this.borrowsAt(e, lent);
    }
    if (concrete !== undefined) return { type: this.concreteMethod(e, callee, concrete, returns, throws), what };
    if (!absent && throws !== undefined && promised === undefined) this.ctx.raise(e, throws, what);
    return { type: promised !== undefined ? this.ctx.tables().typing.lentPromise(promised) : returns, what };
  }

  // Notes that this instance never runs `e`, a call or test of a method its type leaves out.
  private markAbsent(this: Mut<this>, e: Ref<Expr>): void {
    if (this.ctx.instance().absent === undefined) this.ctx.instance().absent = new NodeSet<Expr>();
    this.ctx.instance().absent?.addId(e.id);
  }

  // Whether an instance's concrete type for a type parameter leaves out a method: an object,
  // or a class without it.
  /** @throws {CompileError} */
  private lacks(this: Mut<this>, stored: Type | undefined, name: string): boolean {
    if (stored === undefined) return false;
    if (!this.isClassType(stored)) return true;
    return this.inheritedOf(stored, "methods", name) === undefined;
  }

  // `h.m !== undefined`, `h.m === null` or `typeof h.m === "function"` on an interface's optional
  // method tests whether the value's type has it; read any other way, a method is called.
  /** @throws {CompileError} */
  private presence(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): boolean {
    if (e.op !== "===" && e.op !== "!==") return false;
    const test = typeofTest(e);
    const tested = test !== undefined;
    const named = test !== undefined ? literalText(test.name) : undefined;
    const typed = test !== undefined && test.name.kind === "string";
    if (tested && (!typed || (named !== "function" && named !== "undefined"))) return false;
    const leftEmpty = writtenEmpty(e.left, this.ctx.locals());
    const rightEmpty = writtenEmpty(e.right, this.ctx.locals());
    if (!tested && !leftEmpty && !rightEmpty) return false;
    const picked = test !== undefined ? test.operand : rightEmpty ? cloneExpr(e.left) : cloneExpr(e.right);
    const member = this.ctx.tables().rewrites.current(picked);
    if (member.kind !== "member") return false;
    return this.presenceOf(e, member, tested, named);
  }

  /** @throws {CompileError} */
  private presenceOf(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>, member: Ref<Extract<Expr, { kind: "member" }>>, tested: boolean, named: string | undefined): boolean {
    if (member.optional || this.chained(member.object)) return false;
    // A class's or an enum's name reads a static, not a method.
    const objectName = identName(member.object);
    if (objectName !== undefined && (this.ctx.lookup(objectName, undefined) === undefined)) return false;
    if (objectName !== undefined) this.ctx.exprsState.objects.add(member.object.id);
    const object = this.value(member.object);
    const r = this.recOf(object);
    const plain = r !== undefined && r.kind === "ref" ? r.to : this.plainOf(object);
    const t = this.ctx.typing().unfold(plain);
    const held = this.recOf(t);
    const heldKind = held?.kind;
    const concrete = held !== undefined && held.kind === "param" ? held.concrete : undefined;
    const trait = this.recOf(held !== undefined && held.kind === "dyn" ? held.of : held !== undefined && held.kind === "param" ? held.bound : t);
    let m: Method | undefined = undefined;
    let traitName = "";
    if (trait !== undefined && trait.kind === "interface") {
      traitName = trait.name;
      for (const x of trait.methods) if (m === undefined && x.name === member.name) m = { ...x };
    }
    if (m === undefined || m.omittable !== true) {
      this.ctx.exprsState.once.add(member.object.id);
      return false;
    }
    // A Dyn's table has no slot for a method no Dyn can call, so it can't say whether one is there.
    const generic = m.generic !== undefined;
    if (heldKind === "dyn" && (generic || (this.kindOf(m.returns) === "interface" && this.ctx.typing().promiseElement(m.returns) === undefined))) {
      throw new CompileError("E0211", `'${m.name}' can't be called through a Dyn, ${generic ? "being generic" : "returning an interface type"}, so a Dyn can't tell whether it is there; take a type parameter bounded by '${traitName}' instead`, member.start, member.end);
    }
    const when = tested ? (e.op === "===") === (named === "function") : e.op === "!==";
    const tables = this.ctx.tables();
    tables.presenceTests.setId(e.id, { object: cloneExpr(member.object), name: member.name, when });
    if (heldKind === "param" && this.lacks(concrete, member.name)) this.markAbsent(e);
    return true;
  }

  // `h.m?.()` calls only an optional method, which a plain call may call only where a check
  // found it there.
  /** @throws {CompileError} */
  private omittableCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, m: Ref<Method>, shown: string): void {
    if (!e.optional) {
      if ((m.omittable !== undefined) && !this.ctx.present(callee.object, m.name)) throw new CompileError("E0108", `'${m.name}' may be missing, since '${shown}' declares it optional; call it as '${this.placeText(callee)}?.()', or check '${this.placeText(callee)} !== undefined' first`, callee.start, callee.end);
      return;
    }
    if ((m.omittable === undefined)) throw new CompileError("E0505", `'${m.name}' is always there in '${shown}', so it is called without '?.'`, e.start, e.end);
    if (this.linked(callee)) throw unsupported("optional calls in an optional chain", e);
    if ((m.owned === true)) throw unsupported("optional calls of methods taking their object over", e);
    if (this.ctx.typing().promiseElement(m.returns) !== undefined) throw unsupported("optional calls of methods giving a Promise", e);
    this.ctx.tables().optionalCalls.addId(e.id);
  }

  // In an instance, a call through a type parameter runs its concrete class's method. An
  // interface it returns is, as for any call, the one concrete type the method returns.
  /** @throws {CompileError} */
  private concreteMethod(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, c: ClassType, returns: Type, declaredThrows?: Type): Type {
    const target = this.inheritedOf(c, "methods", callee.name)!;
    const owned = target.self!.owned === true;
    const mutable = target.self!.mutable;
    const async = target.async === true;
    const bodyId = target.bodyId;
    if (owned) this.takesOver(callee.object, callee.name);
    else if (mutable) this.mutates(callee.object, callee.name);
    let argTypes: Type[] = [];
    for (const a of e.args) {
      const coerced = this.ctx.held().coercions.get(a);
      argTypes.push(coerced !== undefined ? coerced : this.ctx.held().types.get(a)!);
    }
    const instance = this.ctx.instantiate(bodyId, e.typeArgs, e.args, argTypes, e);
    this.ctx.calls().set(e, instance);
    if (declaredThrows !== undefined && !async && this.ctx.typing().promiseElement(returns) === undefined) this.ctx.raise(e, declaredThrows, `'${callee.name}'`);
    const error = this.ctx.errorOf(instance);
    if (error !== undefined && error !== declaredThrows && !async) this.ctx.raise(e, error, `'${callee.name}'`);
    if (!this.isInterface(returns)) return returns;
    const name = this.ctx.typing().rec(returns).name;
    const given = this.ctx.returnOf(instance, e);
    const lowered = this.ctx.tables().typing.lower(given);
    return this.ctx.tables().typing.wrapped(name, returns, lowered);
  }

  // An owning method takes its object over, which can't happen through a borrow.
  /** @throws {CompileError} */
  private takesOver(this: Mut<this>, object: Ref<Expr>, name: string): void {
    const type = this.ctx.held().types.get(object);
    if (type !== undefined && this.isRefType(type)) {
      throw new CompileError("E0202", `can't call '${name}' through the reference '${this.placeText(object)}': it takes its object over, and a reference only borrows it; call it on the value itself`, object.start, object.end);
    }
    const owns = this.ctx.st.self?.owned === true;
    if ((object.kind === "this" || object.kind === "super") && !owns) {
      throw new CompileError("E0202", `can't call '${name}' on 'this' here: it takes its object over, and this method only borrows 'this'; declare 'this: Own<this>' to give it away`, object.start, object.end);
    }
  }

  // A mutating method's receiver must be a place that could change, or a temporary.
  /** @throws {CompileError} */
  private mutates(this: Mut<this>, object: Ref<Expr>, name: string): void {
    const type = this.ctx.held().types.get(object);
    if (type !== undefined && this.isRefType(type) && !this.ctx.typing().rec(type).mutable) {
      let fixes: Fix[] = [];
      const bare = this.bare(object);
      if (bare.kind === "ident") {
        const lid = this.localOfId(bare.id)?.localId;
        if (lid !== undefined) fixes = this.paramRefToMutFix(lid);
      }
      throw withFixes(new CompileError("E0206", `cannot call '${name}' on '${this.placeText(object)}' because it is a shared reference ('Ref'), which only reads`, object.start, object.end), fixes);
    }
    if (object.kind === "conditional") {
      throw new CompileError("E0212", `can't call '${name}' on a '?:', which would change a copy; call it in each branch`, object.start, object.end);
    }
    // `x!` gives a copy of what x holds, which a change wouldn't reach.
    const through = this.copied(object);
    if ((through !== undefined)) throw new CompileError("E0212", `can't call '${name}' through '${through}', which would change a copy; check '!== null' first, or call it with '?.'`, object.start, object.end);
    if (this.readCopy(object)) throw new CompileError("E0211", `'${name}' changes its object, and this one is read through a Dyn, which gives a copy; change it through a method`, object.start, object.end);
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    intoMember(tb.typing, object, tb.arenas.instanceOf(checking).types, `call '${name}' on`);
    if (this.place(object)) this.changeable(object, `call '${name}' on`);
  }

  // The `!` or `??` a place is read through, if any, which gives a copy of what the place holds,
  // so a change through it would be lost. A temporary has no place to change.
  private copied(this: Mut<this>, given: Ref<Expr>, through?: string): string | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.copiedNow(now, through) : this.copiedNow(given, through);
  }
  private copiedNow(this: Mut<this>, e: Ref<Expr>, through?: string): string | undefined {
    switch (e.kind) {
      // A getter's result is a temporary.
      case "member":
        return this.ctx.held().calls.has(e) ? undefined : this.copied(e.object, through);
      case "index":
        return this.element(e) ? this.copied(e.object, through) : undefined;
      case "nonNull":
        return this.copied(e.expr, redundantBang(e) ? through : "!");
      case "as": {
        const coerced = this.ctx.held().coercions.get(e.expr);
        const from = coerced !== undefined ? coerced : this.ctx.held().types.get(e.expr);
        const to = this.ctx.held().types.get(e);
        const narrows = from !== undefined && to !== undefined && this.kindOf(from) === "union" && !this.ctx.tables().typing.fits(from, to);
        return this.copied(e.expr, narrows ? "as" : through);
      }
      case "binary": {
        if (e.op !== "??") return undefined;
        const left = this.copied(e.left, "??");
        return left !== undefined ? left : this.copied(e.right, "??");
      }
      case "conditional": {
        const then = this.ctx.held().types.has(e.then) ? this.copied(e.then, through) : undefined;
        if (then !== undefined) return then;
        return this.ctx.held().types.has(e.else) ? this.copied(e.else, through) : undefined;
      }
      case "this":
        return through;
      case "ident":
        return through !== undefined && through !== "" && this.ctx.lookup(e.name, undefined) !== undefined ? through : undefined;
      default:
        return undefined;
    }
  }

  // A class's static property, `C.x`: a `static readonly` field, the const `C.x`, or a static
  // accessor, the static methods `get x` and `set x`. Reads and writes of one are rewritten in
  // place into a read of that const or a call of those methods, forms the rest of the compiler knows.

  // The nearest class declaring `x` decides what it is, as in TypeScript: a class declaring only
  // a setter hides its base's getter.
  private staticProperty(this: Mut<this>, e: Ref<Expr>): Static | undefined {
    if (e.kind !== "member" || e.optional) return undefined;
    const name = identName(e.object);
    if (name === undefined || (this.ctx.lookup(name, undefined) !== undefined)) return undefined;
    const c = this.ctx.classes().get(name);
    return c === undefined ? undefined : this.staticOf(c, e.name);
  }

  private staticOf(this: Mut<this>, c: ClassId, name: string): Static | undefined {
    let at: ClassId | undefined = c;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      const field = b.staticFields.get(name);
      if (field !== undefined) return { declaring: at, field: field.access };
      const getter = b.statics.get(`get ${name}`);
      const setter = b.statics.get(`set ${name}`);
      if (getter !== undefined || setter !== undefined) return { declaring: at, getter, setter };
      at = b.base;
    }
    return undefined;
  }

  // The class, or the base it extends, holding the Map or Set its `extends` names.
  /** @throws {CompileError} */
  private embeddedOf(this: Mut<this>, t: Type | undefined): Ref<ClassInfo> | undefined {
    const id = this.embeddedId(t);
    return id === undefined ? undefined : this.ctx.view().arenas.classOf(id);
  }
  /** @throws {CompileError} */
  private embeddedId(this: Mut<this>, t: Type | undefined): ClassId | undefined {
    if (t === undefined || !this.isClassType(t)) return undefined;
    let at: ClassId | undefined = this.cls(t).classId;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      if (b.embedded !== undefined) return at;
      at = b.base;
    }
    return undefined;
  }

  // Whether `name` on a class reaches the Map or Set it embeds: neither it nor its bases declare it.
  // Only the collection's own members are: `clone`, `equals` and the like stay the class's.
  /** @throws {CompileError} */
  private delegated(this: Mut<this>, t: Type | undefined, name: string): boolean {
    const embedding = this.embeddedId(t);
    if (embedding === undefined || !collectionMember(this.ctx.view().arenas.classOf(embedding), name)) return false;
    if (t === undefined || !this.isClassType(t)) return false;
    const c = this.ctx.classOf(t);
    if (this.ctx.typing().field(t, name) !== undefined) return false;
    const arenas = this.ctx.tables().arenas;
    return !declaresMember(arenas, arenas.classOf(c), name);
  }

  // Whether `super.name` reaches the embedded Map or Set: no base between declares it.
  /** @throws {CompileError} */
  private superDelegated(this: Mut<this>, name: string): boolean {
    const self = this.ctx.st.self?.type;
    if (self === undefined) return false;
    const embedding = this.embeddedId(self);
    if (embedding === undefined || !collectionMember(this.ctx.view().arenas.classOf(embedding), name)) return false;
    const baseId = this.cls(self).base;
    if (baseId === undefined) return true;
    const base = this.ctx.view().arenas.classOf(baseId);
    if (this.ctx.typing().field(base.type, name) !== undefined) return false;
    return !declaresMember(this.ctx.tables().arenas, base, name);
  }

  // `x.name` as `x`'s embedded collection's `name`; `super.name` as `this`'s.
  private throughEmbedded(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): Extract<Expr, { kind: "member" }> {
    const at = { start: e.object.start, end: e.object.end };
    const object: Expr = e.object.kind === "super" ? { id: nextId(this.ctx.tables().ids), kind: "this", start: at.start, end: at.end } : cloneExpr(e.object);
    const id = nextId(this.ctx.tables().ids);
    const inner: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object, name: EMBEDDED, optional: false, start: at.start, end: at.end };
    return { id, kind: "member", object: inner, name: e.name, optional: e.optional, start: e.start, end: e.end };
  }

  // Replaces `e` with `to`, keeping its own span and id.
  private become(this: Mut<this>, e: Ref<Expr>, to: Expr): Expr {
    return this.ctx.tables().rewrites.replace({ id: idOfExpr(e) }, withIdExpr(to, 0, 0, [e.start, e.end]));
  }

  // Checks a call made in place of another expression.
  /** @throws {CompileError} */
  private callMade(this: Mut<this>, made: Ref<Expr>): { type: Type; what: string } {
    if (made.kind === "call") return this.call(made);
    return { type: this.typeOf(made), what: "this expression" };
  }

  // The dictionary an object literal written where `t` is expected makes: t's own, or an
  // optional field's.
  private literalDict(this: Mut<this>, given: Type): MapType | undefined {
    let t = this.ctx.tables().typing.unfolded(given);
    if (this.isRefType(t)) t = this.ctx.tables().typing.unfolded(this.ctx.typing().rec(t).to);
    return this.dictOf(t) ?? this.optionalDict(t);
  }

  // The one dictionary in a union whose other members no object literal can be, as an Option of
  // a dictionary or `string | [string, string][] | Record<string, string>`.
  private optionalDict(this: Mut<this>, t: Type | undefined): MapType | undefined {
    const r = this.recOf(t);
    if (r === undefined || r.kind !== "union") return undefined;
    let found: MapType | undefined = undefined;
    for (const m of r.members) {
      const dict = this.dictOf(m);
      if (dict !== undefined) {
        if (found !== undefined) return undefined;
        found = dict;
        continue;
      }
      const kind = this.recOf(m)?.kind;
      if (kind !== undefined && kind !== "array" && kind !== "fixed" && kind !== "class" && kind !== "map") return undefined;
    }
    return found;
  }

  // The dictionary a value is, or a reference to one is.
  private dictOf(this: Mut<this>, t: Type): MapType | undefined {
    const r = this.recOf(t);
    const held = r !== undefined && r.kind === "ref" ? r.to : t;
    if (!this.isMapType(held)) return undefined;
    return this.ctx.typing().rec(held).dict !== undefined ? held : undefined;
  }

  private isMapType(t: Type): t is MapType {
    return this.kindOf(t) === "map";
  }

  // `e`, a dictionary's read, write, delete or key test, become the call of its Map method.
  private dictCall(this: Mut<this>, e: Ref<Expr>, object: Ref<Expr>, name: string, args: Expr[]): Expr {
    const method = this.dictMethod(object, name, args, { start: e.start, end: e.end });
    const call = this.become(e, method);
    this.ctx.tables().dictCalls.addId(call.id);
    return call;
  }

  private dictMethod(this: Mut<this>, object: Ref<Expr>, name: string, args: Expr[], at: Ref<Span>): Call {
    const id = nextId(this.ctx.tables().ids);
    const call: Call = { id, kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(object), name, optional: false, start: at.start, end: at.end }, args, typeArgs: [], optional: false, start: at.start, end: at.end };
    this.ctx.tables().dictCalls.addId(call.id);
    return call;
  }

  // `o[k]` or `o.k` on a dictionary, being written or deleted: its object, checked, and its key.
  /** @throws {CompileError} */
  private dictEntry(this: Mut<this>, written: Ref<Expr>): { place: Expr; object: Expr; key: Expr } | undefined {
    const place = this.bare(written);
    if ((place.kind !== "index" && place.kind !== "member") || place.optional) return undefined;
    // A name that isn't a variable may be a class or an enum, which the write's own check reads.
    const name = identName(place.object);
    if (name !== undefined && (this.ctx.lookup(name, undefined) === undefined)) return undefined;
    if (name !== undefined) this.ctx.exprsState.objects.add(place.object.id);
    const t = this.value(place.object);
    this.ctx.exprsState.once.add(place.object.id);
    if (this.dictOf(t) === undefined) return undefined;
    const key: Expr = place.kind === "index" ? this.dictKey(place.index) : { id: nextId(this.ctx.tables().ids), kind: "string", value: place.name, start: place.start, end: place.end };
    const object = cloneExpr(place.object);
    return { place, object, key };
  }

  // A dictionary's key, checked to be a string where it is written.
  /** @throws {CompileError} */
  private dictKey(this: Mut<this>, key: Ref<Expr>, literal = false): Expr {
    const t = this.value(key);
    // In a literal, a key a number constant names is its name, as `{ [c.QUALITY]: 4 }` writes it.
    const r = this.recOf(t);
    if (literal && r?.kind === "literal" && typeof r.value !== "string" && typeof r.value !== "boolean") {
      this.ctx.exprsState.once.add(key.id);
      return { id: nextId(this.ctx.tables().ids), kind: "string", value: literalKey(r.value), start: key.start, end: key.end };
    }
    const message = `a dictionary's keys are strings, not '${this.ctx.typing().show(t)}'`;
    this.coerce(key, t, "string", message);
    this.ctx.exprsState.once.add(key.id);
    return cloneExpr(key);
  }

  // `source[Symbol.iterator]()`, when `held` is a class with that method: what iterating it runs.
  /** @throws {CompileError} */
  iteratorCall(this: Mut<this>, source: Ref<Expr>, held: Type): Expr | undefined {
    const t = this.ctx.tables().typing.lower(held);
    const r = this.recOf(t);
    // A parameter of an interface declaring the method has it in every instance.
    const bound = r !== undefined && r.kind === "param" && this.ctx.typing().iterableElement(t) === undefined ? this.recOf(r.bound) : undefined;
    let has = false;
    if (this.isClassType(t)) has = this.inheritedOf(t, "methods", ITERATOR) !== undefined;
    else if (bound !== undefined && bound.kind === "interface") for (const m of bound.methods) if (m.name === ITERATOR) has = true;
    if (!has) return undefined;
    const id = nextId(this.ctx.tables().ids);
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: ITERATOR, optional: false, start: source.start, end: source.end };
    return { id, kind: "call", callee, args: [], typeArgs: [], optional: false, start: source.start, end: source.end };
  }

  // The Map or Set a class extending one embeds, which iterating the class iterates unless the
  // class declares its own `[Symbol.iterator]`.
  /** @throws {CompileError} */
  embeddedIterated(this: Mut<this>, source: Ref<Expr>, held: Type): Expr | undefined {
    const t = this.ctx.tables().typing.lower(held);
    if (this.embeddedId(t) === undefined || !this.isClassType(t) || this.inheritedOf(t, "methods", ITERATOR) !== undefined) return undefined;
    return { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: EMBEDDED, optional: false, start: source.start, end: source.end };
  }

  // A dictionary isn't iterable, as a plain object isn't in JavaScript.
  notIterable(at: Ref<Span>): CompileError {
    return new CompileError("E0119", "a dictionary can't be looped over or spread, as a plain object can't; use 'Object.keys', 'Object.values' or 'Object.entries'", at.start, at.end);
  }

  // Why a dictionary's entry can't be updated in place.
  private dictWrite(this: Mut<this>, place: Ref<Expr>): CompileError {
    return new CompileError("E0801", `a dictionary's entry is read as an Option, so it isn't updated in place; read it, then write it back, as in '${this.placeText(place)} = (${this.placeText(place)} ?? 0) + 1'`, place.start, place.end);
  }

  // `Color[n]`, an enum's reverse mapping: the name of the member whose value is n, or nothing
  // when no member has it. As in TypeScript, a later member of the same value wins and string
  // members have no reverse mapping. It is checked as a `match` on n, so n is read once.
  /** @throws {CompileError} */
  private enumReverse(this: Mut<this>, e: Ref<Extract<Expr, { kind: "index" }>>, name: string): Type {
    if (e.optional) throw unsupported("optional index expressions", e);
    if (this.ctx.enums().get(name)!.data !== undefined) throw new CompileError("E0502", `enum '${name}' holds data, so it has no reverse mapping; match on its value to name its member`, e.start, e.end);
    this.ctx.enumMemberNames(name);
    const members = new Map<string, LiteralType>([...this.ctx.enums().get(name)!.members]);
    const { values, names } = reverseMapping(this.ctx.typing(), members);
    if (values.length === 0) throw new CompileError("E0502", `enum '${name}' has only string members, so it has no reverse mapping`, e.start, e.end);
    const at = { start: e.start, end: e.end };
    // A value the index's type can't hold, such as a negative one for a 'u8', never matches,
    // and as a pattern it would not fit the subject.
    const indexType = this.value(e.index);
    this.ctx.exprsState.once.add(e.index.id);
    const bounds = isInteger(indexType) ? range(indexType) : undefined;
    let arms: MatchArm[] = [];
    for (let i: usize = 0; i < values.length; i++) {
      const value = values[i]!;
      const member = names[i]!;
      if (bounds !== undefined && (value < bounds[0] || value > bounds[1])) continue;
      const int: Expr = { id: nextId(this.ctx.tables().ids), kind: "int", value: value < 0n ? -value : value, ...at };
      const literal: Expr = value < 0n ? { id: nextId(this.ctx.tables().ids), kind: "unary", op: "-", operand: int, ...at } : int;
      const text: Expr = { id: nextId(this.ctx.tables().ids), kind: "string", value: `${member}`, ...at };
      const body: Expr = { id: nextId(this.ctx.tables().ids), kind: "as", expr: text, type: { id: nextId(this.ctx.tables().ids), kind: "ref", name: "string", args: [], ...at }, ...at };
      arms.push({ id: nextId(this.ctx.tables().ids), pattern: { id: nextId(this.ctx.tables().ids), kind: "literal", value: literal, ...at }, guard: undefined, body, ...at });
    }
    arms.push({ id: nextId(this.ctx.tables().ids), pattern: { id: nextId(this.ctx.tables().ids), kind: "wildcard", ...at }, guard: undefined, body: { id: nextId(this.ctx.tables().ids), kind: "null", ...at }, ...at });
    const read: Expr = { id: nextId(this.ctx.tables().ids), kind: "match", subject: cloneExpr(e.index), arms, ...at };
    const made = this.become(e, read);
    return this.typeOf(made);
  }

  // `o[k]` on a dictionary reads the entry under k as an Option, as the Map's `get` does.
  /** @throws {CompileError} */
  private undict(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.undictNow(now) : this.undictNow(given);
  }
  /** @throws {CompileError} */
  private undictNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    const through = this.value(e.object);
    this.ctx.exprsState.once.add(e.object.id);
    if ((this.dictOf(through) === undefined)) return false;
    if (e.optional) throw unsupported("optional index expressions", e);
    if (this.ctx.exprsState.writing === e.id) throw this.dictWrite(e);
    const key = this.dictKey(e.index);
    this.dictCall(e, e.object, "get", [key]);
    return true;
  }

  /** @throws {CompileError} */
  private staticRead(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, found: Ref<Static>): Expr {
    const declaring = this.ctx.view().arenas.classOf(found.declaring).type;
    if (found.field !== undefined) {
      this.visible(found.field, declaring, e.name, { start: e.start, end: e.end });
      return { id: nextId(this.ctx.tables().ids), kind: "ident", name: `${this.ctx.typing().rec(declaring).name}.${e.name}`, start: e.start, end: e.end };
    }
    if (found.getter === undefined) {
      const baseId = this.ctx.view().arenas.classOf(found.declaring).base;
      const above = baseId === undefined ? undefined : this.staticOf(baseId, e.name);
      const hidden = above !== undefined && above.getter !== undefined;
      const shown = this.ctx.typing().rec(declaring).name;
      throw new CompileError("E0208", hidden ? `'${shown}' declares only a setter for '${e.name}', which hides the getter of its base; declare a getter in '${shown}' too` : `property '${e.name}' has a setter but no getter`, e.start, e.end);
    }
    const access = this.ctx.view().arenas.bodyOf(found.getter).access;
    this.visible(access, declaring, e.name, e);
    return this.staticCall(e, "get", []);
  }

  private staticCall(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, kind: "get" | "set", args: Expr[]): Expr {
    const id = nextId(this.ctx.tables().ids);
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(e.object), name: `${kind} ${e.name}`, optional: false, start: e.start, end: e.end };
    return { id, kind: "call", callee, typeArgs: [], args, optional: false, start: e.start, end: e.end };
  }

  // `C.x = v`, `C.x += v` and `C.x++` on a static setter call it with the value to store. Whether
  // the write was rewritten.
  /** @throws {CompileError} */
  private staticWrite(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" | "update" }>>): boolean {
    if (e.kind === "assign") return this.staticWriteTo(e, e.target);
    return this.staticWriteTo(e, e.operand);
  }

  /** @throws {CompileError} */
  private staticWriteTo(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" | "update" }>>, target: Ref<Expr>): boolean {
    const found = this.staticProperty(target);
    if (found === undefined || target.kind !== "member") return false;
    if (found.setter === undefined) throw new CompileError("E0208", `cannot assign to '${target.name}' because it is a read-only property`, target.start, target.end);
    const access = this.ctx.view().arenas.bodyOf(found.setter).access;
    const declaring = this.ctx.view().arenas.classOf(found.declaring).type;
    this.visible(access, declaring, target.name, target);
    const op: BinaryOp | "=" | undefined = e.kind === "update" ? (e.op === "++" ? "+" : "-") : assignedWith(e.op);
    if (op === undefined) throw new CompileError("E0801", `operator '${e.op}' is not supported yet`, e.start, e.end);
    const right: Expr = e.kind === "update" ? { id: nextId(this.ctx.tables().ids), kind: "int", value: 1n, start: e.start, end: e.end } : cloneExpr(e.value);
    let given: Expr;
    if (op !== "=") {
      const id = nextId(this.ctx.tables().ids);
      const left = this.staticRead(target, found);
      given = { id, kind: "binary", op, left, right, start: e.start, end: e.end };
    } else given = right;
    const set = this.staticCall(target, "set", [given]);
    this.become(e, set);
    return true;
  }

  // The method a member call names: a static one on a class name, or an instance one, whose
  // receiver must be able to change when the method changes it.
  /** @throws {CompileError} */
  private method(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "member" }>>, receiver: Type | undefined): Ref<Body> {
    const name = callee.name;
    const objectName = identName(callee.object);
    const namedId = objectName !== undefined && (this.ctx.lookup(objectName, undefined) === undefined) ? this.classCalled(objectName) : undefined;
    if (namedId !== undefined) {
      const tb = this.ctx.tables();
      const found = inheritedId(tb.arenas, tb.arenas.classOf(namedId), "statics", name);
      const property = found !== undefined ? undefined : this.staticOf(namedId, name);
      const shown = this.className(namedId);
      if (property !== undefined) throw new CompileError("E0706", `'${name}' is a static ${property.field !== undefined ? "field" : "accessor"} of '${this.className(property.declaring)}', not a method; read it as '${shown}.${name}'`, callee.start, callee.end);
      if (found === undefined) {
        const names = this.staticNames(namedId);
        throw new CompileError("E0502", `property '${name}' does not exist on type 'typeof ${shown}'${didYouMean(name, names)}`, callee.start, callee.end);
      }
      this.bodyVisible(found, name, callee);
      return this.ctx.view().arenas.bodyOf(found);
    }
    if (callee.object.kind === "super") return this.superMethod(callee);
    const type = receiver!;
    const tr = this.recOf(type);
    const className = tr !== undefined && tr.kind === "class" ? tr.name : undefined;
    const unknown = tr !== undefined && tr.kind === "unknown";
    const target = this.isClassType(type) ? this.inheritedOf(type, "methods", name) : undefined;
    const found = target !== undefined ? target.bodyId : undefined;
    if (found === undefined && className === "RequestCookies" && this.isClassType(type)) {
      const constructor = this.cls(type).constructor;
      if (this.ctx.view().arenas.bodyOf(constructor).start >= STD_BASE && (name === "set" || name === "delete")) throw new CompileError("E0502", `a request's cookies can't be changed, so 'RequestCookies' has no method '${name}'; ${name} the cookie on the response instead, as 'res.cookies.${name}(...)'`, callee.start, callee.end);
    }
    if (unknown) throw this.unnarrowed(callee);
    if (found === undefined) {
      const names = this.memberNames(type);
      throw new CompileError("E0502", `'${this.ctx.typing().show(type)}' has no method '${name}'${didYouMean(name, names)}`, callee.start, callee.end);
    }
    this.bodyVisible(found, name, callee);
    const self = this.ctx.view().arenas.bodyOf(found).self!;
    const owned = self.owned === true;
    const mutable = self.mutable;
    if (owned) this.takesOver(callee.object, name);
    else if (mutable) this.mutates(callee.object, name);
    return this.ctx.view().arenas.bodyOf(found);
  }

  // The class a name in code names: one declared at the top, or one defined here.
  private classCalled(this: Mut<this>, name: string): ClassId | undefined {
    const top = this.ctx.classes().get(name);
    return top !== undefined ? top : this.ctx.definedClass(name);
  }

  // Refuses a member body `found` where this code can't reach it.
  /** @throws {CompileError} */
  private bodyVisible(this: Mut<this>, found: BodyId, name: string, at: Ref<Span>): void {
    const body = this.ctx.view().arenas.bodyOf(found);
    const access = body.access;
    const declaring = body.declared !== undefined ? body.declared : body.owner!;
    this.visible(access, declaring, name, at);
  }

  // `super.m()` runs the base's `m` on the embedded base.
  /** @throws {CompileError} */
  private superMethod(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "member" }>>): Ref<Body> {
    // In a copy of a base's member, `super` is the base of the class it was written in.
    const owner = this.ctx.st.owner;
    const self = this.ctx.st.self?.type;
    const from = owner !== undefined && self !== undefined && this.ctx.typing().derives(self, owner) ? owner : self;
    const base = from === undefined ? undefined : this.ctx.typing().rec(from).base;
    if (base === undefined) throw new CompileError("E0708", "'super' can only be used in a class that extends another", callee.start, callee.end);
    if (!this.ctx.thisReady(callee.object)) throw new CompileError("E0703", "'super' can't be used until every field is assigned", callee.object.start, callee.object.end);
    const target = this.inheritedOf(base, "methods", callee.name);
    const targetId = target !== undefined ? target.bodyId : undefined;
    const abstract = target !== undefined && target.abstract !== undefined;
    const declaredIn = target !== undefined ? target.owner : undefined;
    const copyOf = target !== undefined ? target.copyOf : undefined;
    if (targetId === undefined) {
      const names = this.memberNames(base);
      throw new CompileError("E0502", `'${this.ctx.typing().rec(base).name}' has no method '${callee.name}'${didYouMean(callee.name, names)}`, callee.start, callee.end);
    }
    let found = targetId;
    if (abstract) throw new CompileError("E0701", `'${callee.name}' is abstract in '${this.ctx.typing().rec(declaredIn!).name}', so 'super.${callee.name}()' has nothing to run`, callee.start, callee.end);
    // A template runs as this class's own copy of it, on this class's `this`.
    const original = copyOf !== undefined ? copyOf : found;
    const written = this.ctx.view().arenas.bodyOf(original);
    const copied = (written.template === true || selfTyped(written)) && this.ctx.typing().rec(this.ctx.st.self!.type).abstract !== true;
    if (copied) {
      const classId = this.cls(this.ctx.st.self!.type).classId;
      found = copyFor(this.ctx.tables(), classId, original);
    }
    this.bodyVisible(found, callee.name, callee);
    const flags = this.ctx.view().arenas.bodyOf(found).self!;
    const mutable = flags.mutable;
    const owned = flags.owned === true;
    if (mutable && !this.ctx.st.self!.mutable) {
      throw withFixes(new CompileError("E0206", `cannot call '${callee.name}' on 'super' because 'this' is read-only here; declare 'this: Mut<this>'`, callee.start, callee.end), this.thisMutFix());
    }
    // It may change any of this object's fields, as a method called on `this` may.
    if (mutable) this.changesThis("", `call '${callee.name}' on`, callee.object);
    this.ctx.types().set(callee.object, copied ? this.ctx.st.self!.type : base);
    if (owned) this.takesOver(callee.object, callee.name);
    return this.ctx.view().arenas.bodyOf(found);
  }

  // Inside an abstract class's code, its copies included, `this.name` naming one of its abstract
  // members is typed by the declaration, which each implementation's result is converted to.
  /** @throws {CompileError} */
  private abstractDeclaration(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, table: "methods" | "getters"): Ref<Body> | undefined {
    const owner = this.ctx.st.owner;
    if (e.object.kind !== "this" || owner === undefined || (this.recOf(owner)?.abstract === undefined)) return undefined;
    const declared = this.inheritedOf(owner, table, e.name);
    if (declared === undefined || declared.abstract === undefined) return undefined;
    return declared;
  }

  // TypeScript's access rules: a private member is reachable only from inside its class, and
  // a protected one also from the classes that embed it.
  /** @throws {CompileError} */
  private visible(this: Mut<this>, access: Access | undefined, declaring: ClassType, name: string, at: Ref<Span>): void {
    // Only delegation reads the embedded collection, from wherever the class is used, and only an
    // 'await using' declaration's scope writes the liveness marker.
    if (name === EMBEDDED || name === LIVE || this.accessible(access, declaring, name)) return;
    const message = name.startsWith("#")
      ? `property '${shownName(name)}' is not accessible outside class '${this.ctx.typing().rec(declaring).name}' because it has a private identifier`
      : `property '${name}' is ${access!} and only accessible within class '${this.ctx.typing().rec(declaring).name}'${access === "protected" ? " and its subclasses" : ""}`;
    throw new CompileError("E0709", message, at.start, at.end);
  }

  // Access is by declaration, as in TypeScript, so any two instances of one generic class share it.
  private sameClass(this: Mut<this>, a: ClassType, b: ClassType): boolean {
    const g = this.ctx.typing().rec(a).generic;
    return a === b || (g !== undefined && g.name === this.ctx.typing().rec(b).generic?.name);
  }

  /** @throws {CompileError} */
  private accessible(this: Mut<this>, access: Access | undefined, declaring: ClassType, name: string): boolean {
    const owner = this.ctx.st.owner;
    if ((access === undefined) || access === "public" || (owner !== undefined && this.sameClass(owner, declaring))) return true;
    if (access === "protected" && owner !== undefined) {
      let b = this.ctx.typing().rec(owner).base;
      while (b !== undefined) {
        if (this.sameClass(b, declaring)) return true;
        b = this.ctx.typing().rec(b).base;
      }
    }
    // A base reaches a subclass's implementation of its abstract member.
    if (access !== "protected" || owner === undefined || !this.ctx.typing().derives(declaring, owner)) return false;
    const info = this.ctx.classOf(owner);
    const arenas = this.ctx.tables().arenas;
    return abstractIn(arenas, arenas.classOf(info), name);
  }

  // The members of a type this body can reach, for suggesting one: an object's fields; a
  // class's fields, methods and accessors with its bases', those private or protected only where
  // accessible; an interface's or a Dyn's fields and methods.
  /** @throws {CompileError} */
  private memberNames(this: Mut<this>, t: Type | undefined): string[] {
    if (t === undefined || typeof t === "string") return [];
    const r = this.ctx.typing().rec(t);
    if (r.kind === "ref") return this.memberNames(r.to);
    if (r.kind === "param") return this.memberNames(r.bound);
    if (r.kind === "dyn") return this.memberNames(r.of);
    let names: string[] = [];
    if (r.kind === "interface") {
      for (const f of r.fields) names.push(f.name);
      for (const m of r.methods) names.push(m.name);
      return names;
    }
    if (r.kind === "object") {
      for (const f of r.fields) names.push(f.name);
      return names;
    }
    if (!this.isClassType(t)) return names;
    let at: ClassId | undefined = this.cls(t).classId;
    while (at !== undefined) {
      const c: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      const declaring = c.type;
      const next = c.base;
      let members: [string, Access | undefined][] = [];
      for (const [name, body] of c.methods) members.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      for (const [name, body] of c.getters) members.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      for (const [name, body] of c.setters) members.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      const fields = this.ctx.typing().rec(declaring).fields.slice();
      for (const f of fields) if (this.accessible(f.access, declaring, f.name)) names.push(shownName(f.name));
      for (const [name, access] of members) if (this.accessible(access, declaring, name)) names.push(shownName(name));
      at = next;
    }
    return names;
  }

  // A class's static members, with its bases', for suggesting one.
  /** @throws {CompileError} */
  private staticNames(this: Mut<this>, c: ClassId): string[] {
    let names: string[] = [];
    let at: ClassId | undefined = c;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      const type = b.type;
      const next = b.base;
      let statics: [string, Access | undefined][] = [];
      for (const [name, body] of b.statics) statics.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      let fields: [string, Access][] = [];
      for (const [name, f] of b.staticFields) fields.push([name, f.access]);
      for (const [name, access] of statics) if (this.accessible(access, type, name)) names.push(shownName(name.replace(/^[gs]et /, "")));
      for (const [name, access] of fields) if (this.accessible(access, type, name)) names.push(shownName(name));
      at = next;
    }
    return names;
  }

  // The class whose own fields include `name`: `t` itself or a base it embeds.
  private declaring(this: Mut<this>, t: ClassType, name: string): ClassType {
    const r = this.ctx.typing().rec(t);
    for (const f of r.fields) if (f.name === name) return t;
    return r.base === undefined ? t : this.declaring(r.base, name);
  }

  /** @throws {CompileError} */
  private args(this: Mut<this>, list: Ref<Expr[]>, argTypes: Ref<Type[]>, target: InstanceId, at: Ref<Span>): void {
    // A package's function takes a callback or a Promise as its signature made it for JS, a
    // stored one JS keeps.
    const targetBody = this.inst(target).body;
    const js = this.ctx.view().arenas.bodyOf(targetBody).js !== undefined && this.inst(target).concrete;
    if (js) this.ctx.returnOf(target, at);
    const signature = js ? this.inst(target).signature : undefined;
    const params = signature !== undefined && signature.length > 0 ? signature.slice() : this.ctx.paramTypes(target);
    const written = this.ctx.view().arenas.bodyOf(targetBody).params.map((p) => cloneParam(p));
    this.arity(list.length, written, at);
    for (let i: usize = 0; i < list.length; i++) {
      const type = argTypes[i]!;
      const expected = params[i]!;
      if (this.isRefType(expected) && this.ctx.typing().rec(expected).mutable) this.readOnlySubarray(list[i]!);
      const declared = cloneParam(written[i]!);
      // An inferred reference takes what the owned parameter it stands for took, and is named as
      // that was written.
      if (inferredRef(declared) && this.isRefType(expected)) {
        this.lendInferred(list[i]!, type, expected, this.ctx.typing().rec(expected).to);
        continue;
      }
      const shown = this.defaultedArg(list[i]!, type, declared) ?? expected;
      this.coerceArg(list[i]!, type, expected, shown);
    }
  }

  // The message names both types, and rendering them on every argument was a large share of
  // checking natively, so it is made only when the argument doesn't fit.
  /** @throws {CompileError} */
  private coerceArg(this: Mut<this>, a: Ref<Expr>, type: Type, to: Type, shown: Type): void {
    try {
      this.coerce(a, type, to, ARGUMENT_MISMATCH);
    } catch (err) {
      if (!(err instanceof CompileError) || !err.message.includes(ARGUMENT_MISMATCH)) throw err;
      const said = `argument of type '${this.ctx.typing().show(type)}' is not assignable to parameter of type '${this.ctx.typing().show(shown)}'`;
      throw new CompileError(err.code, err.message.replace(ARGUMENT_MISMATCH, said), err.start, err.end, err.note === undefined ? undefined : { ...err.note! });
    }
  }

  // `coerce` with the message `<lead>'<type>'<middle>'<to>'<tail>`, which is made only when the
  // value doesn't fit: showing both types on every value checked was much of checking's time.
  /** @throws {CompileError} */
  coerceAs(this: Mut<this>, a: Ref<Expr>, type: Type, to: Type, lead: string, middle: string, tail: string): void {
    try {
      this.coerce(a, type, to, `${MISMATCH}\u0000`);
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
      const at = err.message.indexOf(MISMATCH);
      if (at < 0) throw err;
      const from = at + (MISMATCH.length as i64);
      const end = err.message.indexOf("\u0000", from);
      let text = `${lead}'${this.ctx.typing().show(type)}'${middle}'${this.ctx.typing().show(to)}'${tail}`;
      for (const rename of err.message.slice(from, end).split("\u0001")) {
        if (rename === "") continue;
        const sides = rename.split("\u0002");
        if (text.startsWith(sides[0]!)) text = `${sides[1]!}${text.slice(sides[0]!.length as i64)}`;
      }
      err.message = `${err.message.slice(0, at)}${text}${err.message.slice(end + 1)}`;
      throw err;
    }
  }

  // An argument to an inferred reference: lent where it fits as it is, and otherwise judged as
  // the owned parameter judged it, which either refuses it with its own message or converts it,
  // here into the copy the reference reads.
  /** @throws {CompileError} */
  private lendInferred(this: Mut<this>, a: Ref<Expr>, type: Type, to: Type, written: Type): void {
    try {
      this.coerceArg(a, type, to, written);
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
      this.coerceArg(a, type, written, written);
      const now = this.ctx.tables().rewrites.rewritten(a);
      this.ctx.coercions().set(now !== undefined ? now : a, to);
      return;
    }
    // A literal that fits a reference as it is still names only what the parameter has.
    this.excess(a, written);
  }

  // A parameter with a default takes a value of its declared type, which this gives: leaving the
  // argument out gives the default, so a null or an Option where none is declared is refused.
  /** @throws {CompileError} */
  private defaultedArg(this: Mut<this>, a: Ref<Expr>, type: Type, p: Ref<Param>): Type | undefined {
    const declared = this.ctx.view().declaredTypes.get(p);
    if ((declared === undefined) || holdsNull(this.ctx.tables().typing, declared)) return declared;
    if (holdsNull(this.ctx.tables().typing, type)) throw new CompileError("E0108", "this parameter has a default, so it takes a value, not null or an Option; leave the argument out to use the default", a.start, a.end);
    return declared;
  }

  /** @throws {CompileError} */
  value(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.valueKeyed(now) : this.valueKeyed(given);
  }
  /** @throws {CompileError} */
  private valueKeyed(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "object" && this.computesKeys(e)) {
      const keyed = this.keyed(e);
      return this.valueNow(keyed);
    }
    return this.valueNow(e);
  }
  /** @throws {CompileError} */
  private valueNow(this: Mut<this>, e: Ref<Expr>): Type {
    if (this.ctx.exprsState.once.delete(e.id)) return this.ctx.held().types.get(e)!;
    // A `?:` skips `typeOf`, whose frame is large, so a long chain of them, which recurses here
    // per arm, uses little stack.
    const type = e.kind === "conditional" ? this.conditionalValue(e) : this.typeOf(e);
    // An abstract class's code sees `this` as the abstract class, which exists only embedded in
    // a subclass, so a value of that type, such as `this.clone()`, can't be made there.
    const owner = this.ctx.st.owner;
    if (owner !== undefined && (this.recOf(owner)?.abstract !== undefined) && type === owner && e.kind !== "this" && e.kind !== "super") {
      throw new CompileError("E0701", `this would make a value of the abstract class '${this.ctx.typing().rec(owner).name}', which only exists embedded in its subclasses; give this method to each subclass, or clone the subclass's value there`, e.start, e.end);
    }
    this.ctx.types().set(e, type);
    return type;
  }

  // An object literal with computed keys, as the same literal with each key's name written.
  /** @throws {CompileError} */
  private keyed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): Expr {
    let props: ObjectProp[] = [];
    for (let i: usize = 0; i < e.props.length; i++) {
      const key = this.computedKey(e.props[i]!);
      if (key === undefined) props.push(cloneObjectProp(e.props[i]!));
      else props.push(this.ctx.tables().rewrites.replaceObjectProp({ id: idOfObjectProp(e.props[i]!) }, withKey(e.props[i]!, key)));
    }
    const tables = this.ctx.tables();
    return tables.rewrites.replace(e, { id: e.id, kind: "object", props, start: e.start, end: e.end });
  }

  // The name a property's computed key gives, or nothing for a key written as a name.
  /** @throws {CompileError} */
  private computedKey(this: Mut<this>, p: Ref<ObjectProp>): string | undefined {
    if (p.kind === "shorthand" || p.kind === "spread") return undefined;
    return this.knownPropKey(p.key);
  }
  /** @throws {CompileError} */
  private knownPropKey(this: Mut<this>, key: Ref<PropertyName>): string | undefined {
    return typeof key === "string" ? undefined : this.knownKey(key);
  }

  // Whether an object literal has a computed key, which `keyed` makes known.
  private computesKeys(e: Ref<Extract<Expr, { kind: "object" }>>): boolean {
    for (const p of e.props) if (p.kind !== "shorthand" && p.kind !== "spread" && typeof p.key !== "string") return true;
    return false;
  }

  // The name a computed key gives: a literal's, or one a const, an `as const` value or an enum
  // member holds, as its literal type says.
  /** @throws {CompileError} */
  knownKey(this: Mut<this>, key: Ref<Expr>): string {
    let out = "";
    for (const part of keyParts(key)) {
      if (typeof part === "string") out += part;
      else out += this.keyLeaf(leafOf(part));
    }
    return out;
  }
  /** @throws {CompileError} */
  private keyLeaf(this: Mut<this>, leaf: Ref<Expr>): string {
    const given = this.value(leaf);
    // A type parameter an instance bound to a literal, as `K extends keyof T` is, names its key.
    const bound = this.recOf(given);
    const t = bound?.kind === "param" && bound.concrete !== undefined ? bound.concrete : given;
    const r = this.recOf(t);
    if (r?.kind === "literal") return literalKey(r.value);
    // A const holding a number is typed by its number type, so its name comes from its value.
    const local = leaf.kind === "ident" ? this.ctx.lookup(leaf.name, undefined) : undefined;
    const number = local !== undefined ? this.ctx.view().numberKeys.get(local) : undefined;
    if (number !== undefined) return number;
    if (leaf.kind === "ident" && local === undefined && isNumeric(t) && this.ctx.tables().topKeys !== undefined) return this.ctx.tables().topKeys!.read(leaf);
    throw unknownKey(leaf, `this is a '${this.ctx.typing().show(t)}'`);
  }

  /** @throws {CompileError} */
  private identType(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>): Type {
    // A nested function used as a value is a closure made here, from what it uses as it is
    // here, which it borrows from here on.
    const nested = this.nestedFunction(e.name);
    if (nested !== undefined) {
      this.nestedEnv(e, nested, e);
      return this.lc(nested).type;
    }
    const localId = this.ctx.lookup(e.name, { ...e });
    const generic = localId === undefined ? undefined : this.lc(localId).generic;
    // A generic arrow a const holds, as a value, is the function it was lifted to.
    if (generic !== undefined) {
      const name = this.ctx.view().arenas.bodyOf(generic).name;
      const tables = this.ctx.tables();
      const lifted = tables.rewrites.replace(e, { id: e.id, kind: "ident", name, start: e.start, end: e.end });
      return this.typeOf(lifted);
    }
    if (localId === undefined) return this.unboundType(e);
    if (!this.ctx.reachable(localId)) {
      throw new CompileError("E0403", `'${e.name}' is declared in another case of this switch, which jumping straight here skips; declare it before the switch`, e.start, e.end);
    }
    if (this.ctx.tables().session.plain === true) this.ctx.locals().setId(e.id, localId);
    else this.ctx.locals().set(cloneExpr(e), localId);
    const type = this.lc(localId).type;
    const param = this.lc(localId).param;
    const lr = this.recOf(type);
    const held = lr !== undefined && lr.kind === "ref" ? lr.to : type;
    if (this.ctx.st.sharing && param && !this.ctx.exprsState.objects.has(e.id) && this.ctx.typing().interiorMutable(held)) {
      throw new CompileError("E0304", this.ctx.st.counting ? `inside an Rc's 'update', use '${e.name}' only through its fields: its interior-mutable parts are borrowed where they live, and another name for it could replace them` : `inside a shared value's 'update', use '${e.name}' only through its fields: other tasks borrow its interior-mutable parts without the lock, and another name for it could replace them`, e.start, e.end);
    }
    const read = this.ctx.exprsState.asDeclared.has(e.id) ? undefined : this.ctx.narrowed(localId);
    if (read !== undefined) this.ctx.narrowRead(localId, e);
    // A JsValue narrowed by `typeof` to one kind of value is read out of JS, as a new value
    // each time; one narrowed to several stays a JsValue.
    const js = this.ctx.typing().jsRead(type, read);
    if (js === "one") this.ctx.copiesOut().addId(e.id);
    if (js === "several") return this.stillJs(type);
    return read !== undefined ? read : type;
  }

  // A C global read or written, inside `unsafe`: a number, a boolean or a raw pointer, which C
  // code may change at any time.
  /** @throws {CompileError} */
  private cGlobal(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>, writing: boolean): Type {
    const declared = this.ctx.tables().cGlobals.get(e.name)!;
    const node = cloneTypeNode(declared.type);
    const mutable = declared.mutable;
    if (writing && !mutable) throw new CompileError("E0207", `'${e.name}' is a C global declared with 'declare const', which Fish only reads; declare it with 'declare let' to write it`, e.start, e.end);
    this.needsUnsafe(`${writing ? "writing" : "reading"} the C global '${e.name}'`, { start: e.start, end: e.end }, "C code may change it at any time");
    const type = this.ctx.resolveType(node);
    if (!isNumeric(type) && type !== "boolean" && this.kindOf(type) !== "pointer") throw new CompileError("E1002", `the C global '${e.name}' can't be a '${this.ctx.typing().show(type)}'; a C global is a number, a boolean or a raw pointer like 'Ptr<u8>'`, node.start, node.end);
    this.ctx.tables().cGlobalUses.addId(e.id);
    this.ctx.types().set(e, type);
    return type;
  }

  // A name no local binds: `undefined`, a package's const, a top-level const or function, or
  // nothing it can read.
  /** @throws {CompileError} */
  private unboundType(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>): Type {
    if (e.name === "undefined") return "null";
    if (this.ctx.tables().cGlobals.has(e.name)) return this.cGlobal(e, false);
    // A package's const, read from JS.
    const jsConst = this.bodyNamed(e.name);
    if (jsConst !== undefined && jsConst.js !== undefined && jsConst.js.const === true) {
      const node = cloneTypeNode(jsConst.returnType!);
      const js = cloneJsName(jsConst.js);
      const written = this.ctx.resolveType(node);
      const type = this.ctx.tables().typing.jsView(written);
      if (this.ctx.typing().jsConverts(type)) this.ctx.tables().jsExports.setId(e.id, js);
      else this.ctx.tables().jsUses.push(cloneExpr(e));
      return type;
    }
    // A lazy const: its value, made by the first read while the program runs, read where it
    // lives through a reference, or copied when it is a copy type.
    const lazily = this.bodyNamed(`lazy ${e.name}`);
    if (lazily !== undefined) {
      const instance = this.ctx.instanceOf(lazily.bodyId, undefined);
      this.ctx.calls().set(e, instance);
      const type = this.ctx.returnOf(instance, e);
      if (this.ctx.tables().arenas.instanceOf(instance).throws !== undefined) throw new CompileError("E0801", `'${e.name}' is made by an initializer that can throw, which a read can't; catch the error inside the initializer`, e.start, e.end);
      return this.ctx.typing().isCopy(type) ? type : this.ctx.tables().typing.refType(type, false);
    }
    // A top-level const: its value, computed while compiling. An aggregate is read where it
    // lives, through a reference, as a const can't change.
    const constant = this.bodyNamed(`const ${e.name}`);
    if (constant !== undefined) {
      const instance = this.ctx.instanceOf(constant.bodyId, undefined);
      this.ctx.calls().set(e, instance);
      const type = this.ctx.returnOf(instance, e);
      return this.ctx.typing().isCopy(type) || type === "string" ? type : this.ctx.tables().typing.refType(type, false);
    }
    // A declared function named as a value is a closure calling it.
    const declared = this.bodyNamed(e.name);
    if (declared !== undefined && declared.overloads !== undefined) throw new CompileError("E0801", `'${e.name}' is overloaded, so it can't be used as a value yet; pass an arrow that calls it, as in '(x) => ${e.name}(x)'`, e.start, e.end);
    const plain = declared !== undefined && declared.comptime === undefined;
    const generic = declared !== undefined && plain && genericIn(declared) ? { ...declared } : undefined;
    const bodyId = declared !== undefined ? declared.bodyId : undefined;
    if (generic !== undefined) return this.genericValue(generic, e);
    if (plain && bodyId !== undefined) {
      const made = this.functionValue(e, bodyId);
      return made !== undefined ? this.typeOf(made) : this.typeOf(e);
    }
    const message = this.ctx.byName().has(e.name) ? "functions can't be used as values yet"
      : this.ctx.classes().has(e.name) ? "classes can't be used as values yet; construct one with 'new'"
      : this.ctx.enums().has(e.name) ? "an enum can't be used as a value; name one of its members"
      : `cannot find name '${e.name}'${didYouMean(e.name, this.ctx.names(e.start))}`;
    throw new CompileError("E0401", message, e.start, e.end);
  }

  /** @throws {CompileError} */
  private typeOf(this: Mut<this>, e: Ref<Expr>): Type {
    switch (e.kind) {
      // A literal is an i64 unless where it is written gives it another number type.
      case "int":
        if (e.value > I64_MAX) this.ctx.exprsState.oversized.push({ id: e.id, kind: "int", value: e.value, start: e.start, end: e.end });
        return "i64";
      case "float":
        return "f64";
      case "bigint":
        return "bigint";
      // `x satisfies T` checks x against T and keeps x's own type, as TypeScript does.
      case "satisfies": {
        const wanted = this.ctx.resolveType(e.type);
        this.expect(e.expr, wanted);
        const t = this.value(e.expr);
        if (!this.ctx.tables().typing.fits(t, wanted)) throw new CompileError("E0101", `type '${this.ctx.typing().show(t)}' does not satisfy the expected type '${this.ctx.typing().show(wanted)}'`, e.expr.start, e.expr.end);
        return t;
      }
      case "regex":
        return this.regexLiteral(e.pattern, e.flags, e);
      // `s matches T` becomes a call of std's matcher, which a condition narrows `s` to T through.
      case "matches": {
        const wanted = this.ctx.resolveType(e.type);
        const made = this.patternCall(e, e.expr, e.type, wanted, "__patternMatches");
        this.ctx.tables().patternTests.setId(e.id, wanted);
        this.value(made);
        return "boolean";
      }
      // `s matches { kind: "a", x }` tests the pattern as a match arm would. Its names are bound
      // only as an `if`'s whole condition, for its consequent, and borrow from a place there.
      case "matchesPattern": {
        const subject = this.read(e.expr);
        if (bindings(e.pattern).length > 0) {
          if (this.ctx.exprsState.bindingTest !== e.id) throw new CompileError("E0607", "a 'matches' pattern can bind names only as the whole condition of an 'if', whose consequent has them; write '_' for the parts here", e.pattern.start, e.pattern.end);
          if (!this.place(e.expr)) throw new CompileError("E0607", "a 'matches' pattern binding names tests a variable or a field of one; put this value in a 'const' first", e.expr.start, e.expr.end);
        }
        this.pattern(e.pattern, subject, true, false);
        return "boolean";
      }
      case "destructure":
        throw new CompileError("E0004", "a destructuring assignment can only be a statement of its own, as in '[a, b] = [b, a];', since its value can't be used here", e.start, e.end);
      case "null":
        return "null";
      // A throw expression never gives a value, so it fits wherever it is.
      case "throw":
        this.ctx.thrown(e, e.value);
        return "never";
      // `x!` is what an Option holds; it panics when there is nothing. On a value that can't be
      // empty, as `xs[i]!` written for TypeScript's unchecked indexes, it is that value itself.
      case "nonNull": {
        if (e.narrows !== undefined) return this.narrowedReturn(e.expr, e.narrows);
        const given = this.value(e.expr);
        if (this.redundant(e, given)) return given;
        const loaded = this.loaded(e.expr, given);
        // A value narrowed here past what its written check saw holds no Option to open.
        if (!this.ctx.typing().isOption(loaded)) return given;
        return this.held(loaded as UnionType);
      }
      case "bool":
        return "boolean";
      case "ident":
        return this.identType(e);
      // Its literal type, which a string takes it as.
      case "string":
        return this.ctx.tables().typing.literalType(e.value);
      // A string's one-unit string at a `usize` index.
      case "index": {
        if (e.object.kind === "ident") this.ctx.exprsState.objects.add(e.object.id);
        if (e.object.kind === "ident" && (this.ctx.lookup(e.object.name, undefined) === undefined) && this.ctx.enums().has(e.object.name)) return this.enumReverse(e, e.object.name);
        if (this.untuple(e) || this.undict(e)) {
          const now = this.ctx.tables().rewrites.rewritten(e);
          if (now !== undefined) return this.typeOf(now);
          return this.typeOf(e);
        }
        const through = this.value(e.object);
        const object = this.isRefType(through) ? this.ctx.typing().rec(through).to : through;
        // A fixed array's element, checked against its known length when the program runs.
        if (this.isFixed(object)) {
          if (e.optional) throw unsupported("optional index expressions", e);
          const index = this.value(e.index);
          const arg7775_1 = `a fixed array's index is a 'usize', not '${this.ctx.typing().show(index)}'`;
          this.coerce(e.index, index, "usize", arg7775_1);
          const arg7803_1 = this.ctx.typing().rec(object).element;
          return this.ctx.tables().typing.unfolded(arg7803_1);
        }
        const array = this.isArray(object);
        if (this.ctx.typing().isPlainJs(object)) throw new CompileError("E1005", `a 'JsValue' could be anything, as an 'unknown' could, so its elements are read with 'at': '${this.placeText(e.object)}.at(i)'`, e.start, e.end);
        if (!stringLike(this.ctx.tables().typing, object) && !array) throw unsupported(EXPRESSION_FORMS.index, e);
        if (e.optional) throw unsupported("optional index expressions", e);
        if (array && object !== through) this.ctx.coercions().set(e.object, object);
        if (!array) this.text(e.object, object, false);
        const index = this.value(e.index);
        const arg7826_1 = `${array ? "an array" : "a string"}'s index is a 'usize', not '${this.ctx.typing().show(index)}'`;
        this.coerce(e.index, index, "usize", arg7826_1);
        return array ? this.ctx.tables().typing.unfolded(this.ctx.typing().rec(object as ArrayType).element) : "string";
      }
      // Text alone is a literal; with substitutions, a new string.
      case "template":
        if (e.exprs.length === 0) return this.ctx.tables().typing.literalType(e.quasis[0]!);
        {
          let types: Type[] = [];
          for (const x of e.exprs) types.push(this.operand(x));
          if (types.some((t) => this.displays(t))) {
            let exprs: Expr[] = [];
            for (let i: usize = 0; i < e.exprs.length; i++) exprs.push(this.displayed(e.exprs[i]!, types[i]!));
            const made = this.ctx.tables().rewrites.replace(e, templateWith(e, exprs));
            return this.value(made);
          }
          for (let i: usize = 0; i < e.exprs.length; i++) this.joined(e.exprs[i]!, types[i]!, "a template");
        }
        return "string";
      case "member":
        return this.memberValue(e);
      case "object": {
        const tuple = this.ctx.exprsState.tuples.get(e);
        if (tuple !== undefined) return this.tupleLiteral(e, tuple);
        if ((this.ctx.exprsState.shaped.has(e.id) || this.ctx.view().pairs.has(e)) && this.ctx.view().tupleLiterals.has(e)) {
          const parts = this.partTypes(e);
          const shaped = this.shapedTuple(e, parts);
          return this.tupleLiteral(e, shaped);
        }
        if (e.props.some((p) => p.kind === "spread")) return this.objectSpread(e);
        let props: Field[] = [];
        let spans: Span[] = [];
        for (const p of e.props) {
          props.push(this.property(p));
          spans.push({ start: p.start, end: p.end });
        }
        const made = fields(props, spans);
        return this.ctx.tables().typing.objectType(made);
      }
      // An array literal holds its elements' types, each widened as a `let` widens; with none, a
      // declared type has to say what it holds.
      case "array":
        return this.arrayValue(e);
      case "arrow":
        // A generic arrow is a family of functions: a generic function value, named by the
        // function it is lifted to.
        if (e.typeParams.some((p) => !isLifetime(p))) {
          const lifted = this.ctx.liftArrow(e);
          return this.typeOf(lifted);
        }
        const expecting = this.ctx.exprsState.expecting.get(e);
        const unsafe = this.ctx.exprsState.unsafeDepth > 0;
        const owning = this.ctx.exprsState.owning.has(e.id);
        return this.ctx.closure(e, expecting, unsafe, owning);
      // `as` converts between numbers as Rust's does; a boolean or an enum member converts to
      // an integer.
      case "as": {
        if (constAssertion(e)) return this.constAssertion(e.expr);
        const resolved = this.ctx.resolveType(e.type);
        // A type parameter bounded by a union or primitive is reached as its bound is at its
        // definition, and as its argument in each instance.
        const plain = this.plainOf(resolved);
        if (plain !== resolved) {
          this.converted(e, plain);
          return resolved;
        }
        return this.converted(e, resolved);
      }
      case "this":
        if (this.ctx.st.self === undefined) throw new CompileError("E0708", "'this' can only be used inside a class", e.start, e.end);
        if (!this.ctx.thisReady(e)) throw new CompileError("E0703", "'this' can't be used until every field is assigned", e.start, e.end);
        this.ctx.noteThis(e);
        return this.ctx.st.self!.type;
      case "new":
        return this.newValue(e);
      case "tagged":
        if (this.isQuote(e)) return this.quote(e, e.tag.kind === "ident" && e.tag.name === "quoteType");
        {
          const untagged = this.untag(e);
          return this.typeOf(untagged);
        }
      case "call": {
        const { type, what } = this.call(e);
        if (type === "void") throw new CompileError("E0118", `${what} does not return a value`, e.start, e.end);
        return type;
      }
      case "match":
        return this.match(e, true);
      case "pipe":
        return this.pipe(e, true);
      case "unsafe":
        this.ctx.exprsState.unsafeDepth++;
        try {
          return this.value(e.expr);
        } finally {
          this.ctx.exprsState.unsafeDepth--;
        }
      // Checked as the code it is; it runs while compiling, and codegen bakes its value.
      case "comptime":
        this.ctx.enterComptime();
        try {
          return this.value(e.expr);
        } finally {
          this.ctx.leaveComptime();
        }
      case "yield":
        if (this.ctx.st.generator && this.ctx.st.yieldable.has(e)) return this.ctx.yielding(e);
        if (this.ctx.st.generator) throw unsupported("'yield' inside expressions", e);
        throw new CompileError("E0606", "'yield' can only be used inside a 'function*'", e.start, e.end);
      case "unary": {
        if (e.op === "await") {
          const gives = this.awaited(e);
          if (gives === "void") throw new CompileError("E0305", "this Promise gives nothing once awaited, so its value can't be used", e.start, e.end);
          return gives;
        }
        const deleted = e.op === "delete" ? this.dictEntry(e.operand) : undefined;
        // JavaScript's delete gives true whether or not the key was there.
        if (deleted !== undefined) {
          const at = { start: e.start, end: e.end };
          const removed = this.dictMethod(deleted.object, "delete", [deleted.key], e);
          const id = nextId(this.ctx.tables().ids);
          const right: Expr = { id: nextId(this.ctx.tables().ids), kind: "bool", value: true, ...at };
          const or: Expr = { id, kind: "binary", op: "||", left: removed, right, ...at };
          const made = this.become(e, or);
          return this.typeOf(made);
        }
        if (e.op !== "-" && e.op !== "!" && e.op !== "~") throw new CompileError("E0801", `operator '${e.op}' is not supported yet`, e.start, e.end);
        const operand = this.operand(e.operand);
        // A brand's operators work on its base; a unit negated keeps its unit.
        const type = this.ctx.typing().unbranded(operand);
        // The smallest i64 is written as the negation of a literal one past the largest.
        if (e.op === "-" && e.operand.kind === "int" && e.operand.value === I64_MAX + 1n) this.ctx.exprsState.fitted.add(e.operand.id);
        // A vector negates lane by lane, wrapping as its other operators do; a mask takes '!'.
        const lanes = this.ctx.typing().simd(type);
        if (lanes !== undefined) {
          const lane = lanes.element;
          if (lane === "boolean" ? e.op === "!" : e.op === "-" ? isFloat(lane) || (isInteger(lane) && integerInfo(lane).signed) : e.op === "~" && isInteger(lane)) return type;
          throw new CompileError("E0103", `operator '${e.op}' cannot be applied to '${this.ctx.typing().show(type)}'`, e.start, e.end);
        }
        if (e.op === "!" ? type !== "boolean" : type !== "bigint" && (e.op === "~" ? !isInteger(type) : !isNumeric(type))) {
          throw new CompileError("E0103", `operator '${e.op}' cannot be applied to type '${this.ctx.typing().show(type)}'`, e.start, e.end);
        }
        if (e.op === "-" && isInteger(type) && !integerInfo(type).signed) {
          throw new CompileError("E0110", `'${this.ctx.typing().show(type)}' is unsigned, so it can't be negated; convert it to a signed type with 'as' first`, e.start, e.end);
        }
        const brand = this.recOf(operand);
        return e.op === "-" && brand?.kind === "brand" && brand.unit !== undefined ? operand : type;
      }
      case "assign":
        return this.assignValue(e);
      case "update": {
        if (this.staticWrite(e)) throw new CompileError("E0705", "a static setter gives no value, so an assignment to it can only be a statement of its own", e.start, e.end);
        const entry = this.dictEntry(e.operand);
        if (entry !== undefined) throw this.dictWrite(entry.place);
        const target = this.assignable(e.operand, true);
        // A loose brand takes back the base `++` gives; a strict one or a unit only through `as`.
        const brand = this.recOf(target);
        if (brand?.kind === "brand" && isNumeric(brand.base)) {
          if (brand.loose === true) return target;
          throw new CompileError("E0103", `operator '${e.op}' gives a '${this.ctx.typing().show(brand.base)}', which a '${this.ctx.typing().show(target)}' is made from only with 'as'; write it as an assignment, like 'x = (x ${e.op[0]} 1) as ${this.ctx.typing().show(target)}'`, e.start, e.end);
        }
        if (!isNumeric(target) && target !== "bigint") throw new CompileError("E0103", `operator '${e.op}' cannot be applied to type '${this.ctx.typing().show(target)}'`, e.start, e.end);
        return target;
      }
      case "conditional":
        return this.conditionalValue(e);
      case "binary":
        return this.binaryValue(e);
      // A spread anywhere but in an array literal or a call filling a rest parameter.
      case "spread":
        throw new CompileError("E0408", "'...' spreads into an array literal, or as an argument into a rest parameter, as in 'function f(...xs: T[])'; it can't be used here yet", e.start, e.end);
      // Checked as the arrow it is rewritten to, which `value` reads in its place.
      case "instantiation":
        this.instantiationArrow(e);
        return this.value(e);
      case "meta":
        if (e.name === "import.meta") throw new CompileError("E0801", `meta properties are not supported yet; 'import.meta' is read through its members ${IMPORT_META_MEMBERS.join(", ")}, or destructured into them`, e.start, e.end);
        throw unsupported(EXPRESSION_FORMS.meta, e);
      default:
        throw unsupported(expressionForm(e.kind), e);
    }
  }

  /** @throws {CompileError} */
  private memberValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): Type {
    if (e.object.kind === "super" && this.superDelegated(e.name)) {
      const through = this.throughEmbedded(e);
      const made = this.become(e, through);
      return this.typeOf(made);
    }
    // A static property of a package's class.
    const jsClass = e.object.kind === "ident" && (this.ctx.lookup(e.object.name, undefined) === undefined) ? this.ctx.view().jsClasses.get(e.object.name) : undefined;
    if ((jsClass !== undefined)) {
      const m = this.jsStatic(jsClass, e.name, e);
      if (m.kind !== "property") throw new CompileError("E0503", `'${e.name}' is a method of '${jsClass.name}'; call it`, e.start, e.end);
      const declared = (m.type !== undefined) ? this.ctx.resolveType(m.type) : this.ctx.tables().typing.blockType("JsValue");
      const optional = m.optional === true ? this.ctx.tables().typing.unionType([declared, "null"]) : declared;
      const view = this.ctx.tables().typing.jsView(optional);
      return this.crossing(view, `'${jsClass.name}.${e.name}' is a`, e);
    }
    if (e.object.kind === "ident" && isTypedName(e.object.name) && (this.ctx.lookup(e.object.name, undefined) === undefined) && !this.ctx.classes().has(e.object.name)) {
      if (e.name !== "BYTES_PER_ELEMENT" || e.object.name === "ArrayBuffer") throw new CompileError("E0502", `'${e.object.name}' has no static property '${shownName(e.name)}'`, e.start, e.end);
      const size: Expr = { id: nextId(this.ctx.tables().ids), kind: "int", value: BigInt(typedSize(typedNamed(e.object.name)!)), start: e.start, end: e.end };
      const made = this.become(e, size);
      return this.typeOf(made);
    }
    if (this.isNumberGlobal(e.object) && NUMBER_PREDICATES[e.name] === undefined && e.name !== "parseInt" && e.name !== "parseFloat") {
      const constant = numberConstant(e.name, nextId(this.ctx.tables().ids), e);
      if (constant === undefined) throw new CompileError("E0503", `'Number.${e.name}' is a function, or not in Fish yet; the constants are ${NUMBER_CONSTANTS.join(", ")}`, e.start, e.end);
      const made = this.become(e, constant);
      return this.typeOf(made);
    }
    const type = e.object.kind === "ident" && (e.name === "MAX" || e.name === "MIN") ? integerNamed(e.object.name) : undefined;
    if (type !== undefined && this.unhidden(type)) {
      const bounds = range(type);
      const value: bigint = e.name === "MAX" ? bounds[1] : bounds[0];
      const bound: Expr = { id: nextId(this.ctx.tables().ids), kind: "int", value, start: e.start, end: e.end };
      const made = this.become(e, bound);
      this.retype(made, type, false);
      return type;
    }
    if (this.isMath(e.object)) {
      if (MATH_CONSTANTS[e.name] === undefined) throw new CompileError("E0503", `'Math.${e.name}' is a function, or not in Fish yet; the constants are ${Object.keys(MATH_CONSTANTS).join(", ")}`, e.start, e.end);
      this.ctx.tables().maths.addId(e.id);
      return "f64";
    }
    const property = this.staticProperty(e);
    if ((property !== undefined)) {
      const read = this.staticRead(e, property);
      const made = this.become(e, read);
      return this.typeOf(made);
    }
    // `Color.Red` names an enum member, whose value is known; the enum's name is no value.
    const named = e.object.kind === "ident" && (this.ctx.lookup(e.object.name, undefined) === undefined) ? this.ctx.enums().get(e.object.name) : undefined;
    if (named !== undefined && named.data !== undefined) return this.variant(e, named, true);
    if (named !== undefined && e.object.kind === "ident") {
      const found = this.ctx.enumMember(e.object.name, e.name);
      if (found === undefined) throw new CompileError("E0502", `property '${e.name}' does not exist on enum '${e.object.name}'${didYouMean(e.name, this.ctx.enumMemberNames(e.object.name))}`, e.start, e.end);
      return found;
    }
    if (e.object.kind === "ident") this.ctx.exprsState.objects.add(e.object.id);
    const through = this.linked(e) ? this.unwrapped(e.object, e.optional) : this.value(e.object);
    const tr = this.recOf(through);
    const object = this.ctx.typing().unfold(tr?.kind === "ref" ? tr.to : through);
    if (object === "never") return "never";
    const or = this.recOf(object);
    const orKind = or !== undefined ? or.kind : undefined;
    const dict = or !== undefined && or.kind === "map" && or.dict !== undefined;
    const isSet = or !== undefined && or.kind === "map" && or.set === true;
    // A field read through a reference loads what it points to; a getter gets the pointer.
    if (orKind === "unknown") throw this.unnarrowed(e);
    if (orKind === "shared") return this.sharedField(e, object as SharedType);
    if (orKind === "block") return this.blockProperty(e, object as BlockType);
    if (orKind === "dyn") return this.dynField(e, object as DynType);
    if (orKind === "handle" && e.name === "isFinished" && this.ctx.typing().rec(object as HandleType).joined === undefined) {
      if (this.linked(e)) throw unsupported("optional chains reading 'isFinished'", e);
      this.loadThrough(e, object, through);
      this.ctx.tables().finishedReads.addId(e.id);
      return "boolean";
    }
    const rx = this.asRegex(object);
    if (rx !== undefined) {
      if (object !== through) this.ctx.coercions().set(e.object, object);
      const lowered = this.ctx.tables().typing.lower(object);
      return this.regexMember(e, rx, lowered !== rx);
    }
    const shared = orKind === "union" ? unionField(this.ctx.tables().typing, object as UnionType, e.name, e) : undefined;
    if (shared !== undefined) {
      this.loadThrough(e, object, through);
      return this.linked(e) ? this.optional(shared, { start: e.start, end: e.end }) : shared;
    }
    if (orKind === "class") this.cls(object as ClassType);
    // A dictionary's property is the entry under that key, as `o[k]` reads it.
    if (dict) {
      if (this.linked(e)) throw unsupported("optional chains reading a dictionary", e);
      if (this.ctx.exprsState.writing === e.id) throw this.dictWrite(e);
      this.ctx.exprsState.once.add(e.object.id);
      const key: Expr = { id: nextId(this.ctx.tables().ids), kind: "string", value: e.name, start: e.start, end: e.end };
      const made = this.dictCall(e, e.object, "get", [key]);
      return this.typeOf(made);
    }
    // A Map's or a Set's one property is its size, the number of entries it holds.
    if (orKind === "map") {
      if ((isSet ? SET_METHODS : MAP_METHODS).has(e.name)) throw new CompileError("E0503", `'${isSet ? "Set" : "Map"}' methods can only be called, like 'm.${e.name}(...)'`, e.start, e.end);
      if (e.name !== "size") throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(object)}'${didYouMean(e.name, ["size", ...(isSet ? SET_METHODS : MAP_METHODS)])}`, e.start, e.end);
      this.loadThrough(e, object, through);
      return this.linked(e) ? this.optional("usize", { start: e.start, end: e.end }) : "usize";
    }
    // A tuple's one property is its length: the count of its elements, up to the last
    // optional one there.
    if (this.ctx.typing().isTuple(object) && this.ctx.typing().rec(object as ObjectType).match !== true && e.name === "length") {
      this.loadThrough(e, object, through);
      return this.linked(e) ? this.optional("usize", { start: e.start, end: e.end }) : "usize";
    }
    // A fixed array's one property is its length, known while compiling.
    if (this.isFixed(object)) {
      if (e.name !== "length") throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(object)}'${didYouMean(e.name, ["length"])}`, e.start, e.end);
      this.loadThrough(e, object, through);
      return "usize";
    }
    // An array's properties are its length and its capacity, the room before a push grows it;
    // capacity isn't JavaScript's.
    if (this.isArray(object)) {
      const typed = this.ctx.tables().typing.typedName(object);
      if (typed !== undefined && TYPED_MEMBERS.has(e.name)) return this.typedMember(e, typed);
      if (ARRAY_METHODS.has(e.name)) throw new CompileError("E0503", `array methods can only be called, like 'a.${e.name}(...)'`, e.start, e.end);
      // A shared value's array is read as a copy, which has only the room it needs.
      if (e.name === "capacity" && this.ctx.copiesOut().has(e.object)) throw new CompileError("E0304", `a shared value's array is read as a copy, so read its capacity inside '${this.placeText(e.object).split(".")[0]}.update(...)'`, e.start, e.end);
      if (e.name !== "length" && e.name !== "capacity") throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(object)}'${didYouMean(e.name, ["length", "capacity", ...ARRAY_METHODS])}`, e.start, e.end);
      this.loadThrough(e, object, through);
      return this.linked(e) ? this.optional("usize", { start: e.start, end: e.end }) : "usize";
    }
    // A string's one property is its length in UTF-16 code units, a type parameter's bounded
    // by strings included.
    const plain = this.plainOf(object);
    if (stringLike(this.ctx.tables().typing, plain)) {
      if (stringMethods(this.ctx.tables().typing)[e.name] !== undefined) throw new CompileError("E0503", `string methods can only be called, like 's.${e.name}(...)'`, e.start, e.end);
      if (e.name !== "length") throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type 'string'${didYouMean(e.name, ["length", ...Object.keys(stringMethods(this.ctx.tables().typing))])}`, e.start, e.end);
      const linked = this.linked(e);
      this.text(e.object, plain, linked);
      return this.linked(e) ? this.optional("usize", { start: e.start, end: e.end }) : "usize";
    }
    if (this.delegated(object, e.name)) {
      const through = this.throughEmbedded(e);
      const made = this.become(e, through);
      return this.typeOf(made);
    }
    const own = typeof object !== "string" && orKind !== undefined && orKind !== "closure" ? this.ctx.typing().field(object, e.name) : undefined;
    const found: Field | undefined = own !== undefined ? { ...own } : undefined;
    const classId = orKind === "class" ? this.ctx.classOf(object as ClassType) : undefined;
    const getter = found === undefined && classId !== undefined ? this.inheritedIn(classId, "getters", e.name) : undefined;
    if (getter !== undefined) {
      const access = getter.access;
      const declaring = getter.declared ?? getter.owner!;
      const getterId = getter.bodyId;
      this.visible(access, declaring, e.name, e);
      const instance = this.ctx.instanceOf(getterId, undefined);
      this.ctx.calls().set(e, instance);
      const declared = this.abstractDeclaration(e, "getters");
      const returnsFrom = declared !== undefined ? declared.bodyId : getterId;
      const run = this.ctx.instanceOf(returnsFrom, undefined);
      const returns = this.ctx.returnOf(run, e);
      // A getter's reference borrows from its object.
      if (this.ctx.typing().holdsRef(returns)) this.borrowsAt(e, [cloneExpr(e.object)]);
      return this.linked(e) ? this.optional(returns, { start: e.start, end: e.end }) : returns;
    }
    const method = found === undefined && classId !== undefined ? this.inheritedIn(classId, "methods", e.name)?.bodyId : undefined;
    if (method !== undefined) {
      const object: Ref<Expr> = e.object;
      const held = object.kind === "ident" ? `${object.name}` : "";
      if (object.kind !== "this" && held === "") throw new CompileError("E0801", `a method used as a value needs its object in a variable; write 'const o = ...' first, then use 'o.${e.name}'`, e.start, e.end);
      const made = this.methodValue(e.id, { start: e.start, end: e.end }, { start: object.start, end: object.end }, object.kind === "this", held, `${e.name}`, method);
      return this.typeOf(made);
    }
    if (found === undefined && classId !== undefined && this.inheritedIn(classId, "setters", e.name) !== undefined) throw new CompileError("E0208", `property '${e.name}' has a setter but no getter`, e.start, e.end);
    if (found === undefined) throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(object)}'${didYouMean(e.name, this.memberNames(object))}`, e.start, e.end);
    if (orKind === "class") {
      const declaring = this.declaring(object as ClassType, e.name);
      this.visible(found.access, declaring, e.name, e);
    }
    // Through a type parameter the field has its bound's type, and in an instance the
    // concrete class may give it with a getter.
    const stored = this.ctx.tables().typing.lower(object);
    const sr = this.recOf(stored);
    if (stored !== object && sr?.kind === "class" && this.ctx.typing().field(stored as ClassType, e.name) === undefined) {
      const concrete = this.inheritedOf(stored as ClassType, "getters", e.name)!.bodyId;
      const instance = this.ctx.instanceOf(concrete, undefined);
      this.ctx.returnOf(instance, e);
      this.ctx.calls().set(e, instance);
    }
    if (!this.ctx.held().calls.has(e)) this.loadThrough(e, object, through);
    const unfolded = this.ctx.tables().typing.unfolded(found.type);
    if (this.linked(e)) return this.optional(unfolded, { start: e.start, end: e.end });
    const narrowed = this.ctx.held().calls.has(e) || this.ctx.exprsState.asDeclared.has(e.id) ? undefined : this.ctx.narrowedField(e);
    if (narrowed === undefined) {
      this.ctx.instance().narrowedFields?.delete(e);
      return unfolded;
    }
    if (this.ctx.instance().narrowedFields === undefined) this.ctx.instance().narrowedFields = new NodeMap<Expr, Type>();
    this.ctx.instance().narrowedFields?.setId(e.id, unfolded);
    return narrowed;
  }

  /** @throws {CompileError} */
  private arrayValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "array" }>>): Type {
    if (e.elements.some((x) => x === undefined)) throw unsupported("holes in array literals", e);
    const fromObject = this.ctx.view().objectReads.get(e);
    if (fromObject !== undefined && !this.ctx.exprsState.wanted.has(e)) {
      const read = this.objectRead(fromObject.name, fromObject.object).type;
      this.expect(e, read);
    }
    const tuple = this.ctx.exprsState.tuples.get(e);
    if (tuple !== undefined) return this.tupleLiteral(e, tuple);
    // A pair in `new Map([[k, v]])` is a tuple of what it holds.
    if (this.ctx.view().pairs.has(e)) {
      let parts: Type[] = [];
      for (const x of e.elements) {
        if (x === undefined) continue;
        const read = this.value(x);
        const t = this.ctx.typing().widenLet(read);
        this.ctx.exprsState.once.add(x.id);
        parts.push(t);
      }
      const pair = this.ctx.tables().typing.tupleType(parts);
      return this.tupleLiteral(e, pair);
    }
    // `Array.of<T>(...)`: an array of T, its elements checked against it.
    const written = this.ctx.view().ofElements.get(e);
    if (written !== undefined) {
      // Resolved as an array's element is, so references and functions get the same rules.
      const node: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "array", element: cloneTypeNode(written), start: written.start, end: written.end };
      const resolved = this.ctx.resolveType(node);
      const element = this.ctx.typing().rec(resolved as ArrayType).element;
      for (const x of e.elements) {
        if (x === undefined) continue;
        this.expect(x, element);
        const t = this.value(x);
        this.coerceAs(x, t, element, "type ", " is not assignable to type ", "");
      }
      return this.ctx.tables().typing.arrayType(element);
    }
    const inline = this.ctx.exprsState.fixedLiterals.get(e);
    if (inline !== undefined) {
      const count = e.elements.length;
      if (count !== this.ctx.typing().rec(inline).size) throw new CompileError("E0117", `type '${this.ctx.typing().show(inline)}' holds ${this.ctx.typing().rec(inline).size} element${this.ctx.typing().rec(inline).size === 1 ? "" : "s"}, but this literal has ${count}`, e.start, e.end);
      for (const x of e.elements) if (x !== undefined && x.kind === "spread") throw unsupported("spread elements in fixed array literals", x);
      for (const x of e.elements) {
        if (x === undefined) continue;
        const t = this.value(x);
        this.coerceAs(x, t, this.ctx.typing().rec(inline).element, "type ", " is not assignable to type ", "");
      }
      return inline;
    }
    if (this.ctx.exprsState.shaped.has(e.id) && e.elements.every((x) => x !== undefined && x.kind !== "spread")) {
      const parts = this.partTypes(e);
      const shaped = this.shapedTuple(e, parts);
      return this.tupleLiteral(e, shaped);
    }
    // A spread gives an array's elements: those of an array itself, or of what a string, a
    // generator, a Map or a Set gives, as `Array.from` would. Its elements type the others
    // when nothing else does.
    let spreads = new NodeMap<Expr, Type>();
    let spreadTypes: Type[] = [];
    for (const x of e.elements) {
      if (x === undefined || x.kind !== "spread") continue;
      const t = this.spreadElements(x);
      if (t !== "never" && this.ctx.typing().holdsMut(t)) throw unsupported("spreads of arrays of mutable references", x.value);
      // Owned elements spread where references are wanted would each need borrowing in place.
      const wanted = this.ctx.exprsState.wanted.get(e);
      if (wanted !== undefined && t !== "never" && this.ctx.typing().holdsRef(wanted) && !this.ctx.typing().holdsRef(t)) throw unsupported("spreads of owned values into arrays of references", x.value);
      spreads.setId(x.id, t);
      spreadTypes.push(t);
    }
    const first = spreadTypes.length > 0 ? spreadTypes[0] : undefined;
    if (first !== undefined && !this.ctx.exprsState.wanted.has(e)) for (const x of e.elements) if (x !== undefined && x.kind !== "spread") this.expect(x, first);
    // Closures meeting the callable an annotation expects of each element are boxed into it.
    const want = this.ctx.exprsState.wanted.get(e);
    const callable = typeof want !== "string" && this.kindOf(want) === "dyn" && this.ctx.typing().callableOf.has(this.ctx.typing().rec(want as DynType).of) ? want : undefined;
    const promise = typeof want !== "string" && this.kindOf(want) === "dyn" && this.ctx.typing().promiseElement(this.ctx.typing().rec(want as DynType).of) !== undefined ? want : undefined;
    let given: Type[] = [];
    for (const x of e.elements) if (x !== undefined) given.push(this.elementValue(x, spreads, callable, promise, want));
    const fromSpreads = spreads.size > 0 && !this.ctx.exprsState.wanted.has(e);
    const element = given.length === 0 ? "never" : fromSpreads ? this.ctx.tables().typing.unionType(spreadTypes.slice()) : this.ctx.tables().typing.unionType(given.slice());
    let i: usize = 0;
    for (const x of e.elements) {
      if (x === undefined) continue;
      const at = i;
      i++;
      if (given[at] === element || this.ctx.tables().typing.sameLowered(given[at]!, element)) continue;
      // A spread's elements are each converted to the array's type, which has to hold them.
      if (spreads.has(x)) {
        if (!this.ctx.tables().typing.fits(given[at]!, element)) throw new CompileError("E0101", `this spread gives '${this.ctx.typing().show(given[at]!)}' elements, which an array of '${this.ctx.typing().show(element)}' can't hold`, x.start, x.end);
        continue;
      }
      const t = this.ctx.held().types.get(x)!;
      this.coerceAs(x, t, element, "type ", " is not assignable to type ", ", the type of the spread's elements");
    }
    return this.ctx.tables().typing.arrayType(element);
  }

  // An array literal's element's type: a spread's elements, a closure or future boxed into the
  // callable or Promise the literal is wanted as, or the element's type widened as a `let` widens.
  /** @throws {CompileError} */
  private elementValue(this: Mut<this>, x: Ref<Expr>, spreads: Ref<NodeMap<Expr, Type>>, callable: Type | undefined, promise: Type | undefined, want: Type | undefined): Type {
    const spread = spreads.get(x);
    if (spread !== undefined) return spread;
    const t = this.value(x);
    const boxed = typeof t !== "string" && ((this.ctx.typing().kindOf(t) === "closure" && callable !== undefined) || (this.ctx.typing().kindOf(t) === "future" && promise !== undefined));
    if (boxed) {
      const into = (callable ?? promise)!;
      this.coerceAs(x, t, into, "type ", " is not assignable to type ", "");
      return into;
    }
    if (typeof t !== "string" && this.ctx.typing().kindOf(t) === "closure") throw unsupported("arrays of functions", x);
    // A borrow where an owned element is wanted is read through, as one assigned to a variable is.
    if (want !== undefined && this.isRefType(t) && !this.ctx.typing().holdsRef(want)) {
      this.coerceAs(x, t, want, "type ", " is not assignable to type ", "");
      return want;
    }
    const widened = this.ctx.typing().widenLet(t);
    if (widened !== t) this.coerce(x, t, widened, "");
    return widened;
  }

  /** @throws {CompileError} */
  private assignValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" }>>): Type {
    if (this.staticWrite(e)) throw new CompileError("E0705", "a static setter gives no value, so an assignment to it can only be a statement of its own", e.start, e.end);
    if (this.abortHandler(e)) throw new CompileError("E0801", "setting 'onabort' gives no value to use, so write it as a statement of its own", e.start, e.end);
    const op = assignedWith(e.op);
    if (e.op === "??=") throw new CompileError("E0801", "a '??=' assignment gives no value to use yet, so write it as a statement of its own", e.start, e.end);
    if (op === undefined) throw new CompileError("E0801", `operator '${e.op}' is not supported yet`, e.start, e.end);
    const entry = this.dictEntry(e.target);
    if (entry !== undefined) {
      if (op !== "=") throw this.dictWrite(entry.place);
      if (this.ctx.exprsState.statementAssign !== e.id) throw new CompileError("E0801", "writing a dictionary's entry gives no value to use, so write it as a statement of its own", e.start, e.end);
      const made = this.dictCall(e, entry.object, "set", [entry.key, cloneExpr(e.value)]);
      return this.typeOf(made);
    }
    const target = this.assignable(e.target, op !== "=");
    const place = this.bare(e.target);
    if (op === "=") this.expect(e.value, target);
    const assigned = op === "=" ? this.value(e.value) : this.read(e.value);
    if (op === "=") this.readOnlySubarray(e.value);
    // A variable whose type is still open takes the integer type assigned to it.
    if (op === "=" && isInteger(assigned) && assigned !== target && this.ctx.infer(place, assigned)) return assigned;
    let type: Type;
    if (op === "=") type = assigned;
    else if (op === "+" && this.ctx.typing().unbranded(target) === "string") {
      const widened = this.widen(e.value, assigned);
      type = this.join(place, target, e.value, widened);
    } else if (op === "**") {
      const widened = this.widen(e.value, assigned);
      type = this.power(place, target, e.value, widened, e);
    } else {
      const widened = this.widen(e.value, assigned);
      const [a, b] = this.sameNumbers(place, target, e.value, widened);
      type = binaryType(this.ctx.tables().typing, op, a, b, { start: e.start, end: e.end });
    }
    // A parameter typed by an object type or interface takes any value with its members, so
    // what it holds may have more fields than any value written here.
    const param = place.kind === "ident" ? this.localOfId(place.id) : undefined;
    const paramName = param !== undefined && param.param ? param.name : undefined;
    if (op === "=" && paramName !== undefined && this.kindOf(target) === "param" && !this.ctx.tables().typing.fits(type, target)) {
      throw new CompileError("E0101", `'${paramName}' takes any value with the members of '${this.ctx.typing().show(target)}', which may have more, so it can't be given a '${this.ctx.typing().show(type)}'; declare 'let ${paramName}2: ${this.ctx.typing().show(target)} = ${paramName}' to hold just those`, e.start, e.end);
    }
    this.coerceAs(e.value, type, target, "type ", " is not assignable to type ", "");
    // A handle's property is written in JS, with the value converted.
    if (this.ctx.view().jsMembers.has(place)) {
      this.givenToJs(e.value, assigned);
      // What JS is given is JS's to keep, so nothing is left to be the assignment's value.
      if (this.ctx.typing().keptByJs(target) && this.ctx.exprsState.statementAssign !== e.id) throw new CompileError("E1005", `a callback or a Promise written to property '${placeName(place)}' goes to JS, so the assignment has no value to use; write it as a statement of its own`, e.start, e.end);
    }
    const found = place.kind === "ident" ? this.localOfId(place.id) : undefined;
    const local: Local | undefined = found !== undefined ? { ...found } : undefined;
    if (local !== undefined && typeof local.type !== "string" && this.ctx.typing().kindOf(local.type) === "ref" && !this.ctx.held().coercions.has(place)) this.rebind(local, e.value);
    const narrow = local !== undefined ? this.ctx.narrowed(local.localId) : undefined;
    if (local !== undefined && op === "=" && this.ctx.held().coercions.has(place) && narrow !== undefined && this.isRefType(narrow) && !this.ctx.tables().typing.fits(type, this.ctx.typing().rec(narrow).to)) this.ctx.rewritten(local.localId, e);
    if (local !== undefined && op === "=") this.ctx.forget(local.localId, e);
    return target;
  }

  /** @throws {CompileError} */
  private conditionalValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "conditional" }>>): Type {
    this.condition(e.cond);
    const proven = this.ctx.proves(e.cond);
    if (ruledOut(proven.yes)) return this.valueAssuming(proven.no, e.else, false);
    if (ruledOut(proven.no)) return this.valueAssuming(proven.yes, e.then, false);
    // An arrow chosen against nothing is stored as an optional callback, so it owns what it captures.
    const absent = (x: Ref<Expr>) => (x.kind === "ident" && x.name === "undefined") || x.kind === "null";
    if (e.then.kind === "arrow" && absent(e.else)) this.ctx.exprsState.owning.add(e.then.id);
    if (e.else.kind === "arrow" && absent(e.then)) this.ctx.exprsState.owning.add(e.else.id);
    let then = this.valueAssuming(proven.yes, e.then, false);
    let otherwise = this.valueAssuming(proven.no, e.else, false);
    [then, otherwise] = this.sameNumbers(e.then, then, e.else, otherwise);
    if (then === otherwise) return then;
    // Two references lend shared what both point to, or a type both fit; otherwise a side
    // that borrows gives its value.
    if (this.isRefType(then) && this.isRefType(otherwise)) {
      const a = this.ctx.typing().rec(then as RefType).to;
      const b = this.ctx.typing().rec(otherwise as RefType).to;
      if (this.ctx.typing().rec(then as RefType).mutable && this.ctx.typing().rec(otherwise as RefType).mutable && this.ctx.tables().typing.lower(a) === this.ctx.tables().typing.lower(b)) return then;
      const candidates = [a, b, this.paramBound(a), this.paramBound(b)];
      let common: Type | undefined = undefined;
      for (const t of candidates) if (common === undefined && t !== undefined && this.ctx.tables().typing.fits(a, t) && this.ctx.tables().typing.fits(b, t)) common = t;
      if (common !== undefined) {
        const shared = this.ctx.tables().typing.refType(common, false);
        this.coerce(e.then, then, shared, "");
        this.coerce(e.else, otherwise, shared, "");
        return shared;
      }
    }
    // A reference against nothing is a reference or nothing.
    const option = this.isRefType(then) && otherwise === "null" ? this.ctx.tables().typing.unionType([then, "null"]) : this.isRefType(otherwise) && then === "null" ? this.ctx.tables().typing.unionType([otherwise, "null"]) : undefined;
    if (option !== undefined) {
      this.coerce(e.then, then, option, "");
      this.coerce(e.else, otherwise, option, "");
      return option;
    }
    if (this.isRefType(then) || this.isRefType(otherwise)) {
      then = this.loaded(e.then, then);
      otherwise = this.loaded(e.else, otherwise);
    }
    if (then === otherwise) return then;
    // A tuple of literals, as `as const` writes one, beside a tuple it fits is that tuple, since a
    // union of tuples can't be destructured.
    if (this.ctx.typing().isTuple(then) && this.ctx.typing().isTuple(otherwise)) {
      const wider = this.ctx.tables().typing.fits(otherwise, then) ? then : this.ctx.tables().typing.fits(then, otherwise) ? otherwise : undefined;
      if (wider !== undefined) {
        this.coerce(e.then, then, wider, "");
        this.coerce(e.else, otherwise, wider, "");
        return wider;
      }
    }
    // An object beside one it fits with no field left behind, as `{}` beside a type of optional
    // fields, is that type, since the union of the two would be read as either.
    const holding = this.holdingAll(then, otherwise) ? then : this.holdingAll(otherwise, then) ? otherwise : undefined;
    if (holding !== undefined) {
      this.coerce(e.then, then, holding, "");
      this.coerce(e.else, otherwise, holding, "");
      return holding;
    }
    return bothSides<C, Expressions<C>>(this, e, then, otherwise);
  }

  // Whether `whole` is a plain object type `part` fits whose fields are all among its own.
  private holdingAll(this: Mut<this>, whole: Type, part: Type): boolean {
    const w = this.recOf(whole);
    const p = this.recOf(part);
    if (w === undefined || p === undefined || w.kind !== "object" || p.kind !== "object" || this.ctx.typing().isTuple(whole) || this.ctx.typing().isTuple(part)) return false;
    return p.fields.every((f) => w.fields.some((g) => g.name === f.name)) && this.ctx.tables().typing.fits(part, whole);
  }

  // The bound of a type parameter.
  private paramBound(t: Type): Type | undefined {
    const r = this.recOf(t);
    return r !== undefined && r.kind === "param" ? r.bound : undefined;
  }

  /** @throws {CompileError} */
  private binaryValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type {
    if (this.presence(e)) return "boolean";
    // The migration lint rewrites loose equality to strict, so native code never uses it.
    if (e.op === "==" || e.op === "!=") throw new CompileError("E0802", `'${e.op}' is not supported; use '${e.op}='`, e.start, e.end);
    if (e.op === "&&" || e.op === "||") {
      // The right side runs only when the left is true, for `&&`, or false, for `||`.
      const left = this.operand(e.left);
      const proven = this.ctx.proves(e.left);
      const right = this.valueAssuming(e.op === "&&" ? proven.yes : proven.no, e.right, true);
      return binaryType(this.ctx.tables().typing, e.op, left, right, { start: e.start, end: e.end });
    }
    if (e.op === "===" || e.op === "!==") {
      try {
        return this.compared(e);
      } catch (err) {
        // A check against `null` or a literal that a narrowed variable can't be is redundant, as
        // TypeScript allows, so the variable is compared as declared.
        if (!(err instanceof CompileError && err.code === "E0112") || !this.asDeclared(e)) throw err;
        return this.compared(e);
      }
    }
    if (e.op === "instanceof") return instanceofCheck<C, Expressions<C>>(e, this);
    if (e.op === "**") {
      const left = this.operand(e.left);
      const right = this.operand(e.right);
      return this.power(e.left, left, e.right, right, e);
    }
    if (e.op === "??") return this.orElse(e);
    if (e.op === "in" && e.left.kind === "privateName") {
      throw new CompileError("E0802", `'${e.left.name} in' can't be used: Fish has no run-time reflection, and a value's class is known while compiling`, e.start, e.end);
    }
    if (e.op === "in") {
      if (e.right.kind === "ident") this.ctx.exprsState.objects.add(e.right.id);
      const tested = this.value(e.right);
      this.ctx.exprsState.once.add(e.right.id);
      if (this.dictOf(tested) !== undefined) {
        const key = this.dictKey(e.left);
        const made = this.dictCall(e, e.right, "has", [key]);
        return this.typeOf(made);
      }
      return keyCheck<C, Expressions<C>>(e, this);
    }
    if (!SUPPORTED_OPERATORS.has(e.op)) throw new CompileError("E0801", `operator '${e.op}' is not supported yet`, e.start, e.end);
    const left = this.operand(e.left);
    const right = this.operand(e.right);
    if (e.op === "+" && (this.displays(left) || this.displays(right)) && (stringLike(this.ctx.tables().typing, left) || stringLike(this.ctx.tables().typing, right))) {
      const shown = binaryWith(e, this.displayed(e.left, left), this.displayed(e.right, right));
      const made = this.ctx.tables().rewrites.replace(e, shown);
      return this.value(made);
    }
    if (e.op === "+" && (stringLike(this.ctx.tables().typing, left) || stringLike(this.ctx.tables().typing, right) || enumText(this.ctx.tables().typing, left) || enumText(this.ctx.tables().typing, right))) return this.join(e.left, left, e.right, right);
    const [a, b] = this.sameNumbers(e.left, left, e.right, right, false);
    return binaryType(this.ctx.tables().typing, e.op, a, b, { start: e.start, end: e.end });
  }

  // A field read through a reference loads what it points to.
  private loadThrough(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, object: Type, through: Type): void {
    if (object !== through) this.ctx.coercions().set(e.object, object);
  }

  // A fresh object literal's literal properties take the number types of the fields they meet,
  // in nested literals too; the literal's type is then made again from its properties.
  // The part of an object literal that gives its field `name`: the last that has it, by its
  // place. A spread of an object-typed parameter has its bound's fields, each instance being
  // checked with its own.
  private winner(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, name: string): usize | undefined {
    for (let i = e.props.length; i > 0; i--) if (this.givesField(e.props[i - 1]!, name)) return i - 1;
    return undefined;
  }

  private givesField(this: Mut<this>, q: Ref<ObjectProp>, name: string): boolean {
    if (q.kind === "property") return propertyKey(q) === name;
    if (q.kind === "shorthand") return q.name === name;
    if (q.kind !== "spread") return false;
    const t = this.ctx.held().types.get(q.value)!;
    const low = this.heldBy(t)!;
    const lr = this.recOf(low);
    const param = lr !== undefined && lr.kind === "param";
    const bound = lr !== undefined && lr.kind === "param" ? lr.bound : undefined;
    const bounded = this.kindOf(bound) === "object";
    const source = bounded ? bound! : low;
    if (typeof source === "string" || (!bounded && param)) return true;
    return this.ctx.typing().field(source, name) !== undefined;
  }

  /** @throws {CompileError} */
  private adaptFields(this: Mut<this>, e: Ref<Expr>, type: Type, given: Type): Type {
    let to = this.ctx.tables().typing.unfolded(given);
    if (e.kind !== "object") return type;
    // An object literal meeting a union adapts to the member it names, then joins the union.
    const named = this.memberNamed(e, to);
    if (named !== undefined) to = named;
    if (typeof to === "string" || (this.ctx.typing().kindOf(to) !== "object" && this.ctx.typing().kindOf(to) !== "class")) return type;
    return this.adaptProps(e, type, to);
  }

  /** @throws {CompileError} */
  private adaptProps(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, type: Type, to: Exclude<Type, string>): Type {
    // Only a property no later part replaces gives its field, so only that one adapts.
    let winners: usize[] = [];
    for (let i: usize = 0; i < e.props.length; i++) {
      const key = propertyKey(e.props[i]!);
      if (key !== undefined && this.winner(e, key) === i) winners.push(i);
    }
    let changed = false;
    for (const i of winners) if (this.adaptProp(e.props[i]!, to)) changed = true;
    if (!changed || !this.isObjectType(type)) return type;
    const original = this.ctx.typing().rec(type).fields.slice();
    let fields: Field[] = [];
    for (const f of original) {
      let found: usize | undefined = undefined;
      for (const i of winners) if (found === undefined && propertyKey(e.props[i]!) === f.name) found = i;
      fields.push(found === undefined ? { ...f } : { ...f, type: this.propType(e.props[found]!) });
    }
    // A tuple stays one, its rest taken from its adapted array.
    let rest: Type | undefined = undefined;
    let seen = false;
    for (const f of fields) {
      if (seen || f.name !== "...") continue;
      seen = true;
      const r = this.recOf(f.type);
      if (r !== undefined && r.kind === "array") rest = r.element;
    }
    const required = this.ctx.typing().rec(type).required;
    const match = this.ctx.typing().rec(type).match === true;
    let remade: ObjectType;
    if (this.ctx.typing().isTuple(type) && !match) {
      const elements = tupleElements(fields);
      const count = elements.length;
      remade = required !== undefined ? this.ctx.tables().typing.tupleType(elements, required, rest) : this.ctx.tables().typing.tupleType(elements, count, rest);
    } else remade = this.ctx.tables().typing.objectType(fields);
    this.ctx.types().set(e, remade);
    return remade;
  }

  // Adapts a winning property to the field it meets; whether its type changed.
  /** @throws {CompileError} */
  private adaptProp(this: Mut<this>, p: Ref<ObjectProp>, to: Exclude<Type, string>): boolean {
    if (p.kind !== "property") return false;
    const key = propertyKey(p);
    if (key === undefined) return false;
    const want = this.ctx.typing().field(to, key)?.type;
    const have = this.ctx.held().types.get(p.value)!;
    // A string literal widened for the object keeps its literal type where one is wanted.
    if (want !== undefined && want !== "string" && this.ctx.held().coercions.get(p.value) === "string" && this.ctx.tables().typing.fits(have, want)) {
      this.ctx.coercions().delete(p.value);
      return true;
    }
    if (want === undefined || have === want) return false;
    // An array literal meeting a union becomes the union's array, which then joins the union.
    const adapted = this.adapt(p.value, want) ? want : this.literalArray(p.value, have, want) ? this.ctx.held().types.get(p.value)! : this.adaptFields(p.value, have, want);
    if (adapted === have) return false;
    this.ctx.types().set(p.value, adapted);
    return true;
  }

  // A property's value's type, as converted where it goes.
  private propType(this: Mut<this>, p: Ref<ObjectProp>): Type {
    if (p.kind !== "property") return "void";
    const coerced = this.ctx.held().coercions.get(p.value);
    return coerced !== undefined ? coerced : this.ctx.held().types.get(p.value)!;
  }

  private isObjectType(t: Type): t is ObjectType {
    return this.kindOf(t) === "object";
  }

  // `**` raises an integer to a `u32` power, like Rust's `pow`, and a float to a float power of
  // its own type, like `powf`. A literal base takes its type from the exponent's only when that
  // is a float.
  /** @throws {CompileError} */
  private power(this: Mut<this>, base: Ref<Expr>, left: Type, exponent: Ref<Expr>, right: Type, at: Ref<Expr>): Type {
    // A bigint's exponent is a bigint, as in JavaScript.
    if (left === "bigint" || right === "bigint") return binaryType(this.ctx.tables().typing, "*", left, right, { start: at.start, end: at.end });
    if (isFloat(right) && left !== right && this.adapt(base, right)) left = right;
    // A power of literals alone may still become a float where it is written, so an exponent
    // a u32 can't hold waits to see.
    if (isInteger(left) && right !== "u32" && this.literalOnly(base, false) && this.literalOnly(exponent, false)) {
      try {
        if (this.adapt(exponent, "u32")) right = "u32";
      } catch {
        this.ctx.exprsState.powers.push([cloneExpr(at), cloneExpr(exponent)]);
        return left;
      }
    }
    if (isInteger(left) && right !== "u32" && this.adapt(exponent, "u32")) right = "u32";
    if (isFloat(left) && left !== right && this.adapt(exponent, left)) right = left;
    if (isInteger(left) && right !== "u32") {
      throw new CompileError("E0110", `the exponent of '**' on an integer is a 'u32', as in Rust's 'pow', not '${this.ctx.typing().show(right)}'; convert it with 'as u32'`, exponent.start, exponent.end);
    }
    if (!isNumeric(left) || (isFloat(left) && left !== right)) {
      throw new CompileError("E0103", `operator '**' cannot be applied to types '${this.ctx.typing().show(left)}' and '${this.ctx.typing().show(right)}'`, at.start, at.end);
    }
    return left;
  }

  // What an Option holds when it isn't empty.
  private held(this: Mut<this>, option: UnionType): Type {
    const arg8586_1 = this.ctx.typing().rec(option).members.filter((m) => m !== "null");
    return this.ctx.tables().typing.unionType(arg8586_1);
  }

  // `a ?? b` is what `a` holds, or `b` when `a` is empty, which only then runs. With an Option
  // for `b`, the result may still be empty.
  /** @throws {CompileError} */
  private orElse(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type {
    // A destructuring default in a generic instance meets the Option its type parameter is.
    const left = this.read(e.left);
    const option = this.ctx.view().unusedDefaults.has(e) ? this.ctx.tables().typing.lower(left) : left;
    // A default a destructuring assignment adds is only for an Option's absence.
    // Its default is still checked, as TypeScript checks it.
    const loweredOption = this.ctx.tables().typing.lower(option);
    if (!this.ctx.typing().isOption(loweredOption) && this.ctx.view().unusedDefaults.has(e)) {
      this.value(e.right);
      return option;
    }
    // An unknown may hold null, and is still an unknown once a default replaces it.
    const unknown = this.ctx.typing().isUnknown(option);
    if (!this.ctx.typing().isOption(option) && !unknown) throw new CompileError("E0108", `the left side of '??' is a '${this.ctx.typing().show(option)}', which is never empty; '??' gives a default for an Option`, e.left.start, e.left.end);
    const inner = unknown ? option : this.held(option as UnionType);
    // A parameter's default is checked as an argument for it would be; a nullable one's is null.
    const declared = this.ctx.view().fallbacks.get(e);
    if ((declared !== undefined)) {
      const resolved = this.ctx.resolveType(declared);
      const to = holdsNull(this.ctx.tables().typing, resolved) ? option : inner;
      this.expect(e.right, to);
      const fallback = this.value(e.right);
      this.coerceAs(e.right, fallback, to, "a default of type ", " is not assignable to parameter of type ", "");
      return to;
    }
    const fallback = this.value(e.right);
    // An Option of a reference takes a place to lend as its fallback.
    const to = this.ctx.tables().typing.fits(fallback, inner) || this.adaptable(e.right, inner) || (this.isRefType(inner) && this.ctx.tables().typing.fits(fallback, this.ctx.typing().rec(inner).to)) ? inner : option;
    this.coerce(e.right, fallback, to, `type '${this.ctx.typing().show(fallback)}' is not assignable to type '${this.ctx.typing().show(to)}', what '${this.ctx.typing().show(option)}' holds`);
    return to;
  }

  // A brand's base, which `Math` works on as it would on any of its values; a unit stays, since
  // what `Math` gives would lose it.
  private brandBase(t: Type): Type {
    const r = this.recOf(t);
    return r?.kind === "brand" && (r.unit === undefined) ? r.base : t;
  }

  // Whether an expression of only literals could take this number type.
  private adaptable(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.adaptableNow(now, to) : this.adaptableNow(given, to);
  }
  private adaptableNow(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    return isNumeric(to) && this.literalOnly(e, isFloat(to));
  }

  // An array literal takes a declared element type, each element meeting it.
  /** @throws {CompileError} */
  private literalArray(this: Mut<this>, e: Ref<Expr>, type: Type, to: Type): boolean {
    // Meeting a union, it takes the union's one array member, and then joins the union.
    const tr = this.recOf(to);
    let members: Type[] = [];
    if (tr !== undefined && tr.kind === "union") for (const m of tr.members) if (this.isArray(m)) members.push(m);
    if (e.kind === "array" && this.isArray(type) && members.length === 1 && this.literalArray(e, type, members[0]!)) {
      this.coerce(e, members[0]!, to, "");
      return true;
    }
    if (e.kind !== "array" || !this.isArray(type) || !this.isArray(to) || type === to) return false;
    // Each element meets the declared type afresh, replacing how it met the literal's own.
    const element = this.ctx.typing().rec(to as ArrayType).element;
    for (const x of e.elements) {
      if (x === undefined) continue;
      this.ctx.coercions().delete(x);
      const arg8628_1 = this.ctx.held().types.get(x)!;
      const arg8628_2 = `type '${this.ctx.typing().show(this.ctx.held().types.get(x)!)}' is not assignable to type '${this.ctx.typing().show(element)}'`;
      this.coerce(x, arg8628_1, element, arg8628_2);
    }
    this.ctx.types().set(e, to);
    return true;
  }

  // `v === null` and `v === undefined` test a JsValue for JS's two empty values, which Fish's one
  // empty value can't tell apart.
  /** @throws {CompileError} */
  private jsEmpty(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type | undefined {
    const first = this.jsEmptySide(e, e.left, e.right);
    if (first !== "next") return first;
    const second = this.jsEmptySide(e, e.right, e.left);
    return second !== "next" ? second : undefined;
  }
  // One side of the test: "next" when `other` isn't empty, so the other side is tried.
  /** @throws {CompileError} */
  private jsEmptySide(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>, subject: Ref<Expr>, other: Ref<Expr>): Type | "next" | undefined {
    if (!writtenEmpty(other, this.ctx.locals())) return "next";
    const t = this.value(subject);
    this.ctx.exprsState.once.add(subject.id);
    if (!this.ctx.typing().isPlainJs(this.isRefType(t) ? this.ctx.typing().rec(t).to : t)) return undefined;
    this.ctx.exprsState.once.delete(subject.id);
    this.value(other);
    const test: [Expr, "null" | "undefined"] = [cloneExpr(subject), other.kind === "null" ? "null" : "undefined"];
    this.ctx.tables().jsEmptyTests.setId(e.id, test);
    return "boolean";
  }

  // `===` between values holding objects, arrays or instances compares them by value, as Fish's
  // Eq does, where TypeScript compares objects by identity: every part has to compare, and the
  // wider value is compared as the narrower.
  /** @throws {CompileError} */
  private equality(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type | undefined {
    const left = this.value(e.left);
    const right = this.value(e.right);
    this.ctx.exprsState.once.add(e.left.id);
    this.ctx.exprsState.once.add(e.right.id);
    const l = this.unfoldedThrough(left);
    const r = this.unfoldedThrough(right);
    if (!objectsMeet(this.ctx.tables().typing, l, r)) return undefined;
    this.ctx.exprsState.once.delete(e.left.id);
    this.ctx.exprsState.once.delete(e.right.id);
    for (const t of [l, r]) {
      const part = this.unequalPart(t);
      if ((part !== undefined)) throw new CompileError("E0112", `values of type '${this.ctx.typing().show(part)}' can't be compared with '${e.op}': ${this.uncomparable(part)}`, e.start, e.end);
    }
    // A comparison over type parameters is checked again in each instance, once they're concrete.
    if (openParam(this.ctx.tables().typing, l, true) !== undefined || openParam(this.ctx.tables().typing, r, true) !== undefined) return "boolean";
    // A type parameter is compared as the type it stands for in this instance, and a union
    // holding one as the union that flattens into.
    const cl = this.comparedAs(l);
    const cr = this.comparedAs(r);
    const common = this.ctx.tables().typing.fits(cl, cr) ? cr : this.ctx.tables().typing.fits(cr, cl) ? cl : undefined;
    // Two unions that share a member compare as unions do, member by member.
    const overlap = this.membersOverlap(cl, cr);
    if (common === undefined && !overlap) throw new CompileError("E0112", `this comparison appears to be unintentional because the types '${this.ctx.typing().show(l)}' and '${this.ctx.typing().show(r)}' have no overlap`, e.start, e.end);
    // A reference is compared through, reading the value it borrows.
    const a = this.loaded(e.left, left);
    const b = this.loaded(e.right, right);
    if (common !== undefined && a !== common) this.coerce(e.left, a, common, "");
    if (common !== undefined && b !== common) this.coerce(e.right, b, common, "");
    return "boolean";
  }

  // The part of a type that keeps `===` from comparing its values. The walk asks whether each
  // class or data enum compares; each answer is found here, between walks, so the walk's
  // callback needn't lend 'this', and the walk is run again until it meets no class unanswered.
  /** @throws {CompileError} */
  private unequalPart(this: Mut<this>, t: Type): Type | undefined {
    let known = new TypeMap<ClassType | VariantType, boolean>();
    while (true) {
      let missing: ClassType | VariantType | undefined = undefined;
      const part = this.ctx.typing().unequal(t, (c) => {
        const answer = known.get(c);
        if (answer !== undefined) return answer;
        if (missing === undefined) missing = c;
        return true;
      });
      const ask = missing;
      if (ask === undefined) return part;
      known.set(ask, this.comparesAsValue(ask));
    }
  }

  // A compared value's type, unfolded, through a reference to it.
  private unfoldedThrough(this: Mut<this>, t: Type): Type {
    const arg8747_1 = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    return this.ctx.typing().unfold(arg8747_1);
  }

  // A type parameter is compared as the type it stands for in this instance, and a union
  // holding one as the union that flattens into.
  private comparedAs(this: Mut<this>, t: Type): Type {
    const r = this.recOf(t);
    const concrete = r !== undefined && r.kind === "param" ? r.concrete : undefined;
    if (concrete !== undefined) return this.comparedAs(concrete);
    const union = r !== undefined && r.kind === "union";
    return union && holdsArgument(this.ctx.tables().typing, t as UnionType) ? this.ctx.tables().typing.lower(t) : t;
  }

  // Whether a member of one type fits a member of the other, either way.
  private membersOverlap(this: Mut<this>, a: Type, b: Type): boolean {
    const xs = this.membersOf(a);
    const ys = this.membersOf(b);
    for (const x of xs) for (const y of ys) if (this.ctx.tables().typing.fits(x, y) || this.ctx.tables().typing.fits(y, x)) return true;
    return false;
  }
  private membersOf(t: Type): Type[] {
    const r = this.recOf(t);
    return r !== undefined && r.kind === "union" ? r.members.slice() : [t];
  }

  // Why values of a type can't be compared.
  private uncomparable(this: Mut<this>, t: Type): string {
    const rust = rustClassOf(this.ctx.tables().typing, t);
    if ((rust !== undefined)) return `a Rust '${rust.name}' isn't compared from Fish; compare what its methods give`;
    const r = this.recOf(t);
    if (r?.kind === "class") return `a class compares through 'equals(other: Ref<this>): boolean', which '${r.name}' doesn't have; add one, or '@derive(Eq)'`;
    if (r?.kind === "variant") return "an enum holding values compares when it has '@derive(Eq)'";
    if (r?.kind === "map") return `a ${r.set ? "Set" : (r.dict !== undefined) ? "dictionary" : "Map"} isn't compared by value; compare its entries`;
    if (r?.kind === "shared" && r.which === "Rc") return "it has no value equality; 'Rc.ptrEq(a, b)' tells whether two Rcs share one value";
    return "it has no value equality";
  }

  // Whether a class or a data enum's values compare: a class through its `equals`, an enum
  // when it derives Eq.
  /** @throws {CompileError} */
  private comparesAsValue(this: Mut<this>, t: ClassType | VariantType): boolean {
    if ((rustClassOf(this.ctx.tables().typing, t) !== undefined)) return false;
    const r = this.ctx.typing().rec(t);
    if (r.kind === "variant") {
      const named = r.enum;
      for (const en of this.ctx.enums().values()) if (en.data !== undefined && en.data.name === named && en.data.eq) return true;
      return false;
    }
    const known = this.ctx.view().equalities.get(t as ClassType);
    if ((known !== undefined)) return true;
    const method = this.inheritedOf(t as ClassType, "methods", "equals");
    if (method === undefined) return false;
    const methodId = method.bodyId;
    const selfMutable = method.self?.mutable === true;
    const selfOwned = method.self?.owned === true;
    const at = { start: method.start, end: method.end };
    const instance = this.ctx.instanceOf(methodId, undefined);
    const params = this.ctx.paramTypes(instance);
    const ar = this.recOf(params.length > 0 ? params[0] : undefined);
    const arTo = ar !== undefined && ar.kind === "ref" && !ar.mutable ? ar.to : undefined;
    const toClass = arTo !== undefined && this.kindOf(arTo) === "class";
    const shaped = !selfMutable && !selfOwned && params.length <= 1 && arTo !== undefined && (this.ctx.tables().typing.lower(arTo) === this.ctx.tables().typing.lower(t) || (toClass && this.ctx.typing().derives(t as ClassType, arTo as ClassType))) && this.ctx.returnOf(instance, at) === "boolean";
    if (!shaped) throw new CompileError("E0702", `'${this.ctx.typing().rec(t as ClassType).name}.equals' is what '===' compares instances with, so it takes 'other: Ref<this>' and returns a boolean`, at.start, at.end);
    this.ctx.tables().equalities.set(t as ClassType, instance);
    return true;
  }

  // `+` with a string on either side joins the two into a new string.
  /** @throws {CompileError} */
  private join(this: Mut<this>, a: Ref<Expr>, left: Type, b: Ref<Expr>, right: Type): Type {
    this.joined(a, left, "'+'");
    this.joined(b, right, "'+'");
    return "string";
  }

  // Values printed, or formatted as util.format does: what isn't a scalar is shown as Node's
  // util.inspect shows it.
  /** @throws {CompileError} */
  private shown(this: Mut<this>, args: Ref<Expr[]>, from: usize = 0) {
    for (let i = from; i < args.length; i++) {
      const a: Ref<Expr> = args[i]!;
      const type = a.kind === "string" ? "void" : this.read(a);
      if (this.ctx.typing().holdsPart(type, (u) => rustClassOf(this.ctx.typing(), u) !== undefined, true)) throw new CompileError("E1004", `printing a '${this.ctx.typing().show(type)}' isn't supported, since it holds a Rust value; print what its methods give`, a.start, a.end);
      if (this.printable(type)) continue;
      this.ctx.tables().printed.addId(a.id);
      const part = this.ctx.typing().uninspectable(type);
      if ((part === undefined)) continue;
      throw new CompileError("E0510", typeof part !== "string" && (this.ctx.typing().kindOf(part) === "function" || this.ctx.typing().kindOf(part) === "closure" || this.ctx.typing().kindOf(part) === "dyn") ? "printing a function isn't supported yet" : `printing a '${this.ctx.typing().show(part)}' isn't supported yet`, a.start, a.end);
    }
  }

  // `%j`, JSON, in a literal format, where it would take an argument.
  /** @throws {CompileError} */
  private unformattable(args: Ref<Expr[]>, from: usize = 0): void {
    if (args.length < from + 2) return;
    unformattableFormat(args[from]!, args.length - from);
  }

  // `console.time`, `timeEnd` and `count`, each taking a label, "default" when none is given, and
  // `console.groupEnd`, taking nothing.
  /** @throws {CompileError} */
  private consoleCall(this: Mut<this>, e: Ref<Call>, name: string): { type: Type; what: string } {
    if (e.optional || e.typeArgs.length > 0) throw new CompileError("E0504", `'console.${name}' is called plainly, as in 'console.${name}(${name === "groupEnd" ? "" : '"label"'})'`, e.start, e.end);
    const most: usize = name === "groupEnd" ? 0 : 1;
    if (e.args.length > most || e.args.some((a) => a.kind === "spread")) throw new CompileError("E0504", name === "groupEnd" ? "'console.groupEnd' takes no arguments" : `'console.${name}' takes at most a label`, e.start, e.end);
    if (e.args.length > 0) {
      this.expect(e.args[0]!, "string");
      const given = this.value(e.args[0]!);
      this.coerce(e.args[0]!, given, "string", `'console.${name}' takes its label as a 'string', not '${this.ctx.typing().show(given)}'`);
    }
    this.ctx.tables().consoleCalls.setId(e.id, name);
    return { type: "void", what: `'console.${name}'` };
  }

  // A class instance written into a string is what its `toString()` gives, as in JavaScript.
  /** @throws {CompileError} */
  private displays(this: Mut<this>, t: Type): boolean {
    return this.kindOf(t) === "class" && this.declares(t as ClassType, "toString");
  }

  // An operand already checked, as written into a string: itself, or its `toString()` call when
  // it is an instance with one. Either way its own check is kept for the next read of it.
  /** @throws {CompileError} */
  private displayed(this: Mut<this>, x: Ref<Expr>, t: Type): Expr {
    this.ctx.exprsState.once.add(x.id);
    if (!this.displays(t)) return cloneExpr(x);
    const at = { start: x.start, end: x.end };
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(x), name: "toString", optional: false, ...at };
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee, typeArgs: [], args: [], optional: false, ...at };
  }

  // A value written into a string: text, or a number or boolean written as JavaScript would.
  /** @throws {CompileError} */
  private joined(this: Mut<this>, given: Ref<Expr>, type: Type, into: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.joinedNow(now, type, into);
    else this.joinedNow(given, type, into);
  }
  /** @throws {CompileError} */
  private joinedNow(this: Mut<this>, e: Ref<Expr>, type: Type, into: string): void {
    if (this.ctx.typing().unbranded(type) !== type) {
      const arg8822_1 = this.ctx.typing().unbranded(type);
      this.joined(e, arg8822_1, into);
      return;
    }
    if (stringLike(this.ctx.tables().typing, type) || enumText(this.ctx.tables().typing, type)) {
      if (type !== "string") this.coerce(e, type, "string", "");
      return;
    }
    // A value of no type is in code an instance never reaches.
    if (isNumeric(type) || type === "boolean" || type === "bigint" || type === "never") return;
    const hint = this.kindOf(type) === "class" ? `; give '${this.ctx.typing().show(type)}' a 'toString(): string' method to write it` : "";
    throw new CompileError("E0510", `${into} works with strings, numbers and booleans, not '${this.ctx.typing().show(type)}'${hint}`, e.start, e.end);
  }

  // Two operands of different number types meet as one when either is only literals. String
  // literals meet as strings, unless two different ones are compared for equality.
  /** @throws {CompileError} */
  private sameNumbers(this: Mut<this>, a: Ref<Expr>, left: Type, b: Ref<Expr>, right: Type, equality = false): [Type, Type] {
    if (isText(this.ctx.tables().typing, left) && isText(this.ctx.tables().typing, right) && (!equality || (left !== right && (left === "string" || right === "string")))) {
      if (left !== "string") this.coerce(a, left, "string", "");
      if (right !== "string") this.coerce(b, right, "string", "");
      return ["string", "string"];
    }
    if (left === right) return [left, right];
    // A literal meeting a brand takes its base, which is what operators on a brand work in.
    const [lb, rb] = [this.ctx.typing().unbranded(left), this.ctx.typing().unbranded(right)];
    if (this.adapt(b, lb)) return [left, lb];
    if (this.adapt(a, rb)) return [rb, right];
    return [left, right];
  }

  // A value meeting a declared type must fit it. A wider one is copied down to it, except
  // that a fresh object literal may not name extra properties, as in TypeScript.
  /** @throws {CompileError} */
  coerce(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.coerceNow(now, type, to, message);
    else this.coerceNow(given, type, to, message);
  }
  /** @throws {CompileError} */
  private coerceNow(this: Mut<this>, e: Ref<Expr>, given: Type, to: Type, message: string): void {
    let type = given;
    const tk = this.kindOf(to);
    // A tuple's length is a 'usize', and also the literal of its count where that is known, as
    // in 'const n: 2 = t.length'.
    if (tk === "literal" && this.tupleLength(e) === to) {
      this.ctx.types().set(e, to);
      return;
    }
    // A reference that changes its value's form points at a copy in a slot of the function,
    // which an async function loses each time it stops.
    if (this.ctx.st.async && this.isRefType(to) && !this.isRefType(type)) {
      const target = this.ctx.typing().rec(to).to;
      if (this.ctx.tables().typing.lower(type) !== this.ctx.tables().typing.lower(target) && this.ctx.tables().typing.fits(type, target)) throw unsupported("references that convert their value inside async functions", e);
    }
    // `unsafe { expr }` is `expr`, which meets the type itself.
    if (e.kind === "unsafe") {
      this.coerce(e.expr, type, to, message);
      if (type !== to) {
        const coerced = this.ctx.held().coercions.get(e.expr);
        const arg8913_1 = coerced !== undefined ? coerced : this.ctx.held().types.get(e.expr)!;
        this.ctx.types().set(e, arg8913_1);
      }
      return;
    }
    // A widening `as` or a `satisfies` around a `?:` lends the place either side chooses, as the
    // `?:` alone does; lent as a whole, it would lend a copy no borrow keeps track of.
    if ((tk === "ref" || this.ctx.typing().optionRef(to) !== undefined) && this.handsOnChoice(e) && (e.kind === "as" || e.kind === "satisfies")) {
      const inner = this.ctx.tables().rewrites.current(cloneExpr(e.expr));
      this.ctx.coercions().delete(e);
      this.ctx.coercions().delete(inner);
      // What is lent is the operand, so a message naming the wrapper's type names the operand's.
      const named = `type '${this.ctx.typing().show(type)}'`;
      const lent = `type '${this.ctx.typing().show(this.ctx.held().types.get(inner)!)}'`;
      const said = message.startsWith(MISMATCH) ? `${message.slice(0, (message.length as i64) - 1)}\u0001${named}\u0002${lent}\u0000` : message.startsWith(named) ? `${lent}${message.slice(named.length as i64)}` : message;
      this.coerce(inner, this.ctx.held().types.get(inner)!, to, said);
      const coerced = this.ctx.held().coercions.get(inner);
      this.ctx.types().set(e, coerced !== undefined ? coerced : this.ctx.held().types.get(inner)!);
      return;
    }
    // A recursive type's value meeting another type is the type it stands for, read out of
    // its block.
    const held = this.recOf(type);
    const heldKind = held?.kind;
    const heldOf = held !== undefined && held.kind === "recursive" ? held.of : undefined;
    const within = held !== undefined && held.kind === "param" && held.within === true ? held.concrete : undefined;
    if (heldOf !== undefined && type !== to && !(tk === "union" && this.unionHolds(to, type))) {
      this.ctx.coercions().delete(e);
      this.coerce(e, heldOf, to, message);
      if (!this.ctx.held().coercions.has(e)) this.ctx.coercions().set(e, heldOf);
      return;
    }
    // At a definition, a type parameter bounded by a union or primitive meets types as its bound.
    if (heldKind === "param" && within !== undefined && type !== to) {
      this.coerce(e, within, to, message);
      return;
    }
    // A value meeting a recursive type meets the type it stands for, then moves into a block.
    const recursive = this.recOf(to);
    const toOf = recursive !== undefined && recursive.kind === "recursive" ? recursive.of : undefined;
    if (toOf !== undefined && type !== to) {
      this.coerce(e, type, toOf, message);
      this.ctx.coercions().set(e, to);
      return;
    }
    // A derived `equals` lends its argument to the base's, which reads the embedded base.
    const from = this.isRefType(type) ? this.ctx.typing().rec(type).to : undefined;
    const into = this.isRefType(to) ? this.ctx.typing().rec(to).to : undefined;
    const toMutable = this.isRefType(to) && this.ctx.typing().rec(to).mutable;
    if (this.ctx.view().upcasts.has(`${e.start}:${e.end}`) && into !== undefined && !toMutable && from !== undefined && this.isClassType(from) && this.isClassType(into) && this.ctx.typing().derives(from, into)) return;
    // A mutable reference lent on must be reachable only through mutable references.
    if (toMutable && this.isRefType(type) && this.ctx.typing().rec(type).mutable && this.rooted(e) && this.place(e)) this.changeable(e, "mutably borrow");
    if (type === to || this.ctx.tables().typing.sameLowered(type, to) || this.ctx.tables().typing.sameCallable(type, to)) return;
    // An array literal takes the array of JS values it meets element by element, as any does.
    if (e.kind === "array" && tk === "array" && this.holdsJs(to) && this.literalArray(e, type, to)) return;
    // An Option or array of JS values takes what each of its members would.
    if (tk !== "block" && this.holdsJs(to) && !this.ctx.tables().typing.fits(type, to) && this.passesJs(type, to)) {
      this.ctx.coercions().set(e, to);
      return;
    }
    // Any value that crosses to JS is a JsValue there, as TypeScript's 'any' takes anything, and
    // a Fish value of a shape's fields becomes a new JS object of that shape.
    if (this.isJsValueType(to)) {
      // A borrowed handle passes as the handle, counted again.
      if (from !== undefined && this.isJsValueType(from)) type = from;
      const shape = this.ctx.typing().jsShape(to);
      if (shape !== undefined ? this.takesShape(type, shape) : this.ctx.typing().uncrossable(type) === undefined) {
        this.ctx.coercions().set(e, to);
        return;
      }
      const field = shape !== undefined ? this.missingField(type, shape) : undefined;
      throw new CompileError("E0101", field !== undefined && field !== "" ? `${message}: ${field}` : message, e.start, e.end);
    }
    // A literal meets a refinement as its base, once its value is checked.
    const refining = this.recOf(to);
    if (refining?.kind === "brand" && refining.refine !== undefined && this.refinedLiteral(e, to)) {
      this.coerce(e, type, refining.base, message);
      return;
    }
    if (this.adapt(e, to)) return;
    type = this.adaptFields(e, type, to);
    if (type === to) return;
    if (this.literalArray(e, type, to)) return;
    // A `?:` that doesn't fit as a whole, as two string literals don't fit a union of literals
    // once joined as a 'string', fits when each side does.
    if (e.kind === "conditional" && !this.ctx.tables().typing.fits(type, to)) {
      this.coerceSides(e, to, message);
      this.ctx.types().set(e, to);
      return;
    }
    if (isNumeric(type) && isNumeric(to)) throw new CompileError("E0101", `${message}; convert it with 'as ${this.ctx.typing().show(to)}'`, e.start, e.end);
    // A brand is made from its base only by saying so.
    const brand = this.recOf(to);
    if (brand !== undefined && brand.kind === "brand" && brand.loose !== true && message !== "" && (type === brand.base || (isNumeric(type) && isNumeric(brand.base)))) throw new CompileError("E0101", `${message}; make one with 'as ${this.ctx.typing().show(to)}'`, e.start, e.end);
    if (this.isRefType(to) && !this.isRefType(type)) {
      this.borrow(e, type, to, message);
      return;
    }
    // A place meeting a reference or nothing is lent, as one meeting the reference is.
    const lent = this.ctx.typing().optionRef(to);
    // A `?:` lends a place either side chooses into it, as it does into a reference.
    if (lent !== undefined && e.kind === "conditional" && this.ctx.typing().optionRef(type) === undefined && ((this.ctx.held().types.has(e.then) && this.rooted(e.then)) || (this.ctx.held().types.has(e.else) && this.rooted(e.else)))) {
      this.coerceSides(e, to, message);
      this.ctx.types().set(e, to);
      return;
    }
    if (lent !== undefined && type !== "null" && this.ctx.typing().optionRef(type) === undefined && !this.isRefType(type)) {
      this.borrow(e, type, lent, message);
      this.ctx.coercions().set(e, to);
      return;
    }
    // A reference gives its value where one is wanted only by copying it: nothing moves out of
    // a borrow.
    if (this.isRefType(type) && tk !== "ref" && lent === undefined) {
      const target = this.ctx.typing().rec(type).to;
      if (!this.ctx.typing().isCopy(target) && this.ctx.tables().typing.fits(target, to)) {
        throw withFixes(new CompileError("E0202", `can't move a value out of a reference to it, which only borrows it; use '.clone()' to hand over a copy`, e.start, e.end), this.cloneExprFix(e, target));
      }
      this.ctx.coercions().set(e, target);
      this.coerce(e, target, to, message);
      return;
    }
    // In an instance, a member of the union a type parameter stands for goes into that union, as
    // a value awaited from a promise of `T | null` does once narrowed.
    const param = this.recOf(to);
    const concrete = param !== undefined && param.kind === "param" && param.concrete !== undefined;
    if (concrete && !this.ctx.tables().typing.fits(type, to)) {
      const lowered = this.ctx.tables().typing.lower(to);
      if (this.isUnionType(lowered)) {
        intoUnion<C, Expressions<C>>(e, type, lowered, message, this);
        return;
      }
    }
    if (this.isUnionType(to)) {
      this.coerceUnion(e, type, to, message);
      return;
    }
    // A literal type takes exactly its value, so only a literal expression of that value fits.
    const literal = this.recOf(to);
    if (literal !== undefined && literal.kind === "literal") {
      if (literalValue(e) !== literal.value) throw new CompileError("E0101", message, e.start, e.end);
      this.ctx.coercions().set(e, to);
      return;
    }
    if (e.kind === "object" && this.isObjectType(to) && this.ctx.typing().holdsRef(to)) type = this.lendFields(e, to, message);
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    const shape = !tb.typing.fits(type, to) ? literalShape(tb.typing, e, to, tb.arenas.instanceOf(checking).types) : undefined;
    if (shape !== undefined) {
      const shaped = this.ctx.tables().arenas.instanceMut(checking);
      applyShape(shape, shaped.coercions, shaped.types);
      type = shape.type;
    }
    if (tk === "function") {
      if (!this.ctx.tables().typing.fits(type, to)) throw new CompileError("E0101", message, e.start, e.end);
      return;
    }
    if (this.isDyn(to)) {
      this.boxing(e, type, to, message);
      return;
    }
    if (this.isInterface(to)) {
      const reason = unsatisfied(type, to, this.ctx.members(), { start: e.start, end: e.end });
      if (reason !== undefined && reason !== "") throw new CompileError("E0101", `${message}: ${reason}`, e.start, e.end);
      this.excess(e, to);
      return;
    }
    const sub = this.recOf(type);
    const subName = sub !== undefined && sub.kind === "class" ? sub.name : undefined;
    if (subName !== undefined && tk === "map" && this.embeddedId(type) !== undefined) {
      throw new CompileError("E0704", `'${subName}' extends '${this.ctx.typing().show(to)}' by embedding one, so it can't be used as '${this.ctx.typing().show(to)}'; take '${subName}' itself, or hold the collection in a field and pass that`, e.start, e.end);
    }
    if (this.isClassType(type) && this.isClassType(to) && this.ctx.typing().derives(type, to)) {
      const toName = this.ctx.typing().rec(to).name;
      throw new CompileError("E0704", `'${subName!}' extends '${toName}' by embedding one, so it can't be used as '${toName}'; extract an interface both classes implement`, e.start, e.end);
    }
    if (from !== undefined && into !== undefined && !this.ctx.tables().typing.fits(type, to)) {
      const fromMutable = this.isRefType(type) && this.ctx.typing().rec(type).mutable;
      // A shared reference to something narrower lends a copy of what this one points to.
      if (!toMutable && this.ctx.tables().typing.fits(from, into)) {
        this.ctx.coercions().set(e, to);
        return;
      }
      if (!toMutable) throw new CompileError("E0101", message, e.start, e.end);
      const reason = !fromMutable ? "a shared reference can't lend itself as mutable" : `only a reference to exactly '${this.ctx.typing().show(into)}' can be lent mutably`;
      throw new CompileError("E0101", `${message}: ${reason}`, e.start, e.end);
    }
    if (!this.ctx.tables().typing.fits(type, to) && !this.builds(e, type, to)) throw new CompileError("E0101", message, e.start, e.end);
    // An instance's concrete class may give a field its bound declares with a getter, which
    // copying field by field can't read, so that copy is rejected in the instance.
    const lowered = this.ctx.tables().typing.lower(type);
    if (lowered !== type) {
      const loweredTo = this.ctx.tables().typing.lower(to);
      if (!this.ctx.tables().typing.fits(lowered, loweredTo)) throw new CompileError("E0101", message, e.start, e.end);
    }
    this.excess(e, to);
    this.ctx.coercions().set(e, to);
  }

  // Each side of a `?:` that has a type meets `to` on its own.
  /** @throws {CompileError} */
  private coerceSides(this: Mut<this>, e: Ref<Extract<Expr, { kind: "conditional" }>>, to: Type, message: string): void {
    const then = this.ctx.held().types.has(e.then);
    const otherwise = this.ctx.held().types.has(e.else);
    if (then) {
      this.ctx.coercions().delete(e.then);
      const arg9078_1 = this.ctx.held().types.get(e.then)!;
      this.coerce(e.then, arg9078_1, to, message);
    }
    if (otherwise) {
      this.ctx.coercions().delete(e.else);
      const arg9116_1 = this.ctx.held().types.get(e.else)!;
      this.coerce(e.else, arg9116_1, to, message);
    }
  }

  // A value meeting a union: boxed into its one Dyn when no member takes it as it is, or put
  // into the member it fits.
  /** @throws {CompileError} */
  private coerceUnion(this: Mut<this>, e: Ref<Expr>, given: Type, to: UnionType, message: string): void {
    let type = given;
    const members = this.ctx.typing().rec(to).members.slice();
    // A value no member takes as it is goes into the union's one Dyn, boxed.
    let dyns: DynType[] = [];
    for (const m of members) if (this.isDyn(m)) dyns.push(m);
    const kind = this.kindOf(type);
    const boxable = kind === "class" || kind === "generator";
    if (boxable && dyns.length === 1 && this.ctx.tables().typing.membersFor(type, to).length === 0 && !this.ctx.typing().callableOf.has(this.ctx.typing().rec(dyns[0]!).of)) {
      this.boxing(e, type, dyns[0]!, message);
      this.ctx.tables().boxedMembers.setId(e.id, dyns[0]!);
      this.ctx.coercions().set(e, to);
      return;
    }
    // A closure, or a function named as a value, goes into the union's one stored callable, as an
    // optional callback holds it.
    let callables: DynType[] = [];
    for (const d of dyns) if (this.ctx.typing().callableOf.has(this.ctx.typing().rec(d).of)) callables.push(d);
    const closure = this.recOf(type);
    if (closure !== undefined && closure.kind === "closure" && closure.generic === undefined && callables.length === 1) {
      this.boxing(e, type, callables[0]!, message);
      this.ctx.tables().boxedMembers.setId(e.id, callables[0]!);
      this.ctx.coercions().set(e, to);
      return;
    }
    const member = e.kind === "object" ? this.lentMember(e, to) : undefined;
    if (member !== undefined && e.kind === "object") type = this.lendFields(e, member, message);
    let lending = false;
    if (e.kind === "object" && member === undefined) for (const m of members) if (this.kindOf(m) === "object" && this.ctx.typing().holdsRef(m)) lending = true;
    try {
      intoUnion<C, Expressions<C>>(e, type, to, message, this);
    } catch (err) {
      // A literal that could have lent to a member holding references fails for want of a tag.
      if (!lending || !(err instanceof CompileError) || err.code !== "E0101") throw err;
      throw new CompileError("E0101", `can't choose which member of '${this.ctx.typing().show(to)}' this object goes into: a member holding references is chosen by its literal fields, like 'of: "a"', so give each member one and write its value here as a literal`, e.start, e.end);
    }
  }

  // Whether a union holds `t` as one of its members.
  private unionHolds(to: Type, t: Type): boolean {
    const r = this.recOf(to);
    return r !== undefined && r.kind === "union" && r.members.includes(t);
  }

  private isUnionType(t: Type): t is UnionType {
    return this.kindOf(t) === "union";
  }

  // Whether a type is a JsValue, a handle to any JS value.
  private isJsValueType(t: Type): boolean {
    const r = this.recOf(t);
    return r !== undefined && r.kind === "block" && r.which === "JsValue";
  }

  /** @throws {CompileError} */
  private compared(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type {
    const special = this.jsEmpty(e) ?? typeofComparison<C, Expressions<C>>(e, this) ?? this.equality(e) ?? unionComparison<C, Expressions<C>>(e, this);
    if (special !== undefined) return special;
    const left = this.operand(e.left);
    const right = this.operand(e.right);
    const [a, b] = this.sameNumbers(e.left, left, e.right, right, true);
    return binaryType(this.ctx.tables().typing, e.op, a, b, { start: e.start, end: e.end });
  }

  // Marks a narrowed variable compared with `null` or a literal to be read as declared; false when
  // there is none.
  private asDeclared(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): boolean {
    const left = this.asDeclaredSide(e.left, e.right);
    const right = this.asDeclaredSide(e.right, e.left);
    return left || right;
  }
  private asDeclaredSide(this: Mut<this>, side: Ref<Expr>, other: Ref<Expr>): boolean {
    const plain = writtenEmpty(other, this.ctx.locals()) || literalValue(other) !== undefined;
    const local = side.kind === "ident" ? this.localOfId(side.id) : undefined;
    if (local === undefined || !plain || this.ctx.held().types.get(side) === local.type || this.ctx.narrowed(local.localId) === undefined) return false;
    this.ctx.exprsState.asDeclared.add(side.id);
    return true;
  }

  // The binding a node names, by the node's id.
  private localOfId(this: Mut<this>, id: usize): Ref<Local> | undefined {
    const arg9193_1 = this.ctx.held().locals.getById(id);
    return this.ctx.view().arenas.localOf(arg9193_1);
  }

  // A value meeting a reference is lent rather than handed over. A place is lent where it
  // lives, so it must be exactly the type borrowed; a temporary is converted first. Lending
  // mutably needs a place that could be assigned.
  /** @throws {CompileError} */
  private borrow(this: Mut<this>, given: Ref<Expr>, type: Type, to: RefType, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.borrowNow(now, type, to, message);
    else this.borrowNow(given, type, to, message);
  }
  /** @throws {CompileError} */
  private borrowNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: RefType, message: string): void {
    // A `?:` choosing between places lends whichever it chooses, where it lives.
    if (e.kind === "conditional" && ((this.ctx.held().types.has(e.then) && this.rooted(e.then)) || (this.ctx.held().types.has(e.else) && this.rooted(e.else)))) {
      // A side read as its value before is lent instead.
      const then = this.ctx.held().types.has(e.then);
      const otherwise = this.ctx.held().types.has(e.else);
      if (then) {
        this.ctx.coercions().delete(e.then);
        const arg9180_1 = this.ctx.held().types.get(e.then)!;
        this.coerce(e.then, arg9180_1, to, message);
      }
      if (otherwise) {
        this.ctx.coercions().delete(e.else);
        const arg9219_1 = this.ctx.held().types.get(e.else)!;
        this.coerce(e.else, arg9219_1, to, message);
      }
      this.ctx.types().set(e, to);
      return;
    }
    // A literal lent is a temporary: it meets the type referred to, as its own literals do.
    if ((e.kind === "object" || e.kind === "array") && !this.ctx.tables().typing.fits(type, this.ctx.typing().rec(to).to)) {
      this.coerce(e, type, this.ctx.typing().rec(to).to, message);
      type = this.ctx.held().coercions.get(e) ?? this.ctx.held().types.get(e)!;
    }
    // A narrowed variable lent mutably is lent whole, as declared.
    const lent = e.kind === "ident" && this.ctx.typing().rec(to).mutable ? this.localOfId(e.id) : undefined;
    const lentType = lent !== undefined ? lent.type : undefined;
    const lentId = lent !== undefined ? lent.localId : undefined;
    // Lent as the member a check narrowed it to, it keeps that member, and the check holds.
    if (lentType !== undefined && lentId !== undefined && !this.ctx.typing().holdsRef(lentType) && this.ctx.tables().typing.sameLowered(lentType, this.ctx.typing().rec(to).to)) {
      this.ctx.lendsWhole(lentId, e);
      this.ctx.types().set(e, lentType);
      type = lentType;
    }
    // So is a narrowed field.
    const storedWhole = e.kind === "member" && this.ctx.typing().rec(to).mutable && this.isNarrowedField(e) ? this.stored(e) : undefined;
    const whole = storedWhole !== undefined ? this.ctx.tables().typing.unfolded(storedWhole) : undefined;
    if (whole !== undefined && this.ctx.tables().typing.sameLowered(whole, this.ctx.typing().rec(to).to)) {
      this.ctx.instance().narrowedFields?.delete(e);
      this.ctx.types().set(e, whole);
      type = whole;
    }
    const exact = this.ctx.tables().typing.sameLowered(type, this.ctx.typing().rec(to).to);
    // A type that holds itself may lend a part of a parameter's value as the parameter's type,
    // which each instance checks against the type it is made for.
    const part = this.ctx.tables().typing.partOfItself(type, this.ctx.typing().rec(to).to);
    if (!exact && !part && !this.ctx.tables().typing.fits(type, this.ctx.typing().rec(to).to)) throw new CompileError("E0101", message, e.start, e.end);
    const unlocked = this.ctx.typing().rec(to).mutable ? this.ctx.tables().typing.unlocks(type, this.ctx.typing().rec(to).to) : undefined;
    if (unlocked !== undefined) throw new CompileError("E0206", `'${unlocked}' is read-only here, so it can't be lent mutably as '${this.ctx.typing().show(this.ctx.typing().rec(to).to)}', which could change it`, e.start, e.end);
    const through = this.ctx.typing().rec(to).mutable ? this.copied(e) : undefined;
    if (through !== undefined) throw new CompileError("E0206", `can't lend this mutably through '${through}', which would lend a copy; check '!== null' first and lend the variable`, e.start, e.end);
    if (this.ctx.typing().rec(to).mutable && this.readCopy(e)) throw new CompileError("E0211", "this is part of a value read through a Dyn, which gives a copy, so lending it mutably would change only the copy; change it through a method", e.start, e.end);
    // A shared borrow of anything but such a place lends a copy, but a mutable one of anything
    // that isn't a temporary must reach the place.
    if (this.ctx.typing().rec(to).mutable && this.rooted(e)) {
      if (!this.place(e) || !this.inPlace(e, to)) {
        throw new CompileError("E0101", `${message}: only a place holding exactly '${this.ctx.typing().show(this.ctx.typing().rec(to).to)}' can be lent mutably`, e.start, e.end);
      }
      this.changeable(e, "mutably borrow");
    }
    this.ctx.coercions().set(e, to);
  }

  // Whether an argument lends references to what it is passed to: borrowed, a reference, or
  // a value holding references.
  private lends(this: Mut<this>, a: Ref<Expr>): boolean {
    const arg9271_1 = this.ctx.held().coercions.get(a) ?? this.ctx.held().types.get(a)!;
    return this.ctx.typing().holdsRef(arg9271_1);
  }

  // Whether an `as` that only widens, or a `satisfies`, hands on a `?:` its operand chooses, through
  // any further such wrappers or `unsafe { }`.
  private handsOnChoice(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "as" && (constAssertion(e) || !this.widening(e))) return false;
    if (e.kind !== "as" && e.kind !== "satisfies") return false;
    return this.choiceUnder(e.expr);
  }
  // Whether a `?:` is under any widening `as`, `satisfies` or `unsafe { }` wrappers.
  private choiceUnder(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.choiceUnderNow(now) : this.choiceUnderNow(given);
  }
  private choiceUnderNow(this: Mut<this>, inner: Ref<Expr>): boolean {
    if (inner.kind === "unsafe" || inner.kind === "satisfies") return this.choiceUnder(inner.expr);
    if (inner.kind === "as" && !constAssertion(inner) && this.widening(inner)) return this.choiceUnder(inner.expr);
    return inner.kind === "conditional";
  }

  // Whether an `as` widens, rather than converting a number, a bigint or a pointer or checking
  // a union's tag.
  private widening(this: Mut<this>, e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>): boolean {
    const [from, to] = [this.ctx.held().coercions.get(e.expr) ?? this.ctx.held().types.get(e.expr), this.ctx.held().types.get(e)];
    if (from !== undefined && to !== undefined && this.kindOf(from) === "union" && from !== to && !this.ctx.tables().typing.fits(from, to)) return false;
    return to !== undefined && !isNumeric(to) && to !== "bigint" && this.kindOf(to) !== "pointer";
  }

  // Whether an expression reaches into a variable or `this`, rather than being a temporary.
  private rooted(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.rootedNow(now) : this.rootedNow(given);
  }
  private rootedNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull" && redundantBang(e)) return this.rooted(e.expr);
    if (e.kind === "member" && !this.ctx.held().calls.has(e)) return this.rootedNow(e.object);
    if (e.kind === "index" && this.element(e)) return this.rootedNow(e.object);
    return e.kind === "this" || (e.kind === "ident" && this.ctx.lookup(e.name, undefined) !== undefined);
  }

  // Whether a check narrowed a field read.
  private isNarrowedField(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.ctx.instance().narrowedFields?.has(e) ?? false;
  }

  // Whether lending a place to `to` points to where it lives, rather than to a copy: it holds
  // exactly that type, and isn't a variable or field narrowed to part of a union.
  /** @throws {CompileError} */
  private inPlace(this: Mut<this>, given: Ref<Expr>, to: RefType): boolean {
    // A `!` on a field a check narrowed is that field, read as narrowed.
    const e = bareOf(given);
    const type = this.ctx.held().types.get(e)!;
    const local = e.kind === "ident" ? this.localOfId(e.id) : undefined;
    const ref = this.recOf(type);
    const held = ref?.kind === "ref" ? ref.to : type;
    if (local !== undefined && local.type !== type && this.kindOf(held) === "union") return false;
    // A field narrowed to one member lives inside its union, where it is stored as declared.
    const declared = this.ctx.instance().narrowedFields?.get(e);
    if (declared !== undefined) {
      if (this.kindOf(type) === "union") return false;
      const storedHere = this.stored(e);
      const unfolded = this.ctx.tables().typing.unfolded(storedHere);
      if (this.ctx.tables().typing.lower(unfolded) !== this.ctx.tables().typing.lower(declared)) return false;
    }
    // A field read through a type parameter may be stored as a different type by the concrete
    // type; at a definition, where nothing is concrete, each instance decides.
    if (e.kind === "member" && declared === undefined) {
      const stored = this.stored(e);
      if (this.ctx.tables().typing.lower(stored) !== this.ctx.tables().typing.lower(type)) return false;
    }
    return typeof type !== "string" && this.ctx.typing().kindOf(type) === "ref" ? this.ctx.tables().typing.fits(type, to) : (this.ctx.tables().typing.sameLowered(type, this.ctx.typing().rec(to).to) && this.ctx.tables().typing.sameLowered(this.ctx.typing().rec(to).to, type)) || this.ctx.tables().typing.partOfItself(type, this.ctx.typing().rec(to).to);
  }

  // Without lifetimes, a reference variable can only be pointed at something that lives as long
  // as it: a place lent where it lives, or another reference variable, declared in its own
  // scope or an enclosing one.
  /** @throws {CompileError} */
  private rebind(this: Mut<this>, target: Ref<Local>, e: Ref<Expr>): void {
    const to = target.type as RefType;
    // A `?:`, or a call's result, lives as long as what it points into.
    if (e.kind === "conditional") {
      if (this.ctx.held().types.has(e.then)) this.rebind(target, e.then);
      if (this.ctx.held().types.has(e.else)) this.rebind(target, e.else);
      return;
    }
    const from = this.ctx.borrowsFrom().get(e);
    if (from !== undefined) {
      for (const s of from) this.rebind(target, s);
      return;
    }
    if (this.elementOutlives(target, e) && this.inPlace(e, to)) return;
    const root = this.rootLocal(e);
    const lives = root === "this" || (root !== undefined && this.ctx.depthOf(root) <= this.ctx.depthOf(target.localId));
    if (!lives || !this.place(e) || !this.inPlace(e, to)) {
      throw new CompileError("E0204", `'${target.name}' can only be pointed at a variable, or a field of one, declared in its own scope or an enclosing one, so that it lives as long as '${target.name}'`, e.start, e.end);
    }
  }

  // Whether `e` reads or pops an element of an array of references declared in the target's
  // scope or an enclosing one: the element lives as long as what the array borrows.
  private elementOutlives(this: Mut<this>, target: Ref<Local>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull") return this.elementOutlives(target, e.expr);
    if (e.kind === "index") return this.arrayOutlives(target, e.object);
    if (e.kind === "call" && e.callee.kind === "member" && ["pop", "at", "find", "findLast", "shift"].includes(e.callee.name)) return this.arrayOutlives(target, e.callee.object);
    return false;
  }

  private arrayOutlives(this: Mut<this>, target: Ref<Local>, elements: Ref<Expr>): boolean {
    if (!this.holdsRefArray(this.ctx.held().types.get(elements)!)) return false;
    const held = this.rootLocal(elements);
    return held === "this" || (held !== undefined && this.ctx.depthOf(held) <= this.ctx.depthOf(target.localId));
  }

  // The binding a place is a field of, through member reads that aren't getters, or `this`.
  private rootLocal(this: Mut<this>, e: Ref<Expr>): LocalId | "this" | undefined {
    if (e.kind === "member" && !this.ctx.held().calls.has(e)) return this.rootLocal(e.object);
    if (e.kind === "this") return "this";
    return e.kind === "ident" ? this.ctx.held().locals.getById(e.id) : undefined;
  }

  // The member holding references an object literal meeting a union goes into: the one object
  // member whose literal fields its literal properties all match, as a tag picks it.
  private lentMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, to: UnionType): ObjectType | undefined {
    const members = this.ctx.typing().rec(to).members.slice();
    let found: ObjectType[] = [];
    for (const m of members) if (this.isObjectType(m) && this.ctx.typing().holdsRef(m) && this.literalsMatch(e, m)) found.push(m);
    return found.length === 1 ? found[0]! : undefined;
  }

  // Whether an object literal's properties give each literal field of `m` its value.
  private literalsMatch(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, m: ObjectType): boolean {
    const fields = this.ctx.typing().rec(m).fields.slice();
    for (const f of fields) {
      const r = this.recOf(f.type);
      if (r === undefined || r.kind !== "literal") continue;
      const value = r.value;
      const i = this.winner(e, f.name);
      if (i === undefined || !propertyHolds(e.props[i]!, value)) return false;
    }
    return true;
  }

  // An object literal meeting a type with fields holding references lends each property to
  // its field, so the literal holds what it borrows.
  /** @throws {CompileError} */
  private lendFields(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, to: ObjectType, message: string): Type {
    const own = this.ctx.held().types.get(e)!;
    if (!this.isObjectType(own)) return own;
    const fields = this.ctx.typing().rec(own).fields.slice();
    let lent: Field[] = [];
    for (const f of fields) lent.push(this.lentField(e, to, f, message));
    const type = this.ctx.tables().typing.objectType(lent);
    this.ctx.types().set(e, type);
    return type;
  }

  /** @throws {CompileError} */
  private lentField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, to: ObjectType, f: Ref<Field>, message: string): Field {
    const want = this.ctx.typing().field(to, f.name)?.type;
    const i = this.winner(e, f.name);
    if (want === undefined || i === undefined || e.props[i]!.kind === "spread" || !this.ctx.typing().holdsRef(want) || this.ctx.tables().typing.fits(f.type, want)) return { ...f };
    this.lendProp(e.props[i]!, want, message);
    return { ...f, type: want };
  }

  /** @throws {CompileError} */
  private lendProp(this: Mut<this>, p: Ref<ObjectProp>, want: Type, message: string): void {
    if (p.kind === "property") {
      const t = this.ctx.held().types.get(p.value)!;
      this.coerce(p.value, t, want, message);
      return;
    }
    if (p.kind !== "shorthand") return;
    // A shorthand lends its variable where it lives, so only as exactly what it holds.
    const held = this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(p.id))!.type;
    const wr = this.recOf(want);
    const to = wr !== undefined && wr.kind === "ref" && !wr.mutable ? wr.to : undefined;
    if (to === undefined || this.ctx.tables().typing.lower(held) !== this.ctx.tables().typing.lower(to)) {
      throw new CompileError("E0101", `${message}: write '${p.name}: ${p.name}' to lend '${p.name}' here`, p.start, p.end);
    }
  }

  // An object literal builds a class it is declared as, without its constructor, when it
  // gives every field and the class has no field hidden from it. Nested literals may build
  // the classes of nested fields.
  /** @throws {CompileError} */
  private builds(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.buildsNow(now, type, to) : this.buildsNow(given, type, to);
  }
  /** @throws {CompileError} */
  private buildsNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: Type): boolean {
    const c = this.recOf(to);
    if (e.kind !== "object" || typeof type === "string" || c?.kind !== "class") return false;
    this.cls(to as ClassType);
    for (const f of this.ctx.typing().allFields(to as ClassType)) {
      if ((f.access ?? "public") !== "public") {
        throw new CompileError("E0709", `an object literal can't build '${c.name}' because '${f.name}' is ${f.access ?? "public"}; use 'new'`, e.start, e.end);
      }
      const given = this.ctx.typing().field(type, f.name);
      if ((given === undefined)) {
        throw new CompileError("E0101", `property '${f.name}' is missing in type '${this.ctx.typing().show(type)}' but required in type '${c.name}'`, e.start, e.end);
      }
      const prop = e.props.find((p) => p.kind === "property" && p.key === f.name);
      if (!this.ctx.tables().typing.fits(given.type, f.type) && !(prop?.kind === "property" && this.builds(prop.value, given.type, f.type))) {
        const start = prop !== undefined ? prop.start : e.start;
        const end = prop !== undefined ? prop.end : e.end;
        throw new CompileError("E0101", `type '${this.ctx.typing().show(given.type)}' is not assignable to type '${this.ctx.typing().show(f.type)}'`, start, end);
      }
    }
    return true;
  }

  /** @throws {CompileError} */
  excess(this: Mut<this>, given: Ref<Expr>, to: Type): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.excessNow(now, to);
    else this.excessNow(given, to);
  }
  /** @throws {CompileError} */
  private excessNow(this: Mut<this>, e: Ref<Expr>, to: Type): void {
    to = this.ctx.typing().unfold(to);
    if (e.kind !== "object" || typeof to === "string" || this.ctx.typing().isUnknown(to)) return;
    // Against a union, a name no member has is excess, and the literal is checked as the one
    // member that has all its names, when one does.
    const u = this.ctx.typing().rec(to);
    if (u.kind === "union") {
      let objects: Exclude<Type, string>[] = [];
      for (const member of u.members) {
        const t = this.ctx.typing().unfold(member);
        const m = this.recOf(t);
        if (typeof t !== "string" && (m?.kind === "object" || m?.kind === "class")) objects.push(t);
      }
      if (objects.length === 0) return;
      let whole: Exclude<Type, string>[] = objects.slice();
      for (const p of e.props) {
        if (p.kind === "spread") continue;
        const name = propName(p);
        if (!objects.some((m) => this.ctx.typing().field(m, name) !== undefined)) {
          throw new CompileError("E0101", `object literal may only specify known properties, and '${name}' does not exist in type '${this.ctx.typing().show(to)}'`, p.start, p.end);
        }
        whole = whole.filter((m) => this.ctx.typing().field(m, name) !== undefined);
      }
      if (whole.length === 1) this.excess(e, whole[0]!);
      return;
    }
    for (const p of e.props) {
      // A spread's fields aren't checked as excess, as in TypeScript.
      if (p.kind === "spread") continue;
      const name = propName(p);
      const found = this.ctx.typing().field(to, name);
      if (found === undefined) {
        throw new CompileError("E0101", `object literal may only specify known properties, and '${name}' does not exist in type '${this.ctx.typing().show(to)}'`, p.start, p.end);
      }
      if (p.kind === "property") this.excess(p.value, found.type);
    }
  }

  // Properties are checked in source order, which is the order they run in.
  // `{ ...a, x: 1, ...b }`: the fields of each part in order, a later one replacing an earlier one
  // of its name. A spread takes an object's fields, or an instance's public ones.
  /** @throws {CompileError} */
  private objectSpread(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): Type {
    let merged = new Map<string, Field>();
    let written = new Set<string>();
    // The spread a field comes from, when that spread copies a place rather than taking over a
    // value made for it.
    let copied = new Map<string, ObjectProp>();
    for (const p of e.props) {
      if (p.kind !== "spread") {
        const f = this.property(p);
        if (written.has(f.name)) throw new CompileError("E0402", `duplicate property '${f.name}'`, p.start, p.end);
        written.add(f.name);
        merged.delete(f.name);
        copied.delete(f.name);
        merged.set(f.name, f);
        continue;
      }
      const t = this.value(p.value);
      const arg9532_1 = this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
      const low = this.ctx.tables().typing.lowerKeepingBrands(arg9532_1);
      // An object-typed parameter stands for any type with its fields, which its bound names.
      const lr = this.recOf(low);
      const br = lr?.kind === "param" ? this.recOf(lr.bound) : undefined;
      const heldType = br?.kind === "object" ? (lr as ParamRecord).bound! : low;
      const held = this.recOf(heldType);
      if (held === undefined || (held.kind !== "object" && held.kind !== "class") || this.ctx.typing().isTuple(heldType)) {
        throw new CompileError("E0119", `'...' in an object literal spreads an object or an instance, not '${this.ctx.typing().show(t)}'`, p.start, p.end);
      }
      if (this.ctx.typing().holdsRef(heldType)) throw unsupported("spreads of values holding references", p);
      if ((rustClassOf(this.ctx.tables().typing, heldType) !== undefined)) throw new CompileError("E1004", `a Rust '${rustClassOf(this.ctx.tables().typing, heldType)!.name}' has no fields Fish can read, so it can't be spread; call its methods for what it holds`, p.start, p.end);
      const place = this.copiesPlace(p.value);
      // A value made for the spread is taken apart field by field, which would skip its disposer,
      // and so is a place a `?:`, `??` or `match` gives, which the choice moves.
      if (this.ctx.tables().typing.disposable(heldType) && !this.copiesPlace(p.value, true)) {
        const name = this.ctx.typing().show(heldType);
        throw new CompileError("E0214", `this spread would take apart ${place ? `the '${name}' this choice moves` : `a new '${name}'`}, but '${name}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; put it in a variable and spread that, which copies its fields`, p.start, p.end);
      }
      const parts = held.kind === "class" ? this.ctx.typing().allFields(heldType as ClassType).filter((f) => (f.access ?? "public") === "public") : held.fields;
      for (const f of parts) {
        merged.delete(f.name);
        merged.set(f.name, { name: f.name, type: f.type });
        if (place) copied.set(f.name, cloneObjectProp(p));
        else copied.delete(f.name);
      }
    }
    // A spread of a place copies the fields it gives, which must be ones a clone may copy; its
    // Dyns copy one by one, as an array method's elements do.
    for (const [name, p] of copied) this.clonable(merged.get(name)!.type, { start: p.start, end: p.end }, undefined, true);
    return this.ctx.tables().typing.objectType([...merged.values()]);
  }

  // Whether a value may be a place's, which taking it copies: a place, or any branch of `!`,
  // `?:`, `??` or a `match` giving one, a match arm's block through its `return`s. A place here
  // is what codegen copies rather than takes over: any field read but a getter's, a shared
  // value's copy or one the runtime computes, through unions and optional chains too.
  // With `direct`, whether it is a place itself, not one a choice gives: a choice moves the place
  // it gives.
  private copiesPlace(this: Mut<this>, e: Ref<Expr>, direct: boolean = false): boolean {
    // A reference, whatever gives it, is read where its value lives; an assignment gives its
    // target's value.
    const given = this.ctx.held().types.get(e);
    if ((given !== undefined && this.isRefType(given)) || e.kind === "assign") return true;
    if (e.kind === "nonNull" || (e.kind === "as" && this.kindOf(this.ctx.held().coercions.get(e.expr) ?? this.ctx.held().types.get(e.expr)) === "union" && !this.ctx.tables().typing.fits(this.ctx.held().coercions.get(e.expr) ?? this.ctx.held().types.get(e.expr)!, given!))) return this.copiesPlace(e.expr, direct);
    if (direct && (e.kind === "conditional" || e.kind === "match" || (e.kind === "binary" && e.op === "??"))) return false;
    if (e.kind === "conditional") return (this.ctx.held().types.has(e.then) && this.copiesPlace(e.then)) || (this.ctx.held().types.has(e.else) && this.copiesPlace(e.else));
    if (e.kind === "binary" && e.op === "??") return this.copiesPlace(e.left) || this.copiesPlace(e.right);
    if (e.kind === "match") return e.arms.some((a) => (a.body.kind === "block" ? this.armReturns(a.body).some((x) => this.copiesPlace(x)) : this.copiesPlace(a.body)));
    if (e.kind === "member") return !this.ctx.held().calls.has(e) && !this.ctx.copiesOut().has(e) && !this.ctx.view().computed.has(e);
    if (e.kind === "index") return this.element(e);
    return e.kind === "ident" || e.kind === "this";
  }

  // The values a match arm's block gives, through its own `return`s, not those of functions in it.
  private armReturns(block: Ref<Stmt>): Expr[] {
    let found: Expr[] = [];
    walkWhile({ of: "stmt", node: block }, (n) => {
      if ((n.of === "expr" && n.node.kind === "arrow") || (n.of === "stmt" && n.node.kind === "function")) return false;
      if (n.of === "stmt" && n.node.kind === "return" && (n.node.value !== undefined)) found.push(cloneExpr(n.node.value));
      return true;
    });
    return found;
  }

  /** @throws {CompileError} */
  private property(this: Mut<this>, p: Ref<ObjectProp>): Field {
    const field = this.propertyField(p);
    // A generic function value is held as it is, captures nothing, and is called by name.
    const fr = this.recOf(field.type);
    if (fr?.kind === "closure" && (fr.generic !== undefined)) return field;
    // A value for a field the object's type holds a Dyn in is boxed into it.
    const boxed = p.kind === "property" ? this.ctx.exprsState.wanted.get(p.value) : undefined;
    // `null`, or an Option, already is what an optional Dyn field holds.
    const plain = this.ctx.tables().typing.lower(field.type);
    const already = plain === "null" || (typeof plain !== "string" && this.ctx.typing().kindOf(plain) === "union") || (boxed !== undefined && plain === this.ctx.tables().typing.lower(boxed));
    if (p.kind === "property" && boxed !== undefined && typeof boxed !== "string" && this.kindOf(boxed) === "dyn" && !already) {
      this.coerceAs(p.value, field.type, boxed, "type ", " is not assignable to type ", "");
      return { ...field, type: boxed };
    }
    // An arrow written for a field the object's type stores a callable in is boxed into it.
    const want = p.kind === "property" ? this.ctx.exprsState.wanted.get(p.value) : undefined;
    if (p.kind === "property" && typeof field.type !== "string" && this.ctx.typing().kindOf(field.type) === "closure" && (want !== undefined) && this.isCallable(want)) {
      this.coerceAs(p.value, field.type, want, "type ", " is not assignable to type ", "");
      return { ...field, type: want };
    }
    // With no type to say which, a sync arrow is stored as a callable of its own signature.
    const fn = this.recOf(field.type);
    if (fn?.kind === "closure" && p.kind === "property" && this.kindOf(fn.returns) !== "future") {
      const names = fn.params.map((_, i) => `p${i}`);
      const signature: FunctionRecord = fn.throws !== undefined ? { kind: "function", name: fn.name, names, params: fn.params.slice(), returns: fn.returns, throws: fn.throws, fields: [] } : { kind: "function", name: fn.name, names, params: fn.params.slice(), returns: fn.returns, fields: [] };
      const own = this.ctx.tables().typing.callableFrom(signature);
      this.coerceAs(p.value, field.type, own, "type ", " is not assignable to type ", "");
      return { ...field, type: own };
    }
    if (typeof field.type !== "string" && this.ctx.typing().kindOf(field.type) === "closure") throw unsupported("functions stored in objects", p);
    return field;
  }

  /** @throws {CompileError} */
  private propertyField(this: Mut<this>, p: Ref<ObjectProp>): Field {
    if (p.kind === "property") {
      // An object stores its fields, so an arrow written in one owns what it captures.
      if (p.value.kind === "arrow") this.ctx.exprsState.owning.add(p.value.id);
      const type = this.value(p.value);
      // A value written `as const` keeps its literal type.
      if (this.writtenConst(p.value)) return { name: nameText(p.key)!, type };
      const widened = this.ctx.typing().widenLet(type);
      if (widened !== type) this.coerce(p.value, type, widened, "");
      return { name: nameText(p.key)!, type: widened };
    }
    if (p.kind !== "shorthand") {
      throw unsupported(p.kind === "spread" ? "spread elements" : p.kind === "method" ? "methods in object literals beside a spread or a computed key" : "accessors in object literals beside a spread or a computed key", p);
    }
    if ((p.default !== undefined)) throw new CompileError("E0004", "'=' in an object literal is only valid in a destructuring pattern", p.start, p.end);
    // A shorthand reads its variable like a name does: within its switch case, narrowed, and
    // widened from an enum member to the enum like any property.
    const localId = this.ctx.lookup(p.name, { ...p });
    if (localId === undefined) throw new CompileError("E0401", `cannot find name '${p.name}'${didYouMean(p.name, this.ctx.names(p.start))}`, p.start, p.end);
    const localType = this.lc(localId).type;
    if (!this.ctx.reachable(localId)) {
      throw new CompileError("E0403", `'${p.name}' is declared in another case of this switch, which jumping straight here skips; declare it before the switch`, p.start, p.end);
    }
    if (this.ctx.tables().session.plain === true) this.ctx.locals().setId(p.id, localId);
    else this.ctx.locals().set({ ...p }, localId);
    const narrowed = this.ctx.narrowed(localId);
    const js = this.ctx.typing().jsRead(localType, narrowed);
    if (js === "one") {
      const readAs = this.ctx.narrowed(localId)!;
      throw new CompileError("E1005", `'${p.name}' is read out of JS as a '${this.ctx.typing().show(readAs)}' here; write '${p.name}: ${p.name}'`, p.start, p.end);
    }
    if (js === "several") return { name: p.name, type: this.stillJs(localType) };
    const read = this.ctx.narrowed(localId);
    return { name: p.name, type: this.ctx.typing().widenEnum(read ?? localType) };
  }

  // What a variable holding a JsValue reads as where `typeof` left several kinds of JS value:
  // the JsValue, taken out of a union holding it, through a reference too.
  private stillJs(this: Mut<this>, t: Type): Type {
    if (this.isRefType(t)) {
      const arg9623_1 = this.ctx.typing().rec(t).to;
      const to = this.stillJs(arg9623_1);
      const arg9661_1 = this.ctx.typing().rec(t).mutable;
      return this.ctx.tables().typing.refType(to, arg9661_1);
    }
    const u = this.recOf(t);
    return u?.kind === "union" ? u.members.find((t) => this.ctx.typing().isPlainJs(t))! : t;
  }

  // The type of what an assignment replaces: a `let` variable, or a field inside one.
  // `const` is deeply immutable, so no field of a constant can change.
  // The type an assignment stores. Through an accessor that is the setter's parameter, and
  // an assignment that also reads, like `+=`, needs the getter too.
  /** @throws {CompileError} */
  private assignable(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    const now = this.ctx.tables().rewrites.rewritten(target);
    return now !== undefined ? this.assignableWritten(target, now, reads) : this.assignableWritten(target, target, reads);
  }
  // The place a write changes is what it names, through a `!`.
  /** @throws {CompileError} */
  private assignableWritten(this: Mut<this>, target: Ref<Expr>, written: Ref<Expr>, reads: boolean): Type {
    if (written.kind !== "nonNull") return this.assignableAt(target, written, reads);
    const now = this.ctx.tables().rewrites.rewritten(written.expr);
    return now !== undefined ? this.assignableAt(target, now, reads) : this.assignableAt(target, written.expr, reads);
  }
  /** @throws {CompileError} */
  private assignableAt(this: Mut<this>, target: Ref<Expr>, place: Ref<Expr>, reads: boolean): Type {
    const outer = this.ctx.exprsState.writing;
    const updating = this.ctx.exprsState.updating;
    this.ctx.exprsState.writing = target.id;
    this.ctx.exprsState.updating = reads ? place.id : undefined;
    try {
      const type = this.assignableTo(target, reads);
      // A field narrowed to one member, read and written back as `+=` does, keeps that member in
      // its union's payload; any other write is of the place as declared.
      const declared = reads ? this.ctx.instance().narrowedFields?.get(place) : undefined;
      const kept = declared === undefined ? undefined : this.ctx.narrowedField(place);
      const stored = kept !== undefined && this.kindOf(kept) !== "union" ? this.stored(place) : undefined;
      const storedUnfolded = kept !== undefined && stored !== undefined ? this.ctx.tables().typing.unfolded(stored) : undefined;
      const storedLow = storedUnfolded !== undefined ? this.ctx.tables().typing.lower(storedUnfolded) : undefined;
      if (kept !== undefined && storedLow !== undefined && storedLow === this.ctx.tables().typing.lower(declared!)) {
        this.ctx.types().set(place, kept);
        return kept;
      }
      this.ctx.instance().narrowedFields?.delete(place);
      if (reads && this.ctx.view().jsMembers.has(target)) throw unsupported("compound assignments to a package's properties", target);
      return type;
    } finally {
      this.ctx.exprsState.writing = outer;
      this.ctx.exprsState.updating = updating;
    }
  }

  // Whether a `!` is on a value that can't be empty, decided where the `!` is first checked and
  // marked there. Only `null` itself is always empty.
  /** @throws {CompileError} */
  private redundant(this: Mut<this>, e: Ref<Extract<Expr, { kind: "nonNull" }>>, given: Type): boolean {
    if (this.redundantMark(e) === undefined) this.ctx.asWritten();
    const known = this.redundantMark(e);
    if (known !== undefined) return known;
    const held = this.isRefType(given) ? this.ctx.typing().rec(given).to : given;
    if (held === "null") throw new CompileError("E0108", "'!' takes the value out of an Option, and this is a 'null', which is always empty", e.start, e.end);
    const redundant = !this.ctx.typing().isOption(held);
    const now = this.ctx.tables().rewrites.rewritten(e);
    const marked: Expr = now !== undefined && now.kind === "nonNull" ? { ...now, redundant } : { ...e, redundant };
    this.ctx.tables().rewrites.replace(e, marked);
    return redundant;
  }
  // Whether a `!` was marked redundant, as checking has it so far.
  private redundantMark(this: Mut<this>, e: Ref<Expr>): boolean | undefined {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return now !== undefined ? bangMark(now) : bangMark(e);
  }

  /** @throws {CompileError} */
  private assignableTo(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    // Only a `!` that can't fail is a place: the place it is written on.
    if (target.kind === "nonNull") {
      const type = this.assignableTo(target.expr, reads);
      if (!this.redundant(target, this.ctx.held().types.get(target.expr)!)) throw new CompileError("E0003", "can only assign to a variable or a field", target.start, target.end);
      this.ctx.types().set(target, this.ctx.held().types.get(target.expr)!);
      return type;
    }
    this.untuple(target);
    const now = this.ctx.tables().rewrites.rewritten(target);
    return now !== undefined ? this.assignableToNow(now, reads) : this.assignableToNow(target, reads);
  }
  /** @throws {CompileError} */
  private assignableToNow(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    if (target.kind === "ident" && this.ctx.lookup(target.name, undefined) === undefined && this.ctx.tables().cGlobals.has(target.name)) return this.cGlobal(target, true);
    if ((target.kind === "member" || target.kind === "index") && target.object.kind === "ident") this.ctx.exprsState.objects.add(target.object.id);
    const setter = target.kind === "member" ? this.accessor(target) : undefined;
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    intoMember(tb.typing, target, tb.arenas.instanceOf(checking).types);
    const indexed = target.kind === "index" ? this.read(target.object) : undefined;
    if (indexed !== undefined && stringLike(this.ctx.tables().typing, indexed)) {
      throw new CompileError("E0802", "strings can't be changed; build a new one instead, joining parts with '+'", target.start, target.end);
    }
    if (indexed !== undefined && this.ctx.typing().isPlainJs(indexed)) throw new CompileError("E1005", "writing a JS value's elements isn't supported yet; a 'JsValue' is read with 'at'", target.start, target.end);
    const holder = target.kind === "member" ? this.ctx.held().types.get(target.object) : undefined;
    if (target.kind === "member" && holder !== undefined && this.isArray(this.isRefType(holder) ? this.ctx.typing().rec(holder).to : holder)) {
      const name = target.name;
      const capacity = name === "capacity";
      if (TYPED_MEMBERS.has(name)) throw new CompileError("E0208", `a typed array's '${name}' can't be set`, target.start, target.end);
      throw new CompileError("E0208", capacity ? "an array's 'capacity' can't be set; use 'reserve(n)' to make room, or 'shrinkToFit()' to give it back" : "an array's 'length' can't be set; use 'pop()' to remove elements, or 'push' to add them", target.start, target.end);
    }
    const table = holder !== undefined ? (this.isRefType(holder) ? this.ctx.typing().rec(holder).to : holder) : undefined;
    if (table !== undefined && typeof table !== "string" && this.ctx.typing().kindOf(table) === "map") {
      throw new CompileError("E0208", "a Map's or a Set's 'size' can't be set; use 'delete' or 'clear' to remove entries", target.start, target.end);
    }
    const heldType = holder !== undefined && this.isRefType(holder) ? this.ctx.typing().rec(holder).to : holder;
    if (target.kind === "member" && heldType !== undefined && stringLike(this.ctx.tables().typing, heldType)) {
      throw new CompileError("E0802", `a string's '${target.name}' can't be changed; strings can't be changed, so build a new one instead`, target.start, target.end);
    }
    // A top-level const, or a part of one, was computed while compiling and never changes.
    const root = rootName(target);
    if (root !== undefined && (this.ctx.lookup(root, undefined) === undefined) && this.ctx.byName().has(`lazy ${root}`)) {
      throw new CompileError("E0207", `'${root}' is a lazy top-level const, made once on its first use, so it never changes after; a global that changes is a const holding an Atomic or a Lock`, target.start, target.end);
    }
    if (root !== undefined && (this.ctx.lookup(root, undefined) === undefined) && this.ctx.byName().has(`const ${root}`)) {
      throw new CompileError("E0207", `'${root}' is a top-level const, computed while compiling, so it never changes; a global that changes is a const holding an Atomic or a Lock`, target.start, target.end);
    }
    if (!this.place(target)) throw new CompileError("E0003", "can only assign to a variable or a field", target.start, target.end);
    if (setter === undefined || target.kind !== "member") {
      const read = this.value(target);
      // Below a read through a Dyn, the place is part of a copy.
      if (!this.ctx.view().computed.has(target) && this.readCopy(target)) throw new CompileError("E0211", "this is part of a value read through a Dyn, which gives a copy, so writing it would change only the copy; change it through a method", target.start, target.end);
      if (this.ctx.view().computed.has(target)) {
        const holder = target.kind === "member" || target.kind === "index" ? this.ctx.held().types.get(target.object) : undefined;
        const named = target.kind === "member" ? target.name : undefined;
        // A JS handle's property is written in JS, whatever holds the handle.
        const handle = holder === undefined ? undefined : this.ctx.typing().jsShape(this.isRefType(holder) ? this.ctx.typing().rec(holder).to : holder);
        const shape = this.recOf(handle);
        let field: Field | undefined = undefined;
        if (shape !== undefined) for (const f of shape.fields) if (field === undefined && f.name === named) field = { ...f };
        if (field !== undefined) {
          if (field.readonly === true) throw new CompileError("E0208", `'${field.name}' is read-only in its declaration`, target.start, target.end);
          return this.crossing(field.type, `property '${field.name}' is a`, { start: target.start, end: target.end });
        }
        const hr = this.recOf(holder);
        const through = hr?.kind === "dyn" || (hr?.kind === "ref" && this.kindOf(hr.to) === "dyn");
        // An interface's getter declares a property only read through a Dyn, as in TypeScript.
        const dyn = hr?.kind === "dyn" ? hr : hr?.kind === "ref" ? this.recOf(hr.to) : undefined;
        const of = dyn?.kind === "dyn" ? this.recOf(dyn.of) : undefined;
        const declared = of?.kind === "interface" ? of.fields.find((f) => f.name === named) : undefined;
        if (declared?.readonly === true) throw new CompileError("E0208", `cannot assign to '${declared.name}' because it is a read-only property`, target.start, target.end);
        // A field written through a Dyn goes through its slot, into the value the Dyn holds.
        const writes = through && target.kind === "member" ? declared?.type : undefined;
        if (writes !== undefined) {
          this.changeable(target, "assign to", true);
          this.ctx.types().set(target, writes);
          return writes;
        }
        throw new CompileError(through ? "E0211" : "E0208", through ? "writing a field through a Dyn isn't supported yet; change it through a method" : `'${named ?? "undefined"}' is read-only: the runtime keeps it`, target.start, target.end);
      }
      // A whole value assigned to a mutable reference is written through it, to what it was
      // declared to point to, whatever a check narrowed it to. An update like `+=` keeps the
      // member, so it goes through the narrowed reference.
      const declared = target.kind === "ident" && !reads ? this.localOfId(target.id)!.type : read;
      // A constructor's assignment to a field of `this` sets the field rather than writing through it.
      const initialises = target.kind === "member" && target.object.kind === "this" && this.ctx.st.self?.constructor === true && this.selfDeclares(target.name);
      if ((target.kind === "ident" || target.kind === "member") && !initialises && this.isRefType(declared) && this.ctx.typing().rec(declared).mutable) {
        // What a type parameter stands for may be wider than any value written here.
        if (this.kindOf(this.ctx.typing().rec(declared).to) === "param") {
          throw new CompileError("E0206", `can't assign a whole value through '${this.placeText(target)}', which may point to a wider value; assign its fields instead`, target.start, target.end);
        }
        if (target.kind === "member") this.changeable(target, "assign to");
        else {
          const id = this.localOfId(idOfExpr(target))!.localId;
          if (this.ctx.captured(id)) this.ctx.changesCapture(id, "", "assign to", target, true);
        }
        this.ctx.types().set(target, declared);
        this.ctx.coercions().set(target, this.ctx.typing().rec(declared).to);
        return this.ctx.typing().rec(declared).to;
      }
      // A whole value goes in a variable as declared, whatever a check narrowed it to.
      if (target.kind === "ident" && !reads && declared !== read && !this.isRefType(declared)) {
        this.ctx.types().set(target, declared);
        this.ctx.copiesOut().delete(target);
      }
      const checking = this.ctx.checking();
      const tb = this.ctx.tables();
      intoMember(tb.typing, target, tb.arenas.instanceOf(checking).types);
      this.changeable(target, "assign to");
      const type = this.stored(target);
      this.ctx.types().set(target, type);
      return type;
    }
    const setterInstance = this.ctx.instanceOf(setter, undefined);
    const type = this.ctx.paramTypes(setterInstance)[0]!;
    if (reads && this.value(target) !== type) {
      throw new CompileError("E0705", `the getter and setter of '${target.name}' must have the same type`, target.start, target.end);
    }
    this.changeable(target, "assign to", true);
    const instance = this.ctx.instanceOf(setter, undefined);
    this.ctx.setters().set(cloneExpr(target), instance);
    this.ctx.types().set(target, type);
    return type;
  }

  // Whether the class whose constructor or method this is declares a field of this name.
  private selfDeclares(this: Mut<this>, name: string): boolean {
    const self = this.ctx.st.self?.type;
    if (self === undefined) return false;
    const record = this.ctx.typing().rec(self);
    for (const f of record.fields) if (f.name === name) return true;
    return false;
  }

  // The type a write stores. Read through a type parameter, a field has its bound's type, but
  // in an instance it is stored as the concrete type's field, which may be narrower.
  /** @throws {CompileError} */
  private stored(this: Mut<this>, target: Ref<Expr>): Type {
    if (target.kind !== "member") return this.ctx.held().types.get(target)!;
    // Through a reference, what it points to stores the field; a field a check narrowed holds
    // its member inside the union.
    const written = this.isNarrowedField(target.object) ? this.ctx.held().types.get(target.object)! : this.stored(target.object);
    const holder = this.ctx.tables().typing.lower(written);
    const hr = this.recOf(holder);
    const object = hr?.kind === "ref" ? this.ctx.tables().typing.lower(hr.to) : holder;
    if (stringLike(this.ctx.tables().typing, object)) throw new CompileError("E0802", `a string's '${target.name}' can't be changed; strings can't be changed, so build a new one instead`, target.start, target.end);
    if (typeof object !== "string" && this.ctx.typing().kindOf(object) === "union") {
      throw new CompileError("E0109", `can't assign to '${target.name}' through '${this.ctx.typing().show(object)}'; narrow it to one member first`, target.start, target.end);
    }
    const found = typeof object !== "string" ? this.ctx.typing().field(object, target.name)?.type : undefined;
    // A pattern or brand the field was declared with is what a write must match, though lowering
    // made it a string or the brand's base.
    const declared = this.ctx.held().types.get(target)!;
    if (found !== undefined && (this.ctx.tables().typing.holdsPattern(declared) || this.ctx.tables().typing.holdsBrand(declared)) && this.ctx.tables().typing.lower(declared) === this.ctx.tables().typing.lower(found)) return declared;
    return found !== undefined ? found : declared;
  }

  // The setter an assignment to a class member runs, if it is an accessor. A getter alone
  // makes the property read-only.
  /** @throws {CompileError} */
  private accessor(this: Mut<this>, target: Ref<Extract<Expr, { kind: "member" }>>): BodyId | undefined {
    const read = this.value(target.object);
    const object = this.ctx.tables().typing.lower(read);
    const or = this.recOf(object);
    if (or?.kind !== "class" || (this.ctx.typing().field(object as ClassType, target.name) !== undefined)) return undefined;
    const getter = this.inheritedOf(object as ClassType, "getters", target.name) !== undefined;
    const setter = this.inheritedOf(object as ClassType, "setters", target.name);
    if ((setter === undefined) && getter) {
      throw new CompileError("E0208", `cannot assign to '${target.name}' because it is a read-only property`, target.start, target.end);
    }
    if (setter === undefined) return undefined;
    const declaring = setter.declared ?? setter.owner!;
    const bodyId = setter.bodyId;
    const access = setter.access;
    this.visible(access, declaring, target.name, target);
    return bodyId;
  }

  // A variable, `this`, or a field inside one: somewhere a value lives, rather than a
  // temporary.
  // A getter's result is a temporary, so a path through one isn't a place.
  private place(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.placeNow(now) : this.placeNow(given);
  }
  private placeNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const bare = this.bare(e);
    return this.placeIn(bare);
  }
  private placeIn(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" && !e.optional && !this.ctx.held().calls.has(e)) return this.placeThrough(e.object);
    if (e.kind === "index" && this.element(e)) return this.placeThrough(e.object);
    return e.kind === "this" || (e.kind === "ident" && this.ctx.lookup(e.name, undefined) !== undefined);
  }
  private placeThrough(this: Mut<this>, object: Ref<Expr>): boolean {
    // An enum's member, and a field every member of a union shares, are values, not places.
    const t = this.ctx.held().types.get(object);
    const held = typeof t !== "string" && this.kindOf(t) === "ref" ? this.ctx.typing().rec(t as RefType).to : t;
    if (held === undefined || (typeof held !== "string" && this.ctx.typing().kindOf(held) === "union")) return false;
    // A field of what a call's reference points at lives there, as one through a variable does.
    const base = this.bare(object);
    if (base.kind === "call") return t !== undefined && this.isRefType(t);
    return this.placeIn(base);
  }

  // Checks that a `for...of mut` loop may lend its array's elements mutably: the array is a place,
  // and one that may change.
  /** @throws {CompileError} */
  lendsElements(this: Mut<this>, e: Ref<Expr>): void {
    if (!this.place(e)) throw new CompileError("E0101", "'for...of mut' changes the array where it lives, so loop over a variable or a field; give the value a name first, as in 'let xs = ...;'", e.start, e.end);
    this.changeable(e, "mutably borrow the elements of");
  }

  // Checks that a place, already typed, may change. `const` is deeply immutable, so no field
  // of a constant can change, and `this` changes only in a constructor or a method declared
  // `this: Mut<this>`.
  // A setter changes its whole object, whatever field it is named for: `setter` says one runs.
  /** @throws {CompileError} */
  private changeable(this: Mut<this>, given: Ref<Expr>, action: string, setter = false): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.changeableNow(now, action, setter);
    else this.changeableNow(given, action, setter);
  }
  /** @throws {CompileError} */
  private changeableNow(this: Mut<this>, target: Ref<Expr>, action: string, setter: boolean): void {
    // Below a read through a Dyn, the place is part of a copy.
    if (this.readCopy(target) && !this.ctx.view().computed.has(target)) throw new CompileError("E0211", `cannot ${action} this: it is part of a value read through a Dyn, which gives a copy, so the change would be lost; change it through a method`, target.start, target.end);
    let cur = this.bare(target);
    let path = "";
    // The part of the path naming the field the setter is for.
    let named: string | undefined = undefined;
    // Through a mutable reference anything below it may change, whatever variable holds the
    // reference, as long as nothing above it is shared.
    let throughMut = false;
    while (true) {
      const root = cur;
      if (root.kind !== "member" && !(root.kind === "index" && this.element(root))) {
        cur = root;
        break;
      }
      if (root.kind === "member") this.readonly(root, target, action);
      const holder = this.ctx.held().types.get(root.object);
      const referred = typeof holder !== "string" && this.kindOf(holder) === "ref" ? this.ctx.typing().rec(holder as RefType).to : holder;
      if (typeof referred !== "string" && this.kindOf(referred) === "shared") {
        const why = (this.ctx.typing().rec(referred as SharedType)).which === "shared" ? "is shared between threads" : "is an 'Rc', whose value every clone of it reads";
        const shownTarget = this.placeText(target);
        const rootObject = this.bare(root.object);
        const shownRoot = this.placeText(rootObject);
        throw new CompileError("E0304", `cannot ${action} '${shownTarget}' because '${shownRoot}' ${why}; change it inside '${shownRoot}.update(...)'`, target.start, target.end);
      }
      if (this.ctx.st.sharing && this.ctx.typing().interiorMutable(this.ctx.held().types.get(root)!) && this.isParamPath(root)) {
        const why = this.ctx.st.counting ? `'${this.placeText(root)}' is borrowed where it lives, outside 'update'` : `other tasks borrow '${this.placeText(root)}' without the lock`;
        throw new CompileError("E0304", `cannot ${action} '${this.placeText(target)}' inside 'update': ${why}, so it changes only through its own methods`, target.start, target.end);
      }
      if (typeof holder !== "string" && this.kindOf(holder) === "ref" && this.ctx.typing().rec(holder as RefType).mutable) throughMut = true;
      else if (typeof holder !== "string" && this.kindOf(holder) === "ref") {
        const sharedRoot = this.bare(root.object);
        const shownRoot = this.placeText(sharedRoot);
        let fixes: Fix[] = [];
        if (sharedRoot.kind === "ident") {
          const lid = this.localOfId(sharedRoot.id)?.localId;
          if (lid !== undefined) fixes = this.paramRefToMutFix(lid);
        }
        throw withFixes(new CompileError("E0206", `cannot ${action} '${this.placeText(target)}' because '${shownRoot}' is a shared reference ('Ref'), which only reads`, target.start, target.end), fixes);
      }
      // A rest tuple's element is named by its place in the tuple, its array left unsaid.
      if (root.kind === "index" && root.index.kind === "int" && this.ctx.view().restStarts.has(root.object)) path = `[${BigInt(this.ctx.view().restStarts.get(root.object)!) + root.index.value}]${path}`;
      else if (!(root.kind === "member" && this.ctx.view().restStarts.has(root))) path = `${root.kind === "member" ? (/^\d+$/.test(root.name) ? `[${root.name}]` : `.${shownName(root.name)}`) : "[...]"}${path}`;
      // The last part, the field the setter is named for.
      if (named === undefined) named = path;
      cur = this.bare(root.object);
    }
    const root = cur;
    if (this.ctx.st.sharing && path === "" && this.isParamPath(root)) {
      const whole = this.ctx.held().types.get(root)!;
      const wr = this.recOf(whole);
      if (this.ctx.typing().interiorMutable(wr?.kind === "ref" ? wr.to : whole)) {
        const why = this.ctx.st.counting ? "its interior-mutable fields are borrowed where they live, outside 'update'" : "other tasks borrow its interior-mutable fields without the lock";
        throw new CompileError("E0304", `cannot ${action} '${this.placeText(target)}' as a whole inside 'update': ${why}; change its other fields one by one`, target.start, target.end);
      }
    }
    // A setter may change any field of its object, as a method taking `Mut<this>` may.
    if (setter && target.kind === "member") {
      const changed = root.kind === "ident" ? this.localOfId(root.id)!.localId : "this";
      this.ctx.changesPath(changed, path.slice(0, (path.length - named!.length) as i64), `call the setter of '${target.name}' on`, target.object);
    }
    if (root.kind === "this" || root.kind === "super") {
      this.changesThis(path, action, target);
      return;
    }
    // Through a mutable reference a call gives, what it refers to may change; a shared one was
    // refused on the way up.
    if (root.kind === "call") return;
    const id = this.localOfId(idOfExpr(root))!.localId;
    this.changesLocal(id, path, action, target, throughMut);
  }

  // A value moved into a new `Dyn`: its type implements the interface, and owns everything and
  // changes only under locks, since a Dyn hides what it holds from every later check and may
  // cross to another thread.
  /** @throws {CompileError} */
  private boxing(this: Mut<this>, given: Ref<Expr>, type: Type, to: DynType, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.boxingNow(now, type, to, message);
    else this.boxingNow(given, type, to, message);
  }
  /** @throws {CompileError} */
  private boxingNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, message: string): void {
    if (this.ctx.typing().promiseElement(this.ctx.typing().rec(to).of) !== undefined) {
      const lowered = this.ctx.tables().typing.lower(type);
      this.boxingFuture(e, lowered, to, message);
      return;
    }
    const low = this.ctx.tables().typing.lower(type);
    if (this.relaying(low, to)) {
      if (this.isRefType(this.ctx.held().types.get(e)!)) throw withFixes(new CompileError("E0202", "can't move a value out of a reference to it into a Dyn, since the reference only borrows it; use '.clone()' to hand over a copy", e.start, e.end), this.cloneExprFix(e, low));
      const lowTo = this.ctx.tables().typing.lower(to);
      this.ctx.tables().dynMembers.set(`${this.ctx.typing().keyId(low)} ${this.ctx.typing().keyId(lowTo)}`, { methods: [], fields: [], clone: "copy" });
      this.ctx.coercions().set(e, to);
      return;
    }
    if (this.ctx.typing().callableOf.has(this.ctx.typing().rec(to).of)) this.storing(e, low, to, message);
    else if (this.isRefType(this.ctx.held().types.get(e)!)) throw withFixes(new CompileError("E0202", "can't move a value out of a reference to it into a Dyn, since the reference only borrows it; use '.clone()' to hand over a copy", e.start, e.end), this.cloneExprFix(e, low));
    const held = this.ctx.tables().typing.lower(type);
    if (typeof held !== "string" && this.ctx.typing().kindOf(held) === "dyn") throw new CompileError("E0801", `a '${this.ctx.typing().show(held)}' can't become a '${this.ctx.typing().show(to)}' yet; box the value it was made from`, e.start, e.end);
    // A Dyn's copy is the compiler's, which an instance with a disposer never gets.
    if (this.ctx.typing().holdsPart(held, (u) => this.ctx.typing().disposable(u))) {
      throw unsupported(this.ctx.typing().callableOf.has(this.ctx.typing().rec(to).of) ? "closures holding a value with a '[Symbol.dispose]' method, when stored or passed on as function values," : "values with a '[Symbol.dispose]' method held in a Dyn", e);
    }
    const reason = this.ctx.typing().callableOf.has(this.ctx.typing().rec(to).of) ? undefined : unsatisfied(type, this.ctx.typing().rec(to).of, this.ctx.members(), { start: e.start, end: e.end });
    if (reason !== undefined) throw new CompileError("E0101", `${message}: ${reason}`, e.start, e.end);
    const blocker = this.unsent(held);
    if (blocker !== undefined) {
      const why = typeof blocker !== "string" && this.ctx.typing().kindOf(blocker) === "interior" ? "changes without a lock" : typeof blocker !== "string" && this.ctx.typing().kindOf(blocker) === "pointer" ? "is a raw pointer no thread can vouch for" : typeof blocker !== "string" && this.ctx.typing().kindOf(blocker) === "shared" ? COUNTED_UNLOCKED : "borrows from where it was made";
      throw new CompileError("E0303", `a '${this.ctx.typing().show(to)}' may cross to another thread, so it can't hold a '${this.ctx.typing().show(blocker)}', which ${why}`, e.start, e.end);
    }
    // A Dyn of a generic interface made in a generic body is keyed as codegen finds it, lowered.
    if (typeof held === "string" || this.ctx.typing().kindOf(held) !== "param") {
      const lowTo = this.ctx.tables().typing.lower(to);
      const table = this.dynTable(e, held, lowTo as DynType);
      const lowAfter = this.ctx.tables().typing.lower(to);
      const kept: DynTable = { methods: table.methods.slice(), fields: table.fields.slice(), clone: table.clone, setters: table.setters !== undefined ? table.setters.slice() : undefined };
      this.ctx.tables().dynMembers.set(`${this.ctx.typing().keyId(held)} ${this.ctx.typing().keyId(lowAfter)}`, kept);
      this.ctx.dynOf(e, table);
    }
    this.ctx.coercions().set(e, to);
  }

  // A stored callable held in one taking and giving the same, that throws what it throws or
  // more: its calls are passed on through a slot of their own.
  private relaying(this: Mut<this>, from: Type, to: DynType): boolean {
    const d = this.recOf(from);
    const arg10018_1 = d?.kind === "dyn" ? this.ctx.typing().callableOf.get(d.of) : undefined;
    const f = this.recOf(arg10018_1);
    const arg10057_1 = this.ctx.typing().callableOf.get(this.ctx.typing().rec(to).of);
    const g = this.recOf(arg10057_1);
    if (f === undefined || g === undefined || g.throws === undefined) return false;
    const fParams = f.params.slice();
    const gParams = g.params.slice();
    const fReturns = f.returns;
    const gReturns = g.returns;
    const fThrows = f.throws;
    const gThrows = g.throws;
    if (fParams.length !== gParams.length || this.ctx.tables().typing.lower(fReturns) !== this.ctx.tables().typing.lower(gReturns)) return false;
    for (let i: usize = 0; i < fParams.length; i++) if (this.ctx.tables().typing.lower(fParams[i]!) !== this.ctx.tables().typing.lower(gParams[i]!)) return false;
    return fThrows === undefined || this.ctx.tables().typing.fits(fThrows, gThrows);
  }

  // A future stored as a `Promise<T>`: one an async function's call made, giving T, throwing
  // nothing, and owning what it holds, since it may be awaited on any thread.
  /** @throws {CompileError} */
  private boxingFuture(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, message: string) {
    const r = this.recOf(type);
    if (r?.kind === "param") {
      this.ctx.coercions().set(e, to);
      return;
    }
    if (r?.kind !== "future" || type === YIELD_NOW || type === SLEEP || this.ctx.tables().typing.leafOf.has(type as FutureType)) {
      const what = r?.kind === "future" ? "; store the async function's call instead" : "";
      throw new CompileError("E0101", `${message}${what}`, e.start, e.end);
    }
    if (this.ctx.tables().typing.lower(r.gives) !== this.ctx.tables().typing.lower(this.ctx.typing().promiseElement(this.ctx.typing().rec(to).of)!)) throw new CompileError("E0101", message, e.start, e.end);
    if (r.throws !== undefined) throw new CompileError("E0602", `a stored '${this.ctx.typing().show(to)}' can't throw yet, and this one can throw '${this.ctx.typing().show(r.throws)}'; await it where it is made, or catch inside the async function`, e.start, e.end);
    const blocker = this.unsent(type);
    if ((blocker !== undefined)) throw new CompileError("E0303", `a stored '${this.ctx.typing().show(to)}' may be awaited on any thread, so its future can't hold a '${this.ctx.typing().show(blocker)}'`, e.start, e.end);
    // Keyed as written and lowered, as codegen finds a `Promise<T>` made in a generic body.
    for (const at of [to, this.ctx.tables().typing.lower(to)]) this.ctx.tables().dynMembers.set(`${this.ctx.typing().keyId(type)} ${this.ctx.typing().keyId(at)}`, { methods: [], fields: [], clone: undefined });
    this.ctx.coercions().set(e, to);
  }

  // A closure stored as a callable: it fits the function type, owns what it captures, changes
  // none of it, and can run any number of times.
  /** @throws {CompileError} */
  private storing(this: Mut<this>, given: Ref<Expr>, type: Type, to: DynType, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.storingNow(now, type, to, message);
    else this.storingNow(given, type, to, message);
  }
  /** @throws {CompileError} */
  private storingNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, message: string): void {
    const arg10101_1 = this.ctx.typing().rec(to).of;
    const fn = this.ctx.typing().callableOf.get(arg10101_1)!;
    const c = this.recOf(type);
    if (c?.kind !== "closure") {
      // A function-typed parameter is checked when its instance knows the closure.
      if (c?.kind === "function" || c?.kind === "param") return;
      throw new CompileError("E0101", message, e.start, e.end);
    }
    if (!this.ctx.tables().typing.fits(type, fn)) throw new CompileError("E0101", message, e.start, e.end);
    const body = this.ctx.closureBody(type as ClosureType);
    // A call through a stored callable passes every argument, with no default to fall back on.
    const closureBody = this.inst(body).body;
    const tb = this.ctx.tables();
    if (tb.arenas.bodyOf(closureBody).params.some((p) => tb.defaulted.has(p))) throw new CompileError("E0801", "a closure with default parameter values can't be stored as a value yet, since calls through it pass every argument; give the parameters no defaults", e.start, e.end);
    const capture = (name: string) => `'${name}'`;
    const borrowed = c.fields.find((f) => this.isRefType(f.type));
    if ((borrowed !== undefined)) throw new CompileError("E0210", `this closure borrows ${capture(borrowed.name)}, but a stored callable owns what it captures; write the closure where it is stored, so it captures by move, or as 'move (...) => ...'`, e.start, e.end);
    if ((c.once !== undefined)) throw new CompileError("E0210", `this closure moves ${capture(c.once)} out of what it captures, so it can run only once, but a stored callable may run any number of times; clone ${capture(c.once)} inside it instead`, e.start, e.end);
    const changedIds = this.inst(body).changed;
    let firstChanged: LocalId | undefined = undefined;
    if (changedIds !== undefined) for (const l of changedIds) if (firstChanged === undefined) firstChanged = l;
    const changed = this.ctx.view().arenas.localOf(firstChanged);
    if (changed !== undefined) throw new CompileError("E0210", `this closure changes ${capture(changed.name)}, which it captures, but a stored callable can't change what it captures; keep that state in an 'Atomic' or a 'Lock'`, e.start, e.end);
    // Each call of an async callable runs on its own copy of what it captures, which would split
    // an Atomic's or a Lock's state in two.
    const asyncBody = this.inst(body).body;
    const now = this.ctx.tables();
    const held = now.arenas.bodyOf(asyncBody).async === true ? c.fields.find((f) => holdsPinned(now.typing, f.type)) : undefined;
    if ((held !== undefined)) throw new CompileError("E0303", `this async function captures ${capture(held.name)}, which holds an Atomic, a Lock, a Semaphore or a JoinHandle; each call works on its own copy of what it captures, which would split that state, so capture a shared value holding it instead, like 'shared({ count: new Atomic(0) })'`, e.start, e.end);
  }

  // What a Dyn of this type runs for each interface member. A method may not need more of its
  // object than the interface declares, since a call through a Dyn only knows the interface,
  // and one taking an interface or function has a version per argument type, so no one slot.
  /** @throws {CompileError} */
  private dynTable(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType): DynTable {
    const r = this.recOf(type);
    const classId = r?.kind === "class" ? this.ctx.classOf(type as ClassType) : undefined;
    const fixed = this.ctx.typing().holdsPart(type, (u) => {
      const p = this.recOf(u);
      return (p?.kind === "interior" && p.which !== "Cell") || (p?.kind === "block" && (p.which === "Semaphore" || p.which === "Permit")) || p?.kind === "handle" || p?.kind === "dyn";
    });
    // A boxed async generator's one slot is its `next()`, whose future borrows the generator in
    // the Dyn's block and is boxed in turn. A generator runs once, so it is never copied.
    if (r?.kind === "generator") {
      const next = this.ctx.tables().typing.leafFuture("next", type as GeneratorType);
      const result = this.ctx.tables().typing.nextResult(r.yields);
      const lent = this.ctx.tables().typing.lentPromise(result);
      const arg10148_1 = `${this.ctx.typing().keyId(next)} ${this.ctx.typing().keyId(lent)}`;
      const tables = this.ctx.tables();
      tables.dynMembers.set(arg10148_1, { methods: [], fields: [], clone: undefined });
      return { methods: [undefined], fields: [], clone: undefined };
    }
    if (r?.kind === "closure") {
      const body = this.ctx.closureBody(type as ClosureType);
      const arg10180_1 = this.ctx.typing().rec(this.ctx.typing().rec(to).of).methods[0]!.returns;
      this.futureTable(body, arg10180_1, false, e);
      return { methods: [body], fields: [], clone: fixed ? undefined : "copy" };
    }
    const wanted = this.ctx.typing().rec(this.ctx.typing().rec(to).of).methods.slice();
    let methods: (InstanceId | undefined)[] = [];
    for (const m of wanted) methods.push(this.dynSlot(e, type, to, classId, m));
    const read = this.ctx.typing().rec(this.ctx.typing().rec(to).of).fields.slice();
    let fields: (InstanceId | undefined)[] = [];
    let setters: (InstanceId | undefined)[] = [];
    for (const f of read) {
      if (typeof type !== "string" && this.ctx.typing().field(type, f.name) !== undefined) {
        fields.push(undefined);
        setters.push(undefined);
        continue;
      }
      const arenas = this.ctx.tables().arenas;
      const getter = classId !== undefined ? inheritedId(arenas, arenas.classOf(classId), "getters", f.name) : undefined;
      fields.push(getter !== undefined ? this.ctx.instanceOf(getter, undefined) : undefined);
      const now = this.ctx.tables().arenas;
      const setter = classId !== undefined && f.readonly !== true ? inheritedId(now, now.classOf(classId), "setters", f.name) : undefined;
      setters.push(setter !== undefined ? this.ctx.instanceOf(setter, undefined) : undefined);
    }
    const own = classId !== undefined ? this.ctx.view().arenas.classOf(classId).methods.get("clone") : undefined;
    return { methods, fields, clone: own !== undefined ? this.ctx.instanceOf(own, undefined) : fixed ? undefined : "copy", setters };
  }

  // The instance a Dyn's slot for an interface method runs, or nothing: an optional method the
  // type leaves out has an empty slot, and a generic method has no one function for the table,
  // so calls of it through a Dyn are refused.
  /** @throws {CompileError} */
  private dynSlot(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, classId: ClassId | undefined, m: Ref<Method>): InstanceId | undefined {
    const tb = this.ctx.tables();
    const found = classId !== undefined ? inheritedId(tb.arenas, tb.arenas.classOf(classId), "methods", m.name) : undefined;
    if (found === undefined) return undefined;
    if (m.generic !== undefined) return undefined;
    const body = this.ctx.view().arenas.bodyOf(found);
    if (body.typeParams !== undefined && body.typeParams.some((p) => !isLifetime(p))) throw new CompileError("E0211", `'${this.ctx.typing().show(type)}' can't be a '${this.ctx.typing().show(to)}': its method '${m.name}' is generic, a family of methods made one per call, and a Dyn's table holds one function per method`, e.start, e.end);
    let comptime = false;
    for (const p of body.params) if (p.comptime) comptime = true;
    if (comptime) throw new CompileError("E1102", `'${this.ctx.typing().show(type)}' can't be a '${this.ctx.typing().show(to)}': its method '${m.name}' takes a comptime parameter, so it has a version per value and no one method a Dyn could call`, e.start, e.end);
    // A Rust method's error comes back through its shim at the call, which a Dyn's slot has no
    // place for yet.
    if (body.rust !== undefined && body.throws !== undefined) throw new CompileError("E1004", `'${this.ctx.typing().show(type)}' can't be a '${this.ctx.typing().show(to)}' yet: its Rust method '${m.name}' throws, which a Dyn can't call through yet; call it on the value itself`, e.start, e.end);
    const owned = body.self?.owned === true;
    const mutable = body.self?.mutable === true;
    if (owned && m.owned !== true) throw this.dynRefused(e, type, to, m.name, "takes its object over", "this: Own<this>");
    if (mutable && !owned && m.mutable !== true && m.owned !== true) throw this.dynRefused(e, type, to, m.name, "changes its object", "this: Mut<this>");
    let scope = new Map<string, Type>();
    if (body.scope !== undefined) for (const [k, v] of body.scope) scope.set(k, v);
    // An object-typed parameter takes exactly its own type through a Dyn; an interface or a
    // function has a version per argument type, and no one to call.
    const implicit = this.ctx.implicitOf(found);
    for (const b of implicit.values()) if (this.ctx.typing().kindOf(b) !== "object") throw new CompileError("E0211", `'${this.ctx.typing().show(type)}' can't be a '${this.ctx.typing().show(to)}': its method '${m.name}' takes an interface or a function, so it has a version per argument type and no one to call through a Dyn`, e.start, e.end);
    for (const [i, b] of implicit) scope.set(`#${i}`, b);
    const instance = this.ctx.instanceOf(found, scope);
    this.futureTable(instance, m.returns, true, e);
    return instance;
  }
  private dynRefused(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, name: string, does: string, declare: string): CompileError {
    return new CompileError("E0702", `'${this.ctx.typing().show(type)}' can't be a '${this.ctx.typing().show(to)}': its method '${name}' ${does}, which '${this.ctx.typing().rec(this.ctx.typing().rec(to).of).name}' doesn't declare; declare '${declare}' on it in the interface`, e.start, e.end);
  }

  // `new C(...)`: a class's constructor run on a new object, or one of the built-in types.
  /** @throws {CompileError} */
  private newValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>): Type {
    const spread = this.spreadTuples(e);
    if (spread !== undefined) return this.typeOf(spread);
    return this.newList(e);
  }
  /** @throws {CompileError} */
  private newList(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>): Type {
    if (e.args !== undefined) return this.newListOf(e, e.args);
    const none: Expr[] = [];
    return this.newListOf(e, none);
  }
  /** @throws {CompileError} */
  private newListOf(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Type {
    if (e.callee.kind === "ident" && INTERIORS.has(e.callee.name) && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      return this.interiorNew(e, interiorNamed(e.callee.name)!, list);
    }
    if (e.callee.kind === "ident" && (e.callee.name === "Rc" || e.callee.name === "Weak") && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      return this.countedNew(e, e.callee.name === "Rc" ? "Rc" : "Weak", list);
    }
    if (e.callee.kind === "ident" && (e.callee.name === "Semaphore" || e.callee.name === "Channel") && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      return this.blockNew(e, e.callee.name === "Channel" ? "Channel" : "Semaphore", list);
    }
    if (e.callee.kind === "ident" && (e.callee.name === "Map" || e.callee.name === "Set") && (this.ctx.lookup(e.callee.name, undefined) === undefined)) return this.mapNew(e, e.callee.name === "Set", list);
    if (e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) && this.ctx.view().jsClasses.has(e.callee.name)) return this.jsNew(e, this.ctx.view().jsClasses.get(e.callee.name)!);
    if (e.callee.kind === "ident" && e.callee.name === "Promise" && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      const made = this.promiseNew(e, list);
    return this.typeOf(made);
    }
    if (e.callee.kind === "ident" && e.callee.name === "RegExp" && (this.ctx.lookup("RegExp", undefined) === undefined) && !this.ctx.classes().has("RegExp")) return this.regexNew(e, list);
    if (e.callee.kind === "ident" && e.callee.name === "AbortController" && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      if (list.length > 0 || e.typeArgs.length > 0) throw new CompileError("E0504", "'AbortController' takes no arguments", e.start, e.end);
      return this.ctx.tables().typing.blockType("AbortController");
    }
    if (e.callee.kind === "ident" && isTypedName(e.callee.name) && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) return this.typedNew(e, typedNamed(e.callee.name)!, list);
    const namedId = e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? this.ctx.classes().get(e.callee.name) : undefined;
    const named = this.ctx.view().arenas.classOf(namedId);
    const abstract = named !== undefined && named.node.abstract === true;
    const namedType = named !== undefined ? named.type : undefined;
    const ctorId = named !== undefined ? named.constructor : undefined;
    if (abstract) throw new CompileError("E0701", `cannot create an instance of the abstract class '${this.ctx.typing().rec(namedType!).name}'`, e.start, e.end);
    let written: Param[] | undefined = undefined;
    if (ctorId !== undefined) {
      let copied: Param[] = [];
      for (const p of this.ctx.view().arenas.bodyOf(ctorId).params) copied.push(cloneParam(p));
      written = copied;
    } else if (e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined)) written = this.ctx.templateParams(e.callee.name);
    if (written !== undefined && written.length > 0 && written[written.length - 1]!.rest === true && e.args !== undefined) {
      const packed = this.packRest(e, e.args, written);
      if (packed !== undefined && packed.kind === "new" && packed.args !== undefined) return this.newChecked(e, packed.args);
      return this.newChecked(e, e.args);
    }
    this.refuseSpread(list);
    return this.newChecked(e, list);
  }
  /** @throws {CompileError} */
  private newChecked(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Type {
    const namedId = e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? this.ctx.classes().get(e.callee.name) : undefined;
    if ((namedId !== undefined)) {
      const ctor = this.ctx.view().arenas.classOf(namedId).constructor;
      this.expectFrom(ctor, list);
    }
    // A generic class's written type arguments type the arrows given for parameters they name,
    // as in `new Box<(n: i64) => i64>((n) => n * 2)`.
    const earlyId = (namedId === undefined) && e.typeArgs.length > 0 && e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? this.ctx.construct(e.callee.name, e.typeArgs, [], e) : undefined;
    if (earlyId !== undefined) this.expectEarly(earlyId, list);
    // JavaScript's `new Array(n)` holds n holes, which Fish has no way to make.
    if (e.callee.kind === "ident" && e.callee.name === "Array" && (this.ctx.lookup("Array", undefined) === undefined) && !this.ctx.classes().has("Array")) {
      const one = list.length === 1 ? this.value(list[0]!) : undefined;
      throw new CompileError("E0104", list.length === 0 ? "'new Array()' is an empty array; write '[]', with its type where it can't be inferred, as in 'const xs: string[] = []'"
        : one !== undefined && isInteger(one) ? "'new Array(n)' would hold n empty slots, which Fish has no way to make; fill it, as in 'new Array(n).fill(0)', or use 'Array.from({ length: n }, (_, i) => ...)'"
        : list.length === 1 ? "'new Array(x)' of one value that isn't a length makes '[x]'; write 'Array.of(x)' or '[x]'"
        : "'new Array(a, b)' makes an array of its arguments; write 'Array.of(a, b)' or '[a, b]'", e.start, e.end);
    }
    let argTypes: Type[] = [];
    for (const a of list) argTypes.push(this.value(a));
    const namedInfo = this.ctx.view().arenas.classOf(namedId);
    const stdDate = namedInfo !== undefined && this.ctx.typing().rec(namedInfo.type).name === "Date" && namedInfo.node.start >= STD_BASE;
    if (stdDate) this.dateNew(e, list, argTypes.slice());
    const constructed = e.callee.kind === "ident" ? this.ctx.construct(e.callee.name, e.typeArgs, argTypes.slice(), e) : undefined;
    const c = this.ctx.view().arenas.classOf(constructed);
    if (c === undefined) throw new CompileError("E0503", `only a class can be constructed with 'new'${e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? didYouMean(e.callee.name, this.ctx.classNames(e.callee.start)) : ""}`, e.callee.start, e.callee.end);
    const made = c.type;
    const madeBody = c.constructor;
    const rust = rustClassOf(this.ctx.tables().typing, made);
    const native = this.ctx.view().arenas.bodyOf(madeBody).rust !== undefined;
    if (rust !== undefined && !native) throw new CompileError("E1004", `the Rust type '${rust.name}' declares no constructor; declare one, as in 'constructor(x: i64);', or make it with a static function`, e.start, e.end);
    this.ctx.constructs(madeBody, list, argTypes.slice());
    const noTypeArgs: TypeNode[] = [];
    const constructor = this.ctx.instantiate(madeBody, noTypeArgs, list, argTypes.slice(), e);
    this.args(list, argTypes, constructor, e);
    this.ctx.calls().set(e, constructor);
    const error = this.ctx.errorOf(constructor);
    if (error !== undefined) this.ctx.raise(e, error, `'new ${this.ctx.typing().rec(made).name}'`);
    // An instance holding references borrows from what it was built from.
    if (this.ctx.typing().holdsRef(made)) {
      let lent: Expr[] = [];
      for (const a of list) if (this.lends(a)) lent.push(cloneExpr(a));
      this.borrowsAt(e, lent);
    }
    return made;
  }

  // A generic class's written type arguments type the arrows given for parameters they name.
  /** @throws {CompileError} */
  private expectEarly(this: Mut<this>, classId: ClassId, list: Ref<Expr[]>): void {
    const ctorId = this.ctx.view().arenas.classOf(classId).constructor;
    const ctor = this.ctx.view().arenas.bodyOf(ctorId);
    let wanted: [usize, Type][] = [];
    for (let i: usize = 0; i < ctor.params.length; i++) {
      const name = refParamName(ctor.params[i]!);
      const held = name === undefined ? undefined : ctor.scope !== undefined ? ctor.scope.get(name) : this.ctx.view().arenas.classOf(classId).scope.get(name);
      if (i < list.length && list[i]!.kind === "arrow" && held !== undefined) wanted.push([i, held]);
    }
    for (const [i, held] of wanted) this.expect(list[i]!, held);
  }

  // A slot giving a `Promise<T>` boxes the future its method or closure makes: borrowing the
  // Dyn's value for a method, owning its captures for a closure. Its vtable is made here.
  /** @throws {CompileError} */
  private futureTable(this: Mut<this>, target: InstanceId, returns: Type, lent: boolean, at: Ref<Expr>): void {
    const gives = this.ctx.typing().promiseElement(returns);
    if (gives === undefined) return;
    const future = this.inst(target).future;
    const given = future !== undefined ? future : this.ctx.returnOf(target, at);
    const made = this.ctx.tables().typing.lower(given);
    const fr = this.recOf(made);
    if (fr?.kind !== "future") throw unsupported("Dyn methods giving a Promise that isn't an async function's future", at);
    if (fr.throws !== undefined) {
      const targetBody = this.inst(target).body;
      const named = this.ctx.view().arenas.bodyOf(targetBody).name;
      throw new CompileError("E0602", `'${named}' can throw '${this.ctx.typing().show(fr.throws)}', and a Promise given through a Dyn or a stored function can't throw yet`, at.start, at.end);
    }
    const boxed = lent ? this.ctx.tables().typing.lentPromise(gives) : this.ctx.tables().typing.stored(returns);
    const arg10341_1 = `${this.ctx.typing().keyId(made)} ${this.ctx.typing().keyId(boxed)}`;
    const tables = this.ctx.tables();
    tables.dynMembers.set(arg10341_1, { methods: [], fields: [], clone: undefined });
  }

  // A method call through a Dyn: the interface's method, run through its slot.
  /** @throws {CompileError} */
  private dynCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: DynType): { type: Type; what: string } {
    if (this.ctx.typing().callableOf.has(this.ctx.typing().rec(t).of)) throw new CompileError("E0503", `a stored function is called directly, as '${this.placeText(callee.object)}(...)'`, callee.start, callee.end);
    const index = this.ctx.typing().rec(this.ctx.typing().rec(t).of).methods.findIndex((m) => m.name === callee.name);
    if (index < 0) {
      const hint = this.ctx.typing().rec(this.ctx.typing().rec(t).of).fields.some((f) => f.name === callee.name) ? "; it is a field, read without calling" : didYouMean(callee.name, this.memberNames(t));
      throw new CompileError("E0502", `property '${shownName(callee.name)}' does not exist on type '${this.ctx.typing().show(t)}'${hint}`, callee.start, callee.end);
    }
    const m: Method = { ...this.ctx.typing().rec(this.ctx.typing().rec(t).of).methods[index as usize]! };
    if (this.linked(callee)) throw unsupported("optional chains calling methods through a Dyn", callee);
    this.omittableCall(e, callee, m, this.ctx.typing().rec(this.ctx.typing().rec(t).of).name);
    if (m.generic !== undefined) throw new CompileError("E0211", `'${m.name}' is generic, a family of methods made one per call, and a Dyn's table holds one function per method, so it can't be called through a Dyn; take a type parameter bounded by '${this.ctx.typing().rec(this.ctx.typing().rec(t).of).name}' instead`, callee.start, callee.end);
    const async = this.ctx.typing().promiseElement(m.returns);
    if (async !== undefined && m.owned === true) throw unsupported("async methods taking their object over through a Dyn", callee);
    const mr = this.recOf(m.returns);
    if (mr?.kind === "interface" && async === undefined) {
      throw new CompileError("E0115", `'${m.name}' returns the interface type '${mr.name}', which each type implementing '${this.ctx.typing().rec(this.ctx.typing().rec(t).of).name}' gives its own way, so a Dyn can't call it; have it return 'Dyn<${mr.name}>'`, callee.start, callee.end);
    }
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${m.name}' takes no type arguments`, e.start, e.end);
    if (e.args.length !== m.params.length) throw new CompileError("E0501", `expected ${m.params.length} argument${m.params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    // A reference it gives borrows the Dyn, unless the call frees the Dyn's block.
    if (this.ctx.typing().holdsRef(m.returns)) {
      if (m.owned === true) throw new CompileError("E0209", `'${m.name}' takes its object over and frees it, so the reference it gives would point at nothing`, callee.start, callee.end);
      this.borrowsAt(e, [cloneExpr(callee.object)]);
    }
    // A boxed async generator's `next()` runs it on, changing it.
    const mutable = m.mutable === true || this.ctx.typing().generatorElement(this.ctx.typing().rec(t).of, true) !== undefined;
    if (m.owned === true) this.takesOver(callee.object, m.name);
    else if (mutable) this.mutates(callee.object, m.name);
    for (let i: usize = 0; i < e.args.length; i++) {
      const want = m.params[i]!;
      this.expect(e.args[i]!, want);
      const given = this.value(e.args[i]!);
      this.coerceAs(e.args[i]!, given, want, "argument of type ", " is not assignable to parameter of type ", "");
    }
    const tables = this.ctx.tables();
    tables.dynCalls.setId(e.id, { index: index as usize, mutable, owned: m.owned === true });
    // An async method's future, boxed, borrows the Dyn until it is done.
    if (async !== undefined) {
      let lent: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) if (this.lends(a)) lent.push(cloneExpr(a));
      this.borrowsAt(e, lent);
      return { type: this.ctx.tables().typing.lentPromise(async), what: `'${m.name}'` };
    }
    if (m.throws !== undefined) this.ctx.raise(e, m.throws, `'${m.name}'`);
    return { type: m.returns, what: `'${m.name}'` };
  }

  // A call of a stored callable: whatever expression gives it, run through its one slot.
  // A call of a field holding an optional function: `o.f?.(x)`, or `o.f(x)` once a check found
  // it there.
  /** @throws {CompileError} */
  private optionalFieldCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>): { type: Type; what: string } {
    const read = this.value(callee);
    if (this.isCallable(read)) return this.callableCall(e, callee, read as DynType);
    const inner = this.optionalCallable(read);
    if (e.optional && inner !== undefined) return this.optionalCallableCall(e, callee, read as UnionType, inner);
    const name = callee.kind === "member" ? callee.name : "this function";
    throw new CompileError("E0108", `'${name}' may be missing, since its type is optional; call it as '${callee.kind === "member" ? this.placeText(callee) : name}?.()', or check it first`, e.start, e.end);
  }

  // The stored callable an Option holds, when it holds one and nothing else.
  private optionalCallable(this: Mut<this>, t: Type): DynType | undefined {
    const r = this.recOf(t);
    if (r === undefined || r.kind !== "union" || r.members.length !== 2 || !r.members.includes("null")) return undefined;
    const held = r.members.find((m) => m !== "null")!;
    return this.isCallable(held) ? (held as DynType) : undefined;
  }

  // `f?.(x)`: the call when the Option holds a callable, nothing when it is empty.
  /** @throws {CompileError} */
  private optionalCallableCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, read: UnionType, held: DynType): { type: Type; what: string } {
    if (e.callee.kind === "member" && this.linked(e.callee)) throw unsupported("optional calls in an optional chain", e);
    const fn = this.ctx.typing().callableOf.get(this.ctx.typing().rec(held).of)!;
    if (this.ctx.typing().promiseElement(this.ctx.typing().rec(fn).returns) !== undefined) throw unsupported("optional calls of functions giving a Promise", e);
    this.ctx.tables().optionalCallables.setId(e.id, read);
    return this.callableCall(e, callee, held);
  }

  /** @throws {CompileError} */
  private callableCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, t: DynType): { type: Type; what: string } {
    const arg10396_1 = this.ctx.typing().rec(t).of;
    const fn = this.ctx.typing().callableOf.get(arg10396_1)!;
    // A field holding it is read as any field is.
    if (!this.ctx.held().types.has(callee)) this.value(callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "a stored function takes no type arguments", e.start, e.end);
    if (e.args.length !== this.ctx.typing().rec(fn).params.length) throw new CompileError("E0501", `expected ${this.ctx.typing().rec(fn).params.length} argument${this.ctx.typing().rec(fn).params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const want = this.ctx.typing().rec(fn).params[i]!;
      this.expect(e.args[i]!, want);
      const given = this.value(e.args[i]!);
      this.coerceAs(e.args[i]!, given, want, "argument of type ", " is not assignable to parameter of type ", "");
    }
    if (this.ctx.typing().holdsRef(this.ctx.typing().rec(fn).returns)) this.borrowsAt(e, [cloneExpr(callee)]);
    const tables = this.ctx.tables();
    tables.dynCalls.setId(e.id, { index: 0, mutable: false, owned: false, callable: cloneExpr(callee) });
    const thrown = this.ctx.typing().rec(fn).throws;
    if (thrown !== undefined) this.ctx.raise(e, thrown, callee.kind === "ident" || callee.kind === "member" ? `'${callee.name}'` : "this function");
    // One returning a Promise gives its future boxed, owning what it holds.
    return { type: this.ctx.tables().typing.stored(this.ctx.typing().rec(fn).returns), what: "this function" };
  }

  // A field read through a Dyn, through its slot: a copy of the value.
  /** @throws {CompileError} */
  private dynField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: DynType): Type {
    if (this.linked(e)) throw unsupported("optional chains through a Dyn", e);
    const f = this.ctx.typing().rec(this.ctx.typing().rec(t).of).fields.find((x) => x.name === e.name);
    if ((f === undefined)) {
      const hint = this.ctx.typing().rec(this.ctx.typing().rec(t).of).methods.some((m) => m.name === e.name) ? "; it is a method, so call it" : didYouMean(e.name, this.memberNames(t));
      throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.ctx.typing().show(t)}'${hint}`, e.start, e.end);
    }
    // A copy of an Atomic, a Lock or a Dyn would change apart from the original.
    if (this.ctx.typing().interiorMutable(f.type) || this.ctx.typing().holdsHandle(f.type)) throw new CompileError("E0211", `'${e.name}' can't be read through a Dyn, which gives a copy of it, and a copy of a '${this.ctx.typing().show(f.type)}' would change apart from the one the Dyn holds; read it through a method`, e.start, e.end);
    this.ctx.tables().computed.addId(e.id);
    return f.type;
  }

  // Whether a place is inside the value a callback is passed: its parameter, or a field of it.
  private isParamPath(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" || e.kind === "index") return this.isParamPath(e.object);
    return e.kind === "ident" && this.localOfId(e.id)?.param === true;
  }

  // Whether `this` may change here. A closure changing it changes it where it was made.
  /** @throws {CompileError} */
  changesThis(this: Mut<this>, path: string, action: string, target: Ref<Expr>): void {
    this.ctx.changesPath("this", path, action, target);
    if (this.ctx.st.closing) {
      this.ctx.changesCapture(undefined, path, action, target, false);
      return;
    }
    if (this.ctx.st.self?.mutable === true) return;
    throw withFixes(new CompileError("E0206", `cannot ${action} 'this${shownPath(path)}' because 'this' is read-only here; declare 'this: Mut<this>'`, target.start, target.end), this.thisMutFix());
  }

  // Machine-applicable edit turning a `Ref<T>` parameter of the current body into `Mut<T>`.
  private paramRefToMutFix(this: Mut<this>, id: LocalId): Fix[] {
    const local = this.lc(id);
    if (!local.param) return [];
    const arenas = this.ctx.view().arenas;
    const body = bodyOf(arenas, arenas.instanceOf(this.ctx.checking()));
    if (body.start >= STD_BASE || body.foreign === true || body.rust !== undefined) return [];
    for (const p of body.params) {
      if (p.pattern.kind === "ident" && p.pattern.name === local.name && p.type !== undefined && p.type.kind === "ref" && p.type.name === "Ref") {
        return [{ kind: "mut", message: `change parameter '${local.name}' from 'Ref' to 'Mut'`, edits: [{ start: p.type.start, end: p.type.start + 3, text: "Mut" }] }];
      }
    }
    return [];
  }

  // Machine-applicable edit changing a single-declarator `const` local to `let`.
  private constToLetFix(this: Mut<this>, id: LocalId): Fix[] {
    const at = this.lc(id).constAt;
    if (at === undefined || at >= STD_BASE) return [];
    return [{ kind: "mut", message: `change 'const' to 'let' on '${this.lc(id).name}'`, edits: [{ start: at, end: at + 5, text: "let" }] }];
  }

  // Machine-applicable edit adding `this: Mut<this>` (or upgrading `this: Ref<this>`) on the current method.
  private thisMutFix(this: Mut<this>): Fix[] {
    const arenas = this.ctx.view().arenas;
    const body = bodyOf(arenas, arenas.instanceOf(this.ctx.checking()));
    if (body.self === undefined || body.self.constructor || body.accessor === true || body.signature === true || body.start >= STD_BASE || body.foreign === true) return [];
    if (body.self.explicit === true) {
      if (body.self.refAt !== undefined && body.self.refAt < STD_BASE) {
        return [{ kind: "mut", message: "change 'this: Ref<this>' to 'this: Mut<this>'", edits: [{ start: body.self.refAt, end: body.self.refAt + 3, text: "Mut" }] }];
      }
      return [];
    }
    let fileSrc = "";
    let fileBase: usize = 0;
    let found = false;
    const fileCount = this.ctx.view().files.length;
    for (let fi: usize = 0; fi < fileCount; fi++) {
      const fBase = this.ctx.view().files[fi]!.base;
      const fLen = this.ctx.view().files[fi]!.src.length;
      if (body.start >= fBase && body.start < fBase + fLen) {
        fileSrc = this.ctx.view().files[fi]!.src;
        fileBase = fBase;
        found = true;
        break;
      }
    }
    if (!found) return [];
    const relStart = body.start - fileBase;
    const relEnd = body.end > fileBase && body.end - fileBase <= fileSrc.length ? body.end - fileBase : fileSrc.length;
    let depth: i64 = 0;
    let i = relStart;
    while (i < relEnd) {
      const ch = fileSrc.charAt(i as i64);
      if (ch === "/" && i + 1 < relEnd && fileSrc.charAt((i + 1) as i64) === "/") {
        while (i < relEnd && fileSrc.charAt(i as i64) !== "\n") i++;
        continue;
      }
      if (ch === "/" && i + 1 < relEnd && fileSrc.charAt((i + 1) as i64) === "*") {
        i += 2;
        while (i + 1 < relEnd && !(fileSrc.charAt(i as i64) === "*" && fileSrc.charAt((i + 1) as i64) === "/")) i++;
        i += 2;
        continue;
      }
      if (ch === "\"" || ch === "'" || ch === "`") {
        const quote = ch;
        i++;
        while (i < relEnd) {
          const qc = fileSrc.charAt(i as i64);
          if (qc === "\\") {
            i += 2;
            continue;
          }
          i++;
          if (qc === quote) break;
        }
        continue;
      }
      if (ch === "=" && i + 1 < relEnd && fileSrc.charAt((i + 1) as i64) === ">") {
        i += 2;
        continue;
      }
      if (ch === "<") depth++;
      else if (ch === ">" && depth > 0) depth--;
      else if (ch === "(" && depth === 0) {
        const at = fileBase + i + 1;
        const text = body.params.length > 0 ? "this: Mut<this>, " : "this: Mut<this>";
        return [{ kind: "mut", message: "declare 'this: Mut<this>' on method", edits: [{ start: at, end: at, text }] }];
      }
      i++;
    }
    return [];
  }

  // Machine-applicable `.clone()` fallback for moving out of a reference.
  private cloneExprFix(this: Ref<this>, e: Ref<Expr>, type: Type): Fix[] {
    if (e.start >= STD_BASE) return [];
    const nonCloneable = this.ctx.typing().holdsHandle(type, true) || this.ctx.typing().holdsPart(type, (u) => {
      const r = this.recOf(u);
      return (r?.kind === "block" && (r.which === "Semaphore" || r.which === "Permit")) || r?.kind === "future" || r?.kind === "generator";
    }, true);
    if (nonCloneable) return [];
    const parens =
      e.kind === "binary" ||
      e.kind === "conditional" ||
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "unary" ||
      e.kind === "assign" ||
      e.kind === "pipe" ||
      e.kind === "assertion" ||
      e.kind === "unsafe" ||
      e.kind === "comptime" ||
      e.kind === "yield" ||
      e.kind === "sequence" ||
      e.kind === "arrow" ||
      e.kind === "function" ||
      (e.kind === "new" && e.args === undefined);
    const edits = parens
      ? [{ start: e.start, end: e.start, text: "(" }, { start: e.end, end: e.end, text: ").clone()" }]
      : [{ start: e.end, end: e.end, text: ".clone()" }];
    return [{ kind: "clone", message: "clone value out of reference", edits }];
  }

  // Whether a variable may change here, at `path` inside it, possibly through a mutable
  // reference. A closure changing what it captures changes the variable where it was made.
  /** @throws {CompileError} */
  changesLocal(this: Mut<this>, id: LocalId, path: string, action: string, target: Ref<Expr>, throughMut: boolean): void {
    // A `using` binding changes through its fields and methods, and never holds another value.
    if (path === "" && action === "assign to" && this.lc(id).using === true) {
      throw new CompileError("E0215", `cannot assign to '${this.lc(id).name}': it is declared with 'using', which keeps its value until its scope ends; declare another 'using' for another value`, target.start, target.end);
    }
    this.ctx.changesPath(id, path, action, target);
    if (this.ctx.captured(id)) {
      this.ctx.changesCapture(id, path, action, target, throughMut);
      return;
    }
    if (throughMut) return;
    const local = { name: this.lc(id).name, param: this.lc(id).param, mutable: this.lc(id).mutable };
    // A shared reference never changes what it points to; a mutable one may, whatever holds
    // it, and a method may change through it.
    const declaredType = this.lc(id).type;
    const lr = this.recOf(declaredType);
    if ((path !== "" || action !== "assign to") && lr?.kind === "ref") {
      if (lr.mutable) return;
      throw withFixes(new CompileError("E0206", `cannot ${action} '${local.name}${shownPath(path)}' because '${local.name}' is a shared reference ('Ref'), which only reads`, target.start, target.end), this.paramRefToMutFix(id));
    }
    if (local.param && local.mutable) this.ctx.st.changedParams.add(id);
    if (local.param && !local.mutable) {
      if (lr?.kind === "ref") throw new CompileError("E0206", `cannot point the reference parameter '${local.name}' elsewhere; it borrows what the caller passed, so declare a 'let' for another reference`, target.start, target.end);
      // A group closure's group, which its tasks' errors go to.
      if (lr?.kind === "block" && lr.which === "TaskGroup") throw new CompileError("E0207", `cannot ${action} '${local.name}': a task group's closure keeps the group it was called with; declare a 'let' for another group`, target.start, target.end);
      const what = action === "assign to" ? "assigning to" : action === "mutably borrow" ? "mutably borrowing" : "calling a mutating method on";
      throw new CompileError("E0801", `${what} a parameter holding a reference is not supported yet; copy it into a 'let'`, target.start, target.end);
    }
    if (!local.mutable) {
      const what = path !== "" ? `'${local.name}${shownPath(path)}' because '${local.name}'` : `'${local.name}' because it`;
      throw withFixes(new CompileError("E0207", `cannot ${action} ${what} is a constant`, target.start, target.end), this.constToLetFix(id));
    }
  }

  // The literal type of `t.length` on a tuple whose count is known, if `e` is one.
  private tupleLength(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member" || e.name !== "length" || e.optional) return undefined;
    const t = this.ctx.held().types.get(e.object);
    const held = t !== undefined && this.isRefType(t) ? this.ctx.typing().rec(t).to : t;
    return held !== undefined && this.ctx.typing().isTuple(held) ? this.ctx.tables().typing.tupleLength(held as ObjectType) : undefined;
  }

  // A readonly field can't change once constructed, nor can anything inside it. Only its own
  // class's constructor may assign it, through `this`.
  /** @throws {CompileError} */
  private readonly(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, target: Ref<Expr>, action: string): void {
    const found = this.ctx.held().types.get(e.object);
    const object = typeof found !== "string" && this.kindOf(found) === "ref" ? this.ctx.typing().rec(found as RefType).to : found;
    if (object !== undefined && stringLike(this.ctx.tables().typing, object)) throw new CompileError("E0802", `a string's '${e.name}' can't be changed; strings can't be changed, so build a new one instead`, target.start, target.end);
    // Through a mutable reference, the value written is someone else's: in an instance, its
    // field is as read-only as the field of the type it really is. A copy is the body's own.
    const own = object !== undefined && typeof object !== "string" ? this.ctx.typing().field(object, e.name) : undefined;
    const locked = own?.readonly === true || (this.throughMutable(e.object) && this.concreteField(e)?.readonly === true);
    if (typeof object === "string" || object === undefined || !locked) return;
    if (e.id === idOfExpr(target) && e.object.kind === "this" && this.ctx.st.self?.constructor === true && this.selfDeclares(e.name)) return;
    if (this.ctx.typing().isTuple(object)) throw new CompileError("E0208", `cannot ${action} '${this.placeText(target)}' because '${this.placeText(e.object)}' is a '${this.ctx.typing().show(object)}', whose elements are read-only`, target.start, target.end);
    const what = e.id === idOfExpr(target) ? `'${e.name}' because it is` : `'${this.placeText(target)}' because '${e.name}' is`;
    throw new CompileError("E0208", `cannot ${action} ${what} a read-only property`, target.start, target.end);
  }

  // Whether a place is reached through a mutable reference anywhere along its path; `this`
  // is one, to the object the method was called on.
  private throughMutable(this: Mut<this>, x: Ref<Expr>): boolean {
    const t = this.ctx.held().types.get(x);
    if (typeof t !== "string" && this.kindOf(t) === "ref" && this.ctx.typing().rec(t as RefType).mutable) return true;
    if (x.kind !== "member") return x.kind === "this" || x.kind === "super";
    return this.throughMutable(x.object);
  }

  // A field as the concrete types along its path declare it, type parameters taken as what
  // they stand for in this instance.
  private concreteField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): Field | undefined {
    const holder = this.concreteType(e.object);
    return (holder !== undefined) && typeof holder !== "string" ? this.ctx.typing().field(holder, e.name) : undefined;
  }

  private concreteType(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member") return this.loweredThrough(this.ctx.held().types.get(e));
    const holder = this.concreteType(e.object);
    return holder !== undefined && typeof holder !== "string" ? this.loweredThrough(this.ctx.typing().field(holder, e.name)?.type) : undefined;
  }
  // A type lowered, through a reference to it.
  private loweredThrough(this: Mut<this>, t: Type | undefined): Type | undefined {
    const low = t !== undefined ? this.ctx.tables().typing.lower(t) : undefined;
    return typeof low !== "string" && this.kindOf(low) === "ref" ? this.ctx.tables().typing.lower(this.ctx.typing().rec(low as RefType).to) : low;
  }

  // How a place reads in a message, like `p.inner.x`.
  private placeText(this: Mut<this>, e: Ref<Expr>): string {
    if (e.kind === "index" && e.index.kind === "int" && this.ctx.view().restStarts.has(e.object) && e.object.kind === "member") return `${this.placeText(e.object.object)}${restSuffix(this.ctx.tables().restStarts, e)}`;
    if (e.kind === "member" && this.ctx.view().restStarts.has(e)) return `${this.placeText(e.object)}${restSuffix(this.ctx.tables().restStarts, e)}`;
    // The collection a class extending Map or Set embeds reads as the object itself.
    if (e.kind === "member" && e.name === EMBEDDED) return this.placeText(e.object);
    if (e.kind === "member") return /^\d+$/.test(e.name) ? `${this.placeText(e.object)}[${e.name}]` : `${this.placeText(e.object)}.${shownName(e.name)}`;
    if (e.kind === "index") return `${this.placeText(e.object)}[${indexText(e.index)}]`;
    if (e.kind === "nonNull") return `${this.placeText(e.expr)}!`;
    return e.kind === "ident" ? e.name : e.kind === "this" ? "this" : "(...)";
  }

  // Whether a type parameter stands for a plain value, as one bounded by a union or primitive
  // does: a primitive, literal, pattern or brand, or a union of them. One with an interface or
  // object bound offers its bound's members, even as the `never` a left-out optional stands for.
  private valueParam(r: Ref<ParamRecord>): boolean {
    if (r.bound !== undefined) return false;
    if (r.within === true) return true;
    const c = this.recOf(r.concrete);
    if (c === undefined || c.kind !== "union") return this.plainValue(r.concrete!);
    for (const m of c.members) if (!this.plainValue(m)) return false;
    return true;
  }
  private plainValue(t: Type): boolean {
    const k = this.kindOf(t);
    return k === undefined || k === "literal" || k === "pattern" || k === "brand";
  }

  // `e as written`: a conversion between numbers or into and out of a brand, or a widening.
  /** @throws {CompileError} */
  private converted(this: Mut<this>, e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>, written: Type): Type {
    // A function type or a `Promise<T>` makes the value a stored one, as a declared variable's does.
    const to = this.ctx.tables().typing.stored(written);
    if (to !== written) this.expect(e.expr, to);
    const from = this.operand(e.expr);
    // A raw pointer converts to another, or to and from an address, only inside `unsafe`.
    const pointer = (t: Type) => typeof t !== "string" && this.ctx.typing().kindOf(t) === "pointer";
    if (pointer(to) || pointer(from)) {
      this.needsUnsafe("'as' with a raw pointer", { start: e.start, end: e.end });
      if (!((pointer(to) && (pointer(from) || isInteger(from))) || (to === "usize" && pointer(from)))) {
        throw new CompileError("E1006", `a raw pointer converts only to another raw pointer or a 'usize', not '${this.ctx.typing().show(pointer(to) ? from : to)}'`, e.start, e.end);
      }
      return to;
    }
    // A reference widened or narrowed to what it points to would be a copy nobody wrote.
    const read = this.ctx.held().types.get(e.expr) ?? from;
    const lowFrom = this.isRefType(from) || this.isRefType(read) ? this.ctx.tables().typing.lower(from) : undefined;
    if (lowFrom !== undefined && !this.ctx.typing().isCopy(lowFrom) && !this.isRefType(to) && (this.ctx.typing().optionRef(to) === undefined)) throw withFixes(new CompileError("E0202", `'as' can't take the value out of '${this.ctx.typing().show(read)}', which only borrows it; use '.clone()' for a copy`, e.start, e.end), this.cloneExprFix(e.expr, lowFrom));
    // A brand is made and taken apart with 'as', between its base and what converts to it.
    const fb = this.ctx.typing().unbranded(from);
    const tb = this.ctx.typing().unbranded(to);
    if (fb !== from || tb !== to) {
      // A refinement checks a literal while compiling, and any other value as the program runs.
      const refined = this.recOf(to);
      if (refined?.kind === "brand" && refined.refine !== undefined && from !== to) {
        if (!this.refinedLiteral(e.expr, to)) this.ctx.tables().refinedAs.addId(e.id);
      }
      if (tb !== to && this.adapt(e.expr, tb)) return to;
      if (isNumeric(fb) && isNumeric(tb)) return to;
      if (fb === tb || this.ctx.tables().typing.fits(fb, tb)) {
        if (from !== tb) this.coerce(e.expr, from, tb, "");
        return to;
      }
      if (this.narrowsFromUnion(from, to)) return to;
      throw new CompileError("E0111", `'${this.ctx.typing().show(from)}' can't be converted to '${this.ctx.typing().show(to)}' with 'as'`, e.start, e.end);
    }
    // A bigint becomes a number with 'as', truncated to an integer type's bits as
    // 'BigInt.asIntN' does; a number becomes a bigint only through 'BigInt(x)'.
    if (to === "bigint" && from !== "bigint") throw new CompileError("E0111", `'${this.ctx.typing().show(from)}' converts to a bigint with 'BigInt(x)', not 'as'`, e.start, e.end);
    if (from === "bigint" && (isNumeric(to) || to === "bigint")) return to;
    // Between other types, 'as' widens, or narrows a union by checking its tag at run time.
    if (!isNumeric(to) || !isNumeric(from)) {
      if (!(from === "boolean" && isInteger(to)) && (this.ctx.tables().typing.fits(from, to) || this.ctx.tables().typing.fits(from, written))) {
        this.coerce(e.expr, from, to, "");
        return to;
      }
      if (this.narrowsFromUnion(from, to)) return to;
      if (this.ctx.tables().typing.fits(to, from)) throw new CompileError("E0111", `'as' can't narrow '${this.ctx.typing().show(from)}' to '${this.ctx.typing().show(to)}', since nothing would check it while the program runs; narrow it with a check, like 'typeof', 'instanceof' or '!== null'`, e.start, e.end);
      if (!(from === "boolean" && isInteger(to))) throw new CompileError("E0111", `'${this.ctx.typing().show(from)}' can't be converted to '${this.ctx.typing().show(to)}' with 'as', since neither fits the other`, e.start, e.end);
    }
    return to;
  }

  // Whether `e` is a literal, which is checked against the refinement `to` while compiling.
  /** @throws {CompileError} */
  private refinedLiteral(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    const r = this.ctx.typing().rec(to as BrandType);
    const negated = e.kind === "unary" && e.op === "-";
    const of: Ref<Expr> = e.kind === "unary" && e.op === "-" ? e.operand : e;
    let value: bigint | f64 | string;
    if (of.kind === "int") value = negated ? -of.value : of.value;
    else if (of.kind === "float") value = negated ? -of.value : of.value;
    else if (of.kind === "string" && !negated) value = of.value;
    else return false;
    if (!refinementHolds(r.refine!, value)) {
      const shown = typeof value === "string" ? JSON.stringify(value) : typeof value === "bigint" ? value.toString() : String(value);
      throw new CompileError("E0101", `${shown} is not ${refinementWants(r.refine!, r.base)}, which '${this.ctx.typing().show(to)}' holds`, e.start, e.end);
    }
    return true;
  }

  // Whether `as` narrows a union to members it holds, which a check of its tag tells apart.
  private narrowsFromUnion(this: Mut<this>, from: Type, to: Type): boolean {
    const fr = this.recOf(from);
    if (fr === undefined || fr.kind !== "union") return false;
    const froms = fr.members.slice();
    const targets = this.membersOf(to);
    if (targets.length === 0) return false;
    for (const t of targets) {
      let held = false;
      for (const m of froms) {
        if (m === t || this.ctx.typing().unfold(m) === t || this.ctx.tables().typing.sameLowered(m, t)) held = true;
        else {
          const unfolded = this.ctx.typing().unfold(m);
          if (this.ctx.tables().typing.sameLowered(unfolded, t)) held = true;
        }
        if (held) break;
      }
      if (!held) return false;
    }
    return true;
  }

  // Whether a value is written `as const`, as checking has it so far.
  private writtenConst(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? constAssertion(now) : constAssertion(given);
  }

  // An operator works on a literal's base type, so `1` adds like any i64. A type parameter
  // bounded by a union or primitive is used as its bound at its definition, and in an instance as
  // its argument.
  /** @throws {CompileError} */
  private operand(this: Mut<this>, e: Ref<Expr>): Type {
    const read = this.read(e);
    const plain = this.plainOf(read);
    return this.widen(e, plain);
  }

  private plainOf(this: Mut<this>, t: Type): Type {
    const r = this.recOf(t);
    if (r === undefined || r.kind !== "param" || r.concrete === undefined || !this.valueParam(r)) return t;
    const concrete = r.concrete;
    const within = r.within !== undefined;
    return within ? concrete : this.ctx.tables().typing.lowerKeepingBrands(t);
  }

  /** @throws {CompileError} */
  declares(this: Mut<this>, c: ClassType, name: string): boolean {
    const info = this.cls(c);
    return (["methods", "getters", "setters"] as const).some((table) => inherited(this.ctx.view().arenas, info, table, name) !== undefined);
  }

  // The class a name declares, unless a variable shadows it.
  classNamed(this: Mut<this>, name: string): ClassType | undefined {
    return (this.ctx.lookup(name, undefined) !== undefined) ? undefined : this.ctx.view().arenas.classOf(this.ctx.classes().get(name))?.type;
  }

  // A value that is only read, seen through a reference to it.
  /** @throws {CompileError} */
  read(this: Mut<this>, e: Ref<Expr>): Type {
    const type = this.value(e);
    return this.loaded(e, type);
  }

  // A checked value of `type`, loaded from where it points when it is a reference.
  private loaded(this: Mut<this>, e: Ref<Expr>, type: Type): Type {
    const r = this.recOf(type);
    if (r?.kind !== "ref") return type;
    this.ctx.coercions().set(e, r.to);
    return r.to;
  }

  // An operand of an enum, a union of integer literals, works as an i64 too.
  private widen(this: Mut<this>, e: Ref<Expr>, type: Type): Type {
    // A pattern's value is a string, as is a union of patterns and string literals.
    if (this.ctx.tables().typing.holdsPattern(type) && this.ctx.tables().typing.lower(type) === "string") {
      this.ctx.coercions().set(e, "string");
      return "string";
    }
    // The one base type every member is a literal of, if there is one.
    let base: Type | undefined = undefined;
    let first = true;
    for (const t of this.membersOf(type)) {
      const l = this.recOf(t);
      const b = l?.kind === "literal" ? this.ctx.typing().baseOf(t as LiteralType) : undefined;
      if (first) base = b;
      else if (b !== base) base = undefined;
      if (!first && base === undefined) break;
      first = false;
    }
    // A string literal keeps its type, so comparing two different ones is caught.
    if (base === undefined || base === "string") return type;
    this.ctx.coercions().set(e, base);
    return base;
  }

  // Fish has no truthiness: a condition is a boolean, never a number tested against zero.
  /** @throws {CompileError} */
  condition(this: Mut<this>, e: Ref<Expr>) {
    const type = this.operand(e);
    if (this.ctx.typing().isOption(type)) throw new CompileError("E0102", `condition must be a boolean, not the Option '${this.ctx.typing().show(type)}'; check it with '!== null'`, e.start, e.end);
    if (this.ctx.typing().unbranded(type) !== "boolean") {
      throw new CompileError("E0102", `condition must be a boolean, not '${this.ctx.typing().show(type)}'; compare explicitly, e.g. 'n !== 0'`, e.start, e.end);
    }
  }
}

// A string, or a string literal that isn't an enum's member.
function isText(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return t === "string";
  const r = typing.rec(t);
  return r.kind === "pattern" || (r.kind === "literal" && typeof r.value === "string" && r.owner === undefined) || (r.kind === "brand" && r.base === "string");
}

// A string enum's member, or a union of them, which joins into a string as its value.
function enumText(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  if (r.kind !== "union") return r.kind === "literal" && typeof r.value === "string" && r.owner !== undefined;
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
function syncFileSignatures(typing: Mut<Typing>): Record<string, [Type[], Type, boolean]> {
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
    processSpawn: [["string", strings, "string", bytes, "i64", strings], spawned, true],
    // A handle processSpawn gave for a child it only started, giving what processSpawn gives.
    processFinish: [["i64"], spawned, true],
  };
}

// Each string method: its parameters, what it returns, and how many arguments it needs.
function stringMethods(typing: Mut<Typing>): Record<string, [Type[], Type, usize]> {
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
  };
}


// The methods an array has.
// A type's name with its article, as `an 'i64'` or `a 'string'`.
const article = (name: string) => `${/^[aeiou]/i.test(name) ? "an" : "a"} '${name}'`;

// The methods that run a callback on each element.
const CALLBACK_METHODS = new Set(["map", "filter", "find", "some", "every", "reduce", "forEach", "flatMap", "findIndex", "findLast", "findLastIndex", "reduceRight"]);
// Generators' iterator helpers, and the std function each calls.
const GENERATOR_HELPERS: Record<string, string> = {
  map: "iter map", filter: "iter filter", take: "iter take", drop: "iter drop", flatMap: "iter flat map",
  reduce: "iter reduce", toArray: "array collect", forEach: "iter for each", some: "iter some", every: "iter every", find: "iter find",
};
// The callback methods whose callback decides yes or no.
const PREDICATES = new Set(["filter", "find", "some", "every", "findIndex", "findLast", "findLastIndex"]);
// The methods that read an array's elements by value.
const READING_METHODS = new Set(["includes", "indexOf", "lastIndexOf", "join", "slice", "concat", "flat"]);
// The methods that change an array in place, beside push, pop and sort.
// The methods giving a changed copy of the array, leaving it as it is.
const COPYING_METHODS = new Set(["toReversed", "toSorted", "toSpliced", "with"]);
const CHANGING_METHODS = new Set(["shift", "unshift", "splice", "reverse", "fill", "copyWithin", "reserve", "shrinkToFit"]);
// The methods giving an iterator over an array, as generators in the prelude.
const ITERATORS: Record<string, string> = { entries: "array entries", keys: "array keys", values: "array values" };
// `u8`'s statics decoding text into bytes, and the prelude function each calls.
const BYTE_DECODERS: Record<string, string> = { fromBase64: "array from base64", fromHex: "array from hex" };
// The methods encoding a `u8[]` as text, and the prelude function each calls.
const BYTE_METHODS: Record<string, string> = { toBase64: "array to base64", toHex: "array to hex", setFromBase64: "array set from base64", setFromHex: "array set from hex" };
// How many arguments each of a Map's and a Set's methods takes, and those changing it.
const MAP_ARGUMENTS: Record<string, usize> = { set: 2, add: 1, get: 1, has: 1, delete: 1, clear: 0, update: 2, keys: 0, values: 0, entries: 0, forEach: 1 };
export const MAP_CHANGES = new Set(["set", "add", "delete", "clear", "update"]);
// Converting floats to an integer element with 'as' saturates at its bounds, where a typed array
// in JavaScript wraps modulo 2 to its bit count; said wherever 'as' is suggested for that.
function floatInto(from: Type, to: Type): string {
  return isFloat(from) && isInteger(to) ? `; from a float, 'as' saturates at the bounds of '${to}', where JavaScript wraps modulo 2^${integerInfo(to).bits}${to === "u8" ? ", so 300.5 becomes 255 rather than 44" : ""}` : "";
}

// The array methods that change their array, which a subarray's copy can't take.
const SUBARRAY_WRITES = new Set(["push", "pop", "sort", "shift", "unshift", "splice", "reverse", "fill", "copyWithin", "set", "setFromBase64", "setFromHex", "reserve", "shrinkToFit"]);
// Node's Buffer methods std has besides its reads.
const BUFFER_METHODS = new Set(["toString", "equals", "compare", "write", "copy", "swap16", "swap32", "swap64"]);
const BUFFER_WIDTHS = new Map<string, string>(Object.entries(BUFFER_READS));
const BUFFER_WRITE_WIDTHS = new Map<string, string>(Object.entries(BUFFER_WRITES));
const TYPED_MEMBERS = new Set(["byteLength", "byteOffset", "buffer", "BYTES_PER_ELEMENT"]);
// The methods an array of references refuses: what each gives back, or is given to keep, would
// borrow nothing.
const REF_ARRAY_REFUSED = new Set(["entries", "values"]);
const MUT_ARRAY_ALLOWED = new Set(["push", "pop", "shift", "unshift"]);
const ARRAY_METHODS = new Set(["push", "pop", "sort", "at", ...Object.keys(ITERATORS), ...Object.keys(BYTE_METHODS), ...CALLBACK_METHODS, ...READING_METHODS, ...COPYING_METHODS, ...CHANGING_METHODS]);

// The properties and methods a string, an array, or a Map or Set has, read from the sets the
// checks above accept, so the language server's member completion can't offer what doesn't
// compile; undefined for any other type. A reference is seen through.
export function builtinMembers(typing: Mut<Typing>, t: Type): { properties: string[]; methods: string[] } | undefined {
  const r = typing.recOf(t);
  const at = typing.unfold(r?.kind === "ref" ? r.to : t);
  if (stringLike(typing, at)) return { properties: ["length"], methods: [...new Set([...Object.keys(stringMethods(typing)), "concat", ...REGEX_METHODS])] };
  if (typeof at === "string") return undefined;
  const rec = typing.rec(at);
  if (rec.kind === "fixed") return { properties: ["length"], methods: [] };
  if (rec.kind === "array") {
    const bytes = rec.element === "u8";
    return { properties: rec.typed !== undefined ? ["length", "capacity", ...TYPED_MEMBERS] : ["length", "capacity"], methods: [...ARRAY_METHODS].filter((m) => bytes || BYTE_METHODS[m] === undefined) };
  }
  if (rec.kind === "map" && rec.dict === undefined) return { properties: ["size"], methods: [...(rec.set ? SET_METHODS : MAP_METHODS)] };
  return undefined;
}

// Whether `name` is a member of the Map or Set a class embeds.
function collectionMember(c: Ref<ClassInfo>, name: string): boolean {
  return name === "size" || (c.embedded === "Set" ? SET_METHODS : MAP_METHODS).has(name);
}

// Whether a class or one of its bases declares a method or an accessor `name`.
function declaresMember(arenas: Ref<Arenas>, c: Ref<ClassInfo>, name: string): boolean {
  return inheritedId(arenas, c, "methods", name) !== undefined || inheritedId(arenas, c, "getters", name) !== undefined || inheritedId(arenas, c, "setters", name) !== undefined;
}

// The name a property of an object literal is written with, a spread's aside.
function propName(p: Ref<ObjectProp>): string {
  if (p.kind === "shorthand") return p.name;
  return p.kind === "spread" ? "" : keyText(p.key);
}

function keyText(key: Ref<PropertyName>): string {
  return typeof key === "string" ? key : "";
}

// A field or element read on the way from a place to its root: its name, `[]` for an element,
// and for an element the kind of its index and the name an index variable has.
type PlaceStep = { name: string; index: string; indexName: string };
// A place's root: what kind of expression it is, and a variable's name.
type PlaceRoot = { kind: string; name: string };

// Whether an expression makes a promise: `new Promise(...)` or a `Promise` static's call.
function makesPromise(x: Ref<Expr>): boolean {
  if (x.kind === "new") return x.callee.kind === "ident" && x.callee.name === "Promise";
  return x.kind === "call" && x.callee.kind === "member" && x.callee.object.kind === "ident" && x.callee.object.name === "Promise";
}

// A copy of an object literal's property, method or accessor under a key now known.
function withKey(p: Ref<ObjectProp>, key: string): ObjectProp {
  const c = cloneObjectProp(p);
  if (c.kind === "property") return { ...c, key };
  if (c.kind === "method") return { ...c, key };
  if (c.kind === "get" || c.kind === "set") return { ...c, key };
  return c;
}

// An event of walking a pipe's right side for its topics: a `%` to replace, or a tree to walk in
// its place, a replacement or a nested pipe's left side.
type TopicEvent = { walk: boolean; node: Expr; assigned: boolean };

// A copy of a tree with fresh ids.
function renumbered(tree: Expr, ids: Mut<Ids>): Expr {
  return renumberExpr(tree, () => nextId(ids));
}

// Whether a condition's facts rule a branch out: some binding can be nothing there.
function ruledOut(facts: Ref<Facts>): boolean {
  for (const t of facts.values()) if (t === "never") return true;
  return false;
}

// A name a pattern binds, or one its defaults read, that is among `names`: the first is found.
function declaredIn(p: Ref<Pattern>, names: Ref<Set<string>>, found: Mut<Expr[]>): void {
  walkWhile({ of: "pattern", node: p }, (n) => {
    if (found.length > 0) return false;
    if (n.of === "pattern" && n.node.kind === "ident" && names.has(n.node.name)) found.push({ id: n.node.id, kind: "ident", name: n.node.name, start: n.node.start, end: n.node.end });
    else if (n.of === "expr" && n.node.kind === "ident" && names.has(n.node.name)) found.push(cloneExpr(n.node));
    return true;
  });
}

// What a pattern tests, with the type of the value it meets.
function infoOf(type: Type, test: PatternTest): PatternInfo {
  switch (test.kind) {
    case "any":
      return { type, kind: "any" };
    case "literal":
      return test.member !== undefined ? { type, kind: "literal", value: test.value, member: test.member } : { type, kind: "literal", value: test.value };
    case "variant":
      return { type, kind: "variant", variant: test.variant, args: test.args };
    case "some":
      return { type, kind: "some", inner: test.inner, arg: test.arg };
    case "none":
      return { type, kind: "none" };
    case "or":
      return { type, kind: "or", alternatives: test.alternatives };
    case "object":
      return { type, kind: "object", shapes: test.shapes, fields: test.fields };
    case "array":
      return { type, kind: "array", element: test.element, items: test.items };
    case "range":
      return { type, kind: "range", member: test.member, low: test.low, high: test.high };
    case "template":
      return { type, kind: "template", quasis: test.quasis, holes: test.holes };
    case "typed":
      return { type, kind: "typed", held: test.held, inner: test.inner, arg: test.arg };
    case "at":
      return { type, kind: "at", target: test.target, pattern: test.pattern };
  }
  return { type, kind: "any" };
}

// How std's matcher reads a template literal type's hole: any text, a float's or an integer's
// within its type's range, written as its least and greatest values.
function holeText(h: Hole): string {
  if (h === "string") return "string";
  if (isFloat(h)) return "number";
  const { bits, signed } = integerInfo(h);
  const least = signed ? -(1n << BigInt(bits - 1)) : 0n;
  const greatest = signed ? (1n << BigInt(bits - 1)) - 1n : (1n << BigInt(bits)) - 1n;
  return `${least} ${greatest}`;
}

// A copy of a call, for one made from it.
function callNode(e: Ref<Call>): Call {
  return { ...e };
}

function templateWith(e: Ref<Expr>, exprs: Expr[]): Expr {
  if (e.kind !== "template") return cloneExpr(e);
  const made: Extract<Expr, { kind: "template" }> = { ...e, exprs };
  return made;
}

function binaryWith(e: Ref<Expr>, left: Expr, right: Expr): Expr {
  if (e.kind !== "binary") return cloneExpr(e);
  const made: Extract<Expr, { kind: "binary" }> = { ...e, left, right };
  return made;
}

function newNode(e: Ref<Extract<Expr, { kind: "new" }>>): Extract<Expr, { kind: "new" }> {
  return { ...e };
}

// A copy of a call or `new` with other arguments.
function withArgs(e: Ref<Extract<Expr, { kind: "call" | "new" }>>, args: Expr[]): Expr {
  if (e.kind === "call") return { ...e, args };
  return { ...e, args };
}

// Copies of type nodes, for a node made from another.
function cloneTypeNodes(list: Ref<TypeNode[]>): TypeNode[] {
  let out: TypeNode[] = [];
  for (const t of list) out.push(cloneTypeNode(t));
  return out;
}

// Copies of a tuple type's elements.
function cloneElements(list: Ref<Extract<TypeNode, { kind: "tuple" }>["elements"]>): Extract<TypeNode, { kind: "tuple" }>["elements"] {
  let out: Extract<TypeNode, { kind: "tuple" }>["elements"] = [];
  for (const x of list) out.push({ id: x.id, name: x.name, type: cloneTypeNode(x.type), optional: x.optional, rest: x.rest, start: x.start, end: x.end });
  return out;
}

// What walking a pipe's right side finds, in order: its `%`s, the trees to walk in their place,
// and `%`s assigned.
function topicEvents(body: Ref<Expr>, rewrites: Ref<Rewrites>): TopicEvent[] {
  let events: TopicEvent[] = [];
  walkWhile({ of: "expr", node: body }, (item) => {
    if (item.of !== "expr") return true;
    const now = rewrites.rewritten(item.node);
    if (now !== undefined) {
      events.push({ walk: true, node: now, assigned: false });
      return false;
    }
    const n = item.node;
    if (n.kind === "assign" && n.target.kind === "topic") events.push({ walk: false, node: cloneExpr(n.target), assigned: true });
    if (n.kind === "update" && n.operand.kind === "topic") events.push({ walk: false, node: cloneExpr(n.operand), assigned: true });
    if (n.kind === "topic") {
      events.push({ walk: false, node: cloneExpr(n), assigned: false });
      return false;
    }
    if (n.kind === "pipe") {
      events.push({ walk: true, node: cloneExpr(n.value), assigned: false });
      return false;
    }
    return true;
  });
  return events;
}

// Whether a function declares type parameters other than lifetimes.
function genericIn(f: Ref<Body> | undefined): boolean {
  if (f === undefined || f.typeParams === undefined) return false;
  for (const p of f.typeParams) if (!isLifetime(p)) return true;
  return false;
}

// The strings of `String.raw`'s first argument when called, `{ raw: [...] }` of string literals.
function rawStrings(first: Ref<Expr>): string[] | undefined {
  if (first.kind !== "object" || first.props.length !== 1) return undefined;
  return rawProp(first.props[0]!);
}
function rawProp(prop: Ref<ObjectProp>): string[] | undefined {
  if (prop.kind !== "property" || prop.key !== "raw" || prop.value.kind !== "array") return undefined;
  let strings: string[] = [];
  for (const p of prop.value.elements) {
    if (p === undefined || p.kind !== "string") return undefined;
    strings.push(p.value);
  }
  return strings;
}

// A disposer is the drop's to run, once: a call written out would be a second run. An async
// one, `awaited`, is the 'await using' declaration's to await.
function disposedByHand(at: Ref<Expr>, awaited: boolean): CompileError {
  if (awaited) return new CompileError("E0710", "a '[Symbol.asyncDispose]' method is awaited where an 'await using' declaration's scope ends, so it can't be called by hand, which would dispose the value twice; declare the value with 'await using'", at.start, at.end);
  return new CompileError("E0710", "a '[Symbol.dispose]' method runs when its value is dropped, so it can't be called by hand, which would dispose the value twice; let the value go out of scope, or move it to where it should end", at.start, at.end);
}

/** @throws {CompileError} */
function notByHand(e: Ref<Expr>): void {
  if (e.kind === "index" && (isDisposeKey(e.index) || isAsyncDisposeKey(e.index))) throw disposedByHand(e, isAsyncDisposeKey(e.index));
}

// A path as a message shows it, the collection a class extending Map or Set embeds left unsaid.
const shownPath = (path: string) => path.replaceAll(`.${EMBEDDED}`, "");

// How an index reads in a message: a name or a number as written, anything else as `...`.
export function indexText(e: Ref<Expr>): string {
  return e.kind === "ident" ? e.name : e.kind === "int" ? String(e.value) : "...";
}

// Whether a value a timer passes on is a name or a literal, read the same when set and when run.
function plainArg(x: Ref<Expr>): boolean {
  if (x.kind === "unary") return x.op === "-" && plainArg(x.operand);
  return x.kind === "ident" || x.kind === "int" || x.kind === "float" || x.kind === "bigint" || x.kind === "string" || x.kind === "bool" || x.kind === "null";
}

// The name a parameter's pattern binds, as a signature shows it, or `_`.
function patternName(p: Ref<Pattern>): string {
  return p.kind === "ident" || p.kind === "variant" ? p.name : "_";
}

// The name a property written `key: value` gives, unless its key is computed.
function propertyKey(p: Ref<ObjectProp>): string | undefined {
  if (p.kind !== "property") return undefined;
  return keyName(p.key);
}

function keyName(key: Ref<PropertyName>): string | undefined {
  return typeof key === "string" ? key : undefined;
}

// Whether a part of an object literal is a property whose value is the literal `value`.
function propertyHolds(p: Ref<ObjectProp>, value: string | bigint | boolean): boolean {
  return p.kind === "property" && literalValue(p.value) === value;
}

// The operator a compound assignment applies, `=` for a plain one; `??=` has none, being
// lowered to an `if` as a statement and refused as a value.
function assignedWith(op: AssignOp): BinaryOp | "=" | undefined {
  switch (op) {
    case "=": return "=";
    case "+=": return "+";
    case "-=": return "-";
    case "*=": return "*";
    case "/=": return "/";
    case "%=": return "%";
    case "&=": return "&";
    case "|=": return "|";
    case "^=": return "^";
    case "<<=": return "<<";
    case ">>=": return ">>";
    case ">>>=": return ">>>";
    case "&&=": return "&&";
    case "||=": return "||";
    case "**=": return "**";
  }
  return undefined;
}

// A literal type's value as a property name, as JavaScript names a key.
function literalKey(v: string | bigint | boolean): string {
  if (typeof v === "string") return v;
  if (typeof v === "bigint") return v.toString();
  return v ? "true" : "false";
}

// Whether a value is written as nothing: `null`, or `undefined` where no local of that name is.
function writtenEmpty(e: Ref<Expr>, locals: Ref<NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>>): boolean {
  return e.kind === "null" || (e.kind === "ident" && e.name === "undefined" && !locals.has(e));
}

// The name an expression reads, when it is a name.
function identName(x: Ref<Expr>): string | undefined {
  return x.kind === "ident" ? x.name : undefined;
}

// Why a value can't be cloned, said of an array method `by` that gives clones of elements.
function cloneRefused(why: string, at: Ref<Span>, by: string | undefined): CompileError {
  return new CompileError("E0213", by !== undefined ? `'${by}' gives clones of the array's elements, and ${why}` : why, at.start, at.end);
}

// How many arguments a call or `new` is written with.
function argCount(e: Ref<Extract<Expr, { kind: "call" | "new" }>>): usize {
  if (e.kind === "call") return e.args.length;
  return e.args === undefined ? 0 : e.args.length;
}

// The name a type reference names, as a package's class's base is written.
function refName(t: Ref<TypeNode>): string | undefined {
  return t.kind === "ref" ? t.name : undefined;
}

// The name an object type's member is written with, unless computed or a signature.
function memberName(m: Ref<TypeMember>): string | undefined {
  if (m.kind !== "property" && m.kind !== "method" && m.kind !== "get" && m.kind !== "set") return undefined;
  return nameText(m.name);
}

// A property name written as a name, not computed.
function nameText(n: Ref<PropertyName>): string | undefined {
  return typeof n === "string" ? n : undefined;
}

// The name a place's root is, through fields, elements and `!`s.
function rootName(e: Ref<Expr>): string | undefined {
  if (e.kind === "member" || e.kind === "index") return rootName(e.object);
  if (e.kind === "nonNull") return rootName(e.expr);
  return e.kind === "ident" ? e.name : undefined;
}

// Whether a `!` is marked redundant; undefined when it isn't marked, or isn't a `!`.
function bangMark(e: Ref<Expr>): boolean | undefined {
  return e.kind === "nonNull" ? e.redundant : undefined;
}

// What an expression form the checker has no meaning for is called.
function expressionForm(kind: string): string {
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
    case "assertion":
      return EXPRESSION_FORMS.assertion;
    case "tagged":
      return EXPRESSION_FORMS.tagged;
  }
  // As reading a form with no name gives.
  return "undefined";
}

// The name a place written in JS has, as a message shows it.
function placeName(e: Ref<Expr>): string {
  return e.kind === "member" ? e.name : "undefined";
}

// The type parameter a parameter's type names, written bare.
function refParamName(p: Ref<Param>): string | undefined {
  return p.type !== undefined && p.type.kind === "ref" && p.type.args.length === 0 ? p.type.name : undefined;
}

// The interior-mutable type a name names.
function interiorNamed(name: string): InteriorRecord["which"] | undefined {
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
function constParams(f: Ref<Body>): usize[] {
  let out: usize[] = [];
  if (f.typeParams === undefined) return out;
  for (let i: usize = 0; i < f.params.length; i++) {
    const param: Ref<Param> = f.params[i]!;
    if (param.rest || param.type === undefined) continue;
    const t: Ref<TypeNode> = param.type!;
    if (t.kind !== "ref" || t.args.length > 0) continue;
    for (const p of f.typeParams) if (p.name === t.name && p.modifiers.includes("const")) out.push(i);
  }
  return out;
}

// Whether an expression is written `as const`.
function constAssertion(e: Ref<Expr>): boolean {
  return e.kind === "as" && e.type.kind === "ref" && e.type.name === "const" && e.type.args.length === 0;
}

// Refuses `%j` in a literal format, where it would take an argument.
/** @throws {CompileError} */
function unformattableFormat(first: Ref<Expr>, count: usize): void {
  if (first.kind !== "string" || !formatPlan(first.value, count).specs.includes("j")) return;
  throw new CompileError("E0801", "'%j' in a format isn't supported yet; pass 'JSON.stringify(x)' to '%s' instead", first.start, first.end);
}

function combinerNamed(name: string): Combiner | undefined {
  if (name === "all") return "all";
  if (name === "race") return "race";
  if (name === "allSettled") return "allSettled";
  if (name === "any") return "any";
  return undefined;
}

// A callback's parameter type for a value it is passed: the value when it copies, a borrow of it
// otherwise.
function lentType(typing: Mut<Typing>, u: Type): Type {
  return typing.isCopy(u) ? u : typing.refType(u, false);
}

function socketNamed(name: string): "TcpListener" | "TcpStream" | "UnixListener" | "UnixStream" | "UdpSocket" | undefined {
  if (name === "TcpListener") return "TcpListener";
  if (name === "TcpStream") return "TcpStream";
  if (name === "UnixListener") return "UnixListener";
  if (name === "UnixStream") return "UnixStream";
  if (name === "UdpSocket") return "UdpSocket";
  return undefined;
}

// A function lifted out of the body around it is named `<body>.<name>+<offset>`; a message names
// it as written.
function writtenAs(symbol: string): string {
  const plus = symbol.lastIndexOf("+");
  return plus < 0 ? symbol : symbol.slice(symbol.lastIndexOf(".", plus) + 1, plus);
}
