import { memberKey, type Replaced } from "./edits.fsh";
import { didYouMean } from "./suggest.fsh";
import { cloneBody, cloneSignature, declareClass, extend, inherited, instanceCopy, isLifetime, selfTyped, separatePrivateNames, shownName, type Body, type ClassInfo } from "./classes.fsh";
import { crossingOf, rustClassOf } from "./rust.fsh";
import { fileEnd, fileStart, newDeclarations, newTables, timingEnd, tookNotes, timingStart, type Compilation, type Declarations, type Tables } from "./compilation.fsh";
import { copyNames, CompileError, compileErrors, named, withFixes, type Fix } from "./diag.fsh";
import { warnings } from "./warnings.fsh";
import { STD_BASE, STD_INTERNAL, stdFor } from "./std.fsh";
import { FILE_SPAN, stdModuleAt } from "./program.fsh";
import { comptimeArgument, comptimeBody, stringsType, untagged, type Value } from "./comptime.fsh";
import type { ClassMember, ClassNode, Declarator, Expr, Func as Declared, Id, Interface, ObjectProp, Param, Pattern, PatternProp, PropertyName, Span, Stmt, TypeNode, TypeParam } from "./parser.fsh";
import { bindings, lowerPattern, type PatternInfo } from "./match.fsh";
import { inferable, inferModes, lendable, modesText, plainParam, slotKey, type Candidate, type Mode, type Slot } from "./ownership.fsh";
import { awaitsBefore } from "./awaits.fsh";
import { nextId, nodeIdOf, NodeMap, NodeSet, renumberExpr, Rewrites, SiteTable, walk, walkWhile, type AnyNode, type Ids, type Site } from "./nodes.fsh";
import { cloneDeclarator, cloneExpr, cloneInterface, cloneObjectProp, cloneParam, clonePattern, clonePatternProp, cloneStmt, cloneStmts, cloneTypeAlias, cloneTypeNode, cloneTypeParam, rebuiltExpr, rebuiltParam, rebuiltStmts, withIdExpr } from "./rebuild.fsh";

type Arrow = Extract<Expr, { kind: "arrow" }>;
import { alwaysReturns, assignedNames, assignsOwn, assignsOwnIn, closureAssigned, fieldRootsIn, patternNames } from "./flow.fsh";
import { declareEnum, enumMemberNames, enumMemberOf, enumType, settleEnum, type EnumHost, type EnumInfo, type EnumInstance } from "./enums.fsh";
import { bindingKey, caseKey, covered, covers, either, guard, isPath, meet, presentKey, type Facts, type Guard, type GuardHost } from "./narrow.fsh";
import { comparable, numberMembers, objectsMeet } from "./unions.fsh";
import { CLASS_ASKER, comptimeName, infer, GenericClasses, GenericClassesState, Instancing, InstancingState, perInstanceBody, typeParamsOf, type GenericClassesHost, type InstancingHost } from "./generics.fsh";
import { unsatisfied, type Members, type Refused } from "./interfaces.fsh";
import { Registry, RegistryState, type RegistryHost } from "./registry.fsh";
import { addAlias, traitAlias, paramName, Resolver, ResolverState, tagStrings, typeName, type ResolverHost } from "./resolve.fsh";
import { openParam, perInstance, PER_INSTANCE } from "./typefns.fsh";
import { lowerDefaults, writtenName } from "./defaults.fsh";
import { ASYNC_DISPOSE, cEnumMembers, DISPOSE, LIVE, idOf, TypeSet, TypeMap, ANY_REGEX, type InterfaceType, type UnionType, type ObjectType, YIELD_NOW, type FutureType, type Field, type GeneratorType, isInteger, isNumeric, type ClassType, type ClosureType, type FunctionType, type Integer, type RefType, type Type, type Typing, type VariantType, type Bound, type LiteralType } from "./typing.fsh";
import { unsupported, unsupportedDeclaration } from "./unsupported.fsh";
import { hoistLocals, lowerObjectMethods, OBJECT_CLASS } from "./locals.fsh";
import { localKeys, lowerKeys, lowerKeysWith, numberKey, topKeys } from "./keys.fsh";
import { lowerOverloads } from "./overloads.fsh";
import { checkMoves } from "./moves.fsh";
import { ContextState, Expressions, ExpressionsState, stringLike, type Context, type DynTable } from "./values.fsh";
import { bodyOf, type Arenas, type BodyId, type ClassId, type InstanceId, type LocalId } from "./arenas.fsh";
import { callbacksOnlyCalled } from "./callbacks.fsh";

export type { Type } from "./typing.fsh";
export type { Body } from "./classes.fsh";

// A function with a body; overload signatures and `declare function` are rejected first.
type Func = Declared & { body: Stmt[] };


// A local generic function's name stands for the function it was lifted to, `generic`. `id`
// numbers it in its check, naming its slot in the IR; `localId` names it in the compilation's arena.
// `using` marks one a `using` declaration made: it keeps its value to the end of its scope, so it
// is never assigned to, moved, or held by a closure.
export type Local = { name: string; type: Type; mutable: boolean; param: boolean; id: usize; localId: LocalId; generic?: BodyId; using?: boolean; constAt?: usize };

// Every function to compile: the top-level ones, then each class's constructor and methods.
// A checked program: the functions to compile, the tables its check filled in, and the
// compilation it was checked in.
// `warnings`: what the build reports without failing, in source order.
export type Checked = { instances: InstanceId[]; tables: Tables; warnings: CompileError[] };

// The loop, `switch`, labeled statement or match arm a jump leaves, by its id and span: a copy of
// the statement would hold its whole body once for every `break` in it.
export type JumpTarget = Span & { id: usize };

// The error a call or `throw` raises, and the error type it becomes where it goes, wrapped first by
// a class's static `from` when that type doesn't take it.
export type Raise = { from: Type; to: Type; wrapper?: ClassType; param?: Type; via?: InstanceId };

// The instances a checked program compiles, read from its arena.
// What stands in an instance's place in the arena while it is lent out: what it is, and what reads
// of it by id need meanwhile, whether it keeps what it is lent and what it captures.
function instanceStandIn(held: Ref<Instance>): Instance {
  let out: Instance = { id: held.id, body: held.body, symbol: held.symbol, bindings: new Map([...held.bindings]), concrete: held.concrete, depth: held.depth, returns: held.returns, ...emptyTables(true) };
  if (held.keeps !== undefined) out.keeps = held.keeps;
  if (held.captures !== undefined) out.captures = new Map<LocalId, LocalId | "this">([...held.captures]);
  return out;
}

// The tables a new instance starts with, each empty.
// `plain` says the build keeps nothing for a later reader, so `types` keeps only the sites its
// own passes look at, and `coercions` only where each is written.
export function emptyTables(plain: boolean): Pick<Instance, "types" | "locals" | "calls" | "setters" | "coercions" | "jumps" | "borrowsFrom" | "raises" | "caught" | "consumes" | "patterns" | "copiesOut"> {
  return {
    types: new SiteTable<Type>(plain ? "read" : "all"), locals: new NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>(), calls: new SiteTable<InstanceId>(), setters: new NodeMap<Expr, InstanceId>(),
    coercions: new SiteTable<Type>(plain ? "spans" : "all"), jumps: new NodeMap<Stmt, JumpTarget>(), borrowsFrom: new NodeMap<Expr, Expr[]>(),
    raises: new NodeMap<Expr | Stmt, Raise>(), caught: new NodeMap<Stmt, Type>(),
    consumes: new Set<usize>(), patterns: new NodeMap<Pattern, PatternInfo>(), copiesOut: new NodeSet<Expr>(),
  };
}

// One compiled function: a body checked with concrete types, and the tables codegen reads
// to lower it. `symbol` names it in the IR.
export type Instance = {
  // Its place in the compilation's arena, which tables of instances key on.
  id: InstanceId;
  body: BodyId;
  symbol: string;
  // What a generic body's type parameters stand for in this instance. An instance holding a
  // type parameter is the definition check, which is never compiled.
  bindings: Map<string, Type>;
  concrete: boolean;
  // How many generic instantiations led to this one, which bounds instantiations that never end.
  depth: usize;
  // Its return type, written or inferred.
  returns: Type;
  // Its parameters' and return types with their brands kept, which lowering forgets, for the
  // type of a closure made from it.
  branded?: { params: Map<LocalId, Type>; returns: Type };
  // Every value expression's type.
  types: SiteTable<Type>;
  // Each `JSON.stringify` argument's type before lowering, which keeps how fields were spelled.
  spelled?: NodeMap<Expr, Type>;
  // The binding each name use, declaration, parameter and shorthand property refers to,
  // after shadowing.
  locals: NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>;
  // The function each call of a user function or method runs, and the getter each read of
  // an accessor runs.
  calls: SiteTable<InstanceId>;
  // The setter each assignment to an accessor runs.
  setters: NodeMap<Expr, InstanceId>;
  // Each expression whose value meets a narrower declared type, and the type it is copied
  // down to.
  coercions: SiteTable<Type>;
  // The loop, switch or labeled statement each `break` leaves and each `continue` repeats.
  jumps: NodeMap<Stmt, JumpTarget>;
  // The arguments, or the receiver, each call returning a reference borrows from.
  borrowsFrom: NodeMap<Expr, Expr[]>;
  // The error type a `throws` clause declares.
  throws?: Type;
  // Each fallible call and `throw`, the error it raises, and the error type that error
  // becomes where it goes: the function's own, which returns it.
  // An error the function's type doesn't take is first wrapped by a class's static `from`.
  raises: NodeMap<Expr | Stmt, Raise>;
  // Where the first of them is written.
  raisedAt?: Span;
  // The type of what each `try` catches.
  caught: NodeMap<Stmt, Type>;
  // Each place whose value is handed over rather than copied, which leaves it empty, by node id.
  consumes: Set<usize>;
  // Whether the body stores a value holding references into `this`, set by its move check; a
  // call of a method that doesn't can't keep what it lends, so its arguments may be anything.
  keeps?: boolean;
  // The bodies whose calls of this one, made while it was being checked, took it to keep nothing.
  keepsAssumedBy?: Set<InstanceId>;
  // What each match pattern tests, and the type of the value it meets.
  patterns: NodeMap<Pattern, PatternInfo>;
  // Each read of a shared value's plain field: a copy made under its lock, not a place.
  copiesOut: NodeSet<Expr>;
  // Statements this instance never reaches, as a check its type argument rules out guards:
  // checked, but not compiled.
  unreached?: NodeSet<Stmt>;
  // Calls of an interface's optional method, and tests for one, whose method this instance's
  // concrete type leaves out.
  absent?: NodeSet<Expr>;
  // A closure's instance from a check thrown away, which nothing compiles or names any more.
  retired?: true;
  // For a closure: the binding standing in its body for each variable it captures, and that
  // variable, or `this`, in the body it is written in, in the order its environment holds them;
  // and where it, or a closure inside it, first uses each.
  captures?: Map<LocalId, LocalId | "this">;
  // Where a closure first uses each capture, as the name read there.
  captureUses?: Map<LocalId, Expr>;
  // The captures it changes, which it captures mutably, and those it moves out of itself.
  changed?: Set<LocalId>;
  moved?: Set<LocalId>;
  // Each call or use as a value of a nested function by name, the function, and this body's
  // bindings for what it captures, in its environment's order, from which the call or the
  // value builds it.
  envs?: NodeMap<Expr, { of: InstanceId; env: LocalId[] }>;
  // What each value boxed into a Dyn runs for the interface's members.
  dyns?: NodeMap<Expr, DynTable>;
  // The closures checked inside it, in the order they were made, a discarded pass's included.
  inner?: InstanceId[];
  // Where the arena keeps its body as its own check lowered it, when the body had been lowered
  // before and this check replaced more: every other instance reads the body's own tree.
  lowered?: usize;
  // Each closure owning what it captures that holds nested functions as made where it is, and
  // this body's bindings for what each of those uses, which the closure borrows.
  made?: NodeMap<Expr, { of: InstanceId; env: LocalId[] }[]>;
  // Each call of a type predicate that narrows its argument: the predicate's type, and whether
  // its true and its false answers narrow, which codegen checks against the argument's tag.
  predicates?: NodeMap<Expr, { index: usize; type: Type; yes: boolean; no: boolean }>;
  // Each field read a check narrowed, and the type it reads as declared. Narrowed to one member,
  // its place is inside its union's payload; to several, its value is a copy.
  narrowedFields?: NodeMap<Expr, Type>;
  // A closure's own type.
  closure?: ClosureType;
  // A C function's parameter types, for its declaration.
  signature?: Type[];
  // An async function's own future, which calling it gives.
  future?: FutureType;
  // A generator's own type, which calling it gives, and where each variable and each
  // `for...of` loop's state lives in its frame.
  generator?: GeneratorType;
  frame?: { locals: Map<LocalId, usize>; loops: NodeMap<Stmt, usize>; awaits: NodeMap<Expr, usize> };
  // Each `for...of` over an `Iterable<T>` parameter standing for a class here, and the
  // `[Symbol.iterator]()` call it loops over instead. It isn't written into the body, which every
  // instance shares.
  iterators?: NodeMap<Stmt, Expr>;
};

type Jump = Extract<Stmt, { kind: "break" | "continue" }>;

// What a `break` or `continue` can name: a loop, a switch, or a labeled statement, whose
// `loop` is the loop it labels, if any. A match arm's block is where its `return`s go, with
// whether the match gives a value and what they gave.
// `stmt` and `loop` are stand-ins carrying the statement's id and span, which is all a jump
// records of where it goes.
type Target = { stmt: Stmt; kind: "loop" | "switch" | "label" | "arm"; label?: string; loop?: Stmt; facts?: usize; wanted?: boolean; gives?: [Expr, Type][] };

// The statements a destructuring assignment becomes: every part read, then every target written.
// Where the assignment ends, which each part's read is in use until.
type Destructured = { reads: Stmt[]; writes: Stmt[]; until: usize };

// An `await using` binding whose scope encloses the code being checked: its name and local, where
// it is declared, and how many targets and `finally` blocks were open there, which say what a
// jump leaves and whether it does so from a place nothing can be awaited. `clears`: its class
// has a disposer too, which an awaited async one stands in for.
type Awaited = { name: string; local: LocalId; clears: boolean; targets: usize; finalizing: usize; start: usize; end: usize };

// The variable saying whether an `await using` binding's disposer has been started, under a name
// no source can write.
const startedName = (name: string): string => `disposal of ${name}`;

// The variable an error thrown through an `await using` binding's scope is caught in, under a
// name no source can write.
const thrownName = (name: string): string => `error past ${name}`;

// Whether a statement awaits an `await using` binding's disposer unless it has been started,
// which only the checker writes: after the binding's scope, in the scope's handler, and before
// each way out of it.
function endsAwaited(s: Ref<Stmt>): boolean {
  return s.kind === "if" && s.cond.kind === "unary" && s.cond.op === "!" && s.cond.operand.kind === "ident" && s.cond.operand.name.startsWith(startedName(""));
}

// A statement's stand-in as a jump's target: its id and span.
function standIn(s: Ref<Stmt>): Stmt {
  return { id: s.id, kind: "empty", start: s.start, end: s.end };
}

// What a closure's local captures, when it captures something.
function capturedFrom(arenas: Ref<Arenas>, at: InstanceId, local: LocalId): LocalId | "this" | undefined {
  const captures = arenas.instanceOf(at).captures;
  return captures !== undefined ? captures.get(local) : undefined;
}

// The instance a closure is written in.
function parentOf(arenas: Ref<Arenas>, at: InstanceId): InstanceId | undefined {
  const closure = bodyOf(arenas, arenas.instanceOf(at)).closure;
  return closure !== undefined ? closure.parent : undefined;
}

// The function declarations of a list, with bodies, that aren't async, by id.
function nestedFunctions(list: Ref<Stmt[]>): usize[] {
  let out: usize[] = [];
  for (const s of list) if (s.kind === "function" && s.body !== undefined && !s.async) out.push(s.id);
  return out;
}

// The names a statement of a list declares.
function declaredNames(s: Ref<Stmt>): string[] {
  return s.kind === "let" ? s.declarations.flatMap((d) => patternNames(d.target)) : s.kind === "function" ? [s.name] : [];
}

// Whether an expression reads a place: a variable, `this`, or a field or element of one.
function readsPlace(e: Ref<Expr>): boolean {
  return e.kind === "ident" || e.kind === "this" || ((e.kind === "member" || e.kind === "index") && !e.optional && readsPlace(e.object));
}

// A path's root: what its fields and elements are read from.
function pathRoot(start: Ref<Expr>): Ref<Expr> {
  let e = start;
  while (e.kind === "member" || e.kind === "index") e = objectOf(e);
  return e;
}

// What a field or element read reads from, or the expression itself.
// Each member is checked apart, since the two keep 'object' in different places.
function objectOf(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "member") return e.object;
  if (e.kind === "index") return e.object;
  return e;
}

// An expression under the `!`s around it.
function unwrapped(start: Ref<Expr>): Ref<Expr> {
  let e = start;
  while (e.kind === "nonNull") e = innerOf(e);
  return e;
}

// What a `!` applies to, or the expression itself.
function innerOf(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "nonNull") return e.expr;
  return e;
}

// What a label labels, or the statement itself.
function labeledOf(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "labeled") return s.body;
  return s;
}

// What a pattern with a default value binds, or the pattern itself.
function defaultTarget(p: Ref<Pattern>): Ref<Pattern> {
  if (p.kind === "default") return p.target;
  return p;
}

// The statement a chain of labels names, as rewritten.
function unlabeled(r: Ref<Rewrites>, s: Ref<Stmt>): Stmt {
  if (s.kind !== "labeled") return cloneStmt(s);
  const peeked = r.getStmt(s.body.id);
  if (peeked !== undefined) return unlabeled(r, peeked);
  return unlabeled(r, s.body);
}

// A `for` loop's initializer, when it is a declaration of several names.
function severalInit(s: Ref<Stmt>): Stmt | undefined {
  // A `using` stays in its head, where it is refused.
  if (s.kind === "for" && s.init !== undefined && s.init.kind === "let" && !isUsing(s.init.keyword) && s.init.declarations.length > 1) return cloneStmt(s.init);
  return undefined;
}

// A `for` loop with its initializer taken out.
function withoutInit(s: Ref<Stmt>): Stmt {
  if (s.kind === "for") return { ...s, init: undefined };
  return cloneStmt(s);
}

// Whether a declaration's keyword is `using` or `await using`, whose binding keeps its value to
// the end of its scope.
const isUsing = (keyword: string): boolean => keyword === "using" || keyword === "await using";

// A loop's head ends with each pass and never with a block the program wrote, so a `using`
// there has no scope to be disposed at the end of.
function usingInHead(s: Ref<Extract<Stmt, { kind: "let" }>>): CompileError {
  return new CompileError("E0411", `'${s.keyword}' can't be declared in a 'for' head; declare it in the loop's body, where it is disposed at the end of each pass`, s.start, s.start + s.keyword.length);
}

// A pattern of names, holes and renames only, which a loop takes apart part by part.
function namesOnly(p: Ref<Extract<Pattern, { kind: "array" | "object" }>>): boolean {
  if (p.rest !== undefined) return false;
  if (p.kind === "array") return p.elements.every((x) => x === undefined || x.kind === "ident");
  return p.props.every((q) => q.value.kind === "ident");
}

// A loop's `let`, which is what its left side is once a loop's pattern is lowered.
/** @throws {CompileError} */
function loopLet(left: Ref<Stmt | Pattern>): Ref<Extract<Stmt, { kind: "let" }>> {
  if (left.kind === "let") return left;
  throw unsupported("loops whose left side isn't a declaration here", left);
}

// Array and object nodes from their parts, typed where they are made.
// An array literal or pattern with no elements yet, which are pushed into it.
function arrayExprOf(id: usize, at: Ref<Span>): Extract<Expr, { kind: "array" }> {
  return { id, kind: "array", elements: [], start: at.start, end: at.end };
}
function arrayPatternOf(id: usize, at: Ref<Span>): Extract<Pattern, { kind: "array" }> {
  return { id, kind: "array", elements: [], rest: undefined, start: at.start, end: at.end };
}
// A declaration of one name.
function letOf(id: usize, keyword: "let" | "const" | "var" | "using" | "await using", declarator: Declarator, at: Ref<Span>): Stmt {
  let made: Extract<Stmt, { kind: "let" }> = { id, kind: "let", keyword, declarations: [], start: at.start, end: at.end };
  made.declarations.push(declarator);
  return made;
}
// A property's key as written, when it is a name.
function keyText(key: Ref<PropertyName>): string {
  return typeof key === "string" ? key : "";
}
function objectPattern(id: usize, props: PatternProp[], rest: Pattern | undefined, at: Ref<Span>): Pattern {
  return { id, kind: "object", props, rest, start: at.start, end: at.end };
}

// A use of a captured binding, for messages: a name read, or a shorthand property naming it.
function useOf(at: Ref<Expr | ObjectProp>): Expr {
  if (at.kind === "shorthand" || at.kind === "ident") return { id: at.id, kind: "ident", name: at.name, start: at.start, end: at.end };
  return { id: at.id, kind: "ident", name: "(...)", start: at.start, end: at.end };
}

// What the innermost of a list of facts that knows of `key` says of it.
function factIn(facts: Ref<Facts[]>, key: string): Type | undefined {
  for (let i = facts.length; i > 0; i--) {
    const t = facts[i - 1]!.get(key);
    if (t !== undefined) return t;
  }
  return undefined;
}

// The binding a fact's key names, which is its id as text.
function keyId(key: string): LocalId {
  const n = parseInt(key);
  return (n !== undefined ? n : 0) as LocalId;
}

function copyOptionalScope(scope: Ref<Map<string, Type> | undefined>): Map<string, Type> | undefined {
  return scope === undefined ? undefined : copyScope(scope);
}

// A package's declaration Fish can't type, refused where it is declared, noting the call that reached it.
function refusedJs(message: string, where: Ref<Span>, name: string, at: Span | undefined): CompileError {
  return new CompileError("E1005", message, where.start, where.end, at === undefined ? undefined : { message: `'${name}' is called here`, start: at.start, end: at.end });
}

// Whether a body has type parameters of its own other than lifetimes.
function hasOwnTypeParams(f: Ref<Body>): boolean {
  if (f.typeParams !== undefined) for (const p of f.typeParams) if (!isLifetime(p)) return true;
  return false;
}

// Whether two errors are the same one: a build reports an error once for its place and message.
function sameError(a: Ref<CompileError>, b: Ref<CompileError>): boolean {
  return a.code === b.code && a.start === b.start && a.end === b.end && a.message === b.message;
}

// A class's own methods, getters or setters, by name.
function membersOf(c: Ref<ClassInfo>, table: string): Ref<Map<string, BodyId>> {
  return table === "methods" ? c.methods : table === "getters" ? c.getters : c.setters;
}

// A copy of a scope of type parameters, to put in scope while the original stays the caller's.
function copyScope(scope: Ref<Map<string, Type>>): Map<string, Type> {
  let out = new Map<string, Type>();
  for (const [name, t] of scope) out.set(name, t);
  return out;
}

// The names a function's body uses that its parameters and its body's own top-level declarations
// don't give. A name declared only in an inner block may still mean an outer variable elsewhere,
// so it stays a use.
function freeNames(params: Ref<Param[]>, body: Ref<Stmt[]>): Set<string> {
  let own = new Set<string>();
  for (const p of params) for (const n of patternNames(p.pattern)) own.add(n);
  for (const s of body) {
    if (s.kind === "let") {
      for (const d of s.declarations) for (const n of patternNames(d.target)) own.add(n);
    } else if (s.kind === "function") own.add(s.name);
  }
  let free = new Set<string>();
  for (const n of identifiers(body)) if (!own.has(n)) free.add(n);
  return free;
}

// Every name written in a piece of syntax.
function identifiers(body: Ref<Stmt[]> | undefined): Set<string> {
  let found = new Set<string>();
  if (body === undefined) return found;
  walk({ of: "stmts", node: body }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident") found.add(n.node.name);
    if (n.of === "pattern" && n.node.kind === "ident") found.add(n.node.name);
    // A shorthand property `{ x }` reads `x` too.
    if (n.of === "objectProp" && n.node.kind === "shorthand") found.add(n.node.name);
  });
  return found;
}

// A pattern as written, roughly, naming the variable that holds the value it destructures.
function patternText(p: Ref<Pattern>): string {
  if (p.kind === "ident") return p.name;
  if (p.kind === "default") return patternText(p.target);
  let parts: string[] = [];
  if (p.kind === "object") {
    for (const q of p.props) parts.push(q.value.kind === "ident" && q.value.name === q.key ? q.value.name : `${typeof q.key === "string" ? q.key : "[]"}: ${patternText(q.value)}`);
    if (p.rest !== undefined) parts.push(`...${patternText(p.rest)}`);
    return `{ ${parts.join(", ")} }`;
  }
  if (p.kind === "array") {
    for (const e of p.elements) parts.push(e !== undefined ? patternText(e) : "");
    if (p.rest !== undefined) parts.push(`...${patternText(p.rest)}`);
    return `[${parts.join(", ")}]`;
  }
  return "_";
}

// What a loop keeps of what it iterates over. An array it borrows is kept as a view with the
// array's layout that owns nothing, so dropping the frame leaves the array to its owner, and
// moving the generator doesn't leave a pointer to the frame behind.
function iterated(typing: Mut<Typing>, instance: Ref<Instance>, e: Ref<Expr>): Type {
  const type = instance.coercions.get(e) ?? instance.types.get(e)!;
  if (typeof type === "string") return type;
  const r = typing.rec(type);
  // A fixed array it borrows is kept as a pointer to where it lives.
  if (r.kind === "fixed" && plainPlace(typing, instance, e)) return typing.refType(type, false);
  // A Map or a Set it borrows is kept as its table's pointer, owning nothing.
  if (r.kind === "map") return borrowed(instance, e) || type !== instance.types.get(e) ? typing.refType(type, false) : type;
  if (r.kind !== "array" || !borrowed(instance, e)) return type;
  const element = typing.refType(r.element, false);
  return typing.objectType([{ name: "a", type: element }, { name: "b", type: "i64" }, { name: "c", type: "i64" }]);
}

// Whether a value lives where codegen can point at it for as long as a loop runs: a variable,
// `this`, a reference, or a field of an object or instance, or an element, of one. A field read
// through a shared value or a Dyn, or out of an Option, is a copy of its own.
function plainPlace(typing: Ref<Typing>, instance: Ref<Instance>, e: Ref<Expr>): boolean {
  if (typing.kindOf(instance.types.get(e)) === "ref") return true;
  if (e.kind === "ident" || e.kind === "this") return true;
  if (e.kind !== "member" && e.kind !== "index") return false;
  if (e.kind === "member" && instance.calls.has(e)) return false;
  const outer = typing.recOf(instance.types.get(e.object));
  const object = outer?.kind === "ref" ? typing.recOf(outer.to) : outer;
  const holds = e.kind === "member" ? object?.kind === "object" || object?.kind === "class" : object?.kind === "array" || object?.kind === "fixed";
  return holds && plainPlace(typing, instance, e.object);
}

// Whether an expression reads a value where it lives rather than making one.
function borrowed(instance: Ref<Instance>, e: Ref<Expr>): boolean {
  if (e.kind === "ident" || e.kind === "this") return true;
  if (e.kind === "member") return !instance.calls.has(e) && borrowed(instance, e.object);
  if (e.kind === "index" || e.kind === "nonNull") return borrowed(instance, e.kind === "index" ? e.object : e.expr);
  return false;
}

// A generator's frame, everything it keeps between `next()` calls: its state, its parameters
// in order, every other variable, then each `for...of` loop's array or generator and its
// position. A closure's loops are its own.
// An async method's object as its future holds it.
function receiverField(typing: Mut<Typing>, self: Ref<NonNullable<Body["self"]>>, lower: boolean): Field {
  const type = self.owned === true ? self.type : typing.refType(self.type, self.mutable);
  return { name: "this", type: lower ? typing.lower(type) : type };
}

// A closure, future or generator type, marked as made for `instance`.
function madeBy<T extends ClosureType | FutureType | GeneratorType>(typing: Mut<Typing>, t: T, symbol: string): T {
  const kind = typing.kindOf(t);
  typing.madeFor.set(t, `${kind} of ${symbol}`);
  return t;
}

// Gives a local a slot in a frame, once.
function addSlot(l: Ref<Local>, fields: Mut<Field[]>, locals: Mut<Map<LocalId, usize>>): void {
  if (locals.has(l.localId)) return;
  locals.set(l.localId, fields.length);
  fields.push({ name: `${l.name}.${l.id}`, type: l.type });
}

function frameOf(tables: Mut<Tables>, id: InstanceId, generator: GeneratorType | FutureType) {
  let fields: Field[] = [{ name: "state", type: "i32" }];
  let locals = new Map<LocalId, usize>();
  let loops = new NodeMap<Stmt, usize>();
  // Each `await` keeps the future it awaits in the frame while it is pending.
  let awaits = new NodeMap<Expr, usize>();
  // An async arrow's frame holds what it captured, first, and an async method's its object.
  if (bodyOf(tables.arenas, tables.arenas.instanceOf(id)).closure !== undefined) fields.push({ name: "env", type: "void" });
  const declared = bodyOf(tables.arenas, tables.arenas.instanceOf(id)).self;
  const self = declared === undefined ? undefined : { ...declared };
  const concrete = tables.arenas.instanceOf(id).concrete;
  if (self !== undefined && !self.constructor) fields.push(receiverField(tables.typing, self, concrete));
  for (const p of bodyOf(tables.arenas, tables.arenas.instanceOf(id)).params) addSlot(tables.arenas.localOf(tables.arenas.instanceOf(id).locals.get(p)!), fields, locals);
  // A local generic function's name holds nothing.
  let named = new Set<LocalId>();
  let kept: LocalId[] = [];
  for (const l of tables.arenas.instanceOf(id).locals.values()) {
    if (named.has(l)) continue;
    named.add(l);
    if (tables.arenas.localOf(l).generic === undefined) kept.push(l);
  }
  kept.sort((a, b) => {
    const x = tables.arenas.localOf(a).id;
    const y = tables.arenas.localOf(b).id;
    return x < y ? -1 : x > y ? 1 : 0;
  });
  for (const l of kept) addSlot(tables.arenas.localOf(l), fields, locals);
  // What the walk meets, in order: each `for...of` loop and each await. They are laid out after
  // it, since laying one out changes the types the walked body is lent from.
  let loopsMet: Stmt[] = [];
  let awaitsMet: Expr[] = [];
  let isLoop: boolean[] = [];
  walkWhile({ of: "stmts", node: bodyOf(tables.arenas, tables.arenas.instanceOf(id)).body }, (n) => {
    if (n.of === "expr" && n.node.kind === "arrow") return false;
    if (n.of === "stmt" && n.node.kind === "forOf") {
      loopsMet.push({ ...n.node });
      isLoop.push(true);
    }
    if (n.of === "expr" && n.node.kind === "unary" && n.node.op === "await") {
      awaitsMet.push({ ...n.node });
      isLoop.push(false);
    }
    return true;
  });
  for (const loop of isLoop) {
    if (!loop) {
      const e = awaitsMet.shift()!;
      const awaited = e.kind === "unary" ? tables.arenas.instanceOf(id).types.get(e.operand)! : "void";
      awaits.set(e, fields.length);
      fields.push({ name: "await", type: awaited });
      continue;
    }
    const s = loopsMet.shift()!;
    const at = fields.length;
    if (s.kind === "forOf") {
      const iterators = tables.arenas.instanceOf(id).iterators;
      const viaIterator = iterators === undefined ? undefined : iterators.get(s);
      const kept = viaIterator !== undefined ? iterated(tables.typing, tables.arenas.instanceOf(id), viaIterator) : iterated(tables.typing, tables.arenas.instanceOf(id), s.right);
      const ref = typeof kept === "string" ? undefined : tables.typing.rec(kept);
      const held = ref?.kind === "ref" ? ref.to : kept;
      const h = typeof held === "string" ? undefined : tables.typing.rec(held);
      // A `for await` loop holds its generator, or a count on its channel, and the future it awaits.
      if (s.await && h?.kind === "block") {
        fields.push({ name: "loop", type: held });
        fields.push({ name: "at", type: "i64" });
        const received = tables.typing.lower(h.of);
        fields.push({ name: "await", type: tables.typing.leafFuture("receive", received) });
      }
      else if (s.await) {
        // In a generic body, a parameter standing for the generator awaits what its bound's `next()` gives.
        let generator = held;
        if (h !== undefined && h.kind === "param" && h.concrete !== undefined) generator = h.concrete!;
        const g = typeof generator === "string" ? undefined : tables.typing.rec(generator);
        // A boxed one awaits the boxed future its vtable's `next()` gives.
        const next = g?.kind === "generator" ? tables.typing.leafFuture("next", generator)
          : g?.kind === "dyn" ? lentNext(tables.typing, held) : promisedNext(tables.typing, held);
        fields.push({ name: "loop", type: kept });
        fields.push({ name: "at", type: "i64" });
        fields.push({ name: "await", type: next });
      } else {
        fields.push({ name: "loop", type: kept });
        fields.push({ name: "at", type: "i64" });
      }
    }
    loops.set(s, at);
  }
  tables.typing.setFrame(generator, fields);
  tables.arenas.instanceMut(id).frame = { locals, loops, awaits };
}

// Resolves every name and gives every value expression a type. Codegen trusts the result.
// A function body is checked when first needed, so return types can be inferred in any order.
// Names an export can't take in C: its and C++'s keywords and the standard type names a header
// uses. The C functions the runtime and its IR call come in as `check`'s `exportsToC`.
export const C_KEYWORDS = new Set(["auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long", "register", "restrict", "return", "short", "signed", "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned", "void", "volatile", "while", "bool", "true", "false", "size_t", "ptrdiff_t", "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "class", "namespace", "template", "this", "new", "delete", "public", "private", "protected", "virtual", "operator", "friend", "using", "try", "catch", "throw", "typename", "explicit", "mutable", "nullptr", "decltype", "constexpr", "noexcept", "export", "and", "or", "not", "xor"]);

// The name of the function a statement declares, its own or an `export default`'s.
function functionNamed(s: Ref<Stmt>): string | undefined {
  if (s.kind === "function") return s.name;
  if (s.kind === "exportDefault" && s.declaration !== undefined) return functionNamed(s.declaration!);
  return undefined;
}

// A copy of the function a statement declares.
function functionCopy(s: Ref<Stmt>): Declared | undefined {
  if (s.kind === "function") {
    const copy = cloneStmt(s);
    return copy.kind === "function" ? copy : undefined;
  }
  if (s.kind === "exportDefault" && s.declaration !== undefined) return functionCopy(s.declaration!);
  return undefined;
}

// A program setting timers runs on the async runtime, as Node's does, so a sync `main` runs as
// an async one, its timers firing once it returns.
function timersRunAsync(ids: Mut<Ids>, written: Mut<Stmt[]>, timerMains: Mut<Tables["timerMains"]>) {
  let main: Declared | undefined = undefined;
  let declared = new Set<string>();
  for (const s of written) {
    const name = functionNamed(s);
    if (name === undefined) continue;
    declared.add(name);
    if (main === undefined && name === "main") main = functionCopy(s);
  }
  if (main === undefined || main.async) return;
  const timers = holdsNode({ of: "stmts", node: written }, (n) => n.of === "expr" && n.node.kind === "call" && n.node.callee.kind === "ident" && TIMER_GLOBALS.has(n.node.callee.name) && !declared.has(n.node.callee.name));
  if (!timers) return;
  let returnType: TypeNode | undefined = undefined;
  if (main.returnType !== undefined) {
    const returns = cloneTypeNode(main.returnType!);
    const start = returns.start;
    const end = returns.end;
    returnType = { id: nextId(ids), kind: "ref", name: "Promise", args: [returns], start, end };
  }
  let rewrites = new Rewrites();
  timerMains.add(rewrites.replaceFunc(main, { ...main, async: true, returnType }));
  rebuiltStmts(written, rewrites);
}
// A span's batch is sent by a timer std sets, so what begins one counts as setting a timer: the
// std:trace module's code calls it.
const TIMER_GLOBALS = new Set(["setTimeout", "setInterval", "__traceBegin"]);

// Whether a piece of syntax holds a node `found` picks out.
// A node shared by several parents is tried once.
export function holdsNode(root: AnyNode | undefined, found: (n: AnyNode) => boolean): boolean {
  if (root === undefined) return false;
  let seen = new Set<usize>();
  let hit = false;
  walkWhile(root, (n) => {
    if (hit) return false;
    const rawId = nodeIdOf(n);
    if (rawId >= 0) {
      const id = rawId as usize;
      if (seen.has(id)) return false;
      seen.add(id);
    }
    hit = found(n);
    return !hit;
  });
  return hit;
}

// Every name the body of a function declares anywhere, as a variable, a function, a class or a
// parameter, and the type parameters it is generic over.
function declaredIn(f: Ref<{ params: Param[]; body?: Stmt[]; typeParams?: TypeParam[] }>): Set<string> {
  let names = new Set<string>();
  for (const p of f.params) for (const x of patternNames(p.pattern)) names.add(x);
  if (f.typeParams !== undefined) for (const p of f.typeParams) names.add(p.name);
  if (f.body !== undefined) holdsNode({ of: "stmts", node: f.body }, (n) => {
    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "let") for (const d of s.declarations) for (const x of patternNames(d.target)) names.add(x);
      if (s.kind === "function") names.add(s.name);
      if (s.kind === "class" && s.name !== undefined) names.add(s.name);
      if (s.kind === "function") {
        for (const p of s.params) for (const x of patternNames(p.pattern)) names.add(x);
        for (const p of s.typeParams) names.add(p.name);
      }
    } else if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "function" && e.name !== undefined) names.add(e.name);
      if (e.kind === "class" && e.name !== undefined) names.add(e.name);
      if (e.kind === "arrow" || e.kind === "function") {
        for (const p of e.params) for (const x of patternNames(p.pattern)) names.add(x);
        for (const p of e.typeParams) names.add(p.name);
      }
    }
    return false;
  });
  return names;
}

// The arrow `lazy(() => ...)` is given, when `init` is that call of std's `lazy`, which no
// top-level function of the program's own named `lazy` hides.
function lazyInit(program: Ref<Stmt[]>, init: Ref<Expr>): Extract<Expr, { kind: "arrow" }> | undefined {
  if (init.kind !== "call" || init.callee.kind !== "ident" || init.callee.name !== "lazy" || init.args.length !== 1 || init.typeArgs.length > 0) return undefined;
  const arrow: Ref<Expr> = init.args[0]!;
  if (arrow.kind !== "arrow") return undefined;
  for (const s of program) {
    if (s.kind === "function" && s.name === "lazy") return undefined;
    if (s.kind === "export" && s.body.kind === "function" && s.body.name === "lazy") return undefined;
  }
  return cloneExpr(arrow) as Extract<Expr, { kind: "arrow" }>;
}

// An arrow held by a const, as the function declaration it amounts to.
function arrowFunction(ids: Mut<Ids>, name: string, arrow: Extract<Expr, { kind: "arrow" }>, at: Ref<Span>): Func {
  let body: Stmt[] = [];
  if (Array.isArray(arrow.body)) body = arrow.body;
  else {
    const start = arrow.body.start;
    const end = arrow.body.end;
    body = [{ id: nextId(ids), kind: "return", value: arrow.body, start, end }];
  }
  const f: Func = { id: nextId(ids), kind: "function", name, async: arrow.async, generator: false, macro: false, typeParams: arrow.typeParams, params: arrow.params, returnType: arrow.returnType, throws: arrow.throws, body, start: at.start, end: at.end };
  return f;
}

// Function expressions, lowered before checking into the arrows they amount to, so they capture
// and are typed as arrows are. A named one calling itself needs a const to hold it: its uses of
// its name become the const's, and it calls itself as a nested function does.
/** @throws {CompileError} */
function lowerFunctionExpressions(tables: Mut<Tables>, program: Mut<Stmt[]>) {
  let rewrites = new Rewrites();
  let failure: CompileError | undefined = undefined;
  let held = new Map<usize, string>();
  // A top-level const's arrow is a function of the program's already, calling itself by name.
  let top = new Set<usize>();
  for (const s of program) if (s.kind === "let") top.add(s.id);
  walk({ of: "stmts", node: program }, (n) => {
    if (failure !== undefined) return;
    if (n.of === "stmt" && n.node.kind === "let" && n.node.keyword === "const") {
      for (const d of n.node.declarations) {
        if (d.target.kind !== "ident" || d.init === undefined) continue;
        if (d.init.kind === "function") held.set(d.init.id, d.target.name);
        // A const's arrow calling itself is a nested function of that name, as one declared is.
        else if (d.init.kind === "arrow" && !d.init.async && !top.has(n.node.id) && callsItself(d.init, d.target.name)) tables.nestedFunctions.set(cloneExpr(d.init), d.target.name);
      }
      return;
    }
    if (n.of !== "expr" || n.node.kind !== "function") return;
    try {
      const e = n.node;
      if (e.generator) throw unsupported("generator function expressions", e);
      if (e.params.length > 0 && e.params[0]!.pattern.kind === "ident" && (e.params[0]!.pattern as Extract<Pattern, { kind: "ident" }>).name === "this") throw unsupported("'this' parameters", e.params[0]!);
      const own = ownThis(e.body);
      // TypeScript's noImplicitThis refuses it too; as an arrow it would read the `this` around it.
      if (own !== undefined) throw new CompileError("E0708", "a function expression has a 'this' of its own, which Fish doesn't give it; use an arrow to read the 'this' around it, or pass what it needs as a parameter", own.start, own.end);
      const name = e.name;
      const holder = held.get(e.id);
      const recursive = name !== undefined && freeNames(e.params, e.body).has(name);
      if (recursive && holder === undefined) throw unsupported("named function expressions calling themselves anywhere but a const's value", e);
      if (recursive) {
        const declared = declaredIn(e);
        if (declared.has(name!) || declared.has(holder!)) throw unsupported("named function expressions whose body declares their own or their const's name", e);
        walk({ of: "stmts", node: e.body }, (m) => {
          if (m.of === "expr" && m.node.kind === "ident" && m.node.name === name) rewrites.replace(m.node, { ...m.node, name: holder! });
        });
      }
      let params: Param[] = [];
      for (const p of e.params) params.push(cloneParam(p));
      let typeParams: TypeParam[] = [];
      for (const p of e.typeParams) typeParams.push(cloneTypeParam(p));
      const arrow: Expr = { id: 0, kind: "arrow", move: false, async: e.async, typeParams, params, returnType: e.returnType === undefined ? undefined : cloneTypeNode(e.returnType), body: cloneStmts(e.body), start: e.start, end: e.end };
      const made = rewrites.replace(e, arrow);
      if (recursive) tables.nestedFunctions.set(cloneExpr(made), holder!);
    } catch (err) {
      if (err instanceof CompileError) failure = err;
    }
  });
  if (failure !== undefined) throw failure!;
  rebuiltStmts(program, rewrites);
}

// Whether an arrow's body names `name`, which its parameters don't take.
function callsItself(arrow: Ref<Expr>, name: string): boolean {
  if (arrow.kind !== "arrow") return false;
  for (const p of arrow.params) if (patternNames(p.pattern).includes(name)) return false;
  let named = false;
  walk({ of: "expr", node: arrow }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name) named = true;
  });
  return named;
}

// The first `this` a function's body reads as its own, outside the functions, classes and
// object methods inside it, which have their own.
function ownThis(body: Ref<Stmt[]>): Span | undefined {
  let found: Span[] = [];
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (found.length > 0) return false;
    if (n.of === "expr" && n.node.kind === "this") {
      found.push({ start: n.node.start, end: n.node.end });
      return false;
    }
    if (n.of === "expr" && (n.node.kind === "function" || n.node.kind === "class")) return false;
    if (n.of === "stmt" && (n.node.kind === "function" || n.node.kind === "class")) return false;
    if (n.of === "objectProp" && (n.node.kind === "method" || n.node.kind === "get" || n.node.kind === "set")) return false;
    return true;
  });
  return found.pop();
}

// Comma expressions written as statements, a `for` loop's initializer included, lowered before
// checking into a block of one statement per part, run in order. One in a `for` loop's update is
// run part by part where the update is; one used as a value is refused while checking.
function lowerSequenceStatements(tables: Mut<Tables>, program: Mut<Stmt[]>) {
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: program }, (n) => {
    if (n.of !== "stmt" || n.node.kind !== "expr" || n.node.expr.kind !== "sequence") return;
    const s = n.node;
    let parts: Expr[] = [];
    sequenceParts(s.expr, parts);
    let body: Stmt[] = [];
    for (const part of parts) body.push({ id: nextId(tables.ids), kind: "expr", expr: cloneExpr(part), start: part.start, end: part.end });
    rewrites.replaceStmt(s, { id: 0, kind: "block", body, start: s.start, end: s.end });
  });
  rebuiltStmts(program, rewrites);
}

// The parts of a comma expression in order, a parenthesized one inside it opened too.
function sequenceParts(e: Ref<Expr>, out: Mut<Expr[]>): void {
  if (e.kind !== "sequence") out.push(cloneExpr(e));
  else for (const x of e.exprs) sequenceParts(x, out);
}

// A const's function type gives the arrow it holds the parameter, result and error types the
// arrow leaves unwritten, as TypeScript's contextual typing does.
/** @throws {CompileError} */
function typedBy(arrow: Extract<Expr, { kind: "arrow" }>, fn: Signature | undefined): Extract<Expr, { kind: "arrow" }> {
  if (fn === undefined) return arrow;
  if (arrow.params.length > fn.params.length && !fn.params.some((p) => p.rest)) {
    const extra: Ref<Param> = arrow.params[fn.params.length]!;
    const name = extra.pattern.kind === "ident" ? `'${extra.pattern.name}'` : "this parameter";
    throw new CompileError("E0506", `the const's type passes ${fn.params.length} argument${fn.params.length === 1 ? "" : "s"}, so this arrow can't take ${name}`, extra.start, extra.end);
  }
  let params: Param[] = [];
  for (let i: usize = 0; i < arrow.params.length; i++) {
    const p: Ref<Param> = arrow.params[i]!;
    if (p.type !== undefined || i >= fn.params.length) params.push({ ...p });
    else params.push({ ...p, type: fn.params[i]!.type === undefined ? undefined : cloneTypeNode(fn.params[i]!.type!), optional: p.optional || fn.params[i]!.optional });
  }
  return { ...arrow, params, returnType: arrow.returnType ?? fn.returns, throws: arrow.throws ?? fn.throws };
}

const MEMBERS = new Set(["field", "method", "constructor", "get", "set", "index", "staticBlock"]);

// A macro takes the declaration it is applied to, and no type parameters.
/** @throws {CompileError} */
function macroShape(f: Ref<Declared>) {
  const shape = `as in 'macro function ${f.name.replace(/-fsh\d+$/, "")}(input: Ast): Ast'`;
  if (f.typeParams.length > 0) throw new CompileError("E1103", `a macro takes no type parameters, ${shape}`, f.typeParams[0]!.start, f.typeParams[0]!.end);
  if (f.params.length === 0 || f.params.some((p) => p.rest)) throw new CompileError("E1103", `a macro takes the declaration it is applied to, then any arguments, ${shape}`, f.start, f.end);
  const t = cloneParam(f.params[0]!).type;
  if (t?.kind !== "ref" || (t.name !== "Ast" && t.name !== "AstStmt") || t.args.length > 0) {
    throw new CompileError("E1103", "a macro's parameter takes the declaration it is applied to, so its type is 'Ast' or 'AstStmt'", f.params[0]!.start, f.params[0]!.end);
  }
  if (f.returnType === undefined) throw new CompileError("E1103", `a macro gives the declarations it makes, so it says so, ${shape}`, f.start, f.end);
}

// A library is checked with `exportsToC` holding the names C and the Fish runtime already use,
// which its exports can't take: it needs no `main`, and its exports cross to C.
// With `macros`, the program is the macros and what they use, checked to run them, with no `main`.
// With `module`, it may be a file another imports, checked on its own, so `main` is optional.
// An error it throws names local declarations as they were written.
/** @throws {CompileError} */
export function check(compilation: Compilation, written: Stmt[], exportsToC: Set<string> | false = false, macros = false, module = false): Checked {
  return checkKeeping(compilation, written, exportsToC, macros, module).checked;
}

// `check`, giving back what the checker kept besides its tables as well, which `fishc watch`
// holds for its next build of the same program.
/** @throws {CompileError} */
export function checkKeeping(compilation: Compilation, written: Stmt[], exportsToC: Set<string> | false, macros: boolean, module: boolean): { checked: Checked; parts: CheckerParts } {
  let { checked, parts } = checkAll(compilation, written, exportsToC, macros, module);
  if (checked.tables.session.timings !== undefined && checked.tables.session.timings.memory !== undefined) {
    const counts = tableCounts(checked);
    checked.tables.session.timings.tables = counts;
  }
  let renamed: CompileError[] = [];
  while (checked.warnings.length > 0) renamed.push(named(checked.warnings.shift()!, copyNames(checked.tables.names)));
  while (renamed.length > 0) checked.warnings.push(renamed.shift()!);
  return { checked, parts };
}

// How many entries a per-instance table holds across every instance, and how much source the
// nodes it holds span: a node a table holds is a copy with everything under it, so its span is
// about what the copy weighs.
type Counted = { entries: usize; keys: usize; values: usize };

// FISH_MEM's table of what the checker's per-instance tables hold, summed over every instance.
function tableCounts(checked: Ref<Checked>): string {
  const arenas: Ref<Arenas> = checked.tables.arenas;
  const fresh = (): Counted => ({ entries: 0, keys: 0, values: 0 });
  let types = fresh();
  let locals = fresh();
  let calls = fresh();
  let setters = fresh();
  let coercions = fresh();
  let jumps = fresh();
  let borrowsFrom = fresh();
  let raises = fresh();
  let caught = fresh();
  let patterns = fresh();
  let copiesOut = fresh();
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const x = arenas.instanceOf(i as InstanceId);
    types.entries += x.types.size;
    locals.entries += x.locals.size;
    for (const [k] of x.locals.entries()) locals.keys += k.end - k.start;
    for (const [k] of x.calls.entries()) {
      calls.entries++;
      calls.keys += k.end - k.start;
    }
    for (const [k] of x.setters.entries()) {
      setters.entries++;
      setters.keys += k.end - k.start;
    }
    coercions.entries += x.coercions.size;
    for (const [k] of x.coercions.entries()) coercions.keys += k.end - k.start;
    jumps.entries += x.jumps.size;
    for (const [k] of x.jumps.entries()) jumps.keys += k.end - k.start;
    for (const v of x.jumps.values()) jumps.values += v.end - v.start;
    borrowsFrom.entries += x.borrowsFrom.size;
    for (const [k] of x.borrowsFrom.entries()) borrowsFrom.keys += k.end - k.start;
    for (const v of x.borrowsFrom.values()) for (const e of v) borrowsFrom.values += e.end - e.start;
    raises.entries += x.raises.size;
    for (const [k] of x.raises.entries()) raises.keys += k.end - k.start;
    for (const [k] of x.caught.entries()) {
      caught.entries++;
      caught.keys += k.end - k.start;
    }
    for (const [k] of x.patterns.entries()) {
      patterns.entries++;
      patterns.keys += k.end - k.start;
    }
    copiesOut.entries += x.copiesOut.size;
    for (const e of x.copiesOut.values()) copiesOut.keys += e.end - e.start;
  }
  const mb = (n: usize) => `${((n as f64) / 1048576).toFixed(1)} MB`.padStart(12);
  const row = (name: string, c: Ref<Counted>) => `${name.padEnd(12)}${`${c.entries}`.padStart(12)}${mb(c.keys)}${mb(c.values)}\n`;
  let out = `${arenas.instanceCount()} instances, ${checked.tables.counts.checks} checks, ${arenas.bodyCount()} bodies, ${arenas.loweredCount()} lowered apart, ${arenas.classCount()} classes\n`;
  out += `${"table".padEnd(12)}${"entries".padStart(12)}${"key spans".padStart(12)}${"value spans".padStart(12)}\n`;
  out += row("types", types) + row("locals", locals) + row("calls", calls) + row("setters", setters) + row("coercions", coercions) + row("jumps", jumps);
  out += row("borrowsFrom", borrowsFrom) + row("raises", raises) + row("caught", caught) + row("patterns", patterns) + row("copiesOut", copiesOut);
  return out;
}

// The body a class's member key names: `m`, `static m`, `get x`, `set x`, `static get x`.
function memberBody(info: Ref<ClassInfo>, key: string): BodyId | undefined {
  if (key.startsWith("static ")) return info.statics.get(key.slice(7));
  if (key.startsWith("get ")) return info.getters.get(key.slice(4));
  if (key.startsWith("set ")) return info.setters.get(key.slice(4));
  return info.methods.get(key);
}

// Whether a parameter's written type is a reference.
function writtenRef(t: Ref<TypeNode | undefined>): boolean {
  return t !== undefined && t.kind === "ref" && (t.name === "Ref" || t.name === "Mut");
}

// Gives the member of `node` that `key` names the statements `statements`.
function memberWithBody(node: Mut<ClassNode>, key: string, statements: Ref<Stmt[]>): void {
  membersWith(node.members, key, statements);
}

function membersWith(members: Mut<ClassMember[]>, key: string, statements: Ref<Stmt[]>): void {
  for (let i: usize = 0; i < members.length; i++) {
    if (memberKey(members[i]!) !== key) continue;
    let m: Mut<ClassMember> = members[i]!;
    switch (m.kind) {
      case "method":
        m.body = cloneStmts(statements);
        break;
      case "get":
        m.body = cloneStmts(statements);
        break;
      case "set":
        m.body = cloneStmts(statements);
        break;
    }
  }
}

// Whether a class member has a private name.
function privateMember(m: Ref<ClassMember>): boolean {
  if (m.kind !== "field" && m.kind !== "method" && m.kind !== "get" && m.kind !== "set") return false;
  const name: Ref<PropertyName> = m.name;
  return typeof name === "string" && name.startsWith("#");
}

// One file's linked statements lowered as `lowered` lowers the whole program's, for a file read
// again into a kept check, or why a pass that reads the whole program means it can't be: a local
// type the file's bodies hoist, a private name, whose separation reads every class, or a timer,
// which can make `main` async.
/** @throws {CompileError} */
export function loweredFile(tables: Mut<Tables>, given: Stmt[], library: boolean): { statements: Stmt[]; fallback: string | undefined } {
  let written = lowerOverloads(tables.ids, given);
  if (holdsNode({ of: "stmts", node: written }, (n) => (n.of === "expr" && n.node.kind === "ident" && TIMER_GLOBALS.has(n.node.name)) || (n.of === "classMember" && privateMember(n.node)) || (n.of === "expr" && n.node.kind === "member" && typeof n.node.name === "string" && n.node.name.startsWith("#")))) return { statements: [], fallback: "the file uses a timer or a private name" };
  if (tables.timerMains.size > 0 && !library) return { statements: [], fallback: "the program's main runs timers" };
  localKeys(written);
  if (holdsNode({ of: "stmts", node: written }, (n) => n.of === "objectProp" && (n.node.kind === "method" || n.node.kind === "get" || n.node.kind === "set"))) return { statements: [], fallback: "the file has methods in object literals" };
  if (hoistLocals(tables, written).hoisted.length > 0) return { statements: [], fallback: "the file declares local types" };
  if (tables.topKeys === undefined) return { statements: [], fallback: "the program's keys weren't kept" };
  lowerKeysWith(written, tables.topKeys!);
  holdsNode({ of: "stmts", node: written }, (n) => {
    if (n.of === "classMember" && n.node.kind === "get" && typeof n.node.name === "string") tables.getterNames.add(n.node.name);
    if (n.of === "objectProp" && n.node.kind === "get" && typeof n.node.key === "string") tables.getterNames.add(n.node.key);
    return false;
  });
  lowerFunctionExpressions(tables, written);
  lowerSequenceStatements(tables, written);
  lowerDefaults(tables, written);
  return { statements: written, fallback: undefined };
}

// The program as checking reads it: the written statements lowered, after std's.
/** @throws {CompileError} */
function lowered(tables: Mut<Tables>, given: Stmt[], library: boolean): Stmt[] {
  let written = given;
  // A macro applies only to a top-level declaration; the top-level ones are expanded already.
  // The first decorator found where no macro reaches, with why.
  let misplaced: { start: usize; end: usize; message: string }[] = [];
  walk({ of: "stmts", node: written }, (n) => {
    if (misplaced.length > 0) return;
    if (n.of === "stmt") {
      const s = n.node;
      if ((s.kind === "function" || s.kind === "typeAlias" || s.kind === "interface" || s.kind === "enum")) {
        const at = firstSpan(s.decorators);
        if (at !== undefined) misplaced.push({ start: at.start, end: at.end, message: "a macro applies to a top-level declaration" });
      }
    } else if (n.of === "classMember") {
      const m = n.node;
      // A member's decorator a top-level class's expansion didn't reach is on a class no macro runs on.
      if (m.kind !== "index" && m.kind !== "staticBlock" && m.decorators.length > 0) misplaced.push({ start: m.decorators[0]!.start, end: m.decorators[0]!.end, message: "a macro on a member applies in a top-level class" });
    }
  });
  if (misplaced.length > 0) throw new CompileError("E1103", misplaced[0]!.message, misplaced[0]!.start, misplaced[0]!.end);
  written = lowerOverloads(tables.ids, written);
  localKeys(written);
  written = lowerObjectMethods(tables.ids, written);
  const hoisted = hoistLocals(tables, written).hoisted;
  written = [...written, ...hoisted];
  lowerKeys(written);
  tables.topKeys = topKeys(written);
  holdsNode({ of: "stmts", node: written }, (n) => {
    if (n.of === "classMember" && n.node.kind === "get" && typeof n.node.name === "string") tables.getterNames.add(n.node.name);
    if (n.of === "objectProp" && n.node.kind === "get" && typeof n.node.key === "string") tables.getterNames.add(n.node.key);
    return false;
  });
  lowerFunctionExpressions(tables, written);
  lowerSequenceStatements(tables, written);
  lowerDefaults(tables, written);
  if (!library) timersRunAsync(tables.ids, written, tables.timerMains);
  let std = stdFor(tables, written);
  // std's classes name their iterators with `[Symbol.iterator]`, as a program's do.
  lowerKeys(std);
  let program = [...lowerOverloads(tables.ids, std), ...written];
  separatePrivateNames(program);
  return program;
}

// What declaring a program's top-level statements makes, before any body is checked: its
// classes, generic classes and enums, the bodies of its functions and consts, the arrows held by
// typed consts, and the errors declaring them gave.
type TopLevel = { classes: Map<string, ClassId>; templates: Map<string, ClassNode & { name: string }>; enums: Map<string, EnumInfo>; funcs: BodyId[]; macroBodies: Set<BodyId>; typedArrows: { body: BodyId; type: TypeNode; arrow: Span & { throws?: TypeNode }; name: string }[]; errors: CompileError[]; unending: boolean };

// Declares each top-level statement in order, so a name is checked against those before it.
/** @throws {CompileError} */
function declareTop(tables: Mut<Tables>, program: Ref<Stmt[]>, decls: Mut<Declarations>): TopLevel {
  let top: TopLevel = { classes: new Map<string, ClassId>(), templates: new Map<string, ClassNode & { name: string }>(), enums: new Map<string, EnumInfo>(), funcs: [], macroBodies: new Set<BodyId>(), typedArrows: [], errors: [], unending: false };
  for (const s of program) {
    try {
      // A `declare const enum` writes its values, so it is an enum like any other.
      if (s.kind === "declare" && s.body.kind === "enum" && s.body.const) {
        declareEnumIn(tables, top, decls, s.body);
        continue;
      }
      if (s.kind === "enum") {
        declareEnumIn(tables, top, decls, s);
        continue;
      }
      const trait = s.kind === "typeAlias" ? traitAlias(tables.ids, s) : undefined;
      if (s.kind === "typeAlias" && trait === undefined) {
        // An alias's lifetimes, like a class's, are checked and erased.
        if (s.typeParams.some(isLifetime)) decls.slots.set(s.name, s.typeParams.map(isLifetime));
        let alias = cloneTypeAlias(s);
        if (s.typeParams.some(isLifetime)) alias.typeParams = alias.typeParams.filter((p) => !isLifetime(p));
        const named = namedIn(top, decls, s.name);
        addAlias(decls.aliases, alias, named);
        continue;
      }
      if (trait !== undefined) {
        typeName(trait.name, { start: s.start, end: s.end }, decls.aliases.has(trait.name) || namedIn(top, decls, trait.name));
        decls.interfaces.set(trait.name, trait);
        continue;
      }
      if (s.kind === "interface") {
        typeName(s.name, s, decls.aliases.has(s.name) || namedIn(top, decls, s.name));
        decls.interfaces.set(s.name, cloneInterface(s));
        if (s.jsClass !== undefined) tables.jsClasses.set(s.name, cloneInterface(s));
        continue;
      }
      if (s.kind === "class" && s.name !== undefined) {
        typeName(s.name, s, decls.aliases.has(s.name) || namedIn(top, decls, s.name));
        // A class's lifetimes are checked and erased, never instanced, so they are set aside.
        const node = { ...s, id: nextId(tables.ids), name: s.name, typeParams: s.typeParams.filter((p) => !isLifetime(p)) };
        if (s.typeParams.some(isLifetime)) decls.slots.set(s.name, s.typeParams.map(isLifetime));
        if (node.typeParams.length > 0) top.templates.set(s.name, node);
        else {
          const declaredClass = declareClass(tables, node);
          top.classes.set(s.name, declaredClass);
        }
        const declared = top.classes.get(s.name);
        if (declared === undefined) continue;
        const type = tables.arenas.classOf(declared).type;
        const rust = tables.rust.classNodes.get(s);
        if (rust !== undefined) tables.typing.setRust(type, { ...rust });
        // A Rust type declaring no constructor is never made with `new`, so its handle needs no
        // assigning in the empty one it is given.
        if (rust !== undefined && tables.arenas.bodyOf(tables.arenas.classOf(declared).constructor).rust === undefined) {
          clearRequired(tables, declared);
        }
        // A `static readonly` field is a top-level const named `C.x`, which no source name can be.
        let statics: { name: string; init: Expr; type: TypeNode | undefined; start: usize; end: usize }[] = [];
        for (const f of tables.arenas.classOf(declared).staticFields.values()) statics.push({ name: f.name, init: cloneExpr(f.init!), type: f.type === undefined ? undefined : cloneTypeNode(f.type!), start: f.start, end: f.end });
        while (statics.length > 0) {
          const f = statics.shift()!;
          const start = f.init.start;
          const end = f.init.end;
          const giving: Stmt = { id: nextId(tables.ids), kind: "return", value: f.init, start, end };
          const made: Func & { comptime: "const"; owner: ClassType } = { id: nextId(tables.ids), kind: "function", async: false, generator: false, macro: false, typeParams: [], params: [], name: `const ${s.name}.${f.name}`, returnType: f.type, body: [giving], start: f.start, end: f.end, comptime: "const", owner: type };
          top.funcs.push(addBodyTo(tables, made));
        }
        continue;
      }
      // `declare const x: T;` and `declare let x: T;` name C globals, read and written inside
      // `unsafe`.
      if (s.kind === "declare" && s.body.kind === "let") {
        for (const d of s.body.declarations) {
          if (d.target.kind !== "ident") throw new CompileError("E1002", "a C global is declared by its name, as in 'declare let counter: i64;'", d.target.start, d.target.end);
          if (d.type === undefined) throw new CompileError("E1002", `the C global '${d.target.name}' needs its type written`, d.start, d.end);
          if (d.init !== undefined) throw new CompileError("E1002", `the C global '${d.target.name}' has the value C gives it; drop the '='`, d.init!.start, d.init!.end);
          tables.cGlobals.set(d.target.name, { type: cloneTypeNode(d.type!), mutable: s.body.keyword !== "const" });
        }
        continue;
      }
      // `declare function f(...): T;` names a C function, called inside `unsafe`.
      if (s.kind === "declare" && s.body.kind === "function" && !hasBody(s.body)) {
        // `...args: CVarArgs` last makes it variadic, its fixed parameters the ones before.
        const rest = s.body.params.findIndex((p) => p.rest);
        let params = s.body.params.map((p) => cloneParam(p));
        if (rest >= 0) {
          const p: Ref<Param> = s.body.params[rest as usize]!;
          let varargs = false;
          if (p.type !== undefined) {
            const written: Ref<TypeNode> = p.type!;
            varargs = written.kind === "ref" && written.name === "CVarArgs" && written.args.length === 0;
          }
          if (!varargs || rest !== (params.length as i64) - 1) throw new CompileError("E1002", "a C function's variadic arguments are written last, as '...args: CVarArgs'", p.start, p.end);
          params.pop();
        }
        const madeId = nextId(tables.ids);
        const declared = addBodyTo(tables, { ...s.body, params, id: madeId, body: [] });
        markForeign(tables, declared, undefined);
        if (rest >= 0) markVariadic(tables, declared);
        top.funcs.push(declared);
        continue;
      }
      // `export function f() {}` is an ordinary function, and in a library a C function too; an
      // exported macro is for other files.
      if (s.kind === "export" && s.body.kind === "function" && hasBody(s.body)) {
        if (s.body.macro) macroShape(s.body);
        let exported: BodyId;
        if (s.body.macro) exported = addBodyTo(tables, withBody({ ...s.body }));
        else {
          const madeId = nextId(tables.ids);
          exported = addBodyTo(tables, withBody({ ...s.body, id: madeId }));
          markExported(tables, exported);
        }
        if (s.body.macro) top.macroBodies.add(exported);
        top.funcs.push(exported);
        continue;
      }
      const declaration = unsupportedDeclaration(s);
      if (declaration !== undefined) throw declaration;
      if (s.kind === "empty") continue;
      // A top-level `const` is computed while compiling: comptime runs a function of no parameters
      // giving its value. A `comptime { }` block is a function giving nothing, run the same way.
      const none: TypeParam[] = [];
      const noParams: Param[] = [];
      const made = { kind: "function" as const, async: false, generator: false, macro: false, typeParams: none, params: noParams, start: s.start, end: s.end };
      if (s.kind === "let" && s.keyword === "const") {
        for (const d of s.declarations) {
          if (d.target.kind !== "ident") throw unsupported("destructuring top-level consts", d.target);
          if (["undefined", "console", "print"].includes(d.target.name)) throw new CompileError("E0407", `'${d.target.name}' already names something every program has; call the const something else`, d.target.start, d.target.end);
          if (d.init === undefined) throw new CompileError("E0404", "a top-level 'const' needs its value", d.start, d.end);
          // `const x = lazy(() => ...)`: the arrow is a function `lazy x`, which the first read of
          // `x` runs while the program runs, as Rust's LazyLock does.
          const lazyArrow = lazyInit(program, d.init);
          if (lazyArrow !== undefined) {
            if (lazyArrow.params.length > 0 || lazyArrow.typeParams.length > 0 || lazyArrow.async) throw new CompileError("E0801", "a lazy value's initializer takes no parameters, no type parameters and isn't async, as in 'lazy(() => load())'", lazyArrow.start, lazyArrow.end);
            let returnType = lazyArrow.returnType === undefined ? undefined : cloneTypeNode(lazyArrow.returnType!);
            if (d.type !== undefined) {
              const written: Ref<TypeNode> = d.type!;
              if (written.kind !== "ref" || written.name !== "Lazy" || written.args.length !== 1) throw new CompileError("E0101", "a lazy const's type is 'Lazy<T>', as in 'const config: Lazy<Config> = lazy(() => load())'", written.start, written.end);
              if (returnType === undefined) returnType = cloneTypeNode(written.args[0]!);
            }
            const lifted = arrowFunction(tables.ids, `lazy ${d.target.name}`, { ...lazyArrow, returnType }, { start: d.start, end: d.end });
            top.funcs.push(addBodyTo(tables, lifted));
            continue;
          }
          // An arrow held by a const is the function declaration it amounts to; the const's
          // written type is checked against it once its body is.
          if (d.init.kind === "arrow") {
            const generic = d.init.typeParams.some((p) => !isLifetime(p));
            const signature = signatureIn(program, d.type);
            const genericType = signature !== undefined && signature.typeParams.some((p) => !isLifetime(p));
            if (d.type !== undefined && (generic || genericType)) throw new CompileError("E0801", "a const holding a generic arrow takes its type from the arrow; drop the const's written type", d.type.start, d.type.end);
            const typed = typedBy({ ...d.init }, signature);
            const lifted = arrowFunction(tables.ids, d.target.name, typed, { start: d.start, end: d.end });
            const body = addBodyTo(tables, lifted);
            top.funcs.push(body);
            if (d.type !== undefined) top.typedArrows.push({ body, type: cloneTypeNode(d.type!), arrow: { start: d.init.start, end: d.init.end, throws: d.init.throws === undefined ? undefined : cloneTypeNode(d.init.throws!) }, name: d.target.name });
            continue;
          }
          const giving: Stmt = { id: nextId(tables.ids), kind: "return", value: cloneExpr(d.init), start: d.init.start, end: d.init.end };
          const constant: Func & { comptime: "const" } = { ...made, id: nextId(tables.ids), name: `const ${d.target.name}`, returnType: d.type === undefined ? undefined : cloneTypeNode(d.type!), body: [giving], start: d.start, end: d.end, comptime: "const" as const };
          top.funcs.push(addBodyTo(tables, constant));
        }
        continue;
      }
      if (s.kind === "comptime") {
        const block: Func & { comptime: "block" } = { ...made, id: nextId(tables.ids), name: `comptime ${s.start}`, returnType: undefined, body: [...s.body], comptime: "block" as const };
        top.funcs.push(addBodyTo(tables, block));
        continue;
      }
      if (s.kind === "let" && isUsing(s.keyword)) throw new CompileError("E0404", `a top-level '${s.keyword}' has no scope to end, so its value would never be disposed; declare it in the function that uses it`, s.start, s.end);
      if (s.kind === "let") throw new CompileError("E0404", "a top-level 'let' would be a global that changes; use 'const', whose value is computed while compiling, or a const holding an Atomic or a Lock", s.start, s.end);
      // Top-level code with side effects belongs in main(); the migration lint moves it there.
      if (s.kind !== "function") throw new CompileError("E0404", "only declarations are allowed at the top level; move this into main()", s.start, s.end);
      const rust = tables.rust.names.get(s);
      if (rust !== undefined) {
        const madeId = nextId(tables.ids);
        const foreign = addBodyTo(tables, { ...s, id: madeId, body: [] });
        const symbol = { ...rust };
        markForeign(tables, foreign, symbol);
        top.funcs.push(foreign);
        continue;
      }
      if (s.js !== undefined) {
        const madeId = nextId(tables.ids);
        const body = addBodyTo(tables, { ...s, id: madeId, body: [] });
        tables.jsBodies.set({ ...s }, body);
        top.funcs.push(body);
        continue;
      }
      if (!hasBody(s)) throw new CompileError("E0410", `'${s.name}' has no implementation; follow its overload signatures with a 'function ${s.name}' that has a body`, s.start, s.end);
      if (s.macro) macroShape(s);
      const declared = addBodyTo(tables, withBody({ ...s }));
      if (s.macro) top.macroBodies.add(declared);
      top.funcs.push(declared);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      recoverInto(top, e);
    }
  }
  return top;
}

// A declaration given its statements: one checked as having a body has them.
function withBody(d: Declared): Func {
  const body: Stmt[] = d.body !== undefined ? [...d.body!] : [];
  return { ...d, body };
}

/** @throws {CompileError} */
function declareEnumIn(tables: Mut<Tables>, top: Mut<TopLevel>, decls: Ref<Declarations>, e: Ref<Extract<Stmt, { kind: "enum" }>>): void {
  typeName(e.name, { start: e.start, end: e.end }, decls.aliases.has(e.name) || namedIn(top, decls, e.name));
  const declared = declareEnum(tables, e);
  top.enums.set(e.name, declared);
}

// A C or Rust function's body, which the program declares and doesn't write.
function markForeign(tables: Mut<Tables>, id: BodyId, rust: Body["rust"]): void {
  let record = tables.arenas.bodyMut(id);
  record.foreign = true;
  if (rust !== undefined) record.rust = rust;
}

function markVariadic(tables: Mut<Tables>, id: BodyId): void {
  let record = tables.arenas.bodyMut(id);
  record.variadic = true;
}

function markExported(tables: Mut<Tables>, id: BodyId): void {
  let record = tables.arenas.bodyMut(id);
  record.exported = true;
}

// A Rust type's handle, which no constructor of its own assigns.
function clearRequired(tables: Mut<Tables>, id: ClassId): void {
  let info = tables.arenas.classMut(id);
  info.required.clear();
}

function addBodyTo(tables: Mut<Tables>, f: Func): BodyId {
  return tables.arenas.addBody(f).bodyId;
}

// Whether a type of this name is declared so far.
function namedIn(top: Ref<TopLevel>, decls: Ref<Declarations>, name: string): boolean {
  return top.classes.has(name) || top.templates.has(name) || decls.interfaces.has(name) || top.enums.has(name);
}

/** @throws {CompileError} */
function recoverInto(top: Mut<TopLevel>, e: CompileError): void {
  if (e.code === "E0113") top.unending = true;
  for (const x of top.errors) if (x.start === e.start && x.end === e.end && x.message === e.message) return;
  top.errors.push(e);
}

// The parts of a function type a const's written type gives an arrow; a declared function's
// result type may be left unwritten.
type Signature = { typeParams: TypeParam[]; params: Param[]; returns: TypeNode | undefined; throws: TypeNode | undefined };

// The function type a const's written type is, through an alias taking no type parameters, or
// through `typeof` a top-level function or arrow const.
function signatureIn(program: Ref<Stmt[]>, type: Ref<TypeNode | undefined>): Signature | undefined {
  if (type === undefined) return undefined;
  if (type.kind === "query") {
    const target = identTypeName(type.target);
    return target !== undefined ? declaredSignatureIn(program, target) : undefined;
  }
  if (type.kind === "function") return signatureFrom(type.typeParams, type.params, type.returns, type.throws);
  if (type.kind !== "ref" || type.args.length > 0) return undefined;
  for (const s of program) {
    if (s.kind !== "typeAlias" || s.name !== type.name || s.typeParams.length > 0) continue;
    return functionSignature(s.type);
  }
  return undefined;
}

function identTypeName(t: Ref<TypeNode>): string | undefined {
  return t.kind === "ref" ? t.name : undefined;
}

function functionSignature(t: Ref<TypeNode>): Signature | undefined {
  return t.kind === "function" ? signatureFrom(t.typeParams, t.params, t.returns, t.throws) : undefined;
}

// The parameter, result and error types a top-level function or arrow const writes, for `typeof`.
function declaredSignatureIn(program: Ref<Stmt[]>, name: string): Signature | undefined {
  for (const s of program) {
    const found = s.kind === "export" ? signatureNamed(s.body, name) : signatureNamed(s, name);
    if (found !== undefined) return found;
  }
  return undefined;
}

// What `typeof name` reads in one statement: a function of that name, or a const of that name
// holding a function or an arrow.
function signatureNamed(d: Ref<Stmt>, name: string): Signature | undefined {
  if (d.kind === "function") return d.name === name ? signatureFrom(d.typeParams, d.params, d.returnType, d.throws) : undefined;
  if (d.kind !== "let" || d.keyword !== "const") return undefined;
  for (const x of d.declarations) {
    if (boundName(x.target) !== name) continue;
    return x.init === undefined ? undefined : valueSignature(x.init!);
  }
  return undefined;
}

function valueSignature(e: Ref<Expr>): Signature | undefined {
  if (e.kind === "arrow") return signatureFrom(e.typeParams, e.params, e.returnType, e.throws);
  if (e.kind === "function") return signatureFrom(e.typeParams, e.params, e.returnType, undefined);
  return undefined;
}

function boundName(p: Ref<Pattern>): string | undefined {
  return p.kind === "ident" ? p.name : undefined;
}

// A signature made of copies of a function type's or a declaration's parts.
function signatureFrom(typeParams: Ref<TypeParam[]>, params: Ref<Param[]>, returns: Ref<TypeNode | undefined>, throws: Ref<TypeNode | undefined>): Signature {
  let copied: TypeParam[] = [];
  for (const p of typeParams) copied.push(cloneTypeParam(p));
  return { typeParams: copied, params: cloneParams(params), returns: returns !== undefined ? cloneTypeNode(returns) : undefined, throws: throws !== undefined ? cloneTypeNode(throws) : undefined };
}

/** @throws {CompileError} */
function checkAll(compilation: Compilation, written: Stmt[], exportsToC: Set<string> | false, macros: boolean, module: boolean): { checked: Checked; parts: CheckerParts } {
  let tables = newTables(compilation);
  let decls = newDeclarations();
  let program: Stmt[] = [];
  let top: TopLevel | undefined = undefined;
  try {
    program = lowered(tables, written, exportsToC !== false);
    top = declareTop(tables, program, decls);
  } catch (e) {
    throw e instanceof CompileError ? named(e, copyNames(tables.names)) : e;
  }
  let checker = new Checker(tables, program, top!, decls, exportsToC, macros, module);
  let outcome: { instances: InstanceId[]; warnings: CompileError[] } | undefined = undefined;
  try {
    checker.prepare();
    outcome = checker.run();
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let failure = named(e, copyNames(checker.tables.names));
    if (checker.tables.session.borrows !== undefined) failure.borrows = checker.tables.session.borrows.map((b) => ({ ...b }));
    throw failure;
  }
  const { instances, warnings } = outcome!;
  let taken = checkerApart(checker);
  return { checked: { instances, tables: taken.tables, warnings }, parts: taken.parts };
}

// A kept check given bodies read again, each its function's or member's new statements: each put
// in place of what it held and checked again, every instance of it too, then what they ask for,
// and the program's results gathered again. Gives why it can't be instead, when a body is new or
// overloaded or lifts a generic function; the kept check is spent then, and the build starts
// afresh.
/** @throws {CompileError} */
export function recheckKept(checked: Checked, parts: CheckerParts, bodies: Replaced[]): { checked: Checked; parts: CheckerParts; fallback: string | undefined; rechecked: Set<InstanceId> } {
  let checker = Checker.resumed(checked.tables, parts);
  const fallback = checker.recheck(bodies);
  if (fallback !== undefined) {
    let spent = checkerApart(checker);
    return { checked: { instances: [], tables: spent.tables, warnings: [] }, parts: spent.parts, fallback, rechecked: new Set<InstanceId>() };
  }
  let outcome: { instances: InstanceId[]; warnings: CompileError[] } | undefined = undefined;
  try {
    outcome = checker.finish();
  } catch (e) {
    throw e instanceof CompileError ? named(e, copyNames(checker.tables.names)) : e;
  }
  const { instances, warnings } = outcome!;
  const rechecked = checker.rechecked;
  checker.rechecked = new Set<InstanceId>();
  let taken = checkerApart(checker);
  let renamed: CompileError[] = [];
  let found = warnings;
  while (found.length > 0) renamed.push(named(found.shift()!, copyNames(taken.tables.names)));
  return { checked: { instances, tables: taken.tables, warnings: renamed }, parts: taken.parts, fallback: undefined, rechecked };
}

// What a checker holds besides its tables: what the next check of the same program starts from.
export type CheckerParts = { library: boolean; takenInC: Set<string>; macros: boolean; module: boolean; program: Stmt[]; funcs: BodyId[]; macroBodies: Set<BodyId>; typedArrows: { body: BodyId; type: TypeNode; arrow: Span & { throws?: TypeNode }; name: string }[]; classes: Map<string, ClassId>; templates: Map<string, ClassNode & { name: string }>; decls: Declarations; enums: Map<string, EnumInfo>; byName: Map<string, BodyId>; main: BodyId | undefined; assuming: Set<string>; registryState: RegistryState; genericClassesState: GenericClassesState; resolverState: ResolverState; beingChecked: InstanceId | undefined; done: Set<InstanceId>; rustTypes: Map<string, string>; views: Map<InstanceId, Type>; demands: NodeMap<Stmt, Integer>; candidates: Map<LocalId, Stmt>; demanded: usize; instancingState: InstancingState; querying: Set<string>; placeholders: NodeMap<Expr, Type>; broken: NodeSet<Stmt>; continued: NodeSet<Stmt>; exhaustive: NodeSet<Stmt>; inProgress: Set<InstanceId>; nextLocal: usize; closures: InstanceId[]; closureBodies: TypeMap<ClosureType, InstanceId>; errors: CompileError[]; unending: boolean; claimErrors: CompileError[]; refused: Refused[]; tryCallees: [CompileError, BodyId[]][]; failed: Map<BodyId, CompileError>; declaredClasses: Set<ClassId> };

// A finished checker taken apart into its tables, which codegen takes, and the rest.
function checkerApart(c: Checker): { tables: Tables; parts: CheckerParts } {
  return { tables: c.tables, parts: { library: c.library, takenInC: c.takenInC, macros: c.macros, module: c.module, program: c.program, funcs: c.funcs, macroBodies: c.macroBodies, typedArrows: c.typedArrows, classes: c.classes, templates: c.templates, decls: c.decls, enums: c.enums, byName: c.byName, main: c.main, assuming: c.assuming, registryState: c.registryState, genericClassesState: c.genericClassesState, resolverState: c.resolverState, beingChecked: c.beingChecked, done: c.done, rustTypes: c.rustTypes, views: c.views, demands: c.demands, candidates: c.candidates, demanded: c.demanded, instancingState: c.instancingState, querying: c.querying, placeholders: c.placeholders, broken: c.broken, continued: c.continued, exhaustive: c.exhaustive, inProgress: c.inProgress, nextLocal: c.nextLocal, closures: c.closures, closureBodies: c.closureBodies, errors: c.errors, unending: c.unending, claimErrors: c.claimErrors, refused: c.refused, tryCallees: c.tryCallees, failed: c.failed, declaredClasses: c.declaredClasses } };
}

class Checker implements RegistryHost, GenericClassesHost, InstancingHost, ResolverHost, EnumHost {
  library: boolean;
  // The C names a library's exports can't take.
  takenInC: Set<string>;
  macros: boolean;
  module: boolean;
  tables: Tables;
  program: Stmt[];
  funcs: BodyId[];
  // The functions that are macros, compiled only where macros are checked to run.
  macroBodies: Set<BodyId>;
  // Arrows held by consts with a written type, checked against it.
  typedArrows: { body: BodyId; type: TypeNode; arrow: Span & { throws?: TypeNode }; name: string }[];
  classes: Map<string, ClassId>;
  // Generic classes, declared again for each set of type arguments they are used with.
  templates: Map<string, ClassNode & { name: string }>;
  // The program's aliases, interfaces and lifetimes, which nothing changes once declared.
  decls: Declarations;
  enums: Map<string, EnumInfo>;
  byName: Map<string, BodyId>;
  main: BodyId | undefined;
  // The pairs of a type and an interface being checked, each taken as satisfied while it is.
  assuming: Set<string>;
  registryState: RegistryState;
  genericClassesState: GenericClassesState;
  resolverState: ResolverState;
  // The instance being checked, which new instantiations count their depth from.
  beingChecked: InstanceId | undefined;
  done: Set<InstanceId>;
  // Each Rust function's types, by its shim symbol, as first declared.
  rustTypes: Map<string, string>;
  // Each concrete instance's return type as its own body saw it, before lowering.
  views: Map<InstanceId, Type>;
  // Each unannotated `let` of integer literals a use needs as another integer type, as Rust
  // infers it, and the variables still open to that in the pass being checked.
  demands: NodeMap<Stmt, Integer>;
  candidates: Map<LocalId, Stmt>;
  // How many new demands the body being checked made itself, not counting its callees'.
  demanded: usize;
  instancingState: InstancingState;
  querying: Set<string>;
  // Whether a generic function's definition is being checked, where a type computed per instance
  // is refused rather than stood in for.
  definingGeneric: boolean;
  // Whether that definition's check met such a type in a statement it went on past.
  perInstanceSeen: boolean;
  // A generic definition's placeholder for each comptime argument, one per argument.
  placeholders: NodeMap<Expr, Type>;
  // The targets some `break` leaves, and the loops some `continue` repeats.
  broken: NodeSet<Stmt>;
  continued: NodeSet<Stmt>;
  // The switches whose cases cover every value of what they test, and the expression statements
  // giving `never`: those control never passes.
  exhaustive: NodeSet<Stmt>;
  inProgress: Set<InstanceId>;
  nextLocal: usize;
  // Every closure's instance, and the instance each closure type calls.
  closures: InstanceId[];
  closureBodies: TypeMap<ClosureType, InstanceId>;
  // For each function, the sets of parameters whose closures its body only calls, in the order
  // first seen; and, under `lenderKey`, the checked instance a later one differing only in those
  // closures takes its check from. Kept apart so recording an instance writes one entry rather
  // than copying every one recorded before.
  lenders: Map<BodyId, usize[][]>;
  lentBy: Map<string, InstanceId>;
  // Set by FISH_VERIFY_SHARED_CHECKS=1: an instance that would take another's check is checked
  // from the start as well, and the build stops where the two differ.
  verifyLent: boolean;
  // Each declaration and body is checked on its own, so one mistake doesn't hide the next; the
  // errors are reported together. A bad signature, or a failed body whose result another needs,
  // is met again from every body that uses it, and is reported once.
  errors: CompileError[] = [];
  // Instances that never stop growing would be queued without end once their error is recovered.
  unending = false;
  // Errors a recorded mistake makes elsewhere: a use repeating why a class's `implements` claim
  // was refused, or a `try` that can't throw only because a function it calls failed before its
  // throws were known.
  claimErrors: CompileError[] = [];
  refused: Refused[] = [];
  // Each such `try`'s error, with the bodies its block calls.
  tryCallees: [CompileError, BodyId[]][] = [];
  // The error each failed body's check gave, which a call of it gives again rather than another.
  failed = new Map<BodyId, CompileError>();
  // The instances the last `recheck` checked again, which codegen emits again.
  rechecked = new Set<InstanceId>();
  // Whether this check resumed a kept one, whose instances may include ones nothing asks for now.
  resumedCheck = false;
  // The class whose members are being checked at their definitions, outside any instance's check.
  settling: ClassId | undefined = undefined;
  // The classes as declared, and generic classes' definitions, before any body is checked.
  declaredClasses = new Set<ClassId>();

  constructor(tables: Tables, program: Stmt[], top: TopLevel, decls: Declarations, exportsToC: Set<string> | false, macros: boolean, module: boolean) {
    this.tables = tables;
    this.decls = decls;
    this.library = exportsToC !== false;
    this.takenInC = exportsToC !== false ? exportsToC : new Set<string>();
    this.macros = macros;
    this.module = module;
    this.program = program;
    this.funcs = top.funcs;
    this.macroBodies = top.macroBodies;
    this.typedArrows = top.typedArrows;
    this.classes = top.classes;
    this.templates = top.templates;
    this.enums = top.enums;
    this.errors = top.errors;
    this.unending = top.unending;
    this.byName = new Map<string, BodyId>();
    this.main = undefined;
    this.beingChecked = undefined;
    this.assuming = new Set<string>();
    this.registryState = new RegistryState();
    this.genericClassesState = new GenericClassesState();
    this.resolverState = new ResolverState();
    this.done = new Set<InstanceId>();
    this.rustTypes = new Map<string, string>();
    this.views = new Map<InstanceId, Type>();
    this.demands = new NodeMap<Stmt, Integer>();
    this.candidates = new Map<LocalId, Stmt>();
    this.demanded = 0;
    this.instancingState = new InstancingState();
    this.querying = new Set<string>();
    this.placeholders = new NodeMap<Expr, Type>();
    this.definingGeneric = false;
    this.perInstanceSeen = false;
    this.broken = new NodeSet<Stmt>();
    this.continued = new NodeSet<Stmt>();
    this.exhaustive = new NodeSet<Stmt>();
    this.inProgress = new Set<InstanceId>();
    this.nextLocal = 0;
    this.closures = [];
    this.closureBodies = new TypeMap<ClosureType, InstanceId>();
    this.lenders = new Map<BodyId, usize[][]>();
    this.lentBy = new Map<string, InstanceId>();
    this.verifyLent = (process.env.FISH_VERIFY_SHARED_CHECKS ?? "") === "1";
  }

  // A checker put back together from a finished one's tables and parts, to check again.
  static resumed(tables: Tables, p: CheckerParts): Checker {
    const top: TopLevel = { classes: p.classes, templates: p.templates, enums: p.enums, funcs: p.funcs, macroBodies: p.macroBodies, typedArrows: p.typedArrows, errors: p.errors, unending: p.unending };
    let c = new Checker(tables, p.program, top, p.decls, false, p.macros, p.module);
    c.library = p.library;
    c.takenInC = p.takenInC;
    c.byName = p.byName;
    c.main = p.main;
    c.assuming = p.assuming;
    c.registryState = p.registryState;
    c.genericClassesState = p.genericClassesState;
    c.resolverState = p.resolverState;
    c.beingChecked = p.beingChecked;
    c.done = p.done;
    c.rustTypes = p.rustTypes;
    c.views = p.views;
    c.demands = p.demands;
    c.candidates = p.candidates;
    c.demanded = p.demanded;
    c.instancingState = p.instancingState;
    c.querying = p.querying;
    c.placeholders = p.placeholders;
    c.broken = p.broken;
    c.continued = p.continued;
    c.exhaustive = p.exhaustive;
    c.inProgress = p.inProgress;
    c.nextLocal = p.nextLocal;
    c.closures = p.closures;
    c.closureBodies = p.closureBodies;
    c.claimErrors = p.claimErrors;
    c.refused = p.refused;
    c.tryCallees = p.tryCallees;
    c.failed = p.failed;
    c.declaredClasses = p.declaredClasses;
    return c;
  }

  // Ownership inference, before any body is checked, so each body and each call of it sees an
  // inferred parameter as if its `Ref` or `Mut` were written.
  /** @throws {CompileError} */
  private inferBorrows(this: Mut<this>): void {
    let found: Candidate[] = [];
    for (const id of [...this.funcs]) {
      const c = this.borrowCandidate(id);
      if (c !== undefined) found.push(c);
    }
    if (found.length === 0) return;
    const modes = inferModes(this.tables.typing, this.program, found);
    for (const c of found) {
      const id = this.byName.get(c.name);
      if (id === undefined) continue;
      for (const slot of c.slots) {
        const mode = modes.get(slotKey(c.name, slot.index));
        if (mode !== undefined) this.lendParam(id, slot.index, mode);
      }
    }
    this.instancingState.inferredBorrows = modesText(modes);
    this.instancingState.borrowCandidates = found;
  }

  // A function's parameters ownership inference may decide, with their types as written; none
  // for a function whose signature already holds a reference, or one a check has already met.
  /** @throws {CompileError} */
  private borrowCandidate(this: Mut<this>, id: BodyId): Candidate | undefined {
    const f = cloneSignature(this.tables.arenas.bodyOf(id));
    if (!inferable(f) || this.macroBodies.has(id) || this.instancingState.implicits.has(id) || this.instancingState.instances.has(id)) return undefined;
    if (this.tables.published !== undefined && this.tables.published!.has(f.name)) return undefined;
    if (f.start >= STD_BASE || stdModuleAt(this.tables.files, f.start) !== undefined) return undefined;
    let slots: Slot[] = [];
    try {
      if (f.returnType !== undefined) {
        const returned = this.resolveSigned(id, new Map<string, Type>(), f.returnType!);
        if (this.tables.typing.holdsRef(returned)) return undefined;
      }
      for (let i: usize = 0; i < f.params.length; i++) {
        const p: Ref<Param> = f.params[i]!;
        if (p.type === undefined) continue;
        const t = this.resolveSigned(id, new Map<string, Type>(), p.type!);
        if (this.tables.typing.holdsRef(t)) return undefined;
        if (!plainParam(p) || this.tables.defaulted.has(p) || !lendable(this.tables.typing, t) || p.pattern.kind !== "ident") continue;
        const written: Ref<TypeNode> = p.type!;
        const cls = this.tables.typing.kindOf(t) === "class" && written.kind === "ref" && written.args.length === 0 ? written.name : undefined;
        slots.push(cls !== undefined ? { index: i, name: p.pattern.name, type: t, cls } : { index: i, name: p.pattern.name, type: t });
      }
    } catch (e) {
      if (e instanceof CompileError) return undefined;
      throw e;
    }
    return slots.length > 0 ? { name: f.name, slots } : undefined;
  }

  // Writes a parameter's inferred reference around its written type.
  private lendParam(this: Mut<this>, id: BodyId, i: usize, mode: Mode): void {
    const written = cloneTypeNode(this.tables.arenas.bodyOf(id).params[i]!.type!);
    const madeId = nextId(this.tables.ids);
    const start = written.start;
    const end = written.end;
    let body = this.tables.arenas.bodyMut(id);
    body.params[i]!.type = { kind: "ref", name: mode === "mut" ? "Mut" : "Ref", args: [written], start, end, id: madeId };
  }

  // Why the edited bodies can't be rechecked alone because what ownership inference decides
  // may change with them: a function it may decide has a new signature, or the edited program
  // infers differently. The program is brought up to date with the bodies to infer again.
  private borrowsAfter(this: Mut<this>, replaced: Ref<Replaced[]>): string | undefined {
    for (const r of replaced) {
      if (r.func === undefined) continue;
      const f: Ref<Declared> = r.func!;
      if (this.tables.published !== undefined && this.tables.published!.has(f.name)) continue;
      // Only a function inference took up, or one whose parameters it could now lend, may change.
      const id = this.byName.get(r.name);
      const was = this.instancingState.borrowCandidates.some((c) => c.name === r.name);
      if (was || id === undefined || f.params.some((p) => p.type !== undefined && this.mayLend(id!, p.type!))) return "a function whose parameters' borrows may be inferred has a new signature";
    }
    if (this.instancingState.borrowCandidates.length === 0) return undefined;
    for (const r of replaced) if (!this.programWith(r)) return "an exported function's body changed";
    const modes = inferModes(this.tables.typing, this.program, this.instancingState.borrowCandidates);
    return modesText(modes) !== this.instancingState.inferredBorrows ? "the edit changes which parameters are inferred to be borrowed" : undefined;
  }

  // Whether a parameter written as `t` is one inference could lend: no written reference, and a
  // type it lends, or one that doesn't resolve, which a check afresh reports.
  private mayLend(this: Mut<this>, id: BodyId, t: Ref<TypeNode>): boolean {
    if (writtenRef(t)) return false;
    let resolved: Type = "i64";
    try {
      resolved = this.resolveSigned(id, new Map<string, Type>(), t);
    } catch (_e) {
      // Resolving throws only a CompileError.
      return true;
    }
    return lendable(this.tables.typing, resolved);
  }

  // Puts a body read again in place in the program's own statements, or says it can't: an
  // exported function's is wrapped in its export.
  private programWith(this: Mut<this>, r: Ref<Replaced>): boolean {
    let statements: Stmt[] = [];
    if (r.func === undefined) statements = cloneStmts(r.statements);
    else if (r.func!.body !== undefined) statements = cloneStmts(r.func!.body!);
    for (let i: usize = 0; i < this.program.length; i++) {
      let s: Mut<Stmt> = this.program[i]!;
      if (r.owner === undefined && s.kind === "export" && s.body.kind === "function" && s.body.name === r.name) return false;
      if (r.owner === undefined && s.kind === "function" && s.name === r.name) s.body = cloneStmts(statements);
      if (r.owner !== undefined && s.kind === "class" && s.name === r.owner) membersWith(s.members, r.name, statements);
    }
    return true;
  }

  // Puts each body read again in place of what it held, in every class and copy that holds it,
  // and checks again every instance of each, then what they ask for; gives why it can't, before
  // changing anything.
  /** @throws {CompileError} */
  recheck(this: Mut<this>, given: Replaced[]): string | undefined {
    let replaced = given;
    let targets: BodyId[][] = [];
    for (const r of replaced) {
      let ids: BodyId[] = [];
      if (r.owner === undefined) {
        const id = this.byName.get(r.name);
        if (id === undefined) return "a function is new";
        const was = this.tables.arenas.bodyOf(id);
        if (was.signature === true || was.overloads !== undefined || was.closure !== undefined || was.js !== undefined || was.foreign === true) return "a function is overloaded or not Fish";
        // A generic function's instances are told apart by its type parameters' names.
        const params: Ref<TypeParam[] | undefined> = was.typeParams;
        const oldNames = params !== undefined ? params!.map((p) => p.name).join(",") : "";
        if (r.func !== undefined && oldNames !== r.func!.typeParams.map((p) => p.name).join(",")) return "a function's type parameters changed";
        ids.push(id);
      } else {
        for (let c: usize = 1; c <= this.tables.arenas.classCount(); c++) {
          const info = this.tables.arenas.classOf(c as ClassId);
          if (info.node.name !== r.owner) continue;
          const id = memberBody(info, r.name);
          if (id !== undefined && !ids.includes(id)) ids.push(id);
        }
        if (ids.length === 0) return "a member is new";
      }
      // A template's copies in concrete classes and a base's in the classes extending it.
      for (let c: usize = 1; c <= this.tables.arenas.classCount(); c++) {
        for (const [from, to] of this.tables.arenas.classOf(c as ClassId).copies) if (ids.includes(from) && !ids.includes(to)) ids.push(to);
      }
      for (let b: usize = 1; b <= this.tables.arenas.bodyCount(); b++) {
        const copied = this.tables.arenas.bodyOf(b as BodyId).copyOf;
        if (copied !== undefined && ids.includes(copied) && !ids.includes(b as BodyId)) ids.push(b as BodyId);
      }
      for (const id of ids) {
        const was = this.tables.arenas.bodyOf(id);
        for (const k of this.tables.liftedFunctions.keys()) if (k.start >= was.start && k.end <= was.end) return "a body lifted a generic function";
      }
      targets.push(ids);
    }
    const borrows = this.borrowsAfter(replaced);
    if (borrows !== undefined) return borrows;
    let again: InstanceId[] = [];
    let named = new Set<string>();
    let at: usize = 0;
    while (replaced.length > 0) {
      let r = replaced.shift()!;
      const ids: Ref<BodyId[]> = targets[at]!;
      at++;
      if (r.func !== undefined) {
        // A signature read again: the function is in place of its whole body, and every body that
        // names it is checked again too.
        let f = r.func!;
        const id = ids[0]!;
        let body = this.tables.arenas.bodyMut(id);
        body.start = f.start;
        body.end = f.end;
        body.params = f.params;
        body.returnType = f.returnType;
        body.throws = f.throws;
        if (body.typeParams !== undefined) body.typeParams = f.typeParams;
        if (f.body !== undefined) body.body = f.body!;
        this.failed.delete(id);
        named.add(r.name);
        for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) if (this.tables.arenas.instanceOf(i as InstanceId).body === id) again.push(i as InstanceId);
        continue;
      }
      for (const id of ids) {
        let body = this.tables.arenas.bodyMut(id);
        body.body = cloneStmts(r.statements);
        this.failed.delete(id);
        for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) if (this.tables.arenas.instanceOf(i as InstanceId).body === id) again.push(i as InstanceId);
      }
      // A generic class's later instances are declared from its node, so it reads the new body.
      if (r.owner !== undefined) {
        for (let c: usize = 1; c <= this.tables.arenas.classCount(); c++) {
          if (this.tables.arenas.classOf(c as ClassId).node.name !== r.owner) continue;
          let info = this.tables.arenas.classMut(c as ClassId);
          memberWithBody(info.node, r.name, r.statements);
        }
        const template = this.templates.get(r.owner!);
        if (template !== undefined) {
          let node = { ...template! };
          memberWithBody(node, r.name, r.statements);
          this.templates.set(r.owner!, node);
        }
      }
    }
    if (named.size > 0) {
      for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
        const x = this.tables.arenas.instanceOf(i as InstanceId);
        if (x.retired === true || again.includes(i as InstanceId)) continue;
        const b = this.tables.arenas.bodyOf(x.body);
        if (!holdsNode({ of: "stmts", node: b.body }, (n) => n.of === "expr" && n.node.kind === "ident" && named.has(n.node.name))) continue;
        // A closure is checked within the body it is written in, which sees what it captures.
        const root = this.outermost(i as InstanceId);
        if (!again.includes(root)) again.push(root);
      }
    }
    // An instance whose results changed is checked again in every caller that read them, and so on
    // until none changes.
    let done = new Set<InstanceId>();
    let round = again;
    while (round.length > 0) {
      let before = new Map<InstanceId, string>();
      for (let k: usize = 0; k < round.length; k++) before.set(round[k]!, this.resultsOf(round[k]!));
      for (let k: usize = 0; k < round.length; k++) {
        this.forget(round[k]!);
        this.forgetRequests(round[k]!);
        done.add(round[k]!);
      }
      for (let k: usize = 0; k < round.length; k++) {
        const i = round[k]!;
        try {
          this.checkBody(i);
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          this.recover(e);
        }
      }
      this.drain();
      let changed = new Set<InstanceId>();
      for (const [i, was] of before) if (this.resultsOf(i) !== was) changed.add(i);
      let next: InstanceId[] = [];
      if (changed.size > 0) {
        for (let c: usize = 1; c <= this.tables.arenas.instanceCount(); c++) {
          const caller = c as InstanceId;
          if (done.has(caller)) continue;
          if (!this.readsAny(caller, changed)) continue;
          const root = this.outermost(caller);
          if (!done.has(root) && !next.includes(root)) next.push(root);
        }
      }
      round = next;
    }
    this.rechecked = done;
    this.resumedCheck = true;
    return undefined;
  }

  // Drops what an instance and the closures written in it asked for, before it is checked again.
  private forgetRequests(this: Mut<this>, id: InstanceId): void {
    let from: usize[] = [];
    let to: usize[] = [];
    const state: Ref<InstancingState> = this.instancingState;
    for (let k: usize = 0; k < state.requestFrom.length; k++) {
      const asker = state.requestFrom[k]!;
      if (asker !== 0 && asker < CLASS_ASKER && this.outermost(asker as InstanceId) === id) continue;
      from.push(asker);
      to.push(state.requestTo[k]!);
    }
    this.instancingState.requestFrom = from;
    this.instancingState.requestTo = to;
  }

  // The instances the program's roots reach through what each asked for, closures through the
  // instance they are written in.
  private instancesReached(): Set<InstanceId> {
    let asked = new Map<usize, usize[]>();
    const state: Ref<InstancingState> = this.instancingState;
    for (let k: usize = 0; k < state.requestFrom.length; k++) {
      const asker = state.requestFrom[k]!;
      let list: usize[] = asked.has(asker) ? asked.get(asker)! : [];
      list.push(state.requestTo[k]!);
      asked.set(asker, list);
    }
    for (const c of this.closures) {
      const parent = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(c)).closure!.parent as usize;
      let list: usize[] = asked.has(parent) ? asked.get(parent)! : [];
      list.push(c as usize);
      asked.set(parent, list);
    }
    let seen = new Set<InstanceId>();
    let stack: usize[] = [0];
    while (stack.length > 0) {
      const at = stack.pop()!;
      const next = asked.get(at);
      if (next === undefined) continue;
      for (const n of next) {
        if (seen.has(n as InstanceId)) continue;
        seen.add(n as InstanceId);
        stack.push(n);
      }
    }
    return seen;
  }

  // The instance a closure is written in, through every closure around it; an instance that isn't
  // a closure's is its own.
  private outermost(id: InstanceId): InstanceId {
    let at = id;
    for (;;) {
      const closure = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(at)).closure;
      if (closure === undefined) return at;
      at = closure.parent;
    }
  }

  // Whether a live instance calls, or sets through, any of `callees`.
  private readsAny(caller: InstanceId, callees: Ref<Set<InstanceId>>): boolean {
    const x = this.tables.arenas.instanceOf(caller);
    if (x.retired === true) return false;
    for (const callee of x.calls.values()) if (callees.has(callee)) return true;
    for (const callee of x.setters.values()) if (callees.has(callee)) return true;
    return false;
  }

  // What a caller reads of an instance's check, as one text to compare: what it gives and throws,
  // the types its parameters keep their brands as, and whether it keeps what it borrows. Locals
  // and nodes are numbered anew by each check, so none is compared.
  private resultsOf(id: InstanceId): string {
    const x = this.tables.arenas.instanceOf(id);
    const key = (t: Type) => (typeof t === "string" ? t : `${idOf(t)}`);
    const branded = x.branded !== undefined ? `${key(x.branded!.returns)}:${[...x.branded!.params.values()].map((t) => key(t)).join(",")}` : "";
    return `${key(x.returns)}|${branded}|${x.throws !== undefined ? key(x.throws!) : ""}|${x.keeps === undefined ? "" : x.keeps ? "keeps" : "lends"}`;
  }


  // Names the program's functions and finds `main`, before any body is checked.
  /** @throws {CompileError} */
  prepare(this: Mut<this>): void {
    for (const id of [...this.funcs]) {
      const f = this.tables.arenas.bodyOf(id);
      try {
        // A tag takes its strings, then its values as a rest parameter.
        const tag = f.params.length === 2 && tagStrings(f.params[0]) && f.params[1]!.rest;
        if (!tag && f.params.length === 2 && f.params[1]!.rest && (f.params[0]!.comptime || refNamed(f.params[0]!.type, "TemplateStringsArray"))) {
          const strings: Ref<Param> = f.params[0]!;
          throw new CompileError("E1107", `'${f.name}' can't be a tag: its first parameter has to be 'comptime strings: TemplateStringsArray', so the template's text is known while compiling; tags that run on the text at run time aren't supported yet`, strings.start, strings.end);
        } else if (!tag && f.params.length > 0 && f.params[0]!.comptime && f.params[f.params.length - 1]!.rest) {
          const rest: Ref<Param> = f.params[f.params.length - 1]!;
          throw new CompileError("E1102", "a function with comptime parameters can't take a rest parameter yet, unless it is a tag, whose values follow its strings, as in 'comptime strings: TemplateStringsArray, ...values: T[]'", rest.start, rest.end);
        }
        const named = f.name.startsWith("const ") ? f.name.slice("const ".length as i64) : f.name.startsWith("lazy ") ? f.name.slice("lazy ".length as i64) : f.name;
        if (this.byName.has(f.name) || this.byName.has(named) || this.byName.has(`const ${named}`) || this.byName.has(`lazy ${named}`) || this.classes.has(named) || this.templates.has(named) || this.enums.has(named)) throw new CompileError("E0402", `'${named}' is already defined`, f.start, f.end);
        this.byName.set(f.name, f.bodyId);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.recover(e);
      }
    }
    // Overloads are lowered on the tree, where an implementation lists its signatures' names;
    // as a body it names them by id.
    for (const id of [...this.funcs]) {
      const names = this.tables.arenas.bodyOf(id).overloadNames;
      if (names === undefined) continue;
      let ids: BodyId[] = [];
      for (const w of names) ids.push(this.byName.get(w)!);
      let body = this.tables.arenas.bodyMut(id);
      body.overloads = ids;
    }
    // A body using a declaration that failed would only say it can't find it.
    this.stopOnErrors();
    this.main = this.byName.get("main");
    if (this.main === undefined && !this.library && !this.macros && !this.module) throw new CompileError("E0405", "no main() function; execution starts there", 0, 0);
    for (const c of [...this.classes.values()]) this.registry().register(c);
  }

  // Checks a method changing an object that holds references, unless it is being checked or
  // its check failed, so whether its body keeps what it is lent is known; a failed check is
  // reported where the method itself is checked.
  /** @throws {CompileError} */
  keepsKnown(this: Mut<this>, target: InstanceId, caller: InstanceId) {
    const callee = this.tables.arenas.instanceOf(target);
    // Reading an assumption still open is recorded too, since it may yet turn out wrong.
    const open = this.inProgress.has(target) && callee.keeps !== true;
    if (!open && (callee.keeps !== undefined || this.done.has(target))) return;
    const f = bodyOf(this.tables.arenas, callee);
    const bodyId = f.bodyId;
    if (f.self === undefined || !f.self.mutable || f.self.constructor === true || !this.tables.typing.holdsRef(f.self.type)) return;
    if (this.failed.has(bodyId)) return;
    // One still being checked, as a body calling itself is, is taken to keep nothing, which its
    // own move check then holds it to.
    if (this.inProgress.has(target)) {
      let held = this.tables.arenas.instanceMut(target);
      held.keeps = false;
      if (held.keepsAssumedBy !== undefined) held.keepsAssumedBy.add(caller);
      else {
        let assumed = new Set<InstanceId>();
        assumed.add(caller);
        held.keepsAssumedBy = assumed;
      }
      return;
    }
    try {
      this.checkBody(target);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      // Checked early here, out of its turn, it is checked again in its turn, which reports why.
      this.failed.delete(bodyId);
    }
  }

  // Whether a class, class template, interface or enum has a name.
  typeNamed(name: string): boolean {
    return this.classes.has(name) || this.templates.has(name) || this.decls.interfaces.has(name) || this.enums.has(name);
  }

  /** @throws {CompileError} */
  // A generic function whose definition needs a type only each instance can compute: what its
  // definition's check reported is dropped, its recorded failure with it, and each call's instance
  // is checked instead.
  private perInstanceOnly(this: Mut<this>, id: BodyId, reported: usize): void {
    this.errors.splice(reported as i64);
    this.failed.delete(id);
    this.perInstanceSeen = false;
    // Its definition's own instance, left queued by a signature that failed before its body was
    // checked, stands for no call; checked with its placeholders, it would fail the same way.
    this.instancingState.perInstance.add(id);
    if (this.tables.arenas.bodyOf(id).owner !== undefined) this.instancingState.perInstanceMembers.add(this.tables.arenas.bodyOf(id).start);
    const made = this.instancingState.definitions.get(id);
    if (made !== undefined) this.instancingState.pending = this.instancingState.pending.filter((p) => p !== made);
  }

  recover(this: Mut<this>, e: CompileError): void {
    const checking = this.beingChecked;
    const placeholder = checking !== undefined && !this.tables.arenas.instanceOf(checking).concrete;
    if ((this.definingGeneric || placeholder) && perInstance(e)) {
      this.perInstanceSeen = true;
      return;
    }
    if (e.code === "E0113") this.unending = true;
    for (const x of this.errors) if (x.start === e.start && x.end === e.end && x.message === e.message) return;
    this.errors.push(e);
  }

  // A callee only accounts for a `try` when its failure is reported itself: a recursive function's
  // failure may be that very `try`'s.
  private followsOn(e: Ref<CompileError>): boolean {
    let claimed = false;
    for (const x of this.claimErrors) if (sameError(x, e)) claimed = true;
    if (!claimed) {
      for (const r of this.refused) if (e.message.includes(`'${r.type}'`) && e.message.includes(`'${r.trait}'`) && e.message.includes(r.reason)) return true;
    }
    for (const [x, callees] of this.tryCallees) {
      if (!sameError(x, e)) continue;
      for (const b of callees) {
        const failure = this.failed.get(b);
        if (failure === undefined || this.tables.arenas.bodyOf(b).throws !== undefined) continue;
        let tried = false;
        for (const [y] of this.tryCallees) if (sameError(y, failure)) tried = true;
        if (!tried) return true;
      }
      return false;
    }
    return false;
  }

  /** @throws {CompileError} */
  stopOnErrors(this: Mut<this>): void {
    let held: CompileError[] = [];
    let rest: CompileError[] = [];
    while (this.errors.length > 0) {
      const e = this.errors.shift()!;
      if (this.followsOn(e)) rest.push(e);
      else held.push(e);
    }
    // Errors are never all held back, or a program that failed would build.
    let reported = held.length > 0 ? held : rest;
    if (reported.length === 1) throw reported.shift()!;
    if (reported.length > 1) {
      reported.sort((a, b) => (a.start !== b.start ? (a.start < b.start ? -1 : 1) : a.end < b.end ? -1 : a.end > b.end ? 1 : 0));
      throw compileErrors(reported);
    }
  }

  // The error a body's check failed with, when it did.
  failure(f: Ref<Body>): CompileError | undefined {
    return this.failed.get(f.bodyId);
  }

  // The modules that call back into the checker, each made over it where it is used; what
  // they keep between uses is the checker's.
  registry(this: Mut<this>): Registry<Checker> {
    return new Registry(this);
  }

  genericClasses(this: Mut<this>): GenericClasses<Checker> {
    return new GenericClasses(this);
  }

  resolver(this: Mut<this>): Resolver<Checker> {
    return new Resolver(this);
  }

  instancing(this: Mut<this>): Instancing<Checker> {
    return new Instancing(this);
  }

  // A class's members, for interface satisfaction.
  members(this: Mut<this>): Members {
    return new ClassMembers(this);
  }

  /** @throws {CompileError} */
  resolveType(this: Mut<this>, t: TypeNode): Type {
    return this.resolver().resolveType(t);
  }

  /** @throws {CompileError} */
  resolveIn(this: Mut<this>, scope: Ref<Map<string, Type>> | undefined, t: Ref<TypeNode>): Type {
    try {
      return this.resolver().resolveIn(scope, t);
    } catch (e) {
      // A call inferring its callee's type arguments reads a `T[K]` over placeholders as a
      // placeholder of its own; the instance it makes computes it. A generic definition still
      // refuses it, which its check below takes as checking per instance.
      if (this.definingGeneric || !(e instanceof CompileError) || !perInstance(e)) throw e;
      return this.tables.typing.typeParameter(PER_INSTANCE, undefined, undefined);
    }
  }

  /** @throws {CompileError} */
  resolveSigned(this: Mut<this>, f: BodyId, scope: Ref<Map<string, Type>>, t: Ref<TypeNode>): Type {
    const sight = this.resolver().signatureSight(f);
    const outer = this.resolver().enterSight(sight);
    try {
      return this.resolveIn(scope, t);
    } finally {
      this.resolverState.sight = outer;
    }
  }

  /** @throws {CompileError} */
  paramTypeIn(this: Mut<this>, f: BodyId, scope: Ref<Map<string, Type>>, i: usize): Type {
    const sig = cloneSignature(this.tables.arenas.bodyOf(f));
    const sight = this.resolver().signatureSight(f);
    const outerSight = this.resolver().enterSight(sight);
    const outerScope = this.resolver().enterScope(copyScope(scope));
    try {
      return this.paramType(sig.params[i]!, sig.self !== undefined && sig.self.constructor);
    } finally {
      this.resolverState.scope = outerScope;
      this.resolverState.sight = outerSight;
    }
  }

  /** @throws {CompileError} */
  initializerType(this: Mut<this>, body: BodyId): Type {
    const id = this.instanceOf(body);
    this.checkBody(id);
    const instance = this.tables.arenas.instanceOf(id);
    return this.tables.typing.widenEnum(instance.branded?.returns ?? instance.returns);
  }

  /** @throws {CompileError} */
  paramType(this: Mut<this>, p: Ref<Param>, property: boolean): Type {
    return this.resolver().paramType(p, property);
  }

  // A body's instance with no type arguments given, and the instance its definition is checked as.
  /** @throws {CompileError} */
  instanceOf(this: Mut<this>, f: BodyId): InstanceId {
    const sig = cloneSignature(this.tables.arenas.bodyOf(f));
    return this.instancing().instanceOf(sig).id;
  }

  /** @throws {CompileError} */
  definition(this: Mut<this>, f: BodyId): InstanceId {
    const sig = cloneSignature(this.tables.arenas.bodyOf(f));
    return this.instancing().definition(sig).id;
  }

  classNames(at: usize): string[] {
    return this.reached([...this.classes.keys(), ...this.templates.keys()], at);
  }

  register(this: Mut<this>, c: ClassId): void {
    this.registry().register(c);
  }

  /** @throws {CompileError} */
  layout(this: Mut<this>, c: ClassId): void {
    this.registry().layout(c);
  }

  /** @throws {CompileError} */
  classNamed(this: Mut<this>, name: string, args: Type[], at: Span): ClassType | undefined {
    return this.genericClasses().classNamed(name, args, at);
  }

  /** @throws {CompileError} */
  fieldsLaid(this: Mut<this>, c: ClassType): boolean {
    const id = this.registry().classOf(c).classId;
    return this.registry().layout(id);
  }

  /** @throws {CompileError} */
  valueType(this: Mut<this>, name: string, at: Span, shadowed: boolean): Type {
    return this.valueTypeOf(name, at, shadowed);
  }

  /** @throws {CompileError} */
  constructorParams(this: Mut<this>, name: string, at: Span): Type[] | undefined {
    if (this.templates.has(name)) throw new CompileError("E0801", `'ConstructorParameters' of the generic class '${name}' isn't supported yet: its parameters' types depend on type arguments, and none are chosen here`, at.start, at.end);
    const id = this.classes.get(name);
    if (id === undefined) return undefined;
    const ctor = this.tables.arenas.classOf(id).constructor;
    return this.instancing().declaredParams(cloneSignature(this.tables.arenas.bodyOf(ctor)));
  }

  // An interface is met by shape, as a conditional type's `extends` asks of it.
  /** @throws {CompileError} */
  conforms(this: Mut<this>, from: Type, to: Type, at: Span): boolean {
    const trait = this.recOf(to);
    return trait?.kind === "interface" ? unsatisfied(from, to as InterfaceType, this.members(), at) === undefined : this.tables.typing.fits(from, to);
  }

  typeNames(at: usize): string[] {
    return this.reached([...this.decls.aliases.keys(), ...this.classes.keys(), ...this.templates.keys(), ...this.decls.interfaces.keys(), ...this.enums.keys()], at);
  }

  // A generic enum's variant made with other type arguments, while lowering.
  /** @throws {CompileError} */
  variantInstance(this: Mut<this>, v: VariantType, args: Type[]): VariantType {
    const r = this.tables.typing.rec(v);
    const at = this.checkingAt();
    return this.resolver().enumInstance(r.enum, args, at).variants.get(r.member)!;
  }

  /** @throws {CompileError} */
  interfaceInstance(this: Mut<this>, t: InterfaceType, args: Type[]): InterfaceType {
    return this.resolver().interfaceInstance(t, args);
  }

  // A class first made while lowering is reported at the function being checked.
  /** @throws {CompileError} */
  classInstance(this: Mut<this>, c: ClassType, args: Type[]): ClassType {
    const at = this.checkingAt();
    const name = this.tables.typing.rec(c).generic!.name;
    return this.genericClasses().classNamed(name, args, at, true)!;
  }

  /** @throws {CompileError} */
  makeNeededInstances(this: Mut<this>) {
    while (this.tables.typing.needed.length > 0) {
      const n = this.tables.typing.needed.shift()!;
      if (n.kind === "class") this.classInstance(n.c, n.args);
      else if (n.kind === "interface") this.interfaceInstance(n.t, n.args);
      else if (n.kind === "variant") this.variantInstance(n.v, n.args);
      else this.resolver().remakeRecursive(n.t, n.args);
    }
  }

  /** @throws {CompileError} */
  replaced(this: Mut<this>, t: Type, swap: Ref<TypeMap<Type, Type>>): Type {
    const out = this.tables.typing.replaced(t, swap);
    if (this.tables.typing.needed.length === 0) return out;
    this.makeNeededInstances();
    return this.replaced(t, swap);
  }

  asker(): usize {
    if (this.beingChecked !== undefined) return this.beingChecked as usize;
    return this.settling !== undefined ? CLASS_ASKER + (this.settling as usize) : 0;
  }

  checking(): InstanceId | undefined {
    return this.beingChecked;
  }

  // Where the function being checked is written, which an error made while lowering points at.
  private checkingAt(): Span {
    if (this.beingChecked === undefined) return { start: 0, end: 0 };
    const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(this.beingChecked));
    return { start: f.start, end: f.end };
  }

  /** @throws {CompileError} */
  classParams(f: Ref<Body>): TypeParam[] {
    let out: TypeParam[] = [];
    if (f.scope === undefined || f.scope.size === 0 || f.owner === undefined) return out;
    // The class's node is there before it is laid out, which reading its type parameters doesn't need.
    for (const p of this.tables.arenas.classOf(this.registryState.infoOf.get(f.owner)!).node.typeParams) out.push(cloneTypeParam(p));
    return out;
  }

  // Comptime runs a function only once the checker has been through it.
  /** @throws {CompileError} */
  ensureChecked(this: Mut<this>, id: InstanceId): boolean {
    if (this.inProgress.has(id)) return false;
    this.checkBody(id);
    return true;
  }

  /** @throws {CompileError} */
  comptimeArgument(this: Mut<this>, arg: Ref<Expr>): Type {
    return this.comptimeLiteral(arg);
  }

  /** @throws {CompileError} */
  run(this: Mut<this>): { instances: InstanceId[]; warnings: CompileError[] } {

    for (const c of [...this.classes.values()]) this.registry().link(c, new TypeSet<ClassType>());
    this.tables.typing.setJsError(this.tables.arenas.classOf(this.classes.get("JsError"))?.type);
    // Classes are laid out before any body is checked, since checking one may need another's
    // fields. Until the resolver exists, a generic class's instance waits for `start`.
    // Laying out a class may register another, which is laid out in turn, as the map's order has it.
    let laid: usize = 0;
    while (true) {
      let infos: ClassId[] = [];
      for (const c of this.registryState.infoOf.values()) infos.push(c);
      if (laid >= infos.length) break;
      for (let i = laid; i < infos.length; i++) this.registry().layout(infos[i]!);
      laid = infos.length;
    }
    this.genericClasses().start();
    this.genericClasses().define();
    // Aliases are checked once classes are laid out, since one may read a class's fields or a
    // function's inferred result, and so is an enum with no type parameters, made now so a
    // payload naming no type is caught unused.
    this.resolver().validate();
    let plain: string[] = [];
    for (const [name, e] of this.enums) if (e.data !== undefined && e.data!.params.length === 0) plain.push(name);
    for (const name of plain) {
      const e = { ...this.enums.get(name)! };
      const at = { start: e.data!.at.start, end: e.data!.at.end };
      const type = this.resolver().enumInstance(name, [], at).type;
      this.enums.set(name, { ...e, type });
    }
    for (const c of [...this.classes.values()]) this.implementsSignatures(c);
    // An enum with computed members is settled when first read; one nothing reads still reports
    // a bad initializer.
    for (const name of [...this.enums.keys()]) settleEnum(this, name);
    // The classes as declared, and generic classes' definitions; any other is an instance a call made.
    this.declaredClasses = new Set<ClassId>([...this.registryState.unsettled]);
    const declaredClasses = new Set<ClassId>([...this.declaredClasses]);
    // A class's `implements` claims are checked before any body uses the class, so a refused one is
    // reported at the class rather than at each use.
    for (const c of declaredClasses) {
      try {
        this.registry().claims(c);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.claimErrors.push(e.clone());
        this.recover(e);
      }
    }
    this.inferBorrows();
    for (const id of [...this.funcs]) {
      const reported = this.errors.length;
      try {
        this.definingGeneric = this.instancing().generic(id);
        this.tables.typing.openWithin = this.definingGeneric;
        this.perInstanceSeen = false;
        const definition = this.definition(id);
        this.checkBody(definition);
        this.definingGeneric = false;
        this.tables.typing.openWithin = this.definingGeneric;
        if (this.perInstanceSeen) this.perInstanceOnly(id, reported);
      } catch (e) {
        this.definingGeneric = false;
        this.tables.typing.openWithin = this.definingGeneric;
        // `keyof T` and `T[K]` over the function's own type parameters are computed per instance,
        // so a generic function using them is checked as each call instantiates it.
        if (e instanceof CompileError && perInstance(e) && this.instancing().generic(id)) {
          this.perInstanceOnly(id, reported);
          continue;
        }
        // A package's function Fish can't type is refused where a program calls it.
        if (this.tables.arenas.bodyOf(id).js === undefined || !(e instanceof CompileError)) {
          // A bad signature fails before the body's check does, and fails each call of it as well.
          if (!(e instanceof CompileError)) throw e;
          if (!this.failed.has(id)) this.failed.set(id, e.clone());
          this.recover(e);
          continue;
        }
        this.tables.typing.jsUncalled.set(cloneSignature(this.tables.arenas.bodyOf(id)), e);
      }
    }
    while (this.typedArrows.length > 0) {
      const { body, type, arrow, name } = this.typedArrows.shift()!;
      try {
        const want = this.resolveType(type);
        const got = this.functionTypeOf(cloneSignature(this.tables.arenas.bodyOf(body)), arrow);
        if (!this.tables.typing.fits(got, want)) throw new CompileError("E0101", `type '${this.tables.typing.show(got)}' is not assignable to type '${this.tables.typing.show(want)}'`, arrow.start, arrow.end);
        // The function type `typeof` gives carries no error type, so the arrow's is checked here.
        const throwsAt = arrow.throws !== undefined ? { start: arrow.throws!.start, end: arrow.throws!.end } : undefined;
        const thrown = arrow.throws !== undefined ? this.resolveType(arrow.throws!) : undefined;
        const wanted = this.recOf(want);
        const allowed = wanted?.kind === "function" ? wanted.throws : undefined;
        if (thrown !== undefined && (allowed === undefined || !this.tables.typing.fits(thrown, allowed))) {
          throw new CompileError("E0602", `'${name}' can throw '${this.tables.typing.show(thrown)}', which its type '${this.tables.typing.show(want)}' doesn't declare; add 'throws ${this.tables.typing.show(thrown)}' to the const's type`, throwsAt!.start, throwsAt!.end);
        }
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.recover(e);
      }
    }
    this.drain();
    // What follows reads every body's results.
    return this.finish();
  }

  // Checks what checking bodies asked for: classes to settle and instances made, until none is left.
  /** @throws {CompileError} */
  drain(this: Mut<this>): void {
    const declaredClasses = new Set<ClassId>([...this.declaredClasses]);
    // Once a body has failed, a generic body's or class's instances aren't checked: their
    // definitions were, and an instance's error then is most often one a refused call already
    // reported.
    while (!this.unending && (this.registryState.unsettled.length > 0 || this.instancingState.pending.length > 0)) {
      if (this.errors.length > 0) {
        while (this.instancingState.pending.length > 0) this.instancingState.pending.pop();
        const kept = this.registryState.unsettled.filter((c) => declaredClasses.has(c));
        while (this.registryState.unsettled.length > 0) this.registryState.unsettled.pop();
        for (const c of kept) this.registryState.unsettled.push(c);
        if (this.registryState.unsettled.length === 0 && this.instancingState.pending.length === 0) break;
      }
      this.settling = undefined;
      try {
        if (this.registryState.unsettled.length > 0) {
          const next = this.registryState.unsettled.shift()!;
          this.settling = next;
          // A generic class's definition, like a generic function's, leaves a member needing types
          // only each instance can compute to be checked in each instance of the class; so does an
          // instance of it made with a definition's placeholders.
          const placeholder = !this.instancingState.concreteness.concrete(this.tables.typing, this.tables.arenas.classOf(next).type);
          const defining = placeholder || [...this.genericClassesState.defined.values()].includes(next);
          const literal = this.tables.typing.rec(this.tables.arenas.classOf(next).type).name.startsWith(OBJECT_CLASS);
          for (const f of this.registry().settle(next)) {
            const reported = this.errors.length;
            // An object literal's class has a field type only in each instance.
            if (defining && literal) {
              this.perInstanceOnly(f, reported);
              continue;
            }
            try {
              this.definingGeneric = defining || this.instancing().generic(f);
              this.tables.typing.openWithin = this.definingGeneric;
              this.perInstanceSeen = false;
              const definition = this.definition(f);
              this.disposerMade(next, f, definition);
              if (this.placeholderMember(definition)) {
                this.definingGeneric = false;
                this.tables.typing.openWithin = this.definingGeneric;
                continue;
              }
              this.checkBody(definition);
              this.definingGeneric = false;
              this.tables.typing.openWithin = this.definingGeneric;
              if (this.perInstanceSeen) this.perInstanceOnly(f, reported);
            } catch (e) {
              this.definingGeneric = false;
              this.tables.typing.openWithin = this.definingGeneric;
              if (!(e instanceof CompileError)) throw e;
              if (perInstance(e) && (defining || this.instancing().generic(f))) {
                this.perInstanceOnly(f, reported);
                continue;
              }
              // Such a member of an instance made with placeholders stands for no code.
              if (placeholder && ![...this.genericClassesState.defined.values()].includes(next) && perInstanceBody(this.tables, this.instancingState, f)) {
                this.errors.splice(reported as i64);
                continue;
              }
              this.recover(e);
            }
          }
          this.settling = undefined;
        } else {
          const pending = this.instancingState.pending.shift()!;
          if (!this.onlyAsked(pending)) this.checkBody(pending);
        }
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.recover(e);
      }
    }
  }

  // Whether an instance is checked only when a caller asks for what its body alone tells, its
  // inferred return type or whether it keeps what it is lent: one made with placeholder types for
  // a call inside another definition. Nothing compiles it, and its body is the one its function's
  // definition was checked with, seen through the same bounds. A function taking a comptime
  // parameter is checked for each value it is given, which the definition doesn't know.
  private onlyAsked(this: Mut<this>, id: InstanceId): boolean {
    if (this.placeholderMember(id)) return true;
    const instance = this.tables.arenas.instanceOf(id);
    if (instance.concrete) return false;
    const definition = this.instancingState.definitions.get(instance.body);
    if (definition === undefined || definition === id) return false;
    return !this.tables.arenas.bodyOf(instance.body).params.some((p) => p.comptime === true);
  }

  // Whether an instance is a member of a generic class's instance made with placeholder
  // arguments, which is checked only when a caller asks, as `onlyAsked` has the queue do for
  // functions: nothing compiles it, and its body is its class definition's member, which is
  // checked, seen through the same bounds.
  private placeholderMember(this: Mut<this>, id: InstanceId): boolean {
    const instance = this.tables.arenas.instanceOf(id);
    if (instance.concrete) return false;
    const f = bodyOf(this.tables.arenas, instance);
    if (f.owner === undefined || f.params.some((p) => p.comptime === true)) return false;
    const c = this.registryState.infoOf.get(f.owner!);
    return c !== undefined && !this.declaredClasses.has(c);
  }

  // Records a class's own disposer, once it is an instance to compile, for the class's drop to
  // call. An abstract one and a template are checked and never compiled.
  private disposerMade(this: Mut<this>, c: ClassId, f: BodyId, made: InstanceId): void {
    const info = this.tables.arenas.classOf(c);
    if (info.methods.get(DISPOSE) !== f) return;
    const body = this.tables.arenas.bodyOf(f);
    if (body.abstract === true || body.template === true || !this.tables.arenas.instanceOf(made).concrete) return;
    const type = info.type;
    this.tables.disposers.set(type, made);
  }

  // Reads every body's results once every body is checked, giving the instances to compile and
  // the warnings.
  /** @throws {CompileError} */
  finish(this: Mut<this>): { instances: InstanceId[]; warnings: CompileError[] } {
    this.stopOnErrors();
    const mainId = this.main;
    if (mainId !== undefined) {
      const main = cloneSignature(this.tables.arenas.bodyOf(mainId));
      if (main.params.length > 0) throw new CompileError("E0405", "main() takes no parameters", main.start, main.end);
      const mainInstance = this.instanceOf(mainId);
      const started = this.tables.arenas.instanceOf(mainInstance).returns;
      const future = this.recOf(started);
      const gives = future !== undefined && future.kind === "future" ? future.gives : started;
      if (gives !== "void" && gives !== "i32") throw new CompileError("E0405", "main() returns nothing or an i32 exit code; annotate it `main(): i32`", main.start, main.end);
    }
    if (this.library) {
      let exported: BodyId[] = [];
      for (const id of this.funcs) if (this.tables.arenas.bodyOf(id).exported === true) exported.push(id);
      for (const f of exported) {
        const definition = this.definition(f);
        this.exportable(definition);
      }
    }
    if (this.library && !this.funcs.some((id) => this.tables.arenas.bodyOf(id).exported === true)) throw new CompileError("E1003", "a library has nothing for C to call; mark functions with 'export'", 0, 0);
    // An abstract member and a template are checked but never compiled; each concrete class's copy is.
    // By node id, as a body's copies share one.
    let compiled = new Set<usize>();
    for (const id of this.funcs) if (!this.macroBodies.has(id) || this.macros) compiled.add(this.tables.arenas.bodyOf(id).id);
    for (const c of [...this.registryState.infoOf.values()]) {
      for (const b of this.registry().bodiesOf(c)) {
        const f = this.tables.arenas.bodyOf(b);
        if (f.abstract !== true && f.template !== true) compiled.add(f.id);
      }
    }
    // So is an instance made for an abstract class, which only a template's check makes.
    let compiledIds: InstanceId[] = [];
    for (const id of this.instancing().all()) {
      const i = this.tables.arenas.instanceOf(id);
      const b = bodyOf(this.tables.arenas, i);
      // An instance's own copy of a function checked per instance is compiled as its original is.
      const as = b.copyOf !== undefined && perInstanceBody(this.tables, this.instancingState, b.copyOf) ? this.tables.arenas.bodyOf(b.copyOf).id : b.id;
      if (i.concrete && compiled.has(as) && b.js === undefined && !checkedOnly(this.tables, i)) compiledIds.push(id);
    }
    for (const c of this.closures) {
      const i = this.tables.arenas.instanceOf(c);
      if (i.concrete && !checkedOnly(this.tables, i)) compiledIds.push(c);
    }
    // A resumed check keeps the instances an edit stopped asking for; a fresh one never made them.
    if (this.resumedCheck) {
      const live = this.instancesReached();
      compiledIds = compiledIds.filter((id) => live.has(id));
    }
    const tables: Ref<Tables> = this.tables;
    unreached(this.tables.typing, this.tables.equalities, this.tables.arenas, compiledIds, (i) => bodyOf(tables.arenas, i).abstract === true || checkedOnly(tables, i));
    // A package's const whose value has no JS form yet stops the program where it is read.
    const used = earliestOf(this.tables.jsUses);
    if (used !== undefined) throw new CompileError("E1005", "reading this package's const isn't supported yet, as its value has no JS form", used.start, used.end);
    // A package's function called with a value, or giving one, that has no JS form.
    let unconverted: { start: usize; end: usize } | undefined = undefined;
    for (const id of compiledIds) {
      const i = this.tables.arenas.instanceOf(id);
      // The program's table of package calls keeps their nodes, which the arguments are read from.
      for (const [x] of this.tables.jsCalls.entries()) {
        if (x.kind !== "call" || !i.calls.has(x)) continue;
        const target = i.calls.get(x);
        const gives = target !== undefined ? this.tables.arenas.instanceOf(target).returns : "void";
        let refused = false;
        for (const a of x.args) if (!refused && !this.tables.typing.jsConverts(crossingType(this.tables.typing, i, a))) refused = true;
        if (!refused && gives !== "void" && !this.tables.typing.jsConverts(gives)) refused = true;
        if (refused && (unconverted === undefined || x.start < unconverted.start)) unconverted = { start: x.start, end: x.end };
      }
    }
    if (unconverted !== undefined) throw new CompileError("E1005", "this call gives a package's function a value with no JS form yet", unconverted.start, unconverted.end);
    // A value given to JS becomes a JS value as the call or write converts it.
    let given: { start: usize; end: usize; from: Type; to: Type }[] = [];
    let jsGiven = new Set<usize>();
    for (const g of this.tables.jsGiven.ids()) jsGiven.add(g);
    for (const id of compiledIds) {
      const i = this.tables.arenas.instanceOf(id);
      for (const k of i.coercions.ids()) {
        if (jsGiven.has(k)) continue;
        const at = i.coercions.spanById(k)!;
        given.push({ start: at.start, end: at.end, from: i.types.getById(k) ?? "void", to: i.coercions.getById(k)! });
      }
    }
    let crossing: { start: usize; end: usize } | undefined = undefined;
    for (const g of given) if (this.intoJs(g.from, g.to) && (crossing === undefined || g.start < crossing.start)) crossing = { start: g.start, end: g.end };
    if (crossing !== undefined) throw new CompileError("E1005", "turning a Fish value into a JS value isn't supported yet, outside a call or a write that gives it to JS; a 'JsValue' or a package's object comes only from JS", crossing.start, crossing.end);
    // A package's declarations have no body to compile.
    // An interface's method may be any class's, as interfaces are met by shape.
    let signed = new Set<string>();
    for (const x of this.decls.interfaces.values()) for (const m of x.members) if (m.kind === "method" && typeof m.name === "string") signed.add(m.name);
    let required = new Set<BodyId>();
    for (const id of compiledIds) {
      const b = cloneSignature(bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)));
      if (this.requiredBody(b, signed)) required.add(b.bodyId);
    }
    this.settleGenerators(compiledIds);
    this.tables.typing.closeUnknown();
    this.unknownJson();
    this.tables.typing.layOutForCodegen();
    let found = warnings(this.tables, compiledIds, (b) => required.has(b.bodyId), this.broken, this.continued, this.exhaustive);
    if (this.tables.editionWarnings !== undefined) for (const w of this.tables.editionWarnings!) found.push(w.clone());
    tookNotes(this.tables, found);
    return { instances: compiledIds, warnings: found };
  }

  // A call checked before its callee was gets the generator or future the callee's definition
  // gives. Once every body is checked, each reads the one its callee compiles to, and so does each
  // caller of a function returning it, which takes a pass per call between them.
  /** @throws {CompileError} */
  private settleGenerators(this: Mut<this>, ids: Mut<InstanceId[]>): void {
    // The instance each generator and future type is made by, for a callee bound to one.
    let makers = new TypeMap<Type, InstanceId>();
    for (const made of this.instancingState.instances.values()) {
      for (const i of made.values()) {
        const x = this.tables.arenas.instanceOf(i);
        if (x.generator !== undefined) makers.set(x.generator, i);
        if (x.future !== undefined) makers.set(x.future, i);
      }
    }
    // ponytail: passes bounded by the instance count, enough for any chain of returns.
    for (let pass: usize = 0; pass <= ids.length; pass++) {
      let changed = false;
      for (let at: usize = 0; at < ids.length; at++) {
        const id = ids[at]!;
        let swap = new TypeMap<Type, Type>();
        const concrete = this.tables.arenas.instanceOf(id).concrete;
        let calls: [usize, InstanceId][] = [];
        for (const [e, target] of this.tables.arenas.instanceOf(id).calls) calls.push([e.id, target]);
        for (const [site, target] of calls) {
          const had = this.tables.arenas.instanceOf(id).types.getById(site);
          const callee = this.tables.arenas.instanceOf(target);
          const gives: Type = callee.generator !== undefined ? callee.generator : callee.returns;
          const bound: Type[] = !callee.concrete && concrete ? [...callee.bindings.values()] : [];
          // A callee no class owns, as the helper a spread collects through, may be bound to the
          // generator of an instance never compiled; it takes the compiled counterpart's.
          if (bound.length > 0) {
            for (const t of bound) {
              const maker = makers.get(t);
              if (maker === undefined || swap.has(t)) continue;
              const counterpart = this.counterpart(maker);
              const theirs = this.tables.arenas.instanceOf(counterpart);
              const replacing = theirs.generator !== undefined ? theirs.generator : theirs.future;
              if (counterpart !== maker && theirs.concrete && replacing !== undefined && replacing !== t) swap.set(t, replacing);
            }
          }
          if (had === undefined || had === gives || swap.has(had)) continue;
          const kinds = [this.kindOf(had), this.kindOf(gives)];
          if ((kinds[0] === "generator" && kinds[1] === "generator") || (kinds[0] === "future" && kinds[1] === "future")) swap.set(had, gives);
        }
        if (swap.size === 0) continue;
        changed = true;
        this.swapTypes(id, swap);
        this.remakeCallees(id, swap, ids);
      }
      if (!changed) return;
    }
  }

  // A callee made for a generator the swap replaces, as `collect` is for what `toArray` reads, is
  // made again for the one replacing it, checked, and compiled in its place.
  /** @throws {CompileError} */
  private remakeCallees(this: Mut<this>, id: InstanceId, swap: Ref<TypeMap<Type, Type>>, ids: Mut<InstanceId[]>): void {
    let calls: [Site, InstanceId][] = [];
    for (const [e, target] of this.tables.arenas.instanceOf(id).calls) calls.push([{ ...e }, target]);
    for (const [e, target] of calls) {
      const callee = this.tables.arenas.instanceOf(target);
      if (callee.concrete) continue;
      let stale = false;
      for (const t of callee.bindings.values()) if (swap.has(t)) stale = true;
      if (!stale) continue;
      let bindings = new Map<string, Type>();
      for (const [name, t] of callee.bindings) bindings.set(name, swap.has(t) ? swap.get(t)! : t);
      let definition: BodyId | undefined = undefined;
      for (const [body, made] of this.instancingState.instances) for (const i of made.values()) if (i === target) definition = body;
      if (definition === undefined) continue;
      const f = cloneSignature(this.tables.arenas.bodyOf(definition));
      const remade = this.instancing().instanceOf(f, bindings).id;
      if (!this.tables.arenas.instanceOf(remade).concrete) continue;
      this.checkBody(remade);
      if (!ids.includes(remade)) ids.push(remade);
      let instance = this.tables.arenas.instanceMut(id);
      instance.calls.setSite({ ...e }, remade);
    }
  }

  /** @throws {CompileError} */
  private swapTypes(this: Mut<this>, id: InstanceId, swap: Ref<TypeMap<Type, Type>>): void {
    let types: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).types.ids()) types.push([k, this.tables.arenas.instanceOf(id).types.getById(k)!]);
    for (let i: usize = 0; i < types.length; i++) types[i]![1] = this.replaced(types[i]![1], swap);
    let coercions: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).coercions.ids()) coercions.push([k, this.tables.arenas.instanceOf(id).coercions.getById(k)!]);
    for (let i: usize = 0; i < coercions.length; i++) coercions[i]![1] = this.replaced(coercions[i]![1], swap);
    let locals: LocalId[] = [];
    for (const l of this.tables.arenas.instanceOf(id).locals.values()) locals.push(l);
    for (const l of locals) {
      const had = this.tables.arenas.localOf(l).type;
      const type = this.replaced(had, swap);
      let local = this.tables.arenas.localMut(l);
      local.type = type;
    }
    const returned = this.tables.arenas.instanceOf(id).returns;
    const returns = this.replaced(returned, swap);
    // Its frame holds what it awaits and loops over, laid out when its check ended.
    const own = this.tables.arenas.instanceOf(id);
    const framed: GeneratorType | FutureType | undefined = own.generator !== undefined ? own.generator : own.future;
    if (framed !== undefined) {
      let frame = this.tables.typing.rec(framed).frame.slice();
      for (let i: usize = 0; i < frame.length; i++) frame[i] = { ...frame[i]!, type: this.replaced(frame[i]!.type, swap) };
      this.tables.typing.setFrame(framed, frame);
    }
    let instance = this.tables.arenas.instanceMut(id);
    for (const [k, t] of types) instance.types.setValueById(k, t);
    for (const [k, t] of coercions) instance.coercions.setValueById(k, t);
    instance.returns = returns;
  }

  // A value given to `JSON.stringify` holding an `unknown` needs each type stored in one to have a
  // JSON form, which is known only now.
  /** @throws {CompileError} */
  private unknownJson(this: Mut<this>) {
    if (this.tables.unknownJson.length === 0) return;
    const at = { start: this.tables.unknownJson[0]!.start, end: this.tables.unknownJson[0]!.end };
    // Whether a class or a data enum derives Json is asked outside the walk, which can't lend the
    // checker: the walk stops at the first not yet known, which is asked and the walk run again.
    const unknown = this.tables.typing.unknownType();
    let known = new TypeMap<ClassType | VariantType, boolean>();
    let part: Type | undefined = undefined;
    for (;;) {
      part = this.tables.typing.unjson(unknown, (c) => known.get(c) === true);
      const kind = this.kindOf(part);
      if (part === undefined || (kind !== "class" && kind !== "variant") || known.has(part as ClassType)) break;
      known.set(part as ClassType, this.derivesJson(part as ClassType));
    }
    if (part !== undefined) throw new CompileError("E0509", `this 'unknown' can't be written as JSON, since the program puts a '${this.tables.typing.show(part)}' in one, which has no JSON form`, at.start, at.end);
  }

  // A body whose parameters are kept even when unused: an export, an accessor, a signature, or a
  // method an interface or a base class names.
  /** @throws {CompileError} */
  private requiredBody(this: Mut<this>, b: Ref<Body>, signed: Ref<Set<string>>): boolean {
    if (b.exported === true || b.accessor === true || b.signature === true) return true;
    if (b.owner === undefined) return false;
    // A method's body is named for its class, as in `C.m`.
    const name = b.name.slice(b.name.lastIndexOf(".") + 1);
    if (signed.has(name)) return true;
    const baseId = this.registry().classOf(b.owner!).base;
    const base = this.tables.arenas.classOf(baseId);
    return base !== undefined && inherited(this.tables.arenas, base, "methods", name) !== undefined;
  }

  /** @throws {CompileError} */
  private derivesJson(this: Mut<this>, t: ClassType | VariantType): boolean {
    const r = this.tables.typing.rec(t);
    if (r.kind === "variant") {
      const name = r.enum;
      for (const info of this.enums.values()) if (info.data !== undefined && info.data!.name === name && info.data!.json) return true;
      return false;
    }
    const derives = this.registry().classOf(t as ClassType).node.derives;
    return derives !== undefined && derives.includes("Json");
  }

  localOf(id: LocalId): Ref<Local> {
    return this.tables.arenas.localOf(id);
  }
  recOf<T extends Type>(t: T | undefined) {
    return t === undefined || typeof t === "string" ? undefined : this.tables.typing.rec(t as Exclude<T, string>);
  }
  kindOf(t: Type | undefined) {
    return this.tables.typing.kindOf(t);
  }
  isInterface(t: Type) {
    return this.kindOf(t) === "interface";
  }
  // A return type describing the value returned, which keeps its own type: an interface, or a
  // generic function type.
  describes(t: Type) {
    const r = this.recOf(t);
    return r?.kind === "interface" || (r?.kind === "function" && r.generic !== undefined);
  }
  isRef(t: Type): t is RefType {
    return this.kindOf(t) === "ref";
  }
  addBody(this: Mut<this>, f: Func): BodyId {
    return this.tables.arenas.addBody(f).bodyId;
  }
  bodyNamed(this: Mut<this>, name: string) {
    return this.tables.arenas.bodyOf(this.byName.get(name));
  }
  // The name the file holding `at` writes for a top-level name, or nothing when that file can't
  // reach it. Std's prelude is in no file's table and reaches every file, but for its internals.
  reachedAs(name: string, at: usize): string | undefined {
    if (!this.macros && this.tables.fileNames !== undefined) {
      const files: Ref<Map<usize, Map<string, string>>> = this.tables.fileNames!;
      const file = files.get(at - (at % (FILE_SPAN as usize)));
      const written = file !== undefined ? file.get(name) : undefined;
      if (written !== undefined) return written;
      for (const f of files.values()) if (f.has(name)) return undefined;
    }
    return STD_INTERNAL.has(name) || name.startsWith("__") ? undefined : name;
  }
  reached(names: Ref<string[]>, at: usize): string[] {
    let out: string[] = [];
    for (const n of names) {
      const written = this.reachedAs(n, at);
      if (written !== undefined) out.push(written);
    }
    return out;
  }
  // What `typeof name` names in a type: a top-level const's type, or a non-generic function's,
  // whose result is checked from its body when it isn't written.
  /** @throws {CompileError} */
  valueTypeOf(this: Mut<this>, name: string, at: Span, shadowed: boolean): Type {
    if (shadowed) throw new CompileError("E0801", `'typeof' of the parameter '${name}' isn't supported yet; name the parameter's type itself`, at.start, at.end);
    if (this.classes.has(name)) throw new CompileError("E0801", `'typeof' of the class '${name}' isn't supported yet, since classes aren't values in Fish; name the class itself as the type`, at.start, at.end);
    const constant = this.byName.get(`const ${name}`);
    const f = constant !== undefined ? constant : this.byName.get(name);
    if (f === undefined) throw new CompileError("E0114", `'typeof' in a type names a top-level function or const, and there is none named '${name}'`, at.start, at.end);
    if (this.querying.has(name)) throw new CompileError("E0113", `'typeof ${name}' is used in working out ${name}'s own type, so that type would depend on itself; write it out`, at.start, at.end);
    this.querying.add(name);
    try {
      if (constant === undefined) return this.functionTypeOf(cloneSignature(this.tables.arenas.bodyOf(f)), at);
      const declared = this.instancing().returnTypeOf(cloneSignature(this.tables.arenas.bodyOf(constant)), new Map<string, Type>());
      if (declared === undefined || this.isInterface(declared)) this.unlaid(name, at);
      const id = this.instanceOf(constant);
      const returned = this.returnOf(id, at);
      return this.tables.typing.widenLet(returned);
    } finally {
      this.querying.delete(name);
    }
  }

  // A computed enum member's value: its initializer, run while compiling as a top-level const is.
  /** @throws {CompileError} */
  enumType(this: Mut<this>, name: string): Type {
    return enumType(this, name);
  }

  /** @throws {CompileError} */
  enumMember(this: Mut<this>, name: string, member: string): LiteralType | undefined {
    return enumMemberOf(this, name, member);
  }

  /** @throws {CompileError} */
  enumMemberNames(this: Mut<this>, name: string): string[] {
    return enumMemberNames(this, name);
  }

  /** @throws {CompileError} */
  enumMemberValue(this: Mut<this>, owner: string, member: string, init: Expr): Value {
    const start = init.start;
    const end = init.end;
    const giving: Stmt = { id: nextId(this.tables.ids), kind: "return", value: init, start, end };
    const made: Func & { comptime: "const" } = { id: nextId(this.tables.ids), kind: "function", async: false, generator: false, macro: false, typeParams: [], params: [], name: `const ${owner}.${member}`, returnType: undefined, body: [giving], start, end, comptime: "const" as const };
    const f = this.addBody(made);
    const instance = this.definition(f);
    this.checkBody(instance);
    return untagged(comptimeBody(this, instance));
  }

  // A result worked out from a body may need the class being laid out, whose fields aren't known.
  /** @throws {CompileError} */
  unlaid(this: Mut<this>, name: string, at: Ref<Span>): void {
    let mid: ClassId | undefined = undefined;
    for (const c of this.registryState.laying.values()) {
      mid = c;
      break;
    }
    if (mid !== undefined) throw new CompileError("E0114", `'typeof ${name}' needs ${name}'s result, worked out from its body, while the field types of '${this.tables.typing.rec(this.tables.arenas.classOf(mid).type).name}' are being worked out; write ${name}'s return type`, at.start, at.end);
  }

  // A function's type for `typeof`: a parameter typed with an object type, an interface or a
  // function type makes it generic in Fish, but its declared type is what `typeof` names.
  /** @throws {CompileError} */
  functionTypeOf(this: Mut<this>, f: Ref<Body>, at: Ref<Span>): Type {
    let explicit: usize = 0;
    if (f.typeParams !== undefined) for (const p of f.typeParams) if (!isLifetime(p)) explicit++;
    if (explicit > 0 || f.params.some((p) => p.comptime)) {
      throw new CompileError("E0801", `'typeof' of the generic function '${f.name}' isn't supported yet: it has a type per instance, and none is chosen here`, at.start, at.end);
    }
    const def = this.instancing().definition(f);
    const defId = def.id;
    const bindings = copyScope(def.bindings);
    // An async function's written `Promise<T>` and a generator's written `Generator<T>` are their
    // types; any other interface result, or one left to inference, is worked out from the body.
    const declared = this.instancing().returnTypeOf(f, copyScope(bindings));
    let result: Type;
    if (declared !== undefined && (f.async === true || f.generator === true || !this.isInterface(declared))) result = declared;
    else {
      this.unlaid(f.name, at);
      const returns = this.returnOf(defId, at);
      const made = this.recOf(returns);
      if (made !== undefined && made.kind === "generator") {
        // A generator's own type is its frame; what it is to a caller is the interface it gives.
        const yields = made.yields;
        const sends = made.sends;
        if (made.async === true) result = this.tables.typing.asyncGeneratorInterface(yields);
        else result = this.tables.typing.generatorInterface(yields, sends, made.returns);
      } else result = f.async === true && made !== undefined && made.kind === "future" ? this.tables.typing.promiseInterface(made.gives) : returns;
    }
    const open = openParam(this.tables.typing, result, true);
    if (open !== undefined) {
      let given: string | undefined = undefined;
      for (let i: usize = 0; i < f.params.length; i++) if (given === undefined && bindings.get(`#${i}`) === open) given = boundName(f.params[i]!.pattern) ?? this.tables.typing.rec(open).name;
      if (given === undefined) given = this.tables.typing.rec(open).name;
      throw new CompileError("E0114", `'typeof ${f.name}' can't name its result, which depends on the type of the argument given for '${given}'; write the return type`, at.start, at.end);
    }
    let names: string[] = [];
    for (const p of f.params) names.push(p.pattern.kind === "ident" ? writtenName(this.tables, p) : "_");
    const params = this.instancing().declaredParams(f);
    return this.tables.typing.functionType(names, params, result);
  }

  // A comptime parameter's argument: its value, computed in the calling instance, as a literal
  // type. Inside a generic definition the caller's own values aren't known, so it stays open.
  /** @throws {CompileError} */
  comptimeLiteral(this: Mut<this>, arg: Ref<Expr>): Type {
    // The caller's own comptime parameter passed on: the same value, or in a definition the same
    // placeholder, so a call passing it on shares the caller's instance.
    const checking = this.tables.arenas.instanceOf(this.beingChecked);
    const local = arg.kind === "ident" && checking !== undefined ? checking.locals.get(arg) : undefined;
    if (local !== undefined && checking !== undefined) {
      for (const p of bodyOf(this.tables.arenas, checking).params) {
        if (p.comptime && checking.locals.get(p) === local) return checking.bindings.get(comptimeName(p))!;
      }
    }
    if (checking === undefined || !checking.concrete) {
      const known = this.placeholders.get(arg);
      if (known !== undefined) return known;
      const open = this.tables.typing.typeParameter("comptime argument", undefined);
      this.placeholders.set(cloneExpr(arg), open);
      return open;
    }
    // The argument was checked in the innermost body being checked, a closure's perhaps.
    let site = this.beingChecked!;
    const progress = [...this.inProgress];
    for (let i = progress.length; i > 0; i--) {
      if (this.tables.arenas.instanceOf(progress[i - 1]!).types.has(arg)) {
        site = progress[i - 1]!;
        break;
      }
    }
    const given = this.tables.arenas.instanceOf(site).types.get(arg);
    const member = this.recOf(given);
    if (member?.kind === "literal" && member.owner !== undefined) return given!;
    // The interpreter reads a plain tree, and this body's replacements aren't in place yet.
    const plain = rebuiltExpr(cloneExpr(arg), this.tables.rewrites);
    const tagged = comptimeArgument(this, site, plain);
    const tag = tagged !== null && typeof tagged === "object" && tagged.kind === "member" ? tagged.type : undefined;
    if (this.kindOf(tag) === "literal") return tag!;
    const v = untagged(tagged);
    if (typeof v === "bigint" || typeof v === "string" || typeof v === "boolean") return this.tables.typing.literalType(v);
    if (v !== null && typeof v === "object" && v.kind === "array") {
      let strings: string[] = [];
      for (const x of v.items) if (typeof x === "string") strings.push(x);
      if (strings.length === v.items.length) return stringsType(this.tables, strings);
    }
    throw new CompileError("E1102", "a comptime parameter takes an integer, a boolean, a string, an enum member or a string array", arg.start, arg.end);
  }

  // A generic class's constructor parameters, its base's when it declares no constructor.
  templateParams(this: Mut<this>, name: string, seen: Set<string> = new Set<string>()): Param[] | undefined {
    const t = this.templates.get(name);
    if (t === undefined || seen.has(name)) return undefined;
    for (const m of t.members) if (m.kind === "constructor") return cloneParams(m.params);
    const named = t.extends !== undefined ? extendedName(t.extends) : undefined;
    if (named === undefined) return undefined;
    seen.add(name);
    const inherited = this.templateParams(named, seen);
    if (inherited !== undefined) return inherited;
    const base = this.classes.get(named);
    if (base === undefined) return undefined;
    const ctor = this.tables.arenas.classOf(base).constructor;
    return cloneParams(this.tables.arenas.bodyOf(ctor).params);
  }

  // Whether a value of type `from` meeting `to` would become a JS value somewhere inside it: a
  // part that isn't a JsValue or a handle where `to` takes only one. An empty array's `never`
  // elements hold nothing.
  intoJs(this: Mut<this>, given: Type, wanted: Type): boolean {
    const from = heldThrough(this.tables.typing, given);
    const to = heldThrough(this.tables.typing, wanted);
    if (from === to || from === "never" || typeof to === "string" || !holdsJs(this.tables.typing, to)) return false;
    if (isJs(this.tables.typing, to)) return !isJs(this.tables.typing, from);
    const into = this.tables.typing.rec(to);
    const source = this.recOf(from);
    if (into.kind === "union") {
      const wantedMembers = [...into.members];
      let members: Type[] = [];
      if (source !== undefined && source.kind === "union") for (const m of source.members) members.push(m);
      else members.push(from);
      let others: Type[] = [];
      for (const m of wantedMembers) if (!isJs(this.tables.typing, m)) others.push(m);
      for (const m of members) {
        if (wantedMembers.includes(m) || isJs(this.tables.typing, m)) continue;
        let taken = false;
        for (const o of others) if (!taken && this.tables.typing.fits(m, o) && !this.intoJs(m, o)) taken = true;
        if (!taken) return true;
      }
      return false;
    }
    if (source === undefined) return false;
    // An array is never converted element by element where JS values are wanted.
    if ((into.kind === "array" || into.kind === "fixed") && (source.kind === "array" || source.kind === "fixed")) {
      const element = source.element;
      const target = into.element;
      return element !== "never" && !(isJs(this.tables.typing, element) && isJs(this.tables.typing, target)) && (element !== target || this.intoJs(element, target));
    }
    // A field the value leaves out is an absent optional one, which turns nothing into JS.
    if (into.kind === "object" && (source.kind === "object" || source.kind === "class")) {
      let wantedFields: [string, Type][] = [];
      for (const f of into.fields) wantedFields.push([f.name, f.type]);
      let givenFields: [string, Type][] = [];
      for (const g of source.fields) givenFields.push([g.name, g.type]);
      for (const [name, type] of wantedFields) for (const [other, held] of givenFields) if (other === name && this.intoJs(held, type)) return true;
      return false;
    }
    return false;
  }


  // What a function's returned reference borrows from: the parameters with its written
  // lifetime, or by elision `this` for a method, or the only reference parameter.
  /** @throws {CompileError} */
  originsOf(this: Mut<this>, f: Ref<Body>, params: Ref<Type[]>, returns: RefType): Origin[] {
    const at = f.returnType !== undefined ? { start: f.returnType.start, end: f.returnType.end } : { start: f.start, end: f.end };
    const life = this.tables.typing.rec(returns).life;
    if (life !== undefined) {
      let found: Origin[] = [];
      for (let i: usize = 0; i < f.params.length; i++) if (this.named(f.params[i]!.type).has(life)) found.push(i);
      // A lifetime of the method's own class is the object's.
      if (f.owner !== undefined && this.classLifetimes(f).has(life)) found.push("this");
      if (found.length === 0) throw new CompileError("E0209", `no parameter is borrowed for lifetime '${life}'; write 'Ref<T, ${life}>' on the parameter the result points into`, at.start, at.end);
      return found;
    }
    if (f.self !== undefined && !f.self.constructor && f.self.owned !== true) return ["this"];
    let refs: Origin[] = [];
    for (let i: usize = 0; i < params.length; i++) if (this.tables.typing.holdsRef(params[i]!)) refs.push(i);
    if (refs.length === 1) return refs;
    throw new CompileError("E0209", refs.length === 0
      ? "this function returns a reference but borrows nothing it could point into; return an owned value instead"
      : "this function returns a reference and takes several, so say which it points into: declare '<A extends Lifetime>' and write 'Ref<T, A>' on that parameter and the return type", at.start, at.end);
  }

  // What a value holding references a body returns may point into: the parameters whose
  // annotations name a lifetime its type names, or, naming none, whatever was lent.
  heldOrigins(f: Ref<Body>): Origin[] | undefined {
    const names = this.named(f.returnType);
    if (names.size === 0) return undefined;
    let found: Origin[] = [];
    for (let i: usize = 0; i < f.params.length; i++) {
      for (const n of this.named(f.params[i]!.type)) {
        if (names.has(n)) {
          found.push(i);
          break;
        }
      }
    }
    for (const n of this.classLifetimes(f)) {
      if (names.has(n)) {
        found.push("this");
        break;
      }
    }
    return found;
  }

  // The lifetime names an annotation writes: on references, and in classes' lifetime slots.
  named(t: Ref<TypeNode | undefined>): Set<string> {
    let found = new Set<string>();
    if (t === undefined) return found;
    walk({ of: "typeNode", node: t }, (n) => {
      if (n.of !== "typeNode" || n.node.kind !== "ref") return;
      const args: Ref<TypeNode[]> = n.node.args;
      if ((n.node.name === "Ref" || n.node.name === "Mut") && args.length === 2) {
        const life: Ref<TypeNode> = args[1]!;
        if (life.kind === "ref") found.add(life.name);
      }
      const lifetime = this.decls.slots.get(n.node.name);
      if (lifetime !== undefined && args.length === lifetime!.length) {
        for (let i: usize = 0; i < args.length; i++) {
          const a: Ref<TypeNode> = args[i]!;
          if (lifetime![i]! && a.kind === "ref") found.add(a.name);
        }
      }
    });
    return found;
  }

  // What a call's returned reference, or returned value holding references, borrows from, as
  // the callee's signature says; with no lifetime written, whatever was lent to the call.
  /** @throws {CompileError} */
  sourcesOf(this: Mut<this>, id: InstanceId, args: Ref<Expr[]>, receiver: Ref<Expr> | undefined, at: Ref<Span>, lent: Ref<boolean[]>): Expr[] {
    const returns = this.returnOf(id, at);
    if (!this.tables.typing.holdsRef(returns)) return [];
    const ref = this.isRef(returns) ? returns : this.tables.typing.optionRef(returns);
    const f = cloneSignature(bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)));
    const params = this.instancing().paramTypes(id);
    const origins = ref !== undefined ? this.originsOf(f, params, ref) : this.heldOrigins(f);
    let out: Expr[] = [];
    if (origins === undefined) {
      for (let i: usize = 0; i < args.length; i++) if (lent[i] === true) out.push(cloneExpr(args[i]!));
      if (receiver !== undefined) out.push(cloneExpr(receiver));
      return out;
    }
    for (const o of origins) {
      if (o !== "this") out.push(cloneExpr(args[o]!));
      else if (receiver !== undefined) out.push(cloneExpr(receiver));
    }
    return out;
  }

  // Every lifetime a body writes must be one it declares.
  /** @throws {CompileError} */
  lifetimes(f: Ref<Body>) {
    let declared = new Set<string>();
    if (f.typeParams !== undefined) for (const p of f.typeParams) if (isLifetime(p)) declared.add(p.name);
    if (f.owner !== undefined) for (const name of this.classLifetimeNames(this.tables.typing.rec(f.owner).name)) declared.add(name);
    let types: TypeNode[] = [];
    for (const p of f.params) if (p.type !== undefined) types.push(cloneTypeNode(p.type!));
    if (f.returnType !== undefined) types.push(cloneTypeNode(f.returnType!));
    // The first lifetime written that isn't declared.
    let missing: { name: string; start: usize; end: usize }[] = [];
    for (const root of types) {
      walk({ of: "typeNode", node: root }, (n) => {
        if (missing.length > 0 || n.of !== "typeNode" || n.node.kind !== "ref") return;
        const node = n.node;
        const slots = this.decls.slots.get(node.name);
        let lives: TypeNode[] = [];
        if ((node.name === "Ref" || node.name === "Mut") && node.args.length === 2) lives.push(cloneTypeNode(node.args[1]!));
        else if (slots !== undefined && slots!.length === node.args.length) for (let i: usize = 0; i < node.args.length; i++) if (slots![i]!) lives.push(cloneTypeNode(node.args[i]!));
        for (const life of lives) {
          if (life.kind === "ref" && !declared.has(life.name) && missing.length === 0) missing.push({ name: life.name, start: life.start, end: life.end });
        }
      });
    }
    if (missing.length > 0) {
      const life = missing.shift()!;
      const hint = didYouMean(life.name, declared);
      throw new CompileError("E0209", `cannot find lifetime '${life.name}'${hint !== "" ? hint : `; declare it as '<${life.name} extends Lifetime>'`}`, life.start, life.end);
    }
  }

  // The lifetimes a method's class declares.
  classLifetimes(f: Ref<Body>): Set<string> {
    let out = new Set<string>();
    if (f.owner === undefined) return out;
    for (const name of this.classLifetimeNames(this.tables.typing.rec(f.owner).name)) out.add(name);
    return out;
  }

  // The lifetimes a class's declaration as written declares.
  classLifetimeNames(name: string): string[] {
    const base = name.split("<")[0]!;
    let out: string[] = [];
    for (const s of this.program) {
      if (s.kind !== "class" || s.name !== base) continue;
      for (const p of s.typeParams) if (isLifetime(p)) out.push(p.name);
      return out;
    }
    return out;
  }

  // Codegen sees each type parameter as the concrete type it stands for.
  /** @throws {CompileError} */
  lowerTables(this: Mut<this>, id: InstanceId): void {
    this.views.set(id, this.tables.arenas.instanceOf(id).returns);
    // `JSON.stringify` and printing write a field by how it was spelled, which lowering forgets.
    let spelled: [usize, Type][] = [];
    // Read from the program's table of `JSON.stringify` calls, which keeps their nodes for their
    // arguments, since an instance's types keep only each expression's site.
    const typed = this.tables.arenas.instanceOf(id);
    for (const [e, which] of this.tables.jsonCalls.entries()) {
      // `JSON.parse<T>` checks the refinements T holds as it reads.
      const read = which === "parse" ? typed.types.get(e) : undefined;
      if (read !== undefined && this.tables.typing.holdsBrand(read)) spelled.push([e.id, this.tables.typing.lowerKeepingBrands(read)]);
      if (which !== "stringify" || !typed.types.has(e) || e.kind !== "call" || e.args.length === 0) continue;
      const x: Ref<Expr> = e.args[0]!;
      const type = typed.coercions.get(x) ?? typed.types.get(x);
      if (type !== undefined) spelled.push([x.id, type]);
    }
    // An `as` checking a refinement while the program runs names the refinement it checks.
    for (const k of this.tables.refinedAs.ids()) {
      const made = typed.types.getById(k);
      if (made !== undefined) spelled.push([k, this.tables.typing.lowerKeepingBrands(made)]);
    }
    for (const k of this.tables.printed.ids()) {
      if (typed.types.getById(k) === undefined) continue;
      const type = typed.coercions.getById(k) ?? typed.types.getById(k);
      if (type !== undefined) spelled.push([k, type]);
    }
    if (spelled.length > 0) {
      let instance = this.tables.arenas.instanceMut(id);
      if (instance.spelled === undefined) instance.spelled = new NodeMap<Expr, Type>();
      while (spelled.length > 0) {
        const [x, type] = spelled.shift()!;
        instance.spelled?.setId(x, type);
      }
    }
    // A generator a member of a class made from a type parameter gives is the one its counterpart
    // gives, which is the one compiled.
    let made = new TypeMap<Type, Type>();
    let targets: InstanceId[] = [];
    const called = this.tables.arenas.instanceOf(id).calls;
    for (const target of called.values()) targets.push(target);
    for (const target of targets) {
      const to = this.counterpart(target);
      const from = this.tables.arenas.instanceOf(target).generator;
      // The counterpart's generator is made by its check, which nothing else may have asked for
      // yet; without it a caller would see the generator of the type parameter's class.
      if (from !== undefined && to !== target && !this.inProgress.has(to)) this.checkBody(to);
      const into = this.tables.arenas.instanceOf(to).generator;
      if (from !== undefined && into !== undefined && from !== into) made.set(from, into);
    }
    let types: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).types.ids()) types.push([k, this.tables.arenas.instanceOf(id).types.getById(k)!]);
    for (let i: usize = 0; i < types.length; i++) types[i]![1] = this.lowerMade(types[i]![1], made);
    let coercions: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).coercions.ids()) coercions.push([k, this.tables.arenas.instanceOf(id).coercions.getById(k)!]);
    for (let i: usize = 0; i < coercions.length; i++) coercions[i]![1] = this.lowerMade(coercions[i]![1], made);
    {
      let instance = this.tables.arenas.instanceMut(id);
      for (const [k, t] of types) instance.types.setValueById(k, t);
      for (const [k, t] of coercions) instance.coercions.setValueById(k, t);
    }
    // A pipe's topic written in as a field read would run a getter once for each `%`.
    for (const e of this.tables.substituted.values()) {
      const instance = this.tables.arenas.instanceOf(id);
      if (e.kind !== "member" || !instance.types.has(e)) continue;
      const held = this.recOf(instance.types.get(e.object));
      const objectType = held?.kind === "ref" ? held.to : instance.types.get(e.object);
      if (this.kindOf(objectType) === "class" && this.tables.typing.field(objectType as ClassType, e.name) === undefined) throw unsupported("pipes over a field a getter provides", e);
    }
    {
      let instance = this.tables.arenas.instanceMut(id);
      for (const k of instance.patterns.ids()) {
        const lowered = lowerPattern(this.tables.typing, instance.patterns.getById(k)!);
        instance.patterns.setValueById(k, lowered);
      }
      for (const k of instance.raises.ids()) {
        const r = instance.raises.getById(k)!;
        const from = this.tables.typing.lower(r.from);
        const to = this.tables.typing.lower(r.to);
        const param = r.param !== undefined ? this.tables.typing.lower(r.param) : undefined;
        instance.raises.setValueById(k, param !== undefined ? { ...r, from, to, param } : { ...r, from, to });
      }
      for (const k of instance.caught.ids()) {
        const lowered = this.tables.typing.lower(instance.caught.getById(k)!);
        instance.caught.setValueById(k, lowered);
      }
      let narrowedFields: [usize, Type][] = [];
      if (instance.narrowedFields !== undefined) {
        for (const k of instance.narrowedFields.ids()) narrowedFields.push([k, this.tables.typing.lower(instance.narrowedFields.getById(k)!)]);
      }
      while (narrowedFields.length > 0) {
        const [k, t] = narrowedFields.shift()!;
        instance.narrowedFields?.setValueById(k, t);
      }
      let predicates: [usize, { index: usize; type: Type; yes: boolean; no: boolean }][] = [];
      if (instance.predicates !== undefined) {
        for (const k of instance.predicates.ids()) {
          const pr = instance.predicates.getById(k)!;
          // Brands of one base are one value at run time, so a "no" about a brand can't be tested.
          const no = pr.no && !this.tables.typing.holdsBrand(pr.type);
          predicates.push([k, { ...pr, no, type: this.tables.typing.lower(pr.type) }]);
        }
      }
      while (predicates.length > 0) {
        const [k, pr] = predicates.shift()!;
        instance.predicates?.setValueById(k, pr);
      }
      const thrown = instance.throws;
      if (thrown !== undefined) instance.throws = this.tables.typing.lower(thrown);
    }
    let localIds: LocalId[] = [];
    let seenLocals = new Set<LocalId>();
    const localsOf = this.tables.arenas.instanceOf(id).locals;
    for (const l of localsOf.values()) {
      if (seenLocals.has(l)) continue;
      seenLocals.add(l);
      localIds.push(l);
    }
    let params = new Map<LocalId, Type>();
    for (const l of localIds) {
      const local = this.tables.arenas.localOf(l);
      if (local.param) params.set(l, this.tables.typing.lowerKeepingBrands(local.type));
    }
    // A caller reads these returns, so they take the counterparts' generators as the lowered ones do.
    const keptBrands = this.tables.typing.lowerKeepingBrands(this.tables.arenas.instanceOf(id).returns);
    const brandedReturns = made.size > 0 ? this.replaced(keptBrands, made) : keptBrands;
    {
      let made = this.tables.arenas.instanceMut(id);
      made.branded = { params, returns: brandedReturns };
    }
    for (const l of localIds) {
      const declaredType = this.tables.arenas.localOf(l).type;
    const lowered = this.lowerMade(declaredType, made);
      let binding = this.tables.arenas.localMut(l);
    binding.type = lowered;
    }
    let calls: [Site, InstanceId][] = [];
    const callsOf = this.tables.arenas.instanceOf(id).calls;
    for (const [e, target] of callsOf) calls.push([{ ...e }, target]);
    for (let i: usize = 0; i < calls.length; i++) calls[i]![1] = this.counterpart(calls[i]![1]);
    let setters: [Expr, InstanceId][] = [];
    const settersOf = this.tables.arenas.instanceOf(id).setters;
    for (const [e, target] of settersOf) setters.push([cloneExpr(e), target]);
    for (let i: usize = 0; i < setters.length; i++) setters[i]![1] = this.counterpart(setters[i]![1]);
    const unlowered = this.tables.arenas.instanceOf(id).returns;
    const returns = this.lowerMade(unlowered, made);
    let instance = this.tables.arenas.instanceMut(id);
    while (calls.length > 0) {
      const [e, target] = calls.shift()!;
      instance.calls.setSite(e, target);
    }
    while (setters.length > 0) {
      const [e, target] = setters.shift()!;
      instance.setters.set(e, target);
    }
    instance.returns = returns;
  }

  // A type lowered, with each generator a member of a class made from a type parameter gives
  // replaced by its counterpart's.
  /** @throws {CompileError} */
  private lowerMade(this: Mut<this>, t: Type, made: Ref<TypeMap<Type, Type>>): Type {
    const lowered = this.tables.typing.lower(t);
    return made.size > 0 ? this.replaced(lowered, made) : lowered;
  }

  // A member of a generic class made from a type parameter runs as the same member of the
  // class made from what the parameter stands for. Both come from one template, so their
  // members are in the same order.
  /** @throws {CompileError} */
  counterpart(this: Mut<this>, target: InstanceId): InstanceId {
    const instance = this.tables.arenas.instanceOf(target);
    const owner = bodyOf(this.tables.arenas, instance).owner;
    if (owner === undefined) return target;
    const to = this.tables.typing.lower(owner) as ClassType;
    if (to === owner) return target;
    const written = this.tables.arenas.instanceOf(target).body;
    const toClass = this.registry().classOf(to).classId;
    const ownClass = this.registry().classOf(owner).classId;
    const theirs = this.registry().bodiesOf(toClass);
    const mine = this.registry().bodiesOf(ownClass);
    const bodyId = theirs[mine.indexOf(written) as usize]!;
    const body = cloneSignature(this.tables.arenas.bodyOf(bodyId));
    let implicit: string[] = [];
    for (const i of this.instancing().implicitOf(bodyId).keys()) implicit.push(`#${i}`);
    // Its comptime parameters' values carry over too, as do a generic method's own type
    // arguments.
    const bindings = this.tables.arenas.instanceOf(target).bindings;
    let ordered = copyScope(body.scope!);
    for (const p of typeParamsOf(body)) ordered.set(p.name, bindings.get(p.name)!);
    for (const name of implicit) ordered.set(name, bindings.get(name)!);
    for (const [name, t] of bindings) if (name.startsWith("comptime ")) ordered.set(name, t);
    return this.instancing().instanceOf(body, ordered).id;
  }

  // An export in a library is a C function too, so its signature crosses to C as a declared
  // function's does, and it can't throw, be generic or be a generator, which C can't call.
  /** @throws {CompileError} */
  exportable(this: Mut<this>, id: InstanceId): void {
    const instance = this.tables.arenas.instanceOf(id);
    const f = bodyOf(this.tables.arenas, instance);
    if (f.typeParams !== undefined && f.typeParams.length > 0) throw new CompileError("E1003", "a library can't export a generic function to C, which has no generics; export one for each type", f.start, f.end);
    if (f.generator === true) throw new CompileError("E1003", "a library can't export a generator to C, which has no generators", f.start, f.end);
    if (f.throws !== undefined) throw new CompileError("E1003", "a library can't export a function that throws to C, which has no exceptions; return a status instead", f.throws.start, f.throws.end);
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(f.name) || C_KEYWORDS.has(f.name)) {
      throw new CompileError("E1003", `a library can't export '${f.name}' to C, which needs a name of ASCII letters, digits and underscores that isn't a C or C++ keyword`, f.start, f.end);
    }
    // C reserves names starting with an underscore and a capital, or two underscores, for itself
    // and its runtime: the unwinder's `_Unwind_Resume` among them.
    if (f.name === "main" || f.name.startsWith("fsh_") || /^_[A-Z_]/.test(f.name) || this.takenInC.has(f.name)) {
      throw new CompileError("E1003", `a library can't export '${f.name}' to C, since C's library or the Fish runtime already uses that name`, f.start, f.end);
    }
    let params: [Type, usize, usize][] = [];
    for (const p of f.params) {
      if (this.tables.defaulted.has(p)) throw new CompileError("E1003", "an exported function's parameter can't have a default in a library, since C callers pass every argument", p.start, p.end);
      params.push([this.tables.arenas.localOf(instance.locals.get(p)!).type, p.start, p.end]);
    }
    const returns = instance.returns;
    const at = f.returnType !== undefined ? { start: f.returnType.start, end: f.returnType.end } : { start: f.start, end: f.end };
    for (const [t, start, end] of params) {
      if (!this.crossesToLibrary(t, start)) throw new CompileError("E1003", `an exported function's parameter can't be a '${this.tables.typing.show(t)}' in a library; C takes numbers, booleans, raw pointers like 'Ptr<u8>', '@c' classes and enums of integers`, start, end);
    }
    if (returns !== "void" && !this.crossesToLibrary(returns, at.start)) {
      throw new CompileError("E1003", `an exported function can't return a '${this.tables.typing.show(returns)}' in a library; C gives numbers, booleans, raw pointers, '@c' classes and enums of integers`, at.start, at.end);
    }
  }

  // A `@c` struct or a C-like enum is declared in the header by its name, so the name must be one
  // C can write.
  /** @throws {CompileError} */
  private crossesToLibrary(this: Mut<this>, t: Type, at: usize): boolean throws CompileError {
    const members = cEnumMembers(this.tables.typing, t);
    if (!this.crossesToC(t, at) && members === undefined) return false;
    if (members === undefined && this.recOf(t)?.kind !== "class") return true;
    const name = members !== undefined ? this.tables.typing.rec(members[0]!).owner?.enum ?? "" : this.tables.typing.rec(t as ClassType).name;
    return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name) && !C_KEYWORDS.has(name);
  }

  // A C function's signature, which must cross to C as it is: numbers, booleans and raw
  // pointers, with `void` for no result.
  /** @throws {CompileError} */
  foreignSignature(this: Mut<this>, id: InstanceId): void {
    const f = cloneSignature(bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)));
    if (f.rust !== undefined) {
      this.rustSignature(id);
      return;
    }
    if (f.typeParams !== undefined && f.typeParams.length > 0) throw unsupported("generic C functions", { start: f.start, end: f.end });
    if (f.generator === true) throw new CompileError("E1002", "a C function can't be a generator; drop the '*'", f.start, f.end);
    if (f.async === true) throw new CompileError("E1002", "a C function can't be async; C calls return when they finish", f.start, f.end);
    if (f.name === "main") throw new CompileError("E1002", "'main' can't be a C function; it is where the program starts", f.start, f.end);
    if (f.throws !== undefined) throw new CompileError("E1002", "a C function can't throw; C reports failures in its result", f.throws.start, f.throws.end);
    if (f.returnType === undefined) throw new CompileError("E1002", "a C function needs its return type written, 'void' if it returns nothing", f.start, f.end);
    const instance = this.tables.arenas.instanceOf(id);
    const scope = this.instancing().scopeOf(id);
    const params = this.instancing().paramTypes(id, scope);
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      if (p.rest || p.optional || p.default !== undefined) throw unsupported("rest, optional and default parameters on C functions", p);
      if (this.kindOf(params[i]!) === "function") {
        this.cCallbackType(params[i] as FunctionType, p);
        continue;
      }
      if (!this.crossesToC(params[i]!, f.start)) throw new CompileError("E1002", `a C function's parameter can't be a '${this.tables.typing.show(params[i]!)}'; C takes numbers, booleans, raw pointers like 'Ptr<u8>' and '@c' structs`, p.start, p.end);
    }
    {
      let made = this.tables.arenas.instanceMut(id);
      made.signature = [...params];
    }
    const returns = this.resolver().resolveType(f.returnType);
    if (returns !== "void" && !this.crossesToC(returns, f.start)) throw new CompileError("E1002", `a C function can't return a '${this.tables.typing.show(returns)}'; C gives numbers, booleans, raw pointers and '@c' structs`, f.returnType.start, f.returnType.end);
    // A struct crosses through a shim in C, which can't pass on what '...' gathered.
    if (f.variadic === true && [returns, ...params].some((t) => this.recOf(t)?.kind === "class")) throw new CompileError("E1002", "a variadic C function can't take or give a '@c' struct; pass a pointer to it", f.start, f.end);
    {
      let record = this.tables.arenas.instanceMut(id);
      record.returns = returns;
    }
    this.done.add(id);
  }

  // A C function pointer's type: a plain function taking and giving what crosses to C as it is,
  // which a call is given a top-level Fish function for.
  /** @throws {CompileError} */
  private cCallbackType(this: Mut<this>, t: FunctionType, at: Ref<Span>): void {
    const r = this.tables.typing.rec(t);
    const scalar = (x: Type) => isNumeric(x) || x === "boolean" || this.kindOf(x) === "pointer";
    if (r.generic !== undefined || r.throws !== undefined || !r.params.every((x) => scalar(x)) || (r.returns !== "void" && !scalar(r.returns))) {
      throw new CompileError("E1002", `a C function pointer takes and gives numbers, booleans and raw pointers, and doesn't throw, unlike '${this.tables.typing.show(t)}'`, at.start, at.end);
    }
  }

  // Whether a value crosses to C as it is: a number, a boolean or a raw pointer. std's FileHandle
  // hands its counted descriptor to the runtime, which is a pointer to C; only std may, as a
  // program could otherwise make one that closes a descriptor it doesn't own.
  /** @throws {CompileError} */
  private crossesToC(this: Mut<this>, t: Type, at: usize): boolean throws CompileError {
    if (isNumeric(t) || t === "boolean" || this.kindOf(t) === "pointer") return true;
    // A `@c` struct crosses by value, laid out as C lays it out.
    if (this.recOf(t)?.kind === "class" && this.tables.typing.rec(t as ClassType).c === true) {
      const c = this.registry().classIdOf(t as ClassType);
      this.registry().layout(c);
      return true;
    }
    if (stdModuleAt(this.tables.files, at) === undefined) return false;
    const r = this.recOf(t);
    const held = r?.kind === "ref" ? this.recOf(r.to) : r;
    return held?.kind === "block" && held.which === "FileDescriptor";
  }

  // A Rust function's signature: numbers and booleans, with `void` for no result, so far.
  /** @throws {CompileError} */
  rustSignature(this: Mut<this>, id: InstanceId): void {
    const f = cloneSignature(bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)));
    const what = `the Rust function '${f.name}'`;
    const constructor = f.self?.constructor === true;
    if (f.typeParams !== undefined && f.typeParams.length > 0) throw unsupported("generic Rust functions", { start: f.start, end: f.end });
    if (f.generator === true || f.async === true) throw new CompileError("E1004", `${what} can't be ${f.async === true ? "async" : "a generator"}; it returns when the Rust function does`, f.start, f.end);
    // A Rust `Result`'s `Err` is thrown: as Fish's `Error`, made from its Display text, or as the
    // Rust type it is, declared as a class.
    if (f.throws !== undefined) {
      const error = this.resolver().resolveType(f.throws);
      const r = this.recOf(error);
      const isError = r?.kind === "class" && r.name === "Error" && r.generic === undefined;
      if (!isError && rustClassOf(this.tables.typing, error) === undefined) throw new CompileError("E1004", `${what} throws a Rust 'Err' as Fish's 'Error', made from its Display text, or as a Rust type declared in a 'rust:' block, not as a '${this.tables.typing.show(error)}'`, f.throws.start, f.throws.end);
      if (isError) this.registry().classOf(error as ClassType);
      {
        let record = this.tables.arenas.instanceMut(id);
        record.throws = error;
      }
    }
    if (f.returnType === undefined && !constructor) throw new CompileError("E1004", `${what} needs its return type written, 'void' if it returns nothing`, f.start, f.end);
    const scope = this.instancing().scopeOf(id);
    const params = this.instancing().paramTypes(id, scope);
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      if (p.rest || p.optional || p.default !== undefined || p.comptime) throw unsupported("rest, optional, default and comptime parameters on Rust functions", p);
      this.crossesToRust(params[i]!, false, what, p);
    }
    {
      let made = this.tables.arenas.instanceMut(id);
      made.signature = [...params];
    }
    const returns = f.returnType !== undefined ? this.resolver().resolveType(f.returnType) : "void";
    if (returns !== "void") this.crossesToRust(returns, true, what, { start: f.returnType!.start, end: f.returnType!.end });
    // A constructor gives the handle to the value it made.
    const gives = constructor ? f.owner! : returns;
    {
      let record = this.tables.arenas.instanceMut(id);
      record.returns = gives;
    }
    // Every declaration of one Rust function calls the one shim function, so they agree on types.
    // The receiver and what it throws are part of how the shim calls it, so they have to agree too.
    let shown: string[] = [];
    if (f.self !== undefined && !constructor) shown.push(f.self.owned === true ? "self" : f.self.mutable ? "&mut self" : "&self");
    for (const t of params) shown.push(this.tables.typing.show(t));
    const throws = this.tables.arenas.instanceOf(id).throws;
    const types = `(${shown.join(", ")}): ${this.tables.typing.show(gives)}${throws !== undefined ? ` throws ${this.tables.typing.show(throws)}` : ""}`;
    const other = this.rustTypes.get(f.rust!.symbol);
    if (other !== undefined && other !== types) throw new CompileError("E1004", `'${f.rust!.crate}::${f.rust!.path}' is declared elsewhere as ${other}; declare it with the same types`, f.start, f.end);
    this.rustTypes.set(f.rust!.symbol, types);
    this.done.add(id);
  }

  /** @throws {CompileError} */
  private crossesToRust(this: Mut<this>, t: Type, giving: boolean, what: string, at: Ref<Span>): void {
    const why = crossingOf(this.tables.typing, t, giving);
    if (typeof why === "string") throw new CompileError("E1004", `${giving ? `${what} can't give` : "a Rust function can't take"} a '${this.tables.typing.show(t)}': ${why}`, at.start, at.end);
  }

  // A package's function's signature, from its declaration: what it takes and gives must cross
  // between Fish and JS, as strings, booleans, numbers, Options, unions and literals of them,
  // arrays of them copied across, and opaque JS values.
  // One imported but not called yet is refused only where a program calls it.
  /** @throws {CompileError} */
  jsSignature(this: Mut<this>, id: InstanceId): void {
    try {
      this.jsSigned(id);
    } catch (e) {
      const body = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).bodyId;
      if (!(e instanceof CompileError) || this.tables.jsCalledAt.has(body)) throw e;
      const f = this.tables.arenas.bodyOf(body);
      this.tables.typing.jsUncalled.set({ id: f.id }, e);
      this.opaqueJs(id);
    }
  }

  // A package's function typed only as giving a JS value, as one Fish can't type, or a generic
  // one's definition, is.
  private opaqueJs(this: Mut<this>, id: InstanceId): void {
    const returns = this.tables.typing.blockType("JsValue");
    let instance = this.tables.arenas.instanceMut(id);
    instance.signature = [];
    instance.returns = returns;
    this.done.add(id);
  }

  /** @throws {CompileError} */
  jsSigned(this: Mut<this>, id: InstanceId): void {
    const f = cloneSignature(bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)));
    const named = `'${f.js!.name}' from '${f.js!.module}'`;
    // A declaration Fish can't type is refused where it is declared, noting the call that reached it.
    const called = this.tables.jsCalledAt.get(f.bodyId);
    const at = called === undefined ? undefined : { start: called.start, end: called.end };
    // A generic one is checked for each set of type arguments it is called with, as what crosses
    // is known only then; its definition, never compiled, is typed only by each call.
    if (!this.tables.arenas.instanceOf(id).concrete) {
      this.opaqueJs(id);
      return;
    }
    // What its type parameters stand for, as plain types, since JS sees no Fish placeholders.
    let concrete = new Map<string, Type>();
    for (const [n, t] of this.instancing().scopeOf(id)) concrete.set(n, this.tables.typing.lower(t));
    const declared = this.instancing().paramTypes(id, copyScope(concrete));
    let params: Type[] = [];
    for (const t of declared) params.push(this.tables.typing.jsTakes(t));
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      if (p.rest) throw unsupported(`rest parameters on a package's functions, as ${named} takes,`, p);
      // An object type taken as a JS object's shape is still checked for what it holds.
      const given = params[i]!;
      const written = declared[i]!;
      const shaped = given !== written && typeof written !== "string" && this.tables.typing.kindOf(written) !== "function" && this.tables.typing.kindOf(written) !== "interface";
      const why = this.tables.typing.uncrossable(given) ?? (shaped ? this.tables.typing.uncrossable(written) : undefined);
      if (why !== undefined) throw refusedJs(`${named} takes a '${this.tables.typing.show(given)}', which can't cross between Fish and JS yet: ${why}`, p.type !== undefined ? { start: p.type.start, end: p.type.end } : { start: p.start, end: p.end }, f.js!.name, at);
    }
    {
      let made = this.tables.arenas.instanceMut(id);
      made.signature = [...params];
    }
    const written = f.returnType !== undefined ? this.resolver().resolveIn(concrete, f.returnType) : this.tables.typing.blockType("JsValue");
    const returns = this.tables.typing.jsView(written);
    const why = returns === "void" ? undefined : this.tables.typing.uncrossable(returns);
    if (why !== undefined) throw refusedJs(`${named} gives a '${this.tables.typing.show(returns)}', which can't cross between Fish and JS yet: ${why}`, { start: f.returnType!.start, end: f.returnType!.end }, f.js!.name, at);
    {
      let record = this.tables.arenas.instanceMut(id);
      record.returns = returns;
    }
    this.done.add(id);
  }

  // An overload signature's body only passes its parameters on, so what fails there is the
  // signature not matching its implementation.
  incompatible(id: BodyId, e: CompileError): CompileError {
    const prefix = "this overload signature is not compatible with its implementation";
    const signature = this.tables.arenas.bodyOf(id);
    if (e.start < signature.start || e.end > signature.end || e.message.startsWith(prefix)) return e;
    return new CompileError("E0410", `${prefix}: ${e.message}`, e.start, e.end, e.note === undefined ? undefined : { start: e.note.start, end: e.note.end, message: e.note.message });
  }

  // A call made inside an instance with one of its type parameters gets the type the definition
  // gave it: the callee's return with the callee's parameters as the ones the call passed.
  /** @throws {CompileError} */
  resultOf(this: Mut<this>, id: InstanceId, at: Ref<Span & Id>): Type {
    // Checking the callee may instantiate from this call again, so its site is read first.
    const site = copyOptionalScope(this.instancing().siteOf({ id: at.id, start: at.start, end: at.end }));
    const returns = this.returnOf(id, at);
    const instance = this.tables.arenas.instanceOf(id);
    if (site === undefined || (bodyOf(this.tables.arenas, instance).js !== undefined && instance.concrete)) return returns;
    const f = cloneSignature(bodyOf(this.tables.arenas, instance));
    let bindings = copyScope(instance.bindings);
    for (const [name, t] of site) bindings.set(name, t);
    const declared = this.instancing().returnTypeOf(f, bindings);
    if (declared !== undefined && !this.describes(declared)) return declared;
    const own = this.instancing().scopeOf(id);
    let swap = new TypeMap<Type, Type>();
    for (const [name, t] of site) swap.set(own.get(name)!, t);
    return this.replaced(this.views.get(id) ?? returns, swap);
  }

  // Each member a class writes that implements an abstract member takes what the declaration
  // takes and gives what it gives, as a template calling it through the abstract class expects.
  /** @throws {CompileError} */
  implementsSignatures(this: Mut<this>, c: ClassId): void {
    for (const table of ["methods", "getters", "setters"]) {
      let written: [string, BodyId][] = [];
      for (const [name, id] of membersOf(this.tables.arenas.classOf(c), table)) written.push([name, id]);
      for (const [name, id] of written) {
        const f = this.tables.arenas.bodyOf(id);
        if (f.abstract === true || f.copyOf !== undefined) continue;
        let b = this.tables.arenas.classOf(c).base;
        while (b !== undefined) {
          const declared = membersOf(this.tables.arenas.classOf(b), table).get(name);
          if (declared !== undefined && this.tables.arenas.bodyOf(declared).abstract === true) this.implementsSignature(id, declared, b);
          b = this.tables.arenas.classOf(b).base;
        }
      }
    }
    let b = this.tables.arenas.classOf(c).base;
    while (b !== undefined) {
      const base: ClassId = b;
      b = this.tables.arenas.classOf(base).base;
      let getters: [string, BodyId][] = [];
      for (const [name, id] of this.tables.arenas.classOf(base).getters) getters.push([name, id]);
      for (const [name, id] of getters) {
        const declared = this.tables.arenas.bodyOf(id);
        if (declared.abstract !== true) continue;
        let ownType: Type | undefined = undefined;
        const own = this.tables.typing.rec(this.tables.arenas.classOf(c).type).fields;
        for (const x of own) {
          if (x.name === name) {
            ownType = x.type;
            break;
          }
        }
        if (ownType === undefined) continue;
        const at = { start: declared.start, end: declared.end };
        const called = this.instanceOf(id);
    const wanted = this.returnOf(called, at);
        let written: Span = at;
        for (const x of this.tables.arenas.classOf(c).fields) {
          if (x.name === name) {
            written = { start: x.start, end: x.end };
            break;
          }
        }
        // A field is read as it is, so it has the declared type exactly.
        if (ownType !== wanted) throw new CompileError("E0701", `'${name}' must be a '${this.tables.typing.show(wanted)}', not a '${this.tables.typing.show(ownType)}', as '${this.tables.typing.rec(this.tables.arenas.classOf(base).type).name}' declares it abstract`, written.start, written.end);
      }
    }
  }

  /** @throws {CompileError} */
  implementsSignature(this: Mut<this>, fId: BodyId, declaredId: BodyId, b: ClassId): void {
    const f = cloneSignature(this.tables.arenas.bodyOf(fId));
    const declared = cloneSignature(this.tables.arenas.bodyOf(declaredId));
    const base = this.tables.typing.rec(this.tables.arenas.classOf(b).type).name;
    const why = (text: string) => new CompileError("E0701", `'${declared.name.slice((base.length + 1) as i64)}' ${text}, as '${base}' declares it abstract`, f.start, f.end);
    const want = this.instancing().declaredParams(declared);
    const rest = f.params.find((p) => p.rest);
    if (rest !== undefined && !declared.params.some((p) => p.rest)) throw new CompileError("E0801", `'${f.name.slice((this.tables.typing.rec(f.owner!).name.length + 1) as i64)}' can't gather its arguments into a rest parameter yet where '${base}' declares it abstract with separate ones`, rest.start, rest.end);
    // A generic implementation is the instance its type parameters take from the declaration's.
    const names = new Set(typeParamsOf(f).map((p) => p.name));
    let bindings = new Map<string, Type>();
    if (names.size > 0) {
      for (let i: usize = 0; i < f.params.length && i < want.length; i++) {
        const p: Ref<Param> = f.params[i]!;
        if (p.type !== undefined) infer(this.tables, this.decls, p.type!, want[i]!, names, bindings, f);
      }
    }
    if (bindings.size < names.size) throw why(`must take (${want.map((t) => this.tables.typing.show(t)).join(", ")})`);
    let scoped = new Map<string, Type>();
    if (f.scope !== undefined) for (const [k, t] of f.scope) scoped.set(k, t);
    for (const [k, t] of bindings) scoped.set(k, t);
    const instance = names.size > 0 ? this.instancing().instanceOf(f, scoped).id : this.instanceOf(fId);
    const have = names.size > 0 ? this.instancing().paramTypes(instance) : this.instancing().declaredParams(f);
    // Parameters past the declaration's must be optional, as the calls through it leave them out.
    const extra = f.params.slice(want.length as i64).some((p) => !p.optional);
    let mismatched = false;
    for (let i: usize = 0; i < want.length && i < have.length; i++) if (!this.tables.typing.fits(want[i]!, have[i]!)) mismatched = true;
    if (have.length < want.length || extra || mismatched) throw why(`must take (${want.map((t) => this.tables.typing.show(t)).join(", ")})`);
    if ((f.async === true) !== (declared.async === true)) throw why(declared.async === true ? "must be async" : "can't be async");
    if ((f.generator === true) !== (declared.generator === true)) throw why(declared.generator === true ? "must be a generator" : "can't be a generator");
    if (f.self!.mutable && !declared.self!.mutable) throw why("can't change 'this'; it borrows 'this' read-only");
    if ((f.self!.owned === true) !== (declared.self!.owned === true)) throw why(declared.self!.owned === true ? "must take 'this: Own<this>'" : "can't take 'this: Own<this>'");
    const error = this.errorOf(instance);
    const declaredInstance = this.instanceOf(declaredId);
    const allowed = this.errorOf(declaredInstance);
    if (error !== undefined && (allowed === undefined || !this.tables.typing.fits(error, allowed))) throw why(allowed !== undefined ? `can only throw '${this.tables.typing.show(allowed)}'` : "can't throw");
    const gives = this.returnOf(instance, { start: f.start, end: f.end });
    const declaredFor = this.instanceOf(declaredId);
    const wanted = this.returnOf(declaredFor, { start: declared.start, end: declared.end });
    if (!this.tables.typing.fits(gives, wanted)) throw why(`must return '${this.tables.typing.show(wanted)}', not '${this.tables.typing.show(gives)}'`);
  }

  // What a call of an instance may throw, as its caller sees it.
  /** @throws {CompileError} */
  errorOf(this: Mut<this>, id: InstanceId): Type | undefined {
    const throws = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).throws;
    if (throws === undefined) return undefined;
    const written = cloneTypeNode(throws);
    const scope = copyScope(this.tables.arenas.instanceOf(id).bindings);
    return this.resolver().resolveIn(scope, written);
  }

  /** @throws {CompileError} */
  returnOf(this: Mut<this>, id: InstanceId, at: Ref<Span>): Type {
    const f = cloneSignature(bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)));
    // A package's function gives what its signature made of its declaration for JS; a generic
    // one's definition gives what it declares, as each instance makes its own.
    if (f.js !== undefined && this.tables.arenas.instanceOf(id).concrete) {
      this.checkBody(id);
      return this.tables.arenas.instanceOf(id).returns;
    }
    const bindings = copyScope(this.tables.arenas.instanceOf(id).bindings);
    const declared = this.instancing().returnTypeOf(f, bindings);
    if (declared !== undefined && !this.describes(declared)) return declared;
    if (this.inProgress.has(id)) {
      if (f.generator === true) throw new CompileError("E0113", `a generator can't make another of itself, since its state would have to hold itself; loop inside one generator instead`, at.start, at.end);
      if (f.async === true) throw new CompileError("E0113", `an async function can't await another of itself, since its state would have to hold itself; loop inside one instead`, at.start, at.end);
      throw new CompileError("E0104", `'${f.name}' needs a return type annotation because it calls itself`, at.start, at.end);
    }
    this.checkBody(id);
    // What it was inferred to give, with the brands lowering left out of the compiled type.
    const checked = this.tables.arenas.instanceOf(id);
    return checked.branded !== undefined ? checked.branded.returns : checked.returns;
  }

  // The check of a generic body as written, before an instance's: a generic function's
  // definition, or the same member of its generic class's definition, with a closure's body
  // checked within the body it is written in.
  /** @throws {CompileError} */
  asWritten(this: Mut<this>, id: InstanceId): void {
    const parent = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).closure?.parent;
    if (parent !== undefined) {
      this.asWritten(parent);
      return;
    }
    const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
    let body = f.bodyId;
    const { start, end } = f;
    const generic = f.scope !== undefined && f.owner !== undefined ? this.tables.typing.rec(f.owner).generic : undefined;
    const template = generic !== undefined ? this.genericClasses().definedClass(generic.name)?.classId : undefined;
    if (template !== undefined) {
      for (const b of this.registry().bodiesOf(template)) {
        const other = this.tables.arenas.bodyOf(b);
        if (other.start === start && other.end === end) {
          body = b;
          break;
        }
      }
    }
    const written = this.definition(body);
    if (written !== id && !this.inProgress.has(written)) this.checkBody(written);
  }

  // A plain build compiles concrete instances only, and nothing reads the tables of another
  // once its own check and move check have ended. They are emptied here, with those of the
  // closures checked inside it, where they would otherwise be held to the end of codegen.
  shed(this: Mut<this>, id: InstanceId): void {
    if (this.tables.session.plain !== true) return;
    const checked = this.tables.arenas.instanceOf(id);
    if (checked.concrete || bodyOf(this.tables.arenas, checked).closure !== undefined) return;
    let waiting: InstanceId[] = [id];
    let apart: usize[] = [];
    while (waiting.length > 0) {
      let emptied = this.tables.arenas.instanceMut(waiting.pop()!);
      if (emptied.inner !== undefined) for (const c of emptied.inner!) waiting.push(c);
      if (emptied.lowered !== undefined) apart.push(emptied.lowered!);
      let fresh = emptyTables(this.tables.session.plain === true);
      emptied.types = fresh.types;
      emptied.locals = fresh.locals;
      emptied.calls = fresh.calls;
      emptied.setters = fresh.setters;
      emptied.coercions = fresh.coercions;
      emptied.jumps = fresh.jumps;
      emptied.borrowsFrom = fresh.borrowsFrom;
      emptied.raises = fresh.raises;
      emptied.caught = fresh.caught;
      emptied.patterns = fresh.patterns;
    }
    for (const at of apart) this.tables.arenas.dropLowered(at);
  }

  // Checks an instance with its type arguments in scope.
  /** @throws {CompileError} */
  checkBody(this: Mut<this>, id: InstanceId): void {
    if (this.done.has(id)) return;
    const outer = this.beingChecked;
    const outerDemanded = this.demanded;
    this.beingChecked = id;
    try {
      // An instance that differs from a checked one only in closures its body does nothing with
      // but call would be checked to the same result, so it takes a copy of that one's.
      const lender = this.lenderOf(id);
      let expected: Instance | undefined = undefined;
      if (lender !== undefined) {
        const copy = this.lent(id, lender.from, lender.at);
        if (!this.verifyLent) {
          this.tables.arenas.putInstance(copy);
          this.done.add(id);
          return;
        }
        expected = copy;
      }
      // A function checked only per instance lowers its body by its own types, so each instance
      // is checked and compiled from a copy of its own.
      const shared = this.tables.arenas.instanceOf(id).body;
      if (this.tables.arenas.instanceOf(id).concrete && perInstanceBody(this.tables, this.instancingState, shared)) {
        const apart = instanceCopy(this.tables, shared);
        this.tables.arenas.instanceMut(id).body = apart;
      }
      // A pass whose body made a new demand is thrown away, whatever it concluded, and the body
      // is checked again with the demanded types; each pass adds one, so this ends.
      for (;;) {
        this.demanded = 0;
        try {
          // A body sees its own names, not those of a body whose check needed it.
          const outerSight = this.resolver().enterSight(undefined);
          const scope = this.instancing().scopeOf(id);
          const outerScope = this.resolver().enterScope(scope);
          this.tables.rewrites.startCheck(this.tables.arenas.instanceOf(id).body);
          try {
            this.checkInstance(id, undefined, undefined, undefined);
          } finally {
            this.tables.rewrites.endCheck();
            this.resolverState.scope = outerScope;
            this.resolverState.sight = outerSight;
          }
        } catch (e) {
          this.inProgress.delete(id);
          // An assumption made by a check that failed is no result, for whoever reads it next.
          let stopped = this.tables.arenas.instanceMut(id);
          if (stopped.keeps === false) stopped.keeps = undefined;
          const body = this.tables.arenas.instanceOf(id).body;
          if (!(e instanceof CompileError)) throw e;
          // An instance made with a definition's placeholders that needs a type only a concrete
          // instance can compute, or of a body checked only per instance, stands for no code: each
          // concrete instance is checked itself.
          if (this.demanded === 0 && !this.definingGeneric && !this.tables.arenas.instanceOf(id).concrete && (perInstance(e) || perInstanceBody(this.tables, this.instancingState, body))) {
            this.done.add(id);
            return;
          }
          if (this.demanded === 0) {
            if (expected !== undefined) this.lentDiffers(id, lender!.from, `its own check fails: ${e.message}`);
            const thrown = this.tables.arenas.bodyOf(body).signature === true ? this.incompatible(body, e) : e;
            this.failed.set(body, thrown.clone());
            throw thrown;
          }
        }
        if (this.demanded === 0) {
          if (expected !== undefined) this.sameCheck(id, lender!.from, expected!);
          else this.lends(id);
          this.shed(id);
          return;
        }
        this.forget(id);
      }
    } finally {
      this.beingChecked = outer;
      this.demanded = outerDemanded;
    }
  }

  // What a closure is to a body that only calls it: what it takes, gives and throws, whether it
  // can run only once, and how a value of its type is copied and what it borrows. Nothing for
  // any value but a plain closure whose own body is checked.
  private callbackShape(this: Mut<this>, t: Type): string | undefined {
    const closure = this.tables.typing.lower(t);
    if (this.tables.typing.kindOf(closure) !== "closure") return undefined;
    const run = this.closureBodies.get(closure as ClosureType);
    if (run === undefined || !this.done.has(run)) return undefined;
    const written = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(run));
    if (written.closure === undefined || written.async === true || written.generator === true) return undefined;
    const r = this.tables.typing.rec(closure as ClosureType);
    let takes: string[] = [];
    for (const p of r.params) takes.push(this.tables.typing.keyId(p));
    const throws = r.throws === undefined ? "" : this.tables.typing.keyId(r.throws!);
    const borrows = `${this.tables.typing.isCopy(closure) ? "copy" : "own"},${this.tables.typing.holdsRef(closure) ? "ref" : ""},${this.tables.typing.holdsMut(closure) ? "mut" : ""}`;
    return `(${takes.join(",")})${this.tables.typing.keyId(r.returns)}!${throws}|${r.once !== undefined ? "once" : ""}|${borrows}`;
  }

  // What an instance's bindings spell to a lender whose only-called parameters are `at`: the
  // shape of the closure at each of those, and every other binding as it is.
  private lendKey(this: Mut<this>, bindings: Ref<Map<string, Type>>, at: Ref<usize[]>): string | undefined {
    let names = [...bindings.keys()];
    names.sort();
    let parts: string[] = [];
    for (const name of names) {
      const t = bindings.get(name)!;
      const k = name.startsWith("#") ? (parseInt(name.slice(1)) ?? -1) : -1;
      if (k < 0 || !at.includes(k as usize)) {
        parts.push(`${name}=${this.tables.typing.keyId(t)}`);
        continue;
      }
      const shape = this.callbackShape(t);
      if (shape === undefined) return undefined;
      parts.push(`${name}~${shape}`);
    }
    return parts.join("|");
  }

  // Records a checked instance as one others may take their check from, when its body only calls
  // the closures some of its parameters hold. One reading a lowered copy of its body can't lend:
  // its tables name that copy's nodes. Nor can one whose body writes closures of its own, since
  // each instance has its own for them.
  private lends(this: Mut<this>, id: InstanceId): void {
    const instance = this.tables.arenas.instanceOf(id);
    if (!instance.concrete || instance.lowered !== undefined || instance.retired === true) return;
    if (instance.inner !== undefined && instance.inner!.length > 0) return;
    const body = instance.body;
    const bindings = new Map<string, Type>([...instance.bindings]);
    let callbacks = false;
    for (const [name, t] of bindings) {
      if (!name.startsWith("#")) continue;
      const held = this.tables.typing.lower(t);
      if (this.tables.typing.kindOf(held) === "closure") callbacks = true;
    }
    if (!callbacks) return;
    let at = [...callbacksOnlyCalled(this.tables.arenas, this.tables.typing, id)];
    if (at.length === 0) return;
    at.sort((a, b) => (a < b ? -1 : 1));
    const key = this.lendKey(bindings, at);
    if (key === undefined) return;
    const spelled = at.join(",");
    const had = this.lenders.get(body);
    const found = had !== undefined && had!.some((l) => l.join(",") === spelled);
    if (!found) {
      let known: usize[][] = had !== undefined ? had!.map((l) => [...l]) : [];
      known.push(at);
      this.lenders.set(body, known);
    }
    const lent = lenderKey(body, spelled, key);
    if (!this.lentBy.has(lent)) this.lentBy.set(lent, id);
  }

  // The checked instance `id` may take its check from, and the parameters whose closures differ.
  private lenderOf(this: Mut<this>, id: InstanceId): { from: InstanceId; at: usize[] } | undefined {
    const instance = this.tables.arenas.instanceOf(id);
    if (!instance.concrete || instance.bindings.size === 0) return undefined;
    const body = instance.body;
    const known = this.lenders.get(body);
    if (known === undefined) return undefined;
    const bindings = new Map<string, Type>([...instance.bindings]);
    for (const l of known) {
      const key = this.lendKey(bindings, l);
      if (key === undefined) continue;
      const from = this.lentBy.get(lenderKey(body, l.join(","), key));
      if (from === undefined || from === id || !this.done.has(from)) continue;
      const lender = this.tables.arenas.instanceOf(from);
      if (lender.lowered !== undefined || lender.retired === true) continue;
      return { from, at: [...l] };
    }
    return undefined;
  }

  // `id`'s record as a copy of the check of `from`, which differs from it only in the closures at
  // `at`: a call of itself runs `id`, a call through one of those parameters runs `id`'s own
  // closure, and a call of the same function with other type arguments runs that function's
  // instance for `id`'s closures.
  /** @throws {CompileError} */
  private lent(this: Mut<this>, id: InstanceId, from: InstanceId, at: Ref<usize[]>): Instance {
    let copy = this.tables.arenas.instanceOf(from).clone();
    const body = copy.body;
    const given = new Map<string, Type>([...copy.bindings]);
    const taken = new Map<string, Type>([...this.tables.arenas.instanceOf(id).bindings]);
    copy.id = id;
    copy.symbol = this.tables.arenas.instanceOf(id).symbol;
    copy.bindings = new Map<string, Type>([...taken]);
    copy.depth = this.tables.arenas.instanceOf(id).depth;
    copy.inner = undefined;
    copy.keepsAssumedBy = undefined;
    let closures = new Map<InstanceId, InstanceId>();
    let theirs: Type[] = [];
    let ours: Type[] = [];
    for (const k of at) {
      const [their, mine] = [given.get(`#${k}`)!, taken.get(`#${k}`)!];
      theirs.push(their);
      ours.push(mine);
      const [run, runs] = [this.tables.typing.lower(their), this.tables.typing.lower(mine)];
      closures.set(this.closureBodies.get(run as ClosureType)!, this.closureBodies.get(runs as ClosureType)!);
    }
    for (const site of copy.calls.ids()) {
      const target = copy.calls.getById(site)!;
      if (target === from) {
        copy.calls.setValueById(site, id);
        continue;
      }
      const mine = closures.get(target);
      if (mine !== undefined) {
        copy.calls.setValueById(site, mine);
        continue;
      }
      if (this.tables.arenas.instanceOf(target).body !== body) continue;
      let bound = new Map<string, Type>();
      let swapped = false;
      for (const [name, t] of [...this.tables.arenas.instanceOf(target).bindings]) {
        const j = theirs.indexOf(t);
        if (j >= 0) swapped = true;
        bound.set(name, j >= 0 ? ours[j as usize]! : t);
      }
      if (!swapped) continue;
      const f = cloneSignature(this.tables.arenas.bodyOf(body));
      const made = this.instancing().instanceOf(f, bound).id;
      copy.calls.setValueById(site, made);
    }
    return copy;
  }

  // Stops the build: `id` would have taken the check of `from`, and its own check says otherwise.
  private lentDiffers(id: InstanceId, from: InstanceId, how: string): void {
    console.error(`fishc: ${this.tables.arenas.instanceOf(id).symbol} would take the check of ${this.tables.arenas.instanceOf(from).symbol}, but ${how}`);
    process.exit(70);
  }

  // Compares `id`'s own check with the copy it would have taken from `from`.
  private sameCheck(this: Mut<this>, id: InstanceId, from: InstanceId, expected: Ref<Instance>): void {
    const own = this.tables.arenas.instanceOf(id);
    const lender = this.tables.arenas.instanceOf(from);
    let theirs: Type[] = [];
    let ours: Type[] = [];
    for (const [name, t] of lender.bindings) {
      const mine = own.bindings.get(name)!;
      if (mine === t) continue;
      theirs.push(this.tables.typing.lower(t));
      ours.push(this.tables.typing.lower(mine));
    }
    const typed = (t: Type): Type => {
      const j = theirs.indexOf(t);
      return j >= 0 ? ours[j as usize]! : t;
    };
    if (typed(expected.returns) !== own.returns) this.lentDiffers(id, from, `it returns '${this.tables.typing.show(own.returns)}', not '${this.tables.typing.show(expected.returns)}'`);
    if ((expected.throws === undefined) !== (own.throws === undefined) || (expected.throws !== undefined && typed(expected.throws!) !== own.throws!)) this.lentDiffers(id, from, "what it throws differs");
    if (expected.keeps !== own.keeps) this.lentDiffers(id, from, "whether it keeps what it is lent differs");
    const sizes: [string, usize, usize][] = [["types", expected.types.size, own.types.size], ["calls", expected.calls.size, own.calls.size], ["coercions", expected.coercions.size, own.coercions.size], ["locals", expected.locals.size, own.locals.size], ["setters", expected.setters.size, own.setters.size], ["jumps", expected.jumps.size, own.jumps.size], ["borrows", expected.borrowsFrom.size, own.borrowsFrom.size], ["raises", expected.raises.size, own.raises.size], ["caught", expected.caught.size, own.caught.size], ["patterns", expected.patterns.size, own.patterns.size], ["consumes", expected.consumes.size, own.consumes.size]];
    for (const [what, a, b] of sizes) if (a !== b) this.lentDiffers(id, from, `its ${what} hold ${b} entries, not ${a}`);
    for (const site of expected.types.ids()) {
      const a = expected.types.getById(site)!;
      const b = own.types.getById(site);
      if (b === undefined) this.lentDiffers(id, from, `the expression ${site} has no type`);
      else if (typed(a) !== b) this.lentDiffers(id, from, `the expression ${site} has type '${this.tables.typing.show(b)}', not '${this.tables.typing.show(a)}'`);
    }
    for (const site of expected.calls.ids()) {
      const a = expected.calls.getById(site)!;
      const b = own.calls.getById(site);
      if (b === undefined) this.lentDiffers(id, from, `the call ${site} runs nothing`);
      else if (a !== b) this.lentDiffers(id, from, `the call ${site} runs ${this.tables.arenas.instanceOf(b).symbol}, not ${this.tables.arenas.instanceOf(a).symbol}`);
    }
    for (const site of expected.coercions.ids()) {
      const a = expected.coercions.getById(site)!;
      const b = own.coercions.getById(site);
      if (b === undefined || typed(a) !== b) this.lentDiffers(id, from, `the coercion at ${site} differs`);
    }
    for (const node of expected.consumes) if (!own.consumes.has(node)) this.lentDiffers(id, from, `the place ${node} is handed over in one and not the other`);
  }

  // Clears what checking an instance recorded, for another pass: its tables and its closures.
  // A callee checked during the pass stays checked, closures and all.
  forget(this: Mut<this>, id: InstanceId): void {
    let instance = this.tables.arenas.instanceMut(id);
    instance.types.clear();
    instance.locals.clear();
    instance.calls.clear();
    instance.setters.clear();
    instance.coercions.clear();
    instance.jumps.clear();
    instance.borrowsFrom.clear();
    instance.raises.clear();
    instance.raisedAt = undefined;
    instance.caught.clear();
    instance.consumes.clear();
    instance.patterns.clear();
    instance.copiesOut.clear();
    instance.returns = "void";
    instance.throws = undefined;
    const apart = instance.lowered;
    instance.lowered = undefined;
    instance.envs = undefined;
    instance.dyns = undefined;
    instance.made = undefined;
    instance.predicates = undefined;
    instance.narrowedFields = undefined;
    instance.absent = undefined;
    // A closure checked within a discarded pass isn't in progress any more either.
    let inside: InstanceId[] = [];
    for (const c of this.inProgress) if (this.within(c, id)) inside.push(c);
    for (const c of inside) this.inProgress.delete(c);
    let kept: InstanceId[] = [];
    let retired: InstanceId[] = [];
    for (const c of this.closures) {
      if (!this.within(c, id)) kept.push(c);
      else if (c !== id) retired.push(c);
    }
    this.closures = kept;
    for (const c of retired) this.tables.arenas.instanceMut(c).retired = true;
    if (apart !== undefined) this.tables.arenas.dropLowered(apart);
    this.views.delete(id);
    this.done.delete(id);
    this.inProgress.delete(id);
  }

  // Whether an instance is `root`, or a closure written inside it.
  private within(c: InstanceId, root: InstanceId): boolean {
    if (c === root) return true;
    const closure = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(c)).closure;
    return closure !== undefined && this.within(closure.parent, root);
  }

  // `instanceChecked`, its time given to the file holding the body when timing.
  /** @throws {CompileError} */
  checkInstance(this: Mut<this>, id: InstanceId, outer: Mut<BodyState> | undefined, outerSt: Mut<ContextState> | undefined, outerExprs: Mut<ExpressionsState> | undefined): void {
    const timing = fileStart(this.tables.session);
    const at = timing.timing ? bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).start : 0;
    try {
      this.instanceChecked(id, outer, outerSt, outerExprs);
    } finally {
      fileEnd(this.tables.session, at, "check", timing);
    }
  }

  /** @throws {CompileError} */
  private instanceChecked(this: Mut<this>, id: InstanceId, outer: Mut<BodyState> | undefined, outerSt: Mut<ContextState> | undefined, outerExprs: Mut<ExpressionsState> | undefined): void {
    this.tables.counts.checks++;
    const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
    // A comptime parameter's value is the instance's own; one called from C, or kept in an async
    // function's or a generator's state, or given to an accessor, has no instance per value.
    const fixedParam = f.params.find((p) => p.comptime);
    const fixedAt = fixedParam !== undefined ? { start: fixedParam.start, end: fixedParam.end } : undefined;
    const foreign = f.foreign === true;
    const rust = f.rust !== undefined;
    const accessor = f.accessor === true;
    const abstract = f.abstract === true;
    const js = f.js !== undefined;
    const pausable = f.async === true || f.generator === true;
    const exported = f.exported === true;
    const abstractSignature = abstract ? cloneSignature(f) : undefined;
    if (fixedAt !== undefined && foreign && !rust) throw new CompileError("E1002", "a C function can't take a comptime parameter: C takes every argument at run time", fixedAt.start, fixedAt.end);
    if (fixedAt !== undefined && accessor) throw new CompileError("E1102", "an accessor can't take a comptime parameter, since a read or an assignment gives it no value while compiling", fixedAt.start, fixedAt.end);
    if (foreign) {
      this.foreignSignature(id);
      return;
    }
    if (abstract) {
      const bindings = new Map<string, Type>([...this.tables.arenas.instanceOf(id).bindings]);
      const returns = this.instancing().returnTypeOf(abstractSignature!, bindings) ?? "void";
      {
        let record = this.tables.arenas.instanceMut(id);
        record.returns = returns;
      }
      this.done.add(id);
      return;
    }
    if (js) {
      this.jsSignature(id);
      return;
    }
    if (fixedAt !== undefined && pausable) throw unsupported("comptime parameters on async functions and generators", fixedAt);
    if (fixedAt !== undefined && exported) throw new CompileError("E1003", "an exported function can't take a comptime parameter, since C calls it with run-time values", fixedAt.start, fixedAt.end);
    this.inProgress.add(id);
    let state = new BodyState(id, outer, outerSt, outerExprs);
    let st = new ContextState();
    let exprs = new ExpressionsState(false);
    let checker = new BodyChecker(this, state, st, exprs);
    checker.prepare();
    checker.check();
  }
}

// A class's members, for interface satisfaction, read through the checker.
class ClassMembers implements Members {
  cx: Mut<Checker>;

  constructor(cx: Mut<Checker>) {
    this.cx = cx;
  }

  typing(this: Mut<this>): Mut<Typing> {
    return this.cx.tables.typing;
  }

  typingView(): Ref<Typing> {
    return this.cx.tables.typing;
  }

  arenas(): Ref<Arenas> {
    return this.cx.tables.arenas;
  }

  assuming(this: Mut<this>): Mut<Set<string>> {
    return this.cx.assuming;
  }

  refused(this: Mut<this>): Mut<Refused[]> {
    return this.cx.refused;
  }

  /** @throws {CompileError} */
  classIdOf(this: Mut<this>, t: ClassType): ClassId {
    return this.cx.registry().classIdOf(t);
  }

  /** @throws {CompileError} */
  returnOf(this: Mut<this>, id: BodyId, at: Span): Type {
    const instance = this.cx.definition(id);
    return this.cx.returnOf(instance, at);
  }

  /** @throws {CompileError} */
  throwsOf(this: Mut<this>, id: BodyId): Type | undefined {
    const throws = this.cx.tables.arenas.bodyOf(id).throws;
    if (throws === undefined) return undefined;
    const written = cloneTypeNode(throws);
    const def = this.cx.definition(id);
    const scope = this.cx.instancing().scopeOf(def);
    return this.cx.resolver().resolveIn(scope, written);
  }

  // A generic method's, with its own type parameters standing for themselves.
  /** @throws {CompileError} */
  paramTypesOf(this: Mut<this>, id: BodyId): Type[] {
    const b = cloneSignature(this.cx.tables.arenas.bodyOf(id));
    if (!hasOwnTypeParams(b)) return this.cx.instancing().declaredParams(b);
    const def = this.cx.definition(id);
    const scope = this.cx.instancing().scopeOf(def);
    return this.cx.instancing().paramTypes(def, scope);
  }

  bodyIdNamed(name: string): BodyId | undefined {
    return this.cx.byName.get(name);
  }

  /** @throws {CompileError} */
  replaced(this: Mut<this>, t: Type, swap: Ref<TypeMap<Type, Type>>): Type {
    return this.cx.replaced(t, swap);
  }

  /** @throws {CompileError} */
  typeParamsOf(this: Mut<this>, id: BodyId): Type[] {
    const def = this.cx.definition(id);
    const scope = this.cx.instancing().scopeOf(def);
    let out: Type[] = [];
    const params = this.cx.tables.arenas.bodyOf(id).typeParams;
    if (params !== undefined) for (const p of params) if (!isLifetime(p)) out.push(scope.get(p.name)!);
    return out;
  }
}

// What one body's check keeps while it runs. Its checker is a view over it and the Checker,
// made where it is used, and a closure's checker reaches the state of the body it is written
// in, and that body's expression state, through `outer` and `outerExprs`.
class BodyState {
  instanceId: InstanceId;
  // How many destructuring temporaries the body has named, which numbers them within it, so a
  // body's names don't depend on what was checked before it.
  parts: usize = 0;
  // The body a closure is written in, which its body reaches back into as it is checked.
  outer: Mut<BodyState> | undefined;
  outerSt: Mut<ContextState> | undefined;
  outerExprs: Mut<ExpressionsState> | undefined;
  declared: Type | undefined;
  // A generator's declared `Generator<T>`, or an async one's `AsyncGenerator<T>`, says what it
  // yields; calling it gives its own type.
  generatorType: GeneratorType | undefined;
  generatorName: string;
  yielded: Type | undefined;
  // What `next(x)` sends, which a `yield` whose value is used gives.
  sends: Type | undefined;
  // What a generator declaring `Generator<T, R>` returns.
  returned: Type | undefined;
  // An async function's declared `Promise<T>` says what it gives once awaited; its `return`s
  // give that, and calling it gives its own future, which runs nothing until awaited.
  future: FutureType | undefined;
  trait: InterfaceType | undefined;
  // A function returning a generic function type returns the one generic function it gives.
  family: FunctionType | undefined;
  inferred: Type | undefined;
  // How many statements with a `finally` enclose the code being checked, and how many of their
  // `finally` blocks.
  finalizing: usize;
  finalizers: usize;
  // The `await using` bindings whose scopes enclose the code being checked, innermost last.
  awaited: Awaited[];
  // This body's sight in the resolver's state, which holds the scopes its bindings are declared in.
  sight: usize;
  targets: Target[];
  // What the conditions guarding the code being checked prove, and what assignments set,
  // innermost last.
  facts: Facts[];
  // Each binding written so far, in order, and where: a write forgets what was known of it.
  written: { local: string; at: usize }[];
  // The names closures and nested functions in the body assign, which never narrow outside them.
  closureAssigned: Set<string>;
  // The bindings nested functions lend mutably, which never narrow once one is seen.
  nestedLent: Set<LocalId>;
  // The roots of field paths, a binding's id or `this`, that a closure or nested function changes,
  // whose paths never narrow once one is seen.
  closureChanged: Set<string>;
  // Each read of a binding as narrowed, in order, and for each loop being checked, how many facts
  // and such reads there were where it starts.
  // Each read of a binding or field path as narrowed, by the read's node id.
  narrowReads: { local: string; at: usize }[];
  loops: { facts: usize; reads: usize }[];
  // The list being checked and the place in it, for a statement that becomes several.
  // The statement being checked directly in a list, by id, and what is to go after it there.
  walking: usize | undefined;
  after: Stmt[];
  // For each enclosing `try`, the errors its block raises so far, where and of what type.
  handlers: [Expr | Stmt, Type][][];
  // How many comptime blocks or expressions the code being checked is inside, and for each
  // block, how many targets were open when it began, which nothing inside may jump to.
  comptimeDepth: usize;
  floors: usize[];
  // Each narrowed `Mut` given a whole value of another member, in order.
  changed: LocalId[];
  // The id of the expression an expression statement being checked consists of.
  whole: usize | undefined;
  assigned: Set<string>;
  // The parameters the body assigns, an inner binding of the same name aside.
  assignedParams: Set<LocalId>;
  copiedParams: { local: Local; nested: string; at: Span }[];
  // How many scopes enclose each binding's declaration.
  depths: Map<LocalId, usize>;
  // Bindings declared directly in a switch case body whose checking has finished.
  caseOnly: Set<LocalId>;
  // A constructor's fields are unset until assigned, so until then `this` may only appear as
  // the target of an assignment to one of them, and the constructor can't return.
  unset: Set<string>;
  exempt: usize | undefined;
  // Whether the constructor has assigned a field, an initializer's or its base's included. A
  // `new` that fails drops nothing, so from then on nothing in the constructor may throw.
  built: boolean;
  // A closure sees the `this` of the body it is written in, which it only reads.
  enclosing: Body["self"];
  // What the function may throw: any value's type. An arrow with none written takes it from the
  // function type it is given as, as it does its parameters' types, or else from what its body
  // can throw; a nested function declares its own.
  contextual: FunctionType | undefined;
  inferring: [Expr | Stmt, Type][] | undefined;
  errorType: Type | undefined;
  params: Type[];
  // A field initializer runs before the constructor's body, out of reach of its parameters.
  hidden: boolean;

  constructor(instanceId: InstanceId, outer: Mut<BodyState> | undefined, outerSt: Mut<ContextState> | undefined, outerExprs: Mut<ExpressionsState> | undefined) {
    this.instanceId = instanceId;
    this.outer = outer;
    this.outerSt = outerSt;
    this.outerExprs = outerExprs;
    this.declared = undefined;
    this.generatorType = undefined;
    this.generatorName = "";
    this.yielded = undefined;
    this.sends = undefined;
    this.returned = undefined;
    this.future = undefined;
    this.trait = undefined;
    this.family = undefined;
    this.inferred = undefined;
    this.finalizing = 0;
    this.finalizers = 0;
    this.awaited = [];
    this.sight = 0;
    this.targets = [];
    this.facts = [];
    this.written = [];
    this.closureAssigned = new Set<string>();
    this.nestedLent = new Set<LocalId>();
    this.closureChanged = new Set<string>();
    this.narrowReads = [];
    this.loops = [];
    this.walking = undefined;
    this.after = [];
    this.handlers = [];
    this.comptimeDepth = 0;
    this.floors = [];
    this.changed = [];
    this.whole = undefined;
    this.assigned = new Set<string>();
    this.assignedParams = new Set<LocalId>();
    this.copiedParams = [];
    this.depths = new Map<LocalId, usize>();
    this.caseOnly = new Set<LocalId>();
    this.unset = new Set<string>();
    this.exempt = undefined;
    this.built = false;
    this.enclosing = undefined;
    this.contextual = undefined;
    this.inferring = undefined;
    this.errorType = undefined;
    this.params = [];
    this.hidden = false;
  }
}

class BodyChecker implements Context, GuardHost {
  cx: Mut<Checker>;
  state: Mut<BodyState>;
  st: Mut<ContextState>;
  exprsState: Mut<ExpressionsState>;

  constructor(cx: Mut<Checker>, state: Mut<BodyState>, st: Mut<ContextState>, exprsState: Mut<ExpressionsState>) {
    this.cx = cx;
    this.state = state;
    this.st = st;
    this.exprsState = exprsState;
  }

  // A view of the checker of the body this closure is written in.
  outerChecker(this: Mut<this>): BodyChecker {
    return new BodyChecker(this.cx, this.state.outer!, this.state.outerSt!, this.state.outerExprs!);
  }

  // The body being checked.
  f(): Ref<Body> {
    return this.cx.tables.arenas.bodyOf(this.cx.tables.arenas.instanceOf(this.state.instanceId).body);
  }
  // The instance being checked, and its tables, read from the arena.
  instance(this: Mut<this>): Mut<Instance> {
    return this.cx.tables.arenas.instanceMut(this.state.instanceId);
  }
  held(): Ref<Instance> {
    return this.cx.tables.arenas.instanceOf(this.state.instanceId);
  }
  view(): Ref<Tables> {
    return this.cx.tables;
  }
  types(this: Mut<this>): Mut<Instance["types"]> {
    return this.instance().types;
  }
  locals(this: Mut<this>): Mut<Instance["locals"]> {
    return this.instance().locals;
  }
  coercions(this: Mut<this>): Mut<Instance["coercions"]> {
    return this.instance().coercions;
  }
  calls(this: Mut<this>): Mut<Instance["calls"]> {
    return this.instance().calls;
  }
  setters(this: Mut<this>): Mut<Instance["setters"]> {
    return this.instance().setters;
  }
  jumps(this: Mut<this>): Mut<Instance["jumps"]> {
    return this.instance().jumps;
  }
  patterns(this: Mut<this>): Mut<Instance["patterns"]> {
    return this.instance().patterns;
  }
  copiesOut(this: Mut<this>): Mut<Instance["copiesOut"]> {
    return this.instance().copiesOut;
  }
  borrowsFrom(this: Mut<this>): Mut<Instance["borrowsFrom"]> {
    return this.instance().borrowsFrom;
  }
  typing(): Ref<Typing> {
    return this.cx.tables.typing;
  }
  tables(this: Mut<this>): Mut<Tables> {
    return this.cx.tables;
  }
  decls(): Ref<Declarations> {
    return this.cx.decls;
  }
  byName(): Ref<Map<string, BodyId>> {
    return this.cx.byName;
  }
  classes(): Ref<Map<string, ClassId>> {
    return this.cx.classes;
  }
  enums(): Ref<Map<string, EnumInfo>> {
    return this.cx.enums;
  }

  /** @throws {CompileError} */
  inferArgs(this: Mut<this>, node: Ref<TypeNode>, arg: Type, names: Ref<Set<string>>, bindings: Mut<Map<string, Type>>, at: Ref<Span>): void {
    infer(this.cx.tables, this.cx.decls, node, arg, names, bindings, at);
  }

  checking(): InstanceId {
    return this.state.instanceId;
  }
  library(): boolean {
    return this.cx.library;
  }
  macroBody(id: BodyId): boolean {
    return this.cx.macroBodies.has(id);
  }


  // Reads what the body declares: its return, yield and error types, its receiver, captures and
  // parameters, before its statements are checked.
  /** @throws {CompileError} */
  prepare(this: Mut<this>): void {
    // A closure returns the number type the function type it meets returns, so its literals
    // take that type.
    const expected = this.f().closure?.expected;
    const given = expected !== undefined ? this.cx.tables.typing.rec(expected).returns : undefined;
    if (this.f().closure === undefined) {
      const instanceId = this.instance().id;
      const scope = this.cx.instancing().scopeOf(instanceId);
      const signature = cloneSignature(this.f());
      this.state.declared = this.cx.instancing().returnTypeOf(signature, scope);
    } else if (this.f().returnType !== undefined) {
      const written = cloneTypeNode(this.f().returnType!);
      const resolved = this.cx.resolver().resolveType(written);
      // An async closure's `Promise<T>` describes its own result, as a declared function's does.
      this.state.declared = this.f().async === true ? resolved : this.cx.tables.typing.stored(resolved);
    } else this.state.declared = given !== undefined && isNumeric(given) ? given : undefined;
    if (this.f().generator === true && this.instance().generator === undefined) {
      const symbol = this.instance().symbol;
      const concrete = this.instance().concrete;
      const name = this.f().name;
      const async = this.f().async === true;
      const generator = this.cx.tables.typing.generatorType(name, concrete, async, symbol);
      const made = madeBy(this.cx.tables.typing, generator, symbol);
      this.instance().generator = made;
    }
    this.state.generatorType = this.f().generator === true ? this.instance().generator : undefined;
    this.state.generatorName = (this.f().async === true) ? "AsyncGenerator" : "Generator";
    this.state.yielded = this.state.generatorType !== undefined && this.state.declared !== undefined ? this.cx.tables.typing.generatorElement(this.state.declared, this.f().async === true) : undefined;
    // What `next(x)` sends, which a `yield` whose value is used gives.
    const declaredSends = this.state.generatorType !== undefined && this.state.declared !== undefined ? this.cx.tables.typing.generatorSends(this.state.declared) : undefined;
    this.state.sends = declaredSends;
    const generatorType = this.state.generatorType;
    if (generatorType !== undefined && declaredSends !== undefined) {
      const sends = this.instance().concrete ? this.cx.tables.typing.lowerKeepingBrands(declaredSends) : declaredSends;
      const r = { ...this.cx.tables.typing.rec(generatorType), sends };
      this.cx.tables.typing.setRec(generatorType, r);
    }
    const declaredReturns = generatorType !== undefined && this.state.declared !== undefined ? this.cx.tables.typing.generatorReturns(this.state.declared) : undefined;
    this.state.returned = declaredReturns;
    if (generatorType !== undefined && declaredReturns !== undefined) {
      const returns = this.instance().concrete ? this.cx.tables.typing.lowerKeepingBrands(declaredReturns) : declaredReturns;
      const r = { ...this.cx.tables.typing.rec(generatorType), returns };
      this.cx.tables.typing.setRec(generatorType, r);
    }
    if (generatorType !== undefined && this.state.declared !== undefined && this.state.yielded === undefined) throw new CompileError("E0606", `${this.f().async === true ? "an async" : "a"} generator function's return type is '${this.state.generatorName}<T>', the type of what it yields`, this.f().returnType!.start, this.f().returnType!.end);
    if (this.state.generatorType !== undefined) this.state.declared = undefined;
    const yielded = this.state.yielded;
    if (yielded !== undefined && this.cx.tables.typing.holdsRef(yielded)) throw unsupported("generators yielding references", this.f().returnType!);
    const futureMade = this.f().async === true && this.f().generator !== true;
    if (futureMade && this.instance().future === undefined) {
      const symbol = this.instance().symbol;
      const concrete = this.instance().concrete;
      const name = this.f().name;
      const future = this.cx.tables.typing.futureType(name, concrete, symbol);
      const made = madeBy(this.cx.tables.typing, future, symbol);
      this.instance().future = made;
    }
    this.state.future = futureMade ? this.instance().future : undefined;
    if (this.state.future !== undefined && this.state.declared !== undefined) {
      const gives = this.cx.tables.typing.promiseElement(this.state.declared);
      if (gives === undefined) throw new CompileError("E0305", "an async function's return type is 'Promise<T>', the type of what it gives once awaited", this.f().returnType!.start, this.f().returnType!.end);
      this.state.declared = gives;
    }
    // A function returning an interface returns its one concrete type, which must satisfy it.
    const returned = this.cx.recOf(this.state.declared);
    this.state.trait = returned?.kind === "interface" ? (this.state.declared as InterfaceType) : undefined;
    this.state.family = returned?.kind === "function" && returned.generic !== undefined ? (this.state.declared as FunctionType) : undefined;
    if (this.state.trait !== undefined || this.state.family !== undefined) this.state.declared = undefined;
    this.st.awaitable = new NodeSet<Expr>();
    this.st.yieldable = new NodeSet<Expr>();
    this.state.finalizing = 0;
    this.state.finalizers = 0;
    this.state.awaited = [];
    const outerSight = this.state.outer !== undefined ? this.state.outer.sight : undefined;
    const sightOf = this.f().bodyId;
    this.state.sight = this.cx.resolver().openSight(sightOf, outerSight);
    this.cx.resolver().setSight(this.state.sight);
    this.state.targets = [];
    this.state.facts = [];
    this.state.handlers = [];
    this.state.comptimeDepth = 0;
    this.state.floors = [];
    this.state.changed = [];
    this.state.assigned = assignedNames(this.f().body);
    this.state.written = [];
    this.state.closureAssigned = closureAssigned(this.f().body);
    this.state.nestedLent = new Set();
    this.state.closureChanged = new Set();
    this.state.narrowReads = [];
    this.state.loops = [];
    this.st.changedParams = new Set();
    this.state.assignedParams = new Set();
    this.state.copiedParams = [];
    this.state.depths = new Map<LocalId, usize>();
    this.state.caseOnly = new Set<LocalId>();
    const selfType = this.f().self?.type;
    this.state.unset = this.f().self?.constructor === true ? new Set([...this.cx.registry().classOf(selfType!).required]) : new Set<string>();
    this.st.superCall = this.f().self?.constructor === true && this.cx.tables.typing.rec(this.f().self!.type).base !== undefined ? (this.f().body.find((s) => !this.cx.tables.prologues.has(s)) as Extract<Stmt, { kind: "expr" }>).expr : undefined;
    if (this.st.superCall !== undefined) this.state.unset.add(SUPER);
    this.state.built = false;

    // In a member of a generic class's instance, `this` is the class made from the type
    // parameters as this body sees them, so it reads through their bounds as the definition did.
    const genericName = selfType !== undefined ? this.cx.tables.typing.rec(selfType).generic?.name : undefined;
    let viewed: ClassType | undefined = undefined;
    if (genericName !== undefined) {
      const names = this.cx.registry().classOf(selfType!).node.typeParams.map((p) => p.name);
      const start = this.f().start;
      let args: Type[] = [];
      for (const name of names) {
        const id = nextId(this.cx.tables.ids);
        const ref: TypeNode = { id, kind: "ref", name, args: [], start, end: start };
        args.push(this.cx.resolver().resolveType(ref));
      }
      const at = { start, end: this.f().end };
      viewed = this.cx.genericClasses().classNamed(genericName, args, at, true)!;
    }
    this.state.enclosing = this.f().closure !== undefined ? selfOf(this.cx.tables.arenas, this.f()) : undefined;
    const enclosing = this.state.enclosing === undefined ? undefined : { ...this.state.enclosing };
    const own = this.f().self === undefined ? undefined : { ...this.f().self! };
    if (this.f().closure !== undefined) this.st.self = enclosing !== undefined ? { ...enclosing, constructor: false, mutable: false, owned: false } : undefined;
    // A method that changes its object from within sees it as a mutating method does.
    else this.st.self = own !== undefined ? { ...own, type: viewed ?? own.type, mutable: own.mutable || own.interior === true } : undefined;
    this.st.owning = this.f().closure !== undefined && (this.f().async === true || this.f().closure!.move === true);
    this.st.owner = this.f().closure !== undefined ? this.closureOwner(this.f()) : this.f().declared ?? (this.f().owner !== undefined && this.f().owner === this.f().self?.type ? this.st.self!.type : this.f().owner);
    this.st.syncMain = this.cx.tables.timerMains.hasId(this.f().id);
    this.st.closing = this.f().closure !== undefined;
    this.st.generator = this.f().generator === true;
    this.st.runtime = !this.cx.library && this.cx.funcs.some((g) => this.cx.tables.arenas.bodyOf(g).name === "main" && this.cx.tables.arenas.bodyOf(g).async === true);
    this.st.locked = this.f().closure?.expected === undefined ? undefined : this.cx.tables.typing.lockCallbacks.get(this.f().closure!.expected!);
    this.st.sharing = this.f().closure?.expected !== undefined && this.cx.tables.typing.sharedCallbacks.has(this.f().closure!.expected!);
    this.st.counting = this.f().closure?.expected !== undefined && this.cx.tables.typing.rcCallbacks.has(this.f().closure!.expected!);
    this.st.grouping = this.f().closure?.expected !== undefined && this.cx.tables.typing.groupCallbacks.has(this.f().closure!.expected!);
    this.st.async = this.f().async === true;
    this.st.unsafe = this.f().closure?.unsafe === true;
    this.exprsState.unsafeDepth = this.st.unsafe ? 1 : 0;

    // A call leaves out only the last parameters, so none may be required after an optional one.
    const late = this.f().params.find((p, i) => !p.optional && !p.rest && this.f().params.slice(0, i).some((q) => q.optional));
    if (late !== undefined) throw new CompileError("E0408", "a required parameter can't follow an optional one; move it before them, or make it optional too", late.start, late.end);
    const contextual = this.f().closure?.expected;
    this.state.contextual = this.f().closure !== undefined && this.f().throws === undefined && this.f().closure!.self === undefined && this.f().async !== true && contextual !== undefined && !this.cx.tables.typing.openThrows.has(contextual) ? contextual : undefined;
    const fresh: [Expr | Stmt, Type][] = [];
    this.state.inferring = this.f().closure !== undefined && this.f().throws === undefined && this.f().closure!.self === undefined && this.state.contextual === undefined ? fresh : undefined;
    const throwsNode = this.f().throws === undefined ? undefined : cloneTypeNode(this.f().throws!);
    this.state.errorType = throwsNode !== undefined ? this.cx.resolver().resolveType(throwsNode) : this.state.contextual !== undefined ? this.cx.tables.typing.rec(this.state.contextual).throws : undefined;
    if (this.state.errorType === "void") throw new CompileError("E0118", "a function can't throw 'void'; throw a value", this.f().throws!.start, this.f().throws!.end);
    if (this.state.errorType !== undefined && this.cx.tables.typing.holdsRef(this.state.errorType)) throw unsupported("errors holding references", this.f().throws!);
    this.instance().throws = this.state.errorType;
    // Advancing a generator runs its body, so that is what throws, not calling it.
    const errorType = this.state.errorType;
    if (generatorType !== undefined && errorType !== undefined) {
      const throws = this.instance().concrete ? this.cx.tables.typing.lower(errorType) : errorType;
      const r = { ...this.cx.tables.typing.rec(generatorType), throws };
      this.cx.tables.typing.setRec(generatorType, r);
    }
    if (this.f().closure !== undefined) this.state.params = this.closureParams();
    else {
      const checking = this.instance().id;
      const scope = this.cx.instancing().scopeOf(checking);
      this.state.params = this.cx.instancing().paramTypes(checking, scope);
    }
    // An owned parameter is the body's own, as a `let` is; one holding a reference keeps the
    // caller's lifetime, which a new value could outlive.
    const count = this.f().params.length;
    for (let i: usize = 0; i < count; i++) {
      const p = cloneParam(this.f().params[i]!);
      const type = this.state.params[i]!;
      // A group closure's group stays the one it was called with: its tasks' errors are laid
      // out as that group's await throws them.
      this.declare(paramName(p), type, !this.cx.tables.typing.holdsRef(type) && !this.st.grouping, true, { ...p });
      if (assignsOwn(this.f().body, paramName(p))) {
        const id = this.locals().get(p)!;
        this.state.assignedParams.add(id);
      }
    }
    this.state.hidden = false;
  }
  // The expression checker, made over this body where it is used.
  exprs(this: Mut<this>): Expressions<BodyChecker> {
    return new Expressions(this);
  }

  members(this: Mut<this>): Members {
    return this.cx.members();
  }


  /** @throws {CompileError} */
  enumInstance(this: Mut<this>, name: string, args: Type[], at: Ref<Span>): EnumInstance {
    return this.cx.resolver().enumInstance(name, args, at);
  }

  /** @throws {CompileError} */
  enumMember(this: Mut<this>, name: string, member: string): LiteralType | undefined {
    return this.cx.enumMember(name, member);
  }

  /** @throws {CompileError} */
  enumMemberNames(this: Mut<this>, name: string): string[] {
    return this.cx.enumMemberNames(name);
  }

  /** @throws {CompileError} */
  construct(this: Mut<this>, name: string, typeArgs: Ref<TypeNode[]>, argTypes: Type[], at: Ref<Span>): ClassId | undefined {
    const made = this.cx.genericClasses().construct(name, typeArgs, argTypes, at);
    return made !== undefined ? made.classId : undefined;
  }

  templateParams(this: Mut<this>, name: string): Param[] | undefined {
    return this.cx.templateParams(name);
  }

  definedClass(this: Mut<this>, name: string): ClassId | undefined {
    return this.cx.genericClasses().definedClass(name)?.classId;
  }

  /** @throws {CompileError} */
  returnOf(this: Mut<this>, instanceId: InstanceId, at: Ref<Span>): Type {
    return this.cx.returnOf(instanceId, at);
  }

  /** @throws {CompileError} */
  resultOf(this: Mut<this>, instanceId: InstanceId, at: Ref<Span & Id>): Type {
    return this.cx.resultOf(instanceId, at);
  }

  /** @throws {CompileError} */
  sourcesOf(this: Mut<this>, instanceId: InstanceId, args: Ref<Expr[]>, receiver: Ref<Expr> | undefined, at: Ref<Span>, lent: Ref<boolean[]>): Expr[] {
    return this.cx.sourcesOf(instanceId, args, receiver, at, lent);
  }

  /** @throws {CompileError} */
  classOf(this: Mut<this>, t: ClassType): ClassId {
    return this.cx.registry().classOf(t).classId;
  }

  /** @throws {CompileError} */
  instanceOf(this: Mut<this>, f: BodyId, bindings: Map<string, Type> | undefined): InstanceId {
    const sig = cloneSignature(this.cx.tables.arenas.bodyOf(f));
    return this.cx.instancing().instanceOf(sig, bindings).id;
  }

  /** @throws {CompileError} */
  instantiate(this: Mut<this>, f: BodyId, typeArgs: Ref<TypeNode[]>, args: Ref<Expr[]>, argTypes: Type[], at: Ref<Span & Id>): InstanceId {
    const sig = cloneSignature(this.cx.tables.arenas.bodyOf(f));
    return this.cx.instancing().instantiate(sig, typeArgs, args, argTypes, at).id;
  }

  /** @throws {CompileError} */
  paramTypes(this: Mut<this>, instanceId: InstanceId): Type[] {
    return this.cx.instancing().paramTypes(instanceId);
  }

  names(this: Mut<this>, at: usize): string[] {
    return [...this.inScope(), ...this.cx.reached([...this.cx.byName.keys()].map((n) => n.replace(/^const /, "")), at)];
  }

  classNames(at: usize): string[] {
    return this.cx.reached([...this.cx.classes.keys(), ...this.cx.templates.keys()], at);
  }

  /** @throws {CompileError} */
  asWritten(this: Mut<this>) {
    this.cx.asWritten(this.state.instanceId);
  }

  envOf(this: Mut<this>, e: Ref<Expr>, of: InstanceId, env: LocalId[]): void {
    let inst = this.instance();
    if (inst.envs !== undefined) inst.envs.set(cloneExpr(e), { of, env });
    else {
      let made = new NodeMap<Expr, { of: InstanceId; env: LocalId[] }>();
      made.set(cloneExpr(e), { of, env });
      inst.envs = made;
    }
  }

  dynOf(this: Mut<this>, e: Ref<Expr>, table: DynTable): void {
    let inst = this.instance();
    if (inst.dyns !== undefined) inst.dyns.set(cloneExpr(e), table);
    else {
      let made = new NodeMap<Expr, DynTable>();
      made.set(cloneExpr(e), table);
      inst.dyns = made;
    }
  }

  private markUnreached(this: Mut<this>, s: Ref<Stmt>): void {
    let inst = this.instance();
    if (inst.unreached !== undefined) inst.unreached.add(cloneStmt(s));
    else {
      let made = new NodeSet<Stmt>();
      made.add(cloneStmt(s));
      inst.unreached = made;
    }
  }
  private recordIterator(this: Mut<this>, s: Ref<Stmt>, call: Expr): void {
    let inst = this.instance();
    if (inst.iterators !== undefined) inst.iterators.set(cloneStmt(s), call);
    else {
      let made = new NodeMap<Stmt, Expr>();
      made.set(cloneStmt(s), call);
      inst.iterators = made;
    }
  }

  // A match arm runs in a scope of its own, holding the names its pattern binds.
  enterArm(this: Mut<this>): void {
    this.pushScope(new Map<string, LocalId>());
  }

  leaveArm(this: Mut<this>): void {
    this.popScope();
  }

  /** @throws {CompileError} */
  block(this: Mut<this>, arm: Ref<Extract<Stmt, { kind: "block" }>>, wanted: boolean): [Expr, Type][] {
    const gives: [Expr, Type][] = [];
    this.enterTarget({ stmt: standIn(arm), kind: "arm" as const, wanted, gives });
    this.statement(arm);
    const done = this.leaveTarget();
    if (wanted && !alwaysReturns(arm.body, this.cx.broken, this.cx.continued, this.cx.exhaustive)) {
      throw new CompileError("E0601", "this arm can reach its end without giving a value; give one with 'return', as in an arrow's block", arm.end - 1, arm.end);
    }
    return done.gives!;
  }

  /** @throws {CompileError} */
  bind(this: Mut<this>, name: string, type: Type, node: Ref<Expr>): LocalId {
    this.declare(name, type, false, false, cloneExpr(node));
    return this.locals().get(node)!;
  }

  captured(lId: LocalId): boolean {
    return this.capturesHas(lId);
  }
  private capturesHas(l: LocalId): boolean {
    return this.held().captures !== undefined && this.held().captures!.has(l);
  }
  // The binding outside a closure that one of its locals captures.
  private outsideOf(l: LocalId): LocalId | "this" | undefined {
    return this.held().captures !== undefined ? this.held().captures!.get(l) : undefined;
  }

  enterComptime(this: Mut<this>): void {
    this.state.comptimeDepth++;
  }

  leaveComptime(this: Mut<this>): void {
    this.state.comptimeDepth--;
  }

  /** @throws {CompileError} */
  errorOf(this: Mut<this>, instanceId: InstanceId): Type | undefined {
    return this.cx.errorOf(instanceId);
  }

  throwsDeclared(): Type | undefined {
    return this.held().throws;
  }

  reachable(lId: LocalId): boolean {
    const l = this.cx.localOf(lId);
    return !this.state.caseOnly.has(l.localId);
  }

  depthOf(lId: LocalId): usize {
    const l = this.cx.localOf(lId);
    return this.state.depths.get(l.localId)!;
  }

  /** @throws {CompileError} */
  resolveWith(this: Mut<this>, t: Ref<TypeNode>, scope: Map<string, Type>): Type {
    return this.cx.resolver().resolveIn(scope, t);
  }

  closureBody(this: Mut<this>, t: ClosureType): InstanceId {
    return this.cx.closureBodies.get(t)!;
  }

  /** @throws {CompileError} */
  resolveType(this: Mut<this>, t: Ref<TypeNode>): Type {
    return this.cx.resolver().resolveType(t);
  }

  /** @throws {CompileError} */
  implicitOf(this: Mut<this>, fId: BodyId): Map<usize, Bound> {
    return this.cx.instancing().implicitOf(fId);
  }

  /** @throws {CompileError} */
  callbackType(this: Mut<this>, fId: BodyId, typeArgs: Ref<TypeNode[]>, argTypes: (Type | undefined)[], i: usize, at: Ref<Span>): FunctionType | undefined {
    const f = cloneSignature(this.cx.tables.arenas.bodyOf(fId));
    return this.cx.instancing().callbackType(f, typeArgs, argTypes, i, at);
  }

  /** @throws {CompileError} */
  constructs(this: Mut<this>, fId: BodyId, args: Ref<Expr[]>, argTypes: Type[]): void {
    const f = cloneSignature(this.cx.tables.arenas.bodyOf(fId));
    this.cx.instancing().constructs(f, args, argTypes);
  }

  // A candidate meeting another integer type demands it, for the next pass.
  // A closure's capture stands for the variable it captures. The first demand decides,
  // and a different one is the usual mismatch once it applies.
  infer(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    let local = e.kind === "ident" ? this.locals().get(e) : undefined;
    let at: InstanceId | undefined = this.state.instanceId;
    while (local !== undefined && at !== undefined) {
      const from = capturedFrom(this.cx.tables.arenas, at, local);
      if (from === undefined) break;
      local = from === "this" ? undefined : from;
      at = parentOf(this.cx.tables.arenas, at);
    }
    const s = local !== undefined ? this.cx.candidates.get(local) : undefined;
    if (s === undefined || !isInteger(to) || to === "i64") return false;
    if (this.cx.demands.has(s)) return this.cx.demands.get(s) === to;
    this.cx.demands.set(s, to);
    this.cx.demanded++;
    return true;
  }

  // A closure's change to what it captures, which a call of it could make at any time, so all
  // that was known of the root's fields is forgotten.
  /** @throws {CompileError} */
  changesLocal(this: Mut<this>, lId: LocalId, path: string, action: string, target: Ref<Expr>, throughMut: boolean): void {
    this.state.closureChanged.add(String(lId));
    this.changesPath(lId, "", action, target);
    this.exprs().changesLocal(lId, path, action, target, throughMut);
  }

  /** @throws {CompileError} */
  changesThis(this: Mut<this>, path: string, action: string, target: Ref<Expr>): void {
    this.state.closureChanged.add("this");
    this.changesPath("this", "", action, target);
    this.exprs().changesThis(path, action, target);
  }

  // A statement of the body itself, where a constructor's field assignments and its `super`
  // call are tracked.
  /** @throws {CompileError} */
  private topStatement(this: Mut<this>, s: Ref<Stmt>): Facts | undefined {
    const assigned = this.state.unset.size > 0 ? this.fieldAssignment(s) : undefined;
    this.state.exempt = assigned?.object.id;
    const selfType = this.f().self?.type;
    this.state.hidden = this.f().self?.constructor === true && this.cx.registry().classOf(selfType!).initializers.has(s);
    const after = this.statement(s);
    this.state.exempt = undefined;
    this.state.hidden = false;
    if ((assigned !== undefined)) this.state.unset.delete(assigned.name);
    if (s.kind === "expr" && s.expr === this.st.superCall) this.state.unset.delete(SUPER);
    if (assigned !== undefined || (s.kind === "expr" && s.expr === this.st.superCall)) this.state.built = true;
    return after;
  }

  /** @throws {CompileError} */
  check(this: Mut<this>) {
    const topId = this.f().id;
    const top = this.f().body.slice();
    this.statements(topId, "body", top, true);
    this.exprs().finish();
    const stale = this.state.copiedParams.find((c) => this.st.changedParams.has(c.local.localId));
    if (stale !== undefined) throw new CompileError("E0210", `the async nested function '${stale.nested}' takes its own copy of '${stale.local.name}' when it is made, so a change to it wouldn't reach the function; pass '${stale.local.name}' as a parameter, or leave it unchanged`, stale.at.start, stale.at.end);
    // An inferred error is every one the body lets out, widened as a `let` is.
    let inferring: [Expr | Stmt, Type][] = this.state.inferring !== undefined ? this.state.inferring.splice(0) : [];
    if (inferring.length > 0) {
      let widened: Type[] = [];
      for (const [, t] of inferring) widened.push(this.cx.tables.typing.widenLet(t));
      const errorType = this.cx.tables.typing.unionType(widened);
      this.state.errorType = errorType;
      while (inferring.length > 0) {
        const [at, from] = inferring.shift()!;
        this.raised(at, { from, to: errorType });
      }
      this.instance().throws = errorType;
    }
    if (this.state.unset.size > 0) {
      const selfType = this.f().self!.type;
      const missing = this.cx.registry().classOf(selfType).fields.find((d) => this.state.unset.has(d.name))!;
      throw new CompileError("E0703", `property '${missing.name}' has no initializer and is not definitely assigned in the constructor`, missing.start, missing.end);
    }
    const generatorType = this.state.generatorType;
    if (generatorType !== undefined) {
      const yielded = this.state.yielded;
      if (yielded === undefined) throw new CompileError("E0606", `this generator never yields, so what it gives can't be told; declare it as '${this.state.generatorName}<T>'`, this.returnSpan().start, this.returnSpan().end);
      const layConcrete = this.instance().concrete;
      let r = { ...this.cx.tables.typing.rec(generatorType) };
      r.yields = this.instance().concrete ? this.cx.tables.typing.lowerKeepingBrands(yielded) : yielded;
      r.params = this.f().params.map((p, i): Field => ({ name: paramName(p), type: this.state.params[i as usize]! }));
      for (let k: usize = 0; k < r.params.length; k++) r.params[k]!.type = this.laidOut(layConcrete, r.params[k]!.type);
      // A generator method's frame holds its object, as an async method's future does.
      const receiver = this.f().self === undefined ? undefined : { ...this.f().self! };
      if (receiver !== undefined && !receiver.constructor) r.params.unshift(receiverField(this.cx.tables.typing, receiver, layConcrete));
      this.cx.tables.typing.setRec(generatorType, r);
    }
    const gives = this.state.declared ?? this.state.inferred ?? "void";
    // A closure's signature and an async result are kept as written, so a pattern in one would
    // reach the binary.
    if (this.cx.tables.typing.holdsPattern(gives) && (this.state.future !== undefined || this.f().closure !== undefined)) throw unsupported(`template literal pattern types in ${this.state.future !== undefined ? "async results" : "closure results"}`, this.returnSpan());
    let patterned = false;
    for (const t of this.state.params) if (this.cx.tables.typing.holdsPattern(t)) patterned = true;
    if (this.f().closure !== undefined && patterned) throw unsupported("template literal pattern types in closure parameters", this.f());
    const future = this.state.future;
    if (future !== undefined) {
      if (this.cx.tables.typing.holdsRef(gives)) throw unsupported("async functions giving references", this.returnSpan());
      const layConcrete = this.instance().concrete;
      // An inferred result widens as a `let` does: an async `return "x"` gives a string.
      const given = this.f().returnType !== undefined ? gives : this.cx.tables.typing.widenLet(gives);
      let r = { ...this.cx.tables.typing.rec(future) };
      r.gives = this.instance().concrete ? this.cx.tables.typing.lowerKeepingBrands(given) : given;
      const errorType = this.state.errorType;
      r.throws = errorType === undefined ? undefined : this.laidOut(layConcrete, errorType);
      r.params = this.f().params.map((p, i): Field => ({ name: paramName(p), type: this.state.params[i as usize]! }));
      for (let k: usize = 0; k < r.params.length; k++) r.params[k]!.type = this.laidOut(layConcrete, r.params[k]!.type);
      // An async method's future holds its object: borrowed, or owned under `Own<this>`.
      const receiver = this.f().self === undefined ? undefined : { ...this.f().self! };
      if (receiver !== undefined && !receiver.constructor) r.params.unshift(receiverField(this.cx.tables.typing, receiver, layConcrete));
      this.cx.tables.typing.setRec(future, r);
    }
    const type: Type = generatorType !== undefined ? generatorType : future !== undefined ? future : gives;
    // A Promise given out of a lock's callback would use its borrow of the locked value after the
    // lock is released: the borrow would be held across the await that runs it.
    const locked = this.st.locked;
    if (locked !== undefined && this.cx.tables.typing.kindOf(type) === "future" && this.cx.tables.typing.holdsRef(type)) {
      const at = this.returnSpan(true);
      throw new CompileError("E0304", `'${locked}' lends what it holds only while its callback runs, so the callback can't give a Promise that uses it: the Promise would run after the ${this.st.counting ? "value is released" : "lock is released"}; copy what the work needs out in '${locked}' and await outside it, then call 'update' again to write the result back`, at.start, at.end);
    }
    if (this.f().closure !== undefined && this.f().closure!.givesRefs !== true && this.cx.tables.typing.holdsRef(type)) throw unsupported("closures returning references", this.returnSpan(true));
    if (this.f().closure === undefined) this.cx.lifetimes(this.f());
    // A returned value holding references may point into any parameter, or `this`.
    let everything: Origin[] = [];
    for (let i: usize = 0; i < this.f().params.length; i++) everything.push(i);
    if (this.f().self !== undefined && this.f().self!.owned !== true) everything.push("this");
    const ref = this.cx.isRef(type) ? type : this.cx.tables.typing.optionRef(type);
    const signature = cloneSignature(this.f());
    const params = this.state.params.slice();
    // An array method's callback may give back any of what it is handed.
    const origins: Origin[] = this.f().closure !== undefined && this.f().closure!.givesRefs === true ? everything : ref !== undefined ? this.cx.originsOf(signature, params, ref) : this.cx.tables.typing.holdsRef(type) ? this.cx.heldOrigins(signature) ?? everything : [];
    if ((this.state.generatorType === undefined ? gives !== "void" : this.state.returned !== undefined) && !alwaysReturns(this.f().body, this.cx.broken, this.cx.continued, this.cx.exhaustive)) {
      const at = this.returnSpan();
      throw new CompileError("E0601", "not all code paths return a value", at.start, at.end);
    }
    // From here on the body is read as a plain tree, its replacements in place. They are put in
    // place once, by the first check of the body to finish; an instance whose check replaces
    // more after that reads a copy of its own, and the body's tree is never written again.
    const bodyId = this.f().bodyId;
    if (this.cx.tables.rewrites.lowered(bodyId)) this.lowerApart(bodyId);
    else {
      const edited = this.cx.tables.rewrites.listIn(bodyId, this.f().id, "body");
      let body = this.cx.tables.arenas.bodyMut(bodyId);
      if (edited !== undefined) body.body = edited;
      let written = body.params.splice(0);
      while (written.length > 0) body.params.push(rebuiltParam(written.shift()!, this.cx.tables.rewrites));
      this.cx.tables.rewrites.startRebuild(bodyId);
      rebuiltStmts(body.body, this.cx.tables.rewrites);
      this.cx.tables.rewrites.refresh(body.body);
      this.cx.tables.rewrites.endRebuild();
    }
    // A method this body calls on an object holding references is checked first, so the move
    // check knows whether it keeps what it is lent.
    const caller = this.instance().id;
    const targets = [...this.instance().calls.values()];
    for (const target of targets) this.cx.keepsKnown(target, caller);
    let moved = this.movesChecked(origins.slice());
    const assumed = this.instance().keepsAssumedBy;
    if (moved.keeps && assumed !== undefined) {
      // A body calling itself took itself to keep nothing; since it keeps, its calls are checked
      // again as calls that keep.
      if (assumed.size === 1 && assumed.has(this.instance().id)) {
        this.instance().keeps = true;
        this.instance().keepsAssumedBy = undefined;
        moved = this.movesChecked(origins);
      } else {
        throw new CompileError("E0209", `'${this.f().name}' keeps what it is lent in 'this', but a call of it made while it was still being checked was taken not to; store an owned value instead, or don't lend it a value of the caller's own`, this.f().start, this.f().end);
      }
    }
    let checked = this.instance();
    for (const id of moved.captures) if (checked.moved !== undefined) checked.moved.add(id);
    for (const id of moved.consumes) this.instance().consumes.add(id);
    this.instance().keeps = moved.keeps;
    // A class's own `clone()` replaces the compiler's copy, so it has to make one.
    const selfType = this.st.self?.type;
    if (selfType !== undefined && this.cx.registry().classOf(selfType).methods.get("clone") === this.f().bodyId && (this.f().params.length > 0 || type !== selfType)) {
      throw new CompileError("E0213", `a 'clone' method must take no parameters and return '${this.cx.tables.typing.show(selfType)}', since it replaces the compiler's copy`, this.f().start, this.f().end);
    }
    this.instance().returns = type;
    const lowered = this.instance().id;
    if (this.instance().concrete) this.cx.lowerTables(lowered);
    const framed = this.state.generatorType;
    if (framed !== undefined) frameOf(this.cx.tables, this.state.instanceId, framed);
    const futureFramed = this.state.future;
    if (futureFramed !== undefined) frameOf(this.cx.tables, this.state.instanceId, futureFramed);
    this.cx.done.add(this.state.instanceId);
    this.cx.inProgress.delete(this.state.instanceId);
  }

  // The scopes this body's bindings are declared in, innermost last. Every type written from here
  // on, in annotations, casts and closures, sees their names; only a type written inside the body
  // does, as one written elsewhere is resolved here only because the body needed it.
  private scopeList(): Ref<Map<string, LocalId>[]> {
    return this.cx.resolverState.sights[this.state.sight]!.scopes;
  }
  private pushScope(this: Mut<this>, scope: Map<string, LocalId>): void {
    this.cx.resolverState.sights[this.state.sight]!.scopes.push(scope);
  }
  private popScope(this: Mut<this>): void {
    this.cx.resolverState.sights[this.state.sight]!.scopes.pop();
  }
  // The bindings the innermost scope holds.
  private innerLocals(): LocalId[] {
    const scopes = this.scopeList();
    return [...scopes[scopes.length - 1]!.values()];
  }
  // The innermost scope, where a declaration goes.
  private innerScope(this: Mut<this>): Mut<Map<string, LocalId>> {
    const at = this.cx.resolverState.sights[this.state.sight]!.scopes.length - 1;
    return this.cx.resolverState.sights[this.state.sight]!.scopes[at]!;
  }
  // A `Mut` variable is never pointed elsewhere, so assigning it doesn't stop it narrowing.
  // A capture narrows as a variable of the closure's would. A binding holding no reference
  // narrows between its writes, unless a closure writes it, whose calls a check can't see.
  narrowable(this: Mut<this>, l: Ref<Local>): boolean {
    return this.narrowableId(l.localId);
  }
  private narrowableId(this: Mut<this>, lId: LocalId): boolean {
    const local = this.cx.localOf(lId);
    const l = { localId: lId, name: local.name, type: local.type, param: local.param, mutable: local.mutable };
    const own = this.capturesHas(l.localId) ? !this.state.assigned.has(l.name) && !this.state.nestedLent.has(l.localId) : !this.cx.tables.typing.holdsRef(l.type) ? !this.state.closureAssigned.has(l.name) && !this.state.nestedLent.has(l.localId) : l.param ? !this.state.assignedParams.has(l.localId) : !l.mutable || !this.state.assigned.has(l.name);
    return own || (this.cx.isRef(l.type) && this.cx.tables.typing.rec(l.type).mutable);
  }
  // Whether a binding of this body is written anywhere in it, so a closure can't trust a check
  // made where it was written.
  reassigned(lId: LocalId): boolean {
    const type = this.cx.localOf(lId).type;
    if (this.cx.tables.typing.holdsRef(type)) return false;
    const l = this.cx.localOf(lId);
    return l.param ? this.state.assignedParams.has(lId) : l.mutable && this.state.assigned.has(l.name);
  }
  // A write to a binding holding no reference forgets what any check or assignment said of it.
  forget(this: Mut<this>, lId: LocalId, at: Ref<Span>): void {
    this.forgetPaths(String(lId), at);
    const type = this.cx.localOf(lId).type;
    if (this.cx.tables.typing.holdsRef(type)) return;
    this.state.written.push({ local: bindingKey(lId), at: at.start });
    const key = bindingKey(lId);
    this.drop((k) => k === key);
  }
  // Forgets what was known of the field paths at or below `prefix`.
  forgetPaths(this: Mut<this>, prefix: string, at: Ref<Span>): void {
    if (!this.state.facts.some((f) => [...f.keys()].some((k) => covers(prefix, k)))) return;
    this.state.written.push({ local: prefix, at: at.start });
    this.drop((k) => isPath(k) && covers(prefix, k));
  }
  drop(this: Mut<this>, gone: (k: string) => boolean) {
    for (let i = 0; i < this.state.facts.length; i++) {
      if (![...this.state.facts[i]!.keys()].some((k) => gone(k))) continue;
      this.state.facts[i] = new Map([...this.state.facts[i]!].filter(([k]) => !gone(k)));
    }
  }
  // Forgets, before a loop, what is known of the bindings it assigns, since a later iteration
  // could reach any read in it with another member.
  forgetLoop(this: Mut<this>, loop: Ref<Stmt>): void {
    const known = new Set(this.state.facts.flatMap((f) => [...f.keys()]));
    const roots = fieldRootsIn(loop);
    for (const id of known) {
      if (isPath(id)) {
        const root = id.split(/[.[]/)[0]!;
        const name = root === "this" ? root : this.cx.localOf(keyId(root)).name;
        if (roots.has(name) || (root !== "this" && assignsOwnIn(loop, name))) this.forgetPaths(root, { start: loop.start, end: loop.end });
        continue;
      }
      const named = this.cx.localOf(keyId(id)).name;
      if (assignsOwnIn(loop, named)) this.forget(keyId(id), { start: loop.start, end: loop.end });
    }
  }
  // Lending a binding mutably may give it another member, so what was known of it is forgotten,
  // in the body a closure captures it from too. A read earlier in a loop, checked as narrowed by
  // something from before the loop, would see the new member the next time round, so that is
  // refused.
  /** @throws {CompileError} */
  lendsWhole(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    const lType = this.cx.localOf(lId).type;
    if (this.cx.tables.typing.holdsRef(lType)) return;
    const l = { localId: lId, name: this.cx.localOf(lId).name };
    const outside = this.outsideOf(l.localId);
    if (outside === "this") return;
    if (outside !== undefined) {
      this.forget(l.localId, { start: at.start, end: at.end });
      if (this.state.outer !== undefined) {
        this.outerChecker().lendsWhole(outside, at);
        if (this.f().closure?.self !== undefined) this.outerChecker().lentPerCall(outside);
      }
      return;
    }
    this.loopChange(String(l.localId), "mutably borrow", l.name, at);
    const from = this.state.facts.findIndex((f) => f.has(bindingKey(l.localId)));
    const loop = from < 0 ? undefined : this.state.loops.find((x) => (x.facts as i64) > from);
    if (loop !== undefined && this.state.narrowReads.slice(loop.reads as i64).some((r) => r.local === bindingKey(l.localId) && r.at !== at.id)) {
      throw new CompileError("E0109", `can't lend '${l.name}' mutably here: earlier in this loop it was read as narrowed by what was known before the loop, and the next time round it may hold another member; check or assign it inside the loop`, at.start, at.end);
    }
    this.forget(l.localId, { start: at.start, end: at.end });
  }
  narrowRead(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    this.state.narrowReads.push({ local: bindingKey(lId), at: at.id });
    const outside = this.outsideOf(lId);
    if (outside !== undefined && outside !== "this" && this.state.outer !== undefined) this.outerChecker().narrowRead(outside, at);
  }
  lentPerCall(this: Mut<this>, l: LocalId): void {
    this.state.nestedLent.add(l);
  }
  // The key a field path narrows under: its root's id or `this`, then its fields as a change to
  // them is shown. Only plain fields of objects and classes make one, read through no getter or
  // `?.`, below a root no closure changes.
  pathKey(this: Mut<this>, written: Ref<Expr>): string | undefined {
    const peeked = this.cx.tables.rewrites.getExpr(written.id);
    const e: Ref<Expr> = peeked !== undefined ? peeked : written;
    if (e.kind === "this") return this.state.closureChanged.has("this") ? undefined : "this";
    if (e.kind === "ident") {
      const id = this.locals().get(e);
      return id === undefined || this.state.closureChanged.has(String(id)) ? undefined : String(id);
    }
    if (e.kind !== "member" || e.optional || this.calls().has(e) || this.cx.tables.computed.has(e) || this.cx.tables.jsMembers.has(e) || this.copiesOut().has(e)) return undefined;
    const t = this.types().get(e.object);
    const r = this.cx.recOf(t);
    const holder = r?.kind === "ref" ? r.to : t;
    if (holder === undefined || typeof holder === "string") return undefined;
    const h = this.cx.tables.typing.unfold(holder);
    const hr = this.cx.recOf(h);
    // Through a parameter typed by an object type, a field is read with the type its bound gives.
    const bound = hr?.kind === "param" ? hr.bound : h;
    const kind = this.cx.kindOf(bound);
    if (kind !== "object" && kind !== "class") return undefined;
    const field = this.cx.tables.typing.field(bound as Exclude<Type, string>, e.name);
    if ((field === undefined)) return undefined;
    const root = this.pathKey(e.object);
    return root === undefined ? undefined : `${root}${/^\d+$/.test(e.name) ? `[${e.name}]` : `.${shownName(e.name)}`}`;
  }
  // Whether something is known of the field paths at or below `prefix`. A change there, in a loop
  // that read one of them as narrowed by a check from before the loop, is refused.
  /** @throws {CompileError} */
  loopChange(this: Mut<this>, prefix: string, action: string, shown: string, at: Ref<Expr>): boolean {
    const from = this.state.facts.findIndex((f) => [...f.keys()].some((k) => isPath(k) && covers(prefix, k)));
    if (from < 0) return false;
    const loop = this.state.loops.find((x) => (x.facts as i64) > from);
    if (loop !== undefined && this.state.narrowReads.slice(loop.reads as i64).some((r) => isPath(r.local) && covers(prefix, r.local) && r.at !== at.id)) {
      throw new CompileError("E0109", `can't ${action} '${shown}' here: earlier in this loop a field it reaches was read as narrowed by what was known before the loop, and the next time round it may hold another member; check it inside the loop`, at.start, at.end);
    }
    return true;
  }
  // What the innermost facts that know of `key` say of it.
  private factOf(key: string): Type | undefined {
    for (let i = this.state.facts.length; i > 0; i--) {
      const t = this.state.facts[i - 1]!.get(key);
      if (t !== undefined) return t;
    }
    return undefined;
  }
  // A field's type where a check narrowed its path, noting the read.
  narrowedField(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const key = this.pathKey(e);
    const t = key === undefined ? undefined : this.factOf(key);
    if (t !== undefined) this.state.narrowReads.push({ local: key!, at: e.id });
    return t;
  }
  present(this: Mut<this>, object: Ref<Expr>, name: string): boolean {
    const root = this.pathKey(object);
    return root !== undefined && this.state.facts.some((f) => f.has(presentKey(root, name)));
  }
  // A change at `path` inside a binding or `this` forgets what was known of the field paths it
  // reaches, below an element all of the array's. Lending a path as the one member a check
  // narrowed it to, or updating it in place as `+=` does, keeps that member.
  /** @throws {CompileError} */
  changesPath(this: Mut<this>, rootId: LocalId | "this", path: string, action: string, at: Ref<Expr>): void {
    const rootName = rootId === "this" ? rootId : this.cx.localOf(rootId).name;
    const cut = path.indexOf("[...]");
    const prefix = `${rootId === "this" ? rootId : String(rootId)}${cut < 0 ? path : path.slice(0, cut)}`;
    if (!this.loopChange(prefix, action, `${rootName}${path}`, at)) return;
    const kept = action !== "assign to" || this.exprsState.updating === at.id ? this.factOf(prefix) : undefined;
    const keeps = kept !== undefined && kept === this.types().get(at) && this.cx.kindOf(kept) !== "union";
    if (!keeps) {
      this.forgetPaths(prefix, { start: at.start, end: at.end });
      return;
    }
    const below = (k: string) => isPath(k) && k !== prefix && covers(prefix, k);
    for (const k of new Set(this.state.facts.flatMap((f) => [...f.keys()].filter((key) => below(key))))) this.state.written.push({ local: k, at: at.start });
    this.drop((key) => below(key));
  }
  // A call of a function whose result is `x is T` narrows its argument for x to T.
  /** @throws {CompileError} */
  predicate(this: Mut<this>, call: Ref<Extract<Expr, { kind: "call" }>>): { index: usize; type: Type } | undefined {
    const targetId = this.calls().get(call);
    if (targetId === undefined) return undefined;
    const target = this.cx.tables.arenas.instanceOf(targetId);
    const f = bodyOf(this.cx.tables.arenas, target);
    if (f.returnType === undefined || f.returnType.kind !== "predicate" || f.returnType.type === undefined) return undefined;
    const name = f.returnType.name;
    const index = f.params.findIndex((x) => x.pattern.kind === "ident" && x.pattern.name === name) as usize;
    const written = cloneTypeNode(f.returnType.type!);
    let scope = new Map<string, Type>();
    for (const [n, t] of target.bindings) scope.set(n, t);
    const type = this.cx.resolver().resolveIn(scope, written);
    return { index, type };
  }
  predicateNarrows(this: Mut<this>, call: Ref<Extract<Expr, { kind: "call" }>>, index: usize, type: Type, yes: boolean, no: boolean): void {
    if (!yes && !no) return;
    let inst = this.instance();
    if (inst.predicates !== undefined) inst.predicates.set(cloneExpr(call), { index, type, yes, no });
    else {
      let made = new NodeMap<Expr, { index: usize; type: Type; yes: boolean; no: boolean }>();
      made.set(cloneExpr(call), { index, type, yes, no });
      inst.predicates = made;
    }
  }
  typeChecked(e: Ref<Expr>): Type | undefined {
    return this.held().types.get(e);
  }
  localRead(e: Ref<Expr>): LocalId | undefined {
    return this.held().locals.get(e);
  }
  // A binding the condition itself writes isn't narrowed by it.
  /** @throws {CompileError} */
  proves(this: Mut<this>, e: Ref<Expr>): Guard {
    const proven = guard(this, e);
    const inside = this.state.written.filter((w) => w.at >= e.start && w.at < e.end);
    // A variable compared as declared, in a check it was already narrowed past, stays as narrow.
    let declared = new Set<LocalId>();
    walk({ of: "expr", node: e }, (n) => {
      if (n.of === "expr" && n.node.kind === "ident" && this.exprsState.asDeclared.has(n.node.id)) declared.add(this.locals().get(n.node)!);
    });
    if (inside.length === 0 && declared.size === 0) return proven;
    const yes = this.keptFacts(proven.yes, inside, declared);
    const no = this.keptFacts(proven.no, inside, declared);
    return { yes, no };
  }
  // What a guard proves of the bindings its own condition doesn't write, a binding compared as
  // declared kept as narrow as it was.
  private keptFacts(this: Mut<this>, f: Ref<Facts>, inside: Ref<{ local: string; at: usize }[]>, declared: Ref<Set<LocalId>>): Facts {
    let out: Facts = new Map();
    for (const [l, t] of f) {
      if (inside.some((w) => covers(w.local, l))) continue;
      out.set(l, declared.has(keyId(l)) ? this.narrowedPast(keyId(l), t) : t);
    }
    return out;
  }
  // What a check on a variable read as declared leaves of what it was narrowed to.
  narrowedPast(this: Mut<this>, id: LocalId, t: Type): Type {
    const now = this.narrowed(id);
    let kept: Type[] = [];
    if (now !== undefined) {
      const narrowed = this.membersOf(now);
      for (const m of this.membersOf(t)) if (narrowed.some((k) => this.cx.tables.typing.fits(m, k))) kept.push(m);
    }
    return kept.length === 0 ? t : this.cx.tables.typing.unionType(kept);
  }

  // A union's members, or the type alone.
  private membersOf(x: Type): Type[] {
    const r = this.cx.recOf(x);
    return r?.kind === "union" ? r.members.slice() : [x];
  }

  // Nested functions go right after the declarations of the variables they use, as early as
  // that allows, so a call before a function's own statement still finds it, as JavaScript's
  // hoisting does. A function using another goes after it.
  hoist(list: Mut<Stmt[]>): void {
    // An async one takes over what it uses when it is made, so it stays where it is written.
    const functions = nestedFunctions(list);
    if (functions.length === 0) return;
    for (let pass: usize = 0; pass < functions.length; pass++) {
      for (const id of functions) {
        let removed = list.splice(list.findIndex((s) => s.id === id), 1);
        const fn = removed.pop()!;
        const used = fn.kind === "function" && fn.body !== undefined ? freeNames(fn.params, fn.body) : new Set<string>();
        const name = fn.kind === "function" ? fn.name : "";
        let at = 0;
        for (let i = 0; i < list.length; i++) if (declaredNames(list[i]!).some((n) => n !== name && used.has(n))) at = i + 1;
        list.splice(at as i64, 0, fn);
      }
    }
  }

  // `name(...)` inside the nested function `name`: a call of itself, with its own captures.
  /** @throws {CompileError} */
  selfCall(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): { type: Type; what: string } | undefined {
    const name = (e.callee as Extract<Expr, { kind: "ident" }>).name;
    // A name the body declares itself is that, not the function.
    if (this.f().closure?.self !== name || this.scopeList().some((scope) => scope.has(name))) return undefined;
    if ((this.f().returnType === undefined)) throw new CompileError("E0104", `'${name}' calls itself, so its return type has to be written, as TypeScript requires, as in 'function ${name}(...): T'`, e.start, e.end);
    if (this.f().async === true) throw unsupported("async nested functions that call themselves", e);
    const required = this.f().params.filter((p) => !p.optional && !p.rest).length;
    if (e.args.length < required || e.args.length > this.f().params.length) throw new CompileError("E0501", `expected ${required === this.f().params.length ? `${required}` : `${required}-${this.f().params.length}`} arguments, but got ${e.args.length}`, e.start, e.end);
    e.args.forEach((a, i) => {
      const paramId = this.f().params[i as usize]!.id;
      const bound = this.locals().getById(paramId)!;
      const to = this.cx.localOf(bound).type;
      this.exprs().expect(a, to);
      const t = this.exprs().value(a);
      this.exprs().coerceAs(a, t, to, "argument of type ", " is not assignable to parameter of type ", "");
    });
    this.cx.tables.selfCalls.add(cloneExpr(e));
    const id = this.instance().id;
    this.calls().set(e, id);
    const errorType = this.state.errorType;
    if (errorType !== undefined) this.raise(e, errorType, `'${name}'`);
    const written = cloneTypeNode(this.f().returnType!);
    return { type: this.cx.resolver().resolveType(written), what: `'${name}'` };
  }

  // A `using` declaration's own rules, checked before its value is: it binds one plain name, to a
  // value given where it is declared. `usingBound` holds the rule on that value's type; the move
  // check (`use` in `src/moves.fsh`), `closure` here and `changesLocal` in `src/values.fsh` keep
  // the binding where it is.
  /** @throws {CompileError} */
  usingDeclared(s: Ref<Extract<Stmt, { kind: "let" }>>, d: Ref<Declarator>): void {
    if (s.keyword === "await using") this.awaitedHere(s);
    if (d.target.kind !== "ident") throw new CompileError("E0411", `a '${s.keyword}' declaration binds one name, since its whole value is disposed at the end of the scope; name the value, and read its parts from that name`, d.target.start, d.target.end);
    if (d.init === undefined) throw new CompileError("E0406", `'${s.keyword} ${d.target.name}' needs its value where it is declared, as TypeScript requires`, d.start, d.end);
  }

  // An `await using` declaration awaits its value's disposer on each way out of its scope, so it
  // sits where an `await` written at each of them could.
  /** @throws {CompileError} */
  private awaitedHere(s: Ref<Stmt>): void {
    const at = { start: s.start, end: s.start + 11 };
    if (this.f().async !== true || this.cx.tables.timerMains.hasId(this.f().id)) throw new CompileError("E0301", "'await using' can only be used inside an 'async' function", at.start, at.end);
    let where: string | undefined = undefined;
    if (this.state.generatorType !== undefined) where = "in a generator, which may be dropped at a 'yield' before the scope ends; declare it in the async function that reads the generator";
    else if (this.state.targets.some((t) => t.kind === "arm")) where = "inside a match arm, where nothing can be awaited yet; declare it before the 'match'";
    else if (this.state.finalizing > 0) where = "in a 'try' with a 'finally', where nothing can be awaited yet; declare it before the 'try'";
    if (where !== undefined) throw new CompileError("E0411", `'await using' can't be declared ${where}`, at.start, at.end);
  }

  // A `using` binding just declared holds an instance of a class with a disposer, which runs
  // where the binding's scope ends, and is marked as never leaving that scope.
  /** @throws {CompileError} */
  usingBound(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "let" }>>, name: string, value: Ref<Expr>): void {
    const local = this.locals().get(s)!;
    const type = this.cx.localOf(local).type;
    const shown = this.cx.tables.typing.show(type);
    if (this.cx.tables.typing.isOption(type)) throw new CompileError("E0411", `'${name}' can't be declared with '${s.keyword}': its value is a '${shown}', which may be null; handle the null first, then declare the '${s.keyword}' with the value that is there`, value.start, value.end);
    if (s.keyword === "await using") {
      if (!this.asyncDisposable(type)) throw new CompileError("E0411", `'${name}' can't be declared with 'await using': its type '${shown}' has no async disposer to await at the end of the scope; declare 'async [Symbol.asyncDispose]()' in its class${this.cx.tables.typing.disposable(type) ? ", or declare it with 'using', which runs its '[Symbol.dispose]()'" : ""}`, value.start, value.end);
    } else if (!this.cx.tables.typing.disposable(type)) throw new CompileError("E0411", `'${name}' can't be declared with 'using': its type '${shown}' has no disposer to run at the end of the scope; declare '[Symbol.dispose]()' in its class, or use 'const'`, value.start, value.end);
    this.cx.tables.arenas.localMut(local).using = true;
  }

  // Whether a type is a class with an async disposer, its own or a base's.
  /** @throws {CompileError} */
  private asyncDisposable(this: Mut<this>, t: Type): boolean {
    let c: ClassType | undefined = this.cx.kindOf(t) === "class" ? (t as ClassType) : undefined;
    while (c !== undefined) {
      if (this.cx.registry().classOf(c).methods.has(ASYNC_DISPOSE)) return true;
      c = this.cx.tables.typing.rec(c).base;
    }
    return false;
  }

  // `let x: T` declares a variable that holds nothing until assigned; the moves check refuses
  // every use before that, as TypeScript's definite assignment does.
  /** @throws {CompileError} */
  unassigned(this: Mut<this>, s: Ref<Stmt>, d: Ref<Declarator>, name: string): undefined {
    if ((d.type === undefined)) throw new CompileError("E0406", `'${name}' needs a type to be declared without a value, like 'let ${name}: string'; Fish doesn't work it out from later assignments`, d.start, d.end);
    const resolved = this.cx.resolver().resolveType(d.type);
    const type = this.cx.tables.typing.stored(resolved);
    if (this.cx.tables.typing.lower(type) === "void") throw new CompileError("E0118", `'${name}' can't be of type 'void', which no value has`, d.start, d.end);
    if (this.cx.isInterface(type)) throw new CompileError("E0406", `'${name}' needs its value where it is declared, since an interface describes a value of some concrete type`, d.start, d.end);
    const r = this.cx.recOf(type);
    if (r?.kind === "function" && r.generic !== undefined) throw new CompileError("E0406", `'${name}' needs its value where it is declared, since a generic function type describes the generic function it holds`, d.start, d.end);
    this.declare(name, type, true, false, cloneStmt(s));
    return undefined;
  }

  // `[a, b] = [b, a]`, in JavaScript's order: the right side is evaluated whole, into fresh
  // variables, then each target is assigned its part in turn, a default taken at its own
  // target, after the targets before it. An array or object literal on the right is taken
  // part by part, each part typed as its target is, so a swap of values that move needs no
  // array and a literal meets its target's type.
  /** @throws {CompileError} */
  destructuring(this: Mut<this>, e: Ref<Extract<Expr, { kind: "destructure" }>>): Stmt[] {
    // Every part is read first, then every target written, so a target can't change what a
    // later part reads, as in '({ a: o.b, b: o.a } = o)'.
    let out: Destructured = { reads: [], writes: [], until: e.end };
    this.destructureFrom(out, e.pattern, cloneExpr(e.value));
    return [...out.reads, ...out.writes];
  }
  private freshPart(this: Mut<this>): string {
    return `destructured ${this.state.parts++}`;
  }
  private partIdent(this: Mut<this>, name: string, at: Ref<Span>): Expr {
    return { id: nextId(this.cx.tables.ids), kind: "ident", name, start: at.start, end: at.end };
  }
  // A read of a part's fresh variable, in use until the assignment ends.
  private partRead(this: Mut<this>, out: Ref<Destructured>, name: string, at: Ref<Span>): Expr {
    const read = this.partIdent(name, at);
    this.cx.tables.heldUntil.set(cloneExpr(read), out.until);
    return read;
  }
  private partDeclared(this: Mut<this>, target: Pattern, init: Expr, at: Ref<Span>, typedAs: Expr | undefined): Stmt {
    const s: Stmt = { id: nextId(this.cx.tables.ids), kind: "let", keyword: "const", declarations: [{ id: nextId(this.cx.tables.ids), target, type: undefined, init, start: at.start, end: at.end }], start: at.start, end: at.end };
    if (typedAs !== undefined) this.cx.tables.destructuredParts.set(cloneStmt(s), typedAs);
    return s;
  }
  private partTarget(this: Mut<this>, p: Ref<Pattern>): Expr | undefined {
    if (p.kind === "ident") return this.partIdent(p.name, p);
    if (p.kind === "expr") return cloneExpr(p.expr);
    if (p.kind === "default") return this.partTarget(p.target);
    return undefined;
  }
  // Writes what `part` reads to a target, its default taken when the part is an empty Option.
  /** @throws {CompileError} */
  private destructureWrite(this: Mut<this>, out: Mut<Destructured>, p: Ref<Pattern>, part: Expr): void {
    if (p.kind === "default") {
      const or: Expr = { id: nextId(this.cx.tables.ids), kind: "binary", op: "??", left: part, right: cloneExpr(p.value), start: p.start, end: p.end };
      this.cx.tables.unusedDefaults.add(cloneExpr(or));
      this.destructureWrite(out, p.target, or);
      return;
    }
    if (p.kind === "ident" || p.kind === "expr") {
      const target = this.partTarget(p)!;
      out.writes.push({ id: nextId(this.cx.tables.ids), kind: "expr", expr: { id: nextId(this.cx.tables.ids), kind: "assign", op: "=", target, value: part, start: p.start, end: p.end }, start: p.start, end: p.end });
      return;
    }
    // A nested pattern takes apart what the part holds, from its fresh variable.
    this.destructureFrom(out, p, part);
  }
  // A place is read where it is, piece by piece, so only the pieces named move out of it,
  // as a declaration's destructuring does; anything else is held in a fresh variable first.
  // A chain reading a getter isn't one: its getter runs once, into a fresh variable.
  private partPlace(v: Ref<Expr>): boolean {
    return v.kind === "ident" || v.kind === "this" || (v.kind === "member" && !v.optional && !this.cx.tables.getterNames.has(v.name) && this.partPlace(v.object));
  }
  /** @throws {CompileError} */
  private destructureFrom(this: Mut<this>, out: Mut<Destructured>, p: Ref<Pattern>, value: Expr): void {
    if (p.kind !== "array" && p.kind !== "object") throw new CompileError("E0003", "this can't be a destructuring target; assign to a variable, a field or an element", p.start, p.end);
    // A literal is taken part by part, each part typed as its target.
    if (p.kind === "array" && value.kind === "array" && !value.elements.some((x) => x === undefined || x.kind === "spread")) {
      let parts: { writes: Stmt[] | undefined; read: Expr | undefined }[] = [];
      for (let i: usize = 0; i < value.elements.length; i++) {
        const x: Ref<Expr> = value.elements[i]!;
        const q: Ref<Pattern> | undefined = i < p.elements.length && p.elements[i] !== undefined ? p.elements[i]! : undefined;
        const inner = q === undefined ? undefined : defaultTarget(q);
        // A nested literal for a nested pattern is taken apart in its place, its parts read
        // before the later ones, its targets written in this element's turn.
        if (inner !== undefined && (inner.kind === "array" || inner.kind === "object") && (x.kind === "array" || x.kind === "object") && q!.kind !== "default") {
          let nested: Destructured = { reads: [], writes: [], until: out.until };
          this.destructureFrom(nested, q!, cloneExpr(x));
          for (const r of nested.reads) out.reads.push(cloneStmt(r));
          parts.push({ writes: nested.writes, read: undefined });
          continue;
        }
        const name = this.freshPart();
        const typedAs = q !== undefined ? this.partTarget(q) : undefined;
        const partId = nextId(this.cx.tables.ids);
        out.reads.push(this.partDeclared({ id: partId, kind: "ident", name, start: x.start, end: x.end }, cloneExpr(x), { start: x.start, end: x.end }, typedAs));
        parts.push({ writes: undefined, read: this.partRead(out, name, { start: x.start, end: x.end }) });
      }
      for (let i: usize = 0; i < p.elements.length; i++) {
        if (p.elements[i] === undefined) continue;
        const q: Ref<Pattern> = p.elements[i]!;
        const read = i < parts.length && parts[i]!.read !== undefined ? cloneExpr(parts[i]!.read!) : undefined;
        if (i < parts.length && parts[i]!.writes !== undefined) for (const w of parts[i]!.writes!) out.writes.push(cloneStmt(w));
        else if (read !== undefined) this.destructureWrite(out, q, read);
        else if (q.kind !== "default") throw new CompileError("E0003", `the array on the right has no element at index ${i} for this target`, q.start, q.end);
        else this.destructureWrite(out, q.target, cloneExpr(q.value));
      }
      if (p.rest !== undefined) {
        let rest = arrayExprOf(nextId(this.cx.tables.ids), { start: value.start, end: value.end });
        for (let i = p.elements.length; i < parts.length; i++) rest.elements.push(cloneExpr(parts[i]!.read!));
        this.destructureWrite(out, p.rest!, rest);
      }
      return;
    }
    if (p.kind === "object" && p.rest === undefined && value.kind === "object" && value.props.every((x) => x.kind === "property" && typeof x.key === "string") && p.props.every((x) => typeof x.key === "string")) {
      let parts = new Map<string, Expr>();
      for (const x of value.props) {
        if (x.kind !== "property") continue;
        const key = typeof x.key === "string" ? x.key : "";
        const name = this.freshPart();
        const q = p.props.find((y) => y.key === key);
        const typedAs = q !== undefined ? this.partTarget(q.value) : undefined;
        const partId = nextId(this.cx.tables.ids);
        out.reads.push(this.partDeclared({ id: partId, kind: "ident", name, start: x.start, end: x.end }, cloneExpr(x.value), { start: x.start, end: x.end }, typedAs));
        parts.set(key, this.partRead(out, name, x));
      }
      for (const prop of p.props) {
        const part = parts.get(typeof prop.key === "string" ? prop.key : "");
        if (part !== undefined) this.destructureWrite(out, prop.value, cloneExpr(part));
        else if (prop.value.kind === "default") this.destructureWrite(out, prop.value.target, cloneExpr(prop.value.value));
        else throw new CompileError("E0003", `the object on the right has no property '${keyText(prop.key)}' for this target${typeof prop.key === "string" ? didYouMean(prop.key, [...parts.keys()]) : ""}`, prop.start, prop.end);
      }
      return;
    }
    let whole: Expr;
    if (!this.partPlace(value)) {
      const name = this.freshPart();
      const at = { start: value.start, end: value.end };
      const partId = nextId(this.cx.tables.ids);
      out.reads.push(this.partDeclared({ id: partId, kind: "ident", name, start: at.start, end: at.end }, value, at, undefined));
      whole = this.partRead(out, name, at);
    } else whole = value;
    // Each top-level piece is read by a declaration naming only it, nested patterns down to
    // their leaves, so only the leaves move out of a place. A slot with a default reads
    // nothing past the end; the default itself is taken at the target.
    const span = { start: p.start, end: p.end };
    let leaves: [Pattern, string][] = [];
    if (p.kind === "array") {
      for (let i: usize = 0; i < p.elements.length; i++) {
        if (p.elements[i] === undefined) continue;
        const q: Ref<Pattern> = p.elements[i]!;
        let shaped = arrayPatternOf(nextId(this.cx.tables.ids), span);
        for (let j: usize = 0; j < i; j++) shaped.elements.push(undefined);
        shaped.elements.push(this.partShape(leaves, q));
        out.reads.push(this.partDeclared(shaped, cloneExpr(whole), { start: q.start, end: q.end }, undefined));
      }
      if (p.rest !== undefined) {
        let shaped = arrayPatternOf(nextId(this.cx.tables.ids), span);
        for (let j: usize = 0; j < p.elements.length; j++) shaped.elements.push(undefined);
        shaped.rest = this.partShape(leaves, p.rest!);
        out.reads.push(this.partDeclared(shaped, cloneExpr(whole), { start: p.rest!.start, end: p.rest!.end }, undefined));
      }
    } else if (p.rest !== undefined) {
      // An object's rest is read with every property it leaves out, in one declaration.
      const shape = this.partShape(leaves, p);
      out.reads.push(this.partDeclared(shape, cloneExpr(whole), { start: p.start, end: p.end }, undefined));
    } else {
      for (const prop of p.props) {
        const shaped = this.partShape(leaves, prop.value);
        const objectId = nextId(this.cx.tables.ids);
        const propId = nextId(this.cx.tables.ids);
        out.reads.push(this.partDeclared({ id: objectId, kind: "object", props: [{ ...clonePatternProp(prop), id: propId, value: shaped }], rest: undefined, ...span }, cloneExpr(whole), { start: prop.value.start, end: prop.value.end }, undefined));
      }
    }
    for (const [q, name] of leaves) {
      const read = this.partRead(out, name, { start: q.start, end: q.end });
      this.destructureWrite(out, q, read);
    }
  }
  /** @throws {CompileError} */
  private partShape(this: Mut<this>, leaves: Mut<[Pattern, string][]>, q: Ref<Pattern>): Pattern {
    const at = { start: q.start, end: q.end };
    if (q.kind === "default" && (q.target.kind === "ident" || q.target.kind === "expr")) {
      const name = this.freshPart();
      leaves.push([clonePattern(q), name]);
      return { id: nextId(this.cx.tables.ids), kind: "default", target: { id: nextId(this.cx.tables.ids), kind: "ident", name, ...at }, value: { id: nextId(this.cx.tables.ids), kind: "null", ...at }, ...at };
    }
    if (q.kind === "ident" || q.kind === "expr") {
      const name = this.freshPart();
      leaves.push([clonePattern(q), name]);
      return { id: nextId(this.cx.tables.ids), kind: "ident", name, ...at };
    }
    if (q.kind === "array") {
      let shaped = arrayPatternOf(nextId(this.cx.tables.ids), { start: q.start, end: q.end });
      for (const x of q.elements) shaped.elements.push(x === undefined ? undefined : this.partShape(leaves, x));
      if (q.rest !== undefined) shaped.rest = this.partShape(leaves, q.rest!);
      return shaped;
    }
    if (q.kind === "object") {
      let props: PatternProp[] = [];
      for (const x of q.props) {
        const value = this.partShape(leaves, x.value);
        props.push({ ...clonePatternProp(x), id: nextId(this.cx.tables.ids), value });
      }
      const rest = q.rest !== undefined ? this.partShape(leaves, q.rest!) : undefined;
      return objectPattern(nextId(this.cx.tables.ids), props, rest, q);
    }
    throw new CompileError("E0003", "this can't be a destructuring target; assign to a variable, a field or an element", q.start, q.end);
  }

  // The type a destructured part's fresh variable takes: its target's, as declared.
  /** @throws {CompileError} */
  partType(this: Mut<this>, s: Ref<Stmt>): Type | undefined {
    const target = this.cx.tables.destructuredParts.get(s);
    if ((target === undefined)) return undefined;
    if (target.kind === "ident") { const found = this.lookup(target.name, undefined); return found === undefined ? undefined : this.cx.localOf(found).type; }
    // A field of 'this' has its declared type, which a constructor may not read yet.
    if (target.kind === "member" && target.object.kind === "this" && this.f().self !== undefined) return this.cx.tables.typing.allFields(this.f().self!.type as ClassType).find((x) => x.name === target.name)?.type;
    // A target with only a setter can't be read for its type; its part keeps its own.
    try {
      const read = renumberExpr(cloneExpr(target), () => nextId(this.cx.tables.ids));
      this.exprsState.asDeclared.add(read.id);
      const t = this.exprs().value(read);
      return this.cx.kindOf(t) === "ref" ? undefined : t;
    } catch (err) {
      if (err instanceof CompileError) return undefined;
      throw err;
    }
  }

  // In an async function, an await inside a statement's expression that can run first is awaited
  // as a statement of its own just before it, into a constant the expression then reads, which the
  // coroutine's frame keeps across the pause as it keeps any variable.
  private awaitsApart(this: Mut<this>, list: Mut<Stmt[]>) {
    if (this.f().async !== true) return;
    for (let k = list.length; k > 0; k--) {
      const i = k - 1;
      const peeked = this.cx.tables.rewrites.getStmt(list[i]!.id);
      const s: Ref<Stmt> = peeked !== undefined ? peeked : list[i]!;
      let parts: Stmt[] = [];
      for (const a of awaitsBefore(s)) {
        if (this.cx.tables.rewrites.rewritten(a) !== undefined) continue;
        const at = { start: a.start, end: a.end };
        const name = `awaited ${a.id}`;
        const init = withIdExpr(cloneExpr(a), nextId(this.cx.tables.ids), 0);
        const target: Pattern = { id: nextId(this.cx.tables.ids), kind: "ident", name, ...at };
        parts.push({ id: nextId(this.cx.tables.ids), kind: "let", keyword: "const", declarations: [{ id: nextId(this.cx.tables.ids), target, type: undefined, init, ...at }], ...at });
        this.cx.tables.rewrites.replaceAt(a.id, { id: a.id, kind: "ident", name, ...at });
      }
      let at = i;
      while (parts.length > 0) list.splice(at++ as i64, 0, parts.shift()!);
    }
  }

  // `let a = 1, b = a` is a declaration per name, in order, each seeing those before it. A
  // `for` head's go in a block around the loop, which scopes them as the head does.
  /** @throws {CompileError} */
  separate(this: Mut<this>, list: Mut<Stmt[]>) {
    for (let k = list.length; k > 0; k--) {
      const i = k - 1;
      const peeked = this.cx.tables.rewrites.getStmt(list[i]!.id);
      // What replaces the statement is worked out first, and the list changed once that is done.
      const s: Ref<Stmt> = peeked !== undefined ? peeked : list[i]!;
      let parts: Stmt[] | undefined = undefined;
      let block: Stmt | undefined = undefined;
      if (s.kind === "expr" && s.expr.kind === "destructure") parts = this.destructuring(s.expr);
      else if (s.kind === "let" && s.declarations.length > 1) {
        let split: Stmt[] = [];
        for (let n: usize = 0; n < s.declarations.length; n++) {
          const d: Ref<Declarator> = s.declarations[n]!;
          split.push({ id: nextId(this.cx.tables.ids), kind: "let", keyword: s.keyword, declarations: [cloneDeclarator(d)], start: n === 0 ? s.start : d.start, end: d.end });
        }
        parts = split;
      } else {
        // Only a labeled loop is copied out from under its labels.
        const several = s.kind === "labeled" ? severalInit(unlabeled(this.cx.tables.rewrites, s)) : severalInit(s);
        if (several !== undefined) {
          const made: Stmt = { id: nextId(this.cx.tables.ids), kind: "block", body: [several, cloneStmt(s)], start: s.start, end: s.end };
          const unwrapped = s.kind === "labeled" ? withoutInit(unlabeled(this.cx.tables.rewrites, s)) : withoutInit(s);
          this.cx.tables.wrappedIn.set(standIn(s), cloneStmt(made));
          this.cx.tables.rewrites.replaceStmt(unwrapped, cloneStmt(unwrapped));
          block = made;
        }
      }
      if (parts !== undefined) {
        list.splice(i as i64, 1);
        let at = i;
        while (parts.length > 0) list.splice(at++ as i64, 0, parts.shift()!);
        continue;
      }
      if (block !== undefined) {
        list[i] = block;
        continue;
      }
      // Inside the block it was moved into, the loop is already where it belongs.
      const wrapped = this.cx.tables.wrappedIn.get(list[i]!);
      if (wrapped !== undefined && wrapped.kind === "block" && (i === 0 || wrapped.body.length === 0 || list[i - 1]!.id !== wrapped.body[0]!.id)) list[i] = cloneStmt(wrapped);
    }
  }

  // Checks a list of statements in order. What an `if` that leaves early proves holds for
  // the statements after it, and so does what an assignment sets. Gives the type each binding
  // the list writes has at its end.
  /** @throws {CompileError} */
  statements(this: Mut<this>, owner: usize, field: string, given: Ref<Stmt[]>, top = false): Facts {
    // A list is checked as a copy, edited where checking splits, moves or adds statements, and
    // recorded for the rebuild; a list checked again starts from its edited form.
    const bodyId = this.f().bodyId;
    const edited = this.cx.tables.rewrites.listIn(bodyId, owner, field);
    let list: Stmt[] = edited !== undefined ? edited.slice() : given.slice();
    this.separate(list);
    this.awaitsApart(list);
    this.hoist(list);
    const before = this.state.facts.length;
    const writes = this.state.written.length;
    const open = this.state.awaited.length;
    for (let i = 0; i < list.length; i++) {
      if (this.state.awaited.length > 0) this.disposedBefore(list, i);
      const inserted = this.cx.tables.insertedAfter.get(list[i]!);
      if (inserted !== undefined && inserted.length > 0 && (i + 1 < list.length ? list[i + 1]!.id : undefined) !== inserted[0]!.id) for (let k: usize = 0; k < inserted.length; k++) list.splice((i + 1 + k) as i64, 0, cloneStmt(inserted[k]!));
      const s: Ref<Stmt> = list[i]!;
      const outerWalking = this.state.walking;
      const outerAfter = this.state.after.splice(0);
      this.state.walking = s.id;
      this.state.after = [];
      const mark = this.state.changed.length;
      if (this.ruledOut()) this.markUnreached(s);
      const after = top ? this.topStatement(s) : this.statement(s);
      let added = this.state.after.splice(0);
      this.state.walking = outerWalking;
      this.state.after = outerAfter;
      let at = i + 1;
      while (added.length > 0) list.splice(at++ as i64, 0, added.shift()!);
      if (after !== undefined) this.state.facts.push(this.current(after, mark));
      this.awaitedFrom(list, i);
    }
    this.state.awaited.splice(open as i64);
    if (list.length !== given.length || list.some((x, i) => x.id !== given[i as usize]!.id)) this.cx.tables.rewrites.replaceList(bodyId, owner, field, list);
    let ends: Facts = new Map<string, Type>();
    for (const { local } of this.state.written.slice(writes as i64)) {
      // A field path written is forgotten wherever it was narrowed, so it is joined as declared;
      // no value has type `void`, so it marks one.
      if (isPath(local)) {
        ends.set(local, "void");
        continue;
      }
      const n = Number(local);
      if (n === undefined) continue;
      const declaredType = this.cx.localOf(n as LocalId).type;
      ends.set(local, this.narrowed(n as LocalId) ?? declaredType);
    }
    while (this.state.facts.length > before) this.state.facts.pop();
    return ends;
  }

  // An `await using` declaration just checked, at `i` in its list, opens its binding's scope: the
  // rest of the list, which goes in a `try` of its own. A variable before it says whether the
  // disposer has been started. An error thrown through the scope is caught, the disposer awaited,
  // and the error thrown again; after the `try` the disposer is awaited unless a way out of the
  // scope did that, as `disposedBefore` makes each do.
  /** @throws {CompileError} */
  private awaitedFrom(this: Mut<this>, list: Mut<Stmt[]>, i: usize): void {
    const s: Ref<Stmt> = list[i]!;
    if (s.kind !== "let" || s.keyword !== "await using") return;
    const d: Ref<Declarator> = s.declarations[0]!;
    const local = this.locals().get(s);
    if (local === undefined || d.target.kind !== "ident") return;
    const held = this.cx.localOf(local).type;
    const clears = this.cx.tables.typing.disposable(held);
    const bound: Awaited = { name: d.target.name, local, clears, targets: this.state.targets.length, finalizing: this.state.finalizing, start: s.start, end: s.end };
    const at = { start: s.start, end: s.end };
    this.state.awaited.push({ ...bound });
    // A list checked again holds what its first check added.
    if (i + 1 < list.length && declaredNames(list[i + 1]!).includes(startedName(bound.name))) return;
    const flag: Pattern = { id: nextId(this.cx.tables.ids), kind: "ident", name: startedName(bound.name), start: at.start, end: at.end };
    const unset: Expr = { id: nextId(this.cx.tables.ids), kind: "bool", value: false, start: at.start, end: at.end };
    const started = letOf(nextId(this.cx.tables.ids), "let", { id: nextId(this.cx.tables.ids), target: flag, type: undefined, init: unset, start: at.start, end: at.end }, at);
    const caught: Pattern = { id: nextId(this.cx.tables.ids), kind: "ident", name: thrownName(bound.name), start: at.start, end: at.end };
    const again: Stmt = { id: nextId(this.cx.tables.ids), kind: "throw", value: this.partIdent(thrownName(bound.name), at), start: at.start, end: at.end };
    const handler: Stmt[] = [this.unlessStarted(bound, at), again];
    const rest = list.splice((i + 1) as i64);
    list.push(started);
    list.push({ id: nextId(this.cx.tables.ids), kind: "try", block: rest, param: caught, paramType: undefined, handler, finalizer: undefined, start: at.start, end: at.end });
    list.push(this.unlessStarted(bound, at));
  }

  // Awaits an `await using` binding's disposer unless a way out of its scope already has, as one
  // whose disposer threw into a `catch` inside the scope has.
  private unlessStarted(this: Mut<this>, a: Ref<Awaited>, at: Ref<Span>): Stmt {
    const pending: Expr = { id: nextId(this.cx.tables.ids), kind: "unary", op: "!", operand: this.partIdent(startedName(a.name), at), start: at.start, end: at.end };
    return { id: nextId(this.cx.tables.ids), kind: "if", cond: pending, then: this.disposal(a, at), else: undefined, start: at.start, end: at.end };
  }

  // What awaits an `await using` binding's disposer: the variable saying it has been started is
  // set first, so nothing awaits it a second time when it throws. Once it has completed, a class
  // with a disposer too has its liveness marker cleared, so dropping the value doesn't also run
  // that one; a panic or a dropped future before then leaves the marker, and the drop runs it.
  private disposal(this: Mut<this>, a: Ref<Awaited>, at: Ref<Span>): Stmt[] {
    const yes: Expr = { id: nextId(this.cx.tables.ids), kind: "bool", value: true, start: at.start, end: at.end };
    const set: Expr = { id: nextId(this.cx.tables.ids), kind: "assign", op: "=", target: this.partIdent(startedName(a.name), at), value: yes, start: at.start, end: at.end };
    const callee: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: this.partIdent(a.name, at), name: ASYNC_DISPOSE, optional: false, start: at.start, end: at.end };
    const call: Expr = { id: nextId(this.cx.tables.ids), kind: "call", callee, typeArgs: [], args: [], optional: false, start: at.start, end: at.end };
    const awaited: Expr = { id: nextId(this.cx.tables.ids), kind: "unary", op: "await", operand: call, start: at.start, end: at.end };
    let out: Stmt[] = [{ id: nextId(this.cx.tables.ids), kind: "expr", expr: set, start: at.start, end: at.end }, { id: nextId(this.cx.tables.ids), kind: "expr", expr: awaited, start: at.start, end: at.end }];
    if (a.clears) {
      const marker: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: this.partIdent(a.name, at), name: LIVE, optional: false, start: at.start, end: at.end };
      const no: Expr = { id: nextId(this.cx.tables.ids), kind: "bool", value: false, start: at.start, end: at.end };
      const clear: Expr = { id: nextId(this.cx.tables.ids), kind: "assign", op: "=", target: marker, value: no, start: at.start, end: at.end };
      out.push({ id: nextId(this.cx.tables.ids), kind: "expr", expr: clear, start: at.start, end: at.end });
    }
    return out;
  }

  // A `return`, `break` or `continue` at `i` in a list, before it is checked: one that leaves the
  // scope of `await using` bindings first awaits their disposers, innermost first, a returned
  // value computed before them and held in a variable. The statements go before it in the list,
  // so the list still ends with the jump.
  /** @throws {CompileError} */
  private disposedBefore(this: Mut<this>, list: Mut<Stmt[]>, i: usize): void {
    const peeked = this.cx.tables.rewrites.getStmt(list[i]!.id);
    const s: Ref<Stmt> = peeked !== undefined ? peeked : list[i]!;
    if (s.kind !== "return" && s.kind !== "break" && s.kind !== "continue") return;
    // A list checked again holds what its first check added.
    if (i > 0 && endsAwaited(list[i - 1]!)) return;
    // A jump leaves the bindings declared inside its target, and a `return` all of them, unless
    // it is in a match arm, which it gives a value and never leaves.
    let from = this.state.awaited.length;
    if (s.kind === "break" || s.kind === "continue") {
      const target = this.jumpTarget(s);
      const depth = this.state.targets.findIndex((t) => t.stmt.id === target.id);
      while (from > 0 && (this.state.awaited[from - 1]!.targets as i64) > depth) from--;
    } else if (!this.state.targets.some((t) => t.kind === "arm")) from = 0;
    if (from === this.state.awaited.length) return;
    const at = { start: s.start, end: s.end };
    for (let k = from; k < this.state.awaited.length; k++) {
      const a: Awaited = { ...this.state.awaited[k]! };
      const leaves = `this '${s.kind}' leaves the scope of 'await using ${a.name}'`;
      if (this.state.finalizing > a.finalizing) throw new CompileError("E0412", `${leaves} from inside a 'try' with a 'finally', where its disposer can't be awaited yet; leave the scope after the 'try', as by setting a variable in it and testing that after it`, at.start, at.end);
      if (this.peek(a.name) !== a.local) throw new CompileError("E0412", `${leaves} where another '${a.name}' hides it, so its disposer can't be awaited here; give the inner '${a.name}' another name`, at.start, at.end);
    }
    let made: Stmt[] = [];
    let exit: Stmt;
    if (s.kind === "break" || s.kind === "continue") exit = { id: nextId(this.cx.tables.ids), kind: s.kind, label: s.label, start: at.start, end: at.end };
    else if (s.kind === "return" && s.value !== undefined) {
      const name = `returned ${s.start}`;
      const target: Pattern = { id: nextId(this.cx.tables.ids), kind: "ident", name, start: at.start, end: at.end };
      made.push(letOf(nextId(this.cx.tables.ids), "const", { id: nextId(this.cx.tables.ids), target, type: undefined, init: cloneExpr(s.value), start: at.start, end: at.end }, at));
      exit = { id: nextId(this.cx.tables.ids), kind: "return", value: this.partIdent(name, at), start: at.start, end: at.end };
    } else exit = { id: nextId(this.cx.tables.ids), kind: "return", value: undefined, start: at.start, end: at.end };
    for (let k = this.state.awaited.length; k > from; k--) {
      const leaving: Awaited = { ...this.state.awaited[k - 1]! };
      made.push(this.unlessStarted(leaving, at));
    }
    made.push(exit);
    list.splice(i as i64, 1);
    let to = i;
    while (made.length > 0) list.splice(to++ as i64, 0, made.shift()!);
  }

  // A declaration's type: as written, or as a later use demanded, or as the target its
  // destructured part goes to.
  /** @throws {CompileError} */
  private declaredType(this: Mut<this>, s: Ref<Stmt>, d: Ref<Declarator>): Type | undefined {
    if (d.type !== undefined) {
      const resolved = this.cx.resolver().resolveType(d.type);
      return this.cx.tables.typing.stored(resolved);
    }
    // A value held for a `return` while disposers are awaited is the function's result.
    if (d.target.kind === "ident" && d.target.name.startsWith("returned ")) return this.state.declared;
    const demanded = this.cx.demands.get(s);
    return demanded !== undefined ? demanded : this.partType(s);
  }

  // Whether a path reads a getter on the way, which runs each time the path is read.
  private computedRead(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" && this.calls().has(e)) return true;
    return (e.kind === "member" || e.kind === "index") && this.computedRead(e.object);
  }

  // `const { a, b: c = 1, ...rest } = v` and `const [x, , y = 0] = v`: the value goes to a
  // variable named for the pattern, and each name becomes a declaration of its part after it,
  // in the list being checked, so the names own the parts as Rust's `let` does. A nested
  // pattern is a declaration of its own, destructured in turn. A default is taken when its
  // part is null.
  /** @throws {CompileError} */
  destructured(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "let" }>>, d: Ref<Declarator>, pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>): undefined {
    if (this.state.walking !== s.id) throw unsupported("destructuring patterns here", pattern);
    // A place is read part by part where it is, so only the parts named move out of it, as in
    // Rust; any other value goes to a variable named for the pattern, as messages show it.
    if (d.init === undefined) throw new CompileError("E0406", "a destructuring declaration needs its value where it is declared, as TypeScript requires", d.start, d.end);
    const init: Ref<Expr> = d.init!;
    let type = readsPlace(init) && d.type === undefined ? this.exprs().value(init) : undefined;
    // A getter along the path runs each time the path is read, so its result is kept once.
    const inPlace = type !== undefined && !this.computedRead(init);
    // An index that isn't a number written in place runs once, into a variable of its own, in
    // the order the path reads them.
    let hoisted: Stmt[] = [];
    let indexes = new Map<usize, string>();
    const held = patternText(pattern);
    if (inPlace) {
      this.hoistIndexes(init, indexes, hoisted);
      this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "empty", start: s.start, end: s.end });
    } else {
      this.cx.tables.rewrites.replaceDeclarator(d, { ...d, target: { id: nextId(this.cx.tables.ids), kind: "ident", name: held, start: pattern.start, end: pattern.end } });
      this.statement(s);
      const declaredId = this.locals().get(s)!;
      type = this.cx.localOf(declaredId).type;
    }
    const destructuring: Type = type!;
    // A top-level const is read where it lives rather than lent.
    const root = pathRoot(init);
    const global = inPlace && root.kind === "ident" && !this.locals().has(root);
    const borrowed = this.cx.isRef(destructuring) && !global;
    const lowered = this.cx.tables.typing.lower(this.cx.isRef(destructuring) ? this.cx.tables.typing.rec(destructuring).to : destructuring);
    const l = this.cx.recOf(lowered);
    // An object-typed or interface-typed parameter stands for any type with its fields, which its
    // bound names.
    const bound = l?.kind === "param" ? l.bound : undefined;
    const whole = bound !== undefined && ["object", "interface"].includes(this.cx.tables.typing.kindOf(bound)) ? bound : lowered;
    const w = this.cx.recOf(whole);
    let parts: [Pattern, Expr, Type][] = [];
    const source: Ref<Expr> | undefined = inPlace ? init : undefined;
    if (pattern.kind === "object") {
      // A union of objects, as `as const` rows give, is read field by field, each field the union
      // of its members', as a member read of it is.
      const members = w?.kind === "union" ? w.members.slice() : [whole];
      if (!members.every((m) => this.cx.kindOf(m) === "object" || this.cx.kindOf(m) === "class" || (m === whole && this.cx.kindOf(m) === "interface"))) {
        throw new CompileError("E0003", `'{ ... }' destructures an object or an instance, not '${this.cx.tables.typing.show(destructuring)}'`, pattern.start, pattern.end);
      }
      let taken = new Set<string>();
      for (const p of pattern.props) {
        const key = typeof p.key === "string" ? p.key : this.exprs().knownKey(p.key);
        const found = members.map((m) => this.cx.tables.typing.field(m as ClassType | ObjectType, key));
        const method = w?.kind === "interface" && w.methods.some((m) => m.name === key);
        if (method) throw new CompileError("E0003", `'{ ... }' can't take method '${key}' out of '${this.cx.tables.typing.show(whole)}'; call it on the value, as in 'x.${key}()'`, p.start, p.end);
        if (found.some((f) => f === undefined)) throw new CompileError("E0502", `property '${key}' does not exist on type '${this.cx.tables.typing.show(whole)}'${didYouMean(key, this.sharedFields(members))}`, p.start, p.end);
        taken.add(key);
        const object = this.partFrom(source, indexes, held, { start: p.start, end: p.end });
        const fieldType = this.cx.tables.typing.unionType(found.map((f) => f!.type));
        const partId = nextId(this.cx.tables.ids);
        this.addPart(parts, p.value, { id: partId, kind: "member", object, name: key, optional: false, start: p.start, end: p.end }, fieldType);
      }
      if (pattern.rest !== undefined && w?.kind === "union") throw unsupported("rest patterns over a union of objects", pattern.rest!);
      if (pattern.rest !== undefined && w?.kind === "interface") throw unsupported("rest patterns over an interface's fields", pattern.rest!);
      // The rest is an object of the fields the pattern didn't name, taken over.
      if (pattern.rest !== undefined && (w?.kind === "object" || w?.kind === "class")) {
        const rest: Ref<Pattern> = pattern.rest!;
        const fields = w.kind === "class" ? this.cx.tables.typing.allFields(whole as ClassType) : w.fields.slice();
        let props: ObjectProp[] = [];
        for (const f of fields) {
          if (taken.has(f.name) || (f.access ?? "public") !== "public") continue;
          const object = this.partFrom(source, indexes, held, { start: rest.start, end: rest.end });
          props.push({ id: nextId(this.cx.tables.ids), kind: "property", key: f.name, value: { id: nextId(this.cx.tables.ids), kind: "member", object, name: f.name, optional: false, start: rest.start, end: rest.end }, start: rest.start, end: rest.end });
        }
        parts.push([clonePattern(rest), { id: nextId(this.cx.tables.ids), kind: "object", props, start: rest.start, end: rest.end }, whole]);
      }
    } else if (this.cx.tables.typing.isTuple(whole)) {
      const elements = this.cx.tables.typing.elementsOf(whole as ObjectType);
      const many = this.cx.tables.typing.rec(whole as ObjectType).rest;
      if (pattern.elements.length > elements.length && many === undefined) throw new CompileError("E0117", `tuple type '${this.cx.tables.typing.show(whole)}' of length ${elements.length} has no element at index ${elements.length}`, pattern.start, pattern.end);
      // A rest tuple's `...rest` takes its array where its fixed elements end, or a copy of the
      // part after the names taken from it, as an array pattern's rest is, when they copy.
      const later = (pattern.elements.length as i64) - (elements.length as i64);
      if (pattern.rest !== undefined && many !== undefined && (later < 0 || (later > 0 && !this.cx.tables.typing.isCopy(many)))) throw unsupported(later < 0 ? "rest patterns that don't start where a tuple's rest elements do" : "rest patterns after names taken from rest elements whose type doesn't copy", pattern.rest!);
      for (let i: usize = 0; i < pattern.elements.length; i++) {
        if (pattern.elements[i] === undefined) continue;
        const p: Ref<Pattern> = pattern.elements[i]!;
        const at = { start: p.start, end: p.end };
        // With a default, an element past the fixed ones may be missing, so it is read as
        // `.at(i)` on the rest, which an array pattern's default reads too.
        if (i >= elements.length && p.kind === "default") {
          // Read with `.at(i)`, a value that doesn't copy would be copied where `t[i]` moves it.
          if (!this.cx.tables.typing.isCopy(many!)) throw new CompileError("E0117", `a default past a tuple's fixed elements would take a '${this.cx.tables.typing.show(many!)}' out of the tuple's rest when it is there, leaving a hole; destructure without the default, or index it and clone`, p.start, p.end);
          const array: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: this.partFrom(source, indexes, held, at), name: "...", optional: false, ...at };
          this.cx.tables.restStarts.set(cloneExpr(array), elements.length);
          const read: Expr = { id: nextId(this.cx.tables.ids), kind: "call", callee: { id: nextId(this.cx.tables.ids), kind: "member", object: array, name: "at", optional: false, ...at }, args: [{ id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(i - elements.length), ...at }], typeArgs: [], optional: false, ...at };
          const optional = this.cx.tables.typing.unionType([many!, "null"]);
          this.addPart(parts, p, read, optional);
          continue;
        }
        const object = this.partFrom(source, indexes, held, at);
        const indexId = nextId(this.cx.tables.ids);
        const intId = nextId(this.cx.tables.ids);
        this.addPart(parts, p, { id: indexId, kind: "index", object, index: { id: intId, kind: "int", value: BigInt(i), ...at }, optional: false, ...at }, i < elements.length ? elements[i]! : many!);
      }
      // A fixed-length tuple's rest is a tuple of the elements after the names, as an object's
      // rest is an object of the fields not named.
      if (pattern.rest !== undefined && many === undefined) {
        const rest: Ref<Pattern> = pattern.rest!;
        const at = { start: rest.start, end: rest.end };
        let left = arrayExprOf(nextId(this.cx.tables.ids), at);
        for (let i = pattern.elements.length; i < elements.length; i++) {
          left.elements.push({ id: nextId(this.cx.tables.ids), kind: "index", object: this.partFrom(source, indexes, held, at), index: { id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(i), ...at }, optional: false, ...at });
        }
        parts.push([clonePattern(rest), left, this.cx.tables.typing.tupleType(elements.slice(pattern.elements.length as i64))]);
      } else if (pattern.rest !== undefined) {
        const rest: Ref<Pattern> = pattern.rest!;
        const at = { start: rest.start, end: rest.end };
        const array: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: this.partFrom(source, indexes, held, at), name: "...", optional: false, ...at };
        this.cx.tables.restStarts.set(cloneExpr(array), elements.length);
        const taken: Expr = later === 0 ? array : { id: nextId(this.cx.tables.ids), kind: "call", callee: { id: nextId(this.cx.tables.ids), kind: "member", object: array, name: "slice", optional: false, ...at }, args: [{ id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(later), ...at }], typeArgs: [], optional: false, ...at };
        const restType = this.cx.tables.typing.arrayType(many!);
        this.addPart(parts, rest, taken, restType);
      }
    } else if (w?.kind === "array") {
      const element = w.element;
      // An array's elements are read as `xs[i]`, which a value that moves would leave a hole in.
      if (!this.cx.tables.typing.isCopy(element)) throw new CompileError("E0202", `an array pattern reads each element as 'xs[i]', and a '${this.cx.tables.typing.show(element)}' would be moved out of the array, leaving a hole; index it and clone, or loop over it`, pattern.start, pattern.end);
      for (let i: usize = 0; i < pattern.elements.length; i++) {
        if (pattern.elements[i] === undefined) continue;
        const p: Ref<Pattern> = pattern.elements[i]!;
        const at = { start: p.start, end: p.end };
        const index: Expr = { id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(i), ...at };
        const object = this.partFrom(source, indexes, held, at);
        // With a default, a missing element is the default rather than a panic.
        if (p.kind === "default") {
          const read: Expr = { id: nextId(this.cx.tables.ids), kind: "binary", op: "??", left: { id: nextId(this.cx.tables.ids), kind: "call", callee: { id: nextId(this.cx.tables.ids), kind: "member", object, name: "at", optional: false, ...at }, args: [index], typeArgs: [], optional: false, ...at }, right: cloneExpr(p.value), ...at };
          parts.push([clonePattern(p.target), read, element]);
        } else parts.push([clonePattern(p), { id: nextId(this.cx.tables.ids), kind: "index", object, index, optional: false, ...at }, element]);
      }
      if (pattern.rest !== undefined) {
        const rest: Ref<Pattern> = pattern.rest!;
        const at = { start: rest.start, end: rest.end };
        const slice: Expr = { id: nextId(this.cx.tables.ids), kind: "call", callee: { id: nextId(this.cx.tables.ids), kind: "member", object: this.partFrom(source, indexes, held, at), name: "slice", optional: false, ...at }, args: [{ id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(pattern.elements.length), ...at }], typeArgs: [], optional: false, ...at };
        parts.push([clonePattern(rest), slice, whole]);
      }
    } else throw new CompileError("E0003", `'[ ... ]' destructures a tuple, like '[i64, string]', or an array, not '${this.cx.tables.typing.show(destructuring)}'`, pattern.start, pattern.end);
    let lets: Stmt[] = [];
    while (parts.length > 0) {
      const [target, partInit, partType] = parts.shift()!;
      const at = { start: target.start, end: target.end };
      // A part of a borrowed value is borrowed too, as a loop's pattern's parts are; an array's
      // parts copy.
      const lent = borrowed && target.kind === "ident" && (partInit.kind === "member" || (partInit.kind === "index" && this.cx.tables.typing.isTuple(whole)));
      // Only a tuple's rest is made as an array literal, which its type keeps a tuple.
      const annotated = partInit.kind === "array" ? this.tuplePreset(partType, at) : undefined;
      const declarator: Declarator = { id: nextId(this.cx.tables.ids), target, type: annotated, init: partInit, ...at };
      if (lent) this.cx.tables.loopParts.add({ ...declarator });
      lets.push(letOf(nextId(this.cx.tables.ids), s.keyword, declarator, at));
    }
    // A parameter's parts come before a derived constructor's `super(...)`, as its whole did.
    let made: Stmt[] = [];
    while (hoisted.length > 0) made.push(hoisted.shift()!);
    while (lets.length > 0) made.push(lets.shift()!);
    if (this.cx.tables.prologues.has(s)) for (const x of made) this.cx.tables.prologues.add(cloneStmt(x));
    this.cx.tables.insertedAfter.set({ ...s }, made.map((x) => cloneStmt(x)));
    while (made.length > 0) this.state.after.push(made.shift()!);
    return undefined;
  }
  // The indexes along a path that aren't numbers written in place, each run once into a variable
  // of its own, in the order the path reads them.
  private hoistIndexes(this: Mut<this>, e: Ref<Expr>, indexes: Mut<Map<usize, string>>, hoisted: Mut<Stmt[]>): void {
    if (e.kind === "index" && e.index.kind !== "int") {
      const name = `index ${e.index.start}`;
      indexes.set(e.id, name);
      const at = { start: e.index.start, end: e.index.end };
      // An index into an array or a string is a `usize`, which gives a literal sum its type.
      const usize: TypeNode = { id: nextId(this.cx.tables.ids), kind: "ref", name: "usize", args: [], ...at };
      hoisted.unshift({ id: nextId(this.cx.tables.ids), kind: "let", keyword: "const", declarations: [{ id: nextId(this.cx.tables.ids), target: { id: nextId(this.cx.tables.ids), kind: "ident", name, ...at }, type: usize, init: cloneExpr(e.index), ...at }], ...at });
    }
    if (e.kind === "member" || e.kind === "index") this.hoistIndexes(e.object, indexes, hoisted);
  }
  // A part of a destructured value: its target, with a default taken when the part is null.
  private addPart(this: Mut<this>, parts: Mut<[Pattern, Expr, Type][]>, target: Ref<Pattern>, read: Expr, t: Type): void {
    if (target.kind !== "default") {
      parts.push([clonePattern(target), read, t]);
      return;
    }
    const u = this.cx.recOf(t);
    const empty = t === "null" || (u?.kind === "union" && u.members.includes("null"));
    parts.push([clonePattern(target.target), empty ? { id: nextId(this.cx.tables.ids), kind: "binary", op: "??", left: read, right: cloneExpr(target.value), start: target.start, end: target.end } : read, t]);
  }
  // Where a destructured part is read from: the place itself, read again at `at`, or the
  // variable named for the pattern.
  private partFrom(this: Mut<this>, init: Ref<Expr> | undefined, indexes: Ref<Map<usize, string>>, held: string, at: Ref<Span>): Expr {
    if (init === undefined) return { id: nextId(this.cx.tables.ids), kind: "ident", name: held, start: at.start, end: at.end };
    return this.placeCopy(init, indexes, at);
  }
  private placeCopy(this: Mut<this>, e: Ref<Expr>, indexes: Ref<Map<usize, string>>, at: Ref<Span>): Expr {
    if (e.kind === "member") {
      const object = this.placeCopy(e.object, indexes, at);
      return { ...e, id: nextId(this.cx.tables.ids), object, start: at.start, end: at.end };
    }
    if (e.kind === "index") {
      const object = this.placeCopy(e.object, indexes, at);
      const name = indexes.get(e.id);
      const index: Expr = name !== undefined ? { id: nextId(this.cx.tables.ids), kind: "ident", name, start: e.index.start, end: e.index.end } : withIdExpr(cloneExpr(e.index), nextId(this.cx.tables.ids), 0);
      return { ...e, id: nextId(this.cx.tables.ids), object, index, start: at.start, end: at.end };
    }
    return withIdExpr(cloneExpr(e), nextId(this.cx.tables.ids), 0, [at.start, at.end]);
  }

  // `for (const [k, v] of pairs)` and `for (const { x, y } of points)`: the element goes to a
  // variable named for the pattern, and each name becomes a `const` of its part at the top of
  // the body. A part of a borrowed element is borrowed, or copied when it copies.
  // `for (const x of t)` over a tuple reads each position in turn, as a counted loop over its
  // length choosing `t[0]`, `t[1]` and so on: each element is a copy when they all copy, typed
  // as their union, or lent when they share one type that doesn't. A union of references to
  // different types can't be held, so those are refused.
  /** @throws {CompileError} */
  private tupleLoop(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>, tuple: ObjectType): Stmt {
    const rest = this.cx.tables.typing.rec(tuple).rest;
    const fixed = this.cx.tables.typing.elementsOf(tuple);
    let parts: Type[] = [...fixed];
    if (rest !== undefined) parts.push(rest);
    if (parts.length === 0) throw new CompileError("E0119", "this tuple is empty, so a 'for...of' over it would never run its body", s.right.start, s.right.end);
    const element = parts.every((p) => this.cx.tables.typing.isCopy(p)) ? this.cx.tables.typing.unionType(parts) : parts.every((p) => p === parts[0]) ? this.cx.tables.typing.refType(parts[0]!, false) : undefined;
    if (element === undefined) throw unsupported("'for...of' loops over a tuple whose elements differ in type and don't all copy", s.right);
    const at = { start: s.right.start, end: s.right.end };
    // JavaScript's loop keeps the tuple it started with, and this one reads the variable on each
    // pass, so a body giving the variable a new tuple is refused rather than read differently.
    const peeked = this.cx.tables.rewrites.getExpr(s.right.id);
    const root: Ref<Expr> = peeked !== undefined ? peeked : s.right;
    if (root.kind === "ident" && assignsOwn(s.body, root.name)) throw new CompileError("E0203", `cannot give '${root.name}' a new tuple inside a 'for...of' over it, which reads it on each pass; change its elements, or loop over a copy, as in 'const each = ${root.name};'`, at.start, at.end);
    // Each element reads the tuple again, so it has to be a place, not a value made for the loop.
    if (this.tuplePlace(s.right) === undefined) throw new CompileError("E0212", "a 'for...of' over a tuple reads it once per element, so it needs a name; give the value one first, as in 'const t = ...;'", at.start, at.end);
    let chosen: Expr = rest === undefined ? this.tupleMember(s.right, String(fixed.length - 1), at) : { id: nextId(this.cx.tables.ids), kind: "index", object: this.tupleMember(s.right, "...", at), index: { id: nextId(this.cx.tables.ids), kind: "binary", op: "-", left: this.tupleCounter(at), right: this.tupleInt(fixed.length, at), ...at }, optional: false, ...at };
    for (let i = rest === undefined ? (fixed.length as i64) - 2 : (fixed.length as i64) - 1; i >= 0; i--) {
      const n = i as usize;
      const cond: Expr = { id: nextId(this.cx.tables.ids), kind: "binary", op: "===", left: this.tupleCounter(at), right: this.tupleInt(n, at), ...at };
      const then = this.tupleMember(s.right, String(n), at);
      chosen = { id: nextId(this.cx.tables.ids), kind: "conditional", cond, then, else: chosen, ...at };
    }
    const left = loopLet(s.left);
    const d: Ref<Declarator> = left.declarations[0]!;
    const elementType = this.tuplePreset(element, at);
    const each: Stmt = { id: nextId(this.cx.tables.ids), kind: "let", keyword: left.keyword, declarations: [{ ...d, id: nextId(this.cx.tables.ids), type: elementType, init: chosen }], start: left.start, end: left.end };
    const position = this.tuplePreset("usize", at);
    const init: Stmt = { id: nextId(this.cx.tables.ids), kind: "let", keyword: "let", declarations: [{ id: nextId(this.cx.tables.ids), target: { id: nextId(this.cx.tables.ids), kind: "ident", name: "tuple position", ...at }, type: position, init: this.tupleInt(0, at), ...at }], ...at };
    const test: Expr = { id: nextId(this.cx.tables.ids), kind: "binary", op: "<", left: this.tupleCounter(at), right: this.tupleMember(s.right, "length", at), ...at };
    const update: Expr = { id: nextId(this.cx.tables.ids), kind: "update", op: "++", prefix: false, operand: this.tupleCounter(at), ...at };
    const body: Stmt = { id: nextId(this.cx.tables.ids), kind: "block", body: s.body.slice(), start: s.body.length > 0 ? s.body[0]!.start : s.end, end: s.end };
    return this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "for", init, test, update, body: [each, body], start: s.start, end: s.end });
  }
  // A fresh path to the place a tuple loop reads, or nothing when it isn't one.
  private tuplePlace(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    const peeked = this.cx.tables.rewrites.getExpr(given.id);
    const x: Ref<Expr> = peeked !== undefined ? peeked : given;
    if (x.kind === "ident") return { id: nextId(this.cx.tables.ids), kind: "ident", name: x.name, start: x.start, end: x.end };
    if (x.kind === "this") return { id: nextId(this.cx.tables.ids), kind: "this", start: x.start, end: x.end };
    if (x.kind !== "member" || x.optional || this.calls().has(x)) return undefined;
    const object = this.tuplePlace(x.object);
    if (object === undefined) return undefined;
    return { id: nextId(this.cx.tables.ids), kind: "member", object, name: x.name, optional: false, start: x.start, end: x.end };
  }
  private tupleMember(this: Mut<this>, right: Ref<Expr>, name: string, at: Ref<Span>): Expr {
    const object = this.tuplePlace(right)!;
    return { id: nextId(this.cx.tables.ids), kind: "member", object, name, optional: false, start: at.start, end: at.end };
  }
  private tupleCounter(this: Mut<this>, at: Ref<Span>): Expr {
    return { id: nextId(this.cx.tables.ids), kind: "ident", name: "tuple position", start: at.start, end: at.end };
  }
  private tupleInt(this: Mut<this>, n: usize, at: Ref<Span>): Expr {
    return { id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(n), start: at.start, end: at.end };
  }
  private tuplePreset(this: Mut<this>, t: Type, at: Ref<Span>): TypeNode {
    const name = this.cx.tables.typing.show(t);
    const made: TypeNode = { id: nextId(this.cx.tables.ids), kind: "ref", name, args: [], start: at.start, end: at.end };
    this.cx.tables.presetTypes.set(cloneTypeNode(made), t);
    return made;
  }

  /** @throws {CompileError} */
  loopPattern(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>, d: Ref<Declarator>, pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>): Stmt {
    if (!namesOnly(pattern)) return this.loopDestructure(s, d, pattern);
    // Each name the pattern binds, and how its part is read from the element: by position, or
    // by key.
    let parts: { id: usize; name: string; at: Span; index: usize | undefined; key: string; read: Span }[] = [];
    if (pattern.kind === "array") {
      let i: usize = 0;
      for (const p of pattern.elements) {
        const at = i;
        i++;
        if (p === undefined) continue;
        if (p.kind !== "ident") throw unsupported(p.kind === "default" ? "defaults in destructuring patterns" : "nested destructuring patterns", p);
        parts.push({ id: p.id, name: p.name, at: { start: p.start, end: p.end }, index: at, key: "", read: { start: p.start, end: p.end } });
      }
    } else {
      for (const p of pattern.props) {
        const key = typeof p.key === "string" ? p.key : this.exprs().knownKey(p.key);
        const v: Ref<Pattern> = p.value;
        if (v.kind !== "ident") throw unsupported(v.kind === "default" ? "defaults in destructuring patterns" : "nested destructuring patterns", v);
        parts.push({ id: v.id, name: v.name, at: { start: v.start, end: v.end }, index: undefined, key, read: { start: p.start, end: p.end } });
      }
    }
    let shown: string[] = [];
    if (pattern.kind === "array") for (const p of pattern.elements) shown.push(p !== undefined && p.kind === "ident" ? p.name : "");
    else for (const p of parts) shown.push(p.name);
    const held = pattern.kind === "array" ? `[${shown.join(", ")}]` : `{ ${shown.join(", ")} }`;
    const left = loopLet(s.left);
    let lets: Stmt[] = [];
    for (const p of parts) {
      const at = { start: p.at.start, end: p.at.end };
      const whole: Expr = { id: nextId(this.cx.tables.ids), kind: "ident", name: held, ...at };
      const init: Expr = p.index !== undefined
        ? { id: nextId(this.cx.tables.ids), kind: "index", object: whole, index: { id: nextId(this.cx.tables.ids), kind: "int", value: BigInt(p.index), ...at }, optional: false, ...at }
        : { id: nextId(this.cx.tables.ids), kind: "member", object: whole, name: p.key, optional: false, start: p.read.start, end: p.read.end };
      const declarator: Declarator = { id: nextId(this.cx.tables.ids), target: { id: p.id, kind: "ident", name: p.name, ...at }, type: undefined, init, ...at };
      this.cx.tables.loopParts.add({ ...declarator });
      lets.push(letOf(nextId(this.cx.tables.ids), left.keyword, declarator, at));
    }
    const target: Declarator = this.cx.tables.rewrites.replaceDeclarator(d, { ...d, target: { id: nextId(this.cx.tables.ids), kind: "ident", name: held, start: pattern.start, end: pattern.end } });
    // The loop's own body is a block inside the parts' scope, so it may declare their names.
    const body: Stmt = { id: nextId(this.cx.tables.ids), kind: "block", body: s.body.slice(), start: s.body.length > 0 ? s.body[0]!.start : s.end, end: s.end };
    lets.push(body);
    const declared = this.cx.tables.rewrites.replaceStmt(left, { ...left, declarations: [target] }) as Extract<Stmt, { kind: "let" }>;
    return this.cx.tables.rewrites.replaceStmt(s, { ...s, left: declared, body: lets });
  }

  // A loop pattern with a rest, a default or a nested pattern: the element goes to a variable
  // named for the pattern, destructured at the top of the body as a declaration of it is.
  /** @throws {CompileError} */
  private loopDestructure(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>, d: Ref<Declarator>, pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>): Stmt {
    const held = patternText(pattern);
    const at = { start: pattern.start, end: pattern.end };
    const left = loopLet(s.left);
    const whole: Expr = { id: nextId(this.cx.tables.ids), kind: "ident", name: held, ...at };
    const parts: Declarator = { id: nextId(this.cx.tables.ids), target: clonePattern(pattern), type: undefined, init: whole, ...at };
    const target: Declarator = this.cx.tables.rewrites.replaceDeclarator(d, { ...d, target: { id: nextId(this.cx.tables.ids), kind: "ident", name: held, ...at } });
    // The loop's own body is a block inside the parts' scope, so it may declare their names.
    const body: Stmt = { id: nextId(this.cx.tables.ids), kind: "block", body: s.body.slice(), start: s.body.length > 0 ? s.body[0]!.start : s.end, end: s.end };
    const declared = this.cx.tables.rewrites.replaceStmt(left, { ...left, declarations: [target] }) as Extract<Stmt, { kind: "let" }>;
    return this.cx.tables.rewrites.replaceStmt(s, { ...s, left: declared, body: [letOf(nextId(this.cx.tables.ids), left.keyword, parts, at), body] });
  }

  // A name a loop's pattern binds: its part of the element, borrowed when the element is.
  /** @throws {CompileError} */
  loopPart(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "let" }>>, d: Ref<Declarator>): undefined {
    const init: Ref<Expr> = d.init!;
    const object: Ref<Expr> = init.kind === "index" || init.kind === "member" ? init.object : init;
    const whole = this.exprs().value(object);
    const element = this.cx.isRef(whole) ? this.cx.tables.typing.rec(whole).to : whole;
    if (init.kind === "index" && !this.cx.tables.typing.isTuple(element)) throw new CompileError("E0801", `only tuples, like '[i64, string]', can be destructured so far, not '${this.cx.tables.typing.show(element)}'`, d.start, d.end);
    const type = this.exprs().value(init);
    const name = (d.target as Extract<Pattern, { kind: "ident" }>).name;
    // A `let` part may change, or be pointed elsewhere when it is borrowed, as a `let` loop
    // variable may.
    if (this.cx.isRef(whole) && !this.cx.tables.typing.isCopy(type)) {
      const lent = this.cx.tables.typing.refType(type, false);
      this.exprs().coerce(init, type, lent, "");
      this.declare(name, lent, s.keyword === "let", false, { ...s });
    } else this.declare(name, type, s.keyword === "let", false, { ...s });
    return undefined;
  }

  // A whole value written through a narrowed `Mut` may be another member, so from here to the
  // end of each narrowing scope it is read as declared. A loop inside such a scope could come
  // back to reads already checked as narrowed.
  /** @throws {CompileError} */
  rewritten(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    const outside = this.outsideOf(lId);
    const l = { ...this.cx.localOf(lId) };
    if ((outside !== undefined) && outside !== "this" && this.state.outer !== undefined && this.outerChecker().narrowed(outside) !== undefined) {
      throw new CompileError("E0109", `can't give '${l.name}' another member inside a closure while a check outside it narrows it; assign its fields instead`, at.start, at.end);
    }
    const from = this.state.facts.findIndex((f) => f.has(bindingKey(l.localId)));
    if (from < 0) return;
    // Inside a larger expression, a condition could still prove the member it had.
    if (at.id !== this.state.whole) {
      throw new CompileError("E0109", `can't give '${l.name}' another member inside a larger expression while a check narrows it; assign it as a statement of its own`, at.start, at.end);
    }
    this.state.changed.push(l.localId);
    if (this.state.targets.some((t) => t.kind === "loop" && (t.facts! as i64) > from)) {
      throw new CompileError("E0109", `can't give '${l.name}' another member inside a loop here: a check outside the loop narrowed it; assign its fields instead, or check it inside the loop`, at.start, at.end);
    }
    for (let i = from as usize; i < this.state.facts.length; i++) {
      // Facts maps may be shared, so a change makes a new one.
      let copy: Facts = new Map();
      for (const [k, t] of this.state.facts[i]!) copy.set(k, t);
      copy.set(bindingKey(l.localId), l.type);
      this.state.facts[i] = copy;
    }
  }

  // What holds after branches for the bindings they write: each one's types at the ends of the
  // branches that reach their end, joined. A binding a branch leaves alone has there what the
  // branch's condition proved, or what held before.
  joined(this: Mut<this>, after: Facts | undefined, entry: Ref<Facts[]>, branches: Ref<[boolean, Facts, Facts][]>): Facts | undefined {
    const wrote = new Set(branches.flatMap(([, ends]) => [...ends.keys()]));
    if (wrote.size === 0) return after;
    let out: Facts = new Map();
    if (after !== undefined) for (const [l, t] of after) if (![...wrote].some((w) => covers(w, l))) out.set(l, t);
    for (const id of wrote) {
      if (isPath(id)) continue;
      const declared = this.cx.localOf(keyId(id)).type;
      const types = branches.filter(([leaves]) => !leaves).map(([, ends, proved]) => ends.get(id) ?? proved.get(id) ?? factIn(entry, id) ?? declared);
      if (types.length === 0) continue;
      const t = this.cx.tables.typing.unionType(types);
      if (t !== declared) out.set(id, t);
    }
    return out;
  }

  // A variable given a whole value holds one of its declared members the value can be.
  settles(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" }>>): Facts | undefined {
    const now = this.cx.tables.rewrites.rewritten(e.target);
    const target: Ref<Expr> = now !== undefined ? now : e.target;
    const id = target.kind === "ident" ? this.locals().get(target) : undefined;
    const given = this.types().get(e.value);
    if (id === undefined || given === undefined) return undefined;
    const lType = this.cx.localOf(id).type;
    const declared = this.cx.recOf(lType);
    if (declared?.kind !== "union" || this.cx.tables.typing.holdsRef(lType) || !this.narrowableId(id)) return undefined;
    const l = { localId: id, type: lType };
    const r = this.cx.recOf(given);
    const parts = r?.kind === "union" ? r.members : [given];
    const kept = declared.members.filter((m) => parts.some((p) => this.cx.tables.typing.fits(p, m)));
    if (parts.some((p) => !kept.some((m) => this.cx.tables.typing.fits(p, m)))) return undefined;
    const t = this.cx.tables.typing.unionType(kept);
    if (t === l.type) return undefined;
    let out: Facts = new Map();
    out.set(bindingKey(l.localId), t);
    return out;
  }

  // Facts proven before a statement that carry past it, less any it gave another member.
  current(proven: Facts, mark: usize): Facts {
    const gone = this.state.changed.slice(mark as i64);
    return gone.length === 0 ? proven : new Map([...proven].filter(([l]) => isPath(l) || !gone.includes(keyId(l))));
  }

  assumeFacts(this: Mut<this>, proven: Facts): void {
    this.state.facts.push(proven);
  }

  forgetFacts(this: Mut<this>): void {
    this.state.facts.pop();
  }

  // An arrow function: its own type, and its body checked here, where it is written.
  /** @throws {CompileError} */
  closure(this: Mut<this>, e: Ref<Arrow>, expected: FunctionType | undefined, unsafeGiven: boolean | undefined, owningGiven: boolean | undefined): ClosureType {
    const unsafe = unsafeGiven === true;
    // An async arrow's future usually outlives the call making it, so it owns its captures.
    const owning = owningGiven === true || e.async;
    // The closure's body is its own copy, as the arena owns it beside the arrow.
    let value: Expr | undefined = undefined;
    const bodyNodeId = nextId(this.cx.tables.ids);
    let stmts: Stmt[] = [];
    if (!Array.isArray(e.body)) {
      const v = cloneExpr(e.body as Expr);
      stmts.push({ id: nextId(this.cx.tables.ids), kind: "return", value: cloneExpr(v), start: v.start, end: v.end });
      value = v;
    } else {
      for (const s of e.body as Stmt[]) stmts.push(cloneStmt(s));
      // Defaults lowered an expression body into statements ending in its return.
      const last = stmts.at(-1);
      if (last !== undefined && last.kind === "return" && last.value !== undefined && this.cx.tables.arrowValues.has(last.value)) value = cloneExpr(last.value);
    }
    let params: Param[] = [];
    for (const p of e.params) params.push(cloneParam(p));
    const parent = this.instance().id;
    const self = this.cx.tables.nestedFunctions.get(e);
    const made: true | undefined = this.cx.tables.madeArrows.has(e) ? true : undefined;
    const givesRefs: true | undefined = this.cx.tables.elementArrows.has(e) ? true : undefined;
    const name = this.f().name;
    const bodyId = this.cx.tables.arenas.addBody({
      id: bodyNodeId, name, params, returnType: e.returnType === undefined ? undefined : cloneTypeNode(e.returnType), throws: e.throws === undefined ? undefined : cloneTypeNode(e.throws), start: e.start, end: e.end, async: e.async ? true : undefined, closure: { value, parent, expected, move: e.move || owning, unsafe, self, made, givesRefs },
      body: stmts,
    }).bodyId;
    let siblings: usize = 0;
    for (const c of this.cx.closures) if (bodyOf(this.cx.tables.arenas, this.cx.tables.arenas.instanceOf(c)).closure!.parent === parent) siblings++;
    const symbol = `${this.instance().symbol}.closure${siblings}`;
    const bindings = new Map<string, Type>([...this.instance().bindings]);
    const concrete = this.instance().concrete;
    const depth = this.instance().depth;
    let added = this.cx.tables.arenas.addInstance({ body: bodyId, symbol, bindings, concrete, depth, returns: "void", ...emptyTables(this.cx.tables.session.plain === true) });
    added.captures = new Map<LocalId, LocalId | "this">();
    added.captureUses = new Map<LocalId, Expr>();
    added.changed = new Set<LocalId>();
    added.moved = new Set<LocalId>();
    // Read where it is used, as the checker changes the arena it is kept in.
    const innerId = added.id;
    this.cx.closures.push(innerId);
    let host = this.cx.tables.arenas.instanceMut(parent);
    if (host.inner !== undefined) host.inner!.push(innerId);
    else host.inner = [innerId];
    const outerSight = this.cx.resolver().enterSight(this.state.sight);
    try {
      this.cx.checkInstance(innerId, this.state, this.st, this.exprsState);
    } finally {
      this.cx.resolverState.sight = outerSight;
    }
    const sup = [...this.cx.tables.arenas.instanceOf(innerId).types.keys()].find((u) => u.kind === "super");
    if (sup !== undefined) throw unsupported("'super' in closures", sup);
    // Copies of the locals, which are only read here.
    const captured = [...this.cx.tables.arenas.instanceOf(innerId).captures!].map(([alias, from]): [Local, Local | "this"] => [{ ...this.cx.localOf(alias) }, from === "this" ? from : { ...this.cx.localOf(from) }]);
    const moved = [...this.cx.tables.arenas.instanceOf(innerId).moved!].map((id): Local => ({ ...this.cx.localOf(id) }));
    // A closure owning what it captures holds a nested function it uses as made here, so it
    // borrows what that function uses, as this body has it.
    if (e.async || bodyOf(this.cx.tables.arenas, this.cx.tables.arenas.instanceOf(innerId)).closure!.move) {
      for (const [, from] of captured) {
        if (from === "this" || !this.nestedLocal(from.localId)) continue;
        const of = this.cx.closureBodies.get(this.cx.tables.typing.lower(from.type) as ClosureType)!;
        const nestedCaptures = [...this.cx.tables.arenas.instanceOf(of).captures!];
        const nestedChanged = this.cx.tables.arenas.instanceOf(of).changed;
        const changedAliases: LocalId[] = nestedChanged !== undefined ? [...nestedChanged] : [];
        let env: LocalId[] = [];
        for (const [alias, x] of nestedCaptures) {
          const at = cloneExpr(e);
          const mine = this.reach(x as LocalId, at);
          if (changedAliases.includes(alias)) this.exprs().changesLocal(mine, "", "change", at, false);
          env.push(mine);
        }
        const plain = this.cx.tables.session.plain === true;
        let held = this.instance();
        const before = held.made !== undefined ? held.made.get(e) : undefined;
        let made: { of: InstanceId; env: LocalId[] }[] = before !== undefined ? before : [];
        made.push({ of, env });
        if (held.made === undefined) held.made = new NodeMap<Expr, { of: InstanceId; env: LocalId[] }[]>();
        if (held.made !== undefined && plain) held.made.setId(e.id, made);
        else if (held.made !== undefined) held.made.set(cloneExpr(e), made);
      }
    }
    // A nested function runs whenever it is called, so it can't take over what it uses.
    const nested = this.cx.tables.nestedFunctions.get(e);
    // A `using` binding stays in its scope, which a closure holding it may outlive.
    const kept = captured.find(([alias, from]) => from !== "this" && from.using === true && (e.move || owning || moved.some((m) => m.localId === alias.localId)));
    if (kept !== undefined) {
      const at = this.captureSpan(innerId, kept[0].localId, e);
      const who = nested !== undefined ? `the nested function '${nested}'` : "this closure";
      const held = this.cx.tables.typing.show(kept[0].type);
      throw new CompileError("E0215", `'${kept[0].name}' can't be held by ${who}: it is declared with 'using', so its value belongs to its scope, which disposes it; call a closure that borrows it where it is made, or lend '${kept[0].name}' to a function as a 'Ref<${held}>' or a 'Mut<${held}>'`, at.start, at.end);
    }
    // An async closure's future starts with its own copy of what the closure holds, and a value
    // that only moves has no copy to give it.
    const copiedIn = e.async ? captured.find(([alias, from]) => from !== "this" && this.cx.tables.typing.holdsMoveOnly(alias.type)) : undefined;
    if (copiedIn !== undefined) {
      const what = this.cx.tables.typing.holdsPart(copiedIn[0].type, (u) => this.cx.tables.typing.disposable(u)) ? "a value with a '[Symbol.dispose]' method" : "a Rust value";
      throw unsupported(`async closures holding ${what}, as this one holds '${copiedIn[0].name}',`, this.captureSpan(innerId, copiedIn[0].localId, e));
    }
    if (nested !== undefined) {
      const self = captured.find(([, from]) => from === "this");
      if (self !== undefined) throw new CompileError("E0708", `'this' inside the nested function '${nested}' isn't the enclosing method's; pass what it needs as a parameter`, this.captureSpan(innerId, self[0].localId, e).start, this.captureSpan(innerId, self[0].localId, e).end);
      // An async one takes its own copy of what it uses when it is made, which a later change
      // to a `let` wouldn't reach, as it would in JavaScript.
      const changing = e.async ? captured.find(([, from]) => from !== "this" && from.mutable && !from.param) : undefined;
      if (changing !== undefined) throw new CompileError("E0210", `the async nested function '${nested}' takes its own copy of '${changing[0].name}' when it is made, so a later change to it wouldn't reach the function; pass '${changing[0].name}' as a parameter, or make it a 'const'`, this.captureSpan(innerId, changing[0].localId, e).start, this.captureSpan(innerId, changing[0].localId, e).end);
      if (e.async) for (const [alias, from] of captured) if (from !== "this" && from.param && from.mutable) this.state.copiedParams.push({ local: { ...from }, nested, at: this.captureSpan(innerId, alias.localId, e) });
      if (moved.length > 0) {
        const first: Ref<Local> = moved[0]!;
        throw new CompileError("E0202", `the nested function '${nested}' moves '${first.name}' out of the variables it uses, which a second call couldn't do again; take it as a parameter instead`, this.captureSpan(innerId, first.localId, e).start, this.captureSpan(innerId, first.localId, e).end);
      }
    }
    // A shared value's `update` callback lends its parameter only through its fields.
    if (this.f().closure?.expected !== undefined && this.cx.tables.typing.sharedCallbacks.has(this.f().closure!.expected!)) {
      for (const [alias, from] of captured) {
        const ref = from === "this" ? undefined : this.cx.recOf(from.type);
        const held = from === "this" ? undefined : ref?.kind === "ref" ? ref.to : from.type;
        if (from !== "this" && from.param && held !== undefined && this.cx.tables.typing.interiorMutable(held)) {
          const at = this.captureSpan(innerId, alias.localId, e);
          const message = this.cx.tables.typing.rcCallbacks.has(this.f().closure!.expected!)
            ? `a closure inside an Rc's 'update' can't capture '${alias.name}': its interior-mutable parts are borrowed where they live, outside 'update'`
            : `a closure inside a shared value's 'update' can't capture '${alias.name}': other tasks borrow its interior-mutable parts without the lock`;
          throw new CompileError("E0304", message, at.start, at.end);
        }
      }
    }
    // A closure holds what it moves, or everything under `move`, and borrows the rest; `this`
    // is a reference either way.
    // In an instance, what a type parameter stands for is laid out.
    let fields: Field[] = [];
    for (const [alias, from] of captured) {
      const changes = this.cx.tables.arenas.instanceOf(innerId).changed!.has(alias.localId);
      const takes = this.cx.tables.arenas.instanceOf(innerId).moved!.has(alias.localId);
      const held = from === "this" ? this.cx.tables.typing.refType(this.st.self!.type, changes) : e.move || owning || takes ? from.type : this.cx.tables.typing.refType(from.type, changes);
      fields.push({ name: alias.name, type: this.laidOut(concrete, held) });
    }
    // Calling an async arrow gives its future, whose frame holds a copy of what it captured.
    // An async arrow's call only makes its future, which carries what it throws.
    const futureOf = this.cx.tables.arenas.instanceOf(innerId).future;
    const thrown = this.cx.tables.arenas.instanceOf(innerId).throws;
    const brandedReturns = this.cx.tables.arenas.instanceOf(innerId).branded?.returns;
    const throws = futureOf !== undefined ? undefined : thrown !== undefined ? this.laidOut(concrete, thrown) : undefined;
    let names: string[] = [];
    let paramTypes: Type[] = [];
    for (const p of e.params) {
      names.push(writtenName(this.cx.tables, p));
      const id = this.cx.tables.arenas.instanceOf(innerId).locals.get(p)!;
      const brandedParams = this.cx.tables.arenas.instanceOf(innerId).branded?.params;
      const branded = brandedParams !== undefined ? brandedParams.get(id) : undefined;
      paramTypes.push(branded !== undefined ? branded : this.cx.localOf(id).type);
    }
    const returns: Type = futureOf !== undefined ? futureOf : brandedReturns !== undefined ? brandedReturns : this.cx.tables.arenas.instanceOf(innerId).returns;
    const movedName = moved.length > 0 ? moved[0]!.name : undefined;
    const closureType = this.cx.tables.typing.closureType(names, paramTypes, returns, fields, movedName, this.cx.tables.arenas.instanceOf(innerId).concrete, throws);
    const type = madeBy(this.cx.tables.typing, closureType, this.cx.tables.arenas.instanceOf(innerId).symbol);
    // One throwing what the function type it is given as doesn't take can't be given as it.
    const given = expected !== undefined ? this.cx.tables.typing.rec(expected) : undefined;
    const givenThrows = given !== undefined ? given.throws : undefined;
    const givenReturns = given !== undefined ? given.returns : undefined;
    if (expected !== undefined && givenReturns !== undefined && throws !== undefined && e.throws !== undefined && !this.cx.tables.typing.openThrows.has(expected) && !(givenThrows !== undefined && this.cx.tables.typing.fits(throws, givenThrows))) {
      const takes = givenThrows !== undefined ? `which throws '${this.cx.tables.typing.show(givenThrows)}'` : "which throws nothing";
      throw new CompileError("E0602", `this closure throws '${this.cx.tables.typing.show(throws)}', but it is given as '${this.cx.tables.typing.show(expected)}', ${takes}; catch it inside the closure with try/catch`, e.throws.start, e.throws.end);
    }
    // An async one's future throws, which a function type giving a Promise can't say yet.
    const failing = futureOf !== undefined ? this.cx.tables.typing.rec(futureOf).throws : undefined;
    if (expected !== undefined && givenReturns !== undefined && failing !== undefined && !this.cx.tables.typing.openThrows.has(expected) && this.cx.tables.typing.promiseElement(givenReturns) !== undefined) {
      const raised = this.cx.tables.arenas.instanceOf(innerId).raisedAt;
      const at = e.throws !== undefined ? { start: e.throws.start, end: e.throws.end } : raised !== undefined ? { start: raised.start, end: raised.end } : { start: e.start, end: e.end };
      throw new CompileError("E0602", `this async closure throws '${this.cx.tables.typing.show(failing)}', but it is given as '${this.cx.tables.typing.show(expected)}', whose Promise throws nothing; catch it inside the closure with try/catch`, at.start, at.end);
    }
    // Each call's future works on its own copy of the captures, so a change would be lost.
    const changed = e.async && this.cx.tables.arenas.instanceOf(innerId).changed!.size > 0 ? { ...this.cx.localOf([...this.cx.tables.arenas.instanceOf(innerId).changed!][0]!) } : undefined;
    if (changed !== undefined) {
      const at = this.captureSpan(innerId, changed.localId, e);
      if (this.cx.tables.timerWrappers.has(e)) throw new CompileError("E0210", `a timer's function owns what it captures, so changing '${changed.name}' would change only its own copy; keep that state in an 'Atomic' or a 'Lock'`, at.start, at.end);
      throw new CompileError("E0210", `this async arrow changes '${changed.name}', which it captured, but each call's future works on its own copy, so the change would be lost; keep that state in an 'Atomic' or a 'Lock'`, at.start, at.end);
    }
    // Its future holds the captures as it holds parameters, for what crosses threads.
    const innerFuture = this.cx.tables.arenas.instanceOf(innerId).future;
    if (innerFuture !== undefined) {
      let r = { ...this.cx.tables.typing.rec(innerFuture) };
      r.frame[1] = { name: "env", type };
      r.params.unshift({ name: "env", type });
      this.cx.tables.typing.setRec(innerFuture, r);
    }
    this.cx.tables.arenas.instanceMut(innerId).closure = type;
    this.calls().set(e, innerId);
    this.cx.closureBodies.set(type, innerId);
    return type;
  }

  // A parameter's type is written, or else the one the function type the closure meets gives.
  /** @throws {CompileError} */
  // A closure's parameter types, each from what it writes or the function type it is given to.
  /** @throws {CompileError} */
  closureParams(this: Mut<this>): Type[] {
    const expected = this.f().closure!.expected;
    const count = this.f().params.length;
    let types: Type[] = [];
    for (let i: usize = 0; i < count; i++) {
      const p = cloneParam(this.f().params[i]!);
      types.push(this.closureParam(p, i, expected));
    }
    return types;
  }

  /** @throws {CompileError} */
  closureParam(this: Mut<this>, p: Ref<Param>, i: usize, expected: FunctionType | undefined): Type {
    const takes = expected !== undefined ? this.cx.tables.typing.rec(expected).params : undefined;
    const given = takes !== undefined && i < takes.length ? takes[i] : undefined;
    if (expected !== undefined && takes !== undefined && given === undefined && p.type === undefined) {
      const n = takes.length;
      throw new CompileError("E0506", `'${this.cx.tables.typing.show(expected)}' passes ${n} argument${n === 1 ? "" : "s"}, so this closure can't take '${paramName(p)}'`, p.start, p.end);
    }
    if (p.comptime) throw unsupported("comptime parameters on closures", p);
    if (p.rest) throw unsupported("rest parameters on arrow functions", p);
    const plain = !p.rest && !p.optional && p.default === undefined && p.modifiers.length === 0 && p.decorators.length === 0 && paramName(p) !== "this";
    // A declared function's parameter, named as a value, is typed where the function is declared.
    // A closure is one compiled function, so a function it takes is a stored callable.
    const written = this.cx.tables.presetParams.get(p) ?? (p.type === undefined && given !== undefined && plain ? given : this.cx.resolver().paramType(p));
    const w = this.cx.recOf(written);
    const type = w?.kind === "function" && w.generic === undefined ? this.cx.tables.typing.stored(written) : written;
    const to = this.cx.isRef(type) ? this.cx.tables.typing.rec(type).to : type;
    if (this.cx.kindOf(to) === "interface") throw unsupported("closure parameters of interface types", p);
    return type;
  }

  /** @throws {CompileError} */
  statement(this: Mut<this>, written: Ref<Stmt>): Facts | undefined {
    const peeked = this.cx.tables.rewrites.getStmt(written.id);
    const s: Ref<Stmt> = peeked !== undefined ? peeked : written;
    // An `if` skips `statementOf`, whose frame is large, so a long `else if` chain, which recurses
    // here per branch, uses little stack.
    if (s.kind === "if") return this.ifStatement(s);
    if (s.kind !== "while" && s.kind !== "doWhile" && s.kind !== "for" && s.kind !== "forOf") return this.statementOf(s);
    // A loop's condition and update are inside it, run again each time round.
    this.forgetLoop(s);
    this.state.loops.push({ facts: this.state.facts.length, reads: this.state.narrowReads.length });
    try {
      return this.statementOf(s);
    } finally {
      this.state.loops.pop();
    }
  }

  /** @throws {CompileError} */
  private ifStatement(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "if" }>>): Facts | undefined {
    // A `matches` test's names live in a scope around the consequent alone.
    const binds = s.cond.kind === "matchesPattern" && bindings(s.cond.pattern).length > 0;
    if (binds) {
      this.exprsState.bindingTest = s.cond.id;
      this.pushScope(new Map<string, LocalId>());
    }
    this.exprs().condition(s.cond);
    const proven = this.proves(s.cond);
    const entry = [...this.state.facts];
    const thenEnds = this.scopedAssuming(proven.yes, s.id, "then", s.then);
    if (binds) this.popScope();
    const elseEnds = s.else !== undefined ? this.scopedAssuming(proven.no, s.id, "else", s.else!) : new Map<string, Type>();
    // A branch that never reaches its end leaves the other's facts for what follows.
    const [thenLeaves, elseLeaves] = [this.leaves(s.then), s.else !== undefined ? this.leaves(s.else) : false];
    const after = thenLeaves && !elseLeaves ? new Map<string, Type>([...proven.no]) : elseLeaves && !thenLeaves ? new Map<string, Type>([...proven.yes]) : undefined;
    return this.joined(after, entry, [[thenLeaves, thenEnds, proven.yes], [elseLeaves, elseEnds, proven.no]]);
  }

  // `x ??= y` as a statement is `if (x === null) x = y;`, so `y` runs only when `x` is empty and
  // `x` is left in place otherwise. The place is written twice, so finding it must do nothing.
  /** @throws {CompileError} */
  nullishAssign(this: Mut<this>, s: Ref<Stmt>, e: Ref<Extract<Expr, { kind: "assign" }>>): Stmt {
    if (!quietPlace(e.target)) throw new CompileError("E0801", "'??=' can only assign to a variable, or a field or element reached through variables, for now; read the rest into a 'const' first", e.target.start, e.target.end);
    const { start, end } = e;
    const read = renumberExpr(cloneExpr(e.target), () => nextId(this.cx.tables.ids));
    const cond: Expr = { id: nextId(this.cx.tables.ids), kind: "binary", op: "===", left: read, right: { id: nextId(this.cx.tables.ids), kind: "null", start, end }, start, end };
    const write: Stmt = { id: nextId(this.cx.tables.ids), kind: "expr", expr: { id: nextId(this.cx.tables.ids), kind: "assign", op: "=", target: cloneExpr(e.target), value: cloneExpr(e.value), start, end }, start, end };
    return this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "if", cond, then: [write], else: undefined, start: s.start, end: s.end });
  }

  /** @throws {CompileError} */
  statementOf(this: Mut<this>, s: Ref<Stmt>): Facts | undefined {
    const declaration = unsupportedDeclaration(s);
    if ((declaration !== undefined)) throw declaration;
    switch (s.kind) {
      case "expr":
        if (s.expr.kind === "assign" && s.expr.op === "??=") {
          const lowered = this.nullishAssign(s, s.expr);
          return this.statement(lowered);
        }
        this.state.whole = s.expr.id;
        // `yield* g` gives each value `g` gives, as `for (const % of g) yield %;` does.
        if (s.expr.kind === "yield" && s.expr.delegate && this.state.generatorType !== undefined && s.expr.value !== undefined) {
          const { start, end } = s.expr;
          const value = cloneExpr(s.expr.value);
          const topicId = nextId(this.cx.tables.ids);
          const eachId = nextId(this.cx.tables.ids);
          const declaratorId = nextId(this.cx.tables.ids);
          const each: Stmt = { id: eachId, kind: "let", keyword: "const", declarations: [{ id: declaratorId, target: { id: topicId, kind: "ident", name: "%", start, end }, type: undefined, init: undefined, start, end }], start, end };
          const bodyId = nextId(this.cx.tables.ids);
          const yieldId = nextId(this.cx.tables.ids);
          const readId = nextId(this.cx.tables.ids);
          const body: Stmt[] = [{ id: bodyId, kind: "expr", expr: { id: yieldId, kind: "yield", value: { id: readId, kind: "ident", name: "%", start, end }, delegate: false, start, end }, start, end }];
          const loop = this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "forOf", await: false, left: each, right: value, body, start: s.start, end: s.end });
          return this.statement(loop);
        }
        if (s.expr.kind === "yield") {
          this.yielding(s.expr);
          return undefined;
        }
        if (s.expr.kind === "unary" && s.expr.op === "await") this.awaiting(s.expr);
        if (s.expr.kind === "assign" && s.expr.value.kind === "yield") {
          // The target is found after the generator resumes, so it must be one that can be.
          let root: Ref<Expr> = s.expr.target;
          while (root.kind === "member") root = objectOf(root);
          if (s.expr.op !== "=" || (root.kind !== "ident" && root.kind !== "this")) {
            throw new CompileError("E0801", "'yield' can only be assigned with '=' to a variable or a field for now; yield into a 'const' first, then use it", s.expr.start, s.expr.end);
          }
          this.st.yieldable.add(cloneExpr(s.expr.value));
        }
        // An await awaited first, as its own statement, is read here as the constant it went into.
        if (s.expr.kind === "assign" && s.expr.value.kind === "unary" && s.expr.value.op === "await" && this.cx.tables.rewrites.rewritten(s.expr.value) === undefined) {
          // The target is found after the await resumes, so it must be one that can be.
          let root: Ref<Expr> = s.expr.target;
          while (root.kind === "member") root = objectOf(root);
          if (s.expr.op !== "=" || (root.kind !== "ident" && root.kind !== "this")) {
            throw new CompileError("E0801", "'await' can only be assigned with '=' to a variable or a field for now; await into a 'const' first, then use it", s.expr.start, s.expr.end);
          }
          this.awaiting(s.expr.value);
        }
        this.exprs().effect(s.expr);
        if (this.types().get(s.expr) === "never") this.cx.exhaustive.add(standIn(s));
        // A promise runs only when awaited, so one made and dropped would silently do nothing.
        const pausing = s.expr.kind === "call" && s.expr.callee.kind === "ident" && ["yieldNow", "sleep"].includes(s.expr.callee.name) && !this.cx.byName.has(s.expr.callee.name);
        const callee = this.calls().get(s.expr);
        const made = pausing ? YIELD_NOW : this.types().get(s.expr) ?? this.cx.tables.arenas.instanceOf(callee)?.returns;
        const r = this.cx.recOf(made);
        const boxed = r?.kind === "dyn" && this.cx.tables.typing.promiseElement(r.of) !== undefined;
        if (s.expr.kind !== "assign" && s.expr.kind !== "destructure" && (r?.kind === "future" || boxed)) {
          // The prelude's call of a promise's executor: the executor written gives a Promise.
          const callee = s.start >= STD_BASE && s.expr.kind === "call" ? this.types().get(s.expr.callee) : undefined;
          const executor = callee === undefined ? undefined : this.cx.tables.typing.lower(callee);
          const closure = this.cx.recOf(executor);
          if (closure?.kind === "closure") {
            const written = bodyOf(this.cx.tables.arenas, this.cx.tables.arenas.instanceOf(this.cx.closureBodies.get(executor as ClosureType)!));
            throw new CompileError("E0305", "an executor runs at once and what it gives is dropped, so the Promise it gives would never run; keep 'resolve' and await that call beside this Promise, as in 'Promise.all([promise, later(resolve)])'", written.start, written.end);
          }
          // `spawn` runs only an async function's call, and only inside an async function.
          const spawnable = this.f().async === true && !pausing && !boxed && r?.kind === "future" && !this.cx.tables.typing.leafOf.has(made as FutureType);
          throw new CompileError("E0302", `this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await'${spawnable ? ", or wrap the call in 'spawn(...)' for fire-and-forget" : ""}`, s.expr.start, s.expr.end);
        }
        // Past an assertion its condition holds, as TypeScript's `asserts cond` says.
        if (s.expr.kind === "call" && this.cx.tables.asserts.has(s.expr)) return this.proves(s.expr.args[0]!).yes;
        const now = this.cx.tables.rewrites.rewritten(s.expr);
        const assigned: Ref<Expr> = now !== undefined ? now : s.expr;
        return assigned.kind === "assign" && assigned.op === "=" ? this.settles(assigned) : undefined;
      case "let": {
        if (s.keyword === "var") throw new CompileError("E0802", "'var' is not supported; use 'let' or 'const'", s.start, s.start + 3);
        const first: Ref<Declarator> = s.declarations[0]!;
        const peeked = this.cx.tables.rewrites.rewrittenDeclarator(first);
        const d: Ref<Declarator> = peeked !== undefined ? peeked : first;
        if (isUsing(s.keyword)) this.usingDeclared(s, d);
        if (d.init?.kind === "arrow" && d.target.kind === "ident" && s.keyword === "const" && d.init.typeParams.some((p) => !isLifetime(p))) {
          const fn = arrowFunction(this.cx.tables.ids, d.target.name, { ...d.init }, d);
          return this.lift(s, d.target.name, fn, false);
        }
        if (d.target.kind === "array" || d.target.kind === "object") return this.destructured(s, d, d.target);
        if (this.cx.tables.loopParts.has(d)) return this.loopPart(s, d);
        if (d.target.kind !== "ident") throw unsupported("destructuring patterns", d.target);
        if ((d.init === undefined) && s.keyword === "const") throw new CompileError("E0406", "a 'const' needs its value where it is declared, as TypeScript requires; use 'let' to assign it later", d.start, d.end);
        if ((d.init === undefined)) return this.unassigned(s, d, d.target.name);
        if (d.init.kind === "unary" && d.init.op === "await") this.awaiting(d.init);
        if (d.init.kind === "yield") this.st.yieldable.add(cloneExpr(d.init));
        // A function type there makes the variable a stored callable.
        const declared = this.declaredType(s, d);
        // A generic function type describes the value, which keeps its own type, as an
        // interface's does.
        const named = this.cx.recOf(declared);
        const family = named?.kind === "function" && (named.generic !== undefined) ? declared : undefined;
        const annotated = (family !== undefined) ? undefined : declared;
        if ((annotated !== undefined)) this.exprs().expect(d.init, annotated);
        const type = this.exprs().value(d.init);
        if (s.keyword === "let") this.exprs().readOnlySubarray(d.init);
        if (annotated !== undefined) this.exprs().coerceAs(d.init, type, annotated, "type ", " is not assignable to type ", "");
        const closure = this.cx.recOf(type);
        if (family !== undefined && !(closure?.kind === "closure" && closure.generic !== undefined)) throw new CompileError("E0101", `type '${this.cx.tables.typing.show(type)}' is not assignable to type '${this.cx.tables.typing.show(family)}': it takes a generic function, one that works for every type`, d.init.start, d.init.end);
        // An interface describes the value, which keeps its own concrete type.
        // A `let` may later hold another member of an enum, so it holds the enum.
        const widened = s.keyword === "let" && annotated === undefined ? this.cx.tables.typing.widenLet(type) : type;
        if (widened !== type) this.exprs().coerce(d.init, type, widened, "");
        const array = this.cx.recOf(widened);
        if (annotated === undefined && array?.kind === "array" && array.element === "never") {
          throw new CompileError("E0104", `an empty array needs a type to say what it will hold, like 'let ${d.target.name}: string[] = []'`, d.init.start, d.init.end);
        }
        // So does a regex given as a 'RegExp', which keeps its pattern's captures.
        const describes = annotated !== undefined && (this.cx.isInterface(annotated) || (annotated === ANY_REGEX && s.keyword === "const"));
        // A `using` binding is lent as a `Mut` and changed through its methods, as a `let` is.
        this.declare(d.target.name, annotated !== undefined && !describes ? annotated : widened, s.keyword === "let" || isUsing(s.keyword), false, { ...s }, s.keyword === "const" && s.declarations.length === 1 ? s.start : undefined);
        if (isUsing(s.keyword)) this.usingBound(s, d.target.name, d.init);
        const candidate = this.locals().get(s);
        if (s.keyword === "let" && annotated === undefined && type === "i64" && this.exprs().literalOnly(d.init, false)) this.cx.candidates.set(candidate!, cloneStmt(s));
        const number = s.keyword === "const" ? numberKey(d.init) : undefined;
        const numbered = this.locals().get(s);
        if (number !== undefined) this.cx.tables.numberKeys.set(numbered!, number);
        // A nested function's declaration, met as this `const` again when a body is checked anew.
        const declaredHere = this.locals().get(s);
        if (this.cx.tables.nestedFunctions.has(d.init)) this.cx.tables.nestedBindings.add(declaredHere!);
        return undefined;
      }
      case "if":
        return this.ifStatement(s);
      case "while":
        this.exprs().condition(s.cond);
        this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        const holds = this.proves(s.cond).yes;
        this.scopedAssuming(holds, s.id, "body", s.body);
        this.leaveTarget();
        return undefined;
      // A nested function is a closure under its name, lending what it uses per call.
      case "function": {
        if (s.body === undefined) throw unsupported("nested functions without a body", s);
        // An overloaded nested function is made apart from the body around it, as a generic one
        // is, so its calls choose among its signatures' functions as a top-level one's do.
        if (s.overloadNames !== undefined) return this.lift(s, s.name, { ...s, body: s.body.slice() }, true);
        if (s.signature === true) return this.liftSignature(s, { ...s, body: s.body.slice() });
        if (s.typeParams.some((p) => !isLifetime(p)) && !s.generator && !s.macro) return this.lift(s, s.name, { ...s, body: s.body.slice() }, false);
        if (s.typeParams.length > 0) throw unsupported("generic nested functions", s);
        if (s.generator) throw unsupported("nested generator functions", s);
        if (s.macro) throw unsupported("nested macros", s);
        const at = { start: s.start, end: s.end };
        // The arrow takes copies of the function's parts, as the statement is replaced.
        let params: Param[] = [];
        for (const p of s.params) params.push(cloneParam(p));
        let body: Stmt[] = [];
        for (const b of s.body) body.push(cloneStmt(b));
        const arrowId = nextId(this.cx.tables.ids);
        let lowered: Extract<Expr, { kind: "arrow" }> = { id: arrowId, kind: "arrow", move: false, async: s.async, typeParams: [], params, returnType: s.returnType === undefined ? undefined : cloneTypeNode(s.returnType), body, ...at };
        if (s.throws !== undefined) lowered.throws = cloneTypeNode(s.throws);
        const arrow: Expr = lowered;
        this.cx.tables.nestedFunctions.set(cloneExpr(arrow), s.name);
        // The body is the arrow's now; the statement holds nothing else, or walks over it would find
        // the body twice, as an async function's frame did, taking the function's loops and awaits
        // for its own.
        const declaratorId = nextId(this.cx.tables.ids);
        const targetId = nextId(this.cx.tables.ids);
        const replaced = this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "let", keyword: "const", declarations: [{ id: declaratorId, target: { id: targetId, kind: "ident", name: s.name, start: s.start, end: s.end }, type: undefined, init: arrow, ...at }], ...at });
        return this.statement(replaced);
      }
      // Checked as the code it is; it runs while compiling, where its locals are its own.
      case "comptime":
        this.state.comptimeDepth++;
        this.state.floors.push(this.state.targets.length);
        this.scoped(s.id, "body", s.body);
        this.state.floors.pop();
        this.state.comptimeDepth--;
        return undefined;
      case "block":
        this.scoped(s.id, "body", s.body);
        return undefined;
      case "unsafe":
        this.exprsState.unsafeDepth++;
        try {
          this.scoped(s.id, "body", s.body);
        } finally {
          this.exprsState.unsafeDepth--;
        }
        return undefined;
      case "debugger":
        throw unsupported("'debugger' statements", s);
      case "empty": {
        // A generic function lifted from here in an earlier check of this body.
        const lifted = this.cx.tables.liftedFunctions.get(s);
        if (lifted !== undefined) {
          this.declare(lifted.name, "void", false, false, { ...s });
          const declared = this.locals().get(s)!;
          this.cx.tables.arenas.localMut(declared).generic = this.cx.byName.get(lifted.symbol)!;
        }
        return undefined;
      }
      case "for":
        if (s.init !== undefined && s.init.kind === "let" && isUsing(s.init.keyword)) throw usingInHead(s.init);
        // A name declared in the head is scoped to the loop.
        this.pushScope(new Map<string, LocalId>());
        if (s.init !== undefined) this.statement(s.init);
        if (s.test !== undefined) this.exprs().condition(s.test);
        if (s.update !== undefined && s.update.kind === "sequence") for (const part of s.update.exprs) this.exprs().effect(part);
        else if (s.update !== undefined) this.exprs().effect(s.update);
        this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        this.scoped(s.id, "body", s.body);
        this.leaveTarget();
        this.popScope();
        return undefined;
      // `for (const k in o)` loops over what `Object.keys(o)` gives, each key a string.
      case "forIn": {
        if (s.await) throw new CompileError("E0004", "'for await' loops over values with 'of', not 'in'", s.start, s.end);
        const left: Ref<Stmt | Pattern> = s.left;
        if (left.kind !== "let" || left.keyword === "var") throw unsupported("'for...in' loops over a variable declared outside them", left);
        const d: Ref<Declarator> = left.declarations[0]!;
        if (left.declarations.length > 1 || d.target.kind !== "ident") throw new CompileError("E0004", "a 'for...in' variable can't be a destructuring pattern; it holds each key, a string", d.target.start, d.target.end);
        if (d.type !== undefined) throw new CompileError("E0004", "a 'for...in' variable can't have a type annotation; it holds each key, a string", d.type.start, d.type.end);
        const at = { start: s.right.start, end: s.right.end };
        const keys: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: { id: nextId(this.cx.tables.ids), kind: "ident", name: "Object", ...at }, name: "keys", optional: false, ...at };
        const right: Expr = { id: nextId(this.cx.tables.ids), kind: "call", callee: keys, args: [cloneExpr(s.right)], typeArgs: [], optional: false, ...at };
        const lowered = this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "forOf", await: false, left: cloneStmt(left), right, body: s.body.slice(), start: s.start, end: s.end });
        return this.statement(lowered);
      }
      // `for (const x of arr)` borrows each element, shared, or copies a Copy one.
      case "forOf": {
        if (s.await) {
          if (this.f().async !== true || this.cx.tables.timerMains.hasId(this.f().id)) throw new CompileError("E0301", "'for await' can only be used inside an 'async' function", s.start, s.end);
          if (this.state.targets.some((t) => t.kind === "arm")) throw unsupported("'for await' loops inside match arms", s);
          if (this.state.finalizing > 0) throw unsupported("'for await' loops in a 'try' with a 'finally'", s);
        }
        const left: Ref<Stmt | Pattern> = s.left;
        if (left.kind === "let" && isUsing(left.keyword)) throw usingInHead(left);
        if (left.kind !== "let" || left.keyword === "var") throw unsupported("'for...of' loops over a variable declared outside them", left);
        const d: Ref<Declarator> = left.declarations[0]!;
        if (left.declarations.length === 1 && (d.target.kind === "array" || d.target.kind === "object")) {
          const lowered = this.loopPattern(s, d, d.target);
          return this.statement(lowered);
        }
        if (left.declarations.length > 1 || d.target.kind !== "ident") throw unsupported("destructuring patterns", d.target);
        if (d.type !== undefined) throw new CompileError("E0004", "a 'for...of' variable can't have a type annotation; its type comes from what it loops over", d.type.start, d.type.end);
        const through = this.exprs().value(s.right);
        const referred = this.cx.isRef(through) ? this.cx.tables.typing.rec(through).to : through;
        // An `Iterable<T>` parameter is looped over as what it stands for in an instance; at its
        // definition, it gives its `T`s.
        // Each pass would hold a second copy of a mutable reference the array keeps.
        const looped = typeof referred === "string" ? undefined : this.cx.tables.typing.rec(referred);
        if (looped !== undefined && (looped.kind === "array" || looped.kind === "fixed") && this.cx.tables.typing.holdsMut(looped.element)) throw unsupported("'for...of' loops over arrays of mutable references", s.right);
        if (s.mutable === true) {
          if (looped?.kind !== "array" || s.await) throw new CompileError("E0119", `'for...of mut' lends the elements of an array, not of '${this.cx.tables.typing.show(referred)}'`, s.right.start, s.right.end);
          this.exprs().lendsElements(s.right);
        }
        const element = this.cx.tables.typing.iterableElement(referred);
        const object = element === undefined ? referred : this.cx.tables.typing.lower(referred);
        const call = element === undefined ? undefined : this.exprs().iteratorCall(s.right, object);
        if (call !== undefined) {
          this.recordIterator(s, cloneExpr(call));
          const made = this.exprs().value(call);
          const error = this.cx.tables.typing.generatorThrows(made);
          if (error !== undefined) this.raise(call, error, "this generator");
        }
        if (element !== undefined && (object === referred || call !== undefined)) {
          this.pushScope(new Map<string, LocalId>());
          const callType = call !== undefined ? this.types().get(call) : undefined;
          const yields = callType !== undefined ? this.cx.tables.typing.yieldsOf(callType)! : element;
          this.declare(d.target.name, yields, left.keyword === "let", false, { ...left });
          this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.scoped(s.id, "body", s.body);
          this.leaveTarget();
          this.popScope();
          return undefined;
        }
        const o = this.cx.recOf(object);
        // std's ServerWebSocket gives the messages its client sends.
        if (s.await && o?.kind === "class" && o.name === "ServerWebSocket" && this.cx.registry().classOf(object as ClassType).node.start >= STD_BASE) {
          const at = { start: s.right.start, end: s.right.end };
          const callee: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: cloneExpr(s.right), name: "__wsMessages", optional: false, ...at };
          const callId = nextId(this.cx.tables.ids);
          const messages = this.cx.tables.rewrites.replaceStmt(s, { ...s, right: { id: callId, kind: "call", callee, typeArgs: [], args: [], optional: false, ...at } });
          return this.statement(messages);
        }
        // std's ReadableStream gives its values through the generator it holds.
        if (s.await && o?.kind === "class" && (o.generic?.name ?? o.name) === "ReadableStream" && this.cx.registry().classOf(object as ClassType).node.start >= STD_BASE) {
          const at = { start: s.right.start, end: s.right.end };
          const callee: Expr = { id: nextId(this.cx.tables.ids), kind: "member", object: cloneExpr(s.right), name: "__values", optional: false, ...at };
          const callId = nextId(this.cx.tables.ids);
          const values = this.cx.tables.rewrites.replaceStmt(s, { ...s, right: { id: callId, kind: "call", callee, typeArgs: [], args: [], optional: false, ...at } });
          return this.statement(values);
        }
        if (s.await) {
          this.awaitLoop(s, d.target.name, left.keyword === "let", through, object);
          return undefined;
        }
        // A class with a `[Symbol.iterator]` method is looped over through what it gives.
        const iterator = this.exprs().iteratorCall(s.right, object) ?? this.exprs().embeddedIterated(s.right, object);
        if (iterator !== undefined) {
          const replaced = this.cx.tables.rewrites.replaceStmt(s, { ...s, right: iterator });
          return this.statement(replaced);
        }
        // A loop borrows what it reads from as long as it runs, so it can't read a part of a
        // value made for the statement, which is gone before the first pass.
        // A reference reaches a value living elsewhere, wherever it came from.
        let root: Ref<Expr> = s.right;
        // A getter's result is made for the read, so the walk ends at it.
        while (!this.givesRef(root) && ((root.kind === "member" && !this.calls().has(root)) || root.kind === "index" || root.kind === "nonNull")) root = root.kind === "nonNull" ? innerOf(root) : objectOf(root);
        if (root.id !== s.right.id && !this.givesRef(root) && root.kind !== "ident" && root.kind !== "this" && !stringLike(this.cx.tables.typing, object)) {
          throw new CompileError("E0212", "this loop would read from a value made just for it, which is gone before the loop's first pass; give the value a name first, as in 'const xs = ...;'", s.right.start, s.right.end);
        }
        // A string gives each of its code points, as a string of its own.
        if (stringLike(this.cx.tables.typing, object)) {
          if (through !== "string") this.coercions().set(s.right, "string");
          this.pushScope(new Map<string, LocalId>());
          this.declare(d.target.name, "string", left.keyword === "let", false, { ...left });
          this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.scoped(s.id, "body", s.body);
          this.leaveTarget();
          this.popScope();
          return undefined;
        }
        // A generator gives each value it yields, owned. Like JavaScript closing it when the
        // loop ends, the loop takes an owned generator over; one behind a `Mut` is lent.
        const yields = this.cx.tables.typing.yieldsOf(object);
        if (yields !== undefined) {
          if (this.cx.isRef(through) && !this.cx.tables.typing.rec(through).mutable) throw new CompileError("E0206", "a 'for...of' loop advances its generator, so it needs a 'Mut' reference to it, not a 'Ref'", s.right.start, s.right.end);
          const error = this.cx.tables.typing.generatorThrows(object);
          if (error !== undefined) this.raise(s.right, error, "this generator");
          this.pushScope(new Map<string, LocalId>());
          this.declare(d.target.name, yields, left.keyword === "let", false, { ...left });
          this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.scoped(s.id, "body", s.body);
          this.leaveTarget();
          this.popScope();
          return undefined;
        }
        // A fixed array's elements, as an array's: borrowed, or copies when they copy.
        if (o?.kind === "fixed") {
          this.pushScope(new Map<string, LocalId>());
          const elementType = o.element;
          const lentElement = this.lentElement(elementType);
          this.declare(d.target.name, lentElement, left.keyword === "let", false, { ...left });
          this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.scoped(s.id, "body", s.body);
          this.leaveTarget();
          this.popScope();
          return undefined;
        }
        // A Map gives each entry as a `[key, value]` pair, and a Set each member, in insertion
        // order: each part borrowed, or a copy when it copies.
        if (o?.kind === "map" && o.dict === true) throw this.exprs().notIterable({ start: s.right.start, end: s.right.end });
        if (o?.kind === "map") {
          if (object !== through) this.coercions().set(s.right, object);
          const keyType = o.key;
          const valueType = o.value;
          const isSet = o.set === true;
          this.pushScope(new Map<string, LocalId>());
          const lentKey = this.lentElement(keyType);
          const lentValue = isSet ? lentKey : this.lentElement(valueType);
          const entry = isSet ? lentKey : this.cx.tables.typing.tupleType([lentKey, lentValue]);
          this.declare(d.target.name, entry, left.keyword === "let", false, { ...left });
          this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.scoped(s.id, "body", s.body);
          this.leaveTarget();
          this.popScope();
          return undefined;
        }
        if (this.cx.tables.typing.isTuple(object) && o?.kind === "object" && o.match !== true) {
          const lowered = this.tupleLoop(s, object as ObjectType);
          return this.statement(lowered);
        }
        if (this.cx.tables.typing.yieldsOf(object, true) !== undefined) throw new CompileError("E0119", "an async generator's values are awaited, so loop over it with 'for await'", s.right.start, s.right.end);
        if (o?.kind !== "array") throw new CompileError("E0119", `'for...of' needs an array, a Map, a Set, a string, a generator or an iterable class, not '${this.cx.tables.typing.show(object)}'`, s.right.start, s.right.end);
        if (object !== through) this.coercions().set(s.right, object);
        this.pushScope(new Map<string, LocalId>());
        const elementType = o.element;
        const lentElement = s.mutable === true ? this.cx.tables.typing.refType(elementType, true) : this.lentElement(elementType);
        this.declare(d.target.name, lentElement, left.keyword === "let", false, { ...left });
        this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        this.scoped(s.id, "body", s.body);
        this.leaveTarget();
        this.popScope();
        return undefined;
      }
      case "doWhile":
        this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        this.scoped(s.id, "body", s.body);
        this.leaveTarget();
        this.exprs().condition(s.cond);
        return undefined;
      case "switch": {
        const type = this.exprs().read(s.discriminant);
        const r = this.cx.recOf(type);
        const union = r?.kind === "union" ? (type as UnionType) : undefined;
        if (r !== undefined && union === undefined && r.kind !== "literal" && r.kind !== "brand") throw unsupported("comparisons of objects", s.discriminant);
        const defaults = s.cases.filter((c) => c.test === undefined);
        if (defaults.length > 1) throw new CompileError("E0608", "a 'switch' can have only one 'default'", defaults[1]!.start, defaults[1]!.end);
        // The case bodies share one scope, as in JavaScript, but any case may be entered
        // directly, skipping the bodies before it, so a binding one case declares is usable
        // only in that case.
        // A switch's cases share one scope, which no case's statements end.
        for (const c of s.cases) {
          const direct = c.body.find((x) => x.kind === "let" && x.keyword === "await using");
          if (direct !== undefined) throw new CompileError("E0411", "'await using' can't be declared straight in a 'switch' case, whose scope is the whole 'switch' and not the case, as in TypeScript; put the case's statements in a block", direct.start, direct.start + 11);
        }
        this.pushScope(new Map<string, LocalId>());
        this.enterTarget({ stmt: standIn(s), kind: "switch" as const });
        // A case narrows a union for its body, and so do the cases that fall through into it.
        // `falling` is what holds for a body the previous one falls into, or null when it leaves.
        let falling: Facts | null = null;
        // What holds where every case before failed, which a `default` assumes, and the values
        // the cases list, which cover the discriminant's type when the switch is exhaustive.
        let rest: Facts | undefined = undefined;
        let keys = new Set<string>();
        for (const c of s.cases) {
          const before = new Set(this.innerLocals());
          let test = c.test !== undefined ? this.exprs().value(c.test) : undefined;
          const key = c.test !== undefined ? caseKey(this.cx.tables.typing, c.test, test) : undefined;
          if (key !== undefined) keys.add(key);
          // A literal case takes the discriminant's type, or its union's one number type.
          // A brand's cases are its base's values, as `===` compares them.
          const numbers = union !== undefined ? numberMembers(this.cx.tables.typing, union) : [this.cx.tables.typing.unbranded(type)];
          if (test !== undefined && test !== type && numbers.length === 1 && this.exprs().adapt(c.test!, numbers[0]!)) test = numbers[0]!;
          // A discriminant whose type is still open takes an integer case's.
          if (test !== undefined && test !== type && isInteger(test) && !this.exprs().literalOnly(s.discriminant, false) && this.exprs().adapt(s.discriminant, test)) test = type;
          if (test !== undefined && objectsMeet(this.cx.tables.typing, type, test)) throw unsupported("comparisons of objects", c.test!);
          if (test !== undefined && test !== type) {
            const loweredType = this.cx.tables.typing.lower(type);
            if (!comparable(this.cx.tables.typing, loweredType, test)) throw new CompileError("E0112", `type '${this.cx.tables.typing.show(test)}' is not comparable to type '${this.cx.tables.typing.show(type)}'`, c.test!.start, c.test!.end);
          }
          let tested: Facts = new Map<string, Type>();
          if (c.test !== undefined) {
            const compared: Expr = { id: nextId(this.cx.tables.ids), kind: "binary", op: "===", left: cloneExpr(s.discriminant), right: cloneExpr(c.test), start: c.start, end: c.end };
            const proven = this.proves(compared);
            tested = proven.yes;
            rest = rest === undefined ? proven.no : meet(this.cx.tables.typing, rest, proven.no);
          } else if (rest !== undefined) tested = new Map<string, Type>([...rest]);
          const reaching: Facts = falling !== null ? either(this.cx.tables.typing, falling, tested) : tested;
          const mark = this.state.changed.length;
          this.assumeFacts(new Map<string, Type>([...reaching]));
          let ends: Facts;
          try {
            ends = this.statements(c.id, "body", c.body);
          } finally {
            this.forgetFacts();
          }
          for (const local of this.innerLocals()) if (!before.has(local)) this.state.caseOnly.add(local);
          falling = this.leaves(c.body) ? null : new Map<string, Type>([...this.current(reaching, mark)].filter(([l]) => !ends.has(l)));
        }
        if (defaults.length === 0 && covered(this.cx.tables.typing, type, keys)) this.cx.exhaustive.add(standIn(s));
        this.leaveTarget();
        this.popScope();
        return undefined;
      }
      case "labeled": {
        if (this.state.targets.some((t) => t.label === s.label)) {
          throw new CompileError("E0402", `duplicate label '${s.label}'`, s.start, s.start + s.label.length);
        }
        let body: Ref<Stmt> = s.body;
        while (body.kind === "labeled") body = labeledOf(body);
        // A jump straight after a label is in no list, so nothing could be put before it.
        if (this.state.awaited.length > 0 && (body.kind === "return" || body.kind === "break" || body.kind === "continue")) {
          throw new CompileError("E0412", `this '${body.kind}' is written straight after a label, where the disposer of 'await using ${this.state.awaited.at(-1)!.name}' can't be awaited before it; put it in a block, as in '${s.label}: { ... }'`, body.start, body.end);
        }
        const loop = ["while", "doWhile", "for", "forIn", "forOf"].includes(body.kind) ? standIn(body) : undefined;
        this.enterTarget({ stmt: standIn(s), kind: "label" as const, label: s.label, loop });
        this.statement(s.body);
        this.leaveTarget();
        return undefined;
      }
      case "break":
      case "continue": {
        const target = this.jumpTarget(s);
        if (this.state.floors.length > 0 && this.state.targets.findIndex((t) => t.stmt.id === target.id) < (this.state.floors.at(-1)! as i64)) {
          throw new CompileError("E1102", `'${s.kind}' can't leave a comptime block, which runs while compiling, before the program does`, s.start, s.end);
        }
        if (this.cx.tables.session.plain === true) this.jumps().setId(s.id, { id: target.id, start: target.start, end: target.end });
        else this.jumps().set(cloneStmt(s), { id: target.id, start: target.start, end: target.end });
        if (s.kind === "break") this.cx.broken.add(target);
        else this.cx.continued.add(target);
        return undefined;
      }
      case "throw":
        this.thrownAt(cloneStmt(s), { start: s.start, end: s.end }, s.value);
        return undefined;
      case "try": {
        // A destructured catch parameter is a variable named for its pattern, destructured at the
        // top of the handler as a declaration of it is.
        if (s.param !== undefined && (s.param.kind === "array" || s.param.kind === "object") && s.handler !== undefined) {
          const held = patternText(s.param);
          const at = { start: s.param.start, end: s.param.end };
          const whole: Expr = { id: nextId(this.cx.tables.ids), kind: "ident", name: held, ...at };
          const parts: Declarator = { id: nextId(this.cx.tables.ids), target: clonePattern(s.param), type: undefined, init: whole, ...at };
          let handler: Stmt[] = [letOf(nextId(this.cx.tables.ids), "let", parts, at)];
          for (const x of s.handler!) handler.push(cloneStmt(x));
          const lowered = this.cx.tables.rewrites.replaceStmt(s, { ...s, param: { id: nextId(this.cx.tables.ids), kind: "ident", name: held, ...at }, handler });
          return this.statement(lowered);
        }
        // Without a catch, what the block raises goes on out, after the `finally`.
        if (s.handler === undefined) {
          this.state.finalizing++;
          this.scoped(s.id, "block", s.block);
          this.state.finalizers++;
          this.scoped(s.id, "finalizer", s.finalizer!);
          this.state.finalizers--;
          this.state.finalizing--;
          return undefined;
        }
        if (s.finalizer !== undefined) this.state.finalizing++;
        if (s.paramType !== undefined) throw new CompileError("E0004", "a catch parameter takes no type annotation: its type is what the 'try' can throw", s.paramType.start, s.paramType.end);
        // What the block raises goes to the catch, which takes the union of it.
        this.state.handlers.push([]);
        this.scoped(s.id, "block", s.block);
        let sites = this.state.handlers.pop()!;
        const awaited = s.param !== undefined && s.param.kind === "ident" && s.param.name.startsWith(thrownName(""));
        // The try made around a route's handler catches whatever it throws, which may be nothing.
        const routed = s.param !== undefined && s.param.kind === "ident" && s.param.name === "router error";
        // The scope of an `await using` binding with nothing in it to throw needs no handler, and
        // is the block it would have been.
        if (sites.length === 0 && (awaited || routed)) {
          const bodyId = this.f().bodyId;
          const edited = this.cx.tables.rewrites.listIn(bodyId, s.id, "block");
          this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "block", body: s.block.map((x) => cloneStmt(x)), start: s.start, end: s.end });
          if (edited !== undefined) this.cx.tables.rewrites.replaceList(bodyId, s.id, "body", edited.slice());
          return undefined;
        }
        if (sites.length === 0) {
          const never = new CompileError("E0603", "nothing in this 'try' can throw, so its 'catch' never runs; remove the try/catch", s.start, s.start + 3);
          let callees: BodyId[] = [];
          for (const [x, i] of this.instance().calls.entries()) if (x.start >= s.start && x.end <= s.end) callees.push(this.cx.tables.arenas.instanceOf(i).body);
          this.cx.tryCallees.push([never.clone(), callees]);
          throw never;
        }
        // Such a scope only passes an error on, so where the function itself is what takes it, each
        // error is checked and converted where it is raised, as it would be with no scope there.
        const passing = awaited && this.state.handlers.length === 0 && this.state.inferring === undefined && this.f().comptime === undefined && this.state.comptimeDepth === 0;
        const caught = passing && this.state.errorType !== undefined ? this.state.errorType : this.cx.tables.typing.unionType(sites.map(([, t]) => t));
        while (sites.length > 0) {
          const [at, from] = sites.shift()!;
          const span = { start: at.start, end: at.end };
          const throwing = at.kind === "throw";
          if (passing) this.raiseAt(at, span, from, "this", throwing);
          else this.raised(at, { from, to: caught });
        }
        if (this.cx.tables.session.plain === true) this.instance().caught.setId(s.id, caught);
        else this.instance().caught.set(cloneStmt(s), caught);
        this.pushScope(new Map<string, LocalId>());
        if (s.param !== undefined) {
          if (s.param.kind !== "ident") throw unsupported("destructuring patterns", s.param);
          this.declare(s.param.name, caught, true, false, { ...s });
        }
        this.statements(s.id, "handler", s.handler!);
        this.popScope();
        if (s.finalizer !== undefined) {
          this.state.finalizers++;
          this.scoped(s.id, "finalizer", s.finalizer);
          this.state.finalizers--;
          this.state.finalizing--;
        }
        return undefined;
      }
      case "return": {
        // A `return` in a match arm gives the arm its value, and never leaves the function.
        const armAt = this.state.targets.findLastIndex((t) => t.kind === "arm");
        if (this.state.floors.length > 0 && (armAt < 0 || armAt < (this.state.floors.at(-1)! as i64))) {
          throw new CompileError("E1102", "'return' can't leave a comptime block, which runs while compiling; give a value with a 'comptime' expression instead", s.start, s.end);
        }
        if (armAt >= 0) {
          const wanted = this.state.targets[armAt as usize]!.wanted === true;
          const armId = this.state.targets[armAt as usize]!.stmt.id;
          const armStart = this.state.targets[armAt as usize]!.stmt.start;
          const armEnd = this.state.targets[armAt as usize]!.stmt.end;
          if (this.cx.tables.session.plain === true) this.jumps().setId(s.id, { id: armId, start: armStart, end: armEnd });
          else this.jumps().set(cloneStmt(s), { id: armId, start: armStart, end: armEnd });
          if (wanted && s.value === undefined) throw new CompileError("E0605", "this match gives a value, so a 'return' in its arm needs one", s.start, s.end);
          // In TypeScript this would leave the function, which a return in an arm never does.
          if (!wanted && s.value !== undefined) {
            throw new CompileError("E0605", "this match's value isn't used, so a 'return' in its arm can't give one, and it never leaves the function; return after the match instead", s.start, s.end);
          }
          if (s.value !== undefined) {
            const given = wanted ? this.exprs().value(s.value) : this.exprs().result(s.value);
            let target: Mut<Target> = this.state.targets[armAt as usize]!;
            if (target.gives !== undefined) target.gives.push([cloneExpr(s.value), given]);
          }
          return undefined;
        }
        if (this.state.generatorType !== undefined) {
          const returned = this.state.returned;
          if (s.value !== undefined && returned === undefined) {
            throw new CompileError("E0606", `to return a value from a generator, declare what it returns, as in 'Generator<${(this.state.yielded !== undefined) ? this.cx.tables.typing.show(this.state.yielded) : "T"}, string>'`, s.value.start, s.value.end);
          }
          if (returned === undefined) return undefined;
          if (s.value === undefined) throw new CompileError("E0101", `this generator returns '${this.cx.tables.typing.show(returned)}', so its 'return' needs a value`, s.start, s.end);
          this.exprs().expect(s.value, returned);
          const t = this.exprs().value(s.value);
          this.exprs().coerceAs(s.value, t, returned, "type ", " is not assignable to return type ", "");
          return undefined;
        }
        if (s.value !== undefined && s.value.kind === "unary" && s.value.op === "await") this.awaiting(s.value);
        if (this.f().self?.constructor === true && s.value !== undefined) throw new CompileError("E0605", "a constructor can't return a value", s.start, s.end);
        if (this.state.unset.size > 0) throw new CompileError("E0605", "a constructor can't return before every field is assigned", s.start, s.end);
        const declared = this.state.declared;
        if (declared !== undefined && s.value !== undefined) this.exprs().expect(s.value, declared);
        // An arrow's expression body may be a call returning nothing.
        const type = s.value === undefined ? "void" : s.value.id === this.f().closure?.value?.id && (s.value.kind === "call" || s.value.kind === "tagged") ? this.exprs().result(s.value) : this.exprs().value(s.value);
        // A closure returned is boxed into the callable the function declares.
        // A generic function value is returned as it is, capturing nothing.
        const r = this.cx.recOf(type);
        // A field initializer's body is checked only for the type it gives, which the field holds
        // as the callable an arrow's signature describes.
        const fieldArrow = this.f().owner !== undefined && this.f().name.endsWith(" initializer");
        if (r?.kind === "closure" && r.generic === undefined && this.cx.kindOf(this.state.declared) !== "dyn" && !fieldArrow) {
          if (this.f().comptime === "const") throw new CompileError("E0801", "a top-level const holding a function is supported when its value is an arrow written in place, as in 'const f = (x: i64) => ...'; declare the function with 'function', or call it by its own name", s.value!.start, s.value!.end);
          throw unsupported("functions returned without a function return type", s.value!);
        }
        // A top-level const lives for the whole program, with no holder for the borrow checker
        // to follow what it borrows through.
        if (this.f().comptime === "const" && s.value !== undefined && r?.kind !== "ref" && this.cx.tables.typing.holdsRef(type)) throw unsupported("top-level consts holding references", s.value);
        // Returns of different regexes give any regex, as TypeScript infers 'RegExp'.
        if (this.state.declared === undefined && this.cx.kindOf(this.state.inferred) === "regex" && r?.kind === "regex" && this.state.inferred !== type) this.state.inferred = ANY_REGEX;
        const expected = this.state.declared ?? this.state.inferred;
        // A subclass's copy of a member returning `this` must give back the subclass.
        const inherits = this.f().copyOf !== undefined && selfTyped(this.f()) ? `: '${this.cx.tables.typing.show(this.f().self!.type)}' inherits this method, and its 'this' return type is the receiver's own class, so return 'this'` : "";
        if (expected !== undefined && s.value !== undefined) this.exprs().coerceAs(s.value, type, expected, "type ", " is not assignable to return type ", inherits);
        else if (expected !== undefined && type !== expected) throw new CompileError("E0101", `type '${this.cx.tables.typing.show(type)}' is not assignable to return type '${this.cx.tables.typing.show(expected)}'${inherits}`, s.start, s.end);
        const bound = r?.kind === "param" ? this.cx.recOf(r.bound) : undefined;
        const passedOn = bound?.kind === "function" && bound.generic !== undefined;
        const family = this.state.family;
        if (family !== undefined && !passedOn && !(r?.kind === "closure" && r.generic !== undefined)) throw new CompileError("E0101", `type '${this.cx.tables.typing.show(type)}' is not assignable to return type '${this.cx.tables.typing.show(family)}': it takes a generic function, one that works for every type`, s.value !== undefined ? s.value.start : s.start, s.value !== undefined ? s.value.end : s.end);
        const trait = this.state.trait;
        const reason = trait !== undefined ? unsatisfied(type, trait, this.cx.members(), s.value !== undefined ? { start: s.value.start, end: s.value.end } : { start: s.start, end: s.end }) : undefined;
        if (reason !== undefined) throw new CompileError("E0101", `type '${this.cx.tables.typing.show(type)}' is not assignable to return type '${this.cx.tables.typing.rec(this.state.trait!).name}': ${reason}`, s.value !== undefined ? s.value.start : s.start, s.value !== undefined ? s.value.end : s.end);
        this.state.inferred = expected ?? type;
        return undefined;
      }
    }
    return undefined;
  }

  // `for await`: an async generator gives each value it yields, as a generator's loop does, and
  // a Channel each value it receives until it is closed and drained.
  /** @throws {CompileError} */
  awaitLoop(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>, name: string, mutable: boolean, through: Type, object: Type) {
    const yields = this.cx.tables.typing.yieldsOf(object, true);
    const o = this.cx.recOf(object);
    const channel = o?.kind === "block" && o.which === "Channel" ? this.cx.tables.typing.lowerKeepingBrands(o.of) : undefined;
    if (yields === undefined && channel === undefined) {
      throw new CompileError("E0119", `'for await' loops over an async generator, a Channel or a ReadableStream, not '${this.cx.tables.typing.show(through)}'`, s.right.start, s.right.end);
    }
    if (yields !== undefined && this.cx.isRef(through) && !this.cx.tables.typing.rec(through).mutable) throw new CompileError("E0206", "a 'for await' loop advances its generator, so it needs a 'Mut' reference to it, not a 'Ref'", s.right.start, s.right.end);
    const error = this.cx.tables.typing.generatorThrows(object);
    if ((error !== undefined)) this.raise(s.right, error, "this generator");
    this.pushScope(new Map<string, LocalId>());
    this.declare(name, yields ?? channel!, mutable, false, cloneStmt(s.left as Stmt));
    this.enterTarget({ stmt: standIn(s), kind: "loop" as const });
    this.scoped(s.id, "body", s.body);
    this.leaveTarget();
    this.popScope();
  }

  // The `this.x` a statement assigns, when it is a plain assignment to one of the class's
  // own fields. A setter is a method, which can't run until every field is set.
  // `yield v;`: the generator gives `v` and stops until `next()` is called again. It runs as
  // a statement of its own, or as all of a declaration's initializer or an assignment's value,
  // so nothing the statement made is pending across it. Its value is what `next(x)` sends.
  /** @throws {CompileError} */
  yielding(this: Mut<this>, e: Ref<Extract<Expr, { kind: "yield" }>>): Type {
    if ((this.state.generatorType === undefined)) throw new CompileError("E0606", "'yield' can only be used inside a 'function*'", e.start, e.end);
    if (this.st.yieldable.has(e) && this.f().async === true) throw unsupported("values sent into an async generator's 'next'", e);
    if (this.st.yieldable.has(e) && this.state.sends === undefined) {
      throw new CompileError("E0606", `this 'yield' gives what 'next(x)' sends, so declare what that is, as in 'Generator<${(this.state.yielded !== undefined) ? this.cx.tables.typing.show(this.state.yielded) : "T"}, void, string>'`, e.start, e.end);
    }
    if (this.state.targets.some((t) => t.kind === "arm")) throw unsupported("'yield' inside match arms", e);
    if (this.state.finalizers > 0) throw unsupported("'yield' statements in a 'finally'", e);
    if (e.delegate) throw unsupported("'yield*'", e);
    if ((e.value === undefined)) throw new CompileError("E0606", "a generator's 'yield' gives a value, like 'yield x;'", e.start, e.end);
    const yielded = this.state.yielded;
    if (yielded !== undefined) this.exprs().expect(e.value, yielded);
    const t = this.exprs().value(e.value);
    const now = this.state.yielded;
    const gives = now !== undefined ? now : this.cx.tables.typing.widenLet(t);
    this.state.yielded = gives;
    if (this.cx.tables.typing.holdsRef(gives)) throw unsupported("generators yielding references", e.value);
    this.exprs().coerce(e.value, t, gives, `type '${this.cx.tables.typing.show(t)}' is not assignable to the generator's '${this.state.generatorName}<${this.cx.tables.typing.show(gives)}>'`);
    return this.state.sends ?? "void";
  }

  // An `await` written as a statement of its own, or as all of a declaration's initializer,
  // an assignment's value or a return's: one the state machine can stop at with nothing else
  // of the statement pending.
  /** @throws {CompileError} */
  awaiting(this: Mut<this>, e: Ref<Expr>) {
    if ((this.f().async !== true)) return;
    if (this.state.targets.some((t) => t.kind === "arm")) throw unsupported("'await' inside match arms", e);
    if (this.state.finalizing > 0) throw unsupported("'await' statements in a 'try' with a 'finally'", e);
    this.st.awaitable.add(cloneExpr(e));
  }

  /** @throws {CompileError} */
  fieldAssignment(this: Mut<this>, s: Ref<Stmt>): Extract<Expr, { kind: "member" }> | undefined {
    if (s.kind !== "expr" || s.expr.kind !== "assign" || s.expr.op !== "=") return undefined;
    // This runs before the statement is checked; a `!` here that can unwrap is refused there.
    const target = unwrapped(s.expr.target);
    if (target.kind !== "member" || target.object.kind !== "this") return undefined;
    // Once `super(...)` has run, the base's fields are set, and may be set again before the
    // class's own are.
    const { base } = this.cx.tables.typing.rec(this.f().self!.type);
    const inherited = !this.state.unset.has(SUPER) && base !== undefined && this.cx.tables.typing.field(base, target.name) !== undefined;
    const name = target.name;
    const selfType = this.f().self!.type;
    return this.cx.registry().classOf(selfType).fields.some((d) => d.name === name) || inherited ? { ...target } : undefined;
  }

  /** @throws {CompileError} */
  // A loop, switch, label or match arm the statements checked until `leaveTarget` are inside.
  enterTarget(this: Mut<this>, target: Target): void {
    target.facts = this.state.facts.length;
    this.state.targets.push(target);
  }

  leaveTarget(this: Mut<this>): Target {
    return this.state.targets.pop()!;
  }

  // A list in a scope of its own, with what `proven` says holding while it is checked.
  /** @throws {CompileError} */
  scopedAssuming(this: Mut<this>, proven: Ref<Facts>, owner: usize, field: string, stmts: Ref<Stmt[]>): Facts {
    this.assumeFacts(new Map<string, Type>([...proven]));
    try {
      return this.scoped(owner, field, stmts);
    } finally {
      this.forgetFacts();
    }
  }

  /** @throws {CompileError} */
  jumpTarget(s: Ref<Jump>): Stmt {
    const fits = (t: Ref<Target>) => (s.label === undefined ? t.kind === "loop" || (s.kind === "break" && t.kind === "switch") : t.label === s.label);
    let at = this.state.targets.length;
    while (at > 0 && !(this.state.targets[at - 1]!.kind === "arm" || fits(this.state.targets[at - 1]!))) at--;
    const found: Ref<Target> | undefined = at > 0 ? this.state.targets[at - 1] : undefined;
    // A match arm is a body of its own, as an arrow's is.
    if (found?.kind === "arm" && this.state.targets.some((t) => fits(t))) {
      throw new CompileError("E0604", `'${s.kind}' can't leave a match arm, which is a body of its own like an arrow's; 'return' a value and act on it after the match`, s.start, s.end);
    }
    const target = found?.kind === "arm" ? undefined : found;
    if (s.label === undefined) {
      if ((target !== undefined)) return cloneStmt(target.stmt);
      const message = s.kind === "break" ? "'break' can only be used inside a loop or 'switch'" : "'continue' can only be used inside a loop";
      throw new CompileError("E0604", message, s.start, s.end);
    }
    if ((target === undefined)) {
      let labels: string[] = [];
      for (const t of this.state.targets) if (t.label !== undefined) labels.push(t.label!);
      throw new CompileError("E0604", `cannot find label '${s.label}'${didYouMean(s.label, labels)}`, s.start, s.end);
    }
    if (s.kind === "break") return cloneStmt(target.stmt);
    if ((target.loop === undefined)) throw new CompileError("E0604", "'continue' can only jump to a label on a loop", s.start, s.end);
    return cloneStmt(target.loop);
  }

  // Whether control never reaches the end of these statements, leaving by `return`, `break`
  // or `continue`.
  // Whether a check made here rules out what a variable or field holds, which the narrowing
  // marks by giving it the type `never`.
  private ruledOut(): boolean {
    return this.state.facts.some((m) => [...m.values()].includes("never"));
  }

  // The fields every one of these object, class or interface types has, which a destructuring
  // typo may have meant.
  sharedFields(members: Ref<Type[]>): string[] {
    let out: string[] = [];
    if (members.length === 0) return out;
    const first = members[0]!;
    if (typeof first === "string") return out;
    for (const f of this.cx.tables.typing.fieldsOf(first)) {
      if (members.every((m) => typeof m !== "string" && this.cx.tables.typing.field(m as ClassType | ObjectType, f.name) !== undefined)) out.push(f.name);
    }
    return out;
  }

  leaves(stmts: Ref<Stmt[]>): boolean {
    const last = stmts.at(-1);
    if (alwaysReturns(stmts, this.cx.broken, this.cx.continued, this.cx.exhaustive) || last?.kind === "break" || last?.kind === "continue") return true;
    // A list checked before ends with the scope an `await using` declaration opened, and what
    // awaits its disposer after it: it leaves when the scope's own statements do.
    if (stmts.length < 2 || last === undefined || !endsAwaited(last)) return false;
    const scope: Ref<Stmt> = stmts[stmts.length - 2]!;
    return scope.kind === "try" ? this.leaves(scope.block) : scope.kind === "block" && this.leaves(scope.body);
  }

  /** @throws {CompileError} */
  scoped(this: Mut<this>, owner: usize, field: string, stmts: Ref<Stmt[]>): Facts {
    this.pushScope(new Map<string, LocalId>());
    const ends = this.statements(owner, field, stmts);
    this.popScope();
    return ends;
  }

  /** @throws {CompileError} */
  declare(this: Mut<this>, name: string, type: Type, mutable: boolean, param: boolean, node: Stmt | Param | Expr, constAt?: usize): void {
    // A destructuring's own variable, named for its pattern, may repeat; nothing names it.
    if (this.innerScope().has(name) && !name.startsWith("[") && !name.startsWith("{")) throw new CompileError("E0402", `cannot redeclare '${name}' in the same scope`, node.start, node.end);
    const localId = this.cx.tables.arenas.addLocal({ name, type, mutable, param, id: this.cx.nextLocal++, constAt }).localId;
    const depth = this.scopeList().length;
    this.state.depths.set(localId, depth);
    this.innerScope().set(name, localId);
    this.cx.tables.declarations.add(node.id);
    this.locals().set(node, localId);
  }

  lookup(this: Mut<this>, name: string, at: Ref<Expr | ObjectProp> | undefined): LocalId | undefined {
    for (let k = this.scopeList().length; k > (this.state.hidden ? 1 : 0); k--) {
      const i = k - 1;
      const local = this.scopeList()[i]!.get(name);
      if (local !== undefined) return local;
    }
    const outside = (this.state.outer !== undefined ? this.outerChecker().lookup(name, at) : undefined);
    if (outside === undefined) return undefined;
    // A local generic function holds nothing to capture.
    return this.cx.localOf(outside).generic !== undefined ? outside : this.capture(outside, at);
  }

  // Whether a binding is the one a sync nested function's declaration makes, or a closure's
  // capture of it.
  nestedLocal(this: Mut<this>, lId: LocalId): boolean {
    const written = this.cx.localOf(lId).type;
    const type = this.cx.tables.typing.lower(written);
    const closure = this.cx.recOf(type);
    if (!this.cx.tables.nestedBindings.has(lId) || closure?.kind !== "closure") return false;
    const nested = this.cx.tables.arenas.instanceOf(this.cx.closureBodies.get(type as ClosureType));
    return nested === undefined || bodyOf(this.cx.tables.arenas, nested).async !== true;
  }

  peek(this: Mut<this>, name: string): LocalId | undefined {
    for (let k = this.scopeList().length; k > (this.state.hidden ? 1 : 0); k--) {
      const i = k - 1;
      const local = this.scopeList()[i]!.get(name);
      if (local !== undefined) return local;
    }
    return (this.state.outer !== undefined ? this.outerChecker().peek(name) : undefined);
  }

  inScope(this: Mut<this>): string[] {
    let out: string[] = [];
    for (let i: usize = this.state.hidden ? 1 : 0; i < this.scopeList().length; i++) for (const name of this.scopeList()[i]!.keys()) out.push(name);
    if (this.state.outer !== undefined) for (const name of this.outerChecker().inScope()) out.push(name);
    return out;
  }

  // By the binding itself, not its name, which a body in between may have taken for another.
  reach(this: Mut<this>, l: LocalId, at: Ref<Expr | ObjectProp> | undefined): LocalId {
    if (this.capturesHas(l) || this.scopeList().some((scope) => [...scope.values()].includes(l))) return l;
    if (this.state.outer === undefined) return l;
    const reached = this.outerChecker().reach(l, at);
    return this.capture(reached, at);
  }

  // A generic function written in a body, or a generic arrow a const holds, is a generic
  // function of its own, instantiated per call, so it can use nothing of the body around it.
  /** @throws {CompileError} */
  lift(this: Mut<this>, s: Ref<Stmt>, name: string, fn: Func, overloaded: boolean): undefined {
    this.lifted(cloneStmt(s), name, fn, `'${name}'`, overloaded, undefined, undefined);
    const empty = this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "empty", start: s.start, end: s.end });
    return this.statement(empty) as undefined;
  }

  // A nested overload signature's function, lifted after its implementation, which it calls under
  // the name that was lifted to, and listed among the implementation's overloads.
  /** @throws {CompileError} */
  liftSignature(this: Mut<this>, s: Ref<Stmt>, fn: Func): undefined {
    const name = fn.name.slice(0, fn.name.lastIndexOf(" overload "));
    // Lowering puts the implementation right before its signatures' functions.
    const local = this.lookup(name, undefined)!;
    const implementation = this.cx.localOf(local).generic!;
    const target = this.cx.tables.arenas.bodyOf(implementation).name;
    const symbol = this.lifted(cloneStmt(s), fn.name, fn, `'${name}'`, true, name, target);
    const id = this.cx.byName.get(symbol)!;
    const had = this.cx.tables.arenas.bodyOf(implementation).overloads;
    let ids: BodyId[] = had !== undefined ? had!.slice() : [];
    if (!ids.includes(id)) ids.push(id);
    // In the order the signatures are written, which messages list and calls try them in, whatever
    // order the statements were checked in.
    let starts = new Map<BodyId, i64>();
    for (const b of ids) starts.set(b, this.cx.tables.arenas.bodyOf(b).start as i64);
    ids.sort((a, b) => starts.get(a)! - starts.get(b)!);
    let body = this.cx.tables.arenas.bodyMut(implementation);
    body.overloads = ids;
    const empty = this.cx.tables.rewrites.replaceStmt(s, { id: 0, kind: "empty", start: s.start, end: s.end });
    return this.statement(empty) as undefined;
  }

  // A generic arrow written as a value is a generic function of its own, as one a const holds
  // is, and the arrow becomes its name.
  /** @throws {CompileError} */
  liftArrow(this: Mut<this>, e: Ref<Extract<Expr, { kind: "arrow" }>>): Expr {
    const made = arrowFunction(this.cx.tables.ids, "", { ...e }, e);
    const symbol = this.lifted(cloneExpr(e), "", made, "this arrow", false, undefined, undefined);
    return this.cx.tables.rewrites.replace(e, { id: 0, kind: "ident", name: symbol, start: e.start, end: e.end });
  }

  // The names the scope of a generic class's instance gives its type parameters.
  scopeNames(): string[] {
    const scope = this.f().scope;
    return scope === undefined ? [] : [...scope.keys()];
  }

  // Lifts a generic or overloaded function out of the body around it, once per place it is
  // written. `who` names it in messages. An overload signature's function calls its
  // implementation, `implName`, by `implSymbol`, the name that was lifted to. Whether it is
  // overloaded comes from the caller: `fn` is an implicit type parameter, and an argument made by
  // spreading a statement has no `overloadNames` or `signature` field to read here.
  /** @throws {CompileError} */
  lifted(this: Mut<this>, key: Stmt | Expr, name: string, fn: Func, who: string, overloaded: boolean, implName: string | undefined, implSymbol: string | undefined): string {
    const kind = overloaded ? "overloaded" : "generic";
    if (holdsNode({ of: "stmts", node: fn.body }, (n) => n.of === "expr" && n.node.kind === "this")) {
      throw new CompileError("E0409", `${who} is ${overloaded ? "overloaded, so it is made apart from the function around it" : "generic, so it is made anew for each call"} and can't use 'this'; pass what it needs as a parameter`, fn.start, fn.end);
    }
    // It is checked apart from the body around it, so a name that body declares anywhere,
    // before or after, a sibling generic function or a type parameter included, would mean
    // something else inside it.
    const around = new Set([...declaredIn(this.f()), ...this.scopeNames(), ...this.scopeList().flatMap((s) => [...s.keys()])]);
    for (const n of freeNames(fn.params, fn.body)) {
      if (n !== name && n !== implName && (around.has(n) || this.lookup(n, undefined) !== undefined)) throw new CompileError("E0409", `${who} is ${kind}, so it is made apart from the function around it and can't use '${n}' from there; pass it as a parameter, or declare it at the top level`, fn.start, fn.end);
    }
    const outer = (n: AnyNode) => {
      if (n.of !== "typeNode" || n.node.kind !== "ref") return false;
      const name = n.node.name;
      return around.has(name) && !fn.typeParams.some((p) => p.name === name);
    };
    const typed = fn.params.some((p) => holdsNode({ of: "param", node: p }, outer)) || (fn.returnType !== undefined && holdsNode({ of: "typeNode", node: fn.returnType }, outer)) || holdsNode({ of: "stmts", node: fn.body }, outer);
    if (typed) throw new CompileError("E0409", `${who} is ${kind}, so it is made apart from the function around it and can't use its types; declare it at the top level`, fn.start, fn.end);
    const known = this.cx.tables.liftedFunctions.get(key);
    if (known !== undefined) return known.symbol;
    const id = nextId(this.cx.tables.ids);
    // Named by where it sits in the body around it, so it keeps its name whatever was lifted before
    // it, and by its place in the file when two bodies named alike lift at the same place.
    const enclosing = this.f();
    let symbol = `${enclosing.name}.${name !== "" ? name : "arrow"}+${fn.start - enclosing.start}`;
    if (this.cx.byName.has(symbol)) symbol = `${symbol}@${fn.start}`;
    // Its calls of itself call what it was lifted to.
    // Plain strings, not the optional parameters: a closure reading those leaves this method's
    // generic instance partly untyped, and codegen then fails on it.
    const implFrom = implName ?? "";
    const implTo = implSymbol ?? "";
    walk({ of: "stmts", node: fn.body }, (n) => {
      if (n.of === "expr" && n.node.kind === "call" && n.node.callee.kind === "ident" && n.node.callee.name === name) this.cx.tables.rewrites.replace(n.node.callee, { ...n.node.callee, name: symbol });
      if (implTo !== "" && n.of === "expr" && n.node.kind === "call" && n.node.callee.kind === "ident" && n.node.callee.name === implFrom) this.cx.tables.rewrites.replace(n.node.callee, { ...n.node.callee, name: implTo });
    });
    this.cx.tables.liftedFunctions.set(key, { name, symbol });
    const added = this.cx.addBody({ ...fn, id, name: symbol });
    this.cx.byName.set(symbol, added);
    this.cx.funcs.push(added);
    return symbol;
  }

  // Whether `this` may be used: a constructor's can't until every field is assigned, nor can
  // a closure's made before then.
  thisReady(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.state.outer !== undefined ? this.outerChecker().thisReady(e) : this.state.unset.size === 0 || e.id === this.state.exempt;
  }

  // A closure changing what it captures captures it mutably, if it may change where the
  // closure is made.
  /** @throws {CompileError} */
  changesCapture(this: Mut<this>, lId: LocalId | undefined, path: string, action: string, target: Ref<Expr>, throughMut: boolean): void {
    const alias = lId !== undefined ? lId : this.captureOf("this")!;
    const held = this.outsideOf(alias)!;
    let inst = this.instance();
    if (inst.changed !== undefined) inst.changed.add(alias);
    if (this.state.outer === undefined) return;
    if (held === "this") {
      this.outerChecker().changesThis(path, action, target);
      return;
    }
    const type = this.cx.localOf(held).type;
    const name = this.cx.localOf(held).name;
    // What a `move` closure holds is its own to change, unless the change goes through a
    // mutable reference it holds a copy of; as in Rust, only a copy of a `let` may change.
    if (this.f().closure!.move && !(this.cx.isRef(type) && (path !== "" || throughMut))) {
      if (this.outerChecker().constant(held)) {
        const at = this.cx.localOf(held).constAt;
        const fixes: Fix[] = at !== undefined ? [{ kind: "mut", message: `change 'const' to 'let' on '${name}'`, edits: [{ start: at, end: at + 5, text: "let" }] }] : [];
        throw withFixes(new CompileError("E0207", `cannot ${action} '${name}${path}' in this closure because '${name}' is a constant; declare it with 'let'`, target.start, target.end), fixes);
      }
      return;
    }
    if (path === "" && action === "assign to" && this.cx.isRef(type) && !this.cx.tables.typing.rec(type).mutable) throw unsupported("closures that point captured references elsewhere", target);
    this.outerChecker().changesLocal(held, path, action, target, throughMut);
  }

  constant(this: Mut<this>, lId: LocalId): boolean {
    const from = this.outsideOf(lId);
    if ((from !== undefined) && from !== "this" && this.state.outer !== undefined) return this.outerChecker().constant(from);
    return !this.cx.localOf(lId).mutable;
  }

  // `throw` returns an error of the type the function declares, or goes to a catch. A value
  // the error type takes is converted to it; another may be wrapped.
  /** @throws {CompileError} */
  thrown(this: Mut<this>, at: Ref<Expr>, thrownValue: Ref<Expr>): void {
    this.thrownAt(cloneExpr(at), { start: at.start, end: at.end }, thrownValue);
  }

  /** @throws {CompileError} */
  thrownAt(this: Mut<this>, at: Expr | Stmt, span: { start: usize; end: usize }, thrownValue: Ref<Expr>): void {
    const type = this.exprs().value(thrownValue);
    const errorType = this.state.errorType;
    const into = errorType !== undefined && this.state.handlers.length === 0 && (this.cx.tables.typing.fits(type, errorType) || this.exprs().adapt(thrownValue, errorType));
    if (into) this.exprs().coerce(thrownValue, type, this.state.errorType!, `type '${this.cx.tables.typing.show(type)}' can't be thrown here: ${this.who()} throws '${this.cx.tables.typing.show(this.state.errorType!)}'`);
    const raised = into ? this.state.errorType! : this.types().get(thrownValue)!;
    this.raiseAt(at, span, raised, "'throw'", true);
  }

  // Records what `at` raises and what that becomes. A build that keeps nothing for a later reader
  // stores it by id: nothing there reads the node but the error that points at a closure's first
  // raise, which `raisedAt` keeps.
  raised(this: Mut<this>, at: Expr | Stmt, raise: Raise): void {
    const plain = this.cx.tables.session.plain === true;
    let instance = this.instance();
    if (instance.raisedAt === undefined) instance.raisedAt = { start: at.start, end: at.end };
    if (plain) instance.raises.setId(at.id, raise);
    else instance.raises.set(at, raise);
  }

  // An error raised by a call or a `throw` goes to the function's caller, which needs a
  // `throws` clause it fits.
  /** @throws {CompileError} */
  raise(this: Mut<this>, at: Ref<Expr>, type: Type, what: string): void {
    this.raiseAt(cloneExpr(at), { start: at.start, end: at.end }, type, what, at.kind === "throw");
  }

  // A task group's child fails where the group is awaited, not where it is spawned, so its
  // error goes to what the group's closure throws whatever `try` the spawn is in.
  /** @throws {CompileError} */
  raisePast(this: Mut<this>, at: Ref<Expr>, type: Type): void {
    if (this.cx.tables.typing.holdsRef(type)) throw unsupported("errors holding references", at);
    if (this.state.inferring !== undefined) {
      this.state.inferring!.push([cloneExpr(at), type]);
      return;
    }
    const errorType = this.state.errorType;
    if (errorType === undefined || !this.cx.tables.typing.fits(type, errorType)) {
      const declared = errorType !== undefined ? `'${this.cx.tables.typing.show(errorType)}'` : "nothing";
      throw new CompileError("E0602", `this task can throw '${this.cx.tables.typing.show(type)}', but the group's closure declares it throws ${declared}; declare the task's error too, or leave the 'throws' clause out so it is inferred`, at.start, at.end);
    }
    this.raised(cloneExpr(at), { from: type, to: errorType });
  }

  // `site` raises the error, written at `span`; `throwing` when it is a `throw`.
  /** @throws {CompileError} */
  raiseAt(this: Mut<this>, at: Expr | Stmt, span: { start: usize; end: usize }, type: Type, what: string, throwing: boolean): void {
    if (this.cx.tables.typing.holdsRef(type)) throw unsupported("errors holding references", span);
    if (this.state.handlers.length > 0) {
      this.state.handlers[this.state.handlers.length - 1]!.push([at, type]);
      return;
    }
    // An error comptime code doesn't catch is a compile error where it runs, so it may throw any.
    if (this.f().comptime !== undefined || this.state.comptimeDepth > 0) return;
    if (this.state.built) throw new CompileError("E0602", "a constructor can only throw before it assigns its first field, so a failed 'new' leaves nothing half built; field initializers count as assigned first, so check and throw before assigning, then assign the fields", span.start, span.end);
    if (this.state.inferring !== undefined) {
      this.state.inferring!.push([at, type]);
      return;
    }
    if (this.state.errorType === undefined && this.state.contextual !== undefined) {
      const does = throwing ? `this closure throws '${this.cx.tables.typing.show(this.cx.tables.typing.widenLet(type))}'` : `${what} can throw '${this.cx.tables.typing.show(this.cx.tables.typing.widenLet(type))}'`;
      throw new CompileError("E0602", `${does}, but the closure is given as '${this.cx.tables.typing.show(this.state.contextual)}', which throws nothing; catch it inside the closure with try/catch`, span.start, span.end);
    }
    if (this.state.errorType === undefined) {
      const does = throwing ? "to throw here" : `since ${what} can throw '${this.cx.tables.typing.show(type)}'`;
      throw new CompileError("E0602", `${this.who()} must declare 'throws ${this.cx.tables.typing.show(type)}' after its return type ${does}, or catch it with try/catch`, span.start, span.end);
    }
    const errorType = this.state.errorType!;
    if (this.cx.tables.typing.fits(type, errorType)) {
      this.raised(at, { from: type, to: errorType });
      return;
    }
    // An error the declared type doesn't take may be wrapped by a class of it that
    // implements `From` for it.
    const union = this.cx.recOf(errorType);
    let candidates: Type[] = [];
    if (union !== undefined && union.kind === "union") for (const m of union.members) candidates.push(m);
    else candidates.push(errorType);
    let classes: ClassType[] = [];
    for (const m of candidates) if (typeof m !== "string" && this.cx.tables.typing.kindOf(m) === "class") classes.push(m as ClassType);
    let wrappers: { wrapper: ClassType; param: Type; via: InstanceId }[] = [];
    for (const c of classes) {
      const id = this.cx.registry().classIdOf(c);
      let taking: [BodyId, Type][] = [];
      for (const [x, body, param] of this.cx.registry().wrapsOf(id)) if (this.cx.tables.typing.fits(type, x)) taking.push([body, param]);
      for (const [body, param] of taking) wrappers.push({ wrapper: c, param, via: this.cx.instanceOf(body) });
    }
    const does = throwing ? `this 'throw' throws '${this.cx.tables.typing.show(type)}'` : `${what} can throw '${this.cx.tables.typing.show(type)}'`;
    if (wrappers.length === 0) {
      const hint = classes.length > 0 ? `convert it, or have '${this.cx.tables.typing.rec(classes[0]!).name}' implement 'From<${this.cx.tables.typing.show(type)}>'` : `convert it to '${this.cx.tables.typing.show(errorType)}'`;
      throw new CompileError("E0602", `${does}, which isn't the '${this.cx.tables.typing.show(errorType)}' that ${this.who()} throws; ${hint}`, span.start, span.end);
    }
    if (wrappers.length > 1) {
      throw new CompileError("E0602", `${does}, which ${wrappers.map((w) => `'${this.cx.tables.typing.rec(w.wrapper).name}'`).join(" and ")} both wrap; throw one of them yourself`, span.start, span.end);
    }
    this.raised(at, { from: type, to: errorType, ...wrappers[0]! });
  }

  // The body as this check read it, kept apart, when the check read or made a replacement the
  // body's tree doesn't hold: its own, another instance's since the tree was rebuilt, or one
  // left by a check that stopped part way. The tree holds the first lowering and stays as it
  // is, and this instance is compiled from what its tables were filled against. Nothing to do
  // when the check read the tree as it stands.
  private lowerApart(this: Mut<this>, bodyId: BodyId): void {
    if (!this.cx.tables.rewrites.sawLate()) return;
    let own = cloneBody(this.cx.tables.arenas.bodyOf(bodyId));
    const edited = this.cx.tables.rewrites.listIn(bodyId, this.f().id, "body");
    if (edited !== undefined) own.body = edited;
    let written = own.params.splice(0);
    while (written.length > 0) own.params.push(rebuiltParam(written.shift()!, this.cx.tables.rewrites));
    this.cx.tables.rewrites.startRebuild(bodyId);
    rebuiltStmts(own.body, this.cx.tables.rewrites);
    this.cx.tables.rewrites.endApart();
    const at = this.cx.tables.arenas.addLowered(own);
    this.cx.tables.arenas.instanceMut(this.state.instanceId).lowered = at;
  }

  // The move check of this body. It changes the tables the body and its instance are kept in, so
  // both are taken out while it runs, leaving stand-ins with what a call of the body by itself
  // reads: its signature, whether it keeps what it is lent, and what it captures.
  /** @throws {CompileError} */
  movesChecked(this: Mut<this>, origins: Origin[]): { captures: Set<LocalId>; consumes: Set<usize>; keeps: boolean } {
    const mark = timingStart(this.cx.tables);
    const instanceId = this.instance().id;
    const bodyId = this.f().bodyId;
    const standIn = instanceStandIn(this.instance());
    const signature = cloneSignature(this.f());
    const apart = this.instance().lowered;
    const instance = this.cx.tables.arenas.swapInstance(instanceId, standIn);
    const body = apart !== undefined ? this.cx.tables.arenas.swapLowered(apart, signature) : this.cx.tables.arenas.swapBody(bodyId, signature);
    try {
      return checkMoves(this.cx.tables, body, instance, origins);
    } finally {
      if (apart !== undefined) this.cx.tables.arenas.swapLowered(apart, body);
      else this.cx.tables.arenas.swapBody(bodyId, body);
      this.cx.tables.arenas.swapInstance(instanceId, instance);
      timingEnd(this.cx.tables, "moves", mark);
    }
  }

  // A type as an instance lays it out, with what its type parameters stand for in place.
  laidOut(this: Mut<this>, concrete: boolean, t: Type): Type {
    return concrete ? this.cx.tables.typing.lower(t) : t;
  }

  // What a loop over a collection gives for one of its members: the member when it copies, else a
  // reference to it.
  lentElement(this: Mut<this>, t: Type): Type {
    return this.cx.tables.typing.isCopy(t) ? t : this.cx.tables.typing.refType(t, false);
  }

  // Whether an expression gives a reference.
  givesRef(this: Mut<this>, x: Ref<Expr>): boolean {
    const t = this.types().get(x)!;
    return this.cx.isRef(t);
  }

  // Where a closure's use of a capture is, for messages, or the closure when none is recorded.
  captureSpan(inner: InstanceId, alias: LocalId, closure: Ref<Span>): Span {
    const uses = this.cx.tables.arenas.instanceOf(inner).captureUses;
    const use = uses !== undefined ? uses.get(alias) : undefined;
    return use !== undefined ? { start: use.start, end: use.end } : { start: closure.start, end: closure.end };
  }

  // Where a message about what a body gives points: its return type, else an arrow's value when
  // `value` asks for it, else the whole body.
  returnSpan(value = false): Span {
    const f = this.f();
    if (f.returnType !== undefined) return { start: f.returnType.start, end: f.returnType.end };
    if (value && f.closure !== undefined && f.closure.value !== undefined) return { start: f.closure.value.start, end: f.closure.value.end };
    return { start: f.start, end: f.end };
  }

  // Who throws, in messages: the function, or the closure or nested function it is in.
  who(): string {
    const self = this.f().closure?.self;
    return self !== undefined ? `'${self}'` : this.f().closure !== undefined ? "this closure" : `'${this.f().name}'`;
  }

  noteThis(this: Mut<this>, e: Ref<Expr>): void {
    if (this.held().captures === undefined || [...this.held().captures!.values()].includes("this")) return;
    const alias = this.cx.tables.arenas.addLocal({ name: "this", type: this.st.self!.type, mutable: false, param: false, id: this.cx.nextLocal++ }).localId;
    let inst = this.instance();
    if (inst.captures !== undefined) inst.captures.set(alias, "this");
    if (inst.captureUses !== undefined) inst.captureUses.set(alias, cloneExpr(e));
    if (this.state.outer !== undefined) this.outerChecker().noteThis(e);
  }

  // Who a closure's body counts as for access to private members: its function's class.
  closureOwner(b: Ref<Body>): Body["owner"] {
    let outer = b.closure !== undefined ? b.closure.parent : undefined;
    let declared = b.declared;
    let owner = b.owner;
    while (outer !== undefined) {
      const at = bodyOf(this.cx.tables.arenas, this.cx.tables.arenas.instanceOf(outer));
      declared = at.declared;
      owner = at.owner;
      outer = at.closure !== undefined ? at.closure.parent : undefined;
    }
    return declared ?? (owner !== undefined && owner === this.state.enclosing?.type ? this.st.self!.type : owner);
  }

  // A variable's type where something narrowed it: a captured one as it was where the closure
  // was made.
  narrowed(this: Mut<this>, lId: LocalId): Type | undefined {
    const outside = this.outsideOf(lId);
    const known = this.factOf(bindingKey(lId));
    if (known !== undefined) return known;
    if (outside === undefined || outside === "this" || this.state.outer === undefined) return undefined;
    return !this.outerChecker().reassigned(outside) ? this.outerChecker().narrowed(outside) : undefined;
  }

  // A closure's body reads a variable it captures through a binding of its own, standing
  // for it.
  capture(this: Mut<this>, fromId: LocalId, at: Ref<Expr | ObjectProp> | undefined): LocalId {
    let alias = this.captureOf(fromId);
    if (alias === undefined) {
      const name = this.cx.localOf(fromId).name;
      const type = this.cx.localOf(fromId).type;
      const made = this.cx.tables.arenas.addLocal({ name, type, mutable: false, param: false, id: this.cx.nextLocal++ }).localId;
      this.state.depths.set(made, 0);
      let inst = this.instance();
      if (inst.captures !== undefined) inst.captures.set(made, fromId);
      if (this.cx.tables.nestedBindings.has(fromId)) this.cx.tables.nestedBindings.add(made);
      alias = made;
    }
    if (at !== undefined) this.noteCaptureUse(alias, at);
    return alias;
  }
  // The binding a closure reads `from` through, when it has made one.
  private captureOf(from: LocalId | "this"): LocalId | undefined {
    if (this.held().captures === undefined) return undefined;
    for (const [alias, l] of this.held().captures!) if (l === from) return alias;
    return undefined;
  }
  // Where a closure first uses what one of its bindings captures.
  private noteCaptureUse(this: Mut<this>, alias: LocalId, at: Ref<Expr | ObjectProp>): void {
    let inst = this.instance();
    if (inst.captureUses === undefined || inst.captureUses.has(alias)) return;
    inst.captureUses.set(alias, useOf(at));
  }
}

// The `this` a body sees: a closure's is that of the function it is written in.
export function selfOf(arenas: Ref<Arenas>, f: Ref<Body>): Body["self"] {
  if (f.closure !== undefined) return selfOf(arenas, bodyOf(arenas, arenas.instanceOf(f.closure.parent)));
  if (f.self === undefined) return undefined;
  return f.self.owned !== undefined ? { type: f.self.type, constructor: f.self.constructor, mutable: f.self.mutable, owned: f.self.owned } : { type: f.self.type, constructor: f.self.constructor, mutable: f.self.mutable };
}

// Stands for the base in a derived constructor's unset fields until `super(...)` runs.
const SUPER = "super()";

// What a returned reference borrows from: a parameter, by index, or `this`.
export type Origin = usize | "this";

function hasBody(f: Ref<Declared>): f is Func {
  return f.body !== undefined;
}

// An abstract class a type holds as a value, not one embedded as a concrete class's base.
function abstractPart(typing: Ref<Typing>, t: Type): ClassType | undefined {
  let bases = new TypeSet<Type>();
  let found: ClassType | undefined = undefined;
  typing.holdsPart(t, (u) => {
    if (typeof u === "string") return false;
    const r = typing.rec(u);
    if (r.kind !== "class") return false;
    if (r.base !== undefined) bases.add(r.base);
    if (r.abstract === true && !bases.has(u)) found = u as ClassType;
    return found !== undefined;
  }, true);
  return found;
}

// Where a compiled instance reaches one that isn't compiled: the expression's span and the name
// it called by, the instance, and how it got there.
type Reach = { start: usize; end: usize; named: string | undefined; target: InstanceId; through: string };

function reachAt(at: Ref<Expr>, target: InstanceId, through: string): Reach {
  let named: string | undefined = undefined;
  if (at.kind === "call" || at.kind === "new") named = calledName(at.callee);
  return { start: at.start, end: at.end, named, target, through };
}

// A net under the rules that decide what is compiled: no compiled function calls, and no
// compiled Dyn's table holds, an instance that isn't compiled. Only a value of an abstract
// class's own type, which escaped where no rule saw it, could reach one.
// Where the first of a declaration's decorators is written, if it has one.
function firstSpan(xs: Ref<Expr[] | undefined>): { start: usize; end: usize } | undefined {
  if (xs === undefined || xs.length === 0) return undefined;
  return { start: xs[0]!.start, end: xs[0]!.end };
}

// Whether a written type names `name` with no type arguments' say: `T` or `T<...>`.
function refNamed(t: Ref<TypeNode | undefined>, name: string): boolean {
  return t !== undefined && t.kind === "ref" && t.name === name;
}

function cloneParams(ps: Ref<Param[]>): Param[] {
  let out: Param[] = [];
  for (const p of ps) out.push(cloneParam(p));
  return out;
}

// The class an `extends` names, written plainly or with type arguments.
function extendedName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "instantiation") return identName(e.expr);
  return undefined;
}

function identName(e: Ref<Expr>): string | undefined {
  return e.kind === "ident" ? e.name : undefined;
}

// What a generator's `next()` gives, as the frame of a `for await` over one awaits it: a boxed
// one's lent promise, or another's promise.
function nextOf(typing: Mut<Typing>, held: Type): Type {
  const yields = typing.yieldsOf(held, true)!;
  return typing.nextResult(yields);
}

function lentNext(typing: Mut<Typing>, held: Type): Type {
  const next = nextOf(typing, held);
  return typing.lentPromise(next);
}

function promisedNext(typing: Mut<Typing>, held: Type): Type {
  const next = nextOf(typing, held);
  return typing.promiseInterface(next);
}

// What a reference refers to, or the type itself.
function heldThrough(typing: Ref<Typing>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = typing.rec(t);
  return r.kind === "ref" ? r.to : t;
}

// Whether a type is a JsValue.
function isJs(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  return r.kind === "block" && r.which === "JsValue";
}

function holdsJs(typing: Ref<Typing>, t: Type): boolean {
  return typing.holdsPart(t, (u) => isJs(typing, u), true);
}

// Whether an instance is checked and never compiled: a template's, one made for an abstract
// class, or a closure of either.
function checkedOnly(tables: Ref<Tables>, i: Ref<Instance>): boolean {
  const b = bodyOf(tables.arenas, i);
  if (b.template === true) return true;
  for (const t of i.bindings.values()) if (abstractPart(tables.typing, t) !== undefined) return true;
  return b.closure !== undefined && checkedOnly(tables, tables.arenas.instanceOf(b.closure!.parent));
}

// The span that starts first, the earlier one where two start together.
function earliestOf(spans: Ref<Expr[]>): { start: usize; end: usize } | undefined {
  let first: { start: usize; end: usize } | undefined = undefined;
  for (const e of spans) if (first === undefined || e.start < first.start) first = { start: e.start, end: e.end };
  return first;
}

// The type an argument crosses into JS as: the stored callable a callback meets, or its own.
function crossingType(typing: Ref<Typing>, i: Ref<Instance>, a: Ref<Expr>): Type {
  const to = i.coercions.get(a);
  return to !== undefined && typing.holdsPart(to, (u) => typeof u !== "string" && typing.kindOf(u) === "dyn") ? to : i.types.get(a)!;
}

function calledName(callee: Ref<Expr>): string | undefined {
  if (callee.kind === "ident" || callee.kind === "member") return callee.name;
  return undefined;
}

/** @throws {CompileError} */
export function unreached(typing: Ref<Typing>, equalities: Ref<Tables["equalities"]>, arenas: Ref<Arenas>, compiled: Ref<InstanceId[]>, dropped: (i: Ref<Instance>) => boolean) {
  for (const each of compiled) {
    const i = arenas.instanceOf(each);
    let hit: Reach | undefined = undefined;
    for (const [at, target] of i.calls) if (hit === undefined && dropped(arenas.instanceOf(target))) hit = { start: at.start, end: at.end, named: at.callee?.name, target, through: "" };
    for (const [at, target] of i.setters) if (hit === undefined && dropped(arenas.instanceOf(target))) hit = reachAt(at, target, "");
    if (i.dyns !== undefined) {
      for (const at of i.dyns.keys()) {
        const table = i.dyns.get(at)!;
        let targets: InstanceId[] = [];
        for (const t of table.methods) if (t !== undefined) targets.push(t);
        for (const t of table.fields) if (t !== undefined) targets.push(t);
        if (table.setters !== undefined) for (const t of table.setters) if (t !== undefined) targets.push(t);
        if (table.clone !== undefined && table.clone !== "copy") targets.push(table.clone);
        for (const t of targets) if (hit === undefined && dropped(arenas.instanceOf(t))) hit = reachAt(at, t, " through a 'Dyn'");
      }
    }
    // A comparison of values runs each class's `equals` it reaches, through objects and unions.
    for (const [e] of i.types) {
      if (hit !== undefined) break;
      if (e.kind !== "binary" || (e.op !== "===" && e.op !== "!==" && e.op !== "==" && e.op !== "!=")) continue;
      const left = comparedBy(typing, equalities, i.types.getById(e.left!), new TypeSet<Type>());
      const right = comparedBy(typing, equalities, i.types.getById(e.right!), new TypeSet<Type>());
      for (const t of left) if (hit === undefined && dropped(arenas.instanceOf(t))) hit = { start: e.start, end: e.end, named: undefined, target: t, through: " to compare them" };
      for (const t of right) if (hit === undefined && dropped(arenas.instanceOf(t))) hit = { start: e.start, end: e.end, named: undefined, target: t, through: " to compare them" };
    }
    if (hit === undefined) continue;
    const target = arenas.instanceOf(hit.target);
    const body = bodyOf(arenas, target);
    let abstract = body.abstract === true ? body.owner : undefined;
    if (abstract === undefined) for (const t of target.bindings.values()) if (abstract === undefined) abstract = abstractPart(typing, t);
    if (abstract === undefined) abstract = body.declared;
    if (abstract === undefined) abstract = body.owner;
    const root = bodyOf(arenas, arenas.instanceOf(closureRoot(arenas, i.id)));
    const member = (root.owner !== undefined ? root.name.slice((typing.rec(root.owner).name.length + 1) as i64) : root.name).replace(/#.*$/, "");
    // The name the call wrote, rather than the prelude function it may run.
    const named = hit.named !== undefined ? hit.named : body.name.replace(/#.*$/, "");
    throw new CompileError("E0701", `a value of the abstract class '${abstract === undefined ? "undefined" : typing.rec(abstract).name}' can't reach '${named}'${hit.through} here yet; pass a subclass's value instead, or give '${member}' to each subclass`, hit.start, hit.end);
  }
}

// Each `equals` a comparison of two values runs, as codegen finds them: a class's own stops the
// search, and otherwise its base and fields, an object's fields and a union's members compare.
function comparedBy(typing: Ref<Typing>, equalities: Ref<Tables["equalities"]>, t: Type | undefined, seen: Mut<TypeSet<Type>>): InstanceId[] {
  let out: InstanceId[] = [];
  comparedInto(typing, equalities, t, seen, out);
  return out;
}

function comparedInto(typing: Ref<Typing>, equalities: Ref<Tables["equalities"]>, t: Type | undefined, seen: Mut<TypeSet<Type>>, out: Mut<InstanceId[]>): void {
  if (t === undefined || typeof t === "string" || seen.has(t)) return;
  seen.add(t);
  const r = typing.rec(t);
  if (r.kind === "ref") {
    comparedInto(typing, equalities, r.to, seen, out);
    return;
  }
  if (r.kind === "class") {
    const own = equalities.get(t as ClassType);
    if (own !== undefined) {
      out.push(own);
      return;
    }
    comparedInto(typing, equalities, r.base, seen, out);
    for (const f of r.fields) comparedInto(typing, equalities, f.type, seen, out);
    return;
  }
  if (r.kind === "union") for (const u of r.members) comparedInto(typing, equalities, u, seen, out);
  if (r.kind === "object") for (const f of r.fields) comparedInto(typing, equalities, f.type, seen, out);
}

function closureRoot(arenas: Ref<Arenas>, i: InstanceId): InstanceId {
  const closure = bodyOf(arenas, arenas.instanceOf(i)).closure;
  return closure !== undefined ? closureRoot(arenas, closure.parent) : i;
}

// The key `Checker.lentBy` holds a lender under: a function, its set of only-called parameters,
// and what an instance spells to that set. The first two hold no `;`, so no two keys collide.
function lenderKey(body: BodyId, spelled: string, key: string): string {
  return `${body};${spelled};${key}`;
}

// Whether reading a place runs nothing: a variable, `this`, or fields and elements of one at an
// index that is a variable or a literal.
function quietPlace(x: Ref<Expr>): boolean {
  if (x.kind === "ident" || x.kind === "this") return true;
  if (x.kind === "member") return !x.optional && quietPlace(x.object);
  if (x.kind !== "index" || x.optional) return false;
  const i: Ref<Expr> = x.index;
  return (i.kind === "ident" || i.kind === "int" || i.kind === "string") && quietPlace(x.object);
}
