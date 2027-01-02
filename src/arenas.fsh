import type { BodyId, ClassId, InstanceId, LocalId, TreeId } from "./ids.fsh";
import type { LiteralValue, PatternInfo } from "./match.fsh";
import { NodeMap, NodeSet, SiteTable } from "./nodes.fsh";
import type {
  ClassNode,
  Expr,
  Id,
  JsName,
  ObjectProp,
  Param,
  Pattern,
  Span,
  Stmt,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import { cloneClassNode } from "./rebuild.fsh";
import type { RustName } from "./rust.fsh";
import type { Deprecation, Unstable } from "./docs.fsh";
import type {
  Access,
  ClassType,
  ClosureType,
  DynType,
  FunctionType,
  FutureType,
  GeneratorType,
  InterfaceType,
  Type,
  UnionType,
} from "./typing.fsh";

export type { BodyId, ClassId, InstanceId, LocalId, TreeId } from "./ids.fsh";

// The binding key under which a constructor's instance records the most-derived class being constructed.
export const NEW_TARGET = "new.target";

// The body an instance checks, from its compilation's arena.
export function bodyOf<A extends Lifetime>(
  arenas: Ref<Arenas, A>,
  instance: Ref<Instance>,
): Ref<Body, A> {
  const apart = instance.lowered;
  return apart !== undefined
    ? arenas.loweredOf(apart)
    : arenas.bodyOf(instance.body);
}

// Whether two instances are of one function as written, though each may have its own copy of the body.
export function sameFunction(
  arenas: Ref<Arenas>,
  a: InstanceId,
  b: InstanceId,
): boolean {
  const x = bodyOf(arenas, arenas.instanceOf(a));
  const y = bodyOf(arenas, arenas.instanceOf(b));
  return x.name === y.name && x.start === y.start;
}

// The statements of the body an instance checks.
export function statementsOf<A extends Lifetime>(
  arenas: Ref<Arenas, A>,
  instance: Ref<Instance>,
): Ref<Stmt[], A> {
  return arenas.treeOf(bodyOf(arenas, instance).tree);
}

// A compilation's instances, bodies, locals and classes, each kept where it is made and named by
// its id, which is how the others refer to it. Each instance and body sits alone in a slot of its
// own, so one can be taken out and put back without moving the rest of its arena.
export class Arenas {
  private instances: Instance[][] = [];
  private bodies: Body[][] = [];
  private lowered: Body[][] = [];
  // Each body's statements, which a generic class's instances share member by member, and where
  // a shared member's are by the member's node id.
  private trees: Stmt[][] = [];
  private treeAt = new Map<usize, TreeId>();
  private locals: Local[] = [];
  private classes: ClassInfo[] = [];
  // Each class's syntax, kept once however many classes are declared from it, as a generic
  // class's instances are, and where it is kept by the node's id.
  private classNodes: ClassNode[] = [];
  private classNodeAt = new Map<usize, usize>();

  // How many instances there are; their ids run from 1 to this.
  instanceCount(): usize {
    return this.instances.length;
  }

  bodyCount(): usize {
    return this.bodies.length;
  }

  classCount(): usize {
    return this.classes.length;
  }

  localCount(): usize {
    return this.locals.length;
  }

  instanceOf(id: InstanceId): Ref<Instance>;
  instanceOf(id: InstanceId | undefined): Ref<Instance> | undefined;
  instanceOf(id: InstanceId | undefined): Ref<Instance> | undefined {
    return id === undefined || id > this.instances.length
      ? undefined
      : this.instances[id - 1]![0];
  }

  bodyOf(id: BodyId): Ref<Body>;
  bodyOf(id: BodyId | undefined): Ref<Body> | undefined;
  bodyOf(id: BodyId | undefined): Ref<Body> | undefined {
    return id === undefined || id > this.bodies.length
      ? undefined
      : this.bodies[id - 1]![0];
  }

  // Takes an instance or a body out, leaving `by` in its place, so it can be lent beside the
  // arena it was kept in; giving it back the same way puts it in place again.
  swapInstance(this: Mut<this>, id: InstanceId, by: Instance): Instance {
    const out = this.instances[id - 1]!.pop()!;
    this.instances[id - 1]!.push(by);
    return out;
  }

  swapBody(this: Mut<this>, id: BodyId, by: Body): Body {
    const out = this.bodies[id - 1]!.pop()!;
    this.bodies[id - 1]!.push(by);
    return out;
  }

  treeOf(id: TreeId): Ref<Stmt[]> {
    return this.trees[id - 1]!;
  }

  treeMut(this: Mut<this>, id: TreeId): Mut<Stmt[]> {
    return this.trees[id - 1]!;
  }

  setTree(this: Mut<this>, id: TreeId, statements: Stmt[]): void {
    this.trees[id - 1] = statements;
  }

  // Takes a body's statements out, leaving none, so they can be read while the arena changes;
  // `setTree` puts them back.
  takeTree(this: Mut<this>, id: TreeId): Stmt[] {
    return this.trees[id - 1]!.splice(0);
  }

  // Whether a class member's statements are kept, for the next class declared from its node.
  holdsMember(member: usize): boolean {
    return this.treeAt.has(member);
  }

  private addTree(this: Mut<this>, statements: Stmt[]): TreeId {
    this.trees.push(statements);
    return this.trees.length as TreeId;
  }

  // A body as one instance's check lowered it, kept apart from the body every other instance
  // reads: where it is kept, counted from 1. It carries the body's own ids.
  addLowered(this: Mut<this>, body: Body, statements: Stmt[]): usize {
    let own = body;
    own.tree = this.addTree(statements);
    this.lowered.push([own]);
    return this.lowered.length;
  }

  loweredOf(at: usize): Ref<Body> {
    return this.lowered[at - 1]![0]!;
  }

  loweredCount(): usize {
    return this.lowered.length;
  }

  swapLowered(this: Mut<this>, at: usize, by: Body): Body {
    const out = this.lowered[at - 1]!.pop()!;
    this.lowered[at - 1]!.push(by);
    return out;
  }

  // Empties one, when its instance is checked again or is never compiled.
  dropLowered(this: Mut<this>, at: usize): void {
    this.setTree(this.lowered[at - 1]![0]!.tree, []);
  }

  // Empties each tree no concrete instance is compiled from, once nothing checks one again: a
  // generic body is compiled only through its instances, and a class's member only when something
  // calls it. Signatures stay, as a call is compiled from them.
  dropUncompiled(this: Mut<this>): void {
    let kept = new Set<TreeId>();
    for (let at: usize = 0; at < this.instances.length; at++) {
      const i: Ref<Instance> = this.instances[at]![0]!;
      if (i.concrete && i.retired !== true) kept.add(bodyOf(this, i).tree);
    }
    for (let at: usize = 0; at < this.trees.length; at++)
      if (!kept.has((at + 1) as TreeId)) this.trees[at] = [];
  }

  // Forgets the syntax classes were declared from, once checking has ended.
  dropClassNodes(this: Mut<this>): void {
    this.classNodes = [];
    this.classNodeAt = new Map<usize, usize>();
  }

  // An instance, a body, a local or a class to change in place.
  instanceMut(this: Mut<this>, id: InstanceId): Mut<Instance> {
    return this.instances[id - 1]![0]!;
  }

  // An instance's record replaced whole, as when it takes another instance's check.
  putInstance(this: Mut<this>, record: Instance): void {
    this.instances[record.id - 1]![0] = record;
  }

  localMut(this: Mut<this>, id: LocalId): Mut<Local> {
    return this.locals[id - 1]!;
  }

  bodyMut(this: Mut<this>, id: BodyId): Mut<Body> {
    return this.bodies[id - 1]![0]!;
  }

  classMut(this: Mut<this>, id: ClassId): Mut<ClassInfo> {
    return this.classes[id - 1]!;
  }

  localOf(id: LocalId): Ref<Local>;
  localOf(id: LocalId | undefined): Ref<Local> | undefined;
  localOf(id: LocalId | undefined): Ref<Local> | undefined {
    return id === undefined ? undefined : this.locals[id - 1];
  }

  classOf(id: ClassId): Ref<ClassInfo>;
  classOf(id: ClassId | undefined): Ref<ClassInfo> | undefined;
  classOf(id: ClassId | undefined): Ref<ClassInfo> | undefined {
    return id === undefined ? undefined : this.classes[id - 1];
  }

  addInstance(this: Mut<this>, instance: Omit<Instance, "id">): Mut<Instance> {
    this.instances.push([
      {
        id: (this.instances.length + 1) as InstanceId,
        ...instance,
      } as Instance,
    ]);
    return this.instances[this.instances.length - 1]![0]!;
  }

  addLocal(this: Mut<this>, local: Omit<Local, "localId">): Mut<Local> {
    this.locals.push({
      ...local,
      localId: (this.locals.length + 1) as LocalId,
    } as Local);
    return this.locals[this.locals.length - 1]!;
  }

  // A class declared from `node`, which is kept only if no class was declared from it before.
  addClass(
    this: Mut<this>,
    info: Omit<ClassInfo, "classId" | "nodeAt">,
    node: Ref<ClassNode>,
  ): Mut<ClassInfo> {
    let nodeAt = this.classNodeAt.get(node.id);
    if (nodeAt === undefined) {
      this.classNodes.push(cloneClassNode(node));
      nodeAt = this.classNodes.length;
      this.classNodeAt.set(node.id, nodeAt!);
    }
    this.classes.push({
      ...info,
      classId: (this.classes.length + 1) as ClassId,
      nodeAt: nodeAt!,
    } as ClassInfo);
    return this.classes[this.classes.length - 1]!;
  }

  // The syntax the class `id` was declared from.
  classNodeOf(id: ClassId): Ref<ClassNode> {
    return this.classNodes[this.classes[id - 1]!.nodeAt - 1]!;
  }

  // The syntax classes were declared from, each once, to change in place.
  classNodeCount(): usize {
    return this.classNodes.length;
  }

  classNodeAtPlace(at: usize): Ref<ClassNode> {
    return this.classNodes[at - 1]!;
  }

  classNodeMut(this: Mut<this>, at: usize): Mut<ClassNode> {
    return this.classNodes[at - 1]!;
  }

  // A body is often a function declaration the parser made, met again by every check that reaches
  // it, or a copy of one carrying the copied body's id, so it is added the first time it is met as
  // itself: a copy has a node id of its own. The arena keeps its own copy, and the body given is
  // numbered too, so meeting it again finds that copy.
  // `member` is the node id of the generic class's member it is of, whose statements are kept once:
  // those given are taken only when none are kept yet.
  addBody(
    this: Mut<this>,
    body: Omit<Body, "bodyId" | "tree"> & { bodyId?: BodyId; body: Stmt[] },
    member?: usize,
  ): Mut<Body> {
    const at = body.bodyId;
    if (
      at !== undefined &&
      at <= this.bodies.length &&
      this.bodies[at - 1]![0]!.id === body.id
    )
      return this.bodies[at - 1]![0]!;
    const bodyId = (this.bodies.length + 1) as BodyId;
    body.bodyId = bodyId;
    let tree = member === undefined ? undefined : this.treeAt.get(member);
    if (tree === undefined) {
      tree = this.addTree(body.body.splice(0));
      if (member !== undefined) this.treeAt.set(member, tree);
    }
    this.bodies.push([{ ...body, bodyId, tree, member }]);
    return this.bodies[this.bodies.length - 1]![0]!;
  }
}

// A local generic function's name stands for the function it was lifted to, `generic`. `id`
// numbers it in its check, naming its slot in the IR; `localId` names it in the compilation's arena.
// `using` marks one a `using` declaration made: it keeps its value to the end of its scope, so it
// is never assigned to, moved, or held by a closure.
export type Local = {
  name: string;
  type: Type;
  mutable: boolean;
  param: boolean;
  id: usize;
  localId: LocalId;
  generic?: BodyId;
  using?: boolean;
  constAt?: usize;
  at?: usize;
};

// The loop, `switch`, labeled statement or match arm a jump leaves, by its id and span: a copy of
// the statement would hold its whole body once for every `break` in it.
export type JumpTarget = Span & { id: usize };

// The error a call or `throw` raises, and the error type it becomes where it goes, wrapped first by
// a class's static `from` when that type doesn't take it.
export type Raise = {
  from: Type;
  to: Type;
  wrapper?: ClassType;
  param?: Type;
  via?: InstanceId;
};

// The tables a new instance starts with, each empty.
// `plain` says the build keeps nothing for a later reader, so `types` keeps only the sites its
// own passes look at, and `calls` and `coercions` only where each is written.
export function emptyTables(
  plain: boolean,
): Pick<
  Instance,
  | "types"
  | "locals"
  | "calls"
  | "setters"
  | "coercions"
  | "jumps"
  | "borrowsFrom"
  | "raises"
  | "caught"
  | "consumes"
  | "patterns"
  | "copiesOut"
  | "told"
> {
  return {
    types: new SiteTable<Type>(plain ? "read" : "all"),
    locals: new NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>(),
    calls: new SiteTable<InstanceId>(plain ? "spans" : "all"),
    setters: new NodeMap<Expr, InstanceId>(),
    coercions: new SiteTable<Type>(plain ? "spans" : "all"),
    jumps: new NodeMap<Stmt, JumpTarget>(),
    borrowsFrom: new NodeMap<Expr, Expr[]>(),
    raises: new NodeMap<Expr | Stmt, Raise>(),
    caught: new NodeMap<Stmt, Type>(),
    consumes: new Set<usize>(),
    patterns: new NodeMap<Pattern, PatternInfo>(),
    copiesOut: new NodeSet<Expr>(),
    told: untold(),
  };
}

// One compiled function: a body checked with concrete types, and the tables codegen reads
// to lower it. `symbol` names it in the IR.
// What a type predicate's call proves of the argument at `index`. A `this is T` method called
// in one arm of a union call knows the member its receiver holds: whether it is a T, and how the
// receiver and the member are written, for the panic a wrong answer raises.
export type Narrowing = {
  index: usize;
  type: Type;
  yes: boolean;
  no: boolean;
  // What the argument is read as after a true answer and after a false one, and whether the type has
  // brands or patterns, which lowering forgets.
  found?: Type;
  left?: Type;
  forgets?: boolean;
  // Whether a true answer leaves numbers the type has only as a `number`, each read as itself.
  wider?: boolean;
  // What a true answer leaves a declared value read as where `found` doesn't do.
  also?: Type;
  // Whether a number of another kind than a true answer leaves is read as one, if it is one exactly.
  converts?: boolean;
  // Whether an answer before already reads one so, which a false answer is then judged by.
  converted?: boolean;
  // Whether some code reads a number an `unknown` holds as a `number` under a true answer, which
  // must be one exactly.
  exact?: boolean;
  // The type as written, for a panic to name a brand lowering forgets.
  said?: string;
  // The parts, with their brands and patterns, of each type a true answer says the value is, and of
  // the one a false answer leaves, where only the value itself tells whether it is one.
  proves?: Type[][];
  leaves?: Type[];
  receiver?: { holds: boolean; place: string; held: string };
};

export type DropKind =
  "scope" | "return" | "throw" | "break" | "continue" | "overwrite";

export type DropPoint = {
  at: usize;
  kind: DropKind;
  names: string[];
};

export type BorrowMarkerKind = "read" | "mut" | "move";

export type BorrowMarker = {
  at: usize;
  kind: BorrowMarkerKind;
};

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
  // Synthetic local slot bound to `result` when checking and emitting `@ensures(...)` clauses.
  resultLocal?: LocalId;
  // Its parameters' and return types with their brands kept, which lowering forgets, for the
  // type of a closure made from it.
  branded?: { params: Map<LocalId, Type>; returns: Type };
  // Whether this instance takes a leading `ptr %env` for uniform tail-dispatch calls.
  tailEnv?: true;
  // Whether this instance contains `@musttail` returns or is marked `@tailcall`.
  hasMusttail?: true;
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
  // The loops of an async function whose back-edges may stop for other tasks to run, by node id:
  // those where nothing is lent, set by its move check.
  preempts?: Set<usize>;
  // Each match that runs once its statement has given a value, by node id, with the first such
  // value; and those values.
  behind?: { of: Map<usize, usize>; firsts: Set<usize> };
  // The expressions lent as copies to a future or a generator that runs across a pause, by node
  // id, set by a coroutine's move check: its frame keeps each copy.
  lentAcross?: Set<usize>;
  // Each `yield` a generator can't be copied at, by node id, set by its move check: something still
  // in use there points into what the frame owns on the heap, which a copy has its own of.
  pinned?: Set<usize>;
  // The expressions lent to what outlives this run of the body, a pause or its return, by node id,
  // set by its move check: a copy made to lend one is in its frame, or is never made.
  lasting?: Set<usize>;
  // Where each use that moves a value out of its place starts, set by its move check unless the
  // build keeps nothing for a later reader.
  moves?: Set<usize>;
  // Where live owned locals are dropped, set by its move check unless the build keeps nothing for
  // a later reader.
  drops?: DropPoint[];
  // How each non-Copy call argument is passed (read-only loan, mutable loan, or move), set by
  // its move check unless the build keeps nothing for a later reader.
  borrows?: BorrowMarker[];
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
  // The right sides of `&&` and `||` never run for the same reason.
  unrun?: NodeSet<Expr>;
  // Calls of an interface's optional method, and tests for one, whose method this instance's
  // concrete type leaves out.
  absent?: NodeSet<Expr>;
  // A closure's instance from a check thrown away, or written where its body never runs it, which
  // nothing compiles or names any more.
  retired?: true;
  // The instance this one took a copy of its check from.
  lentFrom?: InstanceId;
  // For a closure: the binding standing in its body for each variable it captures, and that
  // variable, or `this`, in the body it is written in, in the order its environment holds them;
  // and where it, or a closure inside it, first uses each.
  captures?: Map<LocalId, LocalId | "this">;
  // Where a closure first uses each capture, as the name read there.
  captureUses?: Map<LocalId, Expr>;
  // The captures it changes, which it captures mutably, and those it moves out of itself.
  changed?: Set<LocalId>;
  moved?: Set<LocalId>;
  // The captures whose mutable reference it copies or lends on, which its caller must see as
  // changed, and the paths it does so at, set by its move check.
  lentOn?: Map<LocalId, string[]>;
  // The captures it may give a whole new value, which may be another member of their type.
  replaced?: Set<LocalId>;
  // The captures it assigns by name, and those whose value it changes in place or lends mutably.
  assigned?: Set<LocalId>;
  mutated?: Set<LocalId>;
  // Each call or use as a value of a nested function by name, the function, and this body's
  // bindings for what it captures, in its environment's order, from which the call or the
  // value builds it.
  envs?: NodeMap<Expr, { of: InstanceId; env: LocalId[] }>;
  // What each value boxed into a Dyn runs for the interface's members.
  dyns?: NodeMap<Expr, DynTable>;
  // What its check adds to what is known of the whole program.
  told: Told;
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
  predicates?: NodeMap<Expr, Narrowing>;
  // Each field read a check narrowed, and the type it reads as declared. Narrowed to one member,
  // its place is inside its union's payload; to several, its value is a copy.
  narrowedFields?: NodeMap<Expr, Type>;
  // What a check decided from its own types, which another instance's check may decide otherwise.
  // A value boxed into a union's one Dyn member on its way into the union: the Dyn it becomes first.
  boxedMembers?: NodeMap<Expr, DynType>;
  // `f?.(x)` on an Option of a stored callable: the union `f` is read as.
  optionalCallables?: NodeMap<Expr, UnionType>;
  // Each `as` making a refinement from a value only known while the program runs, which checks it.
  refinedAs?: NodeSet<Expr>;
  // What each `filter` or `find` keeps by its callback's type predicate, where only an element's
  // value tells whether it is one.
  keptBy?: NodeMap<Expr, Narrowing>;
  // The narrowed array type each `every` call proves for its receiver when it returns true.
  everyNarrows?: NodeMap<Expr, Type>;
  // Each change made, for its result, to what a getter gives, by the id of the value changed.
  getterChanges?: Map<usize, GetterChange>;
  // The arguments after a format read at run time that JSON can write, whose JSON `%j` may ask for.
  jsonArgs?: NodeSet<Expr>;
  // The `v === null` and `v === undefined` tests of a JsValue: what is tested, and for which.
  jsEmptyTests?: NodeMap<Expr, [Expr, "null" | "undefined"]>;
  // Each `new.target === C` / `!==` comparison and `new.target.name` read resolved for this instance.
  newTargets?: NodeMap<Expr, boolean | string>;
  // A closure's own type.
  closure?: ClosureType;
  // A C function's parameter types, for its declaration.
  signature?: Type[];
  // An async function's own future, which calling it gives.
  future?: FutureType;
  // A generator's own type, which calling it gives, and where each variable and each
  // `for...of` loop's state lives in its frame.
  generator?: GeneratorType;
  frame?: {
    locals: Map<LocalId, usize>;
    loops: NodeMap<Stmt, usize>;
    awaits: NodeMap<Expr, usize>;
    matches: NodeMap<Expr, usize>;
    finallies: NodeMap<Stmt, usize>;
    copies: Map<LocalId, usize>;
    // The buffer keeping each copy lent across a pause, by the node id of the expression lent.
    lent: Map<usize, usize>;
  };
  // Each `for...of` over an `Iterable<T>` parameter standing for a class here, and the
  // `[Symbol.iterator]()` call it loops over instead. It isn't written into the body, which every
  // instance shares.
  iterators?: NodeMap<Stmt, Expr>;
};

// How a closure changes one of its captures: true where it assigns it by name, false where it
// changes what it holds or lends it mutably.
export function changesIn(
  arenas: Ref<Arenas>,
  closure: InstanceId,
  alias: LocalId,
): boolean[] {
  const run = arenas.instanceOf(closure);
  let out: boolean[] = [];
  if (run.assigned !== undefined && run.assigned.has(alias)) out.push(true);
  if (run.mutated !== undefined && run.mutated.has(alias)) out.push(false);
  return out;
}

// A method, `name`, changing what the getter of the property `getter` gives.
export type GetterChange = Span & {
  name: string;
  getter: string;
  settable: boolean;
};

// The paths at which a closure's body lends on the mutable reference its capture `alias` holds.
export function lentOnOf(
  arenas: Ref<Arenas>,
  closure: InstanceId,
  alias: LocalId,
): string[] {
  const lent = arenas.instanceOf(closure).lentOn === undefined ? undefined : arenas.instanceOf(closure).lentOn.clone();
  return lent !== undefined ? (lent.get(alias) ?? []) : [];
}

// A function to compile: a top-level function, a static method, or a class's constructor or
// instance method, which gets its instance as `this` through a pointer. Only a constructor
// and a method declared with `this: Mut<this>` may change it.
export type Body = Span &
  Id & {
    // Its place in the compilation's arena, apart from its node id.
    bodyId: BodyId;
    name: string;
    params: Param[];
    // Where the arena keeps its statements, and the node id of the generic class's member whose
    // instances share them, if it is one.
    tree: TreeId;
    member?: usize;
    // Whether its parameters' replacements are in place, as its tree's are put once for every body
    // sharing it.
    paramsRebuilt?: true;
    returnType: TypeNode | undefined;
    // The error type a `throws` clause declares.
    throws?: TypeNode;
    // Whether it is a `function*`, whose call makes a generator.
    generator?: boolean;
    // Whether it is an `async function`, whose call makes a future.
    async?: boolean;
    // Whether it is a C function a `declare function` names, which has no body here.
    foreign?: boolean;
    // Whether that C function is variadic, its `...args: CVarArgs` left out of its parameters.
    variadic?: true;
    // Whether `@blocking` marks it, so an async function calling it warns.
    blocking?: true;
    // Whether `@noPanic` marks it, so its body is proven not to panic and other such bodies may call it.
    noPanic?: true;
    // Whether `@constantTime` marks it, so the checker refuses secret-dependent branches and indexing.
    constantTime?: true;
    // Whether `@signalSafe` marks it, so the checker enforces async-signal safety.
    signalSafe?: true;
    // Whether `@kernel` marks it, so the checker enforces GPU kernel rules and GPU codegen emits it.
    kernel?: true;
    // Whether `@noalloc` marks it, so the effect system forbids heap allocation transitively.
    noAlloc?: true;
    // `@requires(...)`, `@ensures(...)`, and class `@invariant(...)` clauses attached to this body.
    contracts?: ContractClause[];
    // The LLVM attributes its `@inline` and `@cold` marks ask for.
    hints?: string[];
    // Whether `@probe` marks it: a C-less declaration whose calls fire a USDT tracepoint.
    probe?: true;
    // Whether `@weak` marks it: weak external declaration (`extern_weak`) or weak definition (`weak`).
    weak?: true;
    // Whether `@init` marks it: runs before `main` in import-graph then source order.
    init?: true;
    // Whether `@tailcall` marks it: uses the uniform tail-dispatch calling convention.
    tailcall?: true;
    // The JSDoc `@deprecated` tag on its declaration, or its class's for a constructor, so a call of
    // it warns.
    deprecated?: Deprecation;
    // `@mustUse`'s note, "" for none: a call whose result goes unused warns.
    mustUse?: string;
    // `@budget({ bytes })`'s byte limit, enforced in debug builds.
    budget?: bigint;
    // The JSDoc `@unstable` tag on it, the same way, so a use from another package that hasn't
    // enabled its feature is refused.
    unstable?: Unstable;
    // A package's function, or a const read as one, typed from its declaration.
    js?: JsName;
    // A Rust function, a foreign one called through the shim generated for its crate.
    rust?: RustName;
    // Whether an `export` names it, so a library builds it into a C function too.
    exported?: boolean;
    // A top-level `const`, as a function giving its value, or a `comptime { }` block, as one giving
    // nothing: each run while compiling, never compiled.
    comptime?: "const" | "block";
    // A generic function's type parameters; each set of type arguments gets its own instance.
    typeParams?: TypeParam[];
    // An accessor's parameter is the property's type, so it is never generic.
    accessor?: boolean;
    // The backing private field of a synthesized auto-accessor setter whose parameter type is
    // inferred from the field's initializer.
    backingField?: string;
    // For a member of a generic class's instance: what the class's type parameters stand for.
    // For a function lifted out of a body, the type of each local it takes from there.
    scope?: Map<string, Type>;
    // The locals of the body a function was lifted out of that it takes, by name, as parameters
    // after its own: each call passes them on, lent for the call.
    env?: string[];
    // Those of them it, or a function it passes them to, may give another member.
    replaces?: string[];
    // `owned`: a method declared `this: Own<this>` takes its object over. `interior`: one of std's
    // declared `this: Cell<this>` changes its object while a caller lends it read-only.
    self?: {
      type: ClassType;
      constructor: boolean;
      mutable: boolean;
      owned?: boolean;
      interior?: boolean;
      explicit?: boolean;
      refAt?: usize;
    };
    // An overloaded function's signatures, in the order a call tries them.
    overloads?: BodyId[];
    overloadNames?: string[];
    // A signature of an overloaded function, whose body calls the implementation.
    signature?: true;
    // For a class's constructor and methods: the class, and who may call the method.
    owner?: ClassType;
    access?: Access;
    // A member declared `abstract`: a signature with an empty body, which a template is checked
    // against but which is never compiled.
    abstract?: true;
    // An abstract class's member that reaches an abstract member: checked once against the abstract
    // class but never compiled itself, and copied into each concrete class that embeds it.
    template?: true;
    // Such a copy: the member it copies, and the class it was written in, whose access rules it keeps.
    copyOf?: BodyId;
    declared?: ClassType;
    // The class whose constructor this one inherits the `access` of, when it isn't its own.
    accessOf?: ClassType;
    // An arrow function's body, checked inside the instance it is written in. An expression body
    // is a `return` of it, `value`.
    // `expected`, the function type it is given to, types parameters it leaves unwritten.
    // `move`: it captures everything by value.
    // A nested function's closure knows its own name, which its body calls itself by.
    // `made`: the checker wrote it around a function given as a value or a timer's callback.
    // `jsThrows`: given to JS, it throws what its body does, which JS gets as an exception.
    closure?: {
      value?: Expr;
      parent: InstanceId;
      expected?: FunctionType;
      move: boolean;
      unsafe?: boolean;
      self?: string;
      made?: true;
      givesRefs?: true;
      jsThrows?: true;
    };
  };

// A contract clause from `@requires(...)`, `@ensures(...)`, or class `@invariant(...)`.
export type ContractClause = {
  kind: "requires" | "ensures" | "invariant";
  expr: Expr;
  start: usize;
  end: usize;
};

// The marks written on a nested function, for the closure it becomes.
export type Marks = {
  blocking?: true;
  noPanic?: true;
  constantTime?: true;
  signalSafe?: true;
  noAlloc?: true;
  contracts?: ContractClause[];
  hints?: string[];
  mustUse?: string;
  budget?: bigint;
};

// A field as declared: its annotation, its initializer, or both give its type.
// `written` is an optional field's type as written, before `?` made it nullable.
// `written`: an optional field's type before `?` made it nullable; `undefinedSpelled`: a field
// written `T | undefined`; `definite`: a field written `name!: T`, held as `T | null` until assigned.
export type FieldDecl = Span & {
  name: string;
  type: TypeNode | undefined;
  init: Expr | undefined;
  access: Access;
  readonly: boolean;
  written?: TypeNode;
  undefinedSpelled?: true;
  definite?: true;
  align?: usize;
};

// A member written `override`, by its name and whether it is static.
export type Overridden = Span & { name: string; static: boolean };

// A member an abstract class declares without a body, for each concrete class to implement.
// `field` marks the accessors an abstract field is declared as.
export type AbstractMember = Span & {
  name: string;
  table: "methods" | "getters" | "setters";
  access: Access;
  field?: true;
};

export type ClassInfo = {
  classId: ClassId;
  type: ClassType;
  abstracts: AbstractMember[];
  // For a concrete class, its copy of each template it runs, by the template.
  copies: Map<BodyId, BodyId>;
  fields: FieldDecl[];
  // Its body starts by assigning the field initializers, then the parameter properties.
  constructor: BodyId;
  // Every field, each unset until a constructor statement assigns it; until then `this` may
  // only appear as the target of such an assignment.
  required: Set<string>;
  // The prelude's field initializers, which can't see the constructor's parameters.
  initializers: NodeSet<Stmt>;
  methods: Map<string, BodyId>;
  // Static methods by name, and static accessors as `get x` and `set x`, none with a `this`.
  statics: Map<string, BodyId>;
  // Each `static readonly` field, a top-level const named `C.x` computed while compiling.
  staticFields: Map<string, FieldDecl>;
  // A getter borrows `this` and returns a value; a setter takes `Mut<this>` and the value.
  getters: Map<string, BodyId>;
  setters: Map<string, BodyId>;
  // The members written `override`, each checked to replace one its bases have.
  overrides: Overridden[];
  // The class this one embeds and delegates to, named by `extends`.
  baseName: string | undefined;
  // A Map or Set named by `extends`, held in the field `EMBEDDED`, which members the class and
  // its bases don't declare are delegated to.
  embedded?: "Map" | "Set";
  base?: ClassId;
  // The initializers and parameter properties a derived constructor runs after `super(...)`.
  prelude: Stmt[];
  // Where the syntax it was declared from is kept, which `classNodeOf` reads; a generic class's
  // instances share their template's.
  nodeAt: usize;
  // For each `From<X>` it implements, X and the static `from` that wraps one.
  wraps: [Type, BodyId][];
  // For an instance of a generic class: what its type parameters stand for.
  scope: Map<string, Type>;
  // For a class that extends another: the program's types its own type parameters hide.
  globals?: Map<string, Type>;
};

// What one body's check adds to what is known of the whole program: `gathered` makes the program's
// tables again from every body's, so an edit leaves nothing there that no body says any more.
export type Told = {
  // The Dyns it stores values in, by their keys in the program's `dynMembers`.
  stores: Map<string, DynTable>;
  // The fields it writes through a Dyn, and the tests of a value's class it makes of what may be
  // one: together, since every instance holds this.
  dynUses: (DynSet | DynTest)[];
  // The fields of the values it stores in Dyns that take less than the interface's.
  dynNarrower: DynNarrower[];
  // The types of the values it may put in an `unknown`.
  holds: Type[];
  // The values it gives `JSON.stringify` holding an `unknown`.
  writes: { start: usize; end: usize }[];
  // The bindings it declares where one of the same name is in reach.
  shadows: { name: string; at: usize; outer: usize }[];
  // Whether it calls `console.group`.
  groups: boolean;
};

// A field `name` written through a Dyn of `of`, which takes any `takes`.
export type DynSet = {
  of: InterfaceType;
  name: string;
  takes: Type;
  start: usize;
  end: usize;
};

// A field `name` holding `keeps` in a `from` stored in a Dyn of `of`, which gives it as `takes`.
export type DynNarrower = {
  of: InterfaceType;
  name: string;
  from: Type;
  keeps: Type;
  takes: Type;
  start: usize;
  end: usize;
};

// A test, refused with `message`, of whether what may be a `dyn` is a `kind`: a class,
// an error, a RawJSON, or an object/class carrying specific fields.
export type DynField = { name: string; literal?: LiteralValue };
export type DynTestKind =
  ClassType | "Map" | "Set" | "Error" | "RawJSON" | { fields: DynField[] };

export type DynTest = {
  dyn: DynType;
  kind: DynTestKind;
  message: string;
  start: usize;
  end: usize;
};

// What a body not checked yet says.
export function untold(): Told {
  return {
    stores: new Map<string, DynTable>(),
    dynUses: [],
    dynNarrower: [],
    holds: [],
    writes: [],
    shadows: [],
    groups: false,
  };
}

// What a type's Dyn runs: each method's instance, each field's getter and setter (none for a
// field), and what '.clone()' runs: the class's own `clone`, the compiler's copy, or nothing when
// the type can't be cloned. `at` is where the program first puts an object or instance in one.
export type DynTable = {
  methods: (InstanceId | undefined)[];
  fields: (InstanceId | undefined)[];
  clone: InstanceId | "copy" | undefined;
  setters?: (InstanceId | undefined)[];
  at?: Span;
};
