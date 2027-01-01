import { separatePrivateNames } from "./classes.fsh";
import { type Tables } from "./compilation.fsh";
import { catalogued, CompileError, named } from "./diag.fsh";
import { stdFor } from "./std.fsh";
import type {
  Declarator,
  Expr,
  Func as Declared,
  Param,
  Pattern,
  PatternProp,
  PropertyName,
  Span,
  Stmt,
  TypeNode,
  TypeParam,
  type JsName,
} from "./parser.fsh";
import {
  nextId,
  NodeMap,
  NodeSet,
  Rewrites,
  walk,
  walkWhile,
  type Ids,
  holdsNode,
} from "./nodes.fsh";
import {
  cloneExpr,
  cloneParam,
  cloneStmt,
  cloneStmts,
  cloneTypeNode,
  cloneTypeParam,
  rebuiltStmts,
} from "./rebuild.fsh";
import { patternNames } from "./flow.fsh";
import { made } from "./match.fsh";
import { partOf } from "./places.fsh";
import { toldBy, type Facts } from "./narrow.fsh";
import { type RegistryHost } from "./registry.fsh";
import { lowerDefaults } from "./defaults.fsh";
import { lowerThisParams } from "./thisparams.fsh";
import {
  readsFrom,
  TypeMap,
  type InterfaceType,
  type ObjectType,
  type FutureType,
  type GeneratorType,
  type ClosureType,
  type FunctionType,
  type Integer,
  type Numeric,
  type Type,
  type Typing,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import {
  hoistLocals,
  lowerClassExpressions,
  lowerClassFactories,
  lowerObjectMethods,
} from "./locals.fsh";
import { localKeys, lowerKeys, topKeys } from "./keys.fsh";
import { lowerOverloads } from "./overloads.fsh";
import {
  lowerRouterClients,
  routeTables,
  writtenNames,
} from "./routeclient.fsh";
import {
  type BodyId,
  type InstanceId,
  type LocalId,
  type Body,
  type Instance,
  type Local,
  type Raise,
} from "./arenas.fsh";
import {
  ContextState,
  ExpressionsState,
  type Context,
  type Standing,
} from "./context.fsh";

// What the body checker and its parts share: the hosts they are views over, a body's state while
// it is checked, and the helpers its statements use.

// What the body checker's parts reach on the checker of the whole program.
export interface CheckerHost extends RegistryHost {
  broken: NodeSet<Stmt>;
  byName: Map<string, BodyId>;
  candidates: Map<LocalId, Declarator>;
  closureBodies: TypeMap<ClosureType, InstanceId>;
  continued: NodeSet<Stmt>;
  demands: NodeMap<Declarator, Numeric>;
  reduceCandidates: Map<LocalId, usize>;
  reduceDemands: Map<usize, Numeric>;
  firstTypes: Map<usize, Type>;
  exhaustive: NodeSet<Stmt>;
  tryCallees: [CompileError, BodyId[]][];
  bodyErrors: CompileError[];
  bodyCauses: [CompileError, CompileError][];
}

// What the body checker's parts reach on the body checker they are views over: its state, the
// methods they share and those a part re-enters the other through.
export interface BodyHost<X extends CheckerHost> extends Context {
  cx: Mut<X>;
  state: Mut<BodyState>;
  // What the body a closure is written in knows of one of its bindings.
  outerNarrowed(this: Mut<this>, lId: LocalId): Type | undefined;
  // Forgets where narrowings were lost whose scope has ended.
  lostWith(this: Mut<this>): void;
  // The body being checked.
  f(): Ref<Body>;
  // What a call of a function with a type predicate or an assertion proves, as narrowing reads it.
  /** @throws {CompileError} */
  predicate(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
  ): { index: usize; type: Type | undefined; asserts: boolean } | undefined;
  jumps(this: Mut<this>): Mut<Instance["jumps"]>;
  markUnreached(this: Mut<this>, s: Ref<Stmt>): void;
  recordIterator(this: Mut<this>, s: Ref<Stmt>, call: Expr): void;
  // The binding outside a closure that one of its locals captures.
  outsideOf(l: LocalId): LocalId | "this" | undefined;
  // The variable a binding of this body, or of one around it, stands for, where it is declared.
  originOf(this: Mut<this>, l: LocalId): LocalId;
  // A statement of the body itself, where a constructor's field assignments and its `super`
  // call are tracked.
  /** @throws {CompileError} */
  topStatement(this: Mut<this>, s: Ref<Stmt>): Facts | undefined;
  pushScope(this: Mut<this>, scope: Map<string, LocalId>): void;
  popScope(this: Mut<this>): void;
  // Whether the check goes on past a statement that failed with `e`, as one in a pass that is to be
  // thrown away does, so one pass finds what every closure has the next one assume.
  goesOn(
    this: Mut<this>,
    s: Ref<Stmt>,
    e: Ref<CompileError>,
    from: Ref<Standing>,
  ): boolean;
  recordBodyError(this: Mut<this>, e: Ref<CompileError>): boolean;
  bindFailed(this: Mut<this>, s: Ref<Stmt>): void;
  // The bindings the innermost scope holds.
  innerLocals(): LocalId[];
  narrowableId(this: Mut<this>, lId: LocalId): boolean;
  // Forgets, before a loop, what is known of the bindings it assigns, since a later iteration
  // could reach any read in it with another member.
  forgetLoop(this: Mut<this>, loop: Ref<Stmt>): void;
  // Nested functions go right after the declarations of the variables they use, as early as
  // that allows, so a call before a function's own statement still finds it, as JavaScript's
  // hoisting does. A function using another goes after it.
  hoist(this: Mut<this>, list: Mut<Stmt[]>): void;
  // A `using` declaration's own rules, checked before its value is: it binds one plain name, to a
  // value given where it is declared. `usingBound` holds the rule on that value's type; the move
  // check (`use` in `src/moves.fsh`), `closure` here and `changesLocal` in `src/values.fsh` keep
  // the binding where it is.
  /** @throws {CompileError} */
  usingDeclared(
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
  ): void;
  // A `using` binding just declared holds an instance of a class with a disposer, which runs
  // where the binding's scope ends, and is marked as never leaving that scope.
  /** @throws {CompileError} */
  usingBound(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    name: string,
    value: Ref<Expr>,
  ): void;
  // `let x: T` declares a variable that holds nothing until assigned; the moves check refuses
  // every use before that, as TypeScript's definite assignment does.
  /** @throws {CompileError} */
  unassigned(
    this: Mut<this>,
    s: Ref<Stmt>,
    d: Ref<Declarator>,
    name: string,
  ): undefined;
  partIdent(this: Mut<this>, name: string, at: Ref<Span>): Expr;
  // `let a = 1, b = a` is a declaration per name, in order, each seeing those before it. A
  // `for` head's go in a block around the loop, which scopes them as the head does.
  /** @throws {CompileError} */
  separate(this: Mut<this>, list: Mut<Stmt[]>): void;
  pausesApart(this: Mut<this>, list: Mut<Stmt[]>): void;
  /** @throws {CompileError} */
  earlySettled(this: Mut<this>, list: Mut<Stmt[]>, i: usize): boolean;
  /** @throws {CompileError} */
  pipeApart(this: Mut<this>, list: Mut<Stmt[]>, i: usize): boolean;
  // Checks a list of statements in order. What an `if` that leaves early proves holds for
  // the statements after it, and so does what an assignment sets. Gives the type each binding
  // the list writes has at its end.
  /** @throws {CompileError} */
  statements(
    this: Mut<this>,
    owner: usize,
    field: string,
    given: Ref<Stmt[]>,
    top: boolean,
  ): Facts;
  // A declaration's type: as written, or as a later use demanded, or as the target its
  // destructured part goes to.
  /** @throws {CompileError} */
  declaredType(
    this: Mut<this>,
    s: Ref<Stmt>,
    d: Ref<Declarator>,
  ): Type | undefined;
  // `const { a, b: c = 1, ...rest } = v` and `const [x, , y = 0] = v`: the value goes to a
  // variable named for the pattern, and each name becomes a declaration of its part after it,
  // in the list being checked, so the names own the parts as Rust's `let` does. A nested
  // pattern is a declaration of its own, destructured in turn. A default is taken when its
  // part is null.
  /** @throws {CompileError} */
  destructured(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): undefined;
  // `for (const [k, v] of pairs)` and `for (const { x, y } of points)`: the element goes to a
  // variable named for the pattern, and each name becomes a `const` of its part at the top of
  // the body. A part of a borrowed element is borrowed, or copied when it copies.
  // `for (const x of t)` over a tuple reads each position in turn, as a counted loop over its
  // length choosing `t[0]`, `t[1]` and so on: each element is a copy when they all copy, typed
  // as their union, or lent when they share one type that doesn't. A union of references to
  // different types can't be held, so those are refused.
  /** @throws {CompileError} */
  tupleLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    tuple: ObjectType,
  ): Stmt;
  /** @throws {CompileError} */
  loopPattern(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): Stmt;
  // A name a loop's pattern binds: its part of the element, borrowed when the element is.
  /** @throws {CompileError} */
  loopPart(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
  ): undefined;
  // What holds after branches for the bindings they write: each one's types at the ends of the
  // branches that reach their end, joined. A binding a branch leaves alone has there what the
  // branch's condition proved, or what held before.
  joined(
    this: Mut<this>,
    after: Facts | undefined,
    entry: Ref<Facts[]>,
    branches: Ref<[boolean, Facts, Facts][]>,
  ): Facts | undefined;
  // A variable given a whole value holds one of its declared members the value can be.
  settles(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): Facts | undefined;
  // Facts proven before a statement that carry past it, less any it gave another member.
  current(proven: Facts, mark: usize): Facts;
  fallingFacts(proven: Facts, mark: usize, ends: Ref<Facts>): Facts;
  /** @throws {CompileError} */
  statement(this: Mut<this>, written: Ref<Stmt>): Facts | undefined;
  /** @throws {CompileError} */
  ifStatement(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "if" }>>,
  ): Facts | undefined;
  /** @throws {CompileError} */
  statementOf(this: Mut<this>, s: Ref<Stmt>): Facts | undefined;
  // `for await`: an async generator gives each value it yields, as a generator's loop does, and
  // a Channel each value it receives until it is closed and drained.
  /** @throws {CompileError} */
  awaitLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    name: string,
    mutable: boolean,
    through: Type,
    object: Type,
  ): void;
  /** @throws {CompileError} */
  fieldAssignment(
    this: Mut<this>,
    s: Ref<Stmt>,
  ): Extract<Expr, { kind: "member" }> | undefined;
  /** @throws {CompileError} */
  // A loop, switch, label or match arm the statements checked until `leaveTarget` are inside.
  enterTarget(this: Mut<this>, target: Target): void;
  leaveTarget(this: Mut<this>): Target;
  // A list in a scope of its own, with what `proven` says holding while it is checked.
  /** @throws {CompileError} */
  scopedAssuming(
    this: Mut<this>,
    proven: Ref<Facts>,
    owner: usize,
    field: string,
    stmts: Ref<Stmt[]>,
  ): Facts;
  /** @throws {CompileError} */
  jumpTarget(this: Mut<this>, s: Ref<Jump>): Stmt;
  // Whether control never reaches the end of these statements, leaving by `return`, `break`
  // or `continue`.
  // Whether a check made here rules out what a variable or field holds, which the narrowing
  // marks by giving it the type `never`.
  ruledOut(): boolean;
  leaves(stmts: Ref<Stmt[]>): boolean;
  /** @throws {CompileError} */
  scoped(
    this: Mut<this>,
    owner: usize,
    field: string,
    stmts: Ref<Stmt[]>,
  ): Facts;
  /** @throws {CompileError} */
  declare(
    this: Mut<this>,
    name: string,
    type: Type,
    mutable: boolean,
    param: boolean,
    node: Stmt | Param | Expr,
    constAt: usize | undefined,
    at: usize | undefined,
  ): void;
  // A generic function written in a body, or a generic arrow a const holds, is a generic
  // function of its own, instantiated per call, taking what it uses of the body around it.
  /** @throws {CompileError} */
  lift(
    this: Mut<this>,
    s: Ref<Stmt>,
    name: string,
    fn: Func,
    overloaded: boolean,
  ): undefined;
  /** @throws {CompileError} */
  liftGroup(this: Mut<this>, s: Ref<Stmt>): undefined;
  /** @throws {CompileError} */
  liftSignature(this: Mut<this>, s: Ref<Stmt>, fn: Func): undefined;
  /** @throws {CompileError} */
  thrownAt(
    this: Mut<this>,
    at: Expr | Stmt,
    span: { start: usize; end: usize },
    thrownValue: Ref<Expr>,
  ): void;
  // Records what `at` raises and what that becomes. A build that keeps nothing for a later reader
  // stores it by id: nothing there reads the node but the error that points at a closure's first
  // raise it lets out, which `raisedAt` keeps.
  /** @throws {CompileError} */
  raised(
    this: Mut<this>,
    at: Expr | Stmt,
    raise: Raise,
    caught?: boolean,
  ): void;
  // `site` raises the error, written at `span`; `throwing` when it is a `throw`.
  /** @throws {CompileError} */
  raiseAt(
    this: Mut<this>,
    at: Expr | Stmt,
    span: { start: usize; end: usize },
    type: Type,
    what: string,
    throwing: boolean,
  ): void;
  // What a loop over a collection gives for one of its members: the member when it copies, else a
  // reference to it.
  lentElement(this: Mut<this>, t: Type): Type;
  // Whether an expression gives a reference.
  givesRef(this: Mut<this>, x: Ref<Expr>): boolean;
}

// A change a nested function makes to what it captures: the variable's name, the path inside it, and
// whether it may leave another member there. One assumed only has what was known there forgotten.
// `at` is where a closure makes one that a check outside it doesn't survive.
export type OwnChange = {
  name: string;
  path: string;
  whole: boolean;
  assumed?: boolean;
  at?: Span;
};

// A narrowed binding or field path that stopped being narrowed: which of the facts held it, and
// where.
export type Lost = Span & { key: string; level: usize };

// A variable a statement reads from a copy made before its pause, `pause` in the messages, which
// gives the variable another value: what changes the one it holds, written from `start` to `end`,
// would be lost.
export type CopiedEarly = {
  of: LocalId;
  name: string;
  pause: string;
  start: usize;
  end: usize;
};

// What one body's check keeps while it runs. Its checker is a view over it and the Checker,
// made where it is used, and a closure's checker reaches the state of the body it is written
// in, and that body's expression state, through `outer` and `outerExprs`.
export type ReturnSite = {
  stmt: Stmt;
  value: Expr | undefined;
  type: Type;
  callable: Type | undefined;
};

export class BodyState {
  instanceId: InstanceId;
  // How many destructuring and `return` temporaries the body has named, which numbers them within it, so a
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
  // The nested functions of the statement lists checked so far that call one another, by each
  // one's statement, with the statements of its group, lifted together.
  groups = new Map<usize, Stmt[]>();
  // The variables copied before a pause that gives them another value.
  copiedEarly: CopiedEarly[] = [];
  generatorName: string;
  // Whether it is declared to yield `void`, which `yielded` holds as `undefined`.
  yieldsVoid: boolean;
  yielded: Type | undefined;
  // What `next(x)` sends, which a `yield` whose value is used gives.
  sends: Type | undefined;
  // What a generator declaring `Generator<T, R>` returns.
  returned: Type | undefined;
  // The interface a generator declares it yields or returns, as `Generator<Generator<i64>>` does:
  // it gives one type satisfying it, worked out from the body as a function's returned one is.
  yieldedTrait: InterfaceType | undefined;
  returnedTrait: InterfaceType | undefined;
  // An async function's declared `Promise<T>` says what it gives once awaited; its `return`s
  // give that, and calling it gives its own future, which runs nothing until awaited.
  future: FutureType | undefined;
  trait: InterfaceType | undefined;
  // A function returning a generic function type returns the one generic function it gives.
  family: FunctionType | undefined;
  inferred: Type | undefined;
  returnSites: ReturnSite[];
  // Where an unannotated nested function first called itself during return-type discovery.
  selfRecursed: Span | undefined;
  // How many statements with a `finally` enclose the code being checked, and those whose `finally`
  // blocks do, innermost last.
  finalizing: usize;
  finalizers: Finalizer[];
  // How many `yield`s have been checked so far.
  yields: usize;
  // The `await using` bindings whose scopes enclose the code being checked, innermost last.
  awaited: Awaited[];
  // This body's sight in the resolver's state, which holds the scopes its bindings are declared in.
  sight: usize;
  targets: Target[];
  // What the conditions guarding the code being checked prove, and what assignments set,
  // innermost last.
  facts: Facts[];
  lost: Lost[];
  // The changes this body makes to its captures, and once it calls itself, the captures and their
  // paths known to be narrower at such a call.
  ownChanges: OwnChange[];
  knownAtSelf: Set<string> | undefined;
  // The captures read as a check outside this closure narrowed them, and where the closure may give
  // each of its captures another member.
  trusted: Set<LocalId>;
  replacedAt: Map<LocalId, Span>;
  // The place a closure in this body changes that keeps the member it holds.
  keepsMember: usize | undefined;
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
  // Each read as a `number` of what a predicate, called at the node `call`, said is one.
  numberReads: { call: usize; at: usize }[];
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
  // Whether a statement here, or in a closure written here, failed in a pass that goes on only to
  // find what else the next one is to assume.
  stopped: boolean;
  // Why the first such statement of this body's own giving a value failed.
  gaveNone: CompileError | undefined;

  constructor(
    instanceId: InstanceId,
    outer: Mut<BodyState> | undefined,
    outerSt: Mut<ContextState> | undefined,
    outerExprs: Mut<ExpressionsState> | undefined,
  ) {
    this.instanceId = instanceId;
    this.outer = outer;
    this.outerSt = outerSt;
    this.outerExprs = outerExprs;
    this.declared = undefined;
    this.generatorType = undefined;
    this.generatorName = "";
    this.yieldsVoid = false;
    this.yielded = undefined;
    this.sends = undefined;
    this.returned = undefined;
    this.yieldedTrait = undefined;
    this.returnedTrait = undefined;
    this.future = undefined;
    this.trait = undefined;
    this.family = undefined;
    this.inferred = undefined;
    this.returnSites = [];
    this.selfRecursed = undefined;
    this.finalizing = 0;
    this.finalizers = [];
    this.yields = 0;
    this.awaited = [];
    this.sight = 0;
    this.targets = [];
    this.facts = [];
    this.lost = [];
    this.ownChanges = [];
    this.knownAtSelf = undefined;
    this.trusted = new Set<LocalId>();
    this.replacedAt = new Map<LocalId, Span>();
    this.keepsMember = undefined;
    this.written = [];
    this.closureAssigned = new Set<string>();
    this.nestedLent = new Set<LocalId>();
    this.closureChanged = new Set<string>();
    this.narrowReads = [];
    this.numberReads = [];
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
    this.stopped = false;
    this.gaveNone = undefined;
  }
}

// A function with a body; overload signatures and `declare function` are rejected first.
export type Func = Declared & { body: Stmt[] };

export type Jump = Extract<Stmt, { kind: "break" | "continue" }>;

// What a `break` or `continue` can name: a loop, a switch, or a labeled statement, whose
// `loop` is the loop it labels, if any. A match arm's block is where its `return`s go, with
// whether the match gives a value and what they gave.
// `stmt` and `loop` are stand-ins carrying the statement's id and span, which is all a jump
// records of where it goes.
export type Target = {
  stmt: Stmt;
  kind: "loop" | "switch" | "label" | "arm";
  label?: string;
  loop?: Stmt;
  facts?: usize;
  wanted?: boolean;
  gives?: [Expr, Type][];
  // A loop in a `try` with a `catch`, which takes what its generator throws as it ends.
  ends?: boolean;
};

// A `finally` block: how many targets and handlers were open where it starts, which say what a jump or
// an error in it leaves, and whether a `yield` stops inside its `try`.
export type Finalizer = { targets: usize; handlers: usize; yields: boolean };

// The statements a destructuring assignment becomes: every part read, then every target written.
// Where the assignment ends, which each part's read is in use until.
export type Destructured = { reads: Stmt[]; writes: Stmt[]; until: usize };

// An `await using` binding whose scope encloses the code being checked: its name and local, where
// it is declared, and how many targets and `finally` blocks were open there, which say what a
// jump leaves and whether it does so from a place nothing can be awaited. `clears`: its class
// has a disposer too, which an awaited async one stands in for.
export type Awaited = {
  name: string;
  local: LocalId;
  clears: boolean;
  targets: usize;
  finalizing: usize;
  start: usize;
  end: usize;
};

// The variable saying whether an `await using` binding's disposer has been started, under a name
// no source can write.
export const startedName = (name: string): string => `disposal of ${name}`;

// The variable an error thrown through an `await using` binding's scope is caught in, under a
// name no source can write.
export const thrownName = (name: string): string => `error past ${name}`;

// Whether a statement awaits an `await using` binding's disposer unless it has been started,
// which only the checker writes: after the binding's scope, in the scope's handler, and before
// each way out of it.
export function endsAwaited(s: Ref<Stmt>): boolean {
  return (
    s.kind === "if" &&
    s.cond.kind === "unary" &&
    s.cond.op === "!" &&
    s.cond.operand.kind === "ident" &&
    s.cond.operand.name.startsWith(startedName(""))
  );
}

// A statement's stand-in as a jump's target: its id and span.
export function standIn(s: Ref<Stmt>): Stmt {
  return { id: s.id, kind: "empty", start: s.start, end: s.end };
}

// The names a statement of a list declares.
export function declaredNames(s: Ref<Stmt>): string[] {
  return s.kind === "let"
    ? s.declarations.flatMap((d) => patternNames(d.target))
    : s.kind === "function"
      ? [s.name]
      : [];
}

// Whether an expression reads a place: a variable, `this`, or a field or element of one.
export function readsPlace(e: Ref<Expr>): boolean {
  return (
    e.kind === "ident" ||
    e.kind === "this" ||
    ((e.kind === "member" || e.kind === "index") &&
      !e.optional &&
      readsPlace(e.object))
  );
}

// A path's root: what its fields and elements are read from.
export function pathRoot(start: Ref<Expr>): Ref<Expr> {
  let e = start;
  while (e.kind === "member" || e.kind === "index") e = objectOf(e);
  return e;
}

// What a field or element read reads from, or the expression itself.
// Each member is checked apart, since the two keep 'object' in different places.
export function objectOf(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "member") return e.object;
  if (e.kind === "index") return e.object;
  return e;
}

// An expression under the `!`s around it.
export function unwrapped(start: Ref<Expr>): Ref<Expr> {
  let e = start;
  while (e.kind === "nonNull") e = innerOf(e);
  return e;
}

// What a `!` applies to, or the expression itself.
export function innerOf(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "nonNull") return e.expr;
  return e;
}

// What a label labels, or the statement itself.
export function labeledOf(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "labeled") return s.body;
  return s;
}

// What a pattern with a default value binds, or the pattern itself.
export function defaultTarget(p: Ref<Pattern>): Ref<Pattern> {
  if (p.kind === "default") return p.target;
  return p;
}

// The statement a chain of labels names, as rewritten.
export function unlabeled(r: Ref<Rewrites>, s: Ref<Stmt>): Stmt {
  if (s.kind !== "labeled") return cloneStmt(s);
  const peeked = r.getStmt(s.body.id);
  if (peeked !== undefined) return unlabeled(r, peeked);
  return unlabeled(r, s.body);
}

// A `for` loop's initializer, when it is a declaration of several names.
export function severalInit(s: Ref<Stmt>): Stmt | undefined {
  // A `using` stays in its head, where it is refused.
  if (
    s.kind === "for" &&
    s.init !== undefined &&
    s.init.kind === "let" &&
    !isUsing(s.init.keyword) &&
    s.init.declarations.length > 1
  )
    return cloneStmt(s.init);
  return undefined;
}

// A `for` loop with its initializer taken out.
export function withoutInit(s: Ref<Stmt>): Stmt {
  if (s.kind === "for") return { ...s, init: undefined };
  return cloneStmt(s);
}

// Whether a declaration's keyword is `using` or `await using`, whose binding keeps its value to
// the end of its scope.
export const isUsing = (keyword: string): boolean =>
  keyword === "using" || keyword === "await using";

// A loop's head ends with each pass and never with a block the program wrote, so a `using`
// there has no scope to be disposed at the end of.
export function usingInHead(
  s: Ref<Extract<Stmt, { kind: "let" }>>,
): CompileError {
  return catalogued(
    "E0411",
    "bodies.usingInForHead",
    [s.keyword],
    s.start,
    s.start + s.keyword.length,
  );
}

// A pattern of names, holes and renames only, which a loop takes apart part by part.
export function namesOnly(
  p: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
): boolean {
  if (p.rest !== undefined) return false;
  if (p.kind === "array")
    return p.elements.every((x) => x === undefined || x.kind === "ident");
  return p.props.every((q) => q.value.kind === "ident");
}

// A loop's `let`, which is what its left side is once a loop's pattern is lowered.
/** @throws {CompileError} */
export function loopLet(
  left: Ref<Stmt | Pattern>,
): Ref<Extract<Stmt, { kind: "let" }>> {
  if (left.kind === "let") return left;
  throw unsupported("unsupported.loopsWhoseLeftSideIsntDeclaration", left);
}

// Array and object nodes from their parts, typed where they are made.
// An array literal or pattern with no elements yet, which are pushed into it.
export function arrayExprOf(
  id: usize,
  at: Ref<Span>,
): Extract<Expr, { kind: "array" }> {
  return { id, kind: "array", elements: [], start: at.start, end: at.end };
}

export function arrayPatternOf(
  id: usize,
  at: Ref<Span>,
): Extract<Pattern, { kind: "array" }> {
  return {
    id,
    kind: "array",
    elements: [],
    rest: undefined,
    start: at.start,
    end: at.end,
  };
}

// A declaration of one name.
export function letOf(
  id: usize,
  keyword: "let" | "const" | "var" | "using" | "await using",
  declarator: Declarator,
  at: Ref<Span>,
): Stmt {
  let made: Extract<Stmt, { kind: "let" }> = {
    id,
    kind: "let",
    keyword,
    declarations: [],
    start: at.start,
    end: at.end,
  };
  made.declarations.push(declarator);
  return made;
}

// A property's key as written, when it is a name.
export function keyText(key: Ref<PropertyName>): string {
  return typeof key === "string" ? key : "";
}

export function objectPattern(
  id: usize,
  props: PatternProp[],
  rest: Pattern | undefined,
  at: Ref<Span>,
): Pattern {
  return { id, kind: "object", props, rest, start: at.start, end: at.end };
}

// What the innermost of a list of facts that knows of `key` says of it.
export function factIn(facts: Ref<Facts[]>, key: string): Type | undefined {
  for (let i = facts.length; i > 0; i--) {
    const t = facts[i - 1]!.get(key);
    if (t !== undefined) return t;
  }
  return undefined;
}

// Copies to `out` which calls told of the value under `key`, as `facts` have it.
export function addTold(out: Mut<Facts>, key: string, facts: Ref<Facts>): void {
  if (!facts.has(key)) return;
  for (const [k, t] of facts) if (toldBy(key, k) !== undefined) out.set(k, t);
}

// The binding a fact's key names, which is its id as text.
export function keyId(key: string): LocalId {
  const n = parseInt(key);
  return (n !== undefined ? n : 0) as LocalId;
}

// The names a function's body uses that its parameters and its body's own top-level declarations
// don't give. A name declared only in an inner block may still mean an outer variable elsewhere,
// so it stays a use.
export function freeNames(
  params: Ref<Param[]>,
  body: Ref<Stmt[]>,
): Set<string> {
  let own = new Set<string>();
  for (const p of params) for (const n of patternNames(p.pattern)) own.add(n);
  for (const s of body) {
    if (s.kind === "let") {
      for (const d of s.declarations)
        for (const n of patternNames(d.target)) own.add(n);
    } else if (s.kind === "function") own.add(s.name);
  }
  let free = new Set<string>();
  for (const n of identifiers(body)) if (!own.has(n)) free.add(n);
  return free;
}

// Every name written in a piece of syntax.
export function identifiers(body: Ref<Stmt[]> | undefined): Set<string> {
  let found = new Set<string>();
  if (body === undefined) return found;
  walk({ of: "stmts", node: body }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident") found.add(n.node.name);
    if (n.of === "pattern" && n.node.kind === "ident") found.add(n.node.name);
    // A shorthand property `{ x }` reads `x` too.
    if (n.of === "objectProp" && n.node.kind === "shorthand")
      found.add(n.node.name);
  });
  return found;
}

// A pattern as written, roughly, naming the variable that holds the value it destructures.
export function patternText(p: Ref<Pattern>): string {
  if (p.kind === "ident") return p.name;
  if (p.kind === "default") return patternText(p.target);
  let parts: string[] = [];
  if (p.kind === "object") {
    for (const q of p.props)
      parts.push(
        q.value.kind === "ident" && q.value.name === q.key
          ? q.value.name
          : `${typeof q.key === "string" ? q.key : "[]"}: ${patternText(q.value)}`,
      );
    if (p.rest !== undefined) parts.push(`...${patternText(p.rest)}`);
    return `{ ${parts.join(", ")} }`;
  }
  if (p.kind === "array") {
    for (const e of p.elements)
      parts.push(e !== undefined ? patternText(e) : "");
    if (p.rest !== undefined) parts.push(`...${patternText(p.rest)}`);
    return `[${parts.join(", ")}]`;
  }
  return "_";
}

// Whether a loop owns what it goes over, because it or something it is read out of is made where it
// is read, as a field of an `Rc` is, and would be gone before the first pass. Anything else stays
// lent to the loop where it lives. A frame's layout and codegen both ask here, for what an `if` or a
// match binds names into as well.
export function loopOwns(
  tables: Mut<Tables>,
  id: InstanceId,
  given: Ref<Expr>,
): boolean {
  return readsMade(
    tables.typing,
    tables.arenas.instanceOf(id),
    tables.computed,
    tables.jsMembers,
    tables.jsStatics,
    tables.jsExports,
    tables.rewrites,
    given,
  );
}

// What `loopOwns` answers, for the move check, which holds the instance outside the arena.
export function readsMade(
  typing: Mut<Typing>,
  instance: Ref<Instance>,
  computed: Ref<NodeSet<Expr>>,
  jsMembers: Ref<NodeSet<Expr>>,
  jsStatics: Ref<NodeMap<Expr, JsName>>,
  jsExports: Ref<NodeMap<Expr, JsName>>,
  rewrites: Ref<Rewrites>,
  given: Ref<Expr>,
): boolean {
  let e: Ref<Expr> = given;
  while (true) {
    // What a reference points at lives where it points, wherever the reference came from.
    if (typing.kindOf(instance.types.get(e)) === "ref") return false;
    if (
      made(
        typing,
        instance.types,
        instance.coercions,
        instance.calls,
        instance.copiesOut,
        computed,
        jsMembers,
        jsStatics,
        jsExports,
        rewrites,
        cloneExpr(e),
      )
    )
      return true;
    if (e.kind === "index") e = partOf(e);
    else if (readsFrom(e).id === e.id) return false;
    else e = readsFrom(e);
  }
}

// The name of the function a statement declares, its own or an `export default`'s.
export function functionNamed(s: Ref<Stmt>): string | undefined {
  if (s.kind === "function") return s.name;
  if (s.kind === "exportDefault" && s.declaration !== undefined)
    return functionNamed(s.declaration!);
  return undefined;
}

// A copy of the function a statement declares.
export function functionCopy(s: Ref<Stmt>): Declared | undefined {
  if (s.kind === "function") {
    const copy = cloneStmt(s);
    return copy.kind === "function" ? copy : undefined;
  }
  if (s.kind === "exportDefault" && s.declaration !== undefined)
    return functionCopy(s.declaration!);
  return undefined;
}

// A program setting timers runs on the async runtime, as Node's does, so a sync `main` runs as
// an async one, its timers firing once it returns.
export function timersRunAsync(
  ids: Mut<Ids>,
  written: Mut<Stmt[]>,
  timerMains: Mut<Tables["timerMains"]>,
) {
  let main: Declared | undefined = undefined;
  let declared = new Set<string>();
  let decls = new Map<string, usize[]>();
  let roots: usize[] = [];
  for (let i: usize = 0; i < written.length; i++) {
    const s: Ref<Stmt> = written[i]!;
    const name = functionNamed(s);
    if (name !== undefined) {
      declared.add(name);
      let list = decls.get(name) ?? [];
      list.push(i);
      decls.set(name, list);
      if (main === undefined && name === "main") {
        main = functionCopy(s);
        roots.push(i);
      }
      continue;
    }
    if (s.kind === "class" && s.name !== undefined) {
      let list = decls.get(s.name) ?? [];
      list.push(i);
      decls.set(s.name, list);
      continue;
    }
    if (s.kind === "typeAlias" || s.kind === "interface" || s.kind === "enum")
      continue;
    roots.push(i);
  }
  if (main === undefined || main.async) return;
  let visited = new Set<usize>();
  let queue: usize[] = roots;
  let timers = false;
  while (queue.length > 0 && !timers) {
    const idx = queue.pop()!;
    if (visited.has(idx)) continue;
    visited.add(idx);
    const stmt: Ref<Stmt> = written[idx]!;
    walkWhile({ of: "stmt", node: stmt }, (n) => {
      if (timers) return false;
      if (
        n.of === "expr" &&
        n.node.kind === "call" &&
        n.node.callee.kind === "ident" &&
        ((TIMER_GLOBALS.has(n.node.callee.name) &&
          !declared.has(n.node.callee.name)) ||
          (n.node.callee.name.endsWith("__onExit") &&
            n.node.args.some(
              (a) => (a.kind === "arrow" || a.kind === "function") && a.async,
            )))
      ) {
        timers = true;
        return false;
      }
      if (n.of === "expr" && n.node.kind === "ident") {
        const targets = decls.get(n.node.name);
        if (targets !== undefined)
          for (const t of targets) if (!visited.has(t)) queue.push(t);
      }
      return true;
    });
  }
  if (!timers) return;
  let returnType: TypeNode | undefined = undefined;
  if (main.returnType !== undefined) {
    const returns = cloneTypeNode(main.returnType!);
    const start = returns.start;
    const end = returns.end;
    returnType = {
      id: nextId(ids),
      kind: "ref",
      name: "Promise",
      args: [returns],
      start,
      end,
    };
  }
  let rewrites = new Rewrites();
  timerMains.add(
    rewrites.replaceFunc(main, { ...main, async: true, returnType }),
  );
  rebuiltStmts(written, rewrites);
}

// A span's batch is sent by a timer std sets, so what begins one counts as setting a timer: the
// std:trace module's code calls it. `process.nextTick` is std:process's, named so once linked.
export const TIMER_GLOBALS = new Set([
  "setTimeout",
  "setInterval",
  "setImmediate",
  "queueMicrotask",
  "process:nextTick",
  "__traceBegin",
]);

// Every name the body of a function declares anywhere, as a variable, a function, a class or a
// parameter, and the type parameters it is generic over. Stops at nested function and class
// boundaries unless `deep` is true.
export function declaredIn(
  f: Ref<{ params: Param[]; typeParams?: TypeParam[] }>,
  body: Ref<Stmt[]>,
  deep: boolean = false,
): Set<string> {
  let names = new Set<string>();
  for (const p of f.params)
    for (const x of patternNames(p.pattern)) names.add(x);
  if (f.typeParams !== undefined)
    for (const p of f.typeParams) names.add(p.name);
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "let")
        for (const d of s.declarations)
          for (const x of patternNames(d.target)) names.add(x);
      if (s.kind === "function") {
        names.add(s.name);
        if (!deep) return false;
        for (const p of s.params)
          for (const x of patternNames(p.pattern)) names.add(x);
        for (const p of s.typeParams) names.add(p.name);
      }
      if (s.kind === "class") {
        if (s.name !== undefined) names.add(s.name);
        if (!deep) return false;
      }
    } else if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "function") {
        if (e.name !== undefined) names.add(e.name);
        if (!deep) return false;
        for (const p of e.params)
          for (const x of patternNames(p.pattern)) names.add(x);
        for (const p of e.typeParams) names.add(p.name);
      }
      if (e.kind === "arrow") {
        if (!deep) return false;
        for (const p of e.params)
          for (const x of patternNames(p.pattern)) names.add(x);
        for (const p of e.typeParams) names.add(p.name);
      }
      if (e.kind === "class") {
        if (e.name !== undefined) names.add(e.name);
        if (!deep) return false;
      }
    }
    return true;
  });
  return names;
}

// The arrow `lazy(() => ...)` is given, when `init` is that call of std's `lazy`, which no
// top-level function of the program's own named `lazy` hides.
export function lazyInit(
  program: Ref<Stmt[]>,
  init: Ref<Expr>,
): Extract<Expr, { kind: "arrow" }> | undefined {
  if (
    init.kind !== "call" ||
    init.callee.kind !== "ident" ||
    init.callee.name !== "lazy" ||
    init.args.length !== 1 ||
    init.typeArgs.length > 0
  )
    return undefined;
  const arrow: Ref<Expr> = init.args[0]!;
  if (arrow.kind !== "arrow") return undefined;
  for (const s of program) {
    if (s.kind === "function" && s.name === "lazy") return undefined;
    if (
      s.kind === "export" &&
      s.body.kind === "function" &&
      s.body.name === "lazy"
    )
      return undefined;
  }
  return cloneExpr(arrow) as Extract<Expr, { kind: "arrow" }>;
}

// An arrow held by a const, as the function declaration it amounts to.
export function arrowFunction(
  ids: Mut<Ids>,
  name: string,
  arrow: Extract<Expr, { kind: "arrow" }>,
  at: Ref<Span>,
): Func {
  let body: Stmt[] = [];
  if (Array.isArray(arrow.body)) body = arrow.body;
  else {
    const start = arrow.body.start;
    const end = arrow.body.end;
    body = [{ id: nextId(ids), kind: "return", value: arrow.body, start, end }];
  }
  const f: Func = {
    id: nextId(ids),
    kind: "function",
    name,
    async: arrow.async,
    generator: false,
    macro: false,
    typeParams: arrow.typeParams,
    params: arrow.params,
    returnType: arrow.returnType,
    throws: arrow.throws,
    body,
    start: at.start,
    end: at.end,
  };
  return f;
}

// Whether an expression is a function JavaScript names after where it is written: a declarator's
// value, a property's, a class field's or a plain name's assignment.
function nameable(e: Ref<Expr>): boolean {
  return e.kind === "arrow" || e.kind === "function";
}

// Function expressions, lowered before checking into the arrows they amount to, so they capture
// and are typed as arrows are. A named one calling itself needs a const to hold it: its uses of
// its name become the const's, and it calls itself as a nested function does.
/** @throws {CompileError} */
export function lowerFunctionExpressions(
  tables: Mut<Tables>,
  program: Mut<Stmt[]>,
) {
  let rewrites = new Rewrites();
  let failure: CompileError | undefined = undefined;
  let held = new Map<usize, string>();
  // A top-level const's arrow is a function of the program's already, calling itself by name.
  let top = new Set<usize>();
  for (const s of program) if (s.kind === "let") top.add(s.id);
  walk({ of: "stmts", node: program }, (n) => {
    if (failure !== undefined) return;
    if (n.of === "stmt" && n.node.kind === "let") {
      for (const d of n.node.declarations)
        if (
          d.target.kind === "ident" &&
          d.init !== undefined &&
          nameable(d.init)
        )
          tables.arrowNames.setId(d.init.id, d.target.name);
    } else if (
      n.of === "objectProp" &&
      n.node.kind === "property" &&
      typeof n.node.key === "string" &&
      nameable(n.node.value)
    )
      tables.arrowNames.setId(n.node.value.id, n.node.key);
    else if (
      n.of === "classMember" &&
      n.node.kind === "field" &&
      typeof n.node.name === "string" &&
      n.node.init !== undefined &&
      nameable(n.node.init)
    )
      tables.arrowNames.setId(n.node.init.id, n.node.name);
    else if (
      n.of === "expr" &&
      n.node.kind === "assign" &&
      n.node.op === "=" &&
      n.node.target.kind === "ident" &&
      nameable(n.node.value)
    )
      tables.arrowNames.setId(n.node.value.id, n.node.target.name);
    if (
      n.of === "stmt" &&
      n.node.kind === "let" &&
      n.node.keyword === "const"
    ) {
      for (const d of n.node.declarations) {
        if (d.target.kind !== "ident" || d.init === undefined) continue;
        if (d.init.kind === "function") held.set(d.init.id, d.target.name);
        // A const's arrow calling itself is a nested function of that name, as one declared is.
        else if (
          d.init.kind === "arrow" &&
          !d.init.async &&
          !top.has(n.node.id) &&
          callsItself(d.init, d.target.name)
        )
          tables.nestedFunctions.set(cloneExpr(d.init), d.target.name);
      }
      return;
    }
    if (n.of !== "expr" || n.node.kind !== "function") return;
    try {
      const e = n.node;
      if (e.generator)
        throw unsupported("unsupported.generatorFunctionExpressions", e);
      if (
        e.params.length > 0 &&
        e.params[0]!.pattern.kind === "ident" &&
        (e.params[0]!.pattern as Extract<Pattern, { kind: "ident" }>).name ===
          "this"
      )
        throw unsupported("unsupported.thisParameters", e.params[0]!);
      const own = ownThis(e.body);
      // TypeScript's noImplicitThis refuses it too; as an arrow it would read the `this` around it.
      if (own !== undefined)
        throw catalogued(
          "E0708",
          "bodies.functionExpressionThis",
          [],
          own.start,
          own.end,
        );
      // A function expression has its own `new.target`; lowering it to an arrow would inherit the
      // enclosing constructor's instead.
      const nt = ownNewTarget(e.body);
      if (nt !== undefined)
        throw catalogued(
          "E0407",
          "expr.newTargetOutside",
          [],
          nt.start,
          nt.end,
        );
      const name = e.name;
      if (name !== undefined) tables.arrowNames.setId(e.id, name);
      const holder = held.get(e.id);
      const recursive =
        name !== undefined && freeNames(e.params, e.body).has(name);
      if (recursive && holder === undefined)
        throw unsupported(
          "unsupported.namedFunctionExpressionsCallingThemselvesAnywhere",
          e,
        );
      if (recursive) {
        const declared = declaredIn(e, e.body, true);
        if (declared.has(name!) || declared.has(holder!))
          throw unsupported(
            "unsupported.namedFunctionExpressionsWhoseBodyDeclares",
            e,
          );
        walk({ of: "stmts", node: e.body }, (m) => {
          if (
            m.of === "expr" &&
            m.node.kind === "ident" &&
            m.node.name === name
          )
            rewrites.replace(m.node, { ...m.node, name: holder! });
        });
      }
      let params: Param[] = [];
      for (const p of e.params) params.push(cloneParam(p));
      let typeParams: TypeParam[] = [];
      for (const p of e.typeParams) typeParams.push(cloneTypeParam(p));
      const arrow: Expr = {
        id: 0,
        kind: "arrow",
        move: false,
        async: e.async,
        typeParams,
        params,
        returnType:
          e.returnType === undefined ? undefined : cloneTypeNode(e.returnType),
        body: cloneStmts(e.body),
        start: e.start,
        end: e.end,
      };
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
  for (const p of arrow.params)
    if (patternNames(p.pattern).includes(name)) return false;
  let named = false;
  walk({ of: "expr", node: arrow }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name)
      named = true;
  });
  return named;
}

// The first `this` a function's body reads as its own, outside the functions, classes and
// object methods inside it, which have their own.
export function ownThis(body: Ref<Stmt[]>): Span | undefined {
  let found: Span[] = [];
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (found.length > 0) return false;
    if (n.of === "expr" && n.node.kind === "this") {
      found.push({ start: n.node.start, end: n.node.end });
      return false;
    }
    if (
      n.of === "expr" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "objectProp" &&
      (n.node.kind === "method" ||
        n.node.kind === "get" ||
        n.node.kind === "set")
    )
      return false;
    return true;
  });
  return found.pop();
}

// The first `new.target` a function's body reads as its own (including inside arrows within it),
// outside nested functions, classes, and object methods, which have their own.
export function ownNewTarget(body: Ref<Stmt[]>): Span | undefined {
  let found: Span[] = [];
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (found.length > 0) return false;
    if (
      n.of === "expr" &&
      n.node.kind === "meta" &&
      n.node.name === "new.target"
    ) {
      found.push({ start: n.node.start, end: n.node.end });
      return false;
    }
    if (
      n.of === "expr" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class")
    )
      return false;
    if (
      n.of === "objectProp" &&
      (n.node.kind === "method" ||
        n.node.kind === "get" ||
        n.node.kind === "set")
    )
      return false;
    return true;
  });
  return found.pop();
}

// Comma expressions written as statements, a `for` loop's initializer included, lowered before
// checking into a block of one statement per part, run in order. One in a `for` loop's update is
// run part by part where the update is; one used as a value is refused while checking. The same
// walk turns each `<T>x` into the `x as T` it means, under its id, so nothing after meets the
// older form.
export function lowerSequenceStatements(
  tables: Mut<Tables>,
  program: Mut<Stmt[]>,
) {
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: program }, (n) => {
    if (n.of === "expr" && n.node.kind === "assertion") {
      const e = n.node;
      rewrites.replace(e, {
        id: e.id,
        kind: "as",
        expr: cloneExpr(e.expr),
        type: cloneTypeNode(e.type),
        start: e.start,
        end: e.end,
      });
      return;
    }
    if (
      n.of !== "stmt" ||
      n.node.kind !== "expr" ||
      n.node.expr.kind !== "sequence"
    )
      return;
    const s = n.node;
    let parts: Expr[] = [];
    sequenceParts(s.expr, parts);
    let body: Stmt[] = [];
    for (const part of parts)
      body.push({
        id: nextId(tables.ids),
        kind: "expr",
        expr: cloneExpr(part),
        start: part.start,
        end: part.end,
      });
    rewrites.replaceStmt(s, {
      id: 0,
      kind: "block",
      body,
      start: s.start,
      end: s.end,
    });
  });
  rebuiltStmts(program, rewrites);
}

// The parts of a comma expression in order, a parenthesized one inside it opened too.
export function sequenceParts(e: Ref<Expr>, out: Mut<Expr[]>): void {
  if (e.kind !== "sequence") out.push(cloneExpr(e));
  else for (const x of e.exprs) sequenceParts(x, out);
}

// The program as checking reads it: the written statements lowered, after std's.
/** @throws {CompileError} */
export function lowered(
  tables: Mut<Tables>,
  given: Stmt[],
  library: boolean,
): Stmt[] {
  let written = given;
  lowerClassExpressions(written);
  written = lowerClassFactories(tables.ids, written);
  // A macro applies only to a top-level declaration; the top-level ones are expanded already.
  // The first decorator found where no macro reaches, with why.
  let misplaced: { start: usize; end: usize; key: string }[] = [];
  walk({ of: "stmts", node: written }, (n) => {
    if (misplaced.length > 0) return;
    if (n.of === "stmt") {
      const s = n.node;
      if (
        s.kind === "function" ||
        s.kind === "typeAlias" ||
        s.kind === "interface" ||
        s.kind === "enum"
      ) {
        const at = firstSpan(s.decorators);
        if (at !== undefined)
          misplaced.push({
            start: at.start,
            end: at.end,
            key: "bodies.macroTopLevel",
          });
      }
    } else if (n.of === "classMember") {
      const m = n.node;
      // A member's decorator a top-level class's expansion didn't reach is on a class no macro runs on.
      if (
        m.kind !== "index" &&
        m.kind !== "staticBlock" &&
        m.decorators.length > 0
      )
        misplaced.push({
          start: m.decorators[0]!.start,
          end: m.decorators[0]!.end,
          key: "bodies.macroMemberTopLevel",
        });
    }
  });
  if (misplaced.length > 0)
    throw catalogued(
      "E1103",
      misplaced[0]!.key,
      [],
      misplaced[0]!.start,
      misplaced[0]!.end,
    );
  written = lowerOverloads(tables.ids, written);
  localKeys(written);
  tables.routeTable = routeTables(written);
  const shown = writtenNames(written, tables.files, tables.fileNames);
  written = lowerRouterClients(
    tables.ids,
    written,
    tables.topology === undefined ? undefined : tables.topology!.clone(),
    shown,
  );
  written = lowerObjectMethods(tables.ids, written);
  const hoisted = hoistLocals(tables, written).hoisted;
  written = [...written, ...hoisted];
  lowerKeys(written);
  tables.topKeys = topKeys(written);
  holdsNode({ of: "stmts", node: written }, (n) => {
    if (
      n.of === "classMember" &&
      n.node.kind === "get" &&
      typeof n.node.name === "string"
    )
      tables.getterNames.add(n.node.name);
    if (
      n.of === "objectProp" &&
      n.node.kind === "get" &&
      typeof n.node.key === "string"
    )
      tables.getterNames.add(n.node.key);
    return false;
  });
  lowerFunctionExpressions(tables, written);
  lowerSequenceStatements(tables, written);
  lowerThisParams(tables, written);
  lowerDefaults(tables, written);
  if (!library) timersRunAsync(tables.ids, written, tables.timerMains);
  let std = stdFor(tables, written);
  // std's classes name their iterators with `[Symbol.iterator]`, as a program's do.
  lowerKeys(std);
  let program = [...lowerOverloads(tables.ids, std), ...written];
  separatePrivateNames(program);
  return program;
}

// Stands for the base in a derived constructor's unset fields until `super(...)` runs.
export const SUPER = "super()";

// A net under the rules that decide what is compiled: no compiled function calls, and no
// compiled Dyn's table holds, an instance that isn't compiled. Only a value of an abstract
// class's own type, which escaped where no rule saw it, could reach one.
// Where the first of a declaration's decorators is written, if it has one.
export function firstSpan(
  xs: Ref<Expr[] | undefined>,
): { start: usize; end: usize } | undefined {
  if (xs === undefined || xs.length === 0) return undefined;
  return { start: xs[0]!.start, end: xs[0]!.end };
}

// Whether reading a place runs nothing: a variable, `this`, or fields and elements of one at an
// index that is a variable or a literal.
export function quietPlace(x: Ref<Expr>): boolean {
  if (x.kind === "ident" || x.kind === "this") return true;
  if (x.kind === "member") return !x.optional && quietPlace(x.object);
  if (x.kind !== "index" || x.optional) return false;
  const i: Ref<Expr> = x.index;
  return (
    (i.kind === "ident" || i.kind === "int" || i.kind === "string") &&
    quietPlace(x.object)
  );
}
