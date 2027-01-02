import { replace } from "std:mem";
import { soaElementClass, soaFields } from "./soa.fsh";
import { memberKey, type Replaced } from "./edits.fsh";
import { didYouMean } from "./suggest.fsh";
import {
  cloneSignature,
  copyFor,
  declareClass,
  inherited,
  inheritedId,
  decided,
  instanceCopy,
  writtenCopy,
  freshNodes,
  instantiated,
  isLifetime,
  shownName,
  staticBlockConst,
  staticBlocks,
  wholeOf,
} from "./classes.fsh";
import { crossingOf, rustClassOf, rustInstanceSymbol } from "./rust.fsh";
import {
  fileEnd,
  fileStart,
  fnEnd,
  fnStart,
  leftOutOf,
  newCompilation,
  newDeclarations,
  newSession,
  newTables,
  stopAfter,
  timingEnd,
  tookNotes,
  timingStart,
  type CloneSite,
  type Compilation,
  type Declarations,
  type ModuleExport,
  type ModuleValue,
  type Tables,
  type Value,
  type VersionInfo,
  type VersionSpec,
  type VersionStep,
  defaultCheckFloor,
  checkStack,
} from "./compilation.fsh";
import { linkErrors } from "./links.fsh";
import {
  borrowsIn,
  catalogued,
  copyMade,
  copyNames,
  copyNote,
  copyNotes,
  CompileError,
  compileErrors,
  named,
  noted,
  spanIn,
  withFixes,
  writtenIn,
  type Fix,
  type Note,
} from "./diag.fsh";
import { taint } from "./taint.fsh";
import { declaringName, refuseUnstable, warnings } from "./warnings.fsh";
import { checkNoPanic } from "./nopanic.fsh";
import { checkConstantTime } from "./constant_time.fsh";
import { checkSignalSafe } from "./signalsafe.fsh";
import { checkGpuKernels } from "./gpu.fsh";
import { checkNoAlloc, inferEffects, type EffectTable } from "./effects.fsh";
import {
  cloneContracts,
  extractContracts,
  verifyContracts,
} from "./contracts.fsh";
import { refuseHandedOn } from "./handedon.fsh";
import { message } from "./messages.fsh";
import { refuseHeldCopies } from "./heldcopies.fsh";
import { refuseCrossings } from "./crossings.fsh";
import { checkMemos } from "./memo.fsh";
import { STD_BASE, STD_INTERNAL } from "./std.fsh";
import {
  FILE_SPAN,
  fileIndexAt,
  stdModuleAt,
  writtenAt,
  writtenError,
  writtenSpan,
  type SourceFile,
} from "./program.fsh";
import {
  comptimeArgument,
  comptimeBody,
  ComptimeHost,
  stringsType,
  untagged,
} from "./comptime.fsh";
import type {
  ClassMember,
  ClassNode,
  Declarator,
  Expr,
  Func as Declared,
  Id,
  ObjectProp,
  Param,
  Pattern,
  PropertyName,
  Span,
  Stmt,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import {
  budgetMark,
  hasConstantTimeMark,
  hasSignalSafeMark,
  hasKernelMark,
  hasNoAllocMark,
  markNote,
} from "./parser.fsh";
import {
  allowsOf,
  commentOptIns,
  commentSuppressions,
  optedIn,
  JS_ONLY,
  RULES,
  suppressed,
  type Suppression,
} from "./suppress.fsh";
import {
  bindings,
  lowerPattern,
  made,
  objectFields,
  type Shape,
} from "./match.fsh";
import { needsDrop, PlaceFaults, Places, type Given } from "./places.fsh";
import {
  inferable,
  inferModes,
  lendable,
  modesText,
  plainParam,
  slotKey,
  type Candidate,
  type Mode,
  type Slot,
} from "./ownership.fsh";
import {
  forEachChild,
  nextId,
  nodeIdOf,
  NodeMap,
  NodeSet,
  Rewrites,
  walk,
  walkWhile,
  type AnyNode,
  type Generated,
  type Ids,
  holdsNode,
  holdsPause,
  pausesHere,
  someNode,
} from "./nodes.fsh";
import { boundNames } from "./scoping.fsh";
import {
  cloneDeclarator,
  cloneExpr,
  cloneInterface,
  clonePattern,
  cloneParam,
  cloneStmt,
  cloneStmts,
  cloneTypeAlias,
  cloneTypeMember,
  cloneTypeNode,
  cloneTypeParam,
  rebuiltExpr,
  rebuiltParam,
  rebuiltStmts,
} from "./rebuild.fsh";
import {
  alwaysReturns,
  assignedNames,
  closureAssigned,
  fieldRootsIn,
  freeAssignedNames,
  freeAssignedNamesIn,
  onlyReads,
  patternNames,
} from "./flow.fsh";
import {
  declareEnum,
  enumMemberNames,
  enumMemberOf,
  enumType,
  settleEnum,
  type EnumHost,
  type EnumInfo,
  type EnumInstance,
} from "./enums.fsh";
import {
  bindingKey,
  covers,
  guard,
  isDigits,
  isPath,
  presentKey,
  type Facts,
  type Guard,
  type GuardHost,
  goneKey,
  ofKind,
  saidKey,
  beforeKey,
  otherAbout,
  sideAt,
  settled,
  suspectOf,
  goesWith,
  toldBy,
  doubtedIn,
  turnsNumber,
  triedOf,
  CONVERTED,
  NUMBERS,
  WIDER,
} from "./narrow.fsh";
import {
  CLASS_ASKER,
  comptimeName,
  infer,
  isConcrete,
  GenericClasses,
  GenericClassesState,
  Instancing,
  InstancingState,
  perInstanceBody,
  typeParamsOf,
  type GenericClassesHost,
  type InstancingHost,
} from "./generics.fsh";
import { unsatisfied, type Members, type Refused } from "./interfaces.fsh";
import { Registry, RegistryState, type RegistryHost } from "./registry.fsh";
import {
  addAlias,
  traitAlias,
  paramName,
  Resolver,
  ResolverState,
  tagStrings,
  typeName,
  type ResolverHost,
} from "./resolve.fsh";
import { openParam, perInstance, PER_INSTANCE } from "./typefns.fsh";
import { foreignDefaults, lowerDefaults, writtenName } from "./defaults.fsh";
import {
  ASYNC_DISPOSE,
  cEnumMembers,
  DISPOSE,
  GIVEN_ERROR,
  GIVEN_RETURN,
  GIVEN_SENT,
  GIVEN_SENT_HAS,
  FRAME_AT,
  HELD_TEMPORARIES,
  KEPT_SUBJECT,
  LEFT_BY,
  LEFT_ERROR,
  LEFT_RETURN,
  LOOP_OWN,
  idOf,
  TypeSet,
  TypeMap,
  type InterfaceType,
  type LateReads,
  type ObjectType,
  type FutureType,
  type Field,
  type GeneratorType,
  isFloat,
  isInteger,
  isNumeric,
  type ClassType,
  type ClosureType,
  type CallbackType,
  type FunctionType,
  type Integer,
  type Numeric,
  type RefType,
  type Type,
  type TypeRecord,
  Typing,
  type VariantType,
  type Bound,
  type LiteralType,
  shortened,
  undigested,
  type DynType,
  type UnionType,
} from "./typing.fsh";
import { unsupported, unsupportedDeclaration } from "./unsupported.fsh";
import {
  hoistLocals,
  holdsClassFactory,
  lowerClassExpressions,
  OBJECT_CLASS,
} from "./locals.fsh";
import { localKeys, lowerKeysWith } from "./keys.fsh";
import { lowerOverloads } from "./overloads.fsh";
import { lowerThisParams } from "./thisparams.fsh";
import { checkMoves, type MoveResult, type Origin } from "./moves.fsh";
import {
  canTransferCheckedBody,
  capCheckWorkers,
  CheckedBodyTransfer,
  CheckWorkerOutcome,
  DEFAULT_PARALLEL_CHECK_THRESHOLD,
  mergeWorkerOutcomes,
  partitionCheckWork,
  reinternWorkerType,
  remapTransferredInstance,
  resolveCheckWorkers,
  WORKER_NODE_ID_STRIDE,
  workerCompilation,
  type CallTargetDesc,
  type CheckPartition,
  type LocalTransfer,
} from "./parallel_check.fsh";

declare function fsh_rt_worker_count(): i64;

const DEFAULT_PARALLEL_MOVE_THRESHOLD: usize = 4;

type DeferredMoveMeta = {
  instanceId: InstanceId;
  origins: Origin[];
  fromPending: boolean;
  topFuncBody?: BodyId;
};

type DeferredMoveWork = {
  index: usize;
  instanceId: InstanceId;
  origins: Origin[];
};

class MoveWorkerOutcome {
  index: usize;
  instanceId: InstanceId;
  moved: MoveResult | undefined;
  error: CompileError | undefined;

  constructor(
    index: usize,
    instanceId: InstanceId,
    moved: MoveResult | undefined,
    error: CompileError | undefined,
  ) {
    this.index = index;
    this.instanceId = instanceId;
    this.moved = moved;
    this.error = error;
  }
}

type SharedMoveEnv = shared<{ lock: RwLock<{ tables: Tables | undefined }> }>;

function runMoveBatch(
  env: SharedMoveEnv,
  typing: Typing,
  batch: DeferredMoveWork[],
): MoveWorkerOutcome[] {
  let workerTyping = typing;
  let out: MoveWorkerOutcome[] = [];
  env.lock.read((slot) => {
    if (slot.tables === undefined) return;
    const tables: Ref<Tables> = slot.tables!;
    for (const job of batch) {
      const instance = tables.arenas.instanceOf(job.instanceId);
      const body = bodyOf(tables.arenas, instance);
      const statements = tables.arenas.treeOf(body.tree);
      try {
        const moved = checkMoves(
          tables,
          workerTyping,
          body,
          statements,
          instance,
          job.origins.slice(),
        );
        out.push(new MoveWorkerOutcome(job.index, job.instanceId, moved, undefined));
      } catch (e) {
        out.push(new MoveWorkerOutcome(job.index, job.instanceId, undefined, e));
      }
    }
  });
  return out;
}

function mergeMoveSessionLogs(
  tables: Mut<Tables>,
  moved: Ref<MoveResult>,
): void {
  if (tables.session.borrows !== undefined && moved.borrowEvents.length > 0)
    for (const ev of moved.borrowEvents) tables.session.borrows.push({ ...ev });
  if (tables.session.ownership !== undefined) {
    for (const [k, v] of moved.ownershipClones)
      tables.session.ownership.clones.set(k, { ...v });
    for (const [k, v] of moved.ownershipLoops)
      tables.session.ownership.loops.set(k, { ...v });
    for (const [k, v] of moved.ownershipParams)
      tables.session.ownership.params.set(k, v);
    for (const at of moved.ownershipNeeded)
      tables.session.ownership.needed.add(at);
  }
}

function applyMoveFields(
  tables: Mut<Tables>,
  instanceId: InstanceId,
  moved: Ref<MoveResult>,
): void {
  let checked = tables.arenas.instanceMut(instanceId);
  for (const id of moved.captures)
    if (checked.moved !== undefined) checked.moved.add(id);
  for (const id of moved.consumes) checked.consumes.add(id);
  checked.keeps = moved.keeps;
  const stops = moved.preempts.size > 0;
  checked.behind =
    stops && moved.behind.size > 0
      ? {
          firsts: new Set([...moved.behind.values()]),
          of: new Map([...moved.behind]),
        }
      : undefined;
  checked.preempts = stops ? new Set([...moved.preempts]) : undefined;
  checked.lentAcross =
    moved.lentAcross.size > 0 ? new Set([...moved.lentAcross]) : undefined;
  checked.pinned =
    moved.pinned.size > 0 ? new Set([...moved.pinned]) : undefined;
  checked.lasting =
    moved.lasting.size > 0 ? new Set([...moved.lasting]) : undefined;
  // Only the language server reads where values move, borrow, or drop, so a build keeps none.
  if (tables.session.plain !== true) {
    checked.moves =
      moved.moves.size > 0 ? new Set([...moved.moves]) : undefined;
    checked.drops =
      moved.drops.length > 0
        ? moved.drops.map((d) => ({
            at: d.at,
            kind: d.kind,
            names: [...d.names],
          }))
        : undefined;
    checked.borrows =
      moved.borrows.length > 0
        ? moved.borrows.map((b) => ({ at: b.at, kind: b.kind }))
        : undefined;
  }
}
import { Expressions } from "./values.fsh";
import {
  bodyOf,
  changesIn,
  NEW_TARGET,
  lentOnOf,
  statementsOf,
  type Arenas,
  type BodyId,
  type ClassId,
  type InstanceId,
  type LocalId,
  type TreeId,
  type Body,
  type BorrowMarker,
  type ClassInfo,
  type DropPoint,
  type DynField,
  type DynNarrower,
  type DynSet,
  type DynTable,
  type DynTest,
  type Told,
  untold,
  type ContractClause,
  type Instance,
  type Local,
  type Narrowing,
  type Raise,
  emptyTables,
} from "./arenas.fsh";
import { callbacksOnlyCalled, type Uses } from "./callbacks.fsh";
import {
  basePart,
  isNamed,
  ContextState,
  ExpressionsState,
  wrapsPlace,
  type Call,
  type Standing,
} from "./context.fsh";
import {
  type BodyHost,
  BodyState,
  Finalizer,
  type OwnChange,
  type CheckerHost,
  Func,
  Jump,
  SUPER,
  TIMER_GLOBALS,
  Target,
  arrowFunction,
  declaredIn,
  declaredNames,
  endsAwaited,
  freeNames,
  isUsing,
  keyId,
  keyText,
  lazyInit,
  loopOwns,
  lowerFunctionExpressions,
  lowerSequenceStatements,
  lowered,
  standIn,
} from "./bodies.fsh";
import { Destructuring } from "./destructuring.fsh";
import {
  START_UP,
  awaitsIn,
  madeConst,
  partsObject,
  partsAwaited,
} from "./startup.fsh";
import { deprecation, unstability } from "./docs.fsh";
import { Control } from "./control.fsh";

export type { Type } from "./typing.fsh";
export type { Body } from "./arenas.fsh";

type Arrow = Extract<Expr, { kind: "arrow" }>;

// Every function to compile: the top-level ones, then each class's constructor and methods.
// A checked program: the functions to compile, the tables its check filled in, and the
// compilation it was checked in.
// `warnings`: what the build reports without failing, in source order.
export type Checked = {
  instances: InstanceId[];
  tables: Tables;
  warnings: CompileError[];
  effects?: EffectTable;
};

// The instances a checked program compiles, read from its arena.
// What stands in an instance's place in the arena while it is lent out: what it is, and what reads
// of it by id need meanwhile, whether it keeps what it is lent and what it captures.
// What a closure's local captures, when it captures something.
function capturedFrom(
  arenas: Ref<Arenas>,
  at: InstanceId,
  local: LocalId,
): LocalId | "this" | undefined {
  const captures = arenas.instanceOf(at).captures === undefined ? undefined : arenas.instanceOf(at).captures.clone();
  return captures !== undefined ? captures.get(local) : undefined;
}

// The instance a closure is written in.
function parentOf(arenas: Ref<Arenas>, at: InstanceId): InstanceId | undefined {
  const closure = bodyOf(arenas, arenas.instanceOf(at)).closure === undefined ? undefined : bodyOf(arenas, arenas.instanceOf(at)).closure.clone();
  return closure !== undefined ? closure.parent : undefined;
}

// The key of a field below `root`, as a change to it is shown.
function fieldKey(root: string, name: string): string {
  return `${root}${isDigits(name) ? `[${name}]` : `.${shownName(name)}`}`;
}

// The function declarations of a list, with bodies, that aren't async, by id.
function nestedFunctions(list: Ref<Stmt[]>): usize[] {
  let out: usize[] = [];
  for (const s of list)
    if (s.kind === "function" && s.body !== undefined && !s.async)
      out.push(s.id);
  return out;
}

// The names these bodies call, `console` among them, that are neither `names`, which their
// functions and those functions' parameters have, nor declared in them.
function calledIn(bodies: Ref<Stmt[][]>, names: Ref<string[]>): string[] {
  let own = new Set<string>();
  for (const n of names) own.add(n);
  let called = new Set<string>(["console"]);
  for (const b of bodies)
    walk({ of: "stmts", node: b }, (n) => {
      if (n.of === "pattern" && n.node.kind === "ident") own.add(n.node.name);
      else if (n.of === "stmt" && n.node.kind === "function")
        own.add(n.node.name);
      else if (n.of === "stmt" && n.node.kind === "class")
        own.add(n.node.name ?? "");
      else if (
        n.of === "expr" &&
        n.node.kind === "call" &&
        n.node.callee.kind === "ident"
      )
        called.add(n.node.callee.name);
    });
  return [...called].filter((n) => !own.has(n));
}

// What makes a lifted function apart from the body around it, in messages.
function liftKind(fn: Ref<Func>, overloaded: boolean): string {
  if (overloaded) return "overloaded";
  if (instantiated(fn)) return "generic";
  return fn.generator ? "a generator" : "mutually recursive";
}

// The key of a lifted function's refusal: `part` for its kind, as `liftKind` names it.
function liftedKey(kind: string, part: string): string {
  const k =
    kind === "overloaded"
      ? "overloaded"
      : kind === "generic"
        ? "generic"
        : kind === "a generator"
          ? "generator"
          : "mutual";
  return `check.${k}${part}`;
}

// The nested functions that call one another, each with the group it is lifted in: those it
// reaches through calls and that reach it back, with every function any of them reaches.
function mutualGroups(
  functions: Ref<usize[]>,
  named: Ref<Map<usize, string>>,
  uses: Ref<Map<usize, Set<string>>>,
): Map<usize, usize[]> {
  let reach = new Map<usize, Set<usize>>();
  for (const id of functions) {
    let seen = new Set<usize>();
    let todo: usize[] = [id];
    while (todo.length > 0) {
      const at = todo.pop()!;
      const called = uses.get(at)!;
      for (const other of functions) {
        if (other !== at && !seen.has(other) && called.has(named.get(other)!)) {
          seen.add(other);
          todo.push(other);
        }
      }
    }
    reach.set(id, seen);
  }
  let groups: Set<usize>[] = [];
  for (const id of functions) {
    const from = reach.get(id)!;
    if (!from.has(id)) continue;
    let group = new Set<usize>([...from]);
    group.add(id);
    // Groups sharing a function are one.
    let apart: Set<usize>[] = [];
    while (groups.length > 0) {
      const other = groups.pop()!;
      if ([...other].some((m) => group.has(m))) {
        for (const m of other) group.add(m);
      } else apart.push(other);
    }
    apart.push(group);
    groups = apart;
  }
  let out = new Map<usize, usize[]>();
  for (const group of groups) {
    const members = functions.filter((f) => group.has(f));
    for (const m of members) out.set(m, members.slice());
  }
  return out;
}

// A use of a captured binding, for messages: a name read, or a shorthand property naming it.
function useOf(at: Ref<Expr | ObjectProp>): Expr {
  if (at.kind === "shorthand" || at.kind === "ident")
    return {
      id: at.id,
      kind: "ident",
      name: at.name,
      start: at.start,
      end: at.end,
    };
  return {
    id: at.id,
    kind: "ident",
    name: "(...)",
    start: at.start,
    end: at.end,
  };
}

function copyOptionalScope(
  scope: Ref<Map<string, Type> | undefined>,
): Map<string, Type> | undefined {
  return scope === undefined ? undefined : copyScope(scope);
}

// A package's declaration Fish can't type, refused where it is declared, noting the call that reached it.
function refusedJs(
  key: string,
  args: string[],
  where: Ref<Span>,
  name: string,
  at: Span | undefined,
): CompileError {
  let e = catalogued("E1005", key, args, where.start, where.end);
  if (at !== undefined)
    e.notes.push(noted("expr.calledHere", [name], at.start, at.end));
  return e;
}

// Whether a body has type parameters of its own other than lifetimes.
function hasOwnTypeParams(f: Ref<Body>): boolean {
  if (f.typeParams !== undefined)
    for (const p of f.typeParams) if (!isLifetime(p)) return true;
  return false;
}

// Whether two errors are the same one: a build reports an error once for its place and message.
// Source order of errors, by where each starts and then ends.
function bySpan(a: Ref<CompileError>, b: Ref<CompileError>): i64 {
  return a.start !== b.start
    ? a.start < b.start
      ? -1
      : 1
    : a.end < b.end
      ? -1
      : a.end > b.end
        ? 1
        : 0;
}

function sameError(a: Ref<CompileError>, b: Ref<CompileError>): boolean {
  return (
    a.code === b.code &&
    a.start === b.start &&
    a.end === b.end &&
    a.message === b.message
  );
}

// A class's own methods, getters or setters, by name.
function membersOf(c: Ref<ClassInfo>, table: string): Ref<Map<string, BodyId>> {
  return table === "methods"
    ? c.methods
    : table === "getters"
      ? c.getters
      : c.setters;
}

// A copy of a scope of type parameters, to put in scope while the original stays the caller's.
function copyScope(scope: Ref<Map<string, Type>>): Map<string, Type> {
  let out = new Map<string, Type>();
  for (const [name, t] of scope) out.set(name, t);
  return out;
}

// What a loop keeps of what it iterates over. An array it borrows is kept as a view with the
// array's layout that owns nothing, so dropping the frame leaves the array to its owner, and
// moving the generator doesn't leave a pointer to the frame behind.
function iterated(tables: Mut<Tables>, id: InstanceId, e: Ref<Expr>): Type {
  const chosen = chosenIn(tables, id, e) !== undefined;
  if (loopedInPlace(tables, id, e))
    return tables.typing.refType(
      tables.arenas.instanceOf(id).types.get(e)!,
      false,
    );
  const instance = tables.arenas.instanceOf(id);
  const type = instance.coercions.get(e) ?? instance.types.get(e)!;
  if (typeof type === "string") return type;
  const r = tables.typing.rec(type);
  if (chosen && r.kind === "fixed") return tables.typing.refType(type, false);
  // A Map or a Set it borrows is kept as its table's pointer, owning nothing.
  if (r.kind === "map")
    return chosen || !loopOwns(tables, id, e)
      ? tables.typing.refType(type, false)
      : type;
  if (r.kind !== "array" || (!chosen && loopOwns(tables, id, e))) return type;
  const soa = soaElementClass(tables.typing, type);
  if (soa !== undefined) {
    const byteRef = tables.typing.refType("u8", false);
    const colObj = tables.typing.objectType([
      { name: "a", type: byteRef },
      { name: "b", type: "i64" },
      { name: "c", type: "i64" },
    ]);
    let cols: Field[] = [];
    const n = soaFields(tables.typing, soa).length;
    for (let k: usize = 0; k < n; k++)
      cols.push({ name: `c${k}`, type: colObj });
    return tables.typing.objectType(cols);
  }
  const element = tables.typing.refType(r.element, false);
  return tables.typing.objectType([
    { name: "a", type: element },
    { name: "b", type: "i64" },
    { name: "c", type: "i64" },
  ]);
}

// Whether a loop runs over a fixed array where it lives, so its frame keeps a pointer to it.
function loopedInPlace(
  tables: Mut<Tables>,
  id: InstanceId,
  e: Ref<Expr>,
): boolean {
  const instance = tables.arenas.instanceOf(id);
  if (tables.typing.kindOf(instance.types.get(e)) !== "fixed") return false;
  let faults = new PlaceFaults();
  return new Places(
    tables.typing,
    tables.arenas,
    instance,
    instance.concrete,
    faults,
  ).loopsInPlace(e);
}

// What a choice may give that is read where it lives, as `Places` says.
function chosenIn(
  tables: Mut<Tables>,
  id: InstanceId,
  e: Ref<Expr>,
): Given | undefined {
  const instance = tables.arenas.instanceOf(id);
  let faults = new PlaceFaults();
  return new Places(
    tables.typing,
    tables.arenas,
    instance,
    instance.concrete,
    faults,
  ).given(e);
}

// An async method's object as its future holds it.
function receiverField(
  typing: Mut<Typing>,
  self: Ref<NonNullable<Body["self"]>>,
  lower: boolean,
): Field {
  const type =
    self.owned === true ? self.type : typing.refType(self.type, self.mutable);
  return { name: "this", type: lower ? typing.lower(type) : type };
}

// A closure, future or generator type, marked as made for `instance`.
function madeBy<T extends ClosureType | FutureType | GeneratorType>(
  typing: Mut<Typing>,
  t: T,
  symbol: string,
): T {
  const kind = typing.kindOf(t);
  typing.madeFor.set(t, `${kind} of ${symbol}`);
  return t;
}

// Gives a local a slot in a frame, once.
function addSlot(
  l: Ref<Local>,
  fields: Mut<Field[]>,
  locals: Mut<Map<LocalId, usize>>,
): void {
  if (locals.has(l.localId)) return;
  locals.set(l.localId, fields.length);
  fields.push({ name: `${l.name}.${l.id}`, type: l.type });
}

// Whether a type names a fixed array anywhere. Only a fixed array's elements lie in the variable
// that holds it, where a reference kept across a `yield` may point.
function namesFixed(
  tables: Ref<Tables>,
  t: Type,
  seen: Mut<TypeSet<Type>>,
): boolean {
  if (typeof t === "string" || seen.has(t)) return false;
  seen.add(t);
  if (tables.typing.kindOf(t) === "fixed") return true;
  for (const u of tables.typing.links(t))
    if (namesFixed(tables, u, seen)) return true;
  return false;
}

// A generator's frame, everything it keeps between `next()` calls: its state, its parameters
// Handles whose drop releases an OS or sync resource, so an awaited call's temporaries
// holding one must live in the frame until the call finishes.
const DROP_EFFECT_BLOCKS: string[] = [
  "Permit",
  "TaskScope",
  "FileDescriptor",
  "TcpListener",
  "TcpStream",
  "UnixListener",
  "UnixStream",
  "UdpSocket",
];

function holdsDropEffect(typing: Ref<Typing>, t: Type): boolean {
  return typing.holdsPart(
    t,
    (u) => {
      if (typeof u === "string") return false;
      const r = typing.rec(u);
      return r.kind === "block" && DROP_EFFECT_BLOCKS.includes(r.which);
    },
    false,
    true,
  );
}

// in order, the buffers its copied pointers live in, then its variables, loops, awaited futures and
// matches' subjects.
function frameOf(
  tables: Mut<Tables>,
  id: InstanceId,
  generator: GeneratorType | FutureType,
) {
  let fields: Field[] = [{ name: "state", type: "i32" }];
  let locals = new Map<LocalId, usize>();
  let loops = new NodeMap<Stmt, usize>();
  // Each `await` keeps the future it awaits in the frame while it is pending.
  let awaits = new NodeMap<Expr, usize>();
  // An async arrow's frame holds what it captured, first, and an async method's its object.
  if (bodyOf(tables.arenas, tables.arenas.instanceOf(id)).closure !== undefined)
    fields.push({ name: "env", type: "void" });
  const declared = bodyOf(tables.arenas, tables.arenas.instanceOf(id)).self === undefined ? undefined : bodyOf(tables.arenas, tables.arenas.instanceOf(id)).self.clone();
  const self = declared === undefined ? undefined : { ...declared };
  const concrete = tables.arenas.instanceOf(id).concrete;
  if (self !== undefined && !self.constructor)
    fields.push(receiverField(tables.typing, self, concrete));
  for (const p of bodyOf(tables.arenas, tables.arenas.instanceOf(id)).params)
    addSlot(
      tables.arenas.localOf(tables.arenas.instanceOf(id).locals.get(p)!),
      fields,
      locals,
    );
  // Each binding borrowing a part that has no place of its own points at a copy, kept in a buffer
  // the frame owns: on the heap it stays put when the frame moves, wherever the pointer was copied.
  // A reference the frame holds into itself is still moved with it on each resume. The buffers come
  // before every variable, so a dropped frame frees them after whatever may point into them.
  let copies = new Map<LocalId, usize>();
  // Any binding's copy may be pointed at across a pause, as `if (x matches P)` keeps one too.
  let copied: LocalId[] = [];
  if (concrete === true) {
    const inst = tables.arenas.instanceOf(id);
    for (const at of inst.patterns.ids()) {
      const local = inst.locals.getById(at);
      const info = inst.patterns.getById(at);
      if (local === undefined || info === undefined || info.kind !== "any")
        continue;
      const type = tables.arenas.localOf(local).type;
      if (tables.typing.kindOf(type) !== "ref" || type === info.type) continue;
      copied.push(local);
    }
  }
  for (const local of copied) {
    if (copies.has(local)) continue;
    copies.set(local, fields.length);
    fields.push({ name: "copy", type: tables.typing.arrayType("i64") });
  }
  // A copy lent to a future or a generator that runs across a pause is kept in such a buffer too.
  let lent = new Map<usize, usize>();
  let across: usize[] = [];
  const marked = tables.arenas.instanceOf(id).lentAcross === undefined ? undefined : tables.arenas.instanceOf(id).lentAcross.clone();
  if (marked !== undefined) for (const at of marked) across.push(at);
  across.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (const at of across) {
    lent.set(at, fields.length);
    fields.push({ name: "copy", type: tables.typing.arrayType("i64") });
  }
  // The rest comes in the order it is made: dropping a frame drops its fields from the last, each
  // before what it may borrow from. A match whose arms pause keeps the subject it owns, then any
  // value it gives. A subject a paused arm's names point into is kept on the heap, the one element
  // of an array. All are laid out after the walk, since laying one out changes the types the walked
  // body is lent from.
  let matches = new NodeMap<Expr, usize>();
  let finallies = new NodeMap<Stmt, usize>();
  let met: Kept[] = [];
  let reading = false;
  let ending = false;
  keptIn(
    tables.arenas.instanceOf(id).locals,
    tables.arenas.instanceOf(id).caught,
    {
      of: "stmts",
      node: statementsOf(tables.arenas, tables.arenas.instanceOf(id)),
    },
    met,
  );
  met.reverse();
  while (met.length > 0) {
    const k = met.pop()!;
    if (k.kind === "local") {
      const l = tables.arenas.localOf(k.local);
      // A local generic function's name holds nothing.
      if (l.generic === undefined) addSlot(l, fields, locals);
      continue;
    }
    if (k.kind === "await") {
      const e = k.e;
      // What the awaited call was given may borrow what a disposer among its temporaries changes, so
      // the frame keeps them until the call is done.
      if (e.kind === "unary") {
        const held = temporariesOf(tables, id, e.operand);
        if (
          held.some(
            (t) =>
              tables.typing.holdsMoveOnly(t) ||
              tables.typing.changesWhenDropped(t) ||
              holdsDropEffect(tables.typing, t),
          )
        )
          fields.push(heldField(tables.typing, held));
      }
      const awaited =
        e.kind === "unary"
          ? tables.arenas.instanceOf(id).types.get(e.operand)!
          : "void";
      awaits.set(e, fields.length);
      fields.push({ name: "await", type: awaited });
      continue;
    }
    if (k.kind === "loop") {
      const s = k.s;
      const at = fields.length;
      if (s.kind === "forOf") {
        const iterators = tables.arenas.instanceOf(id).iterators === undefined ? undefined : tables.arenas.instanceOf(id).iterators.clone();
        const viaIterator =
          iterators === undefined ? undefined : iterators.get(s);
        const kept =
          viaIterator !== undefined
            ? iterated(tables, id, viaIterator)
            : iterated(tables, id, s.right);
        const ref =
          typeof kept === "string" ? undefined : tables.typing.rec(kept);
        const held = ref?.kind === "ref" ? ref.to : kept;
        const h =
          typeof held === "string" ? undefined : tables.typing.rec(held);
        // A `for await` loop holds its generator, or a count on its channel, and the future it awaits.
        if (s.await && h?.kind === "block") {
          fields.push({ name: "loop", type: held });
          fields.push({ name: "at", type: "i64" });
          const received = tables.typing.lower(h.of);
          fields.push({
            name: "await",
            type: tables.typing.leafFuture("receive", received),
          });
        } else if (s.await) {
          // In a generic body, a parameter standing for the generator awaits what its bound's `next()` gives.
          let generator = held;
          if (h !== undefined && h.kind === "param" && h.concrete !== undefined)
            generator = h.concrete!;
          const g =
            typeof generator === "string"
              ? undefined
              : tables.typing.rec(generator);
          // A boxed one awaits the boxed future its vtable's `next()` gives.
          const next =
            g?.kind === "generator"
              ? tables.typing.leafFuture("next", generator)
              : g?.kind === "dyn"
                ? lentNext(tables.typing, held)
                : promisedNext(tables.typing, held);
          fields.push({ name: "loop", type: kept });
          fields.push({ name: "at", type: "i64" });
          fields.push({ name: "await", type: next });
          if (tables.typing.endsWhenLeft(generator)) {
            ending = true;
            fields.push(...leftFields(tables, id, k.within));
          }
        } else {
          fields.push({ name: "loop", type: kept });
          fields.push({ name: "at", type: "i64" });
          if (viaIterator === undefined)
            for (const own of chosenIn(tables, id, s.right)?.made ?? [])
              fields.push({ name: LOOP_OWN, type: own.type });
        }
      }
      loops.set(s, at);
      continue;
    }
    if (k.kind === "finally") {
      const at = fields.length;
      fields.push(...leftFields(tables, id, k.within));
      finallies.set(k.s, at);
      continue;
    }
    const e = k.e;
    // An `if`'s names borrow from a place, unless that is a part of a value made for the test.
    if (e.kind === "matchesPattern") {
      if (
        concrete !== true ||
        chosenIn(tables, id, e.expr) !== undefined ||
        !loopOwns(tables, id, e.expr)
      )
        continue;
      const inst = tables.arenas.instanceOf(id);
      const type = inst.coercions.get(e.expr) ?? inst.types.get(e.expr)!;
      const at = fields.length;
      fields.push({ name: KEPT_SUBJECT, type: tables.typing.arrayType(type) });
      matches.set(e, at);
      continue;
    }
    if (e.kind !== "match") continue;
    const outside = concrete === true && lendsWhilePaused(tables, id, e);
    const held = temporariesOf(tables, id, e.subject);
    if (held.length > 0) {
      const field = heldField(tables.typing, held);
      if (tables.typing.readsWhenDropped(field.type)) reading = true;
      fields.push(field);
    }
    const inst = tables.arenas.instanceOf(id);
    const subject = fields.length;
    const type = inst.coercions.get(e.subject) ?? inst.types.get(e.subject)!;
    fields.push(
      outside
        ? { name: KEPT_SUBJECT, type: tables.typing.arrayType(type) }
        : { name: "match", type },
    );
    if (tables.typing.readsWhenDropped(type)) reading = true;
    const gives = inst.types.get(e);
    if (gives !== undefined && gives !== "void" && gives !== "never")
      fields.push({ name: "given", type: gives });
    matches.set(e, subject);
  }
  const made = tables.typing.rec(generator);
  // A generator that moved finds what its matches' disposers read by resuming, so one dropped
  // resumes to leave, as one stopped inside a `try` with a `finally` does. So does an async one left
  // in a `for await` loop of its own, to end the generator there.
  if (made.kind === "generator" && (made.async === true ? ending : reading))
    tables.typing.setRec(generator as GeneratorType, {
      ...made,
      finalizes: true as const,
    });
  // A generator moves between `next()` calls, taking along a loop's reference to a fixed array it
  // holds, and a variable's into one or into the object it owns as `this`; an async one's frame
  // stays where it is, and a copy of it takes them along.
  let moving = made.kind === "generator" && made.async === true;
  if (made.kind === "generator" && !moving) {
    let seen = new TypeSet<Type>();
    for (const f of fields) if (namesFixed(tables, f.type, seen)) moving = true;
    if (self !== undefined && !self.constructor && self.owned === true)
      moving = true;
  }
  if (copies.size > 0 || matches.size > 0 || moving)
    fields.push({ name: FRAME_AT, type: "usize" });
  // What `return(v)` and `throw(e)` hand a synchronous generator, and what an async one's
  // `next(x)` sends, held only until the resume point that takes it.
  if (made.kind === "generator" && made.async !== true) {
    if (made.returns !== undefined)
      fields.push({ name: GIVEN_RETURN, type: made.returns });
    if (made.throws !== undefined)
      fields.push({ name: GIVEN_ERROR, type: made.throws });
  }
  if (
    made.kind === "generator" &&
    made.async === true &&
    made.sends !== undefined
  ) {
    fields.push({ name: GIVEN_SENT, type: made.sends });
    fields.push({ name: GIVEN_SENT_HAS, type: "boolean" });
  }
  tables.typing.setFrame(generator, fields);
  tables.arenas.instanceMut(id).frame = {
    locals,
    loops,
    awaits,
    matches,
    finallies,
    copies,
    lent,
  };
}

// What a `for await` loop or a pausing `finally` keeps in the frame while it awaits cleanup
// before carrying on the way the region was left. An error raised in it goes to the `catch` of
// the `try` with the id `within`, or out.
function leftFields(
  tables: Ref<Tables>,
  id: InstanceId,
  within: usize | undefined,
): Field[] {
  const inst = tables.arenas.instanceOf(id);
  const r = tables.typing.recOf(inst.future ?? inst.generator);
  let fields: Field[] = [{ name: LEFT_BY, type: "i32" }];
  const gives =
    r?.kind === "future"
      ? r.gives
      : r?.kind === "generator"
        ? r.returns
        : undefined;
  if (gives !== undefined && gives !== "void" && gives !== "never")
    fields.push({ name: LEFT_RETURN, type: gives });
  const error =
    within !== undefined
      ? inst.caught.getById(within)
      : r?.kind === "future" || r?.kind === "generator"
        ? r.throws
        : undefined;
  if (error !== undefined && error !== "never")
    fields.push({ name: LEFT_ERROR, type: error });
  return fields;
}

// What a frame keeps: a variable, the future an `await` waits on, a `for...of` loop's state,
// the subject of a match or an `if`'s pattern whose names are used across a pause, or the exit
// state of a `try` whose `finally` pauses. `within` is the id of the innermost `try` with a
// `catch` the loop or `try` is inside.
type Kept =
  | { kind: "local"; local: LocalId }
  | { kind: "await"; e: Expr }
  | { kind: "loop"; s: Stmt; within: usize | undefined }
  | { kind: "match"; e: Expr }
  | { kind: "finally"; s: Stmt; within: usize | undefined };

// Adds what `n` keeps in the frame to `met`, in the order it is made: a variable after the value
// it starts with, a subject before the names bound from it. A closure keeps its own.
function keptIn(
  locals: Ref<Instance["locals"]>,
  caught: Ref<Instance["caught"]>,
  n: AnyNode,
  met: Mut<Kept[]>,
  within?: usize,
): void {
  const closure =
    (n.of === "expr" &&
      (n.node.kind === "arrow" || n.node.kind === "function")) ||
    (n.of === "stmt" && n.node.kind === "function");
  if (n.of === "declarator") {
    if (n.node.init !== undefined)
      keptIn(locals, caught, { of: "expr", node: n.node.init! }, met, within);
    keptIn(locals, caught, { of: "pattern", node: n.node.target }, met, within);
  } else if (n.of === "stmt" && n.node.kind === "forOf") {
    keptIn(locals, caught, { of: "expr", node: n.node.right }, met, within);
    met.push({ kind: "loop", s: { ...n.node }, within });
    forEachChild(n.clone(), (c) => {
      if (c.of !== "expr") keptIn(locals, caught, c, met, within);
    });
  } else if (n.of === "expr" && n.node.kind === "match") {
    keptIn(locals, caught, { of: "expr", node: n.node.subject }, met, within);
    if (pausesIn({ of: "expr", node: n.node }))
      met.push({ kind: "match", e: { ...n.node } });
    for (const arm of n.node.arms)
      keptIn(locals, caught, { of: "matchArm", node: arm }, met, within);
  } else if (
    n.of === "stmt" &&
    n.node.kind === "if" &&
    n.node.cond.kind === "matchesPattern" &&
    bindings(n.node.cond.pattern).length > 0 &&
    pausesIn({ of: "stmt", node: n.node })
  ) {
    keptIn(locals, caught, { of: "expr", node: n.node.cond.expr }, met, within);
    met.push({ kind: "match", e: cloneExpr(n.node.cond) });
    keptIn(
      locals,
      caught,
      { of: "pattern", node: n.node.cond.pattern },
      met,
      within,
    );
    keptIn(locals, caught, { of: "stmts", node: n.node.then }, met, within);
    if (n.node.else !== undefined)
      keptIn(locals, caught, { of: "stmts", node: n.node.else! }, met, within);
  } else if (n.of === "stmt" && n.node.kind === "try") {
    // The error a `catch` names is there before its handler runs.
    const hasHandler =
      n.node.handler !== undefined && caught.get(n.node) !== undefined;
    const block = hasHandler ? n.node.id : within;
    if (
      n.node.finalizer !== undefined &&
      pausesIn({ of: "stmts", node: n.node.finalizer! })
    )
      met.push({ kind: "finally", s: { ...n.node }, within });
    keptIn(locals, caught, { of: "stmts", node: n.node.block }, met, block);
    if (hasHandler) {
      if (n.node.param !== undefined) meet(locals, n, met);
      keptIn(
        locals,
        caught,
        { of: "stmts", node: n.node.handler! },
        met,
        within,
      );
    }
    if (n.node.finalizer !== undefined)
      keptIn(
        locals,
        caught,
        { of: "stmts", node: n.node.finalizer! },
        met,
        within,
      );
  } else if (!closure)
    forEachChild(n.clone(), (c) => keptIn(locals, caught, c, met, within));
  if (n.of === "expr" && n.node.kind === "unary" && n.node.op === "await")
    met.push({ kind: "await", e: { ...n.node } });
  meet(locals, n, met);
}

// Adds the variable `n` declares or names, if any.
function meet(
  locals: Ref<Instance["locals"]>,
  n: Ref<AnyNode>,
  met: Mut<Kept[]>,
): void {
  const at = nodeIdOf(n);
  const local = at < 0 ? undefined : locals.getById(at as usize);
  if (local !== undefined) met.push({ kind: "local", local });
}

// Whether a name some arm of a match binds points into the subject the match made while that arm
// is paused. A copy of such a pointer, in an array or handed to another generator, isn't found
// when the frame moves, so the subject can't live in the frame. Only a guarded arm's names point
// there: an arm with no guard moves the parts out, or points at copies of them. A subject read out
// of a value made for it, as `r.a.b` is out of the copy of an `Rc`'s field, is borrowed by every
// arm, and that value is gone by the pause.
function lendsWhilePaused(
  tables: Mut<Tables>,
  id: InstanceId,
  e: Ref<Extract<Expr, { kind: "match" }>>,
): boolean {
  if (
    chosenIn(tables, id, e.subject) !== undefined ||
    !loopOwns(tables, id, e.subject)
  )
    return false;
  const inst = tables.arenas.instanceOf(id);
  if (
    !made(
      tables.typing,
      inst.types,
      inst.coercions,
      inst.calls,
      inst.copiesOut,
      tables.computed,
      tables.jsMembers,
      tables.jsStatics,
      tables.jsExports,
      tables.rewrites,
      cloneExpr(e.subject),
    )
  )
    return true;
  if (!needsDrop(tables.typing, inst.types.get(e.subject))) return false;
  for (const arm of e.arms) {
    if (arm.guard === undefined || !pausesIn({ of: "matchArm", node: arm }))
      continue;
    for (const b of bindings(arm.pattern)) {
      const local = inst.locals.getById(b.id);
      const info = inst.patterns.getById(b.id);
      if (local === undefined || info === undefined || info.kind !== "any")
        continue;
      const type = tables.arenas.localOf(local).type;
      if (tables.typing.kindOf(type) === "ref" && type !== info.type)
        return true;
    }
  }
  return false;
}

// The frame field owning temporaries of the types `held`.
function heldField(typing: Mut<Typing>, held: Type[]): Field {
  const of = held.length === 1 ? held[0]! : typing.tupleType(held);
  return { name: HELD_TEMPORARIES, type: typing.blockType("Held", of) };
}

// Every type a temporary made for a match's subject or an awaited value may have, that value aside.
function temporariesOf(
  tables: Mut<Tables>,
  id: InstanceId,
  subject: Ref<Expr>,
): Type[] {
  let within: Expr[] = [];
  walkWhile({ of: "expr", node: cloneExpr(subject) }, (n) => {
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (n.of !== "expr") return true;
    within.push(cloneExpr(n.node));
    return n.node.kind !== "arrow" && n.node.kind !== "function";
  });
  const inst = tables.arenas.instanceOf(id);
  let found: Type[] = [];
  for (const e of within) {
    const [type, to] = [inst.types.get(e), inst.coercions.get(e)];
    if (e.id === subject.id && to === undefined) continue;
    const own = made(
      tables.typing,
      inst.types,
      inst.coercions,
      inst.calls,
      inst.copiesOut,
      tables.computed,
      tables.jsMembers,
      tables.jsStatics,
      tables.jsExports,
      tables.rewrites,
      cloneExpr(e),
    );
    for (const t of [own ? type : undefined, to])
      if (t !== undefined && !found.includes(t) && needsDrop(tables.typing, t))
        found.push(t);
  }
  return found;
}

// Whether a match or one arm of it pauses, outside the functions written in it.
function pausesIn(at: AnyNode): boolean {
  let found: boolean[] = [];
  walkWhile(at, (n) => {
    if (found.length > 0) return false;
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" || n.node.kind === "function")
    )
      return false;
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (pausesHere(n)) found.push(true);
    return found.length === 0;
  });
  return found.length > 0;
}

// Resolves every name and gives every value expression a type. Codegen trusts the result.
// A function body is checked when first needed, so return types can be inferred in any order.
// Names an export can't take in C: its and C++'s keywords and the standard type names a header
// uses. The C functions the runtime and its IR call come in as `check`'s `exportsToC`.
export const C_KEYWORDS = new Set([
  "auto",
  "break",
  "case",
  "char",
  "const",
  "continue",
  "default",
  "do",
  "double",
  "else",
  "enum",
  "extern",
  "float",
  "for",
  "goto",
  "if",
  "inline",
  "int",
  "long",
  "register",
  "restrict",
  "return",
  "short",
  "signed",
  "sizeof",
  "static",
  "struct",
  "switch",
  "typedef",
  "union",
  "unsigned",
  "void",
  "volatile",
  "while",
  "bool",
  "true",
  "false",
  "size_t",
  "ptrdiff_t",
  "int8_t",
  "int16_t",
  "int32_t",
  "int64_t",
  "uint8_t",
  "uint16_t",
  "uint32_t",
  "uint64_t",
  "class",
  "namespace",
  "template",
  "this",
  "new",
  "delete",
  "public",
  "private",
  "protected",
  "virtual",
  "operator",
  "friend",
  "using",
  "try",
  "catch",
  "throw",
  "typename",
  "explicit",
  "mutable",
  "nullptr",
  "decltype",
  "constexpr",
  "noexcept",
  "export",
  "and",
  "or",
  "not",
  "xor",
]);

// A const's function type gives the arrow it holds the parameter, result and error types the
// arrow leaves unwritten, as TypeScript's contextual typing does.
/** @throws {CompileError} */
function typedBy(
  arrow: Extract<Expr, { kind: "arrow" }>,
  fn: Signature | undefined,
): Extract<Expr, { kind: "arrow" }> {
  if (fn === undefined) return arrow;
  // Expand a trailing tuple-typed rest parameter in the signature when the arrow takes positional
  // parameters instead of a matching rest parameter.
  let fnParams: {
    type: TypeNode | undefined;
    optional: boolean;
    rest: boolean;
  }[] = [];
  let fnHasRest = false;
  const lastFnRest =
    fn.params.length > 0 && fn.params[fn.params.length - 1]!.rest;
  const arrowMatchesRest =
    lastFnRest &&
    arrow.params.length === fn.params.length &&
    arrow.params[arrow.params.length - 1]!.rest;
  let tupleRest: Extract<TypeNode, { kind: "tuple" }> | undefined = undefined;
  if (lastFnRest && !arrowMatchesRest) {
    const lastType: Ref<TypeNode | undefined> =
      fn.params[fn.params.length - 1]!.type;
    if (lastType !== undefined) {
      const inner: Ref<TypeNode> =
        lastType.kind === "operator" && lastType.op === "readonly"
          ? lastType.type
          : lastType;
      if (inner.kind === "tuple") {
        let hasMidRest = false;
        for (let ei: usize = 0; ei + 1 < inner.elements.length; ei++)
          if (inner.elements[ei]!.rest) hasMidRest = true;
        if (!hasMidRest) tupleRest = inner.clone();
      }
    }
  }
  if (tupleRest !== undefined) {
    for (let i: usize = 0; i + 1 < fn.params.length; i++) {
      const p: Ref<Param> = fn.params[i]!;
      fnParams.push({
        type: p.type === undefined ? undefined : cloneTypeNode(p.type!),
        optional: p.optional,
        rest: false,
      });
    }
    for (const el of tupleRest.elements) {
      fnParams.push({
        type: cloneTypeNode(el.type),
        optional: el.optional,
        rest: el.rest,
      });
      if (el.rest) fnHasRest = true;
    }
  } else {
    for (const p of fn.params) {
      fnParams.push({
        type: p.type === undefined ? undefined : cloneTypeNode(p.type!),
        optional: p.optional,
        rest: p.rest,
      });
      if (p.rest) fnHasRest = true;
    }
  }
  if (arrow.params.length > fnParams.length && !fnHasRest) {
    const extra: Ref<Param> = arrow.params[fnParams.length]!;
    const name = extra.pattern.kind === "ident" ? extra.pattern.name : "";
    const one = fnParams.length === 1;
    const key =
      name === ""
        ? one
          ? "check.constArrowExtraOne"
          : "check.constArrowExtra"
        : one
          ? "check.constArrowExtraNamedOne"
          : "check.constArrowExtraNamed";
    throw catalogued(
      "E0506",
      key,
      [`${fnParams.length}`, name],
      extra.start,
      extra.end,
    );
  }
  let params: Param[] = [];
  for (let i: usize = 0; i < arrow.params.length; i++) {
    const p: Ref<Param> = arrow.params[i]!;
    if (p.type !== undefined || i >= fnParams.length) params.push({ ...p });
    else
      params.push({
        ...p,
        type:
          fnParams[i]!.type === undefined
            ? undefined
            : cloneTypeNode(fnParams[i]!.type!),
        optional: p.optional || fnParams[i]!.optional,
      });
  }
  return {
    ...arrow,
    params,
    returnType: arrow.returnType ?? fn.returns,
    throws: arrow.throws ?? fn.throws,
  };
}

// A name a program could have written, which is not one starting `_` to say it is meant to be.
const SHADOWABLE = /^[A-Za-z$][\w$]*$/;

const MEMBERS = new Set([
  "field",
  "method",
  "constructor",
  "get",
  "set",
  "index",
  "staticBlock",
]);

// A macro takes the declaration it is applied to, and no type parameters.
/** @throws {CompileError} */
function macroShape(f: Ref<Declared>) {
  if (f.lint === true) {
    lintShape(f);
    return;
  }
  const name = f.name.replace(/-fsh\d+$/, "");
  if (f.typeParams.length > 0)
    throw catalogued(
      "E1103",
      "check.macroTypeParams",
      [name],
      f.typeParams[0]!.start,
      f.typeParams[0]!.end,
    );
  if (f.params.length === 0 || f.params.some((p) => p.rest))
    throw catalogued("E1103", "check.macroParams", [name], f.start, f.end);
  // `AstStmt[]` is a codemod's whole file; a decorator applying one is refused where it runs.
  const written = cloneParam(f.params[0]!).type;
  const list = written?.kind === "array";
  const t = written?.kind === "array" ? written.element : written;
  if (
    t?.kind !== "ref" ||
    (t.name !== "Ast" && t.name !== "AstStmt") ||
    t.args.length > 0 ||
    (list && t.name !== "AstStmt")
  ) {
    throw catalogued(
      "E1103",
      "check.macroParamType",
      [],
      f.params[0]!.start,
      f.params[0]!.end,
    );
  }
  if (f.returnType === undefined)
    throw catalogued("E1103", "check.macroReturns", [name], f.start, f.end);
}

// A `lint function` takes one declaration and gives what it finds there.
/** @throws {CompileError} */
function lintShape(f: Ref<Declared>) {
  const shape = `as in 'lint function ${f.name.replace(/-fsh\d+$/, "")}(input: AstStmt): AstLint[]'`;
  if (f.typeParams.length > 0)
    throw new CompileError(
      "E1103",
      `a lint takes no type parameters, ${shape}`,
      f.typeParams[0]!.start,
      f.typeParams[0]!.end,
    );
  if (f.params.length !== 1 || f.params[0]!.rest)
    throw new CompileError(
      "E1103",
      `a lint takes the declaration it reads and nothing else, ${shape}`,
      f.start,
      f.end,
    );
  const t = cloneParam(f.params[0]!).type;
  if (
    t?.kind !== "ref" ||
    (t.name !== "Ast" && t.name !== "AstStmt") ||
    t.args.length > 0
  ) {
    throw new CompileError(
      "E1103",
      "a lint's parameter takes the declaration it reads, so its type is 'Ast' or 'AstStmt'",
      f.params[0]!.start,
      f.params[0]!.end,
    );
  }
  if (f.returnType === undefined)
    throw new CompileError(
      "E1103",
      `a lint gives what it finds, so it says so, ${shape}`,
      f.start,
      f.end,
    );
}

// A library is checked with `exportsToC` holding the names C and the Fish runtime already use,
// which its exports can't take: it needs no `main`, and its exports cross to C.
// With `macros`, the program is the macros and what they use, checked to run them, with no `main`.
// With `module`, it may be a file another imports, checked on its own, so `main` is optional.
// An error it throws names local declarations as they were written.
/** @throws {CompileError} */
export function check(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false = false,
  macros = false,
  module = false,
): Checked {
  return checkKeeping(compilation, written, exportsToC, macros, module).checked;
}

// Asynchronous `check` that runs independent move checks across worker threads and merges
// their recorded codegen tables and diagnostics in deterministic order.
/** @throws {CompileError} */
export async function checkAsync(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false = false,
  macros = false,
  module = false,
): Promise<Checked> {
  return (
    await checkKeepingAsync(compilation, written, exportsToC, macros, module)
  ).checked;
}

// `check`, giving back what the checker kept besides its tables as well, which `fishc watch`
// holds for its next build of the same program.
/** @throws {CompileError} */
export function checkKeeping(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false,
  macros: boolean,
  module: boolean,
): { checked: Checked; parts: CheckerParts | undefined } {
  let { checked, parts } = checkAll(
    compilation,
    written,
    exportsToC,
    macros,
    module,
  );
  return finalizeChecked(checked, parts, macros);
}

/** @throws {CompileError} */
export async function checkKeepingAsync(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false,
  macros: boolean,
  module: boolean,
): Promise<{ checked: Checked; parts: CheckerParts | undefined }> {
  let { checked, parts } = await checkAllAsync(
    compilation,
    written,
    exportsToC,
    macros,
    module,
  );
  return finalizeChecked(checked, parts, macros);
}

function finalizeChecked(
  checked: Checked,
  parts: CheckerParts,
  macros: boolean,
): { checked: Checked; parts: CheckerParts | undefined } {
  let keptChecked = checked;
  if (
    keptChecked.tables.session.timings !== undefined &&
    keptChecked.tables.session.timings.memory !== undefined
  ) {
    const counts = tableCounts(keptChecked);
    keptChecked.tables.session.timings.tables = counts;
  }
  let renamed: CompileError[] = [];
  while (keptChecked.warnings.length > 0)
    renamed.push(
      named(keptChecked.warnings.shift()!, copyNames(keptChecked.tables.names)),
    );
  while (renamed.length > 0) keptChecked.warnings.push(renamed.shift()!);
  if (!macros && keptChecked.tables.session.plain === true) {
    dropTrees(keptChecked.tables);
    return { checked: keptChecked, parts: undefined };
  }
  return { checked: keptChecked, parts };
}

// Drops the syntax only checking reads, for a build that checks the program once: each rewritten
// body holds its replacements by now, and codegen reads the bodies it compiles and no class node.
function dropTrees(tables: Mut<Tables>): void {
  tables.rewrites = new Rewrites();
  tables.arenas.dropUncompiled();
  tables.arenas.dropClassNodes();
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
    calls.entries += x.calls.size;
    for (const [k] of x.calls.entries()) calls.keys += k.end - k.start;
    for (const [k] of x.setters.entries()) {
      setters.entries++;
      setters.keys += k.end - k.start;
    }
    coercions.entries += x.coercions.size;
    for (const [k] of x.coercions.entries()) coercions.keys += k.end - k.start;
    jumps.entries += x.jumps.size;
    for (const v of x.jumps.values()) jumps.values += v.end - v.start;
    borrowsFrom.entries += x.borrowsFrom.size;
    for (const [k] of x.borrowsFrom.entries())
      borrowsFrom.keys += k.end - k.start;
    for (const v of x.borrowsFrom.values())
      for (const e of v) borrowsFrom.values += e.end - e.start;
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
  const mb = (n: usize) =>
    `${((n as f64) / 1048576).toFixed(1)} MB`.padStart(12);
  const row = (name: string, c: Ref<Counted>) =>
    `${name.padEnd(12)}${`${c.entries}`.padStart(12)}${mb(c.keys)}${mb(c.values)}\n`;
  let out = `${arenas.instanceCount()} instances, ${checked.tables.counts.checks} checks, ${arenas.bodyCount()} bodies, ${arenas.loweredCount()} lowered apart, ${arenas.classCount()} classes\n`;
  out += `${"table".padEnd(12)}${"entries".padStart(12)}${"key spans".padStart(12)}${"value spans".padStart(12)}\n`;
  out +=
    row("types", types) +
    row("locals", locals) +
    row("calls", calls) +
    row("setters", setters) +
    row("coercions", coercions) +
    row("jumps", jumps);
  out +=
    row("borrowsFrom", borrowsFrom) +
    row("raises", raises) +
    row("caught", caught) +
    row("patterns", patterns) +
    row("copiesOut", copiesOut);
  return out;
}

// The body a class's member key names: `m`, `static m`, `get x`, `set x`, `static get x`.
function memberBody(info: Ref<ClassInfo>, key: string): BodyId | undefined {
  if (key.startsWith("static ")) return info.statics.get(key.slice(7));
  if (key.startsWith("get ")) return info.getters.get(key.slice(4));
  if (key.startsWith("set ")) return info.setters.get(key.slice(4));
  return info.methods.get(key);
}

// Gives the member of `node` that `key` names the statements `statements`.
function memberWithBody(
  node: Mut<ClassNode>,
  key: string,
  statements: Ref<Stmt[]>,
): void {
  membersWith(node.members, key, statements);
}

// Leaves each member's statements out.
function withoutBodies(members: Mut<ClassMember[]>): void {
  for (let i: usize = 0; i < members.length; i++) {
    let m: Mut<ClassMember> = members[i]!;
    switch (m.kind) {
      case "constructor":
        m.body = undefined;
        break;
      case "method":
        m.body = undefined;
        break;
      case "get":
        m.body = undefined;
        break;
      case "set":
        m.body = undefined;
        break;
    }
  }
}

function membersWith(
  members: Mut<ClassMember[]>,
  key: string,
  statements: Ref<Stmt[]>,
): void {
  for (let i: usize = 0; i < members.length; i++) {
    if (memberKey(members[i]!) !== key) continue;
    let updated: ClassMember | undefined = undefined;
    {
      const m: Ref<ClassMember> = members[i]!;
      switch (m.kind) {
        case "method":
          updated = { ...m.clone(), body: cloneStmts(statements) };
          break;
        case "get":
          updated = { ...m.clone(), body: cloneStmts(statements) };
          break;
        case "set":
          updated = { ...m.clone(), body: cloneStmts(statements) };
          break;
      }
    }
    if (updated !== undefined) members[i] = updated;
  }
}

// Whether a class member has a private name.
function privateMember(m: Ref<ClassMember>): boolean {
  if (
    m.kind !== "field" &&
    m.kind !== "method" &&
    m.kind !== "get" &&
    m.kind !== "set"
  )
    return false;
  const name: Ref<PropertyName> = m.name;
  return typeof name === "string" && name.startsWith("#");
}

// One file's linked statements lowered as `lowered` lowers the whole program's, for a file read
// again into a kept check, or why a pass that reads the whole program means it can't be: a local
// type the file's bodies hoist, a private name, whose separation reads every class, a class
// factory, whose classes depend on the file declaring it, or a timer,
// which can make `main` async.
/** @throws {CompileError} */
export function loweredFile(
  tables: Mut<Tables>,
  given: Stmt[],
  library: boolean,
): { statements: Stmt[]; fallback: string | undefined } {
  let written = given;
  lowerClassExpressions(written);
  if (holdsClassFactory(written))
    return {
      statements: [],
      fallback: "the file declares or applies a class factory",
    };
  written = lowerOverloads(tables.ids, written);
  if (
    holdsNode(
      { of: "stmts", node: written },
      (n) =>
        (n.of === "expr" &&
          n.node.kind === "ident" &&
          TIMER_GLOBALS.has(n.node.name)) ||
        (n.of === "expr" &&
          n.node.kind === "member" &&
          n.node.name === "nextTick" &&
          n.node.object.kind === "ident" &&
          n.node.object.name === "process") ||
        (n.of === "classMember" && privateMember(n.node)) ||
        (n.of === "expr" &&
          n.node.kind === "member" &&
          typeof n.node.name === "string" &&
          n.node.name.startsWith("#")),
    )
  )
    return {
      statements: [],
      fallback: "the file uses a timer or a private name",
    };
  if (tables.timerMains.size > 0 && !library)
    return { statements: [], fallback: "the program's main runs timers" };
  localKeys(written);
  if (
    holdsNode(
      { of: "stmts", node: written },
      (n) =>
        n.of === "objectProp" &&
        (n.node.kind === "method" ||
          n.node.kind === "get" ||
          n.node.kind === "set"),
    )
  )
    return {
      statements: [],
      fallback: "the file has methods in object literals",
    };
  if (hoistLocals(tables, written).hoisted.length > 0)
    return { statements: [], fallback: "the file declares local types" };
  if (tables.topKeys === undefined)
    return { statements: [], fallback: "the program's keys weren't kept" };
  lowerKeysWith(written, tables.topKeys!);
  lowerFunctionExpressions(tables, written);
  lowerSequenceStatements(tables, written);
  lowerThisParams(tables, written);
  lowerDefaults(tables, written);
  return { statements: written, fallback: undefined };
}

// What declaring a program's top-level statements makes, before any body is checked: its
// classes, generic classes and enums, the bodies of its functions and consts, the arrows held by
// typed consts, and the errors declaring them gave.
type TopLevel = {
  classes: Map<string, ClassId>;
  templates: Map<string, ClassNode & { name: string }>;
  enums: Map<string, EnumInfo>;
  funcs: BodyId[];
  macroBodies: Set<BodyId>;
  typedArrows: {
    body: BodyId;
    type: TypeNode;
    arrow: Span & { throws?: TypeNode };
    name: string;
  }[];
  errors: CompileError[];
  unending: boolean;
};

// `const { host, port } = config` at the top level: a const computed while compiling destructures
// the value once and gives its parts as an object, and each name is a const reading its part.
/** @throws {CompileError} */
function destructuredConsts(
  ids: Mut<Ids>,
  d: Ref<Declarator>,
): (Func & { comptime: "const" })[] {
  let bound: { name: string; start: usize; end: usize }[] = [];
  boundNames(d.target, bound);
  const whole = `{ ${bound.map((b) => b.name).join(", ")} }`;
  let out: (Func & { comptime: "const" })[] = [];
  for (let i: usize = 0; i < bound.length; i++) {
    const b: Ref<{ name: string; start: usize; end: usize }> = bound[i]!;
    if (["undefined", "console", "print"].includes(b.name))
      throw catalogued(
        "E0407",
        "check.constNameTaken",
        [b.name],
        b.start,
        b.end,
      );
    const part: Expr = {
      id: nextId(ids),
      kind: "member",
      object: {
        id: nextId(ids),
        kind: "ident",
        name: whole,
        start: b.start,
        end: b.end,
      },
      name: `v${i}`,
      optional: false,
      start: b.start,
      end: b.end,
    };
    const giving: Stmt = {
      id: nextId(ids),
      kind: "return",
      value: part,
      start: b.start,
      end: b.end,
    };
    out.push({
      id: nextId(ids),
      kind: "function",
      async: false,
      generator: false,
      macro: false,
      typeParams: [],
      params: [],
      name: `const ${b.name}`,
      returnType: undefined,
      body: [giving],
      start: b.start,
      end: b.end,
      comptime: "const" as const,
    });
  }
  const init: Ref<Expr> = d.init!;
  // One that awaits is made at start-up from a single expression.
  const async = awaitsIn(init);
  const declared: Stmt = {
    id: nextId(ids),
    kind: "let",
    keyword: "const",
    declarations: [
      {
        id: nextId(ids),
        target: clonePattern(d.target),
        type: d.type === undefined ? undefined : cloneTypeNode(d.type!),
        init: cloneExpr(init),
        start: d.start,
        end: d.end,
      },
    ],
    start: d.start,
    end: d.end,
  };
  const giving: Stmt = {
    id: nextId(ids),
    kind: "return",
    value: async ? partsAwaited(ids, d) : partsObject(ids, bound, d),
    start: d.start,
    end: d.end,
  };
  out.push({
    id: nextId(ids),
    kind: "function",
    async,
    generator: false,
    macro: false,
    typeParams: [],
    params: [],
    name: `const ${whole}`,
    returnType: undefined,
    body: async ? [giving] : [declared, giving],
    start: d.start,
    end: d.end,
    comptime: "const" as const,
  });
  return out;
}

// Declares each top-level statement in order, so a name is checked against those before it.
/** @throws {CompileError} */
function declareTop(
  tables: Mut<Tables>,
  program: Ref<Stmt[]>,
  decls: Mut<Declarations>,
): TopLevel {
  let top: TopLevel = {
    classes: new Map<string, ClassId>(),
    templates: new Map<string, ClassNode & { name: string }>(),
    enums: new Map<string, EnumInfo>(),
    funcs: [],
    macroBodies: new Set<BodyId>(),
    typedArrows: [],
    errors: [],
    unending: false,
  };
  let traitAliases = new Set<string>();
  let mergedCount = new Map<string, usize>();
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
      const trait =
        s.kind === "typeAlias" ? traitAlias(tables.ids, s) : undefined;
      if (s.kind === "typeAlias" && trait === undefined) {
        // An alias's lifetimes, like a class's, are checked and erased.
        if (s.typeParams.some(isLifetime))
          decls.slots.set(s.name, s.typeParams.map(isLifetime));
        let alias = cloneTypeAlias(s);
        if (s.typeParams.some(isLifetime))
          alias.typeParams = alias.typeParams.filter((p) => !isLifetime(p));
        const named = namedIn(top, decls, s.name);
        addAlias(decls.aliases, alias, named);
        continue;
      }
      if (trait !== undefined) {
        typeName(
          trait.name,
          { start: s.start, end: s.end },
          decls.aliases.has(trait.name) || namedIn(top, decls, trait.name),
        );
        traitAliases.add(trait.name);
        decls.interfaces.set(trait.name, trait);
        continue;
      }
      if (s.kind === "interface") {
        const existing = decls.interfaces.get(s.name);
        if (
          existing !== undefined &&
          !traitAliases.has(s.name) &&
          existing.js === undefined &&
          s.js === undefined
        ) {
          let merged = cloneInterface(existing);
          if (merged.typeParams.length !== s.typeParams.length) {
            throw catalogued(
              "E0402",
              "resolve.interfaceMergeTypeParamCount",
              [s.name, `${merged.typeParams.length}`, `${s.typeParams.length}`],
              s.start,
              s.end,
            );
          }
          let checkParams = false;
          for (let k: usize = 0; k < merged.typeParams.length; k++) {
            const p1: Ref<TypeParam> = merged.typeParams[k]!;
            const p2: Ref<TypeParam> = s.typeParams[k]!;
            if (p1.name !== p2.name) {
              throw catalogued(
                "E0402",
                "resolve.interfaceMergeTypeParamName",
                [s.name, p1.name, p2.name],
                p2.start,
                p2.end,
              );
            }
            if (
              p1.modifiers.length !== p2.modifiers.length ||
              p1.modifiers.some((m, j) => m !== p2.modifiers[j as usize])
            ) {
              throw catalogued(
                "E0402",
                "resolve.interfaceMergeTypeParamModifier",
                [s.name, p1.name],
                p2.start,
                p2.end,
              );
            }
            if (
              (p1.constraint === undefined) !==
              (p2.constraint === undefined)
            ) {
              throw catalogued(
                "E0402",
                "resolve.interfaceMergeTypeParamConstraint",
                [
                  s.name,
                  p1.name,
                  p1.constraint === undefined ? "none" : "a constraint",
                  p2.constraint === undefined ? "none" : "a constraint",
                ],
                p2.start,
                p2.end,
              );
            }
            if (p1.default === undefined && p2.default !== undefined) {
              merged.typeParams[k]!.default = cloneTypeNode(p2.default!);
            } else if (p2.default !== undefined) {
              checkParams = true;
            }
            if (p2.constraint !== undefined) checkParams = true;
          }
          if (checkParams) {
            let list: TypeParam[][] = [];
            const prevList = decls.mergedTypeParams.get(s.name);
            if (prevList !== undefined) {
              for (const entry of prevList)
                list.push(entry.map((p) => cloneTypeParam(p)));
            }
            list.push(s.typeParams.map((p) => cloneTypeParam(p)));
            decls.mergedTypeParams.set(s.name, list);
          }
          let origins = new Map<usize, usize>();
          const prevOrigins = decls.mergedInterfaces.get(s.name);
          if (prevOrigins !== undefined) {
            for (const [id, idx] of prevOrigins) origins.set(id, idx);
          } else {
            for (const ext of merged.extends) origins.set(ext.id, 0);
            for (const mem of merged.members) origins.set(mem.id, 0);
          }
          const declIdx: usize = mergedCount.get(s.name) ?? 1;
          mergedCount.set(s.name, declIdx + 1);
          for (const ext of s.extends) {
            origins.set(ext.id, declIdx);
            merged.extends.push(cloneTypeNode(ext));
          }
          for (const mem of s.members) {
            origins.set(mem.id, declIdx);
            merged.members.push(cloneTypeMember(mem));
          }
          decls.mergedInterfaces.set(s.name, origins);
          decls.interfaces.set(s.name, merged);
          continue;
        }
        typeName(
          s.name,
          s,
          decls.aliases.has(s.name) || namedIn(top, decls, s.name),
        );
        decls.interfaces.set(s.name, cloneInterface(s));
        if (s.jsClass !== undefined)
          tables.jsClasses.set(s.name, cloneInterface(s));
        continue;
      }
      if (s.kind === "class" && s.name !== undefined) {
        typeName(
          s.name,
          s,
          decls.aliases.has(s.name) || namedIn(top, decls, s.name),
        );
        // A class's lifetimes are checked and erased, never instanced, so they are set aside.
        const node = {
          ...s,
          id: nextId(tables.ids),
          name: s.name,
          typeParams: s.typeParams.filter((p) => !isLifetime(p)),
        };
        if (s.typeParams.some(isLifetime))
          decls.slots.set(s.name, s.typeParams.map(isLifetime));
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
        if (
          rust !== undefined &&
          tables.arenas.bodyOf(tables.arenas.classOf(declared).constructor)
            .rust === undefined
        ) {
          clearRequired(tables, declared);
        }
        // A `static readonly` field is a top-level const named `C.x`, which no source name can be.
        let statics: {
          name: string;
          init: Expr;
          type: TypeNode | undefined;
          start: usize;
          end: usize;
        }[] = [];
        for (const f of tables.arenas.classOf(declared).staticFields.values())
          statics.push({
            name: f.name,
            init: cloneExpr(f.init!),
            type: f.type === undefined ? undefined : cloneTypeNode(f.type!),
            start: f.start,
            end: f.end,
          });
        while (statics.length > 0) {
          const f = statics.shift()!;
          const start = f.init.start;
          const end = f.init.end;
          const giving: Stmt = {
            id: nextId(tables.ids),
            kind: "return",
            value: f.init,
            start,
            end,
          };
          const made: Func & { comptime: "const"; owner: ClassType } = {
            id: nextId(tables.ids),
            kind: "function",
            async: false,
            generator: false,
            macro: false,
            typeParams: [],
            params: [],
            name: `const ${s.name}.${f.name}`,
            returnType: f.type,
            body: [giving],
            start: f.start,
            end: f.end,
            comptime: "const",
            owner: type,
          };
          top.funcs.push(addBodyTo(tables, made));
        }
        // The static blocks run once while compiling, as a `comptime { }` block does, giving the
        // fields they assign as one const the fields read.
        const blocks = staticBlocks(tables.ids, s, s.name);
        if (blocks !== undefined) {
          const gives = blocks.gives;
          const name = gives
            ? `const ${staticBlockConst(s.name)}`
            : `comptime ${s.start}`;
          if (gives) {
            const made: Func & { comptime: "const"; owner: ClassType } = {
              id: nextId(tables.ids),
              kind: "function",
              async: false,
              generator: false,
              macro: false,
              typeParams: [],
              params: [],
              name,
              returnType: undefined,
              body: blocks.body,
              start: s.start,
              end: s.end,
              comptime: "const",
              owner: type,
            };
            top.funcs.push(addBodyTo(tables, made));
          } else {
            const made: Func & { comptime: "block"; owner: ClassType } = {
              id: nextId(tables.ids),
              kind: "function",
              async: false,
              generator: false,
              macro: false,
              typeParams: [],
              params: [],
              name,
              returnType: undefined,
              body: blocks.body,
              start: s.start,
              end: s.end,
              comptime: "block",
              owner: type,
            };
            top.funcs.push(addBodyTo(tables, made));
          }
        }
        continue;
      }
      // `declare const x: T;` and `declare let x: T;` name C globals, read and written inside
      // `unsafe`.
      if (s.kind === "declare" && s.body.kind === "let") {
        for (const d of s.body.declarations) {
          if (d.target.kind !== "ident")
            throw catalogued(
              "E1002",
              "check.cGlobalName",
              [],
              d.target.start,
              d.target.end,
            );
          if (d.type === undefined)
            throw catalogued(
              "E1002",
              "check.cGlobalType",
              [d.target.name],
              d.start,
              d.end,
            );
          if (d.init !== undefined)
            throw catalogued(
              "E1002",
              "check.cGlobalValue",
              [d.target.name],
              d.init!.start,
              d.init!.end,
            );
          tables.cGlobals.set(d.target.name, {
            type: cloneTypeNode(d.type!),
            mutable: s.body.keyword !== "const",
          });
        }
        continue;
      }
      // `declare function f(...): T;` names a C function, called inside `unsafe`.
      if (
        s.kind === "declare" &&
        s.body.kind === "function" &&
        !hasBody(s.body)
      ) {
        // `...args: CVarArgs` last makes it variadic, its fixed parameters the ones before.
        const rest = s.body.params.findIndex((p) => p.rest);
        let params = s.body.params.map((p) => cloneParam(p));
        if (rest >= 0) {
          const p: Ref<Param> = s.body.params[rest as usize]!;
          let varargs = false;
          if (p.type !== undefined) {
            const written: Ref<TypeNode> = p.type!;
            varargs =
              written.kind === "ref" &&
              written.name === "CVarArgs" &&
              written.args.length === 0;
          }
          if (!varargs || rest !== (params.length as i64) - 1)
            throw catalogued("E1002", "check.cVarArgsLast", [], p.start, p.end);
          params.pop();
        }
        const madeId = nextId(tables.ids);
        const declared = addBodyTo(tables, {
          ...s.body,
          params,
          id: madeId,
          body: [],
        });
        markForeign(tables, declared, undefined);
        if (rest >= 0) markVariadic(tables, declared);
        top.funcs.push(declared);
        continue;
      }
      // `export function f() {}` is an ordinary function, and in a library a C function too; an
      // exported macro is for other files.
      if (
        s.kind === "export" &&
        s.body.kind === "function" &&
        hasBody(s.body)
      ) {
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
      if (
        s.kind === "export" &&
        s.body.kind === "let" &&
        s.body.threadLocal === true
      ) {
        const none: TypeParam[] = [];
        const noParams: Param[] = [];
        const made = {
          kind: "function" as const,
          async: false,
          generator: false,
          macro: false,
          typeParams: none,
          params: noParams,
          start: s.start,
          end: s.end,
        };
        for (const d of s.body.declarations) {
          if (d.target.kind !== "ident")
            throw catalogued(
              "E1002",
              "check.threadLocalName",
              [],
              d.target.start,
              d.target.end,
            );
          if (["undefined", "console", "print"].includes(d.target.name))
            throw catalogued(
              "E0407",
              "check.constNameTaken",
              [d.target.name],
              d.target.start,
              d.target.end,
            );
          if (d.init === undefined)
            throw catalogued(
              "E0404",
              "check.threadLocalValue",
              [d.target.name],
              d.start,
              d.end,
            );
          const giving: Stmt = {
            id: nextId(tables.ids),
            kind: "return",
            value: cloneExpr(d.init!),
            start: d.init!.start,
            end: d.init!.end,
          };
          const initFn: Func & { comptime: "const" } = {
            ...made,
            id: nextId(tables.ids),
            name: `tls ${d.target.name}`,
            returnType:
              d.type === undefined ? undefined : cloneTypeNode(d.type!),
            body: [giving],
            start: d.start,
            end: d.end,
            comptime: "const" as const,
          };
          const bodyId = addBodyTo(tables, initFn);
          top.funcs.push(bodyId);
          tables.threadLocals.set(d.target.name, {
            body: bodyId,
            instance: undefined,
            type: undefined,
            exported: true,
            start: d.start,
            end: d.end,
          });
        }
        continue;
      }
      const declaration = unsupportedDeclaration(s);
      if (declaration !== undefined) throw declaration;
      if (s.kind === "empty") continue;
      // A top-level `const` is computed while compiling: comptime runs a function of no parameters
      // giving its value. A `comptime { }` block is a function giving nothing, run the same way.
      const none: TypeParam[] = [];
      const noParams: Param[] = [];
      const made = {
        kind: "function" as const,
        async: false,
        generator: false,
        macro: false,
        typeParams: none,
        params: noParams,
        start: s.start,
        end: s.end,
      };
      if (s.kind === "let" && s.keyword === "const") {
        for (const d of s.declarations) {
          if (d.target.kind !== "ident") {
            if (d.init === undefined)
              throw catalogued(
                "E0404",
                "check.topConstValue",
                [],
                d.start,
                d.end,
              );
            let consts = destructuredConsts(tables.ids, d);
            while (consts.length > 0)
              top.funcs.push(addBodyTo(tables, consts.shift()!));
            continue;
          }
          if (["undefined", "console", "print"].includes(d.target.name))
            throw catalogued(
              "E0407",
              "check.constNameTaken",
              [d.target.name],
              d.target.start,
              d.target.end,
            );
          if (d.init === undefined)
            throw catalogued(
              "E0404",
              "check.topConstValue",
              [],
              d.start,
              d.end,
            );
          // `const x = lazy(() => ...)`: the arrow is a function `lazy x`, which the first read of
          // `x` runs while the program runs, as Rust's LazyLock does.
          const lazyArrow = lazyInit(program, d.init);
          if (lazyArrow !== undefined) {
            if (
              lazyArrow.params.length > 0 ||
              lazyArrow.typeParams.length > 0 ||
              lazyArrow.async
            )
              throw catalogued(
                "E0801",
                "check.lazyInitializer",
                [],
                lazyArrow.start,
                lazyArrow.end,
              );
            let returnType =
              lazyArrow.returnType === undefined
                ? undefined
                : cloneTypeNode(lazyArrow.returnType!);
            if (d.type !== undefined) {
              const written: Ref<TypeNode> = d.type!;
              if (
                written.kind !== "ref" ||
                written.name !== "Lazy" ||
                written.args.length !== 1
              )
                throw catalogued(
                  "E0101",
                  "check.lazyType",
                  [],
                  written.start,
                  written.end,
                );
              if (returnType === undefined)
                returnType = cloneTypeNode(written.args[0]!);
            }
            const lifted = arrowFunction(
              tables.ids,
              `lazy ${d.target.name}`,
              { ...lazyArrow, returnType },
              { start: d.start, end: d.end },
            );
            top.funcs.push(addBodyTo(tables, lifted));
            continue;
          }
          // An arrow held by a const is the function declaration it amounts to; the const's
          // written type is checked against it once its body is.
          if (d.init.kind === "arrow") {
            const generic = d.init.typeParams.some((p) => !isLifetime(p));
            const signature = signatureIn(program, d.type);
            const genericType =
              signature !== undefined &&
              signature.typeParams.some((p) => !isLifetime(p));
            if (d.type !== undefined && (generic || genericType))
              throw catalogued(
                "E0801",
                "check.genericArrowConstType",
                [],
                d.type.start,
                d.type.end,
              );
            const typed = typedBy({ ...d.init }, signature);
            const lifted = arrowFunction(tables.ids, d.target.name, typed, {
              start: d.start,
              end: d.end,
            });
            const body = addBodyTo(tables, lifted);
            top.funcs.push(body);
            if (d.type !== undefined)
              top.typedArrows.push({
                body,
                type: cloneTypeNode(d.type!),
                arrow: {
                  start: d.init.start,
                  end: d.init.end,
                  throws:
                    d.init.throws === undefined
                      ? undefined
                      : cloneTypeNode(d.init.throws!),
                },
                name: d.target.name,
              });
            continue;
          }
          const giving: Stmt = {
            id: nextId(tables.ids),
            kind: "return",
            value: cloneExpr(d.init),
            start: d.init.start,
            end: d.init.end,
          };
          // One that awaits is made at start-up, so only its type is read from it: an async
          // body's, what it gives once awaited.
          const async = awaitsIn(d.init);
          const written =
            d.type === undefined ? undefined : cloneTypeNode(d.type!);
          const typeAt: Span =
            d.type === undefined
              ? { start: d.start, end: d.start }
              : { start: d.type.start, end: d.type.end };
          const returnType: TypeNode | undefined =
            async && written !== undefined
              ? {
                  id: nextId(tables.ids),
                  kind: "ref",
                  name: "Promise",
                  args: [written!],
                  start: typeAt.start,
                  end: typeAt.end,
                }
              : written;
          const constant: Func & { comptime: "const" } = {
            ...made,
            async,
            id: nextId(tables.ids),
            name: `const ${d.target.name}`,
            returnType,
            body: [giving],
            start: d.start,
            end: d.end,
            comptime: "const" as const,
          };
          top.funcs.push(addBodyTo(tables, constant));
        }
        continue;
      }
      if (s.kind === "comptime") {
        const block: Func & { comptime: "block" } = {
          ...made,
          id: nextId(tables.ids),
          name: `comptime ${s.start}`,
          returnType: undefined,
          body: [...s.body],
          comptime: "block" as const,
        };
        top.funcs.push(addBodyTo(tables, block));
        continue;
      }
      if (s.kind === "let" && s.threadLocal === true) {
        for (const d of s.declarations) {
          if (d.target.kind !== "ident")
            throw catalogued(
              "E1002",
              "check.threadLocalName",
              [],
              d.target.start,
              d.target.end,
            );
          if (["undefined", "console", "print"].includes(d.target.name))
            throw catalogued(
              "E0407",
              "check.constNameTaken",
              [d.target.name],
              d.target.start,
              d.target.end,
            );
          if (d.init === undefined)
            throw catalogued(
              "E0404",
              "check.threadLocalValue",
              [d.target.name],
              d.start,
              d.end,
            );
          const giving: Stmt = {
            id: nextId(tables.ids),
            kind: "return",
            value: cloneExpr(d.init!),
            start: d.init!.start,
            end: d.init!.end,
          };
          const initFn: Func & { comptime: "const" } = {
            ...made,
            id: nextId(tables.ids),
            name: `tls ${d.target.name}`,
            returnType:
              d.type === undefined ? undefined : cloneTypeNode(d.type!),
            body: [giving],
            start: d.start,
            end: d.end,
            comptime: "const" as const,
          };
          const bodyId = addBodyTo(tables, initFn);
          top.funcs.push(bodyId);
          tables.threadLocals.set(d.target.name, {
            body: bodyId,
            instance: undefined,
            type: undefined,
            exported: false,
            start: d.start,
            end: d.end,
          });
        }
        continue;
      }
      if (s.kind === "let" && isUsing(s.keyword))
        throw catalogued(
          "E0404",
          "check.topUsing",
          [s.keyword],
          s.start,
          s.end,
        );
      if (s.kind === "let")
        throw catalogued("E0404", "check.topLet", [], s.start, s.end);
      // Top-level code runs at start-up, but a library has none, and a `return` or a jump has nothing to leave.
      if (s.kind !== "function")
        throw catalogued(
          "E0404",
          "check.topLevelDeclarations",
          [],
          s.start,
          s.end,
        );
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
      if (!hasBody(s))
        throw catalogued(
          "E0410",
          "check.noImplementation",
          [s.name],
          s.start,
          s.end,
        );
      if (s.macro) macroShape(s);
      const declared = addBodyTo(tables, withBody({ ...s }));
      if (s.macro) top.macroBodies.add(declared);
      top.funcs.push(declared);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      recoverInto(top, writtenError(tables.files, e));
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
function declareEnumIn(
  tables: Mut<Tables>,
  top: Mut<TopLevel>,
  decls: Ref<Declarations>,
  e: Ref<Extract<Stmt, { kind: "enum" }>>,
): void {
  typeName(
    e.name,
    { start: e.start, end: e.end },
    decls.aliases.has(e.name) || namedIn(top, decls, e.name),
  );
  const declared = declareEnum(tables, e);
  top.enums.set(e.name, declared);
}

// A C or Rust function's body, which the program declares and doesn't write.
function markForeign(
  tables: Mut<Tables>,
  id: BodyId,
  rust: Body["rust"],
): void {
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
  const deprecated = deprecation(f.name, f.doc);
  const mustUse = markNote(f.marks, "mustUse");
  const budget = budgetMark(f.marks);
  const constantTime = hasConstantTimeMark(f.marks);
  const signalSafe = hasSignalSafeMark(f.marks);
  const kernel = hasKernelMark(f.marks);
  const noAlloc = hasNoAllocMark(f.marks);
  const contracts = extractContracts(tables.ids, f.marks);
  const unstable = unstability(f.name, f.doc);
  let body = tables.arenas.addBody(f);
  if (deprecated !== undefined) body.deprecated = deprecated;
  if (mustUse !== undefined) body.mustUse = mustUse;
  if (budget !== undefined) body.budget = budget;
  if (constantTime) body.constantTime = true;
  if (signalSafe) body.signalSafe = true;
  if (kernel) body.kernel = true;
  if (noAlloc) body.noAlloc = true;
  if (contracts !== undefined) body.contracts = contracts;
  if (unstable !== undefined) body.unstable = unstable;
  return body.bodyId;
}

// Whether a type of this name is declared so far.
function namedIn(
  top: Ref<TopLevel>,
  decls: Ref<Declarations>,
  name: string,
): boolean {
  return (
    top.classes.has(name) ||
    top.templates.has(name) ||
    decls.interfaces.has(name) ||
    top.enums.has(name)
  );
}

function recoverInto(top: Mut<TopLevel>, e: CompileError): void {
  if (e.code === "E0113") top.unending = true;
  for (const x of top.errors)
    if (x.start === e.start && x.end === e.end && x.message === e.message)
      return;
  top.errors.push(e);
}

// The parts of a function type a const's written type gives an arrow; a declared function's
// result type may be left unwritten.
type Signature = {
  typeParams: TypeParam[];
  params: Param[];
  returns: TypeNode | undefined;
  throws: TypeNode | undefined;
};

// The function type a const's written type is, through an alias taking no type parameters, or
// through `typeof` a top-level function or arrow const.
function signatureIn(
  program: Ref<Stmt[]>,
  type: Ref<TypeNode | undefined>,
): Signature | undefined {
  if (type === undefined) return undefined;
  if (type.kind === "query") {
    const target = identTypeName(type.target);
    return target !== undefined
      ? declaredSignatureIn(program, target)
      : undefined;
  }
  if (type.kind === "function")
    return signatureFrom(
      type.typeParams,
      type.params,
      type.returns,
      type.throws,
    );
  if (type.kind !== "ref" || type.args.length > 0) return undefined;
  for (const s of program) {
    if (
      s.kind !== "typeAlias" ||
      s.name !== type.name ||
      s.typeParams.length > 0
    )
      continue;
    return functionSignature(s.type);
  }
  return undefined;
}

function identTypeName(t: Ref<TypeNode>): string | undefined {
  return t.kind === "ref" ? t.name : undefined;
}

function functionSignature(t: Ref<TypeNode>): Signature | undefined {
  return t.kind === "function"
    ? signatureFrom(t.typeParams, t.params, t.returns, t.throws)
    : undefined;
}

// The parameter, result and error types a top-level function or arrow const writes, for `typeof`.
function declaredSignatureIn(
  program: Ref<Stmt[]>,
  name: string,
): Signature | undefined {
  for (const s of program) {
    const found =
      s.kind === "export"
        ? signatureNamed(s.body, name)
        : signatureNamed(s, name);
    if (found !== undefined) return found;
  }
  return undefined;
}

// What `typeof name` reads in one statement: a function of that name, or a const of that name
// holding a function or an arrow.
function signatureNamed(d: Ref<Stmt>, name: string): Signature | undefined {
  if (d.kind === "function")
    return d.name === name
      ? signatureFrom(d.typeParams, d.params, d.returnType, d.throws)
      : undefined;
  if (d.kind !== "let" || d.keyword !== "const") return undefined;
  for (const x of d.declarations) {
    if (boundName(x.target) !== name) continue;
    return x.init === undefined ? undefined : valueSignature(x.init!);
  }
  return undefined;
}

function valueSignature(e: Ref<Expr>): Signature | undefined {
  if (e.kind === "arrow")
    return signatureFrom(e.typeParams, e.params, e.returnType, e.throws);
  if (e.kind === "function")
    return signatureFrom(e.typeParams, e.params, e.returnType, undefined);
  return undefined;
}

function boundName(p: Ref<Pattern>): string | undefined {
  return p.kind === "ident" ? p.name : undefined;
}

// A signature made of copies of a function type's or a declaration's parts.
function signatureFrom(
  typeParams: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returns: Ref<TypeNode | undefined>,
  throws: Ref<TypeNode | undefined>,
): Signature {
  let copied: TypeParam[] = [];
  for (const p of typeParams) copied.push(cloneTypeParam(p));
  return {
    typeParams: copied,
    params: cloneParams(params),
    returns: returns !== undefined ? cloneTypeNode(returns) : undefined,
    throws: throws !== undefined ? cloneTypeNode(throws) : undefined,
  };
}

/** @throws {CompileError} */
function checkAll(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false,
  macros: boolean,
  module: boolean,
): { checked: Checked; parts: CheckerParts } {
  let tables = newTables(compilation);
  tables.checkFloor = defaultCheckFloor();
  let decls = newDeclarations();
  let program: Stmt[];
  let top: TopLevel | undefined;
  try {
    program = lowered(tables, written, exportsToC !== false);
    top = declareTop(tables, program, decls);
  } catch (e) {
    throw e instanceof CompileError
      ? named(
          macros ? e : traced(tables.files, e, tables.generated),
          copyNames(tables.names),
        )
      : e;
  }
  let checker = new Checker(
    tables,
    program,
    top!,
    decls,
    exportsToC,
    macros,
    module,
  );
  let outcome:
    { instances: InstanceId[]; warnings: CompileError[]; effects: EffectTable } | undefined;
  try {
    checker.prepare();
    outcome = checker.run();
    writtenLogs(checker.tables);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let failure = named(
      macros ? e : traced(checker.tables.files, e, checker.tables.generated),
      copyNames(checker.tables.names),
    );
    if (checker.tables.session.borrows !== undefined)
      failure.borrows = checker.tables.session.borrows.map((b) => ({ ...b }));
    throw failure;
  }
  const { instances, warnings, effects } = outcome!;
  let taken = checkerApart(checker);
  return {
    checked: { instances, tables: taken.tables, warnings, effects },
    parts: taken.parts,
  };
}

function copyExportsToC(
  exportsToC: Ref<Set<string> | false>,
): Set<string> | false {
  if (exportsToC === false) return false;
  let copy = new Set<string>();
  for (const name of exportsToC) copy.add(name);
  return copy;
}

function runCheckWorker(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false,
  module: boolean,
  partition: CheckPartition,
): CheckWorkerOutcome {
  let tables = newTables(compilation);
  tables.checkFloor = defaultCheckFloor();
  let decls = newDeclarations();
  let program: Stmt[];
  let top: TopLevel | undefined;
  try {
    program = lowered(tables, written, exportsToC !== false);
    top = declareTop(tables, program, decls);
  } catch (e) {
    if (e instanceof CompileError) {
      return new CheckWorkerOutcome(
        partition.workerIndex,
        0,
        0,
        [],
        [],
        [e],
        [],
        [],
        [],
        [],
        false,
        undefined,
      );
    }
    return new CheckWorkerOutcome(
      partition.workerIndex,
      0,
      0,
      [],
      [],
      [],
      [],
      [],
      [],
      [],
      false,
      (e as { message: string }).message,
    );
  }
  let checker = new Checker(
    tables,
    program,
    top!,
    decls,
    exportsToC,
    false,
    module,
  );
  checker.moveWorkers = 1;
  checker.parallelMoves = false;
  checker.workerMode = true;
  let fatalError: string | undefined = undefined;
  let baseTypeCount: usize = 0;
  let baseBodyCount: usize = 0;
  let transferableBodies: BodyId[] = [];
  try {
    checker.prepare();
    const toCheck = checker.setupDeclarations();
    baseTypeCount = checker.tables.typing.typeCount();
    baseBodyCount = checker.tables.arenas.bodyCount();
    checker.tables.ids.last =
      checker.tables.ids.last +
      (partition.workerIndex + 1) * WORKER_NODE_ID_STRIDE;
    transferableBodies = checker.checkBodyPartition(
      toCheck,
      partition.bodyIndices,
      partition.classIndices,
      baseBodyCount,
    );
  } catch (e) {
    if (e instanceof CompileError) checker.recover(e);
    else fatalError = (e as { message: string }).message;
  }
  let extraTypes: TypeRecord[] = [];
  let transfers: CheckedBodyTransfer[] = [];
  if (
    fatalError === undefined &&
    checker.errors.length === 0 &&
    checker.workerPendingErrors.length === 0 &&
    checker.tables.session.borrows === undefined &&
    checker.tables.session.ownership === undefined
  ) {
    for (const bodyId of transferableBodies) {
      const extracted = checker.extractBodyTransfer(bodyId, baseBodyCount);
      if (extracted !== undefined) transfers.push(extracted);
    }
    if (transfers.length > 0) {
      extraTypes = checker.tables.typing.recordsFrom(baseTypeCount);
    }
  }
  let failedList: [BodyId, CompileError][] = [];
  for (const [b, err] of checker.failed) failedList.push([b, err.clone()]);
  let bodyCauses: [CompileError, CompileError][] = [];
  for (const pair of checker.bodyCauses)
    bodyCauses.push([pair[0].clone(), pair[1].clone()]);
  let tryCallees: [CompileError, BodyId[]][] = [];
  for (const pair of checker.tryCallees)
    tryCallees.push([pair[0].clone(), [...pair[1]]]);
  return new CheckWorkerOutcome(
    partition.workerIndex,
    partition.bodyIndices.length,
    partition.classIndices.length,
    extraTypes,
    transfers,
    checker.errors.map((e) => e.clone()),
    checker.workerPendingErrors.map((e) => e.clone()),
    bodyCauses,
    tryCallees,
    failedList,
    checker.unending,
    fatalError,
  );
}

@allow("blocking")
async function checkAllAsync(
  compilation: Compilation,
  written: Stmt[],
  exportsToC: Set<string> | false,
  macros: boolean,
  module: boolean,
): Promise<{ checked: Checked; parts: CheckerParts }> throws CompileError {
  const checkWorkers = resolveCheckWorkers(compilation.session.checkWorkers);
  const useParallelCheck = checkWorkers > 1 && !macros;
  let snapshotComp: Compilation | undefined = useParallelCheck
    ? workerCompilation(compilation)
    : undefined;
  let snapshotWritten: Stmt[] | undefined = useParallelCheck
    ? cloneStmts(written)
    : undefined;
  const snapshotExports: Set<string> | false = useParallelCheck
    ? copyExportsToC(exportsToC)
    : false;
  let tables = newTables(compilation);
  tables.checkFloor = defaultCheckFloor();
  let decls = newDeclarations();
  let program: Stmt[];
  let top: TopLevel | undefined;
  try {
    program = lowered(tables, written, exportsToC !== false);
    top = declareTop(tables, program, decls);
  } catch (e) {
    throw e instanceof CompileError
      ? named(
          macros ? e : traced(tables.files, e, tables.generated),
          copyNames(tables.names),
        )
      : e;
  }
  let checker = new Checker(
    tables,
    program,
    top!,
    decls,
    exportsToC,
    macros,
    module,
  );
  const configured = checker.tables.session.moveWorkers;
  const hw = unsafe { fsh_rt_worker_count() };
  const workers: usize =
    configured !== undefined
      ? configured
      : hw > 1
        ? (hw as usize)
        : 1;
  checker.moveWorkers = workers;
  checker.parallelMoves = workers > 1 && !macros;
  checker.moveWorkersExplicit = configured !== undefined;
  let outcome:
    { instances: InstanceId[]; warnings: CompileError[]; effects: EffectTable } | undefined;
  try {
    checker.prepare();
    const toCheck = checker.setupDeclarations();
    const baseTypeCount = checker.tables.typing.typeCount();
    const baseBodyCount = checker.tables.arenas.bodyCount();
    const classWork: usize =
      checker.tables.session.reachableOnly === true && !checker.macros
        ? 0
        : checker.declaredClasses.size;
    const totalWork = toCheck.length + classWork;
    if (
      useParallelCheck &&
      snapshotComp !== undefined &&
      snapshotWritten !== undefined &&
      checker.errors.length === 0 &&
      totalWork >= DEFAULT_PARALLEL_CHECK_THRESHOLD
    ) {
      const actualWorkers = capCheckWorkers(checkWorkers, totalWork);
      let partitions = partitionCheckWork(
        toCheck.length,
        classWork,
        actualWorkers,
      );
      let handles: JoinHandle<CheckWorkerOutcome>[] = [];
      for (let i: usize = 0; i < partitions.length; i++) {
        const wComp = workerCompilation(snapshotComp!);
        const wWritten = cloneStmts(snapshotWritten!);
        const wExports = copyExportsToC(snapshotExports);
        const part: CheckPartition = {
          workerIndex: partitions[i]!.workerIndex,
          bodyIndices: [...partitions[i]!.bodyIndices],
          classIndices: [...partitions[i]!.classIndices],
        };
        handles.push(
          spawnBlocking((): CheckWorkerOutcome =>
            runCheckWorker(wComp, wWritten, wExports, module, part),
          ),
        );
      }
      snapshotComp = undefined;
      snapshotWritten = undefined;
      let outcomes: CheckWorkerOutcome[] = [];
      while (true) {
        const h = handles.pop();
        if (h === null) break;
        outcomes.push(await h);
      }
      const merged = mergeWorkerOutcomes(outcomes, checker.tables.files);
      if (merged.fatalError !== undefined) {
        throw catalogued("E0001", "check.internal", [merged.fatalError], 0, 0);
      }
      if (merged.errors.length > 0) {
        if (merged.unending) checker.unending = true;
        for (const pair of merged.bodyCauses)
          checker.bodyCauses.push([pair[0].clone(), pair[1].clone()]);
        for (const pair of merged.tryCallees)
          checker.tryCallees.push([pair[0].clone(), [...pair[1]]]);
        for (const pair of merged.failed) {
          if (!checker.failed.has(pair[0]))
            checker.failed.set(pair[0], pair[1].clone());
        }
        for (const err of merged.errors) checker.recover(err.clone());
        checker.stopOnErrors();
      }
      // Deterministically merge worker-checked bodies in canonical declaration order so the
      // main thread never re-checks them and IR names remain byte-identical.
      let transferLoc = new Map<BodyId, [usize, usize]>();
      let typeCaches: Map<usize, Type>[] = [];
      for (let wi: usize = 0; wi < outcomes.length; wi++) {
        typeCaches.push(new Map<usize, Type>());
        const list: Ref<CheckedBodyTransfer[]> = outcomes[wi]!.transfers;
        for (let ti: usize = 0; ti < list.length; ti++) {
          const bid = list[ti]!.bodyId;
          if (!transferLoc.has(bid)) transferLoc.set(bid, [wi, ti]);
        }
      }
      for (const id of toCheck) {
        const loc = transferLoc.get(id);
        if (loc === undefined) continue;
        const wi = loc[0];
        const ti = loc[1];
        if (
          checker.mergeTransferredBody(
            outcomes[wi]!.extraTypes,
            baseTypeCount,
            baseBodyCount,
            outcomes[wi]!.transfers[ti]!,
            typeCaches[wi]!,
          )
        ) {
          checker.tables.parallelMerged++;
        }
      }
    }
    outcome = await checker.runAfterSetupAsync(toCheck);
    writtenLogs(checker.tables);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let failure = named(
      macros ? e : traced(checker.tables.files, e, checker.tables.generated),
      copyNames(checker.tables.names),
    );
    if (checker.tables.session.borrows !== undefined)
      failure.borrows = checker.tables.session.borrows.map((b) => ({ ...b }));
    throw failure;
  }
  const { instances, warnings, effects } = outcome!;
  let taken = checkerApart(checker);
  return {
    checked: { instances, tables: taken.tables, warnings, effects },
    parts: taken.parts,
  };
}

// What the session logs for the tools that show or edit a file's text, at the places it is written.
function writtenLogs(tables: Mut<Tables>): void {
  const i = tables.files.findIndex((f) => f.made !== undefined);
  if (i < 0) return;
  const made = copyMade(tables.files[i as usize]!.made!);
  if (tables.session.borrows !== undefined)
    borrowsIn(made, tables.session.borrows);
  if (tables.session.ownership === undefined) return;
  const sites = (of: Ref<Map<usize, CloneSite>>): Map<usize, CloneSite> => {
    let out = new Map<usize, CloneSite>();
    for (const [at, { end, cut, name }] of of) {
      const [from, to] = spanIn(made, at, end);
      out.set(from, { end: to, cut: writtenIn(made, cut), name });
    }
    return out;
  };
  let params = new Map<usize, usize>();
  for (const [at, end] of tables.session.ownership.params) {
    const [from, to] = spanIn(made, at, end);
    params.set(from, to);
  }
  let needed = new Set<usize>();
  for (const at of tables.session.ownership.needed)
    needed.add(writtenIn(made, at));
  const clones = sites(tables.session.ownership.clones);
  const loops = sites(tables.session.ownership.loops);
  tables.session.ownership.clones = clones;
  tables.session.ownership.loops = loops;
  tables.session.ownership.params = params;
  tables.session.ownership.needed = needed;
}

// A generator's or future's frame as one text to compare. The back end lays frames out, so whoever
// asks for a recheck hands this in.
type FrameOf = (typing: Ref<Typing>, t: GeneratorType | FutureType) => string;

// A kept check given bodies read again, each its function's or member's new statements: each put
// in place of what it held and checked again, every instance of it too, then what they ask for,
// and the program's results gathered again. Gives why it can't be instead, when a body is new or
// overloaded or lifts a generic function; the kept check is spent then, and the build starts
// afresh.
/** @throws {CompileError} */
export function recheckKept(
  checked: Checked,
  parts: CheckerParts,
  bodies: Replaced[],
  frameOf: FrameOf,
): {
  checked: Checked;
  parts: CheckerParts;
  fallback: string | undefined;
  rechecked: Set<InstanceId>;
} {
  let checker = Checker.resumed(checked.tables, parts);
  const fallback = checker.recheck(bodies, frameOf);
  if (fallback !== undefined) {
    let spent = checkerApart(checker);
    return {
      checked: { instances: [], tables: spent.tables, warnings: [] },
      parts: spent.parts,
      fallback,
      rechecked: new Set<InstanceId>(),
    };
  }
  let outcome:
    { instances: InstanceId[]; warnings: CompileError[]; effects: EffectTable } | undefined;
  try {
    outcome = checker.finish();
  } catch (e) {
    throw e instanceof CompileError
      ? named(
          traced(checker.tables.files, e, checker.tables.generated),
          copyNames(checker.tables.names),
        )
      : e;
  }
  const { instances, warnings, effects } = outcome!;
  const rechecked = checker.rechecked;
  checker.rechecked = new Set<InstanceId>();
  let taken = checkerApart(checker);
  let renamed: CompileError[] = [];
  let found = warnings;
  while (found.length > 0)
    renamed.push(named(found.shift()!, copyNames(taken.tables.names)));
  return {
    checked: { instances, tables: taken.tables, warnings: renamed, effects },
    parts: taken.parts,
    fallback: undefined,
    rechecked,
  };
}

// `e`, and each error it groups, with a note at each place a macro was applied whose code the
// error points at.
function traced(
  files: Ref<SourceFile[]>,
  e: CompileError,
  generated: Ref<Generated>,
): CompileError {
  let out = writtenError(files, e);
  fromMacro(out, generated);
  for (let i: usize = 0; i < out.errors.length; i++)
    fromMacro(out.errors[i]!, generated);
  return out;
}

function fromMacro(e: Mut<CompileError>, generated: Ref<Generated>): void {
  for (const s of generated.sitesAt(e.start, e.end)) {
    if (
      !e.notes.some(
        (n) =>
          n.key === "macros.generatedHere" &&
          n.start === s.start &&
          n.end === s.end,
      )
    )
      e.notes.push(noted("macros.generatedHere", [s.macro], s.start, s.end));
  }
}

// What a checker holds besides its tables: what the next check of the same program starts from.
export type CheckerParts = {
  library: boolean;
  takenInC: Set<string>;
  macros: boolean;
  module: boolean;
  program: Stmt[];
  funcs: BodyId[];
  macroBodies: Set<BodyId>;
  typedArrows: {
    body: BodyId;
    type: TypeNode;
    arrow: Span & { throws?: TypeNode };
    name: string;
  }[];
  classes: Map<string, ClassId>;
  templates: Map<string, ClassNode & { name: string }>;
  decls: Declarations;
  enums: Map<string, EnumInfo>;
  byName: Map<string, BodyId>;
  main: BodyId | undefined;
  assuming: Set<string>;
  registryState: RegistryState;
  genericClassesState: GenericClassesState;
  resolverState: ResolverState;
  beingChecked: InstanceId | undefined;
  done: Set<InstanceId>;
  rustTypes: Map<string, string>;
  views: Map<InstanceId, Type>;
  demands: NodeMap<Declarator, Numeric>;
  candidates: Map<LocalId, Declarator>;
  reduceCandidates: Map<LocalId, usize>;
  reduceDemands: Map<usize, Numeric>;
  firstTypes: Map<usize, Type>;
  selfChanges: Map<usize, OwnChange[]>;
  demanded: usize;
  instancingState: InstancingState;
  querying: Set<string>;
  placeholders: NodeMap<Expr, Type>;
  broken: NodeSet<Stmt>;
  continued: NodeSet<Stmt>;
  exhaustive: NodeSet<Stmt>;
  inProgress: Set<InstanceId>;
  nextLocal: usize;
  closures: InstanceId[];
  closureBodies: TypeMap<ClosureType, InstanceId>;
  errors: CompileError[];
  unending: boolean;
  claimErrors: CompileError[];
  refused: Refused[];
  tryCallees: [CompileError, BodyId[]][];
  bodyCauses: [CompileError, CompileError][];
  failed: Map<BodyId, CompileError>;
  declaredClasses: Set<ClassId>;
};

// A finished checker taken apart into its tables, which codegen takes, and the rest.
function checkerApart(c: Checker): { tables: Tables; parts: CheckerParts } {
  return {
    tables: c.tables,
    parts: {
      library: c.library,
      takenInC: c.takenInC,
      macros: c.macros,
      module: c.module,
      program: c.program,
      funcs: c.funcs,
      macroBodies: c.macroBodies,
      typedArrows: c.typedArrows,
      classes: c.classes,
      templates: c.templates,
      decls: c.decls,
      enums: c.enums,
      byName: c.byName,
      main: c.main,
      assuming: c.assuming,
      registryState: c.registryState,
      genericClassesState: c.genericClassesState,
      resolverState: c.resolverState,
      beingChecked: c.beingChecked,
      done: c.done,
      rustTypes: c.rustTypes,
      views: c.views,
      demands: c.demands,
      candidates: c.candidates,
      reduceCandidates: c.reduceCandidates,
      reduceDemands: c.reduceDemands,
      firstTypes: c.firstTypes,
      selfChanges: c.selfChanges,
      demanded: c.demanded,
      instancingState: c.instancingState,
      querying: c.querying,
      placeholders: c.placeholders,
      broken: c.broken,
      continued: c.continued,
      exhaustive: c.exhaustive,
      inProgress: c.inProgress,
      nextLocal: c.nextLocal,
      closures: c.closures,
      closureBodies: c.closureBodies,
      errors: c.errors,
      unending: c.unending,
      claimErrors: c.claimErrors,
      refused: c.refused,
      tryCallees: c.tryCallees,
      bodyCauses: c.bodyCauses,
      failed: c.failed,
      declaredClasses: c.declaredClasses,
    },
  };
}

// Which types belong to a check thrown away, as far as is known, and the instance each future polls.
type Gone = {
  known: TypeMap<Type, boolean>;
  polls: TypeMap<Type, InstanceId>;
};

class Checker
  implements
    CheckerHost,
    RegistryHost,
    GenericClassesHost,
    InstancingHost,
    ResolverHost,
    EnumHost
{
  library: boolean;
  private asyncMainCached: boolean = false;
  private asyncMainCount: usize = 0;
  // Parallel move-check worker configuration and deterministic deferred queue.
  parallelMoves: boolean = false;
  moveWorkers: usize = 1;
  moveWorkersExplicit: boolean = false;
  deferredMoves: DeferredMoveMeta[] = [];
  deferredMoveIds = new Set<InstanceId>();
  lentMoveDependents = new Map<InstanceId, InstanceId[]>();
  checkingPending: boolean = false;
  checkingTopFunc: boolean = false;
  workerMode: boolean = false;
  workerNonDeclaredClass: boolean = false;
  workerPendingErrors: CompileError[] = [];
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
  typedArrows: {
    body: BodyId;
    type: TypeNode;
    arrow: Span & { throws?: TypeNode };
    name: string;
  }[];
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
  // Each unannotated `let` of integer literals a use needs as another numeric type, as Rust
  // infers it, and the variables still open to that in the pass being checked.
  demands: NodeMap<Declarator, Numeric>;
  candidates: Map<LocalId, Declarator>;
  // Each `reduce` or `reduceRight` accumulator parameter initialized from a whole-number literal
  // whose initial value may take a float type, and the float types demanded for those initial values.
  reduceCandidates: Map<LocalId, usize>;
  reduceDemands: Map<usize, Numeric>;
  // The type each `let` with neither a type nor a value took from its first assignment, in the
  // instance being checked.
  firstTypes: Map<usize, Type>;
  // What each nested function calling itself was found to change of what it knew there, in the
  // instance being checked, by where it is written: each pass gives its arrow another id.
  selfChanges: Map<usize, OwnChange[]>;
  // How many new demands the body being checked made itself, not counting its callees'.
  demanded: usize;
  // Whether one of them is of `selfChanges`, so the pass read types the next one won't.
  misled = false;
  // Whether it found the type of a `let` that has none written, which it read as holding nothing.
  typedLate = false;
  // Inferred return types seeded for directly self-recursive unannotated instances being re-checked.
  recursiveReturns = new Map<InstanceId, Type>();
  // Where the body being checked first hit a direct self-call during return-type discovery.
  selfRecursed: Span | undefined = undefined;
  // How many return-type refinement passes the body being checked has run.
  recursivePasses: usize = 0;
  // The captures a failed check in a closure may be there for, should the closure give them another
  // member: what the next pass is to assume when this one finds no change that explains it.
  suspects: { node: usize; name: string }[] = [];
  // The predicates' answers that leave nothing of a type argument, by `sideOf`: those the body
  // being checked needs to be true, so that they panic where they aren't, those this pass has met
  // and not yet found to be needed, and the ones an error may be due to.
  needed = new Set<string>();
  doubted: string[] = [];
  blamed: { sides: string[]; message: string; start: usize } = {
    sides: [],
    message: "",
    start: 0,
  };
  // Each function lifted out of a body, by the instance whose check lifted it.
  liftedIn: { root: InstanceId; symbol: string }[] = [];
  instancingState: InstancingState;
  querying: Set<string>;
  // Whether a generic function's definition is being checked, where a type computed per instance
  // is refused rather than stood in for.
  definingGeneric: boolean;
  // Whether that definition's check met such a type in a statement it went on past.
  perInstanceSeen: boolean;
  // A generic definition's placeholder for each comptime argument, one per argument.
  placeholders: NodeMap<Expr, Type>;
  // The exports a js build leaves out, each warned of.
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
  // Whether some closure is written where its body never runs it.
  unrunClosures: boolean;
  // Instances that couldn't yet say what they only call, for a function they hand a closure to was
  // still being checked: asked again before a later instance of their function looks for a lender.
  waitingLenders: Map<BodyId, InstanceId[]>;
  // Set by FISH_VERIFY_SHARED_CHECKS=1: an instance that would take another's check is checked
  // from the start as well, and the build stops where the two differ.
  verifyLent: boolean;
  // Each declaration and body is checked on its own, so one mistake doesn't hide the next; the
  // errors are reported together. A bad signature, or a failed body whose result another needs,
  // is met again from every body that uses it, and is reported once.
  errors: CompileError[] = [];
  // Instances that never stop growing would be queued without end once their error is recovered.
  unending = false;
  // Predicate calls narrowing `unknown` to `Record<string, unknown>`, checked once `unknown` closes.
  unknownRecordPredicates: { type: Type; start: usize; end: usize }[] = [];
  // Errors a recorded mistake makes elsewhere: a use repeating why a class's `implements` claim
  // was refused, or a `try` that can't throw only because a function it calls failed before its
  // throws were known.
  claimErrors: CompileError[] = [];
  refused: Refused[] = [];
  // Each such `try`'s error, with the bodies its block calls.
  tryCallees: [CompileError, BodyId[]][] = [];
  // Errors collected during the current body check pass, and follow-on errors within bodies.
  bodyErrors: CompileError[] = [];
  bodyCauses: [CompileError, CompileError][] = [];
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
  // Classes already queued or settled in reachable-only build mode.
  settledClasses = new Set<ClassId>();

  constructor(
    tables: Tables,
    program: Stmt[],
    top: TopLevel,
    decls: Declarations,
    exportsToC: Set<string> | false,
    macros: boolean,
    module: boolean,
  ) {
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
    this.demands = new NodeMap<Declarator, Numeric>();
    this.reduceCandidates = new Map<LocalId, usize>();
    this.reduceDemands = new Map<usize, Numeric>();
    this.firstTypes = new Map<usize, Type>();
    this.selfChanges = new Map<usize, OwnChange[]>();
    this.candidates = new Map<LocalId, Declarator>();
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
    this.unrunClosures = false;
    this.waitingLenders = new Map<BodyId, InstanceId[]>();
    this.verifyLent = (process.env.FISH_VERIFY_SHARED_CHECKS ?? "") === "1";
  }

  // A checker put back together from a finished one's tables and parts, to check again.
  static resumed(tables: Tables, p: CheckerParts): Checker {
    const top: TopLevel = {
      classes: p.classes,
      templates: p.templates,
      enums: p.enums,
      funcs: p.funcs,
      macroBodies: p.macroBodies,
      typedArrows: p.typedArrows,
      errors: p.errors,
      unending: p.unending,
    };
    let c = new Checker(
      tables,
      p.program,
      top,
      p.decls,
      false,
      p.macros,
      p.module,
    );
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
    c.reduceCandidates = p.reduceCandidates;
    c.reduceDemands = p.reduceDemands;
    c.firstTypes = p.firstTypes;
    c.selfChanges = p.selfChanges;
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
    c.bodyCauses = p.bodyCauses;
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

  // Empties the bodies of the program as written, once they are declared and nothing is to be
  // checked again: the arena holds each function's and member's own. A library's exports, still
  // wrapped as such, are few and keep theirs.
  private dropWritten(this: Mut<this>): void {
    for (let i: usize = 0; i < this.program.length; i++) {
      let s: Mut<Stmt> = this.program[i]!;
      if (s.kind === "function") s.body = undefined;
      if (s.kind === "class") withoutBodies(s.members);
    }
  }

  // A function's parameters ownership inference may decide, with their types as written; none
  // for a function whose signature already holds a reference, or one a check has already met.
  /** @throws {CompileError} */
  private borrowCandidate(this: Mut<this>, id: BodyId): Candidate | undefined {
    const f = cloneSignature(this.tables.arenas.bodyOf(id));
    if (
      !inferable(f) ||
      this.macroBodies.has(id) ||
      this.instancingState.implicits.has(id) ||
      this.instancingState.instances.has(id)
    )
      return undefined;
    if (
      this.tables.published !== undefined &&
      this.tables.published!.has(f.name)
    )
      return undefined;
    if (
      f.start >= STD_BASE ||
      stdModuleAt(this.tables.files, f.start) !== undefined
    )
      return undefined;
    let slots: Slot[] = [];
    try {
      if (f.returnType !== undefined) {
        const returned = this.resolveSigned(
          id,
          new Map<string, Type>(),
          f.returnType!,
        );
        if (this.tables.typing.holdsRef(returned)) return undefined;
      }
      for (let i: usize = 0; i < f.params.length; i++) {
        const p: Ref<Param> = f.params[i]!;
        if (p.type === undefined) continue;
        const t = this.resolveSigned(id, new Map<string, Type>(), p.type!);
        if (this.tables.typing.holdsRef(t)) return undefined;
        if (
          !plainParam(p) ||
          this.tables.defaulted.has(p) ||
          !lendable(this.tables.typing, t) ||
          p.pattern.kind !== "ident"
        )
          continue;
        const written: Ref<TypeNode> = p.type!;
        const cls =
          this.tables.typing.kindOf(t) === "class" &&
          written.kind === "ref" &&
          written.args.length === 0
            ? written.name
            : undefined;
        slots.push(
          cls !== undefined
            ? { index: i, name: p.pattern.name, type: t, cls }
            : { index: i, name: p.pattern.name, type: t },
        );
      }
    } catch (e) {
      if (e instanceof CompileError) return undefined;
      throw e;
    }
    return slots.length > 0 ? { name: f.name, slots } : undefined;
  }

  // Writes a parameter's inferred reference around its written type.
  private lendParam(this: Mut<this>, id: BodyId, i: usize, mode: Mode): void {
    const written = cloneTypeNode(
      this.tables.arenas.bodyOf(id).params[i]!.type!,
    );
    const madeId = nextId(this.tables.ids);
    const start = written.start;
    const end = written.end;
    let body = this.tables.arenas.bodyMut(id);
    body.params[i]!.type = {
      kind: "ref",
      name: mode === "mut" ? "Mut" : "Ref",
      args: [written],
      start,
      end,
      id: madeId,
    };
  }

  // Why the edited bodies can't be rechecked alone because what ownership inference decides
  // may change with them. The program is brought up to date with the bodies to infer again.
  private borrowsAfter(
    this: Mut<this>,
    replaced: Ref<Replaced[]>,
  ): string | undefined {
    if (this.instancingState.borrowCandidates.length === 0) return undefined;
    for (const r of replaced)
      if (!this.programWith(r)) return "an exported function's body changed";
    const modes = inferModes(
      this.tables.typing,
      this.program,
      this.instancingState.borrowCandidates,
    );
    return modesText(modes) !== this.instancingState.inferredBorrows
      ? "the edit changes which parameters are inferred to be borrowed"
      : undefined;
  }

  // Puts a body read again in place in the program's own statements, or says it can't: an
  // exported function's is wrapped in its export.
  private programWith(this: Mut<this>, r: Ref<Replaced>): boolean {
    const statements = cloneStmts(r.statements);
    for (let i: usize = 0; i < this.program.length; i++) {
      let updated: Stmt | undefined = undefined;
      {
        let s: Mut<Stmt> = this.program[i]!;
        if (
          r.owner === undefined &&
          s.kind === "export" &&
          s.body.kind === "function" &&
          s.body.name === r.name
        )
          return false;
        if (r.owner === undefined && s.kind === "function" && s.name === r.name)
          updated = { ...s.clone(), body: cloneStmts(statements) };
        else if (
          r.owner !== undefined &&
          s.kind === "class" &&
          s.name === r.owner
        )
          membersWith(s.members, r.name, statements);
      }
      if (updated !== undefined) this.program[i] = updated;
    }
    return true;
  }

  // Puts each body read again in place of what it held, in every class and copy that holds it,
  // and checks again every instance of each, then what they ask for; gives why that can't stand
  // for a clean check, as `rechecked` in queries.fsh says.
  /** @throws {CompileError} */
  recheck(
    this: Mut<this>,
    given: Replaced[],
    frameOf: FrameOf,
  ): string | undefined {
    this.tables.typing.asChecked();
    let replaced = given;
    let targets: BodyId[][] = [];
    for (const r of replaced) {
      let ids: BodyId[] = [];
      if (r.owner === undefined) {
        const id = this.byName.get(r.name);
        if (id === undefined) return "a function is new";
        const was = this.tables.arenas.bodyOf(id);
        if (
          was.signature === true ||
          was.overloads !== undefined ||
          was.closure !== undefined ||
          was.js !== undefined ||
          was.foreign === true
        )
          return "a function is overloaded or not Fish";
        ids.push(id);
      } else {
        for (let c: usize = 1; c <= this.tables.arenas.classCount(); c++) {
          if (this.tables.arenas.classNodeOf(c as ClassId).name !== r.owner)
            continue;
          const info = this.tables.arenas.classOf(c as ClassId);
          const id = memberBody(info, r.name);
          if (id !== undefined && !ids.includes(id)) ids.push(id);
        }
        if (ids.length === 0) return "a member is new";
      }
      // A template's copies in concrete classes and a base's in the classes extending it.
      for (let c: usize = 1; c <= this.tables.arenas.classCount(); c++) {
        for (const [from, to] of this.tables.arenas.classOf(c as ClassId)
          .copies)
          if (ids.includes(from) && !ids.includes(to)) ids.push(to);
      }
      for (let b: usize = 1; b <= this.tables.arenas.bodyCount(); b++) {
        const copied = this.tables.arenas.bodyOf(b as BodyId).copyOf;
        if (
          copied !== undefined &&
          ids.includes(copied) &&
          !ids.includes(b as BodyId)
        )
          ids.push(b as BodyId);
      }
      for (const id of ids) {
        const was = this.tables.arenas.bodyOf(id);
        for (const k of this.tables.liftedFunctions.keys())
          if (k.start >= was.start && k.end <= was.end)
            return "a body lifted a generic function";
      }
      targets.push(ids);
    }
    const borrows = this.borrowsAfter(replaced);
    if (borrows !== undefined) return borrows;
    this.tables.typing.openUnknown();
    // Read while each tree still holds the statements its instances were checked from.
    let before = new Map<InstanceId, string>();
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const x = i as InstanceId;
      const body = this.tables.arenas.instanceOf(x).body;
      if (!this.done.has(x) || !targets.some((ids) => ids.includes(body)))
        continue;
      const own = this.framed(x);
      const frame = own === undefined ? "" : frameOf(this.tables.typing, own);
      before.set(x, this.visible(x, frame));
    }
    let again: InstanceId[] = [];
    let at: usize = 0;
    while (replaced.length > 0) {
      let r = replaced.shift()!;
      const ids: Ref<BodyId[]> = targets[at]!;
      at++;
      for (const id of ids) {
        const tree = this.tables.arenas.bodyOf(id).tree;
        this.readAgain(tree, cloneStmts(r.statements));
        this.failed.delete(id);
        // An instance checked on a copy of its own is given another by its next check, made from the
        // body it copied.
        const from = this.tables.arenas.bodyOf(id).copyOf;
        const made =
          from !== undefined
            ? this.instancingState.instances.get(from)
            : undefined;
        const copied: InstanceId[] =
          made !== undefined ? [...made.values()] : [];
        for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
          const x = i as InstanceId;
          if (this.tables.arenas.instanceOf(x).body !== id || !this.done.has(x))
            continue;
          again.push(x);
          if (copied.includes(x))
            this.tables.arenas.instanceMut(x).body = from!;
        }
      }
      // A generic class's later instances are declared from its node, so it reads the new body.
      if (r.owner !== undefined) {
        for (
          let at: usize = 1;
          at <= this.tables.arenas.classNodeCount();
          at++
        ) {
          let node = this.tables.arenas.classNodeMut(at);
          if (node.name === r.owner) memberWithBody(node, r.name, r.statements);
        }
        const template = this.templates.get(r.owner!);
        if (template !== undefined) {
          let node = { ...template! };
          memberWithBody(node, r.name, r.statements);
          this.templates.set(r.owner!, node);
        }
      }
    }
    if (again.some((i) => this.tables.ranWhileCompiling.has(i)))
      return "code run while compiling calls what the edit changed";
    const placed = this.routesRead();
    const styled = this.stylesheetRead();
    if (placed && this.addsRoutes(again))
      return "the program's links or API document read the routes the edit is among";
    if (styled && this.addsClasses(again))
      return "the program's stylesheet keeps the rules of the classes the edit is among";
    let due = [...again];
    while (due.length > 0) {
      this.checksAgain(due);
      due = this.lenderless();
      for (const i of due) again.push(i);
    }
    // A clean check never makes the instances nothing asks for, whose errors are no one's.
    if (this.errors.length > 0) {
      const live = this.instancesReached();
      if (
        again.some(
          (i) => this.tables.arenas.instanceOf(i).concrete && !live.has(i),
        )
      )
        return "an instance the edit's function no longer has may be what failed";
    }
    if (placed && this.addsRoutes(again))
      return "the program's links or API document read the routes the edit is among";
    if (styled && this.addsClasses(again))
      return "the program's stylesheet keeps the rules of the classes the edit is among";
    // Not of one checked for its lender's sake: its own body is as it was, and lending promises
    // its own check says the same to callers.
    for (const [i, was] of before) {
      const own = this.framed(i);
      const frame = own === undefined ? "" : frameOf(this.tables.typing, own);
      if (this.visible(i, frame) !== was)
        return "the edit changes what callers read of its function";
    }
    this.rechecked = new Set(again);
    this.resumedCheck = true;
    return undefined;
  }

  // The instances in use that took their check from one nothing asks for any more: what they hold
  // is typed by that one's closures, and only it asked for what they call. No later instance takes
  // its check from one of those either.
  private lenderless(this: Mut<this>): InstanceId[] {
    const live = this.instancesReached();
    for (const [key, from] of [...this.lentBy])
      if (!live.has(from)) this.lentBy.delete(key);
    let out: InstanceId[] = [];
    for (let k: usize = 1; k <= this.tables.arenas.instanceCount(); k++) {
      const id = k as InstanceId;
      if (!live.has(id)) continue;
      const from = this.tables.arenas.instanceOf(id).lentFrom;
      if (from !== undefined && !live.has(from)) out.push(id);
    }
    return out;
  }

  // Checks instances anew, then what they ask for.
  /** @throws {CompileError} */
  private checksAgain(this: Mut<this>, again: Ref<InstanceId[]>): void {
    for (const i of again) {
      this.forget(i);
      this.forgetRequests(i);
      // Set again by a body that still can stop inside a `try` with a `finally`.
      const t = this.framed(i);
      const r = this.tables.typing.recOf(t);
      if (r?.kind === "future" && r.finalizes === true)
        this.tables.typing.setRec(t as FutureType, {
          ...r,
          finalizes: undefined,
        });
      if (r?.kind === "generator" && r.finalizes === true)
        this.tables.typing.setRec(t as GeneratorType, {
          ...r,
          finalizes: undefined,
          readsLate: undefined,
          throwsLate: undefined,
        });
    }
    for (const i of again) {
      try {
        this.checkBody(i);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.recover(e);
      }
    }
    this.drain();
  }

  // Puts a body's statements, read again, in place of those its tree held.
  private readAgain(this: Mut<this>, tree: TreeId, statements: Stmt[]): void {
    this.tables.arenas.setTree(tree, statements);
    this.tables.rewrites.startOver(tree);
    this.instancingState.written.delete(tree);
    this.instancingState.startedOver.delete(tree);
  }

  // Makes what is known of the whole program from what each body's check says, giving what the
  // bodies put in `unknown`s: every body's but one only a discarded pass, or in a resumed check
  // nothing left in the program, asks for, which `live` lacks.
  private gathered(
    this: Mut<this>,
    gone: Mut<Gone>,
    live: Set<InstanceId> | undefined,
  ): Type[] {
    let stores = new Map<string, DynTable>();
    let writes: Span[] = [];
    let dynSets: DynSet[] = [];
    let dynNarrower: DynNarrower[] = [];
    let dynTests: DynTest[] = [];
    let shadows: { name: string; at: usize; outer: usize }[] = [];
    let holds: Type[] = [];
    let grouped = false;
    let counted = new Set<InstanceId>();
    for (let k: usize = 1; k <= this.tables.arenas.instanceCount(); k++) {
      const id = k as InstanceId;
      const i = this.tables.arenas.instanceOf(id);
      if (i.retired === true) continue;
      if (
        i.concrete &&
        (this.instancingState.abandoned.has(id) ||
          this.leftOver(id, gone) ||
          (live !== undefined && !live.has(id)))
      )
        continue;
      counted.add(id);
      const told: Ref<Told> = i.told;
      for (const [key, table] of told.stores) {
        const first = stores.get(key)?.at?.start;
        if (
          first === undefined ||
          (table.at !== undefined && table.at.start < first)
        )
          stores.set(key, table.clone());
      }
      for (const w of told.writes) writes.push({ ...w });
      // A generic body says what its instances do only for the types they are made with.
      if (i.concrete) {
        for (const u of told.dynUses)
          if ("takes" in u) dynSets.push({ ...u });
          else dynTests.push(u.clone());
        for (const n of told.dynNarrower) dynNarrower.push({ ...n });
      }
      for (const s of told.shadows) shadows.push({ ...s });
      holds.push(...told.holds);
      if (told.groups) grouped = true;
    }
    this.tables.dynMembers = stores;
    this.tables.unknownJson = writes;
    this.tables.dynSets = dynSets;
    this.tables.dynNarrower = dynNarrower;
    this.tables.dynTests = dynTests;
    this.tables.shadows = shadows;
    this.tables.grouped = grouped;
    this.tables.disposing = [...this.tables.disposers.values()].filter((id) =>
      counted.has(id),
    );
    return holds;
  }

  // Drops what an instance and the closures written in it asked for, before it is checked again.
  private forgetRequests(this: Mut<this>, id: InstanceId): void {
    let from: usize[] = [];
    let to: usize[] = [];
    const state: Ref<InstancingState> = this.instancingState;
    for (let k: usize = 0; k < state.requestFrom.length; k++) {
      const asker = state.requestFrom[k]!;
      if (
        asker !== 0 &&
        asker < CLASS_ASKER &&
        this.outermost(asker as InstanceId) === id
      )
        continue;
      from.push(asker);
      to.push(state.requestTo[k]!);
    }
    this.instancingState.requestFrom = from;
    this.instancingState.requestTo = to;
  }

  // The instances the program's roots reach through what each asked for, closures through the
  // instance they are written in. Only the first to use a generic class's instance asks for it, and
  // an edit may take that one away, so a class is also reached from whatever holds a value of it.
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
      const parent = bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(c),
      ).closure!.parent as usize;
      let list: usize[] = asked.has(parent) ? asked.get(parent)! : [];
      list.push(c as usize);
      asked.set(parent, list);
    }
    let seen = new Set<InstanceId>();
    let types = new TypeSet<Type>();
    let stack: usize[] = [0];
    while (stack.length > 0) {
      const at = stack.pop()!;
      if (at !== 0 && at < CLASS_ASKER)
        for (const c of this.classesHeld(at as InstanceId, types)) {
          if (seen.has(c as InstanceId)) continue;
          seen.add(c as InstanceId);
          stack.push(c);
        }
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

  // The classes, as askers, of the values an instance's code holds, but for those in `seen`.
  private classesHeld(id: InstanceId, seen: Mut<TypeSet<Type>>): usize[] {
    const x = this.tables.arenas.instanceOf(id);
    let held: Type[] = [
      x.returns,
      ...x.types.values(),
      ...x.coercions.values(),
    ];
    if (x.throws !== undefined) held.push(x.throws!);
    for (const l of x.locals.values())
      held.push(this.tables.arenas.localOf(l).type);
    let out: usize[] = [];
    while (held.length > 0) {
      const t = held.pop()!;
      if (typeof t === "string" || seen.has(t)) continue;
      for (const part of this.tables.typing.partsBeyond(t, seen)) {
        const r = this.tables.typing.recOf(part);
        if (r === undefined) continue;
        if (r.kind === "class") {
          const c = this.registryState.infoOf.get(part as ClassType);
          if (c !== undefined) out.push(CLASS_ASKER + (c as usize));
        } else if (r.kind === "shared" || r.kind === "block") held.push(r.of);
        else if (r.kind === "handle") held.push(r.gives);
      }
    }
    return out;
  }

  // The instance a closure is written in, through every closure around it; an instance that isn't
  // a closure's is its own.
  private outermost(id: InstanceId): InstanceId {
    let at = id;
    for (;;) {
      const closure = bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(at),
      ).closure === undefined ? undefined : bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(at),
      ).closure.clone();
      if (closure === undefined) return at;
      at = closure.parent;
    }
  }

  // Whether something compiled reads every route the program adds: a JSX link, checked against
  // them, or the API document std serves.
  private routesRead(): boolean {
    if (this.tables.links.size > 0) return true;
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const name = bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(i as InstanceId),
      ).name;
      if (name === "__openapiText" || name === "__docsPage") return true;
    }
    return false;
  }

  // Whether something compiled reads the stylesheet, which has only the rules of the classes the
  // program's JSX writes.
  private stylesheetRead(): boolean {
    if (this.tables.css === undefined) return false;
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const f = bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(i as InstanceId),
      );
      if (f.name === "Html.static stylesheet") return true;
    }
    return false;
  }

  // Whether one of `round`, or a closure written in one, writes JSX.
  private addsClasses(round: Ref<InstanceId[]>): boolean {
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const x = this.tables.arenas.instanceOf(i as InstanceId);
      if (x.retired === true || !round.includes(this.outermost(x.id))) continue;
      for (const callee of x.calls.values()) {
        const name = bodyOf(
          this.tables.arenas,
          this.tables.arenas.instanceOf(callee),
        ).name;
        if (name === "__htmlOf" || name === "__htmlClass") return true;
      }
    }
    return false;
  }

  // Whether one of `round`, or a closure written in one, calls a method of std's routers.
  private addsRoutes(round: Ref<InstanceId[]>): boolean {
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const x = this.tables.arenas.instanceOf(i as InstanceId);
      if (x.retired === true || !round.includes(this.outermost(x.id))) continue;
      for (const callee of x.calls.values()) {
        const f = bodyOf(
          this.tables.arenas,
          this.tables.arenas.instanceOf(callee),
        );
        if (f.start < STD_BASE || f.owner === undefined) continue;
        const name = this.tables.typing.rec(f.owner).name;
        if (name === "Router" || name.startsWith("StateRouter<")) return true;
      }
    }
    return false;
  }

  // The generator or future an instance gives, whose frame its callers hold.
  private framed(id: InstanceId): GeneratorType | FutureType | undefined {
    const x = this.tables.arenas.instanceOf(id);
    return x.generator !== undefined ? x.generator : x.future;
  }

  // What other functions' checks and code read of an instance's check, as one text to compare: what
  // it gives and throws, the types its parameters keep their brands as, whether it keeps what it
  // borrows, which closures it is given it only calls, and what its future or generator gives and
  // holds in its frame, which a caller's own frame may hold, and whether dropping it runs a
  // `finally`. Locals and nodes are numbered anew by each check, so none is compared.
  // Anything new that a check or codegen works out from a function's body and reads while it handles
  // another function belongs here. What codegen also works out from the rest of the program, as
  // which instances share code, belongs in `face` (`src/stdcalls.fsh`) too, since that changes with
  // no edit to the function. What every build works out again for the whole program needs neither.
  private visible(id: InstanceId, frame: string): string {
    const x = this.tables.arenas.instanceOf(id);
    const key = (t: Type | undefined) =>
      t === undefined ? "" : typeof t === "string" ? t : `${idOf(t)}`;
    const branded =
      x.branded !== undefined
        ? `${key(x.branded!.returns)}:${[...x.branded!.params.values()].map((t) => key(t)).join(",")}`
        : "";
    const keeps = x.keeps === undefined ? "" : x.keeps ? "keeps" : "lends";
    const r = this.tables.typing.recOf(this.framed(id));
    let gives = "";
    if (r?.kind === "future")
      gives = `${key(r.gives)}|${key(r.throws)}|${r.finalizes === true}`;
    if (r?.kind === "generator")
      gives = `${key(r.yields)}|${key(r.returns)}|${key(r.sends)}|${key(r.throws)}|${r.finalizes === true}|${r.readsLate ?? ""}|${r.throwsLate !== undefined}`;
    let known = new Map<string, Uses>();
    const called = callbacksOnlyCalled(
      this.tables.arenas,
      this.tables.typing,
      id,
      (j) => this.done.has(j),
      known,
    );
    return `${key(x.returns)}|${branded}|${key(x.throws)}|${keeps}|${[...called.at].join(",")}|${gives}|${frame}`;
  }

  // A generic class's `static readonly` fields are top-level consts as a class's are, made once
  // its definition is declared and owned by it: one per class, since none can name its type
  // parameters, which every instance's reads name.
  private genericStaticFields(this: Mut<this>): void {
    for (const [name, c] of [...this.genericClassesState.defined]) {
      const info = this.tables.arenas.classOf(c);
      const owner = info.type;
      let statics: {
        name: string;
        init: Expr;
        type: TypeNode | undefined;
        start: usize;
        end: usize;
      }[] = [];
      for (const f of info.staticFields.values())
        statics.push({
          name: f.name,
          init: cloneExpr(f.init!),
          type: f.type === undefined ? undefined : cloneTypeNode(f.type!),
          start: f.start,
          end: f.end,
        });
      while (statics.length > 0) {
        const f = statics.shift()!;
        const start = f.init.start;
        const end = f.init.end;
        const giving: Stmt = {
          id: nextId(this.tables.ids),
          kind: "return",
          value: f.init,
          start,
          end,
        };
        const made: Func & { comptime: "const"; owner: ClassType } = {
          id: nextId(this.tables.ids),
          kind: "function",
          async: false,
          generator: false,
          macro: false,
          typeParams: [],
          params: [],
          name: `const ${name}.${f.name}`,
          returnType: f.type,
          body: [giving],
          start: f.start,
          end: f.end,
          comptime: "const",
          owner,
        };
        const id = addBodyTo(this.tables, made);
        this.funcs.push(id);
        this.byName.set(`const ${name}.${f.name}`, id);
      }
    }
  }

  // Names the program's functions and finds `main`, before any body is checked.
  /** @throws {CompileError} */
  prepare(this: Mut<this>): void {
    for (const id of [...this.funcs]) {
      const f = this.tables.arenas.bodyOf(id);
      try {
        // A tag takes its strings, then its values as a rest parameter.
        const tag =
          f.params.length === 2 && tagStrings(f.params[0]) && f.params[1]!.rest;
        if (
          !tag &&
          f.params.length === 2 &&
          f.params[1]!.rest &&
          f.params[0]!.comptime
        ) {
          const strings: Ref<Param> = f.params[0]!;
          throw catalogued(
            "E1107",
            "check.tagStrings",
            [f.name],
            strings.start,
            strings.end,
          );
        } else if (
          !tag &&
          f.params.length > 0 &&
          f.params[0]!.comptime &&
          f.params[f.params.length - 1]!.rest
        ) {
          const rest: Ref<Param> = f.params[f.params.length - 1]!;
          throw catalogued(
            "E1102",
            "check.comptimeRest",
            [],
            rest.start,
            rest.end,
          );
        }
        const named = f.name.startsWith("const ")
          ? f.name.slice("const ".length as i64)
          : f.name.startsWith("lazy ")
            ? f.name.slice("lazy ".length as i64)
            : f.name.startsWith("tls ")
              ? f.name.slice("tls ".length as i64)
              : f.name;
        if (
          this.byName.has(f.name) ||
          this.byName.has(named) ||
          this.byName.has(`const ${named}`) ||
          this.byName.has(`lazy ${named}`) ||
          this.byName.has(`tls ${named}`) ||
          this.classes.has(named) ||
          this.templates.has(named) ||
          this.enums.has(named)
        )
          throw catalogued(
            "E0402",
            "check.alreadyDefined",
            [named],
            f.start,
            f.end,
          );
        this.byName.set(f.name, f.bodyId);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.recover(e);
      }
    }
    // Overloads are lowered on the tree, where an implementation lists its signatures' names;
    // as a body it names them by id.
    for (const id of [...this.funcs]) {
      const names = this.tables.arenas.bodyOf(id).overloadNames === undefined ? undefined : this.tables.arenas.bodyOf(id).overloadNames.clone();
      if (names === undefined) continue;
      let ids: BodyId[] = [];
      for (const w of names) ids.push(this.byName.get(w)!);
      let body = this.tables.arenas.bodyMut(id);
      body.overloads = ids;
    }
    // A body using a declaration that failed would only say it can't find it.
    this.stopOnErrors();
    this.main = this.byName.get("main");
    if (
      this.main === undefined &&
      !this.library &&
      !this.macros &&
      !this.module
    )
      throw catalogued("E0405", "check.noMain", [], 0, 0);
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
    if (
      f.self === undefined ||
      !f.self.mutable ||
      f.self.constructor === true ||
      !this.tables.typing.holdsRef(f.self.type)
    )
      return;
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
    return (
      this.classes.has(name) ||
      this.templates.has(name) ||
      this.decls.interfaces.has(name) ||
      this.enums.has(name)
    );
  }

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
    if (this.tables.arenas.bodyOf(id).owner !== undefined)
      this.instancingState.perInstanceMembers.add(
        this.tables.arenas.bodyOf(id).start,
      );
    const made = this.instancingState.definitions.get(id);
    if (made !== undefined) {
      let kept: InstanceId[] = [];
      for (
        let i = this.instancingState.pendingHead;
        i < this.instancingState.pending.length;
        i++
      ) {
        const p = this.instancingState.pending[i]!;
        if (p !== made) kept.push(p);
      }
      this.instancingState.pending = kept;
      this.instancingState.pendingHead = 0;
    }
  }

  recover(this: Mut<this>, e: CompileError): void {
    if (e.errors.length > 0) {
      for (const x of e.errors) this.recover(x.clone());
      return;
    }
    const checking = this.beingChecked;
    const placeholder =
      checking !== undefined &&
      !this.tables.arenas.instanceOf(checking).concrete;
    if ((this.definingGeneric || placeholder) && perInstance(e)) {
      this.perInstanceSeen = true;
      return;
    }
    if (e.code === "E0113") this.unending = true;
    // One mistake in a quote is made wherever its macro is applied, and reported once.
    const files: Ref<SourceFile[]> = this.tables.files;
    const at = writtenSpan(files, { start: e.start, end: e.end });
    if (
      this.workerMode &&
      (this.checkingPending || this.workerNonDeclaredClass)
    ) {
      for (const x of this.workerPendingErrors) {
        if (x.message !== e.message) continue;
        const was = writtenSpan(files, { start: x.start, end: x.end });
        if (was.start === at.start && was.end === at.end) return;
      }
      this.workerPendingErrors.push(e);
      return;
    }
    for (const x of this.errors) {
      if (x.message !== e.message) continue;
      const was = writtenSpan(files, { start: x.start, end: x.end });
      if (was.start === at.start && was.end === at.end) return;
    }
    this.errors.push(e);
  }

  // The error `e` is reported only because of: a class's refused `implements` claim, which a use
  // repeats, or the failure of a function a `try` calls, which left its throws unknown. A callee
  // only accounts for a `try` when its failure is reported itself: a recursive function's failure
  // may be that very `try`'s.
  private causeOf(e: Ref<CompileError>): CompileError | undefined {
    let claimed = false;
    for (const x of this.claimErrors) if (sameError(x, e)) claimed = true;
    if (!claimed) {
      for (const r of this.refused) {
        if (
          !e.message.includes(`'${r.type}'`) ||
          !e.message.includes(`'${r.trait}'`) ||
          !e.message.includes(r.reason)
        )
          continue;
        for (const x of this.claimErrors)
          if (
            x.message.includes(`'${r.trait}'`) &&
            x.message.includes(r.reason)
          )
            return x.clone();
      }
    }
    for (const [x, cause] of this.bodyCauses) {
      if (sameError(x, e)) return cause.clone();
    }
    for (const [x, callees] of this.tryCallees) {
      if (!sameError(x, e)) continue;
      for (const b of callees) {
        const failure = this.failed.get(b);
        if (
          failure === undefined ||
          this.tables.arenas.bodyOf(b).throws !== undefined
        )
          continue;
        let tried = false;
        for (const [y] of this.tryCallees)
          if (sameError(y, failure)) tried = true;
        if (!tried) return failure.clone();
      }
      return undefined;
    }
    return undefined;
  }

  // Reports the errors checking found: those with a cause after the rest, each pointing at its cause.
  /** @throws {CompileError} */
  stopOnErrors(this: Mut<this>): void {
    let roots: CompileError[] = [];
    let caused: CompileError[] = [];
    while (this.errors.length > 0) {
      let e = this.errors.shift()!;
      const cause = this.causeOf(e);
      if (cause === undefined) {
        roots.push(e);
        continue;
      }
      const note = noted(
        "diag.followsFrom",
        [cause.message],
        cause.start,
        cause.end,
      );
      e.notes.push(copyNote(note));
      e.causedBy = note;
      caused.push(e);
    }
    const files: Ref<SourceFile[]> = this.tables.files;
    for (let i: usize = 0; i < roots.length; i++)
      roots[i] = writtenError(files, roots[i]!.clone());
    for (let i: usize = 0; i < caused.length; i++)
      caused[i] = writtenError(files, caused[i]!.clone());
    roots.sort(bySpan);
    caused.sort(bySpan);
    while (caused.length > 0) roots.push(caused.shift()!);
    if (roots.length === 1) throw roots.shift()!;
    if (roots.length > 1) throw compileErrors(roots);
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
  resolveIn(
    this: Mut<this>,
    scope: Ref<Map<string, Type>> | undefined,
    t: Ref<TypeNode>,
  ): Type {
    try {
      return this.resolver().resolveIn(scope, t);
    } catch (e) {
      // A call inferring its callee's type arguments reads a `T[K]` over placeholders as a
      // placeholder of its own; the instance it makes computes it. A generic definition still
      // refuses it, which its check below takes as checking per instance.
      if (
        this.definingGeneric ||
        !(e instanceof CompileError) ||
        !perInstance(e)
      )
        throw e;
      return this.tables.typing.typeParameter(
        PER_INSTANCE,
        undefined,
        undefined,
      );
    }
  }

  /** @throws {CompileError} */
  resolveSigned(
    this: Mut<this>,
    f: BodyId,
    scope: Ref<Map<string, Type>>,
    t: Ref<TypeNode>,
  ): Type {
    const selfType = this.tables.arenas.bodyOf(f).self?.type;
    const sight = this.resolver().signatureSight(f);
    const outer = this.resolver().enterSight(sight);
    try {
      if (selfType !== undefined && !scope.has("this")) {
        let withThis = copyScope(scope);
        withThis.set("this", selfType);
        return this.resolveIn(withThis, t);
      }
      return this.resolveIn(scope, t);
    } finally {
      this.resolverState.sight = outer;
    }
  }

  /** @throws {CompileError} */
  paramTypeIn(
    this: Mut<this>,
    f: BodyId,
    scope: Ref<Map<string, Type>>,
    i: usize,
  ): Type {
    const sig = cloneSignature(this.tables.arenas.bodyOf(f));
    const sight = this.resolver().signatureSight(f);
    const outerSight = this.resolver().enterSight(sight);
    const outerScope = this.resolver().enterScope(copyScope(scope));
    if (sig.self !== undefined)
      this.resolverState.scope.set("this", sig.self.type);
    try {
      // A C or Rust function's default is given at each call, so its parameter is its plain type.
      if (sig.foreign === true && sig.params[i]!.default !== undefined)
        return this.paramType(
          { ...sig.params[i]!, default: undefined },
          sig.self !== undefined && sig.self.constructor,
        );
      // An auto-accessor setter whose type was inferred from its initializer takes the backing
      // field's inferred type.
      if (sig.backingField !== undefined && sig.params[i]!.type === undefined) {
        if (sig.self !== undefined) {
          const owner = sig.self.type;
          this.registry().layout(this.registryState.infoOf.get(owner)!);
          const found = this.tables.typing
            .rec(owner)
            .fields.find((field) => field.name === sig.backingField);
          if (found !== undefined)
            return this.tables.typing.heldArgument(found.type);
        } else if (sig.owner !== undefined) {
          const classId = this.registry().classOf(sig.owner).classId;
          const className = this.tables.arenas.classNodeOf(classId).name!;
          const constId = this.byName.get(
            `const ${className}.${sig.backingField}`,
          );
          if (constId !== undefined) {
            const constInstance = this.instanceOf(constId);
            const lockType = this.returnOf(constInstance, {
              start: sig.start,
              end: sig.end,
            });
            const low = this.tables.typing.lower(lockType);
            const rec = this.tables.typing.recOf(low);
            if (
              rec !== undefined &&
              rec.kind === "interior" &&
              rec.which === "Lock"
            ) {
              const inner = this.tables.typing.lowerKeepingBrands(rec.of);
              return this.tables.typing.heldArgument(inner);
            }
          }
        }
      }
      const type = this.paramType(
        sig.params[i]!,
        sig.self !== undefined && sig.self.constructor,
      );
      // A setter, or a non-implicit function parameter (such as one whose signature depends on
      // per-instance types like `M[K]`), has no instance per closure given: like a field, it
      // takes the stored callable.
      const tr =
        typeof type === "string" ? undefined : this.tables.typing.rec(type);
      return sig.accessor === true ||
        (sig.foreign !== true &&
          sig.js === undefined &&
          tr?.kind === "function" &&
          tr.generic === undefined &&
          !this.instancing().implicitOf(f).has(i))
        ? this.tables.typing.heldArgument(type)
        : type;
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
    return this.tables.typing.widenEnum(
      instance.branded?.returns ?? instance.returns,
    );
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
  classNamed(
    this: Mut<this>,
    name: string,
    args: Type[],
    at: Span,
  ): ClassType | undefined {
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
  constructorParams(
    this: Mut<this>,
    name: string,
    at: Span,
  ): Type[] | undefined {
    if (this.templates.has(name))
      throw catalogued(
        "E0801",
        "check.constructorParametersGeneric",
        [name],
        at.start,
        at.end,
      );
    const id = this.classes.get(name);
    if (id === undefined) return undefined;
    const ctor = this.tables.arenas.classOf(id).constructor;
    return this.instancing().declaredParams(
      cloneSignature(this.tables.arenas.bodyOf(ctor)),
    );
  }

  /** @throws {CompileError} */
  classInstanceType(
    this: Mut<this>,
    name: string,
    at: Span,
  ): ClassType | undefined {
    if (this.templates.has(name))
      throw catalogued(
        "E0801",
        "check.typeofGenericClass",
        [name],
        at.start,
        at.end,
      );
    const id = this.classes.get(name);
    if (id === undefined) return undefined;
    const c = this.tables.arenas.classOf(id);
    if (this.tables.arenas.classNodeOf(c.classId).abstract === true)
      throw catalogued(
        "E0701",
        "resolve.abstractClassType",
        [name],
        at.start,
        at.end,
      );
    return c.type;
  }

  // `typeof C`: the constructor type of the class C named as a value, taking its constructor's
  // parameters and giving a C.
  /** @throws {CompileError} */
  classValueType(this: Mut<this>, name: string, at: Span): FunctionType {
    if (this.templates.has(name))
      throw catalogued(
        "E0801",
        "check.typeofGenericClass",
        [name],
        at.start,
        at.end,
      );
    const c = this.tables.arenas.classOf(this.classes.get(name)!);
    const abstract =
      this.tables.arenas.classNodeOf(c.classId).abstract === true;
    const made = c.type;
    const ctorId = c.constructor;
    if (abstract)
      throw new CompileError(
        "E0701",
        `'${name}' is an abstract class, which can't be constructed, so it has no constructor type`,
        at.start,
        at.end,
      );
    const ctor = cloneSignature(this.tables.arenas.bodyOf(ctorId));
    const names = ctor.params.map((p, i) =>
      p.pattern.kind === "ident" ? p.pattern.name : `p${i}`,
    );
    const params = this.instancing().declaredParams(ctor);
    return this.tables.typing.functionType(
      names,
      params,
      made,
      undefined,
      false,
      true,
    );
  }

  // An interface is met by shape, as a conditional type's `extends` asks of it.
  /** @throws {CompileError} */
  conforms(this: Mut<this>, from: Type, to: Type, at: Span): boolean {
    const trait = this.recOf(to);
    return trait?.kind === "interface"
      ? unsatisfied(from, to as InterfaceType, this.members(), at) === undefined
      : this.tables.typing.fits(from, to);
  }

  typeNames(at: usize): string[] {
    return this.reached(
      [
        ...this.decls.aliases.keys(),
        ...this.classes.keys(),
        ...this.templates.keys(),
        ...this.decls.interfaces.keys(),
        ...this.enums.keys(),
      ],
      at,
    );
  }

  // A generic enum's variant made with other type arguments, while lowering.
  /** @throws {CompileError} */
  variantInstance(this: Mut<this>, v: VariantType, args: Type[]): VariantType {
    const r = this.tables.typing.rec(v);
    const at = this.checkingAt();
    return this.resolver()
      .enumInstance(r.enum, args, at)
      .variants.get(r.member)!;
  }

  /** @throws {CompileError} */
  interfaceInstance(
    this: Mut<this>,
    t: InterfaceType,
    args: Type[],
  ): InterfaceType {
    return this.resolver().interfaceInstance(t, args);
  }

  // A class first made while lowering is reported at the function being checked.
  /** @throws {CompileError} */
  classInstance(this: Mut<this>, c: ClassType, args: Type[]): ClassType {
    const at = this.checkingAt();
    const name = this.tables.typing.rec(c).generic!.name;
    return this.genericClasses().classNamed(name, args, at, true)!;
  }

  // Cached check for whether this program has an `async function main`, invalidated if `funcs` grows.
  hasAsyncMain(this: Mut<this>): boolean {
    if (this.library) return false;
    if (this.asyncMainCount !== this.funcs.length) {
      this.asyncMainCached = this.funcs.some(
        (g) =>
          this.tables.arenas.bodyOf(g).name === "main" &&
          this.tables.arenas.bodyOf(g).async === true,
      );
      this.asyncMainCount = this.funcs.length;
    }
    return this.asyncMainCached;
  }

  /** @throws {CompileError} */
  makeNeededInstances(this: Mut<this>) {
    while (this.tables.typing.needed.length > 0) {
      const batch = this.tables.typing.needed.splice(0);
      for (const n of batch) {
        if (n.kind === "class") this.classInstance(n.c, n.args.clone());
        else if (n.kind === "interface")
          this.interfaceInstance(n.t, n.args.clone());
        else if (n.kind === "variant")
          this.variantInstance(n.v, n.args.clone());
        else this.resolver().remakeRecursive(n.t, n.args.clone());
      }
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
    return this.settling !== undefined
      ? CLASS_ASKER + (this.settling as usize)
      : 0;
  }

  checking(): InstanceId | undefined {
    return this.beingChecked;
  }

  // Where the function being checked is written, which an error made while lowering points at.
  private checkingAt(): Span {
    if (this.beingChecked === undefined) return { start: 0, end: 0 };
    const f = bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(this.beingChecked),
    );
    return { start: f.start, end: f.end };
  }

  /** @throws {CompileError} */
  classParams(f: Ref<Body>): TypeParam[] {
    let out: TypeParam[] = [];
    if (f.scope === undefined || f.scope.size === 0 || f.owner === undefined)
      return out;
    // The class's node is there before it is laid out, which reading its type parameters doesn't need.
    for (const p of this.tables.arenas.classNodeOf(
      this.registryState.infoOf.get(f.owner)!,
    ).typeParams)
      out.push(cloneTypeParam(p));
    return out;
  }

  // Synchronously completes a deferred move check and `lowerTables` for an instance needed
  // immediately (such as during comptime evaluation), removing it from the deferred queue.
  /** @throws {CompileError} */
  private flushDeferredMove(this: Mut<this>, id: InstanceId): void {
    const lentFrom = this.tables.arenas.instanceOf(id).lentFrom;
    if (lentFrom !== undefined && this.deferredMoveIds.has(lentFrom)) {
      this.flushDeferredMove(lentFrom);
      return;
    }
    if (!this.deferredMoveIds.has(id)) return;
    this.deferredMoveIds.delete(id);
    const idx = this.deferredMoves.findIndex((j) => j.instanceId === id);
    if (idx < 0) return;
    let removed = this.deferredMoves.splice(idx as i64, 1);
    const job = removed.pop()!;
    let typing = replace(this.tables.typing, new Typing());
    let moved: MoveResult | undefined = undefined;
    try {
      const instance = this.tables.arenas.instanceOf(job.instanceId);
      const body = bodyOf(this.tables.arenas, instance);
      const statements = this.tables.arenas.treeOf(body.tree);
      moved = checkMoves(
        this.tables,
        typing,
        body,
        statements,
        instance,
        job.origins.slice(),
      );
    } catch (e) {
      if (e instanceof CompileError) {
        if (this.tables.session.borrows !== undefined && e.borrows.length > 0) {
          for (const b of e.borrows)
            this.tables.session.borrows.push({ ...b });
        }
        if (e.code === "E0204") {
          let named = e.clone();
          named.notes = named.notes.concat(
            this.instancing().askedFor(job.instanceId),
          );
          throw named;
        }
      }
      throw e;
    } finally {
      this.tables.typing = typing;
    }
    const result: Ref<MoveResult> = moved!;
    mergeMoveSessionLogs(this.tables, result);
    applyMoveFields(this.tables, job.instanceId, result);
    if (this.tables.arenas.instanceOf(job.instanceId).concrete)
      this.lowerTables(job.instanceId);
    const deps = this.lentMoveDependents.get(job.instanceId);
    if (deps !== undefined) {
      const copyDeps = [...deps];
      this.lentMoveDependents.delete(job.instanceId);
      for (const dep of copyDeps) {
        this.deferredMoveIds.delete(dep);
        applyMoveFields(this.tables, dep, result);
        if (this.tables.arenas.instanceOf(dep).concrete) this.lowerTables(dep);
      }
    }
  }

  // Runs a top-level const body in comptime, checking any function it calls before retrying.
  /** @throws {CompileError} */
  private evalComptimeBody(this: Mut<this>, instance: InstanceId): Value {
    while (true) {
      let need: InstanceId | undefined;
      const notes = this.tables.comptimeNotes.length;
      {
        let host = new ComptimeHost(this.tables, {
          done: this.done,
          inProgress: this.inProgress,
          deferred: this.deferredMoveIds,
        });
        try {
          return comptimeBody(host, instance);
        } catch (e) {
          if (host.needCheck !== undefined) need = host.needCheck;
          else throw e;
        }
      }
      while (this.tables.comptimeNotes.length > notes)
        this.tables.comptimeNotes.pop();
      if (this.deferredMoveIds.has(need!)) {
        this.flushDeferredMove(need!);
      } else {
        const wasParallel = this.parallelMoves;
        this.parallelMoves = false;
        try {
          this.checkBody(need!);
        } finally {
          this.parallelMoves = wasParallel;
        }
      }
      if (!this.done.has(need!)) {
        const name = this.tables.arenas.bodyOf(
          this.tables.arenas.instanceOf(need!).body,
        ).name;
        throw catalogued("E1101", "comptime.stillChecking", [name], 0, 0);
      }
    }
  }

  // Runs a comptime argument expression, checking any function it calls before retrying.
  /** @throws {CompileError} */
  private evalComptimeArgument(
    this: Mut<this>,
    site: InstanceId,
    arg: Ref<Expr>,
  ): Value {
    while (true) {
      let need: InstanceId | undefined;
      const notes = this.tables.comptimeNotes.length;
      {
        let host = new ComptimeHost(this.tables, {
          done: this.done,
          inProgress: this.inProgress,
          deferred: this.deferredMoveIds,
        });
        try {
          return comptimeArgument(host, site, arg);
        } catch (e) {
          if (host.needCheck !== undefined) need = host.needCheck;
          else throw e;
        }
      }
      while (this.tables.comptimeNotes.length > notes)
        this.tables.comptimeNotes.pop();
      if (this.deferredMoveIds.has(need!)) {
        this.flushDeferredMove(need!);
      } else {
        const wasParallel = this.parallelMoves;
        this.parallelMoves = false;
        try {
          this.checkBody(need!);
        } finally {
          this.parallelMoves = wasParallel;
        }
      }
      if (!this.done.has(need!)) {
        const name = this.tables.arenas.bodyOf(
          this.tables.arenas.instanceOf(need!).body,
        ).name;
        throw catalogued(
          "E1101",
          "comptime.stillChecking",
          [name],
          arg.start,
          arg.end,
        );
      }
    }
  }

  /** @throws {CompileError} */
  comptimeArgument(this: Mut<this>, arg: Ref<Expr>): Type {
    return this.comptimeLiteral(arg);
  }

  private hasReservedVersionField(t: Type): boolean {
    const r = this.recOf(t);
    if (r === undefined) return false;
    if (r.kind === "object") {
      return this.tables.typing
        .fieldsAsWritten(t as ObjectType)
        .some((f) => f.name === "__v");
    }
    if (r.kind === "class") {
      let cur: ClassType | undefined = t as ClassType;
      while (cur !== undefined) {
        const cr = this.tables.typing.rec(cur);
        if (cr.fields.some((f) => f.name === "__v")) return true;
        cur = cr.base;
      }
    }
    return false;
  }

  private findVersionMigrateFn(
    migrateName: string,
    declStart: usize,
  ): BodyId | undefined {
    const declFile = fileIndexAt(this.tables.files, declStart);
    let fallback: BodyId | undefined = undefined;
    for (const fid of this.funcs) {
      const b = this.tables.arenas.bodyOf(fid);
      if (b.name === migrateName) {
        if (fileIndexAt(this.tables.files, b.start) === declFile) return fid;
        if (fallback === undefined) fallback = fid;
      } else if (
        b.name.startsWith(`${migrateName}-fsh`) &&
        fileIndexAt(this.tables.files, b.start) === declFile
      ) {
        return fid;
      }
    }
    return fallback;
  }

  /** @throws {CompileError} */
  private buildVersionChain(
    this: Mut<this>,
    type: Type,
    byType: Ref<
      TypeMap<
        Type,
        { name: string; spec: VersionSpec; start: usize; end: usize }
      >
    >,
    visiting: Mut<TypeSet<Type>>,
  ): VersionInfo {
    const existing = this.tables.versionedTypes.get(type);
    if (existing !== undefined) return existing;
    const entry = byType.get(type)!;
    if (visiting.has(type))
      throw new CompileError(
        "E1104",
        `cyclic '@version' migration chain involving '${entry.name}'`,
        entry.spec.start,
        entry.spec.end,
      );
    visiting.add(type);
    const n = entry.spec.version;
    if (n === 1) {
      const info: VersionInfo = {
        version: 1,
        name: entry.name,
        steps: [{ version: 1, type }],
      };
      this.tables.versionedTypes.set(type, info.clone());
      visiting.delete(type);
      return info;
    }
    const migrateName = entry.spec.migrate!;
    const migStart = entry.spec.migrateStart ?? entry.spec.start;
    const migEnd = entry.spec.migrateEnd ?? entry.spec.end;
    const bodyId = this.findVersionMigrateFn(migrateName, entry.start);
    if (bodyId === undefined)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' must be a top-level function`,
        migStart,
        migEnd,
      );
    const b = cloneSignature(this.tables.arenas.bodyOf(bodyId));
    const hasExplicitTypeParams =
      (b.typeParams !== undefined &&
        b.typeParams.some((p) => !isLifetime(p))) ||
      b.params.some((p) => p.comptime);
    if (hasExplicitTypeParams)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' cannot be generic`,
        migStart,
        migEnd,
      );
    if (b.async === true)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' cannot be async`,
        migStart,
        migEnd,
      );
    if (b.generator === true)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' cannot be a generator`,
        migStart,
        migEnd,
      );
    if (b.throws !== undefined)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' cannot throw`,
        migStart,
        migEnd,
      );
    if (b.params.length !== 1 || b.params[0]!.type === undefined)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' must take exactly 1 typed parameter`,
        migStart,
        migEnd,
      );
    if (b.returnType === undefined)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' must declare return type '${entry.name}'`,
        migStart,
        migEnd,
      );
    const paramType = this.resolveType(b.params[0]!.type!.clone());
    const retType = this.resolveType(b.returnType!.clone());
    if (retType !== type)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' must return '${entry.name}', not '${this.tables.typing.show(retType)}'`,
        b.returnType!.start,
        b.returnType!.end,
      );
    const pr = this.recOf(paramType);
    let takesRef = false;
    let prevType: Type = paramType;
    if (pr?.kind === "ref") {
      if (pr.mutable)
        throw new CompileError(
          "E1104",
          `'@version(${n})' on '${entry.name}': migration '${migrateName}' parameter cannot be 'Mut<...>'`,
          b.params[0]!.start,
          b.params[0]!.end,
        );
      takesRef = true;
      prevType = pr.to;
    }
    if (entry.spec.from !== undefined) {
      const fromStart = entry.spec.fromStart ?? entry.spec.start;
      const fromEnd = entry.spec.fromEnd ?? entry.spec.end;
      const fromRefId = nextId(this.tables.ids);
      const fromType = this.resolveType({
        id: fromRefId,
        kind: "ref",
        name: entry.spec.from!.clone(),
        args: [],
        start: fromStart,
        end: fromEnd,
      });
      if (prevType !== fromType)
        throw new CompileError(
          "E1104",
          `'@version(${n})' on '${entry.name}': migration '${migrateName}' parameter type '${this.tables.typing.show(prevType)}' does not match 'from' type '${entry.spec.from}'`,
          fromStart,
          fromEnd,
        );
    }
    const prevEntry = byType.get(prevType);
    if (prevEntry === undefined)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': migration '${migrateName}' parameter type '${this.tables.typing.show(prevType)}' must be annotated with '@version(${n - 1})'`,
        migStart,
        migEnd,
      );
    if (prevEntry.spec.version !== n - 1)
      throw new CompileError(
        "E1104",
        `'@version(${n})' on '${entry.name}': expected migration from version ${n - 1}, but '${prevEntry.name}' is version ${prevEntry.spec.version}`,
        entry.spec.start,
        entry.spec.end,
      );
    const prevInfo = this.buildVersionChain(prevType, byType, visiting);
    const implicit = [...this.instancing().implicitOf(bodyId).entries()];
    let migInstanceId: InstanceId;
    if (implicit.length === 0) {
      migInstanceId = this.definition(bodyId);
    } else {
      let bindings = new Map<string, Type>();
      for (const [i, bound] of implicit) {
        bindings.set(`#${i}`, this.tables.typing.heldArgument(bound));
      }
      const made = this.instancing().instanceOf(b, bindings);
      migInstanceId = made.id;
      try {
        this.checkBody(migInstanceId);
      } catch (e) {
        if (e instanceof CompileError && e.code === "E0602")
          throw new CompileError(
            "E1104",
            `'@version(${n})' on '${entry.name}': migration '${migrateName}' cannot throw`,
            migStart,
            migEnd,
          );
        throw e;
      }
    }
    let steps: VersionStep[] = prevInfo.steps.map((s) => ({ ...s }));
    const lastIdx = (steps.length - 1) as usize;
    steps[lastIdx] = {
      ...steps[lastIdx]!,
      migrate: migInstanceId,
      migrateTakesRef: takesRef,
    };
    steps.push({ version: n, type });
    const info: VersionInfo = { version: n, name: entry.name, steps };
    this.tables.versionedTypes.set(type, info.clone());
    visiting.delete(type);
    return info;
  }

  // Verifies every `@version(n)` type and its `1 -> 2 -> ... -> n` migration chain, recording
  // the resolved `VersionInfo` in `tables.versionedTypes` for JSON codegen.
  /** @throws {CompileError} */
  private checkVersionedTypes(this: Mut<this>): void {
    if (this.tables.versionSpecs.size === 0) return;
    let byType = new TypeMap<
      Type,
      { name: string; spec: VersionSpec; start: usize; end: usize }
    >();
    let orderedTypes: Type[] = [];
    let aliasWork: {
      name: string;
      spec: VersionSpec;
      start: usize;
      end: usize;
    }[] = [];
    for (const [name, alias] of this.decls.aliases) {
      const spec = this.tables.versionSpecs.get(alias.start);
      if (spec === undefined) continue;
      aliasWork.push({
        name,
        spec: { ...spec },
        start: alias.start,
        end: alias.end,
      });
    }
    for (const item of aliasWork) {
      const aliasRefId = nextId(this.tables.ids);
      const t = this.resolver().resolveType({
        id: aliasRefId,
        kind: "ref",
        name: item.name,
        args: [],
        start: item.start,
        end: item.end,
      });
      if (this.hasReservedVersionField(t))
        throw new CompileError(
          "E1104",
          `versioned type '${item.name}' cannot declare a field named '__v' (reserved for the version tag)`,
          item.start,
          item.end,
        );
      byType.set(t, item.clone());
      orderedTypes.push(t);
    }
    for (const [name, cid] of this.classes) {
      const node = this.tables.arenas.classNodeOf(cid);
      const spec = this.tables.versionSpecs.get(node.start);
      if (spec === undefined) continue;
      if (node.derives === undefined || !node.derives.includes("Json"))
        throw new CompileError(
          "E1104",
          `'@version' on class '${name}' requires '@derive(Json)'`,
          spec.start,
          spec.end,
        );
      const t = this.tables.arenas.classOf(cid).type;
      if (this.hasReservedVersionField(t))
        throw new CompileError(
          "E1104",
          `versioned type '${name}' cannot declare a field named '__v' (reserved for the version tag)`,
          node.start,
          node.end,
        );
      byType.set(t, {
        name,
        spec: { ...spec },
        start: node.start,
        end: node.end,
      });
      orderedTypes.push(t);
    }
    let visiting = new TypeSet<Type>();
    for (const t of orderedTypes) this.buildVersionChain(t, byType, visiting);
  }

  // Ensures no versioned migration function inferred a `throws` clause while its body was checked.
  /** @throws {CompileError} */
  private verifyVersionedMigrations(this: Mut<this>): void {
    if (this.tables.versionedTypes.size === 0) return;
    for (const info of this.tables.versionedTypes.values()) {
      for (const step of info.steps) {
        if (step.migrate === undefined) continue;
        const inst = this.tables.arenas.instanceOf(step.migrate);
        const b = bodyOf(this.tables.arenas, inst);
        const threwInBody =
          inst.throws !== undefined ||
          this.errors.some(
            (e) => e.code === "E0602" && e.start >= b.start && e.end <= b.end,
          );
        if (threwInBody) {
          throw new CompileError(
            "E1104",
            `'@version(${info.version})' on '${info.name}': migration '${b.name}' cannot throw`,
            b.start,
            b.end,
          );
        }
      }
    }
  }

  /** @throws {CompileError} */
  run(this: Mut<this>): {
    instances: InstanceId[];
    warnings: CompileError[];
    effects: EffectTable;
  } {
    this.runBodies();
    stopAfter(this.tables.session, "moves");
    // What follows reads every body's results.
    return this.finish();
  }

  // Compiler check pipeline; async only to await parallel move-check workers.
  @allow("blocking")
  async runAsync(
    this: Mut<this>,
  ): Promise<{
    instances: InstanceId[];
    warnings: CompileError[];
    effects: EffectTable;
  }> throws CompileError {
    const toCheck = this.setupDeclarations();
    return await this.runAfterSetupAsync(toCheck);
  }

  @allow("blocking")
  async runAfterSetupAsync(
    this: Mut<this>,
    toCheck: Ref<BodyId[]>,
  ): Promise<{
    instances: InstanceId[];
    warnings: CompileError[];
    effects: EffectTable;
  }> throws CompileError {
    this.runBodiesSequential(toCheck);
    await this.drainDeferredMoves();
    stopAfter(this.tables.session, "moves");
    // What follows reads every body's results.
    return this.finish();
  }

  /** @throws {CompileError} */
  private runBodies(this: Mut<this>): void {
    const toCheck = this.setupDeclarations();
    this.runBodiesSequential(toCheck);
  }

  // Single-threaded declaration registration: class linking, layout, generic definitions,
  // aliases, enums, claims, borrow inference, and versioned types. Returns root bodies to check.
  /** @throws {CompileError} */
  setupDeclarations(this: Mut<this>): BodyId[] {
    for (const c of [...this.classes.values()])
      this.registry().link(c, new TypeSet<ClassType>());
    this.tables.typing.setJsError(
      this.tables.arenas.classOf(this.classes.get("JsError"))?.type,
    );
    // Classes are laid out before any body is checked, since checking one may need another's
    // fields. Until the resolver exists, a generic class's instance waits for `start`.
    // Laying out a class may register another, which is laid out in turn, as the map's order has it.
    let laid: usize = 0;
    while (true) {
      let infos: ClassId[] = [];
      for (const c of this.registryState.infoOf.values()) infos.push(c);
      if (laid >= infos.length) break;
      for (let i = laid; i < infos.length; i++)
        this.registry().layout(infos[i]!);
      laid = infos.length;
    }
    this.genericClasses().start();
    this.genericClasses().define();
    this.genericStaticFields();
    // Aliases are checked once classes are laid out, since one may read a class's fields or a
    // function's inferred result, and so is an enum with no type parameters, made now so a
    // payload naming no type is caught unused.
    this.resolver().validate();
    let plain: string[] = [];
    for (const [name, e] of this.enums)
      if (e.data !== undefined && e.data!.params.length === 0) plain.push(name);
    for (const name of plain) {
      const e = { ...this.enums.get(name)! };
      const at = { start: e.data!.at.start, end: e.data!.at.end };
      const type = this.resolver().enumInstance(name, [], at).type;
      this.enums.set(name, { ...e, type });
    }
    if (!this.isReachableOnly())
      for (const c of [...this.classes.values()]) this.implementsSignatures(c);
    // An enum with computed members is settled when first read; one nothing reads still reports
    // a bad initializer.
    for (const name of [...this.enums.keys()]) settleEnum(this, name);
    // The classes as declared, and generic classes' definitions; any other is an instance a call made.
    this.declaredClasses = new Set<ClassId>([...this.registryState.unsettled]);
    const declaredClasses = new Set<ClassId>([...this.declaredClasses]);
    // A class's `implements` claims are checked before any body uses the class, so a refused one is
    // reported at the class rather than at each use. In reachable-only mode, claims run when each
    // class is reached and settled.
    if (!this.isReachableOnly()) {
      for (const c of declaredClasses) {
        try {
          this.registry().claims(c);
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          this.claimErrors.push(e.clone());
          this.recover(e);
        }
      }
    }
    this.inferBorrows();
    this.checkVersionedTypes();
    if (this.tables.session.plain === true) this.dropWritten();
    const reachableOnly = this.isReachableOnly();
    if (reachableOnly) this.registryState.unsettled = [];
    return reachableOnly ? this.reachableRoots() : [...this.funcs];
  }

  // Checks a single top-level root body with the same generic/error recovery as `runBodiesSequential`.
  /** @throws {CompileError} */
  private checkRootBody(this: Mut<this>, id: BodyId): void {
    const reported = this.errors.length;
    try {
      this.definingGeneric = this.instancing().generic(id);
      this.tables.typing.openWithin = this.definingGeneric;
      this.perInstanceSeen = false;
      const definition = this.definition(id);
      if (this.done.has(definition)) {
        this.definingGeneric = false;
        this.tables.typing.openWithin = false;
        return;
      }
      this.checkingTopFunc = true;
      try {
        this.checkBody(definition);
      } finally {
        this.checkingTopFunc = false;
      }
      this.definingGeneric = false;
      this.tables.typing.openWithin = this.definingGeneric;
      if (this.perInstanceSeen) this.perInstanceOnly(id, reported);
    } catch (e) {
      this.definingGeneric = false;
      this.tables.typing.openWithin = this.definingGeneric;
      // `keyof T` and `T[K]` over the function's own type parameters are computed per instance,
      // so a generic function using them is checked as each call instantiates it.
      if (
        e instanceof CompileError &&
        perInstance(e) &&
        this.instancing().generic(id)
      ) {
        this.perInstanceOnly(id, reported);
        return;
      }
      // A package's function Fish can't type is refused where a program calls it.
      if (
        this.tables.arenas.bodyOf(id).js === undefined ||
        !(e instanceof CompileError)
      ) {
        // A bad signature fails before the body's check does, and fails each call of it as well.
        if (!(e instanceof CompileError)) throw e;
        if (!this.failed.has(id)) this.failed.set(id, e.clone());
        this.recover(e);
        return;
      }
      this.tables.typing.jsUncalled.set(
        cloneSignature(this.tables.arenas.bodyOf(id)),
        e,
      );
    }
  }

  // Sum of sizes of global `Tables` side-maps mutated by special std/interop/lowering calls.
  // A body whose check leaves this unchanged wrote only to its own `Instance` and `Body`.
  private tablesSideFingerprint(): usize {
    const t: Ref<Tables> = this.tables;
    return (
      t.jsCalls.ids().length +
      t.jsGiven.ids().length +
      t.jsUses.length +
      t.jsExports.ids().length +
      t.jsMembers.ids().length +
      t.jsMethods.ids().length +
      t.jsNews.ids().length +
      t.jsStatics.ids().length +
      t.jsCrossings.ids().length +
      t.routes.ids().length +
      t.routerAuth.size +
      t.served.size +
      t.links.size +
      t.comptimeNotes.length +
      t.equalities.size +
      t.printCalls.ids().length +
      t.consoleGroups.ids().length +
      t.consoleCalls.ids().length +
      t.formatCalls.ids().length +
      t.inspectCalls.ids().length +
      t.printed.ids().length +
      t.clocks.ids().length +
      t.jsonCalls.ids().length +
      t.parses.ids().length +
      t.asserts.ids().length +
      t.dbgTexts.ids().length +
      t.panics.ids().length +
      t.memCalls.ids().length +
      t.bitCalls.ids().length +
      t.hintCalls.ids().length +
      t.loopInvariants.ids().length +
      t.contractOlds.ids().length +
      t.regexStringCalls.ids().length +
      t.regexCalls.ids().length +
      t.regexNews.ids().length +
      t.dynamicRegexCalls.ids().length +
      t.fixedPrints.ids().length +
      t.precisionPrints.ids().length +
      t.maths.ids().length +
      t.integerCalls.ids().length +
      t.integerConversions.ids().length +
      t.floatBits.ids().length +
      t.tagCalls.ids().length +
      t.tupleLiterals.ids().length +
      t.restStarts.ids().length +
      t.restOptional.ids().length +
      t.computed.ids().length +
      t.fixedFills.ids().length +
      t.fixedArrays.ids().length +
      t.fixedFroms.ids().length +
      t.simdCalls.ids().length +
      t.stringBuilds.ids().length +
      t.spreadArgs.ids().length +
      t.joinCalls.ids().length +
      t.abortCalls.ids().length +
      t.finishedReads.ids().length +
      t.definiteSlots.ids().length +
      t.sameValues.ids().length +
      t.sameZeros.ids().length +
      t.blockingRuns.ids().length +
      t.discarded.ids().length +
      t.parsedArgs.ids().length +
      t.timerSets.ids().length +
      t.timerWrappers.ids().length +
      t.timerCalls.ids().length +
      t.combinedCalls.ids().length +
      t.groupCalls.ids().length +
      t.promiseVariants.ids().length +
      t.quotes.ids().length +
      t.entryUpdates.ids().length +
      t.fills.ids().length +
      t.packed.ids().length +
      t.pairs.ids().length +
      t.pairLists.ids().length +
      t.emptyRests.ids().length +
      t.partLiterals.size +
      t.unionArms.size +
      t.thisPredicates.size +
      t.madeArrows.ids().length +
      t.fnValueBodies.size +
      t.thisCalls.ids().length +
      t.arrowNames.ids().length +
      t.mockArrows.size +
      t.constructArrows.ids().length +
      t.constructCalls.ids().length +
      t.elementArrows.ids().length +
      t.lengthChecks.ids().length +
      t.fileCalls.ids().length +
      t.syncFileCalls.ids().length +
      t.jsEvaluations.ids().length +
      t.exitHooks.ids().length +
      t.cGlobalUses.ids().length +
      t.threadLocalUses.ids().length +
      t.cCallbacks.ids().length +
      t.cssUsed.size +
      t.numericAs.ids().length +
      t.selfCalls.ids().length +
      t.heldUntil.ids().length +
      t.destructuredParts.ids().length +
      t.earlyReads.size +
      t.liftedFunctions.ids().length +
      t.nestedFunctions.ids().length +
      t.nestedMarks.size +
      t.nestedBindings.size +
      t.nestedUsed.size +
      t.dictCalls.ids().length +
      t.dictAs.ids().length +
      t.forInKeys.ids().length +
      t.objectReads.ids().length +
      t.ofElements.ids().length +
      t.substituted.ids().length +
      t.filling.ids().length +
      t.jsThrowing.ids().length +
      t.jsAccessors.ids().length +
      t.jsOptionalOf.ids().length +
      t.keyed.size +
      t.numberKeys.size +
      t.symbolKeys.size +
      t.loopParts.ids().length +
      t.insertedAfter.ids().length +
      t.wrappedIn.ids().length +
      t.unusedDefaults.ids().length +
      t.unwrapped.size +
      t.placesActedOn.size +
      t.droppedDefaults.size +
      t.timerMains.ids().length +
      t.dynCalls.ids().length +
      t.optionalCalls.ids().length +
      t.presenceTests.ids().length +
      t.weakTests.size +
      t.kindTests.ids().length +
      t.typeofChains.size +
      t.patternTests.ids().length +
      t.keyTests.ids().length +
      t.ownKeyTests.ids().length +
      t.bigWraps.ids().length +
      t.symbolCalls.ids().length +
      t.defaulted.ids().length +
      t.fallbacks.ids().length +
      t.declaredTypes.ids().length +
      t.renamed.ids().length +
      t.prologues.ids().length +
      t.arrowValues.ids().length +
      t.presetTypes.ids().length +
      t.parsedQuotes.ids().length +
      t.stringArrays.size +
      t.constants.size +
      t.disposers.size +
      t.jsonDefaults.size +
      t.toJsons.size +
      t.disposing.length +
      t.dynMembers.size +
      t.comptimeDyns.size +
      t.unknownJson.length +
      t.dynSets.length +
      t.dynNarrower.length +
      t.dynTests.length
    );
  }

  // Checks one worker's deterministic slice of root bodies and declared classes, then drains
  // any instances demanded by that slice. Returns the root `BodyId`s that completed cleanly
  // without mutating global side tables and can be merged directly into the main checker.
  /** @throws {CompileError} */
  checkBodyPartition(
    this: Mut<this>,
    toCheck: Ref<BodyId[]>,
    bodyIndices: Ref<usize[]>,
    classIndices: Ref<usize[]>,
    baseBodyCount: usize,
  ): BodyId[] {
    const reachableOnly = this.isReachableOnly();
    let ownedBodies = new Set<BodyId>();
    let transferable: BodyId[] = [];
    for (const idx of bodyIndices) {
      if (idx >= toCheck.length) continue;
      const id = toCheck[idx]!;
      ownedBodies.add(id);
      const isGen = this.instancing().generic(id);
      const body = this.tables.arenas.bodyOf(id);
      const eligible =
        id <= baseBodyCount &&
        !isGen &&
        body.async !== true &&
        body.generator !== true &&
        body.comptime === undefined &&
        body.closure === undefined &&
        !this.macroBodies.has(id) &&
        body.js === undefined;
      const sideBefore = this.tablesSideFingerprint();
      const closuresBefore = this.closures.length;
      const brokenBefore = this.broken.ids().length;
      const continuedBefore = this.continued.ids().length;
      const exhaustiveBefore = this.exhaustive.ids().length;
      const errorsBefore = this.errors.length;
      const pendingErrorsBefore = this.workerPendingErrors.length;
      this.checkRootBody(id);
      if (
        eligible &&
        this.errors.length === errorsBefore &&
        this.workerPendingErrors.length === pendingErrorsBefore &&
        this.tablesSideFingerprint() === sideBefore &&
        this.closures.length === closuresBefore &&
        this.broken.ids().length === brokenBefore &&
        this.continued.ids().length === continuedBefore &&
        this.exhaustive.ids().length === exhaustiveBefore
      ) {
        transferable.push(id);
      }
    }
    if (!reachableOnly) {
      // Check typed arrows belonging to bodies in this worker's partition.
      let ownArrows: {
        body: BodyId;
        type: TypeNode;
        arrow: Span & { throws?: TypeNode };
        name: string;
      }[] = [];
      for (const a of this.typedArrows) {
        if (ownedBodies.has(a.body)) ownArrows.push(a.clone());
      }
      this.typedArrows = ownArrows;
      this.checkTypedArrows(false);
      const declaredList = [...this.declaredClasses];
      let ownedClasses = new Set<ClassId>();
      for (const cIdx of classIndices) {
        if (cIdx < declaredList.length) ownedClasses.add(declaredList[cIdx]!);
      }
      let filtered: ClassId[] = [];
      for (const c of this.registryState.unsettled) {
        if (!this.declaredClasses.has(c) || ownedClasses.has(c))
          filtered.push(c);
      }
      this.registryState.unsettled = filtered;
    }
    this.drain();
    if (reachableOnly) {
      let ownArrows: {
        body: BodyId;
        type: TypeNode;
        arrow: Span & { throws?: TypeNode };
        name: string;
      }[] = [];
      for (const a of this.typedArrows) {
        if (ownedBodies.has(a.body)) ownArrows.push(a.clone());
      }
      this.typedArrows = ownArrows;
      this.checkTypedArrows(true);
    }
    if (this.errors.length === 0) this.verifyVersionedMigrations();
    return transferable;
  }

  // Extracts a self-contained checked body instance from this worker for direct merge into main.
  extractBodyTransfer(
    this: Mut<this>,
    bodyId: BodyId,
    baseBodyCount: usize,
  ): CheckedBodyTransfer | undefined {
    const made = this.instancingState.instances.get(bodyId);
    const instId = made !== undefined ? made.get("") : undefined;
    if (instId === undefined || !this.done.has(instId)) return undefined;
    const instRef = this.tables.arenas.instanceOf(instId);
    if (
      !instRef.concrete ||
      instRef.retired === true ||
      instRef.lowered !== undefined ||
      instRef.frame !== undefined ||
      instRef.future !== undefined ||
      instRef.generator !== undefined ||
      instRef.closure !== undefined ||
      instRef.envs !== undefined ||
      instRef.made !== undefined ||
      instRef.inner !== undefined ||
      instRef.iterators !== undefined ||
      instRef.captures !== undefined ||
      instRef.dyns !== undefined ||
      instRef.predicates !== undefined ||
      instRef.keptBy !== undefined ||
      instRef.lentFrom !== undefined ||
      instRef.keepsAssumedBy !== undefined ||
      instRef.patterns.ids().length > 0 ||
      instRef.told.stores.size > 0 ||
      instRef.told.dynUses.length > 0 ||
      instRef.told.dynNarrower.length > 0
    ) {
      return undefined;
    }
    let neededLocals = new Set<LocalId>();
    if (instRef.resultLocal !== undefined)
      neededLocals.add(instRef.resultLocal);
    if (instRef.branded !== undefined) {
      for (const lid of instRef.branded.params.keys()) neededLocals.add(lid);
    }
    for (const k of instRef.locals.ids()) {
      const lid = instRef.locals.getById(k);
      if (lid !== undefined) neededLocals.add(lid);
    }
    let localIds = [...neededLocals];
    localIds.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    let locals: LocalTransfer[] = [];
    let changedLocals: LocalId[] = [];
    let constableLocals: LocalId[] = [];
    for (const lid of localIds) {
      const l = this.tables.arenas.localOf(lid);
      if (this.tables.changed.has(lid)) changedLocals.push(lid);
      if (this.tables.constable.has(lid)) constableLocals.push(lid);
      locals.push({
        workerId: lid,
        local: {
          name: l.name,
          type: l.type,
          mutable: l.mutable,
          param: l.param,
          id: l.id,
          localId: l.localId,
          generic: l.generic,
          using: l.using,
          constAt: l.constAt,
          at: l.at,
        },
      });
    }
    let declarations: usize[] = [];
    for (const k of instRef.locals.ids()) {
      if (this.tables.declarations.has(k)) declarations.push(k);
    }
    let neededTargets = new Set<InstanceId>();
    for (const k of instRef.calls.ids()) {
      const cid = instRef.calls.getById(k);
      if (cid !== undefined) neededTargets.add(cid);
    }
    for (const k of instRef.setters.ids()) {
      const sid = instRef.setters.getById(k);
      if (sid !== undefined) neededTargets.add(sid);
    }
    for (const k of instRef.raises.ids()) {
      const r = instRef.raises.getById(k);
      if (r !== undefined && r.via !== undefined) neededTargets.add(r.via);
    }
    let targetIds = [...neededTargets];
    targetIds.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    let callTargets: CallTargetDesc[] = [];
    for (const tid of targetIds) {
      const target = this.tables.arenas.instanceOf(tid);
      if (target.body > baseBodyCount) return undefined;
      let bindings: [string, Type][] = [];
      for (const [k, t] of target.bindings) bindings.push([k, t]);
      callTargets.push({ workerId: tid, body: target.body, bindings });
    }
    const body = this.tables.arenas.bodyOf(bodyId);
    const tree = cloneStmts(this.tables.arenas.treeOf(body.tree));
    let params: Param[] = [];
    for (const p of body.params) params.push(cloneParam(p));
    const paramsRebuilt = body.paramsRebuilt === true;
    const placeholder: Instance = {
      id: instId,
      body: bodyId,
      symbol: body.name,
      bindings: new Map<string, Type>(),
      concrete: false,
      depth: 0,
      returns: "void",
      ...emptyTables(true),
    };
    const ownedInst = this.tables.arenas.swapInstance(instId, placeholder);
    return new CheckedBodyTransfer(
      bodyId,
      ownedInst,
      locals,
      changedLocals,
      constableLocals,
      declarations,
      callTargets,
      tree,
      params,
      paramsRebuilt,
      this.tables.ids.last,
    );
  }

  // Merges a validated worker-checked body into this checker without re-checking it.
  mergeTransferredBody(
    this: Mut<this>,
    extraTypes: Ref<TypeRecord[]>,
    baseTypeCount: usize,
    baseBodyCount: usize,
    transfer: Mut<CheckedBodyTransfer>,
    typeCache: Mut<Map<usize, Type>>,
  ): boolean throws CompileError {
    let seen = new Map<usize, boolean>();
    if (
      !canTransferCheckedBody(
        transfer,
        baseTypeCount,
        baseBodyCount,
        extraTypes,
        seen,
      )
    )
      return false;
    const mainInstId = this.definition(transfer.bodyId);
    if (this.done.has(mainInstId)) return false;
    let localMap = new Map<LocalId, LocalId>();
    for (const lt of transfer.locals) {
      const mappedType = reinternWorkerType(
        lt.local.type,
        baseTypeCount,
        extraTypes,
        this.tables.typing,
        typeCache,
      )!;
      const added = this.tables.arenas.addLocal({
        name: lt.local.name,
        type: mappedType,
        mutable: lt.local.mutable,
        param: lt.local.param,
        id: lt.local.id,
        generic: lt.local.generic,
        using: lt.local.using,
        constAt: lt.local.constAt,
        at: lt.local.at,
      });
      localMap.set(lt.workerId, added.localId);
    }
    for (const lid of transfer.changedLocals) {
      const mapped = localMap.get(lid);
      if (mapped !== undefined) this.tables.changed.add(mapped);
    }
    for (const lid of transfer.constableLocals) {
      const mapped = localMap.get(lid);
      if (mapped !== undefined) this.tables.constable.add(mapped);
    }
    for (const declId of transfer.declarations) {
      this.tables.declarations.add(declId);
    }
    let instMap = new Map<InstanceId, InstanceId>();
    for (const ct of transfer.callTargets) {
      if (ct.bindings.length === 0) {
        instMap.set(ct.workerId, this.definition(ct.body));
      } else {
        let bindings = new Map<string, Type>();
        for (const pair of ct.bindings) {
          bindings.set(
            pair[0],
            reinternWorkerType(
              pair[1],
              baseTypeCount,
              extraTypes,
              this.tables.typing,
              typeCache,
            )!,
          );
        }
        const sig = cloneSignature(this.tables.arenas.bodyOf(ct.body));
        instMap.set(ct.workerId, this.instancing().instanceOf(sig, bindings).id);
      }
    }
    remapTransferredInstance(
      transfer.instance,
      mainInstId,
      baseTypeCount,
      extraTypes,
      this.tables.typing,
      typeCache,
      localMap,
      instMap,
    );
    const placeholder: Instance = {
      id: mainInstId,
      body: transfer.bodyId,
      symbol: transfer.instance.symbol,
      bindings: new Map<string, Type>(),
      concrete: false,
      depth: 0,
      returns: "void",
      ...emptyTables(true),
    };
    const ownedInst = replace(transfer.instance, placeholder);
    this.tables.arenas.putInstance(ownedInst);
    const tree = this.tables.arenas.bodyOf(transfer.bodyId).tree;
    const ownedTree = replace<Stmt[]>(transfer.tree, []);
    this.tables.arenas.setTree(tree, ownedTree);
    let bodyMut = this.tables.arenas.bodyMut(transfer.bodyId);
    bodyMut.params = replace<Param[]>(transfer.params, []);
    if (transfer.paramsRebuilt) bodyMut.paramsRebuilt = true;
    this.tables.rewrites.startRebuild(tree);
    this.tables.rewrites.endRebuild();
    if (transfer.maxNodeId > this.tables.ids.last)
      this.tables.ids.last = transfer.maxNodeId;
    this.done.add(mainInstId);
    return true;
  }

  /** @throws {CompileError} */
  private runBodiesSequential(this: Mut<this>, toCheck: Ref<BodyId[]>): void {
    const reachableOnly = this.isReachableOnly();
    for (const id of toCheck) {
      this.checkRootBody(id);
    }
    if (!reachableOnly) this.checkTypedArrows(false);
    if (this.errors.length === 0) this.moduleValues();
    this.drain();
    if (reachableOnly) this.checkTypedArrows(true);
    this.verifyVersionedMigrations();
    if (this.tables.moduleValues.length > 0) this.handedMembers();
  }

  private isReachableOnly(): boolean {
    return this.tables.session.reachableOnly === true && !this.macros;
  }

  reachClass(this: Mut<this>, body: BodyId): void {
    const owner = this.tables.arenas.bodyOf(body).owner;
    if (owner === undefined) return;
    const c = this.registryState.infoOf.get(owner!);
    if (c !== undefined) this.reachClassId(c);
  }

  private reachClassId(this: Mut<this>, c: ClassId): void {
    if (this.settledClasses.has(c)) return;
    this.settledClasses.add(c);
    this.registryState.unsettled.push(c);
    const base = this.tables.arenas.classOf(c).base;
    if (base !== undefined) this.reachClassId(base);
  }

  private startUpMakings(): Set<string> {
    let out = new Set<string>();
    for (const id of this.funcs) {
      const b = this.tables.arenas.bodyOf(id);
      if (b.name !== START_UP || b.closure !== undefined) continue;
      for (const s of this.tables.arenas.treeOf(b.tree)) {
        const name = madeConst(s);
        if (name !== undefined) out.add(name);
      }
    }
    return out;
  }

  private reachableRoots(): BodyId[] {
    const makings = this.startUpMakings();
    let roots: BodyId[] = [];
    for (const id of this.funcs) {
      const b = this.tables.arenas.bodyOf(id);
      if (
        id === this.main ||
        b.name === START_UP ||
        b.init === true ||
        b.kernel === true ||
        b.comptime === "block" ||
        b.name.startsWith("tls ") ||
        (this.library && b.exported === true) ||
        (b.comptime === "const" && makings.has(b.name))
      )
        roots.push(id);
    }
    return roots;
  }

  /** @throws {CompileError} */
  private checkTypedArrows(this: Mut<this>, onlyReached: boolean): void {
    while (this.typedArrows.length > 0) {
      const arrows = this.typedArrows.splice(0);
      for (let ai: usize = 0; ai < arrows.length; ai++) {
        const { body, type, arrow, name } = arrows[ai]!.clone();
        if (onlyReached && !this.instancingState.instances.has(body)) continue;
        try {
          const want = this.resolveType(type);
          const got = this.functionTypeOf(
            cloneSignature(this.tables.arenas.bodyOf(body)),
            arrow,
          );
          if (!this.tables.typing.fits(got, want))
            throw catalogued(
              "E0101",
              "expr.typeNotAssignable",
              [this.tables.typing.show(got), this.tables.typing.show(want)],
              arrow.start,
              arrow.end,
            );
          // The function type `typeof` gives carries no error type, so the arrow's is checked here.
          const throwsAt =
            arrow.throws !== undefined
              ? { start: arrow.throws!.start, end: arrow.throws!.end }
              : undefined;
          const named =
            arrow.throws !== undefined
              ? this.resolveType(arrow.throws!)
              : undefined;
          const thrown =
            named !== undefined && !this.tables.typing.isNever(named)
              ? this.tables.typing.stored(named)
              : undefined;
          const wanted = this.recOf(want);
          const allowed =
            wanted?.kind === "function" ? wanted.throws : undefined;
          if (
            thrown !== undefined &&
            (allowed === undefined || !this.tables.typing.fits(thrown, allowed))
          ) {
            throw catalogued(
              "E0602",
              "check.constThrowsUndeclared",
              [
                name,
                this.tables.typing.show(thrown),
                this.tables.typing.show(want),
              ],
              throwsAt!.start,
              throwsAt!.end,
            );
          }
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          this.recover(e);
        }
      }
    }
  }

  // Runs all deferred independent move checks across worker threads (when enough work is queued)
  // and merges their results, logs, lowering, and diagnostics in exact encounter order.
  // Compiler check pipeline; timingEnd reads memory stats once workers complete.
  @allow("blocking")
  private async drainDeferredMoves(this: Mut<this>): Promise<void> throws CompileError {
    if (this.deferredMoves.length === 0) return;
    const mark = timingStart(this.tables);
    const jobs = this.deferredMoves.splice(0);
    this.deferredMoveIds.clear();
    const minParallel: usize = this.moveWorkersExplicit
      ? 2
      : DEFAULT_PARALLEL_MOVE_THRESHOLD;
    const useWorkers: usize =
      this.moveWorkers > 1 && jobs.length >= minParallel
        ? this.moveWorkers < jobs.length
          ? this.moveWorkers
          : jobs.length
        : 1;
    let outcomes: MoveWorkerOutcome[] = [];
    if (useWorkers <= 1) {
      let typing = replace(this.tables.typing, new Typing());
      try {
        for (let i: usize = 0; i < jobs.length; i++) {
          const job: Ref<DeferredMoveMeta> = jobs[i]!;
          const instance = this.tables.arenas.instanceOf(job.instanceId);
          const body = bodyOf(this.tables.arenas, instance);
          const statements = this.tables.arenas.treeOf(body.tree);
          try {
            const moved = checkMoves(
              this.tables,
              typing,
              body,
              statements,
              instance,
              job.origins.slice(),
            );
            outcomes.push(
              new MoveWorkerOutcome(i, job.instanceId, moved, undefined),
            );
          } catch (e) {
            if (!(e instanceof CompileError)) throw e;
            outcomes.push(
              new MoveWorkerOutcome(i, job.instanceId, undefined, e),
            );
          }
        }
      } finally {
        this.tables.typing = typing;
      }
    } else {
      let batches: DeferredMoveWork[][] = [];
      let typings: Typing[] = [];
      for (let w: usize = 0; w < useWorkers; w++) {
        batches.push([]);
        typings.push(this.tables.typing.cloneForWorker());
      }
      for (let i: usize = 0; i < jobs.length; i++) {
        const job: Ref<DeferredMoveMeta> = jobs[i]!;
        batches[i % useWorkers]!.push({
          index: i,
          instanceId: job.instanceId,
          origins: job.origins.slice(),
        });
      }
      const placeholder = newTables(newCompilation(newSession()));
      const taken = replace(this.tables, placeholder);
      const env: SharedMoveEnv = shared({
        lock: new RwLock<{ tables: Tables | undefined }>({ tables: taken }),
      });
      try {
        let handles: JoinHandle<MoveWorkerOutcome[]>[] = [];
        batches.reverse();
        typings.reverse();
        while (batches.length > 0) {
          const batch = batches.pop()!;
          const workerTyping = typings.pop()!;
          const mineEnv = env.clone();
          handles.push(
            spawn(async (): Promise<MoveWorkerOutcome[]> =>
              runMoveBatch(mineEnv, workerTyping, batch),
            ),
          );
        }
        handles.reverse();
        while (true) {
          const h = handles.pop();
          if (h === null) break;
          // The enclosing finally block restores `this.tables` even on cancellation.
          // fish-ignore-next-line cancel-hazard
          let part = await h;
          part.reverse();
          while (part.length > 0) outcomes.push(part.pop()!);
        }
      } finally {
        let restored: Tables | undefined = undefined;
        env.lock.update((slot) => {
          restored = replace<Tables | undefined>(slot.tables, undefined);
        });
        if (restored !== undefined) this.tables = restored!;
      }
      outcomes.sort((a, b) => (a.index < b.index ? -1 : a.index > b.index ? 1 : 0));
    }
    timingEnd(this.tables, "moves", mark);
    for (const outcome of outcomes) {
      const meta: Ref<DeferredMoveMeta> = jobs[outcome.index]!;
      this.applyDeferredOutcome(outcome, meta);
    }
    this.lentMoveDependents.clear();
  }

  /** @throws {CompileError} */
  private applyDeferredOutcome(
    this: Mut<this>,
    outcome: Ref<MoveWorkerOutcome>,
    meta: Ref<DeferredMoveMeta>,
  ): void {
    if (meta.fromPending && this.errors.length > 0) return;
    if (outcome.error !== undefined) {
      let err = outcome.error!.clone();
      if (this.tables.session.borrows !== undefined && err.borrows.length > 0) {
        for (const b of err.borrows)
          this.tables.session.borrows.push({ ...b });
        err.borrows = [];
      }
      if (err.code === "E0204")
        err.notes = err.notes.concat(
          this.instancing().askedFor(meta.instanceId),
        );
      if (meta.fromPending) err = this.atCall(meta.instanceId, err);
      else if (
        meta.topFuncBody !== undefined &&
        !this.failed.has(meta.topFuncBody)
      )
        this.failed.set(meta.topFuncBody, err.clone());
      this.recover(err);
      return;
    }
    const moved: Ref<MoveResult> = outcome.moved!;
    mergeMoveSessionLogs(this.tables, moved);
    applyMoveFields(this.tables, meta.instanceId, moved);
    if (this.tables.arenas.instanceOf(meta.instanceId).concrete) {
      try {
        this.lowerTables(meta.instanceId);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        const err = meta.fromPending ? this.atCall(meta.instanceId, e) : e;
        this.recover(err);
        return;
      }
    }
    const deps = this.lentMoveDependents.get(meta.instanceId);
    if (deps !== undefined) {
      const copyDeps = [...deps];
      for (const dep of copyDeps) {
        this.deferredMoveIds.delete(dep);
        applyMoveFields(this.tables, dep, moved);
        if (this.tables.arenas.instanceOf(dep).concrete) {
          try {
            this.lowerTables(dep);
          } catch (e) {
            if (!(e instanceof CompileError)) throw e;
            const err = meta.fromPending ? this.atCall(dep, e) : e;
            this.recover(err);
          }
        }
      }
    }
  }

  // What each name a js module exports gives JavaScript, whose calls the checker never sees: the
  // instance taking exactly the types written is made here.
  /** @throws {CompileError} */
  private moduleValues(this: Mut<this>): void {
    let written: ModuleExport[] = [];
    for (const e of this.tables.moduleExports ?? [])
      written.push({ ...e, at: { start: e.at.start, end: e.at.end } });
    let classes: ClassId[] = [];
    for (const e of written) {
      try {
        const found = this.moduleValue(e);
        if (found === undefined) continue;
        if (found.kind === "class")
          classes.push(this.registryState.infoOf.get(found.type)!);
        this.tables.moduleValues.push(found);
      } catch (x) {
        if (!(x instanceof CompileError)) throw x;
        this.leftOut(e.name, x);
      }
    }
    if (classes.length > 0) this.exportedMembers(classes, false);
    if (
      this.library &&
      this.errors.length === 0 &&
      this.tables.moduleExports !== undefined &&
      this.tables.moduleValues.length === 0
    )
      throw catalogued("E0803", "jsgen.exportNothing", [], 0, 0);
  }

  // A name the js target can't export: a library's is refused, as JavaScript would import it, and a
  // program's own `main` runs without it, so that one is only warned of.
  private leftOut(this: Mut<this>, name: string, e: CompileError): void {
    if (this.library || e.code !== "E0803") {
      this.recover(e);
      return;
    }
    this.tables.leftOut.push(leftOutOf(name, e));
  }

  // What an exported name gives, or undefined for a macro or a type with type parameters, neither
  // of which a module holds.
  /** @throws {CompileError} */
  private moduleValue(
    this: Mut<this>,
    e: Ref<ModuleExport>,
  ): ModuleValue | undefined throws CompileError {
    const name = e.name;
    const at: Span = { start: e.at.start, end: e.at.end };
    const refused = (why: string) =>
      catalogued("E0803", `jsgen.${why}`, [name], at.start, at.end);
    const unique = e.unique;
    if (unique === undefined) throw refused("exportValue");
    const alias = this.decls.aliases.get(unique);
    const face = this.decls.interfaces.get(unique);
    if (alias !== undefined || face !== undefined) {
      const params =
        alias !== undefined
          ? alias.typeParams.length
          : face !== undefined
            ? face.typeParams.length
            : 0;
      if (params > 0) return undefined;
      const id = nextId(this.tables.ids);
      const type = this.resolveType({
        id,
        kind: "ref",
        name: unique,
        args: [],
        ...at,
      });
      return { kind: "type", name, type };
    }
    if (e.typeOnly) return undefined;
    const members = this.enums.get(unique);
    if (members !== undefined) {
      if (members.data !== undefined) throw refused("dataVariants");
      let out: [string, Type][] = [];
      for (const [m, t] of members.members) out.push([m, t]);
      return { kind: "enum", name, members: out };
    }
    if (this.templates.has(unique)) throw refused("exportGenericClass");
    const c = this.classes.get(unique);
    if (c !== undefined) {
      if (this.tables.arenas.classNodeOf(c).abstract)
        throw refused("exportAbstract");
      const type = this.tables.arenas.classOf(c).type;
      return { kind: "class", name, type };
    }
    const held = this.byName.get(`const ${unique}`);
    if (held !== undefined)
      return { kind: "const", name, id: this.definition(held) };
    if (this.byName.has(`lazy ${unique}`)) throw refused("exportLazy");
    const f = this.byName.get(unique);
    if (f === undefined) throw refused("exportValue");
    if (this.macroBodies.has(f)) return undefined;
    const id = this.exportedInstance(f, at);
    let signatures: InstanceId[] = [];
    for (const s of [...(this.tables.arenas.bodyOf(f).overloads ?? [])])
      signatures.push(this.exportedInstance(s, at));
    return { kind: "function", name, id, signatures };
  }

  // The instance of a body for the types its parameters name: an object type stands for itself, and
  // a function type for any function of it. An interface or a type parameter stands for many types,
  // so nothing says which instance a JavaScript caller means.
  /** @throws {CompileError} */
  private exportedInstance(
    this: Mut<this>,
    id: BodyId,
    at: Ref<Span>,
  ): InstanceId throws CompileError {
    const f = cloneSignature(this.tables.arenas.bodyOf(id));
    const implicit = [...this.instancing().implicitOf(id)];
    const ofStd = this.inStd(f.start);
    const refused = (why: string, args: string[], own: Ref<Span>) =>
      ofStd
        ? catalogued("E0803", `jsgen.${why}`, args, at.start, at.end)
        : catalogued("E0803", `jsgen.${why}`, args, own.start, own.end);
    if (typeParamsOf(f).some((p) => !isLifetime(p)))
      throw refused("exportGeneric", [], f);
    for (const p of f.params)
      if (p.comptime) throw refused("comptimeParams", [], p);
    let given = f.scope !== undefined ? copyScope(f.scope!) : undefined;
    if (implicit.length === 0) return this.definition(id);
    let bindings = given ?? new Map<string, Type>();
    for (const [i, bound] of implicit) {
      const r = this.tables.typing.rec(bound);
      if (r.kind === "interface" || r.kind === "regex")
        throw refused(
          r.kind === "regex"
            ? "exportRegex"
            : this.tables.typing.promiseElement(bound) !== undefined
              ? "exportPromise"
              : "exportInterface",
          [this.tables.typing.show(bound)],
          f.params[i]!,
        );
      bindings.set(`#${i}`, this.tables.typing.heldArgument(bound));
    }
    const made = this.instancing().instanceOf(f, bindings);
    if (!made.concrete) throw refused("exportGeneric", [], f);
    return made.id;
  }

  // Makes the instances JavaScript calls the public members of the exported `classes` by, those of
  // their bases, which they inherit, and those of the classes extending them, whose overrides a call
  // through one may reach.
  /** @throws {CompileError} */
  private exportedMembers(
    this: Mut<this>,
    classes: Ref<ClassId[]>,
    handed: boolean,
  ): void {
    const types = classes.map((c) => this.tables.arenas.classOf(c).type);
    for (const [type, c] of [...this.registryState.infoOf]) {
      const own = types.some((t) => this.tables.typing.isSubclass(t, type));
      if (!own && !types.some((t) => this.tables.typing.isSubclass(type, t)))
        continue;
      let fields: string[] = [];
      for (const f of this.tables.arenas.classOf(c).staticFields.values())
        if (own && !handed && f.access === "public") fields.push(f.name);
      const shown = this.tables.typing.rec(type).name;
      for (const name of fields) {
        const held = this.byName.get(`const ${shown}.${name}`);
        if (held === undefined) continue;
        const id = this.definition(held);
        this.tables.exportedStatics.push({
          owner: type,
          name,
          of: "const",
          id,
          signature: false,
          overloaded: false,
        });
      }
      const info = this.tables.arenas.classOf(c);
      const named = [
        ...info.methods.values(),
        ...info.getters.values(),
        ...info.setters.values(),
      ];
      // A base's method an override hides is copied only for `super` to call.
      const hidden = [...info.copies.values()].filter(
        (id) => !named.includes(id),
      );
      for (const id of this.registry().bodiesOf(c)) {
        if (hidden.includes(id)) continue;
        const f = cloneSignature(this.tables.arenas.bodyOf(id));
        if (
          (f.access !== undefined && f.access !== "public") ||
          f.abstract === true ||
          f.template === true ||
          /\.(static )?((get|set) )?#/.test(f.name) ||
          (handed && f.self?.constructor !== false)
        )
          continue;
        const at: Span = { start: f.start, end: f.end };
        try {
          const member = /^(?:.*\.)static ((?:get|set) )?(.*)$/.exec(f.name);
          if (member === null) {
            const made = this.exportedInstance(id, at);
            this.tables.exportedMembers.add(made);
          } else if (own) {
            const written = member[2]!;
            const name = written.replace(/ overload \d+$/, "");
            const of: "get" | "set" | "function" =
              member[1] === "get "
                ? "get"
                : member[1] === "set "
                  ? "set"
                  : "function";
            const overloaded = (f.overloads ?? []).length > 0;
            const made = this.exportedInstance(id, at);
            this.tables.exportedStatics.push({
              owner: type,
              name,
              of,
              id: made,
              signature: name !== written,
              overloaded,
            });
          }
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          if (own && !handed) this.leftOut(f.name.replace(/-fsh\d+$/, ""), e);
        }
      }
    }
  }

  // Makes the instances of the public methods of the classes no export names, whose values an
  // export hands to JavaScript: one it can't call has no line in the declarations.
  /** @throws {CompileError} */
  private handedMembers(this: Mut<this>): void {
    let seen = new TypeSet<Type>();
    for (const v of this.tables.moduleValues)
      if (v.kind === "class") seen.add(v.type);
    let read = new Set<InstanceId>();
    while (this.errors.length === 0) {
      let ids: InstanceId[] = [];
      for (const v of this.tables.moduleValues)
        if (v.kind === "function") ids.push(v.id, ...v.signatures);
        else if (v.kind === "const") ids.push(v.id);
      ids.push(...this.tables.exportedMembers);
      for (const s of this.tables.exportedStatics) ids.push(s.id);
      let left: Type[] = [];
      for (const id of ids) {
        if (read.has(id)) continue;
        read.add(id);
        const made = this.tables.arenas.instanceOf(id);
        left.push(made.returns, ...made.bindings.values());
      }
      let classes: ClassId[] = [];
      while (left.length > 0) {
        const t = left.pop()!;
        if (typeof t === "string" || seen.has(t)) continue;
        seen.add(t);
        const r = this.tables.typing.rec(t);
        if (r.kind === "future") left.push(r.gives);
        else if (r.kind === "generator") left.push(r.yields);
        else if (r.kind === "dyn") left.push(r.of);
        else if (r.kind === "function") left.push(r.returns, ...r.params);
        else if (r.kind === "interface")
          for (const m of r.methods) left.push(m.returns, ...m.params);
        else left.push(...this.tables.typing.partsOf(t, true));
        if (r.kind !== "class") continue;
        const c = this.registryState.infoOf.get(t as ClassType);
        if (
          c !== undefined &&
          !this.inStd(this.tables.arenas.classNodeOf(c).start)
        )
          classes.push(c);
      }
      if (classes.length === 0) return;
      this.exportedMembers(classes, true);
      this.drain();
    }
  }

  // Checks what checking bodies asked for: classes to settle and instances made, until none is left.
  /** @throws {CompileError} */
  drain(this: Mut<this>): void {
    const declaredClasses = new Set<ClassId>([...this.declaredClasses]);
    const reachableOnly = this.isReachableOnly();
    let heldSeen = new TypeSet<Type>();
    let heldScanned = new Set<InstanceId>();
    let unsettledQueue: ClassId[] = [];
    let unsettledAt: usize = 0;
    // Once a body has failed, a generic body's or class's instances aren't checked: their
    // definitions were, and an instance's error then is most often one a refused call already
    // reported.
    while (!this.unending) {
      if (this.registryState.unsettled.length > 0) {
        for (const c of this.registryState.unsettled.splice(0))
          unsettledQueue.push(c);
      }
      if (
        unsettledAt >= unsettledQueue.length &&
        this.instancingState.pendingHead >= this.instancingState.pending.length
      ) {
        if (reachableOnly && this.errors.length === 0) {
          let foundHeld = false;
          for (const id of [...this.done]) {
            if (heldScanned.has(id)) continue;
            heldScanned.add(id);
            if (!this.tables.arenas.instanceOf(id).concrete) continue;
            for (const c of this.classesHeld(id, heldSeen)) {
              const cid = (c - CLASS_ASKER) as ClassId;
              if (!this.settledClasses.has(cid)) {
                this.reachClassId(cid);
                foundHeld = true;
              }
            }
          }
          if (foundHeld) continue;
        }
        break;
      }
      if (this.errors.length > 0) {
        this.instancingState.pending = [];
        this.instancingState.pendingHead = 0;
        let kept: ClassId[] = [];
        for (let ui = unsettledAt; ui < unsettledQueue.length; ui++) {
          const c = unsettledQueue[ui]!;
          if (declaredClasses.has(c)) kept.push(c);
        }
        unsettledQueue = kept;
        unsettledAt = 0;
        if (
          unsettledQueue.length === 0 &&
          this.instancingState.pendingHead >=
            this.instancingState.pending.length
        )
          break;
      }
      this.settling = undefined;
      try {
        if (unsettledAt < unsettledQueue.length) {
          const next = unsettledQueue[unsettledAt]!;
          unsettledAt++;
          if (unsettledAt === unsettledQueue.length) {
            unsettledQueue = [];
            unsettledAt = 0;
          }
          this.settling = next;
          this.workerNonDeclaredClass = !declaredClasses.has(next);
          this.settledClasses.add(next);
          // A generic class's definition, like a generic function's, leaves a member needing types
          // only each instance can compute to be checked in each instance of the class; so does an
          // instance of it made with a definition's placeholders.
          const placeholder = !this.instancingState.concreteness.concrete(
            this.tables.typing,
            this.tables.arenas.classOf(next).type,
          );
          const defining =
            placeholder ||
            [...this.genericClassesState.defined.values()].includes(next);
          if (reachableOnly && defining) {
            this.settling = undefined;
            continue;
          }
          if (reachableOnly) {
            try {
              this.registry().claims(next);
            } catch (e) {
              if (!(e instanceof CompileError)) throw e;
              this.claimErrors.push(e.clone());
              this.recover(e);
            }
            const base = this.tables.arenas.classOf(next).base;
            if (base !== undefined) this.reachClassId(base);
          }
          const literal = this.tables.typing
            .rec(this.tables.arenas.classOf(next).type)
            .name.startsWith(OBJECT_CLASS);
          const members = this.registry().settle(next);
          // A generic class's implementations of abstract members are checked per instance: its
          // definition's and each concrete one's. One made with another body's placeholders
          // stands for no code.
          if (
            (reachableOnly ||
              this.tables.arenas.classOf(next).scope.size > 0) &&
            (!placeholder ||
              [...this.genericClassesState.defined.values()].includes(next))
          ) {
            this.definingGeneric = defining;
            this.tables.typing.openWithin = this.definingGeneric;
            try {
              this.implementsSignatures(next);
            } finally {
              this.definingGeneric = false;
              this.tables.typing.openWithin = this.definingGeneric;
            }
          }
          for (const f of members) {
            if (reachableOnly) {
              if (!this.neededOnSettle(next, f)) continue;
            } else if (!defining && this.calledOnly(next, f)) continue;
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
              this.jsonDefaultMade(next, f, definition);
              if (this.placeholderMember(definition)) {
                this.definingGeneric = false;
                this.tables.typing.openWithin = this.definingGeneric;
                continue;
              }
              this.checkBody(definition);
              this.checkJsonDefault(next, f, definition);
              this.definingGeneric = false;
              this.tables.typing.openWithin = this.definingGeneric;
              if (this.perInstanceSeen) this.perInstanceOnly(f, reported);
            } catch (e) {
              this.definingGeneric = false;
              this.tables.typing.openWithin = this.definingGeneric;
              if (!(e instanceof CompileError)) throw e;
              if (
                perInstance(e) &&
                (defining || this.instancing().generic(f))
              ) {
                this.perInstanceOnly(f, reported);
                continue;
              }
              // Such a member of an instance made with placeholders stands for no code.
              if (
                placeholder &&
                ![...this.genericClassesState.defined.values()].includes(
                  next,
                ) &&
                perInstanceBody(this.tables, this.instancingState, f)
              ) {
                this.errors.splice(reported as i64);
                continue;
              }
              this.recover(e);
            }
          }
          this.settling = undefined;
          this.workerNonDeclaredClass = false;
        } else {
          const pending =
            this.instancingState.pending[this.instancingState.pendingHead]!;
          this.instancingState.pendingHead++;
          if (
            this.instancingState.pendingHead >=
            this.instancingState.pending.length
          ) {
            this.instancingState.pending = [];
            this.instancingState.pendingHead = 0;
          }
          if (!this.onlyAsked(pending)) {
            this.checkingPending = true;
            try {
              this.checkBody(pending);
            } catch (e) {
              if (!(e instanceof CompileError)) throw e;
              const moved = this.atCall(pending, e);
              this.recover(moved);
            } finally {
              this.checkingPending = false;
            }
          }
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
    return !this.tables.arenas
      .bodyOf(instance.body)
      .params.some((p) => p.comptime === true);
  }

  // Whether an instance is a member of a generic class's instance made with placeholder
  // arguments, which is checked only when a caller asks, as `onlyAsked` has the queue do for
  // functions: nothing compiles it, and its body is its class definition's member, which is
  // checked, seen through the same bounds.
  private placeholderMember(this: Mut<this>, id: InstanceId): boolean {
    const instance = this.tables.arenas.instanceOf(id);
    if (instance.concrete) return false;
    const f = bodyOf(this.tables.arenas, instance);
    if (f.owner === undefined || f.params.some((p) => p.comptime === true))
      return false;
    const c = this.registryState.infoOf.get(f.owner!);
    return c !== undefined && !this.declaredClasses.has(c);
  }

  // Whether a member of a concrete instance of one of std's generic classes is checked, and
  // instanced, only where something calls it, as Map's methods are: its class's definition checks
  // it with placeholders, and an uncalled one may need what its type arguments lack, as `get`'s
  // `clone()` does of a value. `new` runs the constructor, a drop the disposer and printing
  // `__inspect`, with no call written, so these are made with the class, as is a generic method,
  // whose calls instance its checked definition.
  /** @throws {CompileError} */
  private calledOnly(
    this: Mut<this>,
    c: ClassId,
    f: BodyId,
  ): boolean throws CompileError {
    if (this.instancing().generic(f)) return false;
    const info = this.tables.arenas.classOf(c);
    if (this.tables.typing.rec(info.type).generic === undefined) return false;
    if (!this.inStd(this.tables.arenas.classNodeOf(c).start)) return false;
    return (
      f !== info.constructor &&
      info.methods.get(DISPOSE) !== f &&
      info.methods.get(ASYNC_DISPOSE) !== f &&
      info.methods.get("__inspect") !== f
    );
  }

  // Members of a reached concrete class that must be checked when the class is settled in
  // reachable-only mode even with no direct call site: lifecycle hooks, `@json.default` helpers,
  // overrides of base members, and explicit `implements` members on user classes.
  /** @throws {CompileError} */
  private neededOnSettle(
    this: Mut<this>,
    c: ClassId,
    f: BodyId,
  ): boolean throws CompileError {
    if (this.instancing().generic(f)) return false;
    const info = this.tables.arenas.classOf(c);
    if (
      f === info.constructor ||
      info.methods.get(DISPOSE) === f ||
      info.methods.get(ASYNC_DISPOSE) === f ||
      info.methods.get("__inspect") === f ||
      info.methods.get("equals") === f
    )
      return true;
    const json = this.tables.typing.rec(info.type).json;
    if (json !== undefined) {
      for (const a of json) {
        if (a.computed !== undefined && info.statics.get(a.computed!) === f)
          return true;
      }
    }
    if (info.base !== undefined) {
      const base = this.tables.arenas.classOf(info.base!);
      const memberTables: ("methods" | "getters" | "setters")[] = [
        "methods",
        "getters",
        "setters",
      ];
      for (const table of memberTables) {
        for (const [name, memberId] of membersOf(info, table)) {
          if (memberId !== f) continue;
          if (inheritedId(this.tables.arenas, base, table, name) !== undefined)
            return true;
        }
      }
    }
    const node = this.tables.arenas.classNodeOf(c);
    if (node.implements.length > 0 && !this.inStd(node.start)) {
      for (const table of ["methods", "getters", "setters"]) {
        for (const [, memberId] of membersOf(info, table)) {
          if (memberId === f) return true;
        }
      }
    }
    return false;
  }

  private inStd(at: usize): boolean {
    return at >= STD_BASE || stdModuleAt(this.tables.files, at) !== undefined;
  }

  // An error inside such a member, checked because the program called it, is reported at the
  // program's first call of it, as Map's methods report theirs: std's line means nothing to it.
  /** @throws {CompileError} */
  private atCall(
    this: Mut<this>,
    id: InstanceId,
    e: CompileError,
  ): CompileError throws CompileError {
    if (e.errors.length > 0) {
      let mapped: CompileError[] = [];
      for (const x of e.errors) mapped.push(this.atCall(id, x.clone()));
      return compileErrors(mapped);
    }
    if (!this.inStd(e.start)) return e;
    const body = this.tables.arenas.instanceOf(id).body;
    const owner = this.tables.arenas.bodyOf(body).owner;
    if (owner === undefined) return e;
    const c = this.registryState.infoOf.get(owner!);
    if (c === undefined || !this.calledOnly(c, body)) return e;
    let at: Span | undefined = undefined;
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const calls = this.tables.arenas.instanceOf(i as InstanceId).calls.clone();
      for (const site of calls.ids()) {
        if (calls.getById(site) !== id) continue;
        const span = calls.spanById(site);
        if (span === undefined || this.inStd(span.start)) continue;
        if (at === undefined || span.start < at.start) at = span;
      }
    }
    if (at === undefined) return e;
    let out = e.clone();
    out.start = at.start;
    out.end = at.end;
    out.fixes = [];
    return out;
  }

  // Records a class's own disposer, once it is an instance to compile, for the class's drop to
  // call. An abstract one and a template are checked and never compiled.
  private disposerMade(
    this: Mut<this>,
    c: ClassId,
    f: BodyId,
    made: InstanceId,
  ): void {
    const info = this.tables.arenas.classOf(c);
    if (info.methods.get(DISPOSE) !== f) return;
    const body = this.tables.arenas.bodyOf(f);
    if (
      body.abstract === true ||
      body.template === true ||
      !this.tables.arenas.instanceOf(made).concrete
    )
      return;
    const type = info.type;
    this.tables.disposers.set(type, made);
  }

  // Records a class's computed `@json.default` static method once it is an instance to compile.
  private jsonDefaultMade(
    this: Mut<this>,
    c: ClassId,
    f: BodyId,
    made: InstanceId,
  ): void {
    const info = this.tables.arenas.classOf(c);
    const json = this.tables.typing.rec(info.type).json;
    if (json === undefined) return;
    const body = this.tables.arenas.bodyOf(f);
    if (
      body.abstract === true ||
      body.template === true ||
      !this.tables.arenas.instanceOf(made).concrete
    )
      return;
    for (const a of json) {
      if (a.computed === undefined) continue;
      if (info.statics.get(a.computed!) !== f) continue;
      let map =
        this.tables.jsonDefaults.get(info.type) ??
        new Map<string, InstanceId>();
      map.set(a.field, made);
      this.tables.jsonDefaults.set(info.type, map);
      return;
    }
  }

  // Verifies a computed `@json.default` static method doesn't throw and its inferred return type
  // fits the field when the field had no explicit type annotation.
  /** @throws {CompileError} */
  private checkJsonDefault(
    this: Mut<this>,
    c: ClassId,
    f: BodyId,
    made: InstanceId,
  ): void {
    const info = this.tables.arenas.classOf(c);
    const json = this.tables.typing.rec(info.type).json;
    if (json === undefined) return;
    const body = this.tables.arenas.bodyOf(f);
    for (const a of json) {
      if (a.computed === undefined) continue;
      if (info.statics.get(a.computed!) !== f) continue;
      const inst = this.tables.arenas.instanceOf(made);
      if (inst.throws !== undefined)
        throw new CompileError(
          "E1104",
          `'@json.default' expression on '${a.field}' cannot throw`,
          body.start,
          body.end,
        );
      if (body.returnType === undefined) {
        const fields = this.tables.typing.rec(info.type).fields;
        const field = fields.find((x) => x.name === a.field);
        if (
          field !== undefined &&
          !this.tables.typing.fits(inst.returns, field.type)
        )
          throw new CompileError(
            "E0101",
            `'@json.default' expression gives '${this.tables.typing.show(inst.returns)}', which doesn't fit the field '${a.field}: ${this.tables.typing.show(field.type)}'`,
            body.start,
            body.end,
          );
      }
      return;
    }
  }

  // Whether a type is, or is made from, a closure whose body a later pass over the body it is
  // written in checked anew, as its own closure, or one written in a function made for such a
  // closure, or the future of either. Nothing compiled holds such a value.
  private discarded(t: Type, gone: Mut<Gone>): boolean {
    if (typeof t === "string") return false;
    const had = gone.known.get(t);
    if (had !== undefined) return had;
    gone.known.set(t, false);
    const r = this.tables.typing.recRef(t);
    let parts: Type[] = [];
    if (r.kind === "closure") {
      const run = this.closureBodies.get(t as ClosureType);
      if (run !== undefined && this.leftOver(run, gone)) {
        gone.known.set(t, true);
        return true;
      }
    } else if (r.kind === "class") {
      if (r.generic !== undefined) parts = [...r.generic.args];
    } else if (r.kind === "variant" || r.kind === "recursive")
      parts = [...r.args];
    else if (r.kind === "ref") parts = [r.to];
    else if (r.kind === "param") {
      if (r.concrete !== undefined) parts = [r.concrete];
    } else if (r.kind === "union") parts = [...r.members];
    else if (r.kind === "array" || r.kind === "fixed") parts = [r.element];
    else if (r.kind === "map") parts = [r.key, r.value];
    else if (r.kind === "interior" || r.kind === "shared") parts = [r.of];
    else if (r.kind === "handle") parts = [r.gives];
    else if (r.kind === "object") parts = r.fields.map((f) => f.type);
    else if (r.kind === "generator" || r.kind === "future")
      parts = r.params.map((f) => f.type);
    const polls = gone.polls.get(t);
    const found =
      parts.some((p) => this.discarded(p, gone)) ||
      (polls !== undefined && this.leftOver(polls, gone));
    gone.known.set(t, found);
    return found;
  }

  // Whether an instance was made for such a closure: by its own type arguments, its class's, or
  // those of the instance it is written in.
  private leftOver(id: InstanceId, gone: Mut<Gone>): boolean {
    const i = this.tables.arenas.instanceOf(id);
    if (i.retired === true) return true;
    const b = bodyOf(this.tables.arenas, i);
    if ([...i.bindings.values()].some((t) => this.discarded(t, gone)))
      return true;
    if (b.self !== undefined && this.discarded(b.self.type, gone)) return true;
    return b.closure !== undefined && this.leftOver(b.closure.parent, gone);
  }

  private goneTypes(): Gone {
    let gone: Gone = {
      known: new TypeMap<Type, boolean>(),
      polls: new TypeMap<Type, InstanceId>(),
    };
    for (let k: usize = 1; k <= this.tables.arenas.instanceCount(); k++) {
      const future = this.tables.arenas.instanceOf(k as InstanceId).future;
      if (future !== undefined) gone.polls.set(future, k as InstanceId);
    }
    return gone;
  }

  // Reads every body's results once every body is checked, giving the instances to compile and
  // the warnings.
  /** @throws {CompileError} */
  finish(this: Mut<this>): {
    instances: InstanceId[];
    warnings: CompileError[];
    effects: EffectTable;
  } {
    this.stopOnErrors();
    // What the declarations put in `unknown`s, apart from what is noted from here on, which the
    // next check of a kept program notes again.
    const declared = this.tables.typing.notesHeld([]);
    for (const e of linkErrors(this.tables)) this.recover(e.clone());
    this.stopOnErrors();
    const mainId = this.main;
    if (mainId !== undefined) {
      const main = cloneSignature(this.tables.arenas.bodyOf(mainId));
      if (main.params.length > 0)
        throw catalogued("E0405", "check.mainParams", [], main.start, main.end);
      const mainInstance = this.instanceOf(mainId);
      const started = this.tables.arenas.instanceOf(mainInstance).returns;
      const future = this.recOf(started);
      const gives =
        future !== undefined && future.kind === "future"
          ? future.gives
          : started;
      if (gives !== "void" && gives !== "i32")
        throw catalogued(
          "E0405",
          "check.mainReturns",
          [],
          main.start,
          main.end,
        );
    }
    let initInstances = new Map<string, InstanceId>();
    let initFallback: InstanceId[] = [];
    for (const id of [...this.funcs]) {
      const b = this.tables.arenas.bodyOf(id);
      if (b.kernel !== true) continue;
      const f = cloneSignature(b);
      if (id === mainId || f.name === "main")
        throw catalogued("E1128", "gpu.main", [], f.start, f.end);
      if (f.typeParams !== undefined && f.typeParams!.length > 0)
        throw catalogued("E1128", "gpu.generic", [f.name], f.start, f.end);
      if (f.async === true)
        throw catalogued("E1128", "gpu.async", [f.name, "async"], f.start, f.end);
      if (f.generator === true)
        throw catalogued(
          "E1128",
          "gpu.async",
          [f.name, "generator"],
          f.start,
          f.end,
        );
      if (f.throws !== undefined)
        throw catalogued(
          "E1128",
          "gpu.exception",
          [f.name, "throws"],
          f.start,
          f.end,
        );
      this.instanceOf(id);
    }
    for (const id of [...this.funcs]) {
      const b = this.tables.arenas.bodyOf(id);
      if (b.init !== true) continue;
      const f = cloneSignature(b);
      if (id === mainId || f.name === "main")
        throw catalogued("E1104", "check.initMain", [], f.start, f.end);
      if (f.typeParams !== undefined && f.typeParams!.length > 0)
        throw catalogued("E1104", "check.initGeneric", [], f.start, f.end);
      if (f.params.length > 0)
        throw catalogued("E1104", "check.initParams", [], f.start, f.end);
      if (f.async === true)
        throw catalogued("E1104", "check.initAsync", [], f.start, f.end);
      if (f.generator === true)
        throw catalogued("E1104", "check.initGenerator", [], f.start, f.end);
      if (f.throws !== undefined)
        throw catalogued("E1104", "check.initThrows", [], f.start, f.end);
      const inst = this.instanceOf(id);
      const record = this.tables.arenas.instanceOf(inst);
      if (record.throws !== undefined)
        throw catalogued("E1104", "check.initThrows", [], f.start, f.end);
      if (record.returns !== "void")
        throw catalogued("E1104", "check.initReturns", [], f.start, f.end);
      initInstances.set(f.name, inst);
      initFallback.push(inst);
    }
    this.tables.inits = [];
    if (this.tables.initOrder !== undefined) {
      let seenInits = new Set<InstanceId>();
      for (const name of this.tables.initOrder!) {
        const inst = initInstances.get(name);
        if (inst !== undefined && !seenInits.has(inst)) {
          seenInits.add(inst);
          this.tables.inits.push(inst);
        }
      }
      for (const inst of initFallback) {
        if (!seenInits.has(inst)) {
          seenInits.add(inst);
          this.tables.inits.push(inst);
        }
      }
    } else {
      this.tables.inits = initFallback;
    }
    const tlsEntries = [...this.tables.threadLocals.keys()];
    for (const tlsName of tlsEntries) {
      const info = this.tables.threadLocals.get(tlsName)!;
      const bodyId = info.body;
      const start = info.start;
      const end = info.end;
      const body = this.tables.arenas.bodyOf(bodyId);
      const hasWrittenType = body.returnType !== undefined;
      if (body.async === true)
        throw catalogued(
          "E0404",
          "check.threadLocalConst",
          [tlsName],
          start,
          end,
        );
      const inst = this.instanceOf(bodyId);
      const record = this.tables.arenas.instanceOf(inst);
      if (record.throws !== undefined || record.raisedAt !== undefined)
        throw catalogued(
          "E0404",
          "check.threadLocalConst",
          [tlsName],
          start,
          end,
        );
      const type = hasWrittenType
        ? record.returns
        : this.tables.typing.widenLet(record.returns);
      let entry = this.tables.threadLocals.get(tlsName)!;
      entry.instance = inst;
      entry.type = type;
      this.tables.threadLocals.set(tlsName, entry);
      let val: Value;
      try {
        val = this.evalComptimeBody(inst);
      } catch (_e) {
        throw catalogued(
          "E0404",
          "check.threadLocalConst",
          [tlsName],
          start,
          end,
        );
      }
      if (!isConstantTlsValue(this.tables.typing, val, type))
        throw catalogued(
          "E0404",
          "check.threadLocalConst",
          [tlsName],
          start,
          end,
        );
    }
    if (
      this.library &&
      this.tables.moduleExports === undefined &&
      this.tables.session.build?.triple !== "js"
    ) {
      let exported: BodyId[] = [];
      for (const id of this.funcs)
        if (this.tables.arenas.bodyOf(id).exported === true) exported.push(id);
      for (const f of exported) {
        const definition = this.definition(f);
        this.exportable(definition);
      }
    }
    if (
      this.library &&
      this.tables.moduleExports === undefined &&
      !this.funcs.some((id) => this.tables.arenas.bodyOf(id).exported === true)
    )
      throw catalogued("E1003", "check.libraryNoExports", [], 0, 0);
    // An abstract member and a template are checked but never compiled; each concrete class's copy is.
    // By node id, as a body's copies share one.
    let compiled = new Set<usize>();
    for (const id of this.funcs)
      if (!this.macroBodies.has(id) || this.macros)
        compiled.add(this.tables.arenas.bodyOf(id).id);
    for (const c of [...this.registryState.infoOf.values()]) {
      for (const b of this.registry().bodiesOf(c)) {
        const f = this.tables.arenas.bodyOf(b);
        if (f.abstract !== true && f.template !== true) compiled.add(f.id);
      }
    }
    // So is an instance made for an abstract class, which only a template's check makes.
    // Nor is one made for a closure of a pass over a body that was checked again.
    let gone = this.goneTypes();
    let compiledIds: InstanceId[] = [];
    for (const id of this.instancing().all()) {
      const i = this.tables.arenas.instanceOf(id);
      const b = bodyOf(this.tables.arenas, i);
      // An instance's own copy of a function checked per instance is compiled as its original is.
      const as =
        b.copyOf !== undefined &&
        perInstanceBody(this.tables, this.instancingState, b.copyOf)
          ? this.tables.arenas.bodyOf(b.copyOf).id
          : b.id;
      if (
        i.concrete &&
        compiled.has(as) &&
        b.js === undefined &&
        !checkedOnly(this.tables, i) &&
        !this.instancingState.abandoned.has(id) &&
        !this.leftOver(id, gone)
      )
        compiledIds.push(id);
    }
    for (const c of this.closures) {
      const i = this.tables.arenas.instanceOf(c);
      if (i.concrete && !checkedOnly(this.tables, i) && !this.leftOver(c, gone))
        compiledIds.push(c);
    }
    // A resumed check keeps the instances an edit stopped asking for; a fresh one never made them.
    let live: Set<InstanceId> | undefined = undefined;
    if (this.resumedCheck) {
      const reached = this.instancesReached();
      compiledIds = compiledIds.filter((id) => reached.has(id));
      live = reached;
    }
    let holds = this.gathered(gone, live);
    const tables: Ref<Tables> = this.tables;
    unreached(
      this.tables.typing,
      this.tables.equalities,
      this.tables.arenas,
      compiledIds,
      (i) =>
        bodyOf(tables.arenas, i).abstract === true || checkedOnly(tables, i),
    );
    // A package's const whose value has no JS form yet stops the program where it is read.
    const used = earliestOf(this.tables.jsUses);
    if (used !== undefined)
      throw catalogued("E1005", "check.jsConstRead", [], used.start, used.end);
    // A package's function called with a value, or giving one, that has no JS form.
    let unconverted: { start: usize; end: usize } | undefined = undefined;
    for (const id of compiledIds) {
      const i = this.tables.arenas.instanceOf(id);
      // The program's table of package calls keeps their nodes, which the arguments are read from.
      for (const [x] of this.tables.jsCalls.entries()) {
        if (x.kind !== "call" || !i.calls.has(x)) continue;
        const target = i.calls.get(x);
        const gives =
          target !== undefined
            ? this.tables.arenas.instanceOf(target).returns
            : "void";
        let refused = false;
        for (const a of x.args)
          if (
            !refused &&
            !this.tables.typing.jsConverts(
              crossingType(this.tables.typing, i, a),
            )
          )
            refused = true;
        if (
          !refused &&
          gives !== "void" &&
          !this.tables.typing.jsConverts(gives)
        )
          refused = true;
        if (
          refused &&
          (unconverted === undefined || x.start < unconverted.start)
        )
          unconverted = { start: x.start, end: x.end };
      }
    }
    if (unconverted !== undefined)
      throw catalogued(
        "E1005",
        "check.jsCallValue",
        [],
        unconverted.start,
        unconverted.end,
      );
    // A value given to JS becomes a JS value as the call or write converts it.
    let given: { start: usize; end: usize; from: Type; to: Type }[] = [];
    let jsGiven = new Set<usize>();
    for (const g of this.tables.jsGiven.ids()) jsGiven.add(g);
    for (const id of compiledIds) {
      const i = this.tables.arenas.instanceOf(id);
      for (const k of i.coercions.ids()) {
        if (jsGiven.has(k)) continue;
        const at = i.coercions.spanById(k)!;
        given.push({
          start: at.start,
          end: at.end,
          from: i.types.getById(k) ?? "void",
          to: i.coercions.getById(k)!,
        });
      }
    }
    let crossing: { start: usize; end: usize } | undefined = undefined;
    for (const g of given)
      if (
        this.intoJs(g.from, g.to) &&
        (crossing === undefined || g.start < crossing.start)
      )
        crossing = { start: g.start, end: g.end };
    if (crossing !== undefined)
      throw catalogued(
        "E1005",
        "check.jsCrossing",
        [],
        crossing.start,
        crossing.end,
      );
    // A package's declarations have no body to compile.
    // An interface's method may be any class's, as interfaces are met by shape.
    let signed = new Set<string>();
    for (const x of this.decls.interfaces.values())
      for (const m of x.members)
        if (m.kind === "method" && typeof m.name === "string")
          signed.add(m.name);
    let required = new Set<BodyId>();
    // What a method an override replaces throws is the override's to match too.
    let overridden = new Set<BodyId>();
    for (const id of compiledIds) {
      const b = cloneSignature(
        bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
      );
      if (this.requiredBody(b, signed)) required.add(b.bodyId);
      const baseId =
        b.owner !== undefined
          ? this.registry().classOf(b.owner!).base
          : undefined;
      const base =
        baseId !== undefined ? this.tables.arenas.classOf(baseId) : undefined;
      const over =
        base !== undefined
          ? inheritedId(
              this.tables.arenas,
              base,
              "methods",
              b.name.slice(b.name.lastIndexOf(".") + 1),
            )
          : undefined;
      if (over !== undefined) overridden.add(over);
    }
    this.settleGenerators(compiledIds);
    holds.push(...declared);
    holds.push(...this.tables.typing.notesHeld(declared));
    this.tables.typing.closeUnknown(holds);
    this.unknownJson(compiledIds);
    this.checkUnknownRecordPredicates();
    this.dynWrites();
    this.dynTested();
    this.tables.typing.layOutForCodegen();
    checkNoPanic(this.tables, compiledIds);
    checkConstantTime(this.tables, compiledIds);
    checkSignalSafe(this.tables, compiledIds);
    checkGpuKernels(this.tables, compiledIds);
    const effects = inferEffects(this.tables, compiledIds);
    checkNoAlloc(this.tables, compiledIds, effects);
    verifyContracts(this.tables, compiledIds);
    refuseHandedOn(this.tables, compiledIds);
    refuseHeldCopies(this.tables, compiledIds);
    refuseCrossings(this.tables, this.closureBodies, compiledIds);
    checkMemos(this.tables, compiledIds);
    taint(this.tables, compiledIds);
    refuseUnstable(this.tables, compiledIds);
    // The classes `@mustUse` marks, a dropped value of which warns.
    let mustUse = new TypeMap<Type, string>();
    for (let k: usize = 1; k <= this.tables.arenas.classCount(); k++) {
      const info = this.tables.arenas.classOf(k as ClassId);
      const note = markNote(
        this.tables.arenas.classNodeOf(k as ClassId).marks,
        "mustUse",
      );
      if (note !== undefined) mustUse.set(info.type, note);
    }
    let found = warnings(
      this.tables,
      compiledIds,
      (b) => required.has(b.bodyId),
      (b) =>
        required.has(b.bodyId) ||
        overridden.has(b.bodyId) ||
        (b.copyOf !== undefined && overridden.has(b.copyOf!)),
      (t) => mustUse.get(t),
      this.broken,
      this.continued,
      this.exhaustive,
      effects,
    );
    if (this.tables.editionWarnings !== undefined)
      for (const w of this.tables.editionWarnings!) found.push(w.clone());
    const files: Ref<SourceFile[]> = this.tables.files;
    for (let i: usize = 0; i < found.length; i++)
      found[i] = writtenError(files, found[i]!.clone());
    const regions = this.optIns();
    // A style warning is the program's to turn on.
    found = found.filter(
      (w) => w.code !== "W0014" || optedIn(regions, "W0014", w.start),
    );
    if (this.tables.importWarnings !== undefined)
      for (const w of this.tables.importWarnings!) found.push(w.clone());
    let shadows = this.shadowWarnings(regions);
    while (shadows.length > 0) found.push(shadows.pop()!);
    found = this.unsuppressed(found);
    tookNotes(this.tables, found);
    return { instances: compiledIds, warnings: found, effects };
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
        const called = this.tables.arenas.instanceOf(id).calls.clone();
        for (const site of called.ids())
          calls.push([site, called.getById(site)!]);
        for (const [site, target] of calls) {
          const had = this.tables.arenas.instanceOf(id).types.getById(site);
          const callee = this.tables.arenas.instanceOf(target);
          const gives: Type =
            callee.generator !== undefined ? callee.generator : callee.returns;
          const bound: Type[] =
            !callee.concrete && concrete ? [...callee.bindings.values()] : [];
          // A callee no class owns, as the helper a spread collects through, may be bound to the
          // generator of an instance never compiled; it takes the compiled counterpart's.
          if (bound.length > 0) {
            for (const t of bound) {
              const maker = makers.get(t);
              if (maker === undefined || swap.has(t)) continue;
              const counterpart = this.counterpart(maker);
              const theirs = this.tables.arenas.instanceOf(counterpart);
              const replacing =
                theirs.generator !== undefined
                  ? theirs.generator
                  : theirs.future;
              if (
                counterpart !== maker &&
                theirs.concrete &&
                replacing !== undefined &&
                replacing !== t
              )
                swap.set(t, replacing);
            }
          }
          if (had === undefined || had === gives || swap.has(had)) continue;
          const kinds = [this.kindOf(had), this.kindOf(gives)];
          if (
            (kinds[0] === "generator" && kinds[1] === "generator") ||
            (kinds[0] === "future" && kinds[1] === "future")
          )
            swap.set(had, gives);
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
  private remakeCallees(
    this: Mut<this>,
    id: InstanceId,
    swap: Ref<TypeMap<Type, Type>>,
    ids: Mut<InstanceId[]>,
  ): void {
    for (const at of this.tables.arenas.instanceOf(id).calls.ids()) {
      const target = this.tables.arenas.instanceOf(id).calls.getById(at)!;
      const callee = this.tables.arenas.instanceOf(target);
      if (callee.concrete) continue;
      let stale = false;
      for (const t of callee.bindings.values()) if (swap.has(t)) stale = true;
      if (!stale) continue;
      let bindings = new Map<string, Type>();
      for (const [name, t] of callee.bindings)
        bindings.set(name, swap.has(t) ? swap.get(t)! : t);
      let definition: BodyId | undefined = undefined;
      for (const [body, made] of this.instancingState.instances)
        for (const i of made.values()) if (i === target) definition = body;
      if (definition === undefined) continue;
      const f = cloneSignature(this.tables.arenas.bodyOf(definition));
      const remade = this.instancing().instanceOf(f, bindings).id;
      if (!this.tables.arenas.instanceOf(remade).concrete) continue;
      this.checkBody(remade);
      if (!ids.includes(remade)) ids.push(remade);
      let instance = this.tables.arenas.instanceMut(id);
      instance.calls.setValueById(at, remade);
    }
  }

  /** @throws {CompileError} */
  private swapTypes(
    this: Mut<this>,
    id: InstanceId,
    swap: Ref<TypeMap<Type, Type>>,
  ): void {
    let types: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).types.ids())
      types.push([k, this.tables.arenas.instanceOf(id).types.getById(k)!]);
    for (let i: usize = 0; i < types.length; i++)
      types[i]![1] = this.replaced(types[i]![1], swap);
    let coercions: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).coercions.ids())
      coercions.push([
        k,
        this.tables.arenas.instanceOf(id).coercions.getById(k)!,
      ]);
    for (let i: usize = 0; i < coercions.length; i++)
      coercions[i]![1] = this.replaced(coercions[i]![1], swap);
    let locals: LocalId[] = [];
    for (const l of this.tables.arenas.instanceOf(id).locals.values())
      locals.push(l);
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
    const framed: GeneratorType | FutureType | undefined =
      own.generator !== undefined ? own.generator : own.future;
    if (framed !== undefined) {
      let frame = this.tables.typing.rec(framed).frame.slice();
      for (let i: usize = 0; i < frame.length; i++)
        frame[i] = { ...frame[i]!, type: this.replaced(frame[i]!.type, swap) };
      this.tables.typing.setFrame(framed, frame);
    }
    let instance = this.tables.arenas.instanceMut(id);
    for (const [k, t] of types) instance.types.setValueById(k, t);
    for (const [k, t] of coercions) instance.coercions.setValueById(k, t);
    instance.returns = returns;
  }

  // A field written through a Dyn must take everything its interface's does in each value the
  // program stores in that Dyn, which is known only now.
  /** @throws {CompileError} */
  private dynWrites(this: Mut<this>) {
    let at: DynSet | undefined = undefined;
    let held: DynNarrower | undefined = undefined;
    const narrower = this.tables.dynNarrower.map((n) => ({ ...n }));
    const sets = this.tables.dynSets.map((s) => ({ ...s }));
    for (const n of narrower)
      for (const s of sets)
        if (
          s.name === n.name &&
          (at === undefined || s.start < at.start) &&
          this.mayTakeLess(s, n)
        ) {
          at = { ...s };
          held = { ...n };
        }
    if (at === undefined || held === undefined) return;
    const inferred = this.inferredField(held.from, at.name);
    const show = (t: Type) => this.tables.typing.show(t);
    const [dyn, from] = [`Dyn<${show(held.of)}>`, show(held.from)];
    const [keeps, takes] = [show(held.keeps), show(held.takes)];
    const way =
      inferred !== undefined
        ? message("check.dynFieldDeclare", [`${at.name}: ${takes}${inferred}`])
        : message("check.dynFieldSame", [at.name]);
    let e = catalogued(
      "E0101",
      "check.dynFieldNarrower",
      [at.name, `Dyn<${show(at.of)}>`, from, keeps, takes, way],
      at.start,
      at.end,
    );
    e.notes.push(noted("check.dynHeldHere", [from, dyn], held.start, held.end));
    throw e;
  }

  // A Dyn keeps no record of its value's class, so a test of a class can't be made of one the program
  // stores such a value in, which is known only now. Of any other Dyn the answer is no.
  /** @throws {CompileError} */
  private dynTested(this: Mut<this>) {
    if (this.tables.dynTests.length === 0) return;
    const byKey = this.tables.typing.typesByKey();
    let stored: { held: Type; dyn: Type; at: Span | undefined }[] = [];
    for (const [key, table] of this.tables.dynMembers) {
      const [held, dyn] = key.split(" ");
      const [h, d] = [byKey.get(held!), byKey.get(dyn!)];
      if (h !== undefined && d !== undefined)
        stored.push({
          held: h,
          dyn: this.tables.typing.lower(d),
          at: table.at !== undefined ? { ...table.at! } : undefined,
        });
    }
    stored.sort(
      (a, b) => ((a.at?.start ?? 0) as i64) - ((b.at?.start ?? 0) as i64),
    );
    const tests = this.tables.dynTests.toSorted(
      (a, b) => (a.start as i64) - (b.start as i64),
    );
    for (const t of tests) {
      const dyn = this.tables.typing.lower(t.dyn);
      const kind = t.kind.clone();
      const found = stored.find(
        (s) =>
          s.dyn === dyn &&
          (typeof kind === "string"
            ? ofKind(this.tables.typing, s.held, kind)
            : typeof kind === "object"
              ? this.dynHoldsFields(s.held, kind.fields)
              : this.tables.typing.isNamed(s.held, kind)),
      );
      if (found === undefined) continue;
      const shown = this.tables.typing.show(t.dyn);
      let e = catalogued("E0109", t.message, [shown], t.start, t.end);
      const at = found!.at;
      if (at !== undefined)
        e.notes.push(
          noted(
            "check.dynHeldHere",
            [this.tables.typing.show(found!.held), shown],
            at!.start,
            at!.end,
          ),
        );
      throw e;
    }
  }

  private dynHoldsFields(held: Type, wanted: Ref<DynField[]>): boolean {
    const r =
      typeof held === "string" ? undefined : this.tables.typing.rec(held);
    const boxed =
      r?.kind === "recursive" && typeof r.of !== "string"
        ? this.tables.typing.rec(r.of)
        : undefined;
    if (!(
      r?.kind === "object" ||
      r?.kind === "class" ||
      boxed?.kind === "object" ||
      boxed?.kind === "class"
    ))
      return false;
    const fields = objectFields(this.tables.typing, held as Shape);
    for (const w of wanted) {
      const field = fields.find((f) => f.name === w.name);
      if (field === undefined) return false;
      if (w.literal !== undefined && typeof field.type !== "string") {
        const fr = this.tables.typing.rec(field.type);
        if (fr.kind === "literal" && w.literal !== fr.value) return false;
      }
    }
    return true;
  }

  // Whether a field written through one Dyn may be the field noted of another. One interface over
  // types laid out alike has many names, and a Dyn of one may pass for a Dyn of the next, so they are
  // compared as they are laid out, and by whether the field noted takes all that is written.
  private mayTakeLess(
    this: Mut<this>,
    s: Ref<DynSet>,
    n: Ref<DynNarrower>,
  ): boolean {
    const a = this.tables.typing.dynType(s.of);
    const b = this.tables.typing.dynType(n.of);
    if (this.tables.typing.lower(a) !== this.tables.typing.lower(b))
      return false;
    const takes = this.tables.typing.lowerKeepingBrands(s.takes, true);
    return !this.tables.typing.fits(takes, n.keeps);
  }

  // The value an unannotated field of a class starts as, written ` = 1`, or nothing for a field
  // whose type is written.
  /** @throws {CompileError} */
  private inferredField(
    this: Mut<this>,
    type: Type,
    name: string,
  ): string | undefined {
    if (this.tables.typing.kindOf(type) !== "class") return undefined;
    let id: ClassId | undefined = this.registry().classIdOf(type as ClassType);
    while (id !== undefined) {
      const c: Ref<ClassInfo> = this.tables.arenas.classOf(id);
      const field = c.fields.find((f) => f.name === name);
      if (field !== undefined) {
        const init = field.init;
        if (field.type !== undefined || init === undefined) return undefined;
        const i = fileIndexAt(this.tables.files, init.start);
        if (i < 0) return undefined;
        const file: Ref<SourceFile> = this.tables.files[i as usize]!;
        const text = file.src.slice(
          (init.start - file.base) as i64,
          (init.end - file.base) as i64,
        );
        return text.length > 40 || text.includes("\n") ? "" : ` = ${text}`;
      }
      id = c.base;
    }
    return undefined;
  }

  // A value given to `JSON.stringify` holding an `unknown` needs each type stored in one to have a
  // JSON form, which is known only now.
  /** @throws {CompileError} */
  private unknownJson(this: Mut<this>, compiledIds: Mut<InstanceId[]>) {
    if (this.tables.unknownJson.length === 0) return;
    const at = {
      start: this.tables.unknownJson[0]!.start,
      end: this.tables.unknownJson[0]!.end,
    };
    // Whether a class or a data enum derives Json (or defines `toJSON()`) is asked outside the
    // walk, which can't lend the checker: the walk stops at the first not yet known, which is
    // asked and the walk run again.
    const unknown = this.tables.typing.unknownType();
    let known = new TypeMap<ClassType | VariantType, boolean>();
    let toJsons = new TypeMap<ClassType, Type>();
    let checked = new TypeSet<ClassType | VariantType>();
    let part: Type | undefined;
    for (;;) {
      part = this.tables.typing.unjson(
        unknown,
        (c) => known.get(c) === true,
        toJsons,
      );
      const kind = this.kindOf(part);
      if (
        part === undefined ||
        (kind !== "class" && kind !== "variant") ||
        checked.has(part as ClassType)
      )
        break;
      checked.add(part as ClassType);
      if (kind === "class") {
        const ret = this.classToJson(part as ClassType, compiledIds);
        if (ret !== undefined) {
          toJsons.set(part as ClassType, ret);
          continue;
        }
      }
      known.set(part as ClassType, this.derivesJson(part as ClassType));
    }
    if (part !== undefined)
      throw catalogued(
        "E0509",
        "check.unknownJson",
        [this.tables.typing.show(part)],
        at.start,
        at.end,
      );
  }

  /** @throws {CompileError} */
  private classToJson(
    this: Mut<this>,
    c: ClassType,
    compiledIds: Mut<InstanceId[]>,
  ): Type | undefined {
    const lowered = this.tables.typing.lower(c) as ClassType;
    const cached = this.tables.toJsons.get(lowered);
    if (cached !== undefined) return cached.returns;
    const r = this.tables.typing.rec(lowered);
    if (r.raw === true || r.date === true) return undefined;
    const classId = this.registry().classOf(lowered).classId;
    const found = inherited(
      this.tables.arenas,
      this.tables.arenas.classOf(classId),
      "methods",
      "toJSON",
    )?.bodyId;
    if (found === undefined) return undefined;
    const runs = wholeOf(this.tables, classId, found);
    const method = this.tables.arenas.bodyOf(runs);
    if (
      (method.access !== undefined && method.access !== "public") ||
      method.self === undefined ||
      method.self.constructor ||
      method.self.mutable ||
      method.self.owned === true ||
      method.async === true ||
      method.generator === true ||
      method.abstract === true ||
      method.template === true ||
      method.comptime !== undefined ||
      method.throws !== undefined ||
      method.overloads !== undefined ||
      (method.typeParams !== undefined && method.typeParams.length > 0)
    )
      return undefined;
    for (const p of method.params) {
      if (
        p.comptime === true ||
        (!p.optional && !this.tables.defaulted.has(p) && p.rest !== true)
      )
        return undefined;
    }
    const id = this.definition(runs);
    if (!this.tables.arenas.instanceOf(id).concrete) return undefined;
    if (!compiledIds.includes(id)) {
      const closuresBefore = this.closures.length;
      let added: InstanceId[] = [id];
      this.checkBody(id);
      while (
        this.instancingState.pendingHead < this.instancingState.pending.length
      ) {
        const next =
          this.instancingState.pending[this.instancingState.pendingHead]!;
        this.instancingState.pendingHead++;
        if (
          this.instancingState.pendingHead >=
          this.instancingState.pending.length
        ) {
          this.instancingState.pending = [];
          this.instancingState.pendingHead = 0;
        }
        if (!this.onlyAsked(next)) {
          this.checkBody(next);
          added.push(next);
        }
      }
      for (let k = closuresBefore; k < this.closures.length; k++)
        added.push(this.closures[k]!);
      for (const item of added) {
        const inst = this.tables.arenas.instanceOf(item);
        if (
          inst.concrete &&
          !checkedOnly(this.tables, inst) &&
          !compiledIds.includes(item)
        ) {
          this.lowerTables(item);
          compiledIds.push(item);
        }
      }
    }
    if (this.tables.arenas.instanceOf(id).throws !== undefined)
      return undefined;
    const returns =
      this.views.get(id) ?? this.tables.arenas.instanceOf(id).returns;
    this.tables.toJsons.set(lowered, { id, returns });
    return returns;
  }

  // A type predicate narrowing `unknown` to `Record<string, unknown>` (`Map<string, unknown>`)
  // panics at runtime on a parsed JSON object (`Map<string, Json>`) when `unknown` holds parsed
  // JSON and no `Map<string, unknown>` member at all.
  /** @throws {CompileError} */
  private checkUnknownRecordPredicates(this: Mut<this>): void {
    if (this.unknownRecordPredicates.length === 0) return;
    const unknown: Type = this.tables.typing.unknownType();
    const rec = this.tables.typing.recOf(unknown);
    if (rec?.kind !== "union") return;
    const members = rec.members.slice();
    const hasJsonMap = members.some(
      (m) => this.tables.typing.show(m) === "Map<string, Json>",
    );
    if (!hasJsonMap) return;
    const entries = this.unknownRecordPredicates.slice();
    for (const entry of entries) {
      let gives = false;
      for (const m of members)
        if (this.tables.typing.unknownGives(m, entry.type)) {
          gives = true;
          break;
        }
      if (!gives)
        throw new CompileError(
          "E0101",
          "a type predicate for 'Record<string, unknown>' can't match a parsed JSON object held in 'unknown'; narrow to 'Map<string, Json>' instead",
          entry.start,
          entry.end,
        );
    }
  }

  // A body whose parameters are kept even when unused: an export, an accessor, a signature, or a
  // method an interface or a base class names.
  // The warnings no `// fish-ignore-next-line` comment or `@allow` turns off, then one for each name
  // a suppression gives that turned nothing off. A `fishc lint` rule's id is the lint's to judge.
  private unsuppressed(this: Mut<this>, found: CompileError[]): CompileError[] {
    let sups = allowsOf(this.program, "allow");
    for (const f of this.tables.files) {
      if (f.std) continue;
      let found = commentSuppressions(f.src, f.base);
      while (found.length > 0) sups.push(found.pop()!);
    }
    if (sups.length === 0) return found;
    sups = this.whereWritten(sups);
    this.tables.suppressions = sups.map((s) => s.clone());
    const { kept, unused } = suppressed(
      found,
      (w) => w.code,
      sups,
      (n) => !RULES.includes(n) && !JS_ONLY.has(n),
    );
    return [...kept, ...unused];
  }

  // Where the program turns warnings on, with `@warn` and `// fish-warn`.
  private optIns(this: Ref<this>): Suppression[] {
    let regions = allowsOf(this.program, "warn");
    for (const f of this.tables.files) {
      if (f.std) continue;
      let found = commentOptIns(f.src, f.base);
      while (found.length > 0) regions.push(found.pop()!);
    }
    return this.whereWritten(regions);
  }

  // Suppressions of what is written where they are, as a macro may have given their declarations
  // back changed.
  private whereWritten(this: Ref<this>, all: Suppression[]): Suppression[] {
    const files: Ref<SourceFile[]> = this.tables.files;
    return all.map((s) => {
      const { start, end } = writtenSpan(files, { start: s.start, end: s.end });
      const within = writtenSpan(files, s.within);
      return { ...s, start, end, within };
    });
  }

  // W0010 for each binding shadowing an outer one of the same name, where the program turned it on.
  private shadowWarnings(
    this: Ref<this>,
    regions: Ref<Suppression[]>,
  ): CompileError[] {
    let out: CompileError[] = [];
    if (regions.length === 0) return out;
    // A generic body is checked once per instance, so the same binding can be met more than once.
    let seen = new Set<usize>();
    for (const s of this.tables.shadows) {
      const place = writtenAt(this.tables.files, s.at);
      if (seen.has(place) || !optedIn(regions, "W0010", place)) continue;
      seen.add(place);
      const at = this.nameAt(s.name, s.at);
      const outer = this.nameAt(s.name, s.outer);
      let w = catalogued(
        "W0010",
        "warnings.shadows",
        [s.name],
        at,
        at + s.name.length,
      );
      w.notes.push(
        noted("warnings.shadowedHere", [s.name], outer, outer + s.name.length),
      );
      out.push(w);
    }
    return out;
  }

  // Where `name` is first written as a word from `from`, the start of the declaration naming it.
  private nameAt(this: Ref<this>, name: string, at: usize): usize {
    const from = writtenAt(this.tables.files, at);
    for (const f of this.tables.files) {
      if (from < f.base || from >= f.base + f.src.length) continue;
      let i = f.src.indexOf(name, (from - f.base) as i64);
      while (
        i >= 0 &&
        (isWordChar(f.src, i - 1) ||
          isWordChar(f.src, i + (name.length as i64)))
      )
        i = f.src.indexOf(name, i + 1);
      return i < 0 ? from : f.base + (i as usize);
    }
    return from;
  }

  /** @throws {CompileError} */
  private requiredBody(
    this: Mut<this>,
    b: Ref<Body>,
    signed: Ref<Set<string>>,
  ): boolean {
    if (
      b.exported === true ||
      b.init === true ||
      b.accessor === true ||
      b.signature === true
    )
      return true;
    if (b.owner === undefined) return false;
    // A method's body is named for its class, as in `C.m`.
    const name = b.name.slice(b.name.lastIndexOf(".") + 1);
    if (signed.has(name)) return true;
    const baseId = this.registry().classOf(b.owner!).base;
    const base = this.tables.arenas.classOf(baseId);
    return (
      base !== undefined &&
      inherited(this.tables.arenas, base, "methods", name) !== undefined
    );
  }

  /** @throws {CompileError} */
  private derivesJson(this: Mut<this>, t: ClassType | VariantType): boolean {
    const r = this.tables.typing.rec(t);
    if (r.kind === "variant") {
      const name = r.enum;
      for (const info of this.enums.values())
        if (
          info.data !== undefined &&
          info.data!.name === name &&
          info.data!.json
        )
          return true;
      return false;
    }
    const declared = this.registry().classOf(t as ClassType).classId;
    const derives = this.tables.arenas.classNodeOf(declared).derives === undefined ? undefined : this.tables.arenas.classNodeOf(declared).derives.clone();
    return derives !== undefined && derives.includes("Json");
  }

  localOf(id: LocalId): Ref<Local> {
    return this.tables.arenas.localOf(id);
  }
  recOf<T extends Type>(t: T | undefined) {
    return t === undefined || typeof t === "string"
      ? undefined
      : this.tables.typing.rec(t as Exclude<T, string>);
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
    return (
      r?.kind === "interface" ||
      (r?.kind === "function" && r.generic !== undefined)
    );
  }
  isRef(t: Type): t is RefType {
    return this.kindOf(t) === "ref";
  }
  addBody(this: Mut<this>, f: Func): BodyId {
    return addBodyTo(this.tables, f);
  }
  bodyNamed(this: Mut<this>, name: string) {
    return this.tables.arenas.bodyOf(this.byName.get(name));
  }
  // The name the file holding `at` writes for a top-level name, or nothing when that file can't
  // reach it. Std's prelude is in no file's table and reaches every file, but for its internals.
  reachedAs(name: string, at: usize): string | undefined {
    if (!this.macros && this.tables.fileNames !== undefined) {
      const files: Ref<Map<usize, Map<string, string>>> =
        this.tables.fileNames!;
      const place = writtenAt(this.tables.files, at);
      const file = files.get(place - (place % (FILE_SPAN as usize)));
      const written = file !== undefined ? file.get(name) : undefined;
      if (written !== undefined) return written;
      for (const k of files.keys())
        if (files.get(k)!.has(name)) return undefined;
    }
    return STD_INTERNAL.has(name) || name.startsWith("__") ? undefined : name;
  }
  reached(names: Ref<string[]>, at: usize): string[] {
    let out: string[] = [];
    if (!this.macros && this.tables.fileNames !== undefined) {
      const files: Ref<Map<usize, Map<string, string>>> =
        this.tables.fileNames!;
      const place = writtenAt(this.tables.files, at);
      const file = files.get(place - (place % (FILE_SPAN as usize)));
      let all = new Set<string>();
      for (const f of files.values()) for (const k of f.keys()) all.add(k);
      for (const n of names) {
        const written = file !== undefined ? file.get(n) : undefined;
        if (written !== undefined) out.push(written);
        else if (!all.has(n) && !STD_INTERNAL.has(n) && !n.startsWith("__"))
          out.push(n);
      }
      return out;
    }
    for (const n of names)
      if (!STD_INTERNAL.has(n) && !n.startsWith("__")) out.push(n);
    return out;
  }
  // What `typeof name` names in a type: a top-level const's type, or a non-generic function's,
  // whose result is checked from its body when it isn't written.
  /** @throws {CompileError} */
  valueTypeOf(
    this: Mut<this>,
    name: string,
    at: Span,
    shadowed: boolean,
  ): Type {
    if (shadowed)
      throw catalogued("E0801", "check.typeofParam", [name], at.start, at.end);
    if (this.classes.has(name) || this.templates.has(name))
      return this.classValueType(name, at);
    const constant = this.byName.get(`const ${name}`);
    const f = constant !== undefined ? constant : this.byName.get(name);
    if (f === undefined)
      throw catalogued(
        "E0114",
        "check.typeofMissing",
        [name],
        at.start,
        at.end,
      );
    if (this.querying.has(name))
      throw catalogued("E0113", "check.typeofSelf", [name], at.start, at.end);
    this.querying.add(name);
    try {
      if (constant === undefined)
        return this.functionTypeOf(
          cloneSignature(this.tables.arenas.bodyOf(f)),
          at,
        );
      const declared = this.instancing().returnTypeOf(
        cloneSignature(this.tables.arenas.bodyOf(constant)),
        new Map<string, Type>(),
      );
      if (declared === undefined || this.isInterface(declared))
        this.unlaid(name, at);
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
  enumMember(
    this: Mut<this>,
    name: string,
    member: string,
  ): LiteralType | undefined {
    return enumMemberOf(this, name, member);
  }

  /** @throws {CompileError} */
  enumMemberNames(this: Mut<this>, name: string): string[] {
    return enumMemberNames(this, name);
  }

  /** @throws {CompileError} */
  enumMemberValue(
    this: Mut<this>,
    owner: string,
    member: string,
    init: Expr,
  ): Value {
    const start = init.start;
    const end = init.end;
    const giving: Stmt = {
      id: nextId(this.tables.ids),
      kind: "return",
      value: init,
      start,
      end,
    };
    const made: Func & { comptime: "const" } = {
      id: nextId(this.tables.ids),
      kind: "function",
      async: false,
      generator: false,
      macro: false,
      typeParams: [],
      params: [],
      name: `const ${owner}.${member}`,
      returnType: undefined,
      body: [giving],
      start,
      end,
      comptime: "const" as const,
    };
    const f = this.addBody(made);
    const instance = this.definition(f);
    this.checkBody(instance);
    return untagged(this.evalComptimeBody(instance));
  }

  // A result worked out from a body may need the class being laid out, whose fields aren't known.
  /** @throws {CompileError} */
  unlaid(this: Mut<this>, name: string, at: Ref<Span>): void {
    let mid: ClassId | undefined = undefined;
    for (const c of this.registryState.laying.values()) {
      mid = c;
      break;
    }
    if (mid !== undefined)
      throw catalogued(
        "E0114",
        "check.typeofMidClass",
        [
          name,
          this.tables.typing.rec(this.tables.arenas.classOf(mid).type).name,
        ],
        at.start,
        at.end,
      );
  }

  // A function's type for `typeof`: a parameter typed with an object type, an interface or a
  // function type makes it generic in Fish, but its declared type is what `typeof` names.
  /** @throws {CompileError} */
  functionTypeOf(this: Mut<this>, f: Ref<Body>, at: Ref<Span>): Type {
    let explicit: usize = 0;
    if (f.typeParams !== undefined)
      for (const p of f.typeParams) if (!isLifetime(p)) explicit++;
    if (explicit > 0 || f.params.some((p) => p.comptime)) {
      throw catalogued(
        "E0801",
        "check.typeofGeneric",
        [f.name],
        at.start,
        at.end,
      );
    }
    const def = this.instancing().definition(f);
    const defId = def.id;
    const bindings = copyScope(def.bindings);
    // An async function's written `Promise<T>` and a generator's written `Generator<T>` are their
    // types; any other interface result, or one left to inference, is worked out from the body.
    const declared = this.instancing().returnTypeOf(f, copyScope(bindings));
    let result: Type;
    if (
      declared !== undefined &&
      (f.async === true || f.generator === true || !this.isInterface(declared))
    )
      result = declared;
    else {
      this.unlaid(f.name, at);
      const returns = this.returnOf(defId, at);
      const made = this.recOf(returns);
      if (made !== undefined && made.kind === "generator") {
        // A generator's own type is its frame; what it is to a caller is the interface it gives.
        const yields = made.yields;
        const sends = made.sends;
        if (made.async === true)
          result = this.tables.typing.asyncGeneratorInterface(yields, sends);
        else
          result = this.tables.typing.generatorInterface(
            yields,
            sends,
            made.returns,
          );
      } else
        result =
          f.async === true && made !== undefined && made.kind === "future"
            ? this.tables.typing.promiseInterface(made.gives)
            : returns;
    }
    const open = openParam(this.tables.typing, result, true);
    if (open !== undefined) {
      let given: string | undefined = undefined;
      for (let i: usize = 0; i < f.params.length; i++)
        if (given === undefined && bindings.get(`#${i}`) === open)
          given =
            boundName(f.params[i]!.pattern) ??
            this.tables.typing.rec(open).name;
      if (given === undefined) given = this.tables.typing.rec(open).name;
      throw catalogued(
        "E0114",
        "check.typeofDepends",
        [f.name, given],
        at.start,
        at.end,
      );
    }
    let names: string[] = [];
    for (const p of f.params) {
      const left = p.optional || this.tables.defaulted.has(p);
      const named =
        p.pattern.kind === "ident" ? writtenName(this.tables, p) : "_";
      names.push(`${named}${left ? "?" : ""}`);
    }
    const params = this.instancing().declaredParams(f);
    const expanded = this.tables.typing.expandFunctionRest(
      names,
      params,
      f.params.length > 0 && f.params[f.params.length - 1]!.rest,
    );
    return this.tables.typing.functionType(
      expanded.names,
      expanded.params,
      result,
      undefined,
      expanded.rest,
    );
  }

  // A comptime parameter's argument: its value, computed in the calling instance, as a literal
  // type. Inside a generic definition the caller's own values aren't known, so it stays open.
  /** @throws {CompileError} */
  comptimeLiteral(this: Mut<this>, arg: Ref<Expr>): Type {
    // The caller's own comptime parameter passed on: the same value, or in a definition the same
    // placeholder, so a call passing it on shares the caller's instance.
    const checking = this.tables.arenas.instanceOf(this.beingChecked);
    const local =
      arg.kind === "ident" && checking !== undefined
        ? checking.locals.get(arg)
        : undefined;
    if (local !== undefined && checking !== undefined) {
      for (const p of bodyOf(this.tables.arenas, checking).params) {
        if (p.comptime && checking.locals.get(p) === local)
          return checking.bindings.get(comptimeName(p))!;
      }
    }
    if (checking === undefined || !checking.concrete) {
      const known = this.placeholders.get(arg);
      if (known !== undefined) return known;
      const open = this.tables.typing.typeParameter(
        "comptime argument",
        undefined,
      );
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
    const tagged = this.evalComptimeArgument(site, plain);
    const tag =
      tagged !== null && typeof tagged === "object" && tagged.kind === "member"
        ? tagged.type
        : undefined;
    if (this.kindOf(tag) === "literal") return tag!;
    const v = untagged(tagged);
    if (
      typeof v === "bigint" ||
      typeof v === "string" ||
      typeof v === "boolean"
    )
      return this.tables.typing.literalType(v);
    if (v !== null && typeof v === "object" && v.kind === "array") {
      let strings: string[] = [];
      for (const x of v.items) if (typeof x === "string") strings.push(x);
      if (strings.length === v.items.length)
        return stringsType(this.tables, strings);
    }
    throw catalogued("E1102", "check.comptimeArgument", [], arg.start, arg.end);
  }

  // A generic class's constructor parameters, its base's when it declares no constructor.
  templateParams(
    this: Mut<this>,
    name: string,
    seen: Set<string> = new Set<string>(),
  ): Param[] | undefined {
    const t = this.templates.get(name);
    if (t === undefined || seen.has(name)) return undefined;
    for (const m of t.members)
      if (m.kind === "constructor" && m.body !== undefined)
        return cloneParams(m.params);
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
    if (
      from === to ||
      from === "never" ||
      typeof to === "string" ||
      !holdsJs(this.tables.typing, to)
    )
      return false;
    if (isJs(this.tables.typing, to)) return !isJs(this.tables.typing, from);
    const into = this.tables.typing.rec(to);
    const source = this.recOf(from);
    if (into.kind === "union") {
      const wantedMembers = [...into.members];
      let members: Type[] = [];
      if (source !== undefined && source.kind === "union")
        for (const m of source.members) members.push(m);
      else members.push(from);
      let others: Type[] = [];
      for (const m of wantedMembers)
        if (!isJs(this.tables.typing, m)) others.push(m);
      for (const m of members) {
        if (wantedMembers.includes(m) || isJs(this.tables.typing, m)) continue;
        let taken = false;
        for (const o of others)
          if (!taken && this.tables.typing.fits(m, o) && !this.intoJs(m, o))
            taken = true;
        if (!taken) return true;
      }
      return false;
    }
    if (source === undefined) return false;
    // An array is never converted element by element where JS values are wanted.
    if (
      (into.kind === "array" || into.kind === "fixed") &&
      (source.kind === "array" || source.kind === "fixed")
    ) {
      const element = source.element;
      const target = into.element;
      return (
        element !== "never" &&
        !(
          isJs(this.tables.typing, element) && isJs(this.tables.typing, target)
        ) &&
        (element !== target || this.intoJs(element, target))
      );
    }
    // A field the value leaves out is an absent optional one, which turns nothing into JS.
    if (
      into.kind === "object" &&
      (source.kind === "object" || source.kind === "class")
    ) {
      let wantedFields: [string, Type][] = [];
      for (const f of into.fields) wantedFields.push([f.name, f.type]);
      let givenFields: [string, Type][] = [];
      for (const g of source.fields) givenFields.push([g.name, g.type]);
      for (const [name, type] of wantedFields)
        for (const [other, held] of givenFields)
          if (other === name && this.intoJs(held, type)) return true;
      return false;
    }
    return false;
  }

  // What a function's returned reference borrows from: the parameters with its written
  // lifetime, or by elision `this` for a method, or the only reference parameter.
  /** @throws {CompileError} */
  originsOf(
    this: Mut<this>,
    f: Ref<Body>,
    params: Ref<Type[]>,
    returns: RefType,
  ): Origin[] {
    const at =
      f.returnType !== undefined
        ? { start: f.returnType.start, end: f.returnType.end }
        : { start: f.start, end: f.end };
    const life = this.tables.typing.rec(returns).life;
    if (life !== undefined) {
      let found: Origin[] = [];
      for (let i: usize = 0; i < f.params.length; i++)
        if (this.named(f.params[i]!.type).has(life)) found.push(i);
      // A lifetime of the method's own class is the object's.
      if (f.owner !== undefined && this.classLifetimes(f).has(life))
        found.push("this");
      if (found.length === 0)
        throw catalogued(
          "E0209",
          "check.lifetimeUnborrowed",
          [life],
          at.start,
          at.end,
        );
      return found;
    }
    if (f.self !== undefined && !f.self.constructor && f.self.owned !== true)
      return ["this"];
    let refs: Origin[] = [];
    for (let i: usize = 0; i < params.length; i++)
      if (this.tables.typing.holdsRef(params[i]!)) refs.push(i);
    if (refs.length === 1) return refs;
    throw catalogued(
      "E0209",
      refs.length === 0 ? "check.refBorrowsNothing" : "check.refSeveral",
      [],
      at.start,
      at.end,
    );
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
      if (
        (n.node.name === "Ref" || n.node.name === "Mut") &&
        args.length === 2
      ) {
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
  sourcesOf(
    this: Mut<this>,
    id: InstanceId,
    args: Ref<Expr[]>,
    receiver: Ref<Expr> | undefined,
    at: Ref<Span>,
    lent: Ref<boolean[]>,
  ): Expr[] {
    const returns = this.returnOf(id, at);
    if (!this.tables.typing.holdsRef(returns)) return [];
    const ref = this.isRef(returns)
      ? returns
      : this.tables.typing.optionRef(returns);
    const f = cloneSignature(
      bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
    );
    const params = this.instancing().paramTypes(id);
    const origins =
      ref !== undefined ? this.originsOf(f, params, ref) : this.heldOrigins(f);
    let out: Expr[] = [];
    if (origins === undefined) {
      for (let i: usize = 0; i < args.length; i++)
        if (lent[i] === true) out.push(cloneExpr(args[i]!));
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
    if (f.typeParams !== undefined)
      for (const p of f.typeParams) if (isLifetime(p)) declared.add(p.name);
    if (f.owner !== undefined)
      for (const name of this.classLifetimeNames(
        this.tables.typing.rec(f.owner).name,
      ))
        declared.add(name);
    let types: TypeNode[] = [];
    for (const p of f.params)
      if (p.type !== undefined) types.push(cloneTypeNode(p.type!));
    if (f.returnType !== undefined) types.push(cloneTypeNode(f.returnType!));
    // The first lifetime written that isn't declared.
    let missing: { name: string; start: usize; end: usize }[] = [];
    for (const root of types) {
      walk({ of: "typeNode", node: root }, (n) => {
        if (missing.length > 0 || n.of !== "typeNode" || n.node.kind !== "ref")
          return;
        const node = n.node;
        const slots = this.decls.slots.get(node.name);
        let lives: TypeNode[] = [];
        if (
          (node.name === "Ref" || node.name === "Mut") &&
          node.args.length === 2
        )
          lives.push(cloneTypeNode(node.args[1]!));
        else if (slots !== undefined && slots!.length === node.args.length)
          for (let i: usize = 0; i < node.args.length; i++)
            if (slots![i]!) lives.push(cloneTypeNode(node.args[i]!));
        for (const life of lives) {
          if (
            life.kind === "ref" &&
            !declared.has(life.name) &&
            missing.length === 0
          )
            missing.push({ name: life.name, start: life.start, end: life.end });
        }
      });
    }
    if (missing.length > 0) {
      const life = missing.shift()!;
      const hint = didYouMean(life.name, declared);
      throw catalogued(
        "E0209",
        hint !== "" ? "check.lifetimeNotFound" : "check.lifetimeUndeclared",
        [life.name, hint],
        life.start,
        life.end,
      );
    }
  }

  // The lifetimes a method's class declares.
  classLifetimes(f: Ref<Body>): Set<string> {
    let out = new Set<string>();
    if (f.owner === undefined) return out;
    for (const name of this.classLifetimeNames(
      this.tables.typing.rec(f.owner).name,
    ))
      out.add(name);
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
      // `JSON.parse<T>` checks the refinements T holds as it reads, and a JS build makes objects
      // with their fields in the order T writes them.
      const read = which === "parse" ? typed.types.get(e) : undefined;
      if (read !== undefined) spelled.push([e.id, read]);
      if (
        which !== "stringify" ||
        !typed.types.has(e) ||
        e.kind !== "call" ||
        e.args.length === 0
      )
        continue;
      const x: Ref<Expr> = e.args[0]!;
      const type = typed.coercions.get(x) ?? typed.types.get(x);
      if (type !== undefined) spelled.push([x.id, type]);
    }
    // An `as` checking a refinement while the program runs names the refinement it checks.
    if (typed.refinedAs !== undefined)
      for (const k of typed.refinedAs.ids()) {
        const made = typed.types.getById(k);
        if (made !== undefined)
          spelled.push([k, this.tables.typing.lowerKeepingBrands(made)]);
      }
    for (const k of this.tables.printed.ids()) {
      if (typed.types.getById(k) === undefined) continue;
      const type = typed.coercions.getById(k) ?? typed.types.getById(k);
      if (type !== undefined) spelled.push([k, type]);
    }
    if (spelled.length > 0) {
      let instance = this.tables.arenas.instanceMut(id);
      if (instance.spelled === undefined)
        instance.spelled = new NodeMap<Expr, Type>();
      while (spelled.length > 0) {
        const [x, type] = spelled.shift()!;
        instance.spelled?.setId(x, type);
      }
    }
    let types: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).types.ids())
      types.push([k, this.tables.arenas.instanceOf(id).types.getById(k)!]);
    for (let i: usize = 0; i < types.length; i++)
      types[i]![1] = this.tables.typing.lower(types[i]![1]);
    let coercions: [usize, Type][] = [];
    for (const k of this.tables.arenas.instanceOf(id).coercions.ids())
      coercions.push([
        k,
        this.tables.arenas.instanceOf(id).coercions.getById(k)!,
      ]);
    for (let i: usize = 0; i < coercions.length; i++)
      coercions[i]![1] = this.tables.typing.lower(coercions[i]![1]);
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
      const objectType =
        held?.kind === "ref" ? held.to : instance.types.get(e.object);
      if (
        this.kindOf(objectType) === "class" &&
        this.tables.typing.field(objectType as ClassType, e.name) === undefined
      )
        throw unsupported("unsupported.pipesOverFieldGetterProvides", e);
    }
    {
      let instance = this.tables.arenas.instanceMut(id);
      for (const k of instance.patterns.ids()) {
        const lowered = lowerPattern(
          this.tables.typing,
          instance.patterns.getById(k)!,
        );
        instance.patterns.setValueById(k, lowered);
      }
      for (const k of instance.raises.ids()) {
        const r = instance.raises.getById(k)!;
        const from = this.tables.typing.lower(r.from);
        const to = this.tables.typing.lower(r.to);
        const param =
          r.param !== undefined ? this.tables.typing.lower(r.param) : undefined;
        instance.raises.setValueById(
          k,
          param !== undefined ? { ...r, from, to, param } : { ...r, from, to },
        );
      }
      for (const k of instance.caught.ids()) {
        const lowered = this.tables.typing.lower(instance.caught.getById(k)!);
        instance.caught.setValueById(k, lowered);
      }
      let narrowedFields: [usize, Type][] = [];
      if (instance.narrowedFields !== undefined) {
        for (const k of instance.narrowedFields.ids())
          narrowedFields.push([
            k,
            this.tables.typing.lower(instance.narrowedFields.getById(k)!),
          ]);
      }
      while (narrowedFields.length > 0) {
        const [k, t] = narrowedFields.shift()!;
        instance.narrowedFields?.setValueById(k, t);
      }
      let everyNarrows: [usize, Type][] = [];
      if (instance.everyNarrows !== undefined) {
        for (const k of instance.everyNarrows.ids())
          everyNarrows.push([
            k,
            this.tables.typing.lower(instance.everyNarrows.getById(k)!),
          ]);
      }
      while (everyNarrows.length > 0) {
        const [k, t] = everyNarrows.shift()!;
        instance.everyNarrows?.setValueById(k, t);
      }
      let predicates: [usize, Narrowing][] = [];
      if (instance.predicates !== undefined) {
        for (const k of instance.predicates.ids()) {
          const pr = instance.predicates.getById(k)!;
          const found =
            pr.found !== undefined
              ? this.tables.typing.lower(pr.found)
              : undefined;
          const left =
            pr.left !== undefined
              ? this.tables.typing.lower(pr.left)
              : undefined;
          const also =
            pr.also !== undefined
              ? this.tables.typing.lower(pr.also)
              : undefined;
          const said =
            this.tables.typing.holdsBrand(pr.type) ||
            this.tables.typing.holdsPattern(pr.type)
              ? this.tables.typing.show(pr.type)
              : undefined;
          predicates.push([
            k,
            {
              ...pr,
              found,
              left,
              also,
              said,
              type: this.tables.typing.lower(pr.type),
            },
          ]);
        }
      }
      while (predicates.length > 0) {
        const [k, pr] = predicates.shift()!;
        instance.predicates?.setValueById(k, pr);
      }
      const thrown = instance.throws;
      if (thrown !== undefined) {
        const lowered = this.tables.typing.lower(thrown);
        instance.throws = lowered === "never" ? undefined : lowered;
      }
    }
    let boxed: [usize, DynType][] = [];
    let unions: [usize, UnionType][] = [];
    const decided = this.tables.arenas.instanceOf(id);
    if (decided.boxedMembers !== undefined)
      for (const k of decided.boxedMembers.ids())
        boxed.push([k, decided.boxedMembers.getById(k)!]);
    if (decided.optionalCallables !== undefined)
      for (const k of decided.optionalCallables.ids())
        unions.push([k, decided.optionalCallables.getById(k)!]);
    for (const [k, t] of boxed) {
      const lowered = this.tables.typing.lower(t) as DynType;
      this.tables.arenas.instanceMut(id).boxedMembers?.setValueById(k, lowered);
    }
    for (const [k, t] of unions) {
      const lowered = this.tables.typing.lower(t) as UnionType;
      this.tables.arenas
        .instanceMut(id)
        .optionalCallables?.setValueById(k, lowered);
    }
    let localIds: LocalId[] = [];
    let seenLocals = new Set<LocalId>();
    const localsOf = this.tables.arenas.instanceOf(id).locals.clone();
    for (const l of localsOf.values()) {
      if (seenLocals.has(l)) continue;
      seenLocals.add(l);
      localIds.push(l);
    }
    // A closure's signature becomes its type, which keeps pattern types as a function type does.
    const patterns =
      this.tables.arenas.bodyOf(this.tables.arenas.instanceOf(id).body)
        .closure !== undefined;
    let params = new Map<LocalId, Type>();
    for (const l of localIds) {
      const local = this.tables.arenas.localOf(l);
      if (local.param)
        params.set(
          l,
          this.tables.typing.lowerKeepingBrands(local.type, patterns),
        );
    }
    const brandedReturns = this.tables.typing.lowerKeepingBrands(
      this.tables.arenas.instanceOf(id).returns,
      patterns,
    );
    {
      let made = this.tables.arenas.instanceMut(id);
      made.branded = { params, returns: brandedReturns };
    }
    for (const l of localIds) {
      const declaredType = this.tables.arenas.localOf(l).type;
      const lowered = this.tables.typing.lower(declaredType);
      let binding = this.tables.arenas.localMut(l);
      binding.type = lowered;
    }
    for (const at of this.tables.arenas.instanceOf(id).calls.ids()) {
      const target = this.tables.arenas.instanceOf(id).calls.getById(at)!;
      const run = this.counterpart(target);
      let instance = this.tables.arenas.instanceMut(id);
      if (run !== target) instance.calls.setValueById(at, run);
    }
    let setters: [Expr, InstanceId][] = [];
    const settersOf = this.tables.arenas.instanceOf(id).setters.clone();
    for (const [e, target] of settersOf) setters.push([cloneExpr(e), target]);
    for (let i: usize = 0; i < setters.length; i++)
      setters[i]![1] = this.counterpart(setters[i]![1]);
    const unlowered = this.tables.arenas.instanceOf(id).returns;
    const returns = this.tables.typing.lower(unlowered);
    let instance = this.tables.arenas.instanceMut(id);
    while (setters.length > 0) {
      const [e, target] = setters.shift()!;
      instance.setters.set(e, target);
    }
    instance.returns = returns;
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
    const { copyOf } = this.tables.arenas.bodyOf(written);
    let bodyId: BodyId;
    if (
      copyOf !== undefined &&
      this.tables.arenas.classOf(ownClass).copies.get(copyOf) === written
    ) {
      // A copy of a base's member is made for a class as it is asked for, so the other class may
      // have none yet, or have made its copies in another order.
      let from = ownClass;
      let base = toClass;
      while (!this.registry().bodiesOf(from).includes(copyOf)) {
        from = this.tables.arenas.classOf(from).base!;
        base = this.tables.arenas.classOf(base).base!;
      }
      const at = this.registry().bodiesOf(from).indexOf(copyOf) as usize;
      const source = this.registry().bodiesOf(base)[at]!;
      bodyId = copyFor(this.tables, toClass, source);
    } else {
      const theirs = this.registry().bodiesOf(toClass);
      const mine = this.registry().bodiesOf(ownClass);
      // An instance checked on a copy of its own is found by the body it copied.
      const listed = mine.includes(written) ? written : (copyOf ?? written);
      bodyId = theirs[mine.indexOf(listed) as usize]!;
    }
    const body = cloneSignature(this.tables.arenas.bodyOf(bodyId));
    let implicit: string[] = [];
    for (const i of this.instancing().implicitOf(bodyId).keys())
      implicit.push(`#${i}`);
    // Its comptime parameters' values carry over too, as do a generic method's own type
    // arguments.
    const bindings = this.tables.arenas.instanceOf(target).bindings.clone();
    let ordered = copyScope(body.scope!);
    for (const p of typeParamsOf(body))
      ordered.set(p.name, bindings.get(p.name)!);
    for (const name of implicit) ordered.set(name, bindings.get(name)!);
    for (const [name, t] of bindings)
      if (name.startsWith("comptime ") || name === NEW_TARGET)
        ordered.set(
          name,
          name === NEW_TARGET ? this.tables.typing.lower(t) : t,
        );
    return this.instancing().instanceOf(body, ordered).id;
  }

  // An export in a library is a C function too, so its signature crosses to C as a declared
  // function's does, and it can't throw, be generic or be a generator, which C can't call.
  /** @throws {CompileError} */
  exportable(this: Mut<this>, id: InstanceId): void {
    const instance = this.tables.arenas.instanceOf(id);
    const f = bodyOf(this.tables.arenas, instance);
    if (f.typeParams !== undefined && f.typeParams.length > 0)
      throw catalogued("E1003", "check.exportGeneric", [], f.start, f.end);
    if (f.generator === true)
      throw catalogued("E1003", "check.exportGenerator", [], f.start, f.end);
    if (f.throws !== undefined)
      throw catalogued(
        "E1003",
        "check.exportThrows",
        [],
        f.throws.start,
        f.throws.end,
      );
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(f.name) || C_KEYWORDS.has(f.name)) {
      throw catalogued("E1003", "check.exportName", [f.name], f.start, f.end);
    }
    // C reserves names starting with an underscore and a capital, or two underscores, for itself
    // and its runtime: the unwinder's `_Unwind_Resume` among them.
    if (
      f.name === "main" ||
      (this.takenInC.size > 0 && f.name.startsWith("fsh_")) ||
      /^_[A-Z_]/.test(f.name) ||
      this.takenInC.has(f.name)
    ) {
      throw catalogued(
        "E1003",
        "check.exportNameTaken",
        [f.name],
        f.start,
        f.end,
      );
    }
    let params: [Type, usize, usize][] = [];
    for (const p of f.params) {
      if (this.tables.defaulted.has(p))
        throw catalogued("E1003", "check.exportDefault", [], p.start, p.end);
      params.push([
        this.tables.arenas.localOf(instance.locals.get(p)!).type,
        p.start,
        p.end,
      ]);
    }
    const returns = instance.returns;
    const at =
      f.returnType !== undefined
        ? { start: f.returnType.start, end: f.returnType.end }
        : { start: f.start, end: f.end };
    for (const [t, start, end] of params) {
      if (!this.crossesToLibrary(t, start))
        throw catalogued(
          "E1003",
          "check.exportParam",
          [this.tables.typing.show(t)],
          start,
          end,
        );
    }
    if (returns !== "void" && !this.crossesToLibrary(returns, at.start)) {
      throw catalogued(
        "E1003",
        "check.exportReturn",
        [this.tables.typing.show(returns)],
        at.start,
        at.end,
      );
    }
  }

  // A `@c` struct or a C-like enum is declared in the header by its name, so the name must be one
  // C can write.
  /** @throws {CompileError} */
  private crossesToLibrary(
    this: Mut<this>,
    t: Type,
    at: usize,
  ): boolean throws CompileError {
    const members = cEnumMembers(this.tables.typing, t);
    if (!this.crossesToC(t, at) && members === undefined) return false;
    if (members === undefined && this.recOf(t)?.kind !== "class") return true;
    const name =
      members !== undefined
        ? (this.tables.typing.rec(members[0]!).owner?.enum ?? "")
        : this.tables.typing.rec(t as ClassType).name;
    return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name) && !C_KEYWORDS.has(name);
  }

  // A C function's signature, which must cross to C as it is: numbers, booleans and raw
  // pointers, with `void` for no result.
  /** @throws {CompileError} */
  foreignSignature(this: Mut<this>, id: InstanceId): void {
    const f = cloneSignature(
      bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
    );
    if (f.rust !== undefined) {
      this.rustSignature(id);
      return;
    }
    if (f.probe === true) {
      this.probeSignature(id);
      return;
    }
    if (f.typeParams !== undefined && f.typeParams.length > 0)
      throw unsupported("unsupported.genericCFunctions", {
        start: f.start,
        end: f.end,
      });
    if (f.generator === true)
      throw catalogued("E1002", "check.cGenerator", [], f.start, f.end);
    if (f.async === true)
      throw catalogued("E1002", "check.cAsync", [], f.start, f.end);
    if (f.name === "main")
      throw catalogued("E1002", "check.cMain", [], f.start, f.end);
    if (f.throws !== undefined)
      throw catalogued(
        "E1002",
        "check.cThrows",
        [],
        f.throws.start,
        f.throws.end,
      );
    if (f.returnType === undefined)
      throw catalogued("E1002", "check.cReturnType", [], f.start, f.end);
    foreignDefaults(f.params, false);
    const scope = this.instancing().scopeOf(id);
    const params = this.instancing().paramTypes(id, scope);
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      if (p.rest)
        throw unsupported("unsupported.restParametersOnCFunctions", p);
      if (p.optional)
        throw new CompileError(
          "E1002",
          "a C function's parameter can't be optional, since C has no empty value to pass; give it a default, as in 'flags: i32 = 0'",
          p.start,
          p.end,
        );
      if (p.default !== undefined && f.variadic === true)
        throw new CompileError(
          "E1002",
          "a variadic C function's parameters can't have defaults, since its call passes on every argument it is given",
          p.start,
          p.end,
        );
      if (this.kindOf(params[i]!) === "function") {
        this.cCallbackType(params[i] as FunctionType, p);
        continue;
      }
      if (!this.crossesToC(params[i]!, f.start))
        throw catalogued(
          "E1002",
          "check.cParam",
          [this.tables.typing.show(params[i]!)],
          p.start,
          p.end,
        );
    }
    {
      let made = this.tables.arenas.instanceMut(id);
      made.signature = [...params];
    }
    const returns = this.resolver().resolveType(f.returnType);
    if (returns !== "void" && !this.crossesToC(returns, f.start))
      throw catalogued(
        "E1002",
        "check.cReturn",
        [this.tables.typing.show(returns)],
        f.returnType.start,
        f.returnType.end,
      );
    // A struct crosses through a shim in C, which can't pass on what '...' gathered.
    if (
      f.variadic === true &&
      [returns, ...params].some((t) => this.recOf(t)?.kind === "class")
    )
      throw catalogued("E1002", "check.cVariadicStruct", [], f.start, f.end);
    {
      let record = this.tables.arenas.instanceMut(id);
      record.returns = returns;
    }
    this.done.add(id);
  }

  // A probe's signature: what DTrace and stapsdt carry, integers and strings, at most the ten
  // arguments DTrace names, and nothing given back.
  /** @throws {CompileError} */
  private probeSignature(this: Mut<this>, id: InstanceId): void {
    const f = cloneSignature(
      bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
    );
    const at = { start: f.start, end: f.end };
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(f.name))
      throw catalogued("E1104", "check.probeName", [f.name], f.start, f.end);
    if (
      (f.typeParams !== undefined && f.typeParams.length > 0) ||
      f.generator === true ||
      f.async === true ||
      f.throws !== undefined
    )
      throw catalogued("E1104", "check.probePlain", [], f.start, f.end);
    if (f.params.length > 10)
      throw catalogued(
        "E1104",
        "check.probeArity",
        [`${f.params.length}`],
        f.start,
        f.end,
      );
    const scope = this.instancing().scopeOf(id);
    const params = this.instancing().paramTypes(id, scope);
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      if (p.rest || p.optional || p.default !== undefined)
        throw catalogued("E1104", "check.probeParams", [], p.start, p.end);
      const t = params[i]!;
      const word = isInteger(t) && t !== "i128" && t !== "u128";
      if (!word && t !== "boolean" && t !== "string")
        throw catalogued(
          "E1104",
          "check.probeArgument",
          [this.tables.typing.show(t)],
          p.start,
          p.end,
        );
    }
    const returns =
      f.returnType === undefined
        ? "void"
        : this.resolver().resolveType(f.returnType);
    if (returns !== "void")
      throw catalogued("E1104", "check.probeReturns", [], at.start, at.end);
    {
      let record = this.tables.arenas.instanceMut(id);
      record.signature = [...params];
      record.returns = "void";
    }
    this.done.add(id);
  }

  // A C function pointer's type: a plain function taking and giving what crosses to C as it is,
  // which a call is given a top-level Fish function for.
  /** @throws {CompileError} */
  private cCallbackType(this: Mut<this>, t: FunctionType, at: Ref<Span>): void {
    const r = this.tables.typing.rec(t);
    const scalar = (x: Type) =>
      isNumeric(x) || x === "boolean" || this.kindOf(x) === "pointer";
    if (
      r.generic !== undefined ||
      r.throws !== undefined ||
      !r.params.every((x) => scalar(x)) ||
      (r.returns !== "void" && !scalar(r.returns))
    ) {
      throw catalogued(
        "E1002",
        "check.cFunctionPointer",
        [this.tables.typing.show(t)],
        at.start,
        at.end,
      );
    }
  }

  // Whether a value crosses to C as it is: a number, a boolean or a raw pointer. std's FileHandle
  // hands its counted descriptor to the runtime, which is a pointer to C; only std may, as a
  // program could otherwise make one that closes a descriptor it doesn't own.
  /** @throws {CompileError} */
  private crossesToC(
    this: Mut<this>,
    t: Type,
    at: usize,
  ): boolean throws CompileError {
    if (isNumeric(t) || t === "boolean" || this.kindOf(t) === "pointer")
      return true;
    // A `@c` struct crosses by value, laid out as C lays it out.
    if (
      this.recOf(t)?.kind === "class" &&
      this.tables.typing.rec(t as ClassType).c === true
    ) {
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
    const f = cloneSignature(
      bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
    );
    const constructor = f.self?.constructor === true;
    if (f.generator === true || f.async === true)
      throw catalogued(
        "E1004",
        f.async === true ? "check.rustAsync" : "check.rustGenerator",
        [f.name],
        f.start,
        f.end,
      );
    if (f.self !== undefined || f.owner !== undefined) {
      for (const p of f.params)
        if (p.optional || p.default !== undefined)
          throw unsupported(
            "unsupported.optionalAndDefaultParametersOnRustMethods",
            p,
          );
    }
    foreignDefaults(f.params, true);
    for (const p of f.params)
      if (p.rest || p.comptime)
        throw unsupported(
          "unsupported.restAndComptimeParametersOnRustFunctions",
          p,
        );
    if (f.returnType === undefined && !constructor)
      throw catalogued(
        "E1004",
        "check.rustReturnType",
        [f.name],
        f.start,
        f.end,
      );
    const typeParams = typeParamsOf(f);
    let scope = this.instancing().scopeOf(id);
    // A generic one gets a shim per set of type arguments it is called with, as only then is what
    // crosses known; its definition, never compiled, is typed only from its declaration.
    if (typeParams.length > 0 && !this.tables.arenas.instanceOf(id).concrete) {
      const params = this.instancing().paramTypes(id, scope.clone());
      const returns = constructor
        ? f.owner!
        : f.returnType !== undefined
          ? this.resolver().resolveIn(scope, f.returnType)
          : "void";
      let record = this.tables.arenas.instanceMut(id);
      record.signature = [...params];
      record.returns = returns;
      this.done.add(id);
      return;
    }
    // What its type parameters stand for, as plain types, since Rust sees no Fish placeholders.
    for (const [n, t] of [...scope]) scope.set(n, this.tables.typing.lower(t));
    // Each type argument is named in the shim's call, so it must be a Rust type a value can be.
    for (const p of typeParams) {
      const t = scope.get(p.name);
      if (t !== undefined)
        this.crossesToRust(t, true, f.name, p, "check.rustTypeArgument");
    }
    // A Rust `Result`'s `Err` is thrown: as Fish's `Error`, made from its Display text, or as the
    // Rust type it is, declared as a class.
    if (f.throws !== undefined) {
      const error = this.resolver().resolveType(f.throws);
      const r = this.recOf(error);
      const isError =
        r?.kind === "class" && r.name === "Error" && r.generic === undefined;
      if (!isError && rustClassOf(this.tables.typing, error) === undefined)
        throw catalogued(
          "E1004",
          "check.rustThrows",
          [f.name, this.tables.typing.show(error)],
          f.throws.start,
          f.throws.end,
        );
      if (isError) this.registry().classOf(error as ClassType);
      {
        let record = this.tables.arenas.instanceMut(id);
        record.throws = error;
      }
    }
    const params = this.instancing().paramTypes(id, scope.clone());
    for (let i: usize = 0; i < f.params.length; i++)
      this.crossesToRust(params[i]!, false, f.name, f.params[i]!);
    {
      let made = this.tables.arenas.instanceMut(id);
      made.signature = [...params];
    }
    const returns =
      f.returnType !== undefined
        ? this.resolver().resolveIn(scope, f.returnType)
        : "void";
    if (returns !== "void")
      this.crossesToRust(returns, true, f.name, {
        start: f.returnType!.start,
        end: f.returnType!.end,
      });
    // A constructor gives the handle to the value it made.
    const gives = constructor ? f.owner! : returns;
    {
      let record = this.tables.arenas.instanceMut(id);
      record.returns = gives;
    }
    // Every declaration of one Rust function calls the one shim function, so they agree on types.
    // The receiver and what it throws are part of how the shim calls it, so they have to agree too.
    let shown: string[] = [];
    if (f.self !== undefined && !constructor)
      shown.push(
        f.self.owned === true ? "self" : f.self.mutable ? "&mut self" : "&self",
      );
    for (const t of params) shown.push(this.tables.typing.show(t));
    const throws = this.tables.arenas.instanceOf(id).throws;
    const types = `(${shown.join(", ")}): ${this.tables.typing.show(gives)}${throws !== undefined ? ` throws ${this.tables.typing.show(throws)}` : ""}`;
    const symbol = rustInstanceSymbol(
      f.rust!,
      this.tables.arenas.instanceOf(id).symbol,
    );
    const other = this.rustTypes.get(symbol);
    if (other !== undefined && other !== types)
      throw catalogued(
        "E1004",
        "check.rustDeclaredElsewhere",
        [f.rust!.crate, f.rust!.path, other],
        f.start,
        f.end,
      );
    this.rustTypes.set(symbol, types);
    this.done.add(id);
  }

  /** @throws {CompileError} */
  private crossesToRust(
    this: Mut<this>,
    t: Type,
    giving: boolean,
    name: string,
    at: Ref<Span>,
    key: string = giving ? "check.rustCantGive" : "check.rustCantTake",
  ): void {
    const why = crossingOf(this.tables.typing, t, giving);
    if (typeof why === "string")
      throw catalogued(
        "E1004",
        key,
        key === "check.rustCantTake"
          ? [this.tables.typing.show(t), why]
          : [name, this.tables.typing.show(t), why],
        at.start,
        at.end,
      );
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
      const body = bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(id),
      ).bodyId;
      if (!(e instanceof CompileError) || this.tables.jsCalledAt.has(body))
        throw e;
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
    const f = cloneSignature(
      bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
    );
    const named = `'${f.js!.name}' from '${f.js!.module}'`;
    // A declaration Fish can't type is refused where it is declared, noting the call that reached it.
    const called = this.tables.jsCalledAt.get(f.bodyId);
    const at =
      called === undefined
        ? undefined
        : { start: called.start, end: called.end };
    // A generic one is checked for each set of type arguments it is called with, as what crosses
    // is known only then; its definition, never compiled, is typed only by each call.
    if (!this.tables.arenas.instanceOf(id).concrete) {
      this.opaqueJs(id);
      return;
    }
    // What its type parameters stand for, as plain types, since JS sees no Fish placeholders.
    let concrete = new Map<string, Type>();
    for (const [n, t] of this.instancing().scopeOf(id))
      concrete.set(n, this.tables.typing.lower(t));
    const declared = this.instancing().paramTypes(id, copyScope(concrete));
    let params: Type[] = [];
    for (const t of declared) params.push(this.tables.typing.jsTakes(t));
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      if (p.rest)
        throw unsupported("unsupported.restParametersOnPackageFunctions", p, [
          named,
        ]);
      // An object type taken as a JS object's shape is still checked for what it holds.
      const given = params[i]!;
      const written = declared[i]!;
      const shaped =
        given !== written &&
        typeof written !== "string" &&
        this.tables.typing.kindOf(written) !== "function" &&
        this.tables.typing.kindOf(written) !== "interface";
      const why =
        this.tables.typing.uncrossable(given, true) ??
        (shaped ? this.tables.typing.uncrossable(written, true) : undefined);
      if (why !== undefined)
        throw refusedJs(
          "check.jsTakesUncrossable",
          [named, this.tables.typing.show(given), why],
          p.type !== undefined
            ? { start: p.type.start, end: p.type.end }
            : { start: p.start, end: p.end },
          f.js!.name,
          at,
        );
    }
    {
      let made = this.tables.arenas.instanceMut(id);
      made.signature = [...params];
    }
    const written =
      f.returnType !== undefined
        ? this.resolver().resolveIn(concrete, f.returnType)
        : this.tables.typing.blockType("JsValue");
    const returns = this.tables.typing.jsView(written);
    const why =
      returns === "void" ? undefined : this.tables.typing.uncrossable(returns);
    if (why !== undefined)
      throw refusedJs(
        "check.jsGivesUncrossable",
        [named, this.tables.typing.show(returns), why],
        { start: f.returnType!.start, end: f.returnType!.end },
        f.js!.name,
        at,
      );
    {
      let record = this.tables.arenas.instanceMut(id);
      record.returns = returns;
    }
    this.done.add(id);
  }

  // An overload signature's body only passes its parameters on, so what fails there is the
  // signature not matching its implementation.
  incompatible(id: BodyId, e: CompileError): CompileError {
    const signature = this.tables.arenas.bodyOf(id);
    if (
      e.start < signature.start ||
      e.end > signature.end ||
      e.key === "check.overloadIncompatible"
    )
      return e;
    let out = catalogued(
      "E0410",
      "check.overloadIncompatible",
      [e.message],
      e.start,
      e.end,
    );
    out.notes = copyNotes(e.notes);
    return out;
  }

  // A call made inside an instance with one of its type parameters gets the type the definition
  // gave it: the callee's return with the callee's parameters as the ones the call passed.
  /** @throws {CompileError} */
  resultOf(this: Mut<this>, id: InstanceId, at: Ref<Span & Id>): Type {
    // Checking the callee may instantiate from this call again, so its site is read first.
    const site = copyOptionalScope(
      this.instancing().siteOf({ id: at.id, start: at.start, end: at.end }),
    );
    const returns = this.returnOf(id, at);
    const instance = this.tables.arenas.instanceOf(id);
    if (
      site === undefined ||
      (bodyOf(this.tables.arenas, instance).js !== undefined &&
        instance.concrete)
    )
      return returns;
    const f = cloneSignature(bodyOf(this.tables.arenas, instance));
    let bindings = copyScope(instance.bindings);
    for (const [name, t] of site) bindings.set(name, t);
    const declared = this.instancing().returnTypeOf(f, bindings);
    if (declared !== undefined && !this.describes(declared)) return declared;
    const run = this.counterpart(id);
    const own = this.instancing().scopeOf(run);
    let swap = new TypeMap<Type, Type>();
    for (const [name, t] of site) swap.set(own.get(name)!, t);
    return this.replaced(this.views.get(run) ?? returns, swap);
  }

  // Each member a class writes that implements an abstract member takes what the declaration
  // takes and gives what it gives, as a template calling it through the abstract class expects.
  /** @throws {CompileError} */
  implementsSignatures(this: Mut<this>, c: ClassId): void {
    for (const table of ["methods", "getters", "setters"]) {
      let written: [string, BodyId][] = [];
      for (const [name, id] of membersOf(this.tables.arenas.classOf(c), table))
        written.push([name, id]);
      for (const [name, id] of written) {
        const f = this.tables.arenas.bodyOf(id);
        if (f.abstract === true || f.copyOf !== undefined) continue;
        let b = this.tables.arenas.classOf(c).base;
        while (b !== undefined) {
          const declared = membersOf(this.tables.arenas.classOf(b), table).get(
            name,
          );
          if (
            declared !== undefined &&
            this.tables.arenas.bodyOf(declared).abstract === true
          )
            this.implementsSignature(id, declared, b);
          b = this.tables.arenas.classOf(b).base;
        }
      }
    }
    let b = this.tables.arenas.classOf(c).base;
    while (b !== undefined) {
      const base: ClassId = b;
      b = this.tables.arenas.classOf(base).base;
      let getters: [string, BodyId][] = [];
      for (const [name, id] of this.tables.arenas.classOf(base).getters)
        getters.push([name, id]);
      for (const [name, id] of getters) {
        const declared = this.tables.arenas.bodyOf(id);
        if (declared.abstract !== true) continue;
        let ownType: Type | undefined = undefined;
        const own = this.tables.typing.rec(
          this.tables.arenas.classOf(c).type,
        ).fields;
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
        if (ownType !== wanted)
          throw catalogued(
            "E0701",
            "check.abstractFieldType",
            [
              name,
              this.tables.typing.show(wanted),
              this.tables.typing.show(ownType),
              this.tables.typing.rec(this.tables.arenas.classOf(base).type)
                .name,
            ],
            written.start,
            written.end,
          );
      }
    }
  }

  /** @throws {CompileError} */
  implementsSignature(
    this: Mut<this>,
    fId: BodyId,
    declaredId: BodyId,
    b: ClassId,
  ): void {
    const f = cloneSignature(this.tables.arenas.bodyOf(fId));
    const declared = cloneSignature(this.tables.arenas.bodyOf(declaredId));
    const base = this.tables.typing.rec(
      this.tables.arenas.classOf(b).type,
    ).name;
    const why = (key: string, args: string[]) =>
      catalogued(
        "E0701",
        key,
        [
          declared.name.slice((shortened(base).length + 1) as i64),
          base,
          ...args,
        ],
        f.start,
        f.end,
      );
    // A generic declaration is compared as its definition, its type parameters as placeholders.
    const own = typeParamsOf(declared);
    const declaredFor =
      own.length > 0
        ? this.definition(declaredId)
        : this.instanceOf(declaredId);
    const want =
      own.length > 0
        ? this.instancing().paramTypes(declaredFor)
        : this.instancing().declaredParams(declared);
    const rest = f.params.find((p) => p.rest);
    if (rest !== undefined && !declared.params.some((p) => p.rest))
      throw catalogued(
        "E0801",
        "check.abstractRest",
        [
          f.name.slice(
            (shortened(this.tables.typing.rec(f.owner!).name).length +
              1) as i64,
          ),
          base,
        ],
        rest.start,
        rest.end,
      );
    // A generic implementation is the instance its type parameters take from the declaration's:
    // of a generic declaration, each in order stands for the declaration's own.
    const theirs = typeParamsOf(f);
    const names = new Set(theirs.map((p) => p.name));
    let bindings = new Map<string, Type>();
    if (own.length > 0) {
      if (theirs.length !== own.length)
        throw why("check.abstractTypeParams", [`${own.length}`]);
      const placed = copyScope(
        this.tables.arenas.instanceOf(declaredFor).bindings,
      );
      for (let i: usize = 0; i < own.length; i++)
        bindings.set(theirs[i]!.name, placed.get(own[i]!.name)!);
    } else if (names.size > 0) {
      for (let i: usize = 0; i < f.params.length && i < want.length; i++) {
        const p: Ref<Param> = f.params[i]!;
        if (p.type !== undefined)
          infer(this.tables, this.decls, p.type!, want[i]!, names, bindings, f);
      }
    }
    if (bindings.size < names.size)
      throw why("check.abstractMustTake", [
        want.map((t) => this.tables.typing.show(t)).join(", "),
      ]);
    let scoped = new Map<string, Type>();
    if (f.scope !== undefined) for (const [k, t] of f.scope) scoped.set(k, t);
    for (const [k, t] of bindings) scoped.set(k, t);
    const instance =
      names.size > 0
        ? this.instancing().instanceOf(f, scoped).id
        : this.instanceOf(fId);
    const have =
      names.size > 0
        ? this.instancing().paramTypes(instance)
        : this.instancing().declaredParams(f);
    // Parameters past the declaration's must be optional, as the calls through it leave them out.
    const extra = f.params.slice(want.length as i64).some((p) => !p.optional);
    let mismatched = false;
    for (let i: usize = 0; i < want.length && i < have.length; i++)
      if (!this.tables.typing.fits(want[i]!, have[i]!)) mismatched = true;
    if (have.length < want.length || extra || mismatched)
      throw why("check.abstractMustTake", [
        want.map((t) => this.tables.typing.show(t)).join(", "),
      ]);
    if ((f.async === true) !== (declared.async === true)) {
      const promised =
        f.async === true
          ? this.returnOf(declaredFor, {
              start: declared.start,
              end: declared.end,
            })
          : undefined;
      const pr =
        promised !== undefined ? this.tables.typing.recOf(promised) : undefined;
      const isPromise =
        promised !== undefined &&
        this.tables.typing.promiseElement(
          pr !== undefined && pr.kind === "dyn" ? pr.of : promised,
        ) !== undefined;
      if (!isPromise)
        throw why(
          declared.async === true
            ? "check.abstractMustBeAsync"
            : "check.abstractCantBeAsync",
          [],
        );
    }
    if ((f.generator === true) !== (declared.generator === true))
      throw why(
        declared.generator === true
          ? "check.abstractMustBeGenerator"
          : "check.abstractCantBeGenerator",
        [],
      );
    if (f.self!.mutable && !declared.self!.mutable)
      throw why("check.abstractCantChangeThis", []);
    if ((f.self!.owned === true) !== (declared.self!.owned === true))
      throw why(
        declared.self!.owned === true
          ? "check.abstractMustOwnThis"
          : "check.abstractCantOwnThis",
        [],
      );
    const error = this.errorOf(instance);
    const allowed = this.errorOf(declaredFor);
    if (
      error !== undefined &&
      (allowed === undefined || !this.tables.typing.fits(error, allowed))
    )
      throw why(
        allowed !== undefined
          ? "check.abstractCanOnlyThrow"
          : "check.abstractCantThrow",
        allowed !== undefined ? [this.tables.typing.show(allowed)] : [],
      );
    const gives = this.returnOf(instance, { start: f.start, end: f.end });
    const wanted = this.returnOf(declaredFor, {
      start: declared.start,
      end: declared.end,
    });
    if (!this.tables.typing.resultFits(gives, wanted))
      throw why("check.abstractMustReturn", [
        this.tables.typing.show(wanted),
        this.tables.typing.show(gives),
      ]);
  }

  // What a call of an instance may throw, as its caller sees it.
  /** @throws {CompileError} */
  errorOf(this: Mut<this>, id: InstanceId): Type | undefined {
    const throws = bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(id),
    ).throws === undefined ? undefined : bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(id),
    ).throws.clone();
    if (throws === undefined) return undefined;
    const written = cloneTypeNode(throws);
    const scope = copyScope(this.tables.arenas.instanceOf(id).bindings);
    // A function thrown is a stored callable, as one given back is.
    const thrown = this.resolver().resolveIn(scope, written);
    return this.tables.typing.isNever(thrown)
      ? undefined
      : this.tables.typing.stored(thrown);
  }

  /** @throws {CompileError} */
  returnOf(this: Mut<this>, id: InstanceId, at: Ref<Span>): Type {
    const f = cloneSignature(
      bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)),
    );
    // A package's function gives what its signature made of its declaration for JS; a generic
    // one's definition gives what it declares, as each instance makes its own.
    if (f.js !== undefined && this.tables.arenas.instanceOf(id).concrete) {
      this.checkBody(id);
      return this.tables.arenas.instanceOf(id).returns;
    }
    const bindings = copyScope(this.tables.arenas.instanceOf(id).bindings);
    const declared = this.instancing().returnTypeOf(f, bindings);
    if (declared !== undefined && !this.describes(declared))
      return f.comptime === "const" && f.async === true
        ? (this.tables.typing.promiseElement(declared) ?? declared)
        : declared;
    // What a body gives may hold types it makes itself, as a generator, a future or a closure is, so
    // it is read from the body that is compiled.
    const run = this.counterpart(id);
    if (run !== id) return this.returnOf(run, at);
    if (this.inProgress.has(id)) {
      if (f.generator === true)
        throw catalogued(
          "E0113",
          "check.generatorRecursion",
          [],
          at.start,
          at.end,
        );
      if (f.async === true)
        throw catalogued("E0113", "check.asyncRecursion", [], at.start, at.end);
      if (id === this.beingChecked) {
        const guessed = this.recursiveReturns.get(id);
        if (guessed !== undefined) return guessed;
        if (this.selfRecursed === undefined)
          this.selfRecursed = { start: at.start, end: at.end };
      }
      throw catalogued(
        "E0104",
        "check.recursiveReturnType",
        [f.name],
        at.start,
        at.end,
      );
    }
    this.checkBody(id);
    // What it was inferred to give, with the brands lowering left out of the compiled type.
    const checked = this.tables.arenas.instanceOf(id);
    return checked.branded !== undefined
      ? checked.branded.returns
      : checked.returns;
  }

  // The check of a generic body as written, before an instance's: a generic function's
  // definition, or the same member of its generic class's definition, with a closure's body
  // checked within the body it is written in.
  /** @throws {CompileError} */
  asWritten(this: Mut<this>, id: InstanceId): void {
    const written = this.writtenOf(id);
    if (
      written === undefined ||
      written === id ||
      this.inProgress.has(written) ||
      this.done.has(written)
    )
      return;
    // Checked early, a definition is still one: what only an instance can compute isn't its error.
    const body = this.tables.arenas.instanceOf(written).body;
    if (this.tables.arenas.bodyOf(body).js !== undefined) return;
    const reported = this.errors.length;
    const outer = this.definingGeneric;
    const seen = this.perInstanceSeen;
    this.definingGeneric = true;
    this.tables.typing.openWithin = true;
    this.perInstanceSeen = false;
    try {
      this.checkBody(written);
      if (this.perInstanceSeen) this.perInstanceOnly(body, reported);
    } catch (e) {
      if (!(e instanceof CompileError) || !perInstance(e)) throw e;
      this.perInstanceOnly(body, reported);
    } finally {
      this.definingGeneric = outer;
      this.tables.typing.openWithin = outer;
      this.perInstanceSeen = seen;
    }
  }

  // Whether an instance is its body as written, or a closure in it, rather than an instance made
  // from a body several share.
  /** @throws {CompileError} */
  checksWritten(this: Mut<this>, id: InstanceId): boolean {
    let at = id;
    while (true) {
      const parent = bodyOf(
        this.tables.arenas,
        this.tables.arenas.instanceOf(at),
      ).closure?.parent;
      if (parent === undefined) break;
      at = parent;
    }
    const written = this.writtenOf(at);
    return written === undefined || written === at;
  }

  // The instance `asWritten` checks, or nothing for a function checked only per instance, whose
  // instances each have a body of their own.
  /** @throws {CompileError} */
  private writtenOf(this: Mut<this>, id: InstanceId): InstanceId | undefined {
    const parent = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id))
      .closure?.parent;
    if (parent !== undefined) return this.writtenOf(parent);
    const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
    if (
      f.copyOf !== undefined &&
      perInstanceBody(this.tables, this.instancingState, f.copyOf)
    )
      return undefined;
    // An instance's copy of the body as written is of the body its definition checks.
    const own = f.copyOf;
    let body =
      own !== undefined && this.tables.arenas.bodyOf(own).id === f.id
        ? own
        : f.bodyId;
    const { start, end } = f;
    const generic =
      f.scope !== undefined && f.owner !== undefined
        ? this.tables.typing.rec(f.owner).generic
        : undefined;
    const template =
      generic !== undefined
        ? this.genericClasses().definedClass(generic.name)?.classId
        : undefined;
    if (template !== undefined) {
      for (const b of this.registry().bodiesOf(template)) {
        const other = this.tables.arenas.bodyOf(b);
        if (other.start === start && other.end === end) {
          body = b;
          break;
        }
      }
    }
    return this.definition(body);
  }

  // A plain build compiles concrete instances only, and nothing reads the tables of another
  // once its own check and move check have ended. They are emptied here, with those of the
  // closures checked inside it, where they would otherwise be held to the end of codegen.
  shed(this: Mut<this>, id: InstanceId): void {
    if (this.tables.session.plain !== true) return;
    const checked = this.tables.arenas.instanceOf(id);
    if (
      checked.concrete ||
      bodyOf(this.tables.arenas, checked).closure !== undefined
    )
      return;
    let waiting: InstanceId[] = [id];
    let apart: usize[] = [];
    let closures: BodyId[] = [];
    while (waiting.length > 0) {
      let emptied = this.tables.arenas.instanceMut(waiting.pop()!);
      if (emptied.inner !== undefined)
        for (const c of emptied.inner!) waiting.push(c);
      if (emptied.id !== id) closures.push(emptied.body);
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
    for (const body of closures) this.dropStatementsOf(body);
  }

  // A closure's body is its own, so nothing else reads the statements of one no longer used.
  private dropStatementsOf(this: Mut<this>, id: BodyId): void {
    const tree = this.tables.arenas.bodyOf(id).tree;
    this.tables.arenas.setTree(tree, []);
  }

  // Whether an instance's body holds a `!` whose redundancy the body as written decides, a wrapper
  // it decides whether to take off, or a default it decides whether to leave out, and that isn't
  // checked yet. It is checked before the instance: one check of a body inside another replaces
  // nodes the outer check has recorded types for.
  /** @throws {CompileError} */
  private marksWait(this: Mut<this>, id: InstanceId): boolean {
    const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
    if (f.closure !== undefined) return false;
    const tree = f.tree;
    const written = this.writtenOf(id);
    if (written === undefined || written === id || this.done.has(written))
      return false;
    return holdsNode(
      { of: "stmts", node: this.tables.arenas.treeOf(tree) },
      (n) =>
        (n.of === "expr" &&
          ((n.node.kind === "nonNull" && n.node.redundant === undefined) ||
            wrapsPlace(n.node))) ||
        (n.of === "pattern" && n.node.kind === "default"),
    );
  }

  // In reachable-only mode, generic definitions are not checked eagerly in `runBodies()`, so
  // check an instance's generic definition before entering `checkBody(id)` to avoid nesting
  // `asWritten` inside an active instance check and mutating its shared AST/tables mid-pass.
  /** @throws {CompileError} */
  private needsWritten(this: Mut<this>, id: InstanceId): boolean {
    if (this.isReachableOnly()) {
      const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
      if (f.closure !== undefined) return false;
      const written = this.writtenOf(id);
      if (
        written !== undefined &&
        written !== id &&
        !this.done.has(written) &&
        !this.inProgress.has(written)
      )
        return true;
      return false;
    }
    return this.marksWait(id);
  }

  // Checks an instance with its type arguments in scope.
  /** @throws {CompileError} */
  checkBody(this: Mut<this>, id: InstanceId): void {
    if (this.done.has(id)) return;
    const bodySpan = this.tables.arenas.bodyOf(
      this.tables.arenas.instanceOf(id).body,
    );
    checkStack(this.tables.checkFloor, bodySpan.start, bodySpan.end);
    if (this.needsWritten(id)) {
      this.asWritten(id);
      if (this.done.has(id)) return;
    }
    const outer = this.beingChecked;
    const outerDemanded = this.demanded;
    const outerMisled = this.misled;
    const outerTypedLate = this.typedLate;
    const outerSelfRecursed =
      this.selfRecursed === undefined
        ? undefined
        : { start: this.selfRecursed.start, end: this.selfRecursed.end };
    const outerRecursivePasses = this.recursivePasses;
    this.selfRecursed = undefined;
    this.recursivePasses = 0;
    const outerSuspects = this.suspects.splice(0);
    const outerBodyErrors = this.bodyErrors.splice(0);
    const outerNeeded = [...this.needed];
    const outerDoubted = this.doubted.splice(0);
    const outerBlamed = this.blamed.clone();
    const outerUnrunning = this.tables.typing.unrunning;
    this.tables.typing.unrunning = 0;
    const outerAsNever = this.tables.typing.asNever;
    if (parentOf(this.tables.arenas, id) === undefined)
      this.tables.typing.asNever = false;
    this.needed.clear();
    const outerFirst = new Map<usize, Type>([...this.firstTypes]);
    this.firstTypes.clear();
    const outerReduce = new Map<usize, Numeric>([...this.reduceDemands]);
    this.reduceDemands.clear();
    let outerChanges = new Map<usize, OwnChange[]>();
    for (const [n, list] of this.selfChanges) outerChanges.set(n, list.slice());
    this.selfChanges.clear();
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
      if (
        this.tables.arenas.instanceOf(id).concrete &&
        perInstanceBody(this.tables, this.instancingState, shared)
      ) {
        const apart = instanceCopy(this.tables, shared);
        this.tables.arenas.instanceMut(id).body = apart;
      } else this.keepsWritten(id);
      // A pass whose body made a new demand is thrown away, whatever it concluded, and the body
      // is checked again with the demanded types; each pass adds one, so this ends.
      for (;;) {
        this.demanded = 0;
        this.misled = false;
        this.typedLate = false;
        this.selfRecursed = undefined;
        this.suspects = [];
        this.doubted = [];
        this.bodyErrors = [];
        const causesBefore = this.bodyCauses.length;
        this.blamed = { sides: [], message: "", start: 0 };
        const failedBefore = new Set<BodyId>([...this.failed.keys()]);
        const madeBefore = this.tables.arenas.instanceCount();
        const askedBefore = this.instancingState.requestTo.length;
        try {
          // A body sees its own names, not those of a body whose check needed it.
          const outerSight = this.resolver().enterSight(undefined);
          const scope = this.instancing().scopeOf(id);
          const outerScope = this.resolver().enterScope(scope);
          this.tables.rewrites.startCheck(
            bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).tree,
          );
          try {
            const bodyMeta = bodyOf(
              this.tables.arenas,
              this.tables.arenas.instanceOf(id),
            );
            const isTailcall = bodyMeta.tailcall === true;
            const needsEnv =
              bodyMeta.closure === undefined && bodyMeta.self === undefined;
            if (isTailcall) {
              let instMut = this.tables.arenas.instanceMut(id);
              instMut.hasMusttail = true;
              if (needsEnv) instMut.tailEnv = true;
            }
            this.checkInstance(id, undefined, undefined, undefined);
          } finally {
            this.tables.rewrites.endCheck();
            this.resolverState.scope = outerScope;
            this.resolverState.sight = outerSight;
          }
          this.assumesSuspects();
          if (this.demanded === 0 && this.bodyErrors.length > 0) {
            this.done.delete(id);
            let errs = this.bodyErrors.splice(0);
            throw errs.length === 1 ? errs.pop()! : compileErrors(errs);
          }
        } catch (e) {
          this.inProgress.delete(id);
          // An assumption made by a check that failed is no result, for whoever reads it next.
          let stopped = this.tables.arenas.instanceMut(id);
          if (stopped.keeps === false) stopped.keeps = undefined;
          const body = this.tables.arenas.instanceOf(id).body;
          if (!(e instanceof CompileError)) throw e;
          this.assumesSuspects();
          if (this.demanded === 0 && this.needsDoubted(e)) {
            this.demanded++;
            this.misled = true;
          }
          // An instance made with a definition's placeholders that needs a type only a concrete
          // instance can compute, or of a body checked only per instance, stands for no code: each
          // concrete instance is checked itself.
          if (
            this.demanded === 0 &&
            !this.definingGeneric &&
            !this.tables.arenas.instanceOf(id).concrete &&
            (perInstance(e) ||
              perInstanceBody(this.tables, this.instancingState, body))
          ) {
            this.done.add(id);
            return;
          }
          if (this.demanded === 0) {
            if (expected !== undefined)
              this.lentDiffers(
                id,
                lender!.from,
                `its own check fails: ${e.message}`,
              );
            let thrown: CompileError;
            if (this.tables.arenas.bodyOf(body).signature === true)
              thrown = this.incompatible(body, e);
            else if (this.bodyErrors.length > 0) {
              this.addBodyError(e.clone());
              let errs = this.bodyErrors.splice(0);
              thrown = errs.length === 1 ? errs.pop()! : compileErrors(errs);
            } else thrown = e;
            this.failed.set(body, thrown.clone());
            throw thrown;
          }
        }
        if (this.demanded === 0) {
          if (expected !== undefined)
            this.sameCheck(id, lender!.from, expected!);
          else this.lends(id);
          this.shed(id);
          return;
        }
        const misled = this.misled;
        this.bodyCauses.splice(causesBefore as i64);
        // A function the pass called may have failed only for a type the next one doesn't give it.
        for (const f of [...this.failed.keys()])
          if (!failedBefore.has(f)) this.failed.delete(f);
        this.forget(id);
        // What it took a first value's type from may have been narrowed by a check that doesn't
        // hold.
        if (misled) this.firstTypes.clear();
        if (misled || this.typedLate) {
          this.abandons(id, madeBefore, askedBefore);
          this.startsOver(id);
        }
      }
    } finally {
      this.recursiveReturns.delete(id);
      this.beingChecked = outer;
      this.demanded = outerDemanded;
      this.misled = outerMisled;
      this.typedLate = outerTypedLate;
      this.selfRecursed = outerSelfRecursed;
      this.recursivePasses = outerRecursivePasses;
      this.suspects = outerSuspects;
      this.bodyErrors = outerBodyErrors;
      this.needed.clear();
      for (const side of outerNeeded) this.needed.add(side);
      this.doubted = outerDoubted;
      this.blamed = outerBlamed;
      this.tables.typing.unrunning = outerUnrunning;
      this.tables.typing.asNever = outerAsNever;
      this.firstTypes = outerFirst;
      this.reduceDemands = outerReduce;
      this.selfChanges = outerChanges;
    }
  }

  addBodyError(this: Mut<this>, e: CompileError): void {
    if (e.errors.length > 0) {
      for (const x of e.errors) this.addBodyError(x.clone());
      return;
    }
    const files: Ref<SourceFile[]> = this.tables.files;
    const at = writtenSpan(files, { start: e.start, end: e.end });
    for (const x of this.bodyErrors) {
      if (x.message !== e.message) continue;
      const was = writtenSpan(files, { start: x.start, end: x.end });
      if (was.start === at.start && was.end === at.end) return;
    }
    this.bodyErrors.push(e);
  }

  // Whether the answers an error may be due to are already known.
  blames(e: Ref<CompileError>): boolean {
    return (
      this.blamed.sides.length > 0 &&
      this.blamed.message === e.message &&
      this.blamed.start === e.start
    );
  }

  // Whether an error may come of reading a value as its type argument under a predicate's answer
  // that says it is something else. The next pass checks what is under that answer as the
  // definition was, and has the answer panic instead of running it.
  needsDoubted(this: Mut<this>, e: Ref<CompileError>): boolean {
    let sides = this.blames(e)
      ? this.blamed.sides.slice()
      : leastTried(this.doubted);
    // Before an answer panics for good, any other in the body with a reading left is tried.
    if (sides.every((x) => triedOf(x) === 2)) {
      const others = leastTried(this.doubted);
      if (others.some((x) => triedOf(x) < 2)) sides = others;
    }
    // A number is read as the kind a right answer named, or as it is held, so code that takes neither
    // is wrong itself. What a type argument alone makes wrong was right in the definition, so there
    // the answer panics.
    if (
      sides.length > 0 &&
      sides.every((x) => triedOf(x) === 2 && x.endsWith(CONVERTED)) &&
      !this.standsForTypes(this.beingChecked!)
    )
      return false;
    for (const side of sides) this.needed.add(side);
    return sides.length > 0;
  }

  // Whether an instance is a generic body's with its type arguments known.
  private standsForTypes(id: InstanceId): boolean {
    const instance = this.tables.arenas.instanceOf(id);
    const scope = bodyOf(this.tables.arenas, instance).scope === undefined ? undefined : bodyOf(this.tables.arenas, instance).scope.clone();
    return (
      instance.concrete &&
      (instance.bindings.size > 0 || (scope?.size ?? 0) > 0)
    );
  }

  // Keeps a generic body as written before its first check, when it holds closures: that check puts
  // what it lowered in the tree every instance shares. An instance of one some check started over
  // on has a body of its own from the start, and so has one of a body that pauses, since what is
  // read before a pause is kept as the instance's own types need.
  /** @throws {CompileError} */
  private keepsWritten(this: Mut<this>, id: InstanceId): void {
    const instance = this.tables.arenas.instanceOf(id);
    const f = bodyOf(this.tables.arenas, instance);
    if (instance.bindings.size === 0 || f.closure !== undefined) return;
    const tree = f.tree;
    if (this.instancingState.startedOver.has(tree)) this.ownBody(id, tree);
    if (
      this.instancingState.written.has(tree) ||
      this.tables.rewrites.lowered(tree)
    )
      return;
    const statements = this.tables.arenas.treeOf(tree);
    const paused = holdsPause({ of: "stmts", node: statements });
    if (
      paused ||
      holdsNode(
        { of: "stmts", node: statements },
        (n) =>
          (n.of === "expr" && n.node.kind === "arrow") ||
          (n.of === "stmt" && n.node.kind === "function"),
      )
    )
      this.instancingState.written.set(tree, cloneStmts(statements));
    if (paused) this.instancingState.startedOver.add(tree);
  }

  // Leaves the instances only a discarded pass over `root` asked for out of the program, unless a
  // later one asks for them: its types, and so theirs, may be wrong.
  private abandons(
    this: Mut<this>,
    root: InstanceId,
    madeBefore: usize,
    askedBefore: usize,
  ): void {
    let others = new Set<usize>();
    for (let k = askedBefore; k < this.instancingState.requestTo.length; k++)
      if (this.instancingState.requestFrom[k]! !== (root as usize))
        others.add(this.instancingState.requestTo[k]!);
    let kept: InstanceId[] = [];
    for (
      let i = this.instancingState.pendingHead;
      i < this.instancingState.pending.length;
      i++
    ) {
      const p = this.instancingState.pending[i]!;
      if ((p as usize) <= madeBefore || others.has(p as usize)) kept.push(p);
      else this.instancingState.abandoned.add(p);
    }
    this.instancingState.pending = kept;
    this.instancingState.pendingHead = 0;
  }

  // Has the next pass over a body decide everything again: what the pass before it replaced and
  // recorded is kept by its nodes' ids, so the next one reads the body as written, with fresh ids.
  /** @throws {CompileError} */
  private startsOver(this: Mut<this>, id: InstanceId): void {
    const tree = bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(id),
    ).tree;
    this.dropLifted(id);
    const written = this.instancingState.written.has(tree);
    if (
      !this.tables.rewrites.lowered(tree) &&
      !this.tables.rewrites.inCheck(tree)
    ) {
      const statements = this.tables.arenas.takeTree(tree);
      const fresh = freshNodes(this.tables, statements, this.firstTypes);
      if (written) this.instancingState.written.set(tree, cloneStmts(fresh));
      this.tables.arenas.setTree(tree, fresh);
      this.tables.rewrites.startOver(tree);
    } else if (written) this.ownBody(id, tree);
    if (written) this.instancingState.startedOver.add(tree);
  }

  private assumesSuspects(this: Mut<this>): void {
    const suspects = this.suspects.splice(0);
    if (this.misled) return;
    for (const { node, name } of suspects) {
      let found = (this.selfChanges.get(node) ?? []).slice();
      if (found.some((c) => c.whole && c.name === name)) continue;
      found.push({ name, path: "", whole: true, at: undefined });
      this.selfChanges.set(node, found);
      this.demanded++;
      this.misled = true;
    }
  }

  noteLifted(this: Mut<this>, symbol: string): void {
    const root = this.beingChecked;
    if (root !== undefined) this.liftedIn.push({ root, symbol });
  }

  // Forgets the functions a discarded pass over a body lifted out of it, which take the locals they
  // capture as that pass typed them: the next one lifts them again.
  private dropLifted(this: Mut<this>, root: InstanceId): void {
    let gone: BodyId[] = [];
    for (const l of this.liftedIn)
      if (l.root === root) {
        gone.push(this.byName.get(l.symbol)!);
        this.byName.delete(l.symbol);
      }
    if (gone.length === 0) return;
    this.liftedIn = this.liftedIn.filter((l) => l.root !== root);
    const funcs = this.funcs.filter((f) => !gone.includes(f));
    this.funcs = funcs;
    for (const body of gone) {
      this.instancingState.instances.delete(body);
      this.instancingState.instanceSymbols.delete(body);
      this.instancingState.definitions.delete(body);
      this.failed.delete(body);
    }
    let pending: InstanceId[] = [];
    for (
      let i = this.instancingState.pendingHead;
      i < this.instancingState.pending.length;
      i++
    ) {
      const p = this.instancingState.pending[i]!;
      if (!gone.includes(this.tables.arenas.instanceOf(p).body))
        pending.push(p);
    }
    this.instancingState.pending = pending;
    this.instancingState.pendingHead = 0;
  }

  // Gives an instance a copy of its body as written, with what the body's definition decided for
  // every instance.
  /** @throws {CompileError} */
  private ownBody(this: Mut<this>, id: InstanceId, tree: TreeId): void {
    const body = this.tables.arenas.instanceOf(id).body;
    const defines = this.writtenOf(id) === id;
    let statements = cloneStmts(this.instancingState.written.get(tree)!);
    if (!defines) decided(this.tables, statements);
    const own = writtenCopy(this.tables, body, statements, this.firstTypes);
    this.tables.arenas.instanceMut(id).body = own;
    // What a definition decides is found by its nodes' ids, so later copies are made from its own.
    if (defines) this.instancingState.written.set(tree, this.statementsOf(own));
  }

  private statementsOf(id: BodyId): Stmt[] {
    const arenas: Ref<Arenas> = this.tables.arenas;
    return cloneStmts(arenas.treeOf(arenas.bodyOf(id).tree));
  }

  // What a closure is to a body that only calls it: what it takes, gives and throws, whether it
  // can run only once, and how a value of its type is copied and what it borrows. Nothing for
  // any value but a plain closure whose own body is checked.
  private callbackShape(this: Mut<this>, t: Type): string | undefined {
    const closure = this.tables.typing.lower(t);
    if (this.tables.typing.kindOf(closure) !== "closure") return undefined;
    const run = this.closureBodies.get(closure as ClosureType);
    if (run === undefined || !this.done.has(run)) return undefined;
    const written = bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(run),
    );
    if (
      written.closure === undefined ||
      written.async === true ||
      written.generator === true
    )
      return undefined;
    const r = this.tables.typing.rec(closure as ClosureType);
    let takes: string[] = [];
    for (const p of r.params) takes.push(this.tables.typing.keyId(p));
    const throws =
      r.throws === undefined ? "" : this.tables.typing.keyId(r.throws!);
    const borrows = `${this.tables.typing.isCopy(closure) ? "copy" : "own"},${this.tables.typing.holdsRef(closure) ? "ref" : ""},${this.tables.typing.holdsMut(closure) ? "mut" : ""}`;
    return `(${takes.join(",")})${this.tables.typing.keyId(r.returns)}!${throws}|${r.once !== undefined ? "once" : ""}|${borrows}`;
  }

  // What an instance's bindings spell to a lender whose only-called parameters are `at`: the
  // shape of the closure at each of those, and every other binding as it is.
  private lendKey(
    this: Mut<this>,
    bindings: Ref<Map<string, Type>>,
    at: Ref<usize[]>,
  ): string | undefined {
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
    if (
      !instance.concrete ||
      instance.lowered !== undefined ||
      instance.retired === true
    )
      return;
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
    let known = new Map<string, Uses>();
    const only = callbacksOnlyCalled(
      this.tables.arenas,
      this.tables.typing,
      id,
      (j) => j === id || this.done.has(j),
      known,
    );
    if (only.waiting) {
      let waiting: InstanceId[] = this.waitingLenders.has(body)
        ? [...this.waitingLenders.get(body)!]
        : [];
      if (waiting.length < 2) {
        waiting.push(id);
        this.waitingLenders.set(body, waiting);
      }
    }
    let at = [...only.at];
    if (at.length === 0) return;
    if (this.unrunClosures && this.leftOver(id, this.goneTypes())) return;
    at.sort((a, b) => (a < b ? -1 : 1));
    const key = this.lendKey(bindings, at);
    if (key === undefined) return;
    const spelled = at.join(",");
    const had = this.lenders.get(body);
    const found =
      had !== undefined && had!.some((l) => l.join(",") === spelled);
    if (!found) {
      let known: usize[][] = had !== undefined ? had!.map((l) => [...l]) : [];
      known.push(at);
      this.lenders.set(body, known);
    }
    const lent = lenderKey(body, spelled, key);
    if (!this.lentBy.has(lent)) this.lentBy.set(lent, id);
  }

  // The checked instance `id` may take its check from, and the parameters whose closures differ.
  private lenderOf(
    this: Mut<this>,
    id: InstanceId,
  ): { from: InstanceId; at: usize[] } | undefined {
    const waitedOn = this.tables.arenas.instanceOf(id).body;
    if (this.waitingLenders.has(waitedOn)) {
      const waiting = [...this.waitingLenders.get(waitedOn)!];
      this.waitingLenders.delete(waitedOn);
      for (const w of waiting) if (this.done.has(w)) this.lends(w);
    }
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
  // closure, and a call of the same function with other type arguments, or of a function those
  // closures are handed to, runs that function's instance for `id`'s closures.
  /** @throws {CompileError} */
  private lent(
    this: Mut<this>,
    id: InstanceId,
    from: InstanceId,
    at: Ref<usize[]>,
  ): Instance {
    let copy = this.tables.arenas.instanceOf(from).clone();
    const body = copy.body;
    const given = new Map<string, Type>([...copy.bindings]);
    const taken = new Map<string, Type>([
      ...this.tables.arenas.instanceOf(id).bindings,
    ]);
    copy.id = id;
    copy.symbol = this.tables.arenas.instanceOf(id).symbol;
    copy.bindings = new Map<string, Type>([...taken]);
    copy.depth = this.tables.arenas.instanceOf(id).depth;
    copy.inner = undefined;
    copy.keepsAssumedBy = undefined;
    copy.lentFrom = from;
    if (this.deferredMoveIds.has(from)) {
      this.deferredMoveIds.add(id);
      let deps = this.lentMoveDependents.get(from);
      if (deps !== undefined) {
        deps.push(id);
        this.lentMoveDependents.set(from, deps);
      } else this.lentMoveDependents.set(from, [id]);
    }
    let closures = new Map<InstanceId, InstanceId>();
    let theirs: Type[] = [];
    let ours: Type[] = [];
    for (const k of at) {
      const [their, mine] = [given.get(`#${k}`)!, taken.get(`#${k}`)!];
      theirs.push(their);
      ours.push(mine);
      const [run, runs] = [
        this.tables.typing.lower(their),
        this.tables.typing.lower(mine),
      ];
      closures.set(
        this.closureBodies.get(run as ClosureType)!,
        this.closureBodies.get(runs as ClosureType)!,
      );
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
      // A function the closures are handed to runs its instance for `id`'s closures.
      const called = this.tables.arenas.instanceOf(target).body;
      const handedOn =
        this.tables.arenas.bodyOf(called).self === undefined &&
        this.tables.arenas.bodyOf(called).closure === undefined &&
        this.tables.arenas.bodyOf(called).copyOf === undefined;
      if (called !== body && !handedOn) continue;
      let bound = new Map<string, Type>();
      let swapped = false;
      for (const [name, t] of [
        ...this.tables.arenas.instanceOf(target).bindings,
      ]) {
        const j = theirs.indexOf(t);
        if (j >= 0) swapped = true;
        bound.set(name, j >= 0 ? ours[j as usize]! : t);
      }
      if (!swapped) continue;
      const f = cloneSignature(this.tables.arenas.bodyOf(called));
      const made = this.instancing().instanceOf(f, bound).id;
      copy.calls.setValueById(site, made);
    }
    return copy;
  }

  // Stops the build: `id` would have taken the check of `from`, and its own check says otherwise.
  private lentDiffers(id: InstanceId, from: InstanceId, how: string): void {
    console.error(
      `fishc: ${this.tables.arenas.instanceOf(id).symbol} would take the check of ${this.tables.arenas.instanceOf(from).symbol}, but ${how}`,
    );
    process.exit(70);
  }

  // Compares `id`'s own check with the copy it would have taken from `from`.
  private sameCheck(
    this: Mut<this>,
    id: InstanceId,
    from: InstanceId,
    expected: Ref<Instance>,
  ): void {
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
    if (typed(expected.returns) !== own.returns)
      this.lentDiffers(
        id,
        from,
        `it returns '${this.tables.typing.show(own.returns)}', not '${this.tables.typing.show(expected.returns)}'`,
      );
    if (
      (expected.throws === undefined) !== (own.throws === undefined) ||
      (expected.throws !== undefined && typed(expected.throws!) !== own.throws!)
    )
      this.lentDiffers(id, from, "what it throws differs");
    if (expected.keeps !== own.keeps)
      this.lentDiffers(id, from, "whether it keeps what it is lent differs");
    const sizes: [string, usize, usize][] = [
      ["types", expected.types.size, own.types.size],
      ["calls", expected.calls.size, own.calls.size],
      ["coercions", expected.coercions.size, own.coercions.size],
      ["locals", expected.locals.size, own.locals.size],
      ["setters", expected.setters.size, own.setters.size],
      ["jumps", expected.jumps.size, own.jumps.size],
      ["borrows", expected.borrowsFrom.size, own.borrowsFrom.size],
      ["raises", expected.raises.size, own.raises.size],
      ["caught", expected.caught.size, own.caught.size],
      ["patterns", expected.patterns.size, own.patterns.size],
      ["consumes", expected.consumes.size, own.consumes.size],
    ];
    for (const [what, a, b] of sizes)
      if (a !== b)
        this.lentDiffers(id, from, `its ${what} hold ${b} entries, not ${a}`);
    for (const site of expected.types.ids()) {
      const a = expected.types.getById(site)!;
      const b = own.types.getById(site);
      if (b === undefined)
        this.lentDiffers(id, from, `the expression ${site} has no type`);
      else if (typed(a) !== b)
        this.lentDiffers(
          id,
          from,
          `the expression ${site} has type '${this.tables.typing.show(b)}', not '${this.tables.typing.show(a)}'`,
        );
    }
    for (const site of expected.calls.ids()) {
      const a = expected.calls.getById(site)!;
      const b = own.calls.getById(site);
      if (b === undefined)
        this.lentDiffers(id, from, `the call ${site} runs nothing`);
      else if (a !== b)
        this.lentDiffers(
          id,
          from,
          `the call ${site} runs ${this.tables.arenas.instanceOf(b).symbol}, not ${this.tables.arenas.instanceOf(a).symbol}`,
        );
    }
    for (const site of expected.coercions.ids()) {
      const a = expected.coercions.getById(site)!;
      const b = own.coercions.getById(site);
      if (b === undefined || typed(a) !== b)
        this.lentDiffers(id, from, `the coercion at ${site} differs`);
    }
    for (const node of expected.consumes)
      if (!own.consumes.has(node))
        this.lentDiffers(
          id,
          from,
          `the place ${node} is handed over in one and not the other`,
        );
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
    instance.lentFrom = undefined;
    instance.envs = undefined;
    instance.dyns = undefined;
    instance.told = untold();
    instance.made = undefined;
    instance.predicates = undefined;
    instance.narrowedFields = undefined;
    instance.boxedMembers = undefined;
    instance.optionalCallables = undefined;
    instance.refinedAs = undefined;
    instance.keptBy = undefined;
    instance.everyNarrows = undefined;
    instance.jsonArgs = undefined;
    instance.getterChanges = undefined;
    instance.jsEmptyTests = undefined;
    instance.newTargets = undefined;
    instance.absent = undefined;
    instance.unreached = undefined;
    instance.unrun = undefined;
    instance.iterators = undefined;
    instance.spelled = undefined;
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
    for (const c of retired) {
      this.tables.arenas.instanceMut(c).retired = true;
      const body = this.tables.arenas.instanceOf(c).body;
      this.dropStatementsOf(body);
    }
    if (retired.length > 0) this.dropLenders();
    if (apart !== undefined) this.tables.arenas.dropLowered(apart);
    this.views.delete(id);
    this.done.delete(id);
    this.inProgress.delete(id);
  }

  // Has no later instance take the check of one made for a closure since checked anew: its calls
  // run what was made for that closure, which is never compiled.
  private dropLenders(this: Mut<this>): void {
    if (this.lentBy.size === 0 && this.waitingLenders.size === 0) return;
    let gone = this.goneTypes();
    for (const [key, from] of [...this.lentBy])
      if (this.leftOver(from, gone)) this.lentBy.delete(key);
    for (const [body, waiting] of [...this.waitingLenders]) {
      const kept = waiting.filter((w) => !this.leftOver(w, gone));
      if (kept.length < waiting.length) this.waitingLenders.set(body, kept);
    }
  }

  // Whether an instance is `root`, or a closure written inside it.
  private within(c: InstanceId, root: InstanceId): boolean {
    if (c === root) return true;
    const closure = bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(c),
    ).closure === undefined ? undefined : bodyOf(
      this.tables.arenas,
      this.tables.arenas.instanceOf(c),
    ).closure.clone();
    return closure !== undefined && this.within(closure.parent, root);
  }

  // `instanceChecked`, its time given to the file holding the body when timing.
  /** @throws {CompileError} */
  checkInstance(
    this: Mut<this>,
    id: InstanceId,
    outer: Mut<BodyState> | undefined,
    outerSt: Mut<ContextState> | undefined,
    outerExprs: Mut<ExpressionsState> | undefined,
  ): void {
    const timing = fileStart(this.tables.session);
    const fnTiming = fnStart(this.tables.session);
    let at: usize = 0;
    let fnName = "";
    let concrete = true;
    if (timing.timing || fnTiming.timing) {
      const inst = this.tables.arenas.instanceOf(id);
      const b = bodyOf(this.tables.arenas, inst);
      at = b.start;
      if (fnTiming.timing) {
        fnName = b.name.clone();
        concrete = inst.concrete;
      }
    }
    const held = this.tables.typing.notesHeld([]);
    try {
      this.instanceChecked(id, outer, outerSt, outerExprs);
    } finally {
      const own = this.tables.typing.notesHeld(held);
      if (own.length > 0) this.tables.arenas.instanceMut(id).told.holds = own;
      if (fnTiming.timing)
        fnEnd(this.tables.session, at, fnName, "check", fnTiming, concrete);
      fileEnd(this.tables.session, at, "check", timing);
    }
  }

  /** @throws {CompileError} */
  private instanceChecked(
    this: Mut<this>,
    id: InstanceId,
    outer: Mut<BodyState> | undefined,
    outerSt: Mut<ContextState> | undefined,
    outerExprs: Mut<ExpressionsState> | undefined,
  ): void {
    this.tables.counts.checks++;
    const f = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
    // A comptime parameter's value is the instance's own; one called from C, or given to an
    // accessor, has no instance per value.
    const fixedParam = f.params.find((p) => p.comptime);
    const fixedAt =
      fixedParam !== undefined
        ? { start: fixedParam.start, end: fixedParam.end }
        : undefined;
    const foreign = f.foreign === true;
    const rust = f.rust !== undefined;
    const accessor = f.accessor === true;
    const abstract = f.abstract === true;
    const js = f.js !== undefined;
    const exported = f.exported === true;
    const abstractSignature = abstract ? cloneSignature(f) : undefined;
    if (fixedAt !== undefined && foreign && !rust)
      throw catalogued(
        "E1002",
        "check.cComptimeParam",
        [],
        fixedAt.start,
        fixedAt.end,
      );
    if (fixedAt !== undefined && accessor)
      throw catalogued(
        "E1102",
        "check.accessorComptimeParam",
        [],
        fixedAt.start,
        fixedAt.end,
      );
    if (foreign) {
      this.foreignSignature(id);
      return;
    }
    if (abstract) {
      const bindings = new Map<string, Type>([
        ...this.tables.arenas.instanceOf(id).bindings,
      ]);
      const returns =
        this.instancing().returnTypeOf(abstractSignature!, bindings) ?? "void";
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
    if (fixedAt !== undefined && exported)
      throw catalogued(
        "E1003",
        "check.exportComptimeParam",
        [],
        fixedAt.start,
        fixedAt.end,
      );
    this.inProgress.add(id);
    let state = new BodyState(id, outer, outerSt, outerExprs);
    let st = new ContextState();
    let exprs = new ExpressionsState(false);
    let checker = new BodyChecker(this, state, st, exprs);
    checker.prepare();
    checker.check();
  }
}

// Whether a statement returns or yields a value from the body it is written in.
function givesValue(s: Ref<Stmt>): boolean {
  let found = false;
  walkWhile({ of: "stmt", node: s }, (n) => {
    if (found || (n.of === "expr" && n.node.kind === "arrow")) return false;
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (n.of === "stmt" && n.node.kind === "return")
      found = n.node.value !== undefined;
    if (n.of === "expr" && n.node.kind === "yield") found = true;
    return !found;
  });
  return found;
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
    const throws = this.cx.tables.arenas.bodyOf(id).throws === undefined ? undefined : this.cx.tables.arenas.bodyOf(id).throws.clone();
    if (throws === undefined) return undefined;
    const written = cloneTypeNode(throws);
    const def = this.cx.definition(id);
    const scope = this.cx.instancing().scopeOf(def);
    const thrown = this.cx.resolver().resolveIn(scope, written);
    return this.cx.tables.typing.isNever(thrown)
      ? undefined
      : this.cx.tables.typing.stored(thrown);
  }

  /** @throws {CompileError} */
  thisPredicateOf(this: Mut<this>, id: BodyId): Type | undefined {
    const r = this.cx.tables.arenas.bodyOf(id).returnType === undefined ? undefined : this.cx.tables.arenas.bodyOf(id).returnType.clone();
    if (
      r === undefined ||
      r.kind !== "predicate" ||
      r.name !== "this" ||
      r.asserts ||
      r.type === undefined
    )
      return undefined;
    const written = cloneTypeNode(r.type!);
    const def = this.cx.definition(id);
    let scope = this.cx.instancing().scopeOf(def);
    scope.set("this", this.cx.tables.arenas.bodyOf(id).self!.type);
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
    const params = this.cx.tables.arenas.bodyOf(id).typeParams === undefined ? undefined : this.cx.tables.arenas.bodyOf(id).typeParams.clone();
    if (params !== undefined)
      for (const p of params) if (!isLifetime(p)) out.push(scope.get(p.name)!);
    return out;
  }
}

// Of the answers in doubt, those with the most readings left.
function leastTried(sides: Ref<string[]>): string[] {
  let least: usize = 2;
  for (const x of sides) if (triedOf(x) < least) least = triedOf(x);
  return sides.filter((x) => triedOf(x) === least);
}

class BodyChecker implements BodyHost<Checker>, GuardHost {
  cx: Mut<Checker>;
  state: Mut<BodyState>;
  st: Mut<ContextState>;
  exprsState: Mut<ExpressionsState>;

  constructor(
    cx: Mut<Checker>,
    state: Mut<BodyState>,
    st: Mut<ContextState>,
    exprsState: Mut<ExpressionsState>,
  ) {
    this.cx = cx;
    this.state = state;
    this.st = st;
    this.exprsState = exprsState;
  }

  // A view of the checker of the body this closure is written in.
  outerChecker(this: Mut<this>): BodyChecker {
    return new BodyChecker(
      this.cx,
      this.state.outer!,
      this.state.outerSt!,
      this.state.outerExprs!,
    );
  }

  // The body being checked.
  f(): Ref<Body> {
    return this.cx.tables.arenas.bodyOf(
      this.cx.tables.arenas.instanceOf(this.state.instanceId).body,
    );
  }

  // The statements of the body being checked.
  private statementsHere(): Ref<Stmt[]> {
    return this.cx.tables.arenas.treeOf(this.f().tree);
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
  inferArgs(
    this: Mut<this>,
    node: Ref<TypeNode>,
    arg: Type,
    names: Ref<Set<string>>,
    bindings: Mut<Map<string, Type>>,
    at: Ref<Span>,
  ): void {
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

  // Whether what a closure is met with giving is a union of several objects, which its returns then
  // give, so none loses fields as the type of an earlier one.
  private givesEither(given: Type): boolean {
    const typing: Ref<Typing> = this.cx.tables.typing;
    const union = typing.recOf(given);
    return (
      union?.kind === "union" &&
      union.members.filter((m) => typing.kindOf(m) === "object").length > 1
    );
  }

  // Reads what the body declares: its return, yield and error types, its receiver, captures and
  // parameters, before its statements are checked.
  /** @throws {CompileError} */
  prepare(this: Mut<this>): void {
    // A closure returns the number type the function type it meets returns, so its literals
    // take that type. An async one gives a Promise, so a number it is met with isn't its type.
    const expected = this.f().closure?.expected;
    const given =
      expected !== undefined
        ? this.cx.tables.typing.rec(expected).returns
        : undefined;
    if (this.f().closure === undefined) {
      const instanceId = this.instance().id;
      const scope = this.cx.instancing().scopeOf(instanceId);
      const signature = cloneSignature(this.f());
      this.state.declared = this.cx.instancing().returnTypeOf(signature, scope);
    } else if (
      this.f().returnType !== undefined &&
      this.f().returnType!.kind === "predicate"
    ) {
      this.state.declared = this.closurePredicate(
        cloneTypeNode(this.f().returnType!),
      );
    } else if (this.f().returnType !== undefined) {
      const written = cloneTypeNode(this.f().returnType!);
      const resolved = this.cx.resolver().resolveType(written);
      // An async closure's `Promise<T>` describes its own result, as a declared function's does.
      this.state.declared =
        this.f().async === true
          ? resolved
          : this.cx.tables.typing.stored(resolved);
    } else if (
      given !== undefined &&
      this.f().async === true &&
      this.f().generator !== true
    ) {
      const promised = this.cx.tables.typing.promiseElement(given);
      this.state.declared =
        promised !== undefined &&
        (isNumeric(promised) ||
          this.cx.tables.typing.isOption(promised) ||
          this.givesEither(promised))
          ? given
          : undefined;
    } else
      this.state.declared =
        given !== undefined &&
        (((isNumeric(given) ||
          (this.f().closure?.givesRefs === true &&
            (given === "string" ||
              given === "boolean" ||
              this.cx.tables.typing.isTuple(given)))) &&
          this.f().async !== true) ||
          this.givesEither(given))
          ? given
          : undefined;
    if (
      this.f().generator === true &&
      this.instance().generator === undefined
    ) {
      const symbol = this.instance().symbol;
      const concrete = this.instance().concrete;
      const name = this.f().name;
      const async = this.f().async === true;
      const generator = this.cx.tables.typing.generatorType(
        name,
        concrete,
        async,
        symbol,
      );
      const made = madeBy(this.cx.tables.typing, generator, symbol);
      this.instance().generator = made;
    }
    this.state.generatorType =
      this.f().generator === true ? this.instance().generator : undefined;
    this.state.generatorName =
      this.f().async === true ? "AsyncGenerator" : "Generator";
    this.state.yielded =
      this.state.generatorType !== undefined &&
      this.state.declared !== undefined
        ? this.cx.tables.typing.generatorElement(
            this.state.declared,
            this.f().async === true,
          )
        : undefined;
    // What `next(x)` sends, which a `yield` whose value is used gives.
    const declaredSends =
      this.state.generatorType !== undefined &&
      this.state.declared !== undefined
        ? this.cx.tables.typing.generatorSends(this.state.declared)
        : undefined;
    this.state.sends = declaredSends;
    const generatorType = this.state.generatorType;
    if (generatorType !== undefined && declaredSends !== undefined) {
      const sends = this.instance().concrete
        ? this.cx.tables.typing.lowerKeepingBrands(declaredSends, true)
        : declaredSends;
      const r = { ...this.cx.tables.typing.rec(generatorType), sends };
      this.cx.tables.typing.setRec(generatorType, r);
    }
    const declaredReturns =
      generatorType !== undefined && this.state.declared !== undefined
        ? this.cx.tables.typing.generatorReturns(this.state.declared)
        : undefined;
    // One yielding or returning an interface gives its one concrete type, read from the body.
    const yieldedTrait = this.state.yielded;
    if (yieldedTrait !== undefined && this.cx.isInterface(yieldedTrait)) {
      this.state.yieldedTrait = yieldedTrait as InterfaceType;
      this.state.yielded = undefined;
    }
    this.state.returnedTrait =
      declaredReturns !== undefined && this.cx.isInterface(declaredReturns)
        ? (declaredReturns as InterfaceType)
        : undefined;
    this.state.returned =
      this.state.returnedTrait === undefined ? declaredReturns : undefined;
    const returnsNow = this.state.returned;
    if (generatorType !== undefined && returnsNow !== undefined) {
      const returns = this.instance().concrete
        ? this.cx.tables.typing.lowerKeepingBrands(returnsNow, true)
        : returnsNow;
      const r = { ...this.cx.tables.typing.rec(generatorType), returns };
      this.cx.tables.typing.setRec(generatorType, r);
    }
    if (
      generatorType !== undefined &&
      this.state.declared !== undefined &&
      this.state.yielded === undefined &&
      this.state.yieldedTrait === undefined
    )
      throw catalogued(
        "E0606",
        this.f().async === true
          ? "check.asyncGeneratorReturnType"
          : "check.generatorReturnType",
        [this.state.generatorName],
        this.f().returnType!.start,
        this.f().returnType!.end,
      );
    this.state.yieldsVoid = this.cx.tables.typing.yieldsVoid(
      this.state.declared,
    );
    if (this.state.generatorType !== undefined) this.state.declared = undefined;
    const yielded = this.state.yielded;
    if (
      yielded !== undefined &&
      this.f().async === true &&
      this.cx.tables.typing.holdsRef(yielded)
    )
      throw unsupported(
        "unsupported.generatorsYieldingReferences",
        this.f().returnType!,
      );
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
      if (gives === undefined)
        throw catalogued(
          "E0305",
          "check.asyncReturnType",
          [],
          this.f().returnType!.start,
          this.f().returnType!.end,
        );
      this.state.declared = gives;
    }
    // A function returning an interface returns its one concrete type, which must satisfy it.
    const returned = this.cx.recOf(this.state.declared);
    this.state.trait =
      returned?.kind === "interface"
        ? (this.state.declared as InterfaceType)
        : undefined;
    this.state.family =
      returned?.kind === "function" && returned.generic !== undefined
        ? (this.state.declared as FunctionType)
        : undefined;
    if (this.state.trait !== undefined || this.state.family !== undefined)
      this.state.declared = undefined;
    this.st.awaitable = new NodeSet<Expr>();
    this.st.yieldable = new NodeSet<Expr>();
    this.state.finalizing = 0;
    this.state.finalizers = [];
    this.state.yields = 0;
    this.state.awaited = [];
    const outerSight =
      this.state.outer !== undefined ? this.state.outer.sight : undefined;
    const sightOf = this.f().bodyId;
    this.state.sight = this.cx.resolver().openSight(sightOf, outerSight);
    this.cx.resolver().setSight(this.state.sight);
    this.state.targets = [];
    this.state.returnSites = [];
    this.state.facts = [];
    this.state.handlers = [];
    this.state.comptimeDepth = 0;
    this.state.floors = [];
    this.state.changed = [];
    this.state.assigned = assignedNames(this.statementsHere());
    this.state.lost = [];
    this.state.ownChanges = [];
    this.state.knownAtSelf = undefined;
    this.state.trusted = new Set<LocalId>();
    this.state.replacedAt = new Map<LocalId, Span>();
    this.state.keepsMember = undefined;
    this.state.written = [];
    this.state.closureAssigned = closureAssigned(this.statementsHere());
    this.state.nestedLent = new Set();
    this.state.closureChanged = new Set();
    this.state.narrowReads = [];
    this.state.numberReads = [];
    this.state.loops = [];
    this.st.changedParams = new Set();
    this.state.assignedParams = new Set();
    this.state.copiedParams = [];
    this.state.depths = new Map<LocalId, usize>();
    this.state.caseOnly = new Set<LocalId>();
    const selfType = this.f().self?.type;
    this.state.unset =
      this.f().self?.constructor === true
        ? new Set([...this.cx.registry().classOf(selfType!).required])
        : new Set<string>();
    this.st.superCall =
      this.f().self?.constructor === true &&
      this.cx.tables.typing.rec(this.f().self!.type).base !== undefined
        ? (
            this.statementsHere().find(
              (s) => !this.cx.tables.prologues.has(s),
            ) as Extract<Stmt, { kind: "expr" }>
          ).expr
        : undefined;
    if (this.st.superCall !== undefined) this.state.unset.add(SUPER);
    this.state.built = false;

    // In a member of a generic class's instance, `this` is the class made from the type
    // parameters as this body sees them, so it reads through their bounds as the definition did.
    const genericName =
      selfType !== undefined
        ? this.cx.tables.typing.rec(selfType).generic?.name
        : undefined;
    let viewed: ClassType | undefined = undefined;
    if (genericName !== undefined) {
      const declared = this.cx.registry().classOf(selfType!).classId;
      const names = this.cx.tables.arenas
        .classNodeOf(declared)
        .typeParams.map((p) => p.name);
      const start = this.f().start;
      let args: Type[] = [];
      for (const name of names) {
        const id = nextId(this.cx.tables.ids);
        const ref: TypeNode = {
          id,
          kind: "ref",
          name,
          args: [],
          start,
          end: start,
        };
        args.push(this.cx.resolver().resolveType(ref));
      }
      const at = { start, end: this.f().end };
      viewed = this.cx
        .genericClasses()
        .classNamed(genericName, args, at, true)!;
    }
    this.state.enclosing =
      this.f().closure !== undefined
        ? selfOf(this.cx.tables.arenas, this.f())
        : undefined;
    const enclosing =
      this.state.enclosing === undefined
        ? undefined
        : { ...this.state.enclosing };
    const own = this.f().self === undefined ? undefined : { ...this.f().self! };
    if (this.f().closure !== undefined)
      this.st.self =
        enclosing !== undefined
          ? { ...enclosing, constructor: false, mutable: false, owned: false }
          : undefined;
    // A method that changes its object from within sees it as a mutating method does.
    else
      this.st.self =
        own !== undefined
          ? {
              ...own,
              type: viewed ?? own.type,
              mutable: own.mutable || own.interior === true,
            }
          : undefined;
    const seen = enclosing ?? own;
    this.st.readsThis =
      seen !== undefined &&
      !seen.mutable &&
      !seen.constructor &&
      seen.owned !== true &&
      seen.interior !== true;
    this.st.owning =
      this.f().closure !== undefined &&
      (this.f().async === true || this.f().closure!.move === true);
    this.st.owner =
      this.f().closure !== undefined
        ? this.closureOwner(this.f())
        : (this.declaredIn(selfType, viewed) ??
          (this.f().owner !== undefined &&
          this.f().owner === this.f().self?.type
            ? this.st.self!.type
            : this.f().owner));
    this.st.syncMain = this.cx.tables.timerMains.hasId(this.f().id);
    this.st.closing = this.f().closure !== undefined;
    this.st.generator = this.f().generator === true;
    this.st.runtime = this.cx.hasAsyncMain();
    this.st.locked =
      this.f().closure?.expected === undefined
        ? undefined
        : this.cx.tables.typing.lockCallbacks.get(this.f().closure!.expected!);
    this.st.sharing =
      this.f().closure?.expected !== undefined &&
      this.cx.tables.typing.sharedCallbacks.has(this.f().closure!.expected!);
    this.st.counting =
      this.f().closure?.expected !== undefined &&
      this.cx.tables.typing.rcCallbacks.has(this.f().closure!.expected!);
    this.st.grouping =
      this.f().closure?.expected !== undefined &&
      this.cx.tables.typing.groupCallbacks.has(this.f().closure!.expected!);
    this.st.async = this.f().async === true;
    this.st.unsafe = this.f().closure?.unsafe === true;
    this.exprsState.unsafeDepth = this.st.unsafe ? 1 : 0;

    // A call leaves out only the last parameters, so none may be required after an optional one.
    const late = this.f().params.find(
      (p, i) =>
        !p.optional &&
        !p.rest &&
        this.f()
          .params.slice(0, i)
          .some((q) => q.optional),
    );
    if (late !== undefined)
      throw catalogued(
        "E0408",
        "check.requiredAfterOptional",
        [],
        late.start,
        late.end,
      );
    const contextual = this.f().closure?.expected;
    // One given to JS throws what it throws: JS gets it as an exception, whatever it is.
    const open =
      contextual !== undefined &&
      (this.cx.tables.typing.openThrows.has(contextual) ||
        this.f().closure!.jsThrows === true);
    this.state.contextual =
      this.f().closure !== undefined &&
      this.f().throws === undefined &&
      this.f().closure!.self === undefined &&
      this.f().async !== true &&
      contextual !== undefined &&
      !open
        ? contextual
        : undefined;
    const fresh: [Expr | Stmt, Type][] = [];
    this.state.inferring =
      this.f().closure !== undefined &&
      this.f().throws === undefined &&
      this.f().closure!.self === undefined &&
      this.state.contextual === undefined
        ? fresh
        : undefined;
    const throwsNode =
      this.f().throws === undefined
        ? undefined
        : cloneTypeNode(this.f().throws!);
    const thrown =
      throwsNode !== undefined
        ? this.cx.resolver().resolveType(throwsNode)
        : this.state.contextual !== undefined
          ? this.cx.tables.typing.rec(this.state.contextual).throws
          : undefined;
    this.state.errorType =
      thrown !== undefined && !this.cx.tables.typing.isNever(thrown)
        ? this.cx.tables.typing.stored(thrown)
        : undefined;
    // What std's async functions await of the futures they are given, they throw as their own.
    if (this.f().async === true && this.f().closure === undefined)
      this.state.errorType = this.futuresThrow(this.state.errorType);
    if (this.state.errorType === "void")
      throw catalogued(
        "E0118",
        "check.throwsVoid",
        [],
        this.f().throws!.start,
        this.f().throws!.end,
      );
    if (
      this.state.errorType !== undefined &&
      this.cx.tables.typing.holdsRef(this.state.errorType)
    )
      throw unsupported(
        "unsupported.errorsHoldingReferences",
        this.f().throws!,
      );
    this.instance().throws = this.state.errorType;
    // Advancing a generator runs its body, so that is what throws, not calling it.
    const errorType = this.state.errorType;
    if (generatorType !== undefined && errorType !== undefined) {
      const throws = this.instance().concrete
        ? this.cx.tables.typing.lower(errorType)
        : errorType;
      const r = { ...this.cx.tables.typing.rec(generatorType), throws };
      this.cx.tables.typing.setRec(generatorType, r);
    }
    if (this.f().closure !== undefined)
      this.state.params = this.closureParams();
    else {
      const checking = this.instance().id;
      const scope = this.cx.instancing().scopeOf(checking);
      this.state.params = this.cx.instancing().paramTypes(checking, scope);
    }
    // An owned parameter is the body's own, as a `let` is; one holding a reference keeps the
    // caller's lifetime, which a new value could outlive.
    const count = this.f().params.length;
    const assigned =
      count > 0 ? freeAssignedNames(this.statementsHere()) : undefined;
    for (let i: usize = 0; i < count; i++) {
      const p = cloneParam(this.f().params[i]!);
      const type = this.state.params[i]!;
      // A group closure's group stays the one it was called with: its tasks' errors are laid
      // out as that group's await throws them.
      this.declare(
        paramName(p),
        type,
        !this.cx.tables.typing.holdsRef(type) && !this.st.grouping,
        true,
        { ...p },
        undefined,
        undefined,
      );
      if (assigned !== undefined && assigned.has(paramName(p))) {
        const id = this.locals().get(p)!;
        this.state.assignedParams.add(id);
      }
      if (i === 0 && p.type === undefined && contextual !== undefined) {
        const reduceInit =
          this.cx.tables.typing.reduceCallbacks.get(contextual);
        if (reduceInit !== undefined) {
          const id = this.locals().get(p)!;
          this.cx.reduceCandidates.set(id, reduceInit);
        }
      }
    }
    this.state.hidden = false;
  }

  // `declared` and what the futures passed to one of std's functions throw, which its signature
  // has no way to say.
  /** @throws {CompileError} */
  private futuresThrow(
    this: Mut<this>,
    declared: Type | undefined,
  ): Type | undefined {
    const f = this.f();
    if (stdModuleAt(this.cx.tables.files, f.start) === undefined)
      return declared;
    let thrown: Type[] = declared !== undefined ? [declared] : [];
    const id = this.instance().id;
    const scope = this.cx.instancing().scopeOf(id);
    for (const p of this.cx.instancing().paramTypes(id, scope)) {
      const r = this.cx.recOf(p);
      const inner =
        r?.kind === "param" && r.concrete !== undefined ? r.concrete : p;
      const error = this.cx.recOf(inner);
      if (error?.kind === "future" && error.throws !== undefined)
        thrown.push(error.throws);
      else if (error?.kind === "param" && error.bound !== undefined) {
        const pt = this.cx.tables.typing.promiseThrows(error.bound);
        if (pt !== undefined) thrown.push(pt);
      } else {
        const pt = this.cx.tables.typing.promiseThrows(inner);
        if (pt !== undefined) thrown.push(pt);
      }
    }
    return thrown.length === 0
      ? undefined
      : this.cx.tables.typing.unionType(thrown);
  }

  // The expression checker, made over this body where it is used.
  exprs(this: Mut<this>): Expressions<BodyChecker> {
    return new Expressions(this);
  }

  // The expression checker's entry points, which its parts re-enter through this context.
  /** @throws {CompileError} */
  adapt(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    return this.exprs().adapt(given, to);
  }

  /** @throws {CompileError} */
  adaptFields(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type): Type {
    return this.exprs().adaptFields(given, type, to);
  }

  /** @throws {CompileError} */
  takesNumber(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    return this.exprs().takesNumber(given, to);
  }

  literalOnly(this: Mut<this>, given: Ref<Expr>, floats: boolean): boolean {
    return this.exprs().literalOnly(given, floats);
  }

  /** @throws {CompileError} */
  expect(this: Mut<this>, given: Ref<Expr>, t: Type): void {
    this.exprs().expect(given, t);
  }

  /** @throws {CompileError} */
  result(this: Mut<this>, given: Ref<Expr>): Type {
    return this.exprs().result(given);
  }

  /** @throws {CompileError} */
  effect(this: Mut<this>, given: Ref<Expr>): void {
    this.exprs().effect(given);
  }

  /** @throws {CompileError} */
  call(this: Mut<this>, given: Ref<Call>): { type: Type; what: string } {
    return this.exprs().call(given);
  }

  /** @throws {CompileError} */
  calleeNow(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    return this.exprs().calleeNow(e);
  }

  /** @throws {CompileError} */
  constKeyed(this: Mut<this>, e: Ref<Expr>): Type {
    return this.exprs().constKeyed(e);
  }

  /** @throws {CompileError} */
  constArg(this: Mut<this>, given: Ref<Expr>): Type {
    return this.exprs().constArg(given);
  }

  /** @throws {CompileError} */
  cGlobal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type {
    return this.exprs().cGlobal(e, writing);
  }

  /** @throws {CompileError} */
  threadLocal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type {
    return this.exprs().threadLocal(e, writing);
  }

  /** @throws {CompileError} */
  readOnlySubarray(this: Mut<this>, e: Ref<Expr>): void {
    this.exprs().readOnlySubarray(e);
  }

  passesJs(this: Mut<this>, from: Type, to: Type): boolean {
    return this.exprs().passesJs(from, to);
  }

  /** @throws {CompileError} */
  iteratorCall(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined {
    return this.exprs().iteratorCall(source, held);
  }

  /** @throws {CompileError} */
  embeddedIterated(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined {
    return this.exprs().embeddedIterated(source, held);
  }

  /** @throws {CompileError} */
  args(
    this: Mut<this>,
    list: Ref<Expr[]>,
    argTypes: Ref<Type[]>,
    target: InstanceId,
    at: Ref<Span>,
  ): void {
    this.exprs().args(list, argTypes, target, at);
  }

  /** @throws {CompileError} */
  coerceAs(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    key: string,
    args: string[],
  ): void {
    this.exprs().coerceAs(a, type, to, key, args);
  }

  /** @throws {CompileError} */
  coerceShown(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    shown: Type,
    key: string,
    args: string[],
  ): void {
    this.exprs().coerceShown(a, type, to, shown, key, args);
  }

  /** @throws {CompileError} */
  value(this: Mut<this>, given: Ref<Expr>): Type {
    return this.exprs().value(given);
  }

  /** @throws {CompileError} */
  keyed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): Expr {
    return this.exprs().keyed(e);
  }

  writesOut(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
  ): boolean {
    return this.exprs().writesOut(e);
  }

  /** @throws {CompileError} */
  knownKey(this: Mut<this>, key: Ref<Expr>): string {
    return this.exprs().knownKey(key);
  }

  /** @throws {CompileError} */
  typeOf(this: Mut<this>, e: Ref<Expr>): Type {
    return this.exprs().typeOf(e);
  }

  /** @throws {CompileError} */
  conditionalValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
  ): Type {
    return this.exprs().conditionalValue(e);
  }

  /** @throws {CompileError} */
  coerce(
    this: Mut<this>,
    given: Ref<Expr>,
    type: Type,
    to: Type,
    message: string,
  ): void {
    this.exprs().coerce(given, type, to, message);
  }

  /** @throws {CompileError} */
  excess(this: Mut<this>, given: Ref<Expr>, to: Type): void {
    this.exprs().excess(given, to);
  }

  place(this: Mut<this>, given: Ref<Expr>): boolean {
    return this.exprs().place(given);
  }

  /** @throws {CompileError} */
  changeable(
    this: Mut<this>,
    given: Ref<Expr>,
    action: string,
    setter: boolean,
  ): void {
    this.exprs().changeable(given, action, setter);
  }

  keptOrRead(this: Mut<this>, given: Ref<Expr>): Type {
    return this.exprs().keptOrRead(given);
  }

  /** @throws {CompileError} */
  exprsChangesThis(
    this: Mut<this>,
    path: string,
    action: string,
    target: Ref<Expr>,
  ): void {
    this.exprs().changesThis(path, action, target);
  }

  /** @throws {CompileError} */
  exprsChangesLocal(
    this: Mut<this>,
    id: LocalId,
    path: string,
    action: string,
    target: Ref<Expr>,
    throughMut: boolean,
  ): void {
    this.exprs().changesLocal(id, path, action, target, throughMut);
  }

  /** @throws {CompileError} */
  operand(this: Mut<this>, e: Ref<Expr>): Type {
    return this.exprs().operand(e);
  }

  /** @throws {CompileError} */
  declares(this: Mut<this>, c: ClassType, name: string): boolean {
    return this.exprs().declares(c, name);
  }

  /** @throws {CompileError} */
  read(this: Mut<this>, e: Ref<Expr>): Type {
    return this.exprs().read(e);
  }

  /** @throws {CompileError} */
  condition(this: Mut<this>, e: Ref<Expr>): void {
    this.exprs().condition(e);
  }

  members(this: Mut<this>): Members {
    return this.cx.members();
  }

  /** @throws {CompileError} */
  enumInstance(
    this: Mut<this>,
    name: string,
    args: Type[],
    at: Ref<Span>,
  ): EnumInstance {
    return this.cx.resolver().enumInstance(name, args, at);
  }

  /** @throws {CompileError} */
  enumMember(
    this: Mut<this>,
    name: string,
    member: string,
  ): LiteralType | undefined {
    return this.cx.enumMember(name, member);
  }

  /** @throws {CompileError} */
  enumMemberNames(this: Mut<this>, name: string): string[] {
    return this.cx.enumMemberNames(name);
  }

  /** @throws {CompileError} */
  construct(
    this: Mut<this>,
    name: string,
    typeArgs: Ref<TypeNode[]>,
    argTypes: Type[],
    at: Ref<Span>,
  ): ClassId | undefined {
    const made = this.cx
      .genericClasses()
      .construct(name, typeArgs, argTypes, at);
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

  hasSelfRecursed(): Span | undefined {
    if (this.state.outer === undefined)
      return this.cx.selfRecursed === undefined
        ? undefined
        : { start: this.cx.selfRecursed.start, end: this.cx.selfRecursed.end };
    return this.state.selfRecursed === undefined
      ? undefined
      : {
          start: this.state.selfRecursed.start,
          end: this.state.selfRecursed.end,
        };
  }

  isSelfRecursed(): boolean {
    return this.state.outer === undefined
      ? this.cx.selfRecursed !== undefined
      : this.state.selfRecursed !== undefined;
  }

  /** @throws {CompileError} */
  resultOf(this: Mut<this>, instanceId: InstanceId, at: Ref<Span & Id>): Type {
    return this.cx.resultOf(instanceId, at);
  }

  /** @throws {CompileError} */
  sourcesOf(
    this: Mut<this>,
    instanceId: InstanceId,
    args: Ref<Expr[]>,
    receiver: Ref<Expr> | undefined,
    at: Ref<Span>,
    lent: Ref<boolean[]>,
  ): Expr[] {
    return this.cx.sourcesOf(instanceId, args, receiver, at, lent);
  }

  /** @throws {CompileError} */
  classOf(this: Mut<this>, t: ClassType): ClassId {
    return this.cx.registry().classOf(t).classId;
  }

  /** @throws {CompileError} */
  instanceOf(
    this: Mut<this>,
    f: BodyId,
    bindings: Map<string, Type> | undefined,
  ): InstanceId {
    const sig = cloneSignature(this.cx.tables.arenas.bodyOf(f));
    return this.cx.instancing().instanceOf(sig, bindings).id;
  }

  /** @throws {CompileError} */
  instantiate(
    this: Mut<this>,
    f: BodyId,
    typeArgs: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    argTypes: Type[],
    at: Ref<Span & Id>,
    newTarget?: ClassType,
  ): InstanceId {
    const sig = cloneSignature(this.cx.tables.arenas.bodyOf(f));
    const owner = this.st.owner;
    let based: Type[] | undefined = undefined;
    const self = this.st.self?.type;
    if (owner !== undefined && owner !== self)
      for (let i: usize = 0; i < args.length && i < argTypes.length; i++)
        if (
          basePart(
            this.cx.tables.typing,
            owner,
            self,
            isNamed(args[i]!),
            argTypes[i],
            owner,
          ) !== undefined
        ) {
          based ??= argTypes.slice();
          based![i] = owner;
        }
    if (based === undefined)
      return this.cx
        .instancing()
        .instantiate(sig, typeArgs, args, argTypes, at, newTarget).id;
    try {
      return this.cx
        .instancing()
        .instantiate(sig, typeArgs, args, argTypes, at, newTarget).id;
    } catch (err) {
      // What a class's own copy of a base's method lends may be known only as the base.
      if (!(err instanceof CompileError) || err.code !== "E0104") throw err;
      return this.cx
        .instancing()
        .instantiate(sig, typeArgs, args, based, at, newTarget).id;
    }
  }

  /** @throws {CompileError} */
  paramTypes(this: Mut<this>, instanceId: InstanceId): Type[] {
    return this.cx.instancing().paramTypes(instanceId);
  }

  names(this: Mut<this>, at: usize): string[] {
    return [
      ...this.inScope(),
      ...this.cx.reached(
        [...this.cx.byName.keys()].map((n) => n.replace(/^const /, "")),
        at,
      ),
    ];
  }

  classNames(at: usize): string[] {
    return this.cx.reached(
      [...this.cx.classes.keys(), ...this.cx.templates.keys()],
      at,
    );
  }

  /** @throws {CompileError} */
  askedFor(this: Mut<this>): Note[] {
    return this.cx.instancing().askedFor(this.state.instanceId);
  }

  /** @throws {CompileError} */
  asWritten(this: Mut<this>) {
    this.cx.asWritten(this.state.instanceId);
  }

  /** @throws {CompileError} */
  checksWritten(this: Mut<this>): boolean {
    return this.cx.checksWritten(this.state.instanceId);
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

  told(this: Mut<this>): Mut<Told> {
    return this.instance().told;
  }

  markUnreached(this: Mut<this>, s: Ref<Stmt>): void {
    let inst = this.instance();
    if (inst.unreached !== undefined) inst.unreached.add(cloneStmt(s));
    else {
      let made = new NodeSet<Stmt>();
      made.add(cloneStmt(s));
      inst.unreached = made;
    }
  }

  recordIterator(this: Mut<this>, s: Ref<Stmt>, call: Expr): void {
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
  block(
    this: Mut<this>,
    arm: Ref<Extract<Stmt, { kind: "block" }>>,
    wanted: boolean,
  ): [Expr, Type][] {
    const gives: [Expr, Type][] = [];
    this.enterTarget({
      stmt: standIn(arm),
      kind: "arm" as const,
      wanted,
      gives,
    });
    this.statement(arm);
    const done = this.leaveTarget();
    if (
      wanted &&
      !alwaysReturns(
        arm.body,
        this.cx.broken,
        this.cx.continued,
        this.cx.exhaustive,
      )
    ) {
      throw catalogued(
        "E0601",
        "check.armReachesEnd",
        [],
        arm.end - 1,
        arm.end,
      );
    }
    return done.gives!;
  }

  /** @throws {CompileError} */
  private checkContracts(this: Mut<this>, gives: Type): void {
    const bodyId = this.instance().body;
    const count =
      this.cx.tables.arenas.bodyOf(bodyId).contracts === undefined
        ? (0 as usize)
        : this.cx.tables.arenas.bodyOf(bodyId).contracts!.length;
    if (count === 0) return;
    let updated: ContractClause[] = [];
    for (let i: usize = 0; i < count; i++) {
      const kind = this.cx.tables.arenas.bodyOf(bodyId).contracts![i]!.kind;
      const exprCopy = cloneExpr(
        this.cx.tables.arenas.bodyOf(bodyId).contracts![i]!.expr,
      );
      const start = this.cx.tables.arenas.bodyOf(bodyId).contracts![i]!.start;
      const end = this.cx.tables.arenas.bodyOf(bodyId).contracts![i]!.end;
      if (kind === "ensures") {
        this.pushScope(new Map<string, LocalId>());
        const prevEnsures = this.st.inEnsures;
        this.st.inEnsures = true;
        try {
          if (gives !== "void" && !this.cx.tables.typing.isNever(gives)) {
            const existing = this.instance().resultLocal;
            if (existing !== undefined) {
              this.innerScope().set("result", existing);
            } else {
              const synth: Expr = {
                id: nextId(this.cx.tables.ids),
                kind: "ident",
                name: "result",
                start,
                end,
              };
              const resLocal = this.bind("result", gives, synth);
              this.instance().resultLocal = resLocal;
            }
          }
          const t = this.exprs().read(exprCopy);
          if (t !== "boolean")
            throw catalogued(
              "E0102",
              "check.contractBoolean",
              [kind, this.cx.tables.typing.show(t)],
              exprCopy.start,
              exprCopy.end,
            );
          updated.push({
            kind,
            expr: rebuiltExpr(exprCopy, this.cx.tables.rewrites),
            start,
            end,
          });
        } finally {
          this.st.inEnsures = prevEnsures;
          this.popScope();
        }
      } else {
        const t = this.exprs().read(exprCopy);
        if (t !== "boolean")
          throw catalogued(
            "E0102",
            "check.contractBoolean",
            [kind, this.cx.tables.typing.show(t)],
            exprCopy.start,
            exprCopy.end,
          );
        updated.push({
          kind,
          expr: rebuiltExpr(exprCopy, this.cx.tables.rewrites),
          start,
          end,
        });
      }
    }
    this.cx.tables.arenas.bodyMut(bodyId).contracts = updated;
  }

  /** @throws {CompileError} */
  bind(this: Mut<this>, name: string, type: Type, node: Ref<Expr>): LocalId {
    this.declare(
      name,
      type,
      false,
      false,
      cloneExpr(node),
      undefined,
      undefined,
    );
    return this.locals().get(node)!;
  }

  /** @throws {CompileError} */
  alias(this: Mut<this>, name: string, type: Type, node: Ref<Expr>): void {
    const local = this.innerScope().get(name);
    if (local === undefined)
      throw catalogued(
        "E0607",
        "check.alternativeUnbound",
        [name],
        node.start,
        node.end,
      );
    const first = this.cx.localOf(local).type;
    if (first !== type) {
      throw catalogued(
        "E0607",
        "check.alternativeType",
        [
          name,
          this.cx.tables.typing.show(type),
          this.cx.tables.typing.show(first),
        ],
        node.start,
        node.end,
      );
    }
    this.cx.tables.declarations.add(node.id);
    this.locals().set(cloneExpr(node), local);
  }

  captured(lId: LocalId): boolean {
    return this.capturesHas(lId);
  }

  private capturesHas(l: LocalId): boolean {
    return this.held().captures !== undefined && this.held().captures!.has(l);
  }

  // The binding outside a closure that one of its locals captures.
  outsideOf(l: LocalId): LocalId | "this" | undefined {
    return this.held().captures !== undefined
      ? this.held().captures!.get(l)
      : undefined;
  }

  // The variable a binding of this body, or of one around it, stands for, where it is declared.
  originOf(this: Mut<this>, l: LocalId): LocalId {
    const out = this.outsideOf(l);
    const next = out === undefined || out === "this" ? l : out;
    return this.state.outer === undefined
      ? next
      : this.outerChecker().originOf(next);
  }

  /** @throws {CompileError} */
  notesChange(
    this: Mut<this>,
    l: LocalId,
    assigns: boolean,
    at: Ref<Expr>,
  ): void {
    const held = this.outsideOf(l);
    if (held !== undefined) {
      let inst = this.instance();
      if (assigns) {
        if (inst.assigned === undefined) inst.assigned = new Set<LocalId>();
        if (inst.assigned !== undefined) inst.assigned.add(l);
      } else {
        if (inst.mutated === undefined) inst.mutated = new Set<LocalId>();
        if (inst.mutated !== undefined) inst.mutated.add(l);
      }
    }
    // What a closure moved into itself changes stays in it.
    if (
      held !== undefined &&
      held !== "this" &&
      this.state.outer !== undefined &&
      !this.f().closure!.move
    )
      this.outerChecker().notesChange(held, assigns, at);
    if (assigns || this.state.copiedEarly.length === 0) return;
    const of = this.originOf(l);
    const lost = this.state.copiedEarly.find(
      (c) => c.of === of && c.start <= at.start && at.end <= c.end,
    );
    if (lost !== undefined)
      throw catalogued(
        "E0203",
        "expr.pauseReplacesAndChanges",
        [lost.name, lost.pause],
        at.start,
        at.end,
      );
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
  resolveWith(
    this: Mut<this>,
    t: Ref<TypeNode>,
    scope: Map<string, Type>,
  ): Type {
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
  typeHere(this: Mut<this>, t: Type): Type {
    return this.cx.resolver().typeHere(t);
  }

  /** @throws {CompileError} */
  implicitOf(this: Mut<this>, fId: BodyId): Map<usize, Bound> {
    return this.cx.instancing().implicitOf(fId);
  }

  /** @throws {CompileError} */
  writtenParamType(this: Mut<this>, f: BodyId, i: usize): Type {
    return this.cx.paramTypeIn(f, new Map<string, Type>(), i);
  }

  /** @throws {CompileError} */
  callbackType(
    this: Mut<this>,
    fId: BodyId,
    typeArgs: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    argTypes: (Type | undefined)[],
    i: usize,
    at: Ref<Span>,
  ): CallbackType | undefined {
    const f = cloneSignature(this.cx.tables.arenas.bodyOf(fId));
    return this.cx
      .instancing()
      .callbackType(f, typeArgs, args, argTypes, i, at);
  }

  /** @throws {CompileError} */
  constructs(
    this: Mut<this>,
    fId: BodyId,
    args: Ref<Expr[]>,
    argTypes: Type[],
  ): void {
    const f = cloneSignature(this.cx.tables.arenas.bodyOf(fId));
    this.cx.instancing().constructs(f, args, argTypes);
  }

  // A candidate meeting another numeric type demands it, for the next pass.
  // A closure's capture stands for the variable it captures. The first demand decides,
  // and a different one is the usual mismatch once it applies.
  infer(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    if (!isNumeric(to) || to === "i64") return false;
    const local = this.originLocal(e);
    if (local === undefined) return false;
    const s = this.cx.candidates.get(local);
    if (s !== undefined && s.init !== undefined) {
      if (isFloat(to) && !this.exprs().literalOnly(s.init, true)) return false;
      if (this.cx.demands.has(s)) return this.cx.demands.get(s) === to;
      this.cx.demands.set(s, to);
      this.cx.demanded++;
      return true;
    }
    const reduceInit = this.cx.reduceCandidates.get(local);
    if (reduceInit !== undefined && isFloat(to))
      return this.demandReduce(reduceInit, to);
    return false;
  }

  // Whether `e` names an open whole-number literal variable or `reduce` accumulator.
  isCandidate(this: Mut<this>, e: Ref<Expr>): boolean {
    const local = this.originLocal(e);
    if (local === undefined) return false;
    const s = this.cx.candidates.get(local);
    if (s !== undefined && s.init !== undefined) return true;
    return this.cx.reduceCandidates.has(local);
  }

  // The float type demanded for a `reduce` or `reduceRight` whole-number literal initial value.
  reduceDemand(this: Mut<this>, e: Ref<Expr>): Numeric | undefined {
    return this.cx.reduceDemands.get(e.id);
  }

  // Demands a float type for a `reduce` or `reduceRight` whole-number literal initial value.
  demandReduce(this: Mut<this>, initId: usize, to: Numeric): boolean {
    if (this.cx.reduceDemands.has(initId))
      return this.cx.reduceDemands.get(initId) === to;
    this.cx.reduceDemands.set(initId, to);
    this.cx.demanded++;
    return true;
  }

  // The local `e` names, following closure captures back to the variable they stand for.
  private originLocal(this: Mut<this>, e: Ref<Expr>): LocalId | undefined {
    let local = e.kind === "ident" ? this.locals().get(e) : undefined;
    let at: InstanceId | undefined = this.state.instanceId;
    while (local !== undefined && at !== undefined) {
      const from = capturedFrom(this.cx.tables.arenas, at, local);
      if (from === undefined) break;
      local = from === "this" ? undefined : from;
      at = parentOf(this.cx.tables.arenas, at);
    }
    return local;
  }

  // The declaration of the variable `e` names, or of the one a closure's capture stands for,
  // while its type may still change.
  private candidateOf(this: Mut<this>, e: Ref<Expr>): Declarator | undefined {
    const local = this.originLocal(e);
    return local !== undefined ? this.cx.candidates.get(local) : undefined;
  }

  // A `let` declared with neither a type nor a value: whether `e` names one no assignment has
  // given a type yet, and the type its first assignment gave it once one has.
  untyped(
    this: Mut<this>,
    e: Ref<Expr>,
  ): { waiting: boolean; type: Type | undefined } | undefined {
    const s = this.candidateOf(e);
    if (s === undefined || s.init !== undefined) return undefined;
    const type = this.cx.firstTypes.get(s.id);
    return { waiting: type === undefined, type };
  }

  // The first value assigned to a `let` with neither a type nor a value gives its type, for the
  // next pass, as `infer` does.
  typedFirst(this: Mut<this>, e: Ref<Expr>, to: Type): void {
    const s = this.candidateOf(e)!;
    if (to === "never") return;
    const prev = this.cx.firstTypes.get(s.id);
    if (prev !== undefined) {
      if (
        s.target.kind !== "ident" ||
        !s.target.name.startsWith("choice ") ||
        this.cx.tables.typing.fits(to, prev)
      )
        return;
      const joined = this.cx.tables.typing.fits(prev, to)
        ? to
        : this.cx.tables.typing.unionType([prev, to]);
      this.cx.firstTypes.set(s.id, joined);
      this.cx.demanded++;
      this.cx.typedLate = true;
      return;
    }
    this.cx.firstTypes.set(s.id, to);
    this.cx.demanded++;
    this.cx.typedLate = true;
  }

  // A closure's change to what it captures, which a call of it could make at any time, so all
  // that was known of the root's fields is forgotten.
  /** @throws {CompileError} */
  changesLocal(
    this: Mut<this>,
    lId: LocalId,
    path: string,
    action: string,
    target: Ref<Expr>,
    throughMut: boolean,
  ): void {
    this.state.closureChanged.add(String(lId));
    this.changesPath(lId, "", action, target);
    this.exprs().changesLocal(lId, path, action, target, throughMut);
  }

  /** @throws {CompileError} */
  changesThis(
    this: Mut<this>,
    path: string,
    action: string,
    target: Ref<Expr>,
  ): void {
    this.state.closureChanged.add("this");
    this.changesPath("this", "", action, target);
    this.exprs().changesThis(path, action, target);
  }

  // A statement of the body itself, where a constructor's field assignments and its `super`
  // call are tracked.
  /** @throws {CompileError} */
  topStatement(this: Mut<this>, s: Ref<Stmt>): Facts | undefined {
    // `Object.assign(this, { ... })` sets fields as its assignments, one at a time, would.
    if (this.state.unset.size > 0) {
      const writes = this.control().thisAssigns(s);
      if (writes !== undefined) {
        let after: Facts | undefined = undefined;
        for (const inner of writes!) after = this.topStatement(inner);
        return after;
      }
    }
    const assigned =
      this.state.unset.size > 0 ? this.fieldAssignment(s) : undefined;
    this.state.exempt = assigned?.object.id;
    const selfType = this.f().self?.type;
    this.state.hidden =
      this.f().self?.constructor === true &&
      this.cx.registry().classOf(selfType!).initializers.has(s);
    const after = this.statement(s);
    this.state.exempt = undefined;
    this.state.hidden = false;
    if (assigned !== undefined) this.state.unset.delete(assigned.name);
    if (s.kind === "expr" && s.expr === this.st.superCall)
      this.state.unset.delete(SUPER);
    if (
      assigned !== undefined ||
      (s.kind === "expr" && s.expr === this.st.superCall)
    )
      this.state.built = true;
    return after;
  }

  // A closure that never gives a value, as one that only throws, gives what the function type it is
  // given as returns, or its Promise gives, as TypeScript's 'never' fits any return type.
  private neverGives(this: Mut<this>): Type | undefined {
    const expected = this.f().closure?.expected;
    if (
      expected === undefined ||
      this.cx.tables.typing.rec(expected).generic !== undefined
    )
      return undefined;
    if (
      !alwaysReturns(
        this.statementsHere(),
        this.cx.broken,
        this.cx.continued,
        this.cx.exhaustive,
      )
    )
      return undefined;
    const returns = this.cx.tables.typing.rec(expected).returns;
    const gives =
      this.state.future !== undefined
        ? this.cx.tables.typing.promiseElement(returns)
        : returns;
    // What a call is still inferring stays the closure's to decide.
    return gives === undefined ||
      this.cx.tables.typing.holdsPart(
        gives,
        (u) => this.cx.tables.typing.kindOf(u) === "param",
      )
      ? undefined
      : gives;
  }

  /** @throws {CompileError} */
  check(this: Mut<this>) {
    const top = this.statementsHere().slice();
    // Named apart from the body, as the bodies sharing these statements share their edited list.
    this.statements(0, "top", top, true);
    if (!this.state.stopped) this.exprs().finish();
    const selfRecursed = this.hasSelfRecursed();
    if (selfRecursed !== undefined) {
      if (this.state.returnSites.length === 0) {
        if (top.some((s) => givesValue(s))) {
          throw catalogued(
            "E0104",
            this.state.outer === undefined
              ? "check.recursiveReturnType"
              : "check.selfCallReturnType",
            [this.f().name],
            selfRecursed.start,
            selfRecursed.end,
          );
        }
        this.state.inferred = "void";
      } else {
        this.control().resolveInferredReturn();
      }
      const guessed: Type = this.state.inferred ?? "void";
      this.cx.recursiveReturns.set(this.state.instanceId, guessed);
      if (this.state.outer === undefined) {
        this.cx.demanded++;
        this.cx.misled = true;
      }
      return;
    }
    // The body's tree stays as written for the pass that takes this one's place.
    if (
      this.state.outer === undefined &&
      (this.cx.demanded > 0 || this.cx.suspects.length > 0)
    )
      return;
    const stale = this.state.stopped
      ? undefined
      : this.state.copiedParams.find((c) =>
          this.st.changedParams.has(c.local.localId),
        );
    if (stale !== undefined)
      throw catalogued(
        "E0210",
        "check.asyncNestedCopy",
        [stale.nested, stale.local.name],
        stale.at.start,
        stale.at.end,
      );
    // An inferred error is every one the body lets out, widened as a `let` is, except in an arrow
    // made to call a declared function, which throws what that function declares.
    let inferring: [Expr | Stmt, Type][] =
      !this.state.stopped && this.state.inferring !== undefined
        ? this.state.inferring.splice(0)
        : [];
    if (inferring.length > 0) {
      const made = this.f().closure?.made === true;
      let widened: Type[] = [];
      for (const [, t] of inferring)
        widened.push(made ? t : this.cx.tables.typing.widenLet(t));
      const errorType = this.cx.tables.typing.unionType(widened);
      this.state.errorType = errorType;
      while (inferring.length > 0) {
        const [at, from] = inferring.shift()!;
        this.raised(at, { from, to: errorType });
      }
      this.instance().throws = errorType;
    }
    if (!this.state.stopped && this.state.unset.size > 0) {
      const selfType = this.f().self!.type;
      const missing = this.cx
        .registry()
        .classOf(selfType)
        .fields.find((d) => this.state.unset.has(d.name))!;
      throw catalogued(
        "E0703",
        "check.fieldUnassigned",
        [shownName(missing.name)],
        missing.start,
        missing.end,
      );
    }
    const generatorType = this.state.stopped
      ? undefined
      : this.state.generatorType;
    if (generatorType !== undefined) {
      const yielded = this.state.yielded;
      const trait = this.state.yieldedTrait;
      if (yielded === undefined)
        throw catalogued(
          "E0606",
          trait === undefined
            ? "check.generatorNeverYields"
            : "check.generatorNeverYieldsOne",
          [
            trait === undefined
              ? this.state.generatorName
              : this.cx.tables.typing.show(trait),
          ],
          this.returnSpan().start,
          this.returnSpan().end,
        );
      const layConcrete = this.instance().concrete;
      let r = { ...this.cx.tables.typing.rec(generatorType) };
      r.yields = this.instance().concrete
        ? this.cx.tables.typing.lowerKeepingBrands(yielded, true)
        : yielded;
      const returns = this.state.returnedTrait;
      // One whose body never ends returns no value, but a caller's code may still use one: it is
      // a 'Dyn', which has the interface, or `never` for a type 'Dyn' can't hold.
      const returned: Type =
        this.state.returned ??
        (returns === undefined ||
        this.cx.tables.typing.promiseElement(returns) !== undefined ||
        this.cx.tables.typing.generatorElement(returns) !== undefined
          ? "never"
          : this.cx.tables.typing.dynType(returns));
      if (returns !== undefined)
        r.returns = this.instance().concrete
          ? this.cx.tables.typing.lowerKeepingBrands(returned, true)
          : returned;
      r.params = this.f().params.map((p, i): Field => ({
        name: paramName(p),
        type: this.state.params[i as usize]!,
      }));
      for (let k: usize = 0; k < r.params.length; k++)
        r.params[k]!.type = this.laidOut(layConcrete, r.params[k]!.type);
      // A generator method's frame holds its object, as an async method's future does.
      const receiver =
        this.f().self === undefined ? undefined : { ...this.f().self! };
      if (receiver !== undefined && !receiver.constructor)
        r.params.unshift(
          receiverField(this.cx.tables.typing, receiver, layConcrete),
        );
      this.cx.tables.typing.setRec(generatorType, r);
    }
    this.control().resolveInferredReturn();
    const gives =
      this.state.declared ?? this.state.inferred ?? this.neverGives() ?? "void";
    this.checkContracts(gives);
    const seeded = this.cx.recursiveReturns.get(this.state.instanceId);
    if (seeded !== undefined && gives !== seeded) {
      if (this.state.outer === undefined) {
        if (this.cx.recursivePasses >= 4) {
          const at = this.returnSpan();
          throw catalogued(
            "E0104",
            "check.recursiveReturnType",
            [this.f().name],
            at.start,
            at.end,
          );
        }
        this.cx.recursivePasses++;
        this.cx.recursiveReturns.set(this.state.instanceId, gives);
        this.cx.demanded++;
        this.cx.misled = true;
        return;
      }
      this.cx.recursiveReturns.set(this.state.instanceId, gives);
      return;
    }
    if (this.state.declared === undefined) this.givesNarrowed(gives);
    const future = this.state.stopped ? undefined : this.state.future;
    if (future !== undefined) {
      if (this.cx.tables.typing.holdsRef(gives))
        throw unsupported(
          "unsupported.asyncFunctionsGivingReferences",
          this.returnSpan(),
        );
      const layConcrete = this.instance().concrete;
      // An inferred result widens as a `let` does: an async `return "x"` gives a string.
      const given =
        this.f().returnType !== undefined
          ? gives
          : this.cx.tables.typing.widenLet(gives);
      let r = { ...this.cx.tables.typing.rec(future) };
      r.gives = this.instance().concrete
        ? this.cx.tables.typing.lowerKeepingBrands(given, true)
        : given;
      const errorType = this.state.errorType;
      r.throws =
        errorType === undefined
          ? undefined
          : this.laidOut(layConcrete, errorType);
      r.params = this.f().params.map((p, i): Field => ({
        name: paramName(p),
        type: this.state.params[i as usize]!,
      }));
      for (let k: usize = 0; k < r.params.length; k++)
        r.params[k]!.type = this.laidOut(layConcrete, r.params[k]!.type);
      // An async method's future holds its object: borrowed, or owned under `Own<this>`.
      const receiver =
        this.f().self === undefined ? undefined : { ...this.f().self! };
      if (receiver !== undefined && !receiver.constructor)
        r.params.unshift(
          receiverField(this.cx.tables.typing, receiver, layConcrete),
        );
      this.cx.tables.typing.setRec(future, r);
    }
    const type: Type =
      generatorType !== undefined
        ? generatorType
        : future !== undefined
          ? future
          : gives;
    // What its statements that failed hold is unknown, so nothing more is read from them.
    if (
      this.state.stopped ||
      (this.state.outer === undefined && this.cx.bodyErrors.length > 0)
    ) {
      if (
        this.state.gaveNone !== undefined &&
        this.state.declared === undefined &&
        this.cx.bodyErrors.length === 0
      )
        throw this.state.gaveNone!.clone();
      this.replacesTrusted();
      this.instance().returns = type;
      if (this.state.outer !== undefined || this.cx.bodyErrors.length === 0)
        this.cx.done.add(this.state.instanceId);
      this.cx.inProgress.delete(this.state.instanceId);
      return;
    }
    // A Promise given out of a lock's callback would use its borrow of the locked value after the
    // lock is released: the borrow would be held across the await that runs it.
    const locked = this.st.locked;
    if (
      locked !== undefined &&
      this.cx.tables.typing.kindOf(type) === "future" &&
      this.cx.tables.typing.holdsRef(type)
    ) {
      const at = this.returnSpan(true);
      throw catalogued(
        "E0304",
        this.st.counting
          ? "check.updatePromiseCounted"
          : "check.updatePromiseLocked",
        [locked],
        at.start,
        at.end,
      );
    }
    if (
      this.f().closure !== undefined &&
      this.f().closure!.givesRefs !== true &&
      this.cx.tables.typing.holdsRef(type)
    )
      throw unsupported(
        "unsupported.closuresReturningReferences",
        this.returnSpan(true),
      );
    if (this.f().closure === undefined) this.cx.lifetimes(this.f());
    // A returned value holding references may point into any parameter, or `this`.
    let everything: Origin[] = [];
    for (let i: usize = 0; i < this.f().params.length; i++) everything.push(i);
    if (this.f().self !== undefined && this.f().self!.owned !== true)
      everything.push("this");
    const ref = this.cx.isRef(type)
      ? type
      : this.cx.tables.typing.optionRef(type);
    const signature = cloneSignature(this.f());
    const params = this.state.params.slice();
    // An array method's callback may give back any of what it is handed.
    const origins: Origin[] =
      this.f().closure !== undefined && this.f().closure!.givesRefs === true
        ? everything
        : ref !== undefined
          ? this.cx.originsOf(signature, params, ref)
          : this.cx.tables.typing.holdsRef(type)
            ? (this.cx.heldOrigins(signature) ?? everything)
            : [];
    if (
      (this.state.generatorType === undefined
        ? gives !== "void"
        : this.state.returned !== undefined ||
          this.state.returnedTrait !== undefined) &&
      !alwaysReturns(
        this.statementsHere(),
        this.cx.broken,
        this.cx.continued,
        this.cx.exhaustive,
      )
    ) {
      const at = this.returnSpan();
      throw catalogued(
        "E0601",
        "check.notAllPathsReturn",
        [],
        at.start,
        at.end,
      );
    }
    // A pass that made a demand is thrown away, so the tree stays as written for the next one: put
    // in place, what replaces an await in a closure would name a constant only this pass declared.
    if (this.cx.demanded > 0 && this.f().closure === undefined) return;
    // From here on the body is read as a plain tree, its replacements in place. They are put in
    // place once, by the first check of the body to finish; an instance whose check replaces
    // more after that reads a copy of its own, and the body's tree is never written again.
    const bodyId = this.f().bodyId;
    const tree = this.f().tree;
    if (this.f().paramsRebuilt !== true) {
      let body = this.cx.tables.arenas.bodyMut(bodyId);
      body.paramsRebuilt = true;
      let written = body.params.splice(0);
      while (written.length > 0)
        body.params.push(
          rebuiltParam(written.shift()!, this.cx.tables.rewrites),
        );
    }
    if (this.cx.tables.rewrites.lowered(tree)) this.lowerApart(bodyId);
    else {
      const edited = this.cx.tables.rewrites.listIn(tree, 0, "top");
      if (edited !== undefined) this.cx.tables.arenas.setTree(tree, edited);
      let statements = this.cx.tables.arenas.treeMut(tree);
      this.cx.tables.rewrites.startRebuild(tree);
      rebuiltStmts(statements, this.cx.tables.rewrites);
      this.cx.tables.rewrites.refresh(statements);
      this.cx.tables.rewrites.endRebuild();
    }
    this.sourcesRebuilt();
    this.numbersRead();
    // A method this body calls on an object holding references is checked first, so the move
    // check knows whether it keeps what it is lent.
    const caller = this.instance().id;
    const targets = [...this.instance().calls.values()];
    for (const target of targets) this.cx.keepsKnown(target, caller);
    const selfRefMethod =
      this.f().self !== undefined &&
      (this.f().self!.mutable || this.f().self!.constructor === true) &&
      this.cx.tables.typing.holdsRef(this.f().self!.type);
    const canDefer =
      this.cx.parallelMoves &&
      this.instance().concrete &&
      this.f().closure === undefined &&
      this.instance().captures === undefined &&
      this.state.knownAtSelf === undefined &&
      this.state.future === undefined &&
      this.state.generatorType === undefined &&
      this.f().comptime === undefined &&
      !this.cx.macroBodies.has(this.f().bodyId) &&
      !this.cx.macros &&
      this.f().signature !== true &&
      !selfRefMethod &&
      this.instance().keepsAssumedBy === undefined &&
      !this.cx.verifyLent &&
      this.cx.demanded === 0 &&
      !this.cx.misled &&
      this.cx.suspects.length === 0 &&
      this.cx.doubted.length === 0 &&
      this.cx.bodyErrors.length === 0 &&
      !this.cx.definingGeneric &&
      this.f().js === undefined;
    if (canDefer) {
      this.replacesTrusted();
      // A class's own `clone()` replaces the compiler's copy, so it has to make one.
      const selfType = this.st.self?.type;
      if (
        selfType !== undefined &&
        this.cx.registry().classOf(selfType).methods.get("clone") ===
          this.f().bodyId &&
        (this.f().params.length > 0 || type !== selfType)
      ) {
        throw catalogued(
          "E0213",
          "check.cloneMethod",
          [this.cx.tables.typing.show(selfType)],
          this.f().start,
          this.f().end,
        );
      }
      this.instance().returns =
        this.f().comptime === "const" && future !== undefined ? gives : type;
      const deferredId = this.instance().id;
      const deferredReturns = this.instance().returns;
      const topFuncBody = this.cx.checkingTopFunc
        ? this.f().bodyId
        : undefined;
      this.cx.views.set(deferredId, deferredReturns);
      this.cx.deferredMoveIds.add(deferredId);
      this.cx.deferredMoves.push({
        instanceId: deferredId,
        origins: origins.slice(),
        fromPending: this.cx.checkingPending,
        topFuncBody,
      });
      this.cx.done.add(this.state.instanceId);
      this.cx.inProgress.delete(this.state.instanceId);
      return;
    }
    let moved = this.movesChecked(origins.slice());
    const assumed = this.instance().keepsAssumedBy === undefined ? undefined : this.instance().keepsAssumedBy.clone();
    if (moved.keeps && assumed !== undefined) {
      // A body calling itself took itself to keep nothing; since it keeps, its calls are checked
      // again as calls that keep.
      if (assumed.size === 1 && assumed.has(this.instance().id)) {
        this.instance().keeps = true;
        this.instance().keepsAssumedBy = undefined;
        moved = this.movesChecked(origins.slice());
      } else {
        throw catalogued(
          "E0209",
          "check.keepsLent",
          [this.f().name],
          this.f().start,
          this.f().end,
        );
      }
    }
    // A nested function calling itself was checked before what it lends on was known.
    if (this.lendsOn(moved.lentOn) && this.f().closure?.self !== undefined)
      moved = this.movesChecked(origins);
    this.changesKnown(moved.lentOn);
    this.replacesTrusted();
    mergeMoveSessionLogs(this.cx.tables, moved);
    const doneId = this.instance().id;
    applyMoveFields(this.cx.tables, doneId, moved);
    // A class's own `clone()` replaces the compiler's copy, so it has to make one.
    const selfType = this.st.self?.type;
    if (
      selfType !== undefined &&
      this.cx.registry().classOf(selfType).methods.get("clone") ===
        this.f().bodyId &&
      (this.f().params.length > 0 || type !== selfType)
    ) {
      throw catalogued(
        "E0213",
        "check.cloneMethod",
        [this.cx.tables.typing.show(selfType)],
        this.f().start,
        this.f().end,
      );
    }
    // A const that awaits is made at start-up, holding what its body gives once awaited.
    this.instance().returns =
      this.f().comptime === "const" && future !== undefined ? gives : type;
    const lowered = this.instance().id;
    if (this.instance().concrete) this.cx.lowerTables(lowered);
    const framed = this.state.generatorType;
    if (framed !== undefined) {
      const r = this.cx.tables.typing.rec(framed);
      if (moved.readsLate !== undefined && r.kind === "generator")
        this.cx.tables.typing.setRec(framed, {
          ...r,
          readsLate: moved.readsLate,
        });
      frameOf(this.cx.tables, this.state.instanceId, framed);
    }
    const futureFramed = this.state.future;
    if (futureFramed !== undefined)
      frameOf(this.cx.tables, this.state.instanceId, futureFramed);
    this.cx.done.add(this.state.instanceId);
    this.cx.inProgress.delete(this.state.instanceId);
  }

  // The scopes this body's bindings are declared in, innermost last. Every type written from here
  // on, in annotations, casts and closures, sees their names; only a type written inside the body
  // does, as one written elsewhere is resolved here only because the body needed it.
  private scopeList(): Ref<Map<string, LocalId>[]> {
    return this.cx.resolverState.sights[this.state.sight]!.scopes;
  }

  pushScope(this: Mut<this>, scope: Map<string, LocalId>): void {
    this.cx.resolverState.sights[this.state.sight]!.scopes.push(scope);
  }

  popScope(this: Mut<this>): void {
    this.cx.resolverState.sights[this.state.sight]!.scopes.pop();
  }

  standing(this: Mut<this>): Standing {
    return {
      facts: this.state.facts.length,
      targets: this.state.targets.length,
      handlers: this.state.handlers.length,
      floors: this.state.floors.length,
      loops: this.state.loops.length,
      matching: this.st.matching.length,
      scopes: this.scopeList().length,
      finalizing: this.state.finalizing,
      finalizers: this.state.finalizers.length,
      comptimeDepth: this.state.comptimeDepth,
      unsafeDepth: this.exprsState.unsafeDepth,
    };
  }

  recordBodyError(this: Mut<this>, e: Ref<CompileError>): boolean {
    this.assumesFrom(e);
    if (this.hasSelfRecursed() !== undefined) return false;
    if (this.cx.misled || this.cx.suspects.length > 0) return false;
    if (this.cx.doubted.length > 0 && this.cx.needsDoubted(e)) {
      this.cx.demanded++;
      this.cx.misled = true;
      return false;
    }
    const body = this.f().bodyId;
    if (
      !this.instance().concrete &&
      (perInstance(e) ||
        perInstanceBody(this.cx.tables, this.cx.instancingState, body))
    )
      return false;
    if (this.f().signature === true || e.code === "E0113") return false;
    this.cx.addBodyError(e.clone());
    this.stops();
    return true;
  }

  bindFailed(this: Mut<this>, s: Ref<Stmt>): void {
    const poison: Type = this.cx.tables.typing.poisonType();
    if (s.kind === "let" && s.keyword !== "var") {
      const mutable = s.keyword === "let" || isUsing(s.keyword);
      for (const first of s.declarations) {
        const peeked = this.cx.tables.rewrites.rewrittenDeclarator(first);
        const d: Ref<Declarator> = peeked !== undefined ? peeked : first;
        if (d.target.kind === "ident") {
          if (this.innerScope().has(d.target.name)) continue;
          let t: Type = poison;
          if (d.type !== undefined) {
            try {
              const declared = this.declaredType(s, d);
              if (declared !== undefined) t = declared;
            } catch {
              t = poison;
            }
          }
          try {
            this.declare(
              d.target.name,
              t,
              mutable,
              false,
              { ...s },
              undefined,
              undefined,
            );
          } catch {
            // Redeclaration or invalid scope.
          }
        } else if (d.target.kind === "array" || d.target.kind === "object") {
          for (const b of bindings(d.target)) {
            if (this.innerScope().has(b.name)) continue;
            try {
              this.declare(
                b.name,
                poison,
                mutable,
                false,
                { ...s },
                undefined,
                undefined,
              );
            } catch {
              // Ignore if already bound.
            }
          }
        }
      }
      return;
    }
    if (
      s.kind === "function" &&
      s.name !== "" &&
      !this.innerScope().has(s.name)
    ) {
      try {
        this.declare(
          s.name,
          poison,
          false,
          false,
          { ...s },
          undefined,
          undefined,
        );
      } catch {
        // Ignore if already bound.
      }
    }
  }

  goesOn(
    this: Mut<this>,
    s: Ref<Stmt>,
    e: Ref<CompileError>,
    from: Ref<Standing>,
  ): boolean {
    this.assumesFrom(e);
    if (this.hasSelfRecursed() !== undefined) {
      this.goBack(from);
      return true;
    }
    if (this.cx.misled || this.cx.suspects.length > 0) {
      if (this.state.gaveNone === undefined && givesValue(s))
        this.state.gaveNone = e.clone();
      this.goBack(from);
      this.stops();
      return true;
    }
    if (!this.recordBodyError(e)) return false;
    this.goBack(from);
    this.bindFailed(s);
    return true;
  }

  // Whether code a type argument rules out, which failed as its definition reads it, is to be
  // checked again from `from` with what the argument leaves nothing of read as `never`.
  readsNever(this: Mut<this>, from: Ref<Standing>): boolean {
    if (
      this.cx.tables.typing.unrunning === 0 ||
      this.cx.tables.typing.asNever ||
      !this.instance().concrete
    )
      return false;
    this.goBack(from);
    this.cx.tables.typing.asNever = true;
    return true;
  }

  private goBack(this: Mut<this>, from: Ref<Standing>): void {
    this.state.facts.splice(from.facts as i64);
    this.lostWith();
    this.state.targets.splice(from.targets as i64);
    this.state.handlers.splice(from.handlers as i64);
    this.state.floors.splice(from.floors as i64);
    this.state.loops.splice(from.loops as i64);
    this.st.matching.splice(from.matching as i64);
    while (this.scopeList().length > from.scopes) this.popScope();
    this.state.finalizing = from.finalizing;
    this.state.finalizers.splice(from.finalizers as i64);
    this.state.comptimeDepth = from.comptimeDepth;
    this.state.whole = undefined;
    this.state.exempt = undefined;
    this.state.keepsMember = undefined;
    this.exprsState.unsafeDepth = from.unsafeDepth;
    this.exprsState.writing = undefined;
    this.exprsState.updating = undefined;
    this.exprsState.statementAssign = undefined;
    this.exprsState.bindingTest = undefined;
  }

  // Marks this body and those it is written in as holding a statement that failed.
  stops(this: Mut<this>): void {
    this.state.stopped = true;
    if (this.state.outer !== undefined) this.outerChecker().stops();
  }

  // Has the next pass assume what an error about a check already decided says it should, in this
  // closure and in those it is written in, any of which may change what the check reads.
  assumesFrom(this: Mut<this>, e: Ref<CompileError>): void {
    if (e.code === "E0112") this.assumesChanged();
    if (["E0108", "E0112", "E0607"].includes(e.code)) this.assumesReplaced();
    if (this.state.outer !== undefined) this.outerChecker().assumesFrom(e);
  }

  // The bindings the innermost scope holds.
  innerLocals(): LocalId[] {
    const scopes = this.scopeList();
    return [...scopes[scopes.length - 1]!.values()];
  }

  // The innermost scope, where a declaration goes.
  private innerScope(this: Mut<this>): Mut<Map<string, LocalId>> {
    const at =
      this.cx.resolverState.sights[this.state.sight]!.scopes.length - 1;
    return this.cx.resolverState.sights[this.state.sight]!.scopes[at]!;
  }

  // A `Mut` variable is never pointed elsewhere, so assigning it doesn't stop it narrowing.
  // A capture narrows as a variable of the closure's would. A binding holding no reference
  // narrows between its writes, unless a closure writes it, whose calls a check can't see.
  narrowableId(this: Mut<this>, lId: LocalId): boolean {
    const local = this.cx.localOf(lId);
    const l = {
      localId: lId,
      name: local.name,
      type: local.type,
      param: local.param,
      mutable: local.mutable,
    };
    const own = this.capturesHas(l.localId)
      ? !this.state.assigned.has(l.name) &&
        !this.state.nestedLent.has(l.localId)
      : !this.cx.tables.typing.holdsRef(l.type)
        ? !this.state.closureAssigned.has(l.name) &&
          !this.state.nestedLent.has(l.localId)
        : l.param
          ? !this.state.assignedParams.has(l.localId)
          : !l.mutable || !this.state.assigned.has(l.name);
    return (
      own ||
      (this.cx.isRef(l.type) && this.cx.tables.typing.rec(l.type).mutable)
    );
  }

  // Whether a binding of this body is written anywhere in it, so a closure can't trust a check
  // made where it was written.
  reassigned(lId: LocalId): boolean {
    const type = this.cx.localOf(lId).type;
    if (this.cx.tables.typing.holdsRef(type)) return false;
    const l = this.cx.localOf(lId);
    return l.param
      ? this.state.assignedParams.has(lId)
      : l.mutable && this.state.assigned.has(l.name);
  }

  // A write to a binding holding no reference forgets what any check or assignment said of it.
  forget(this: Mut<this>, lId: LocalId, at: Ref<Span>): void {
    this.forgetPaths(String(lId), at);
    const type = this.cx.localOf(lId).type;
    if (this.cx.tables.typing.holdsRef(type)) return;
    this.state.written.push({ local: bindingKey(lId), at: at.start });
    const key = bindingKey(lId);
    this.drop((k) => k === key || otherAbout(k) === key, at.start, at.end);
  }

  // Forgets what was known of the field paths at or below `prefix`.
  forgetPaths(this: Mut<this>, prefix: string, at: Ref<Span>): void {
    let has = false;
    for (const f of this.state.facts) {
      for (const k of f.keys())
        if (covers(prefix, k)) {
          has = true;
          break;
        }
      if (has) break;
    }
    if (!has) return;
    this.state.written.push({ local: prefix, at: at.start });
    this.drop((k) => isPath(k) && covers(prefix, k), at.start, at.end);
  }

  drop(
    this: Mut<this>,
    gone: (k: string) => boolean,
    start: usize,
    end: usize,
  ) {
    for (let i: usize = 0; i < this.state.facts.length; i++) {
      let dropped: string[] = [];
      for (const [k, t] of this.state.facts[i]!)
        if (gone(goesWith(k, t))) dropped.push(k);
      if (dropped.length === 0) continue;
      for (const key of dropped) {
        this.state.lost.push({ key, level: i, start, end });
        this.state.facts[i]!.delete(key);
      }
    }
  }

  // Forgets, before a loop, what is known of the bindings it assigns, since a later iteration
  // could reach any read in it with another member.
  forgetLoop(this: Mut<this>, loop: Ref<Stmt>): void {
    const known = new Set(this.state.facts.flatMap((f) => [...f.keys()]));
    if (known.size === 0) return;
    const roots = fieldRootsIn(loop);
    const assigned = freeAssignedNamesIn(loop);
    for (const id of known) {
      if (isPath(id)) {
        const root = id.split(/[.[]/)[0]!;
        const name = root === "this" ? root : this.cx.localOf(keyId(root)).name;
        if (roots.has(name) || (root !== "this" && assigned.has(name)))
          this.forgetPaths(root, { start: loop.start, end: loop.end });
        continue;
      }
      const named = this.cx.localOf(keyId(id)).name;
      if (assigned.has(named))
        this.forget(keyId(id), { start: loop.start, end: loop.end });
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
      this.loopReplace(l.localId, l.name, at);
      this.forget(l.localId, { start: at.start, end: at.end });
      if (this.state.outer !== undefined) {
        this.outerChecker().lendsWhole(outside, at);
        if (this.f().closure?.self !== undefined)
          this.outerChecker().lentPerCall(outside);
      }
      return;
    }
    this.loopChange(String(l.localId), "mutably borrow", l.name, at);
    this.loopReplace(l.localId, l.name, at);
    this.forget(l.localId, { start: at.start, end: at.end });
  }

  // Refuses giving a binding what may be another member in a loop that read it as narrowed by
  // something from before the loop.
  /** @throws {CompileError} */
  private loopReplace(
    this: Mut<this>,
    lId: LocalId,
    name: string,
    at: Ref<Expr>,
  ): void {
    const from = this.state.facts.findIndex((f) => f.has(bindingKey(lId)));
    const loop =
      from < 0
        ? undefined
        : this.state.loops.find((x) => (x.facts as i64) > from);
    if (
      loop !== undefined &&
      this.state.narrowReads
        .slice(loop.reads as i64)
        .some((r) => r.local === bindingKey(lId) && r.at !== at.id)
    ) {
      throw catalogued(
        "E0109",
        "check.loopNarrowedLend",
        [name],
        at.start,
        at.end,
      );
    }
  }

  // A call of a nested function that may give a binding another member forgets which it held,
  // through a mutable reference too, and so does a call of the closure making that call.
  /** @throws {CompileError} */
  replaces(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    let inst = this.instance();
    if (inst.captures !== undefined && inst.captures.has(lId)) {
      this.replacedHere(lId, at);
      const outside = this.outsideOf(lId)!;
      if (
        outside !== "this" &&
        this.state.outer !== undefined &&
        this.outerNarrowed(outside) !== undefined
      )
        throw catalogued(
          "E0109",
          "destructuring.narrowedInClosure",
          [this.cx.localOf(lId).name],
          at.start,
          at.end,
        );
    }
    this.forgetsMember(lId, at);
  }

  /** @throws {CompileError} */
  private forgetsMember(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    const name = this.cx.localOf(lId).name;
    this.loopReplace(lId, name, at);
    const key = bindingKey(lId);
    if (!this.state.facts.some((f) => f.has(key))) return;
    this.state.written.push({ local: key, at: at.start });
    this.drop((k) => k === key || otherAbout(k) === key, at.start, at.end);
  }

  private replacedHere(this: Mut<this>, alias: LocalId, at: Ref<Expr>): void {
    if (!this.state.replacedAt.has(alias))
      this.state.replacedAt.set(alias, { start: at.start, end: at.end });
    let inst = this.instance();
    if (inst.replaced === undefined) inst.replaced = new Set<LocalId>();
    if (inst.replaced !== undefined) inst.replaced.add(alias);
  }

  narrowRead(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    this.state.narrowReads.push({ local: bindingKey(lId), at: at.id });
    const outside = this.outsideOf(lId);
    if (
      outside !== undefined &&
      outside !== "this" &&
      this.state.outer !== undefined
    )
      this.outerChecker().narrowRead(outside, at);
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
    if (e.kind === "this")
      return this.state.closureChanged.has("this") ? undefined : "this";
    if (e.kind === "ident") {
      const id = this.locals().get(e);
      return id === undefined || this.state.closureChanged.has(String(id))
        ? undefined
        : String(id);
    }
    if (
      e.kind !== "member" ||
      e.optional ||
      this.calls().has(e) ||
      this.cx.tables.computed.has(e) ||
      this.cx.tables.jsMembers.has(e) ||
      this.copiesOut().has(e)
    )
      return undefined;
    const t = this.types().get(e.object);
    const r = this.cx.recOf(t);
    const holder = r?.kind === "ref" ? r.to : t;
    if (holder === undefined || typeof holder === "string") return undefined;
    const h = this.cx.tables.typing.unfold(holder);
    const hr = this.cx.recOf(h);
    // Through a parameter typed by an object type, a field is read with the type its bound gives.
    const bound =
      hr?.kind === "param" && hr.bound !== undefined
        ? this.cx.tables.typing.unfold(hr.bound)
        : h;
    const kind = this.cx.kindOf(bound);
    if (kind !== "object" && kind !== "class" && kind !== "interface")
      return undefined;
    const field = this.cx.tables.typing.field(
      bound as Exclude<Type, string>,
      e.name,
    );
    if (field === undefined) return undefined;
    const root = this.pathKey(e.object);
    return root === undefined ? undefined : fieldKey(root, e.name);
  }

  // Whether something is known of the field paths at or below `prefix`. A change there, in a loop
  // that read one of them as narrowed by a check from before the loop, is refused.
  /** @throws {CompileError} */
  loopChange(
    this: Mut<this>,
    prefix: string,
    action: string,
    shown: string,
    at: Ref<Expr>,
    strictly = false,
  ): boolean {
    const reached = (k: string) =>
      isPath(k) && covers(prefix, k) && !(strictly && k === prefix);
    const from = this.state.facts.findIndex((f) =>
      [...f.keys()].some((k) => reached(k)),
    );
    if (from < 0) return false;
    const loop = this.state.loops.find((x) => (x.facts as i64) > from);
    if (
      loop !== undefined &&
      this.state.narrowReads
        .slice(loop.reads as i64)
        .some((r) => reached(r.local) && r.at !== at.id)
    ) {
      throw catalogued(
        "E0109",
        "check.loopNarrowedField",
        [action, shown],
        at.start,
        at.end,
      );
    }
    return true;
  }

  // What the innermost facts that know of `key` say of it.
  factOf(key: string): Type | undefined {
    for (let i = this.state.facts.length; i > 0; i--) {
      const t = this.state.facts[i - 1]!.get(key);
      if (t !== undefined)
        return this.cx.tables.typing.asNever &&
          this.state.facts.some((f) => f.has(goneKey(key)))
          ? "never"
          : t;
    }
    return undefined;
  }

  // A field's type where a check narrowed its path, noting the read.
  narrowedField(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const key = this.pathKey(e);
    const t = key === undefined ? undefined : this.factOf(key);
    if (t === undefined || this.cx.tables.typing.widelyLent(t))
      return undefined;
    this.state.narrowReads.push({ local: key!, at: e.id });
    if (this.givesDouble(t)) this.notesNumber(key!, e.id);
    return t;
  }

  present(this: Mut<this>, object: Ref<Expr>, name: string): boolean {
    const root = this.pathKey(object);
    return (
      root !== undefined &&
      this.state.facts.some((f) => f.has(presentKey(root, name)))
    );
  }

  // A change at `path` inside a binding or `this` forgets what was known of the field paths it
  // reaches, below an element all of the array's. Lending a path as the one member a check
  // narrowed it to, or updating it in place as `+=` does, keeps that member.
  /** @throws {CompileError} */
  changesPath(
    this: Mut<this>,
    rootId: LocalId | "this",
    path: string,
    action: string,
    at: Ref<Expr>,
  ): void {
    if (
      this.exprsState.deferredChanges !== undefined &&
      action === "assign to"
    ) {
      this.exprsState.deferredChanges.push({
        root: rootId,
        path,
        action,
        at: cloneExpr(at),
      });
      return;
    }
    if (
      rootId === "this" &&
      path === "" &&
      this.exprsState.mutatedThisFields !== undefined
    ) {
      const fields = this.exprsState.mutatedThisFields.clone();
      this.exprsState.mutatedThisFields = undefined;
      for (const field of fields) {
        const prefix = `this.${field}`;
        if (!this.loopChange(prefix, action, prefix, at, false)) continue;
        this.forgetPaths(prefix, { start: at.start, end: at.end });
      }
      return;
    }
    const rootName = rootId === "this" ? rootId : this.cx.localOf(rootId).name;
    const cut = path.indexOf("[...]");
    const prefix = `${rootId === "this" ? rootId : String(rootId)}${cut < 0 ? path : path.slice(0, cut)}`;
    // An array given another element is still the array a check found.
    const within = cut >= 0;
    if (!this.loopChange(prefix, action, `${rootName}${path}`, at, within))
      return;
    const kept =
      action !== "assign to" || this.exprsState.updating === at.id
        ? this.factOf(prefix)
        : undefined;
    const keeps =
      within ||
      (kept !== undefined &&
        kept === this.types().get(at) &&
        this.cx.kindOf(kept) !== "union");
    if (!keeps) {
      this.forgetPaths(prefix, { start: at.start, end: at.end });
      return;
    }
    this.forgetBelow(prefix, at);
  }

  private forgetBelow(this: Mut<this>, prefix: string, at: Ref<Expr>): void {
    const below = (k: string) => isPath(k) && k !== prefix && covers(prefix, k);
    for (const k of new Set(
      this.state.facts.flatMap((f) =>
        [...f.keys()].filter((key) => below(key)),
      ),
    ))
      this.state.written.push({ local: k, at: at.start });
    this.drop((key) => below(key), at.start, at.end);
  }

  // Copying a mutable reference into a value of type `to` makes a second way to change what it
  // points at, so what was known below it is forgotten. The reference itself still holds what a
  // check found it to, and a copy `to` only shares changes nothing.
  /** @throws {CompileError} */
  relends(this: Mut<this>, written: Ref<Expr>, to: Type): void {
    const closure = this.held().captures !== undefined;
    if (!closure && !this.state.facts.some((f) => f.size > 0)) return;
    if (!this.cx.tables.typing.holdsMut(to)) return;
    const now = this.cx.tables.rewrites.getExpr(written.id);
    const e: Ref<Expr> = now !== undefined ? now : written;
    if (
      e.kind === "nonNull" ||
      e.kind === "unsafe" ||
      e.kind === "as" ||
      e.kind === "satisfies"
    ) {
      this.relends(e.expr, to);
    } else if (e.kind === "conditional") {
      this.relends(e.then, to);
      this.relends(e.else, to);
    } else if (e.kind === "binary" && e.op === "??") {
      this.relends(e.left, to);
      this.relends(e.right, to);
    } else if (e.kind === "array") {
      const r = this.cx.recOf(to);
      const element =
        r?.kind === "array" || r?.kind === "fixed" ? r.element : undefined;
      for (const x of e.elements)
        if (x !== undefined) this.relendsPart(x, element);
    } else if (e.kind === "object") {
      const kind = this.cx.kindOf(to);
      const named = kind === "object" || kind === "class";
      for (const p of e.props) {
        if (p.kind !== "property" && p.kind !== "shorthand") continue;
        const name = p.kind === "shorthand" ? p.name : keyText(p.key);
        const field = named
          ? this.cx.tables.typing.field(to as ObjectType, name)
          : undefined;
        if (p.kind === "property") {
          this.relendsPart(p.value, field?.type);
          continue;
        }
        const id = this.locals().getById(p.id);
        if (id === undefined) continue;
        const read: Expr = {
          id: p.id,
          kind: "ident",
          name: p.name,
          start: p.start,
          end: p.end,
        };
        this.relends(read, field?.type ?? this.cx.localOf(id).type);
      }
    } else if (e.kind === "ident" || e.kind === "this" || e.kind === "member") {
      // Whoever holds a copy of a reference a closure captures may give what it refers to another
      // member.
      const id = e.kind === "ident" ? this.locals().get(e) : undefined;
      if (id !== undefined && this.capturesHas(id) && this.holdsMember(to)) {
        const name = this.cx.localOf(id).name;
        this.replacedHere(id, e);
        this.state.ownChanges.push({ name, path: "", whole: true });
      }
      const key = this.pathKey(e);
      if (key === undefined) return;
      const root = key.split(/[.[]/)[0]!;
      const name = root === "this" ? root : this.cx.localOf(keyId(root)).name;
      const shown = `${name}${key.slice(root.length as i64)}`;
      if (this.loopChange(key, "mutably borrow", shown, e, true))
        this.forgetBelow(key, e);
    }
  }

  // A part of a literal, whose own type says what it gives where the literal's doesn't.
  /** @throws {CompileError} */
  private relendsPart(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Type | undefined,
  ): void {
    const type = to ?? this.types().get(e);
    if (type !== undefined) this.relends(e, type);
  }

  // A call of a function whose result is `x is T` narrows its argument for x to T, and one of a
  // function asserting `x is T` or `c` narrows it, or proves c, for the statements after it.
  /** @throws {CompileError} */
  predicate(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
  ): { index: usize; type: Type | undefined; asserts: boolean } | undefined {
    const targetId = this.calls().get(call);
    if (targetId === undefined) return undefined;
    const target = this.cx.tables.arenas.instanceOf(targetId);
    const f = bodyOf(this.cx.tables.arenas, target);
    if (f.returnType === undefined || f.returnType.kind !== "predicate")
      return undefined;
    const asserts = f.returnType.asserts;
    if (f.returnType.type === undefined && !asserts) return undefined;
    const name = f.returnType.name;
    // A call on one class's receiver has no union to narrow; one on a union is a match.
    if (name === "this") return undefined;
    const index = f.params.findIndex(
      (x) => x.pattern.kind === "ident" && x.pattern.name === name,
    ) as usize;
    if (f.returnType.type === undefined)
      return { index, type: undefined, asserts };
    const written = cloneTypeNode(f.returnType.type!);
    let scope = new Map<string, Type>();
    for (const [n, t] of target.bindings) scope.set(n, t);
    const type = this.cx.resolver().resolveIn(scope, written);
    return { index, type, asserts };
  }

  everyNarrow(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
  ): Type | undefined {
    return this.held().everyNarrows?.get(call);
  }

  // An arrow's `x is T` is a boolean naming one of its parameters, as a function's is; what the
  // arrow's caller narrows is read from the arrow where it is called.
  /** @throws {CompileError} */
  private closurePredicate(this: Mut<this>, p: TypeNode): Type {
    if (p.kind !== "predicate") return "boolean";
    if (p.asserts) throw unsupported("unsupported.assertionSignatures", p);
    if (p.name === "this")
      throw unsupported("unsupported.thisTypePredicates", p);
    if (
      !this.f().params.some(
        (x) => x.pattern.kind === "ident" && x.pattern.name === p.name,
      )
    )
      throw new CompileError(
        "E0114",
        `a type predicate names one of the function's parameters, and '${p.name}' isn't one`,
        p.start,
        p.end,
      );
    if (p.type !== undefined) this.cx.resolver().resolveType(p.type);
    return "boolean";
  }

  predicateNarrows(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
    index: usize,
    type: Type,
    yes: boolean,
    no: boolean,
    holds: boolean | undefined,
    found: Type | undefined,
    left: Type | undefined,
    wider: boolean,
    also: Type | undefined,
    converts: boolean,
  ): void {
    this.numberUnread(call.args[index]!.id);
    if (!yes && !no) return;
    if (holds === undefined) {
      const converted = this.readsConverted(call.args[index]!);
      // Brands of one base, and patterns, are one value at run time, so a "no" about one is tested
      // only by what it leaves.
      const forgets =
        this.cx.tables.typing.holdsBrand(type) ||
        this.cx.tables.typing.holdsPattern(type) ||
        (left !== undefined && this.cx.tables.typing.holdsBrand(left));
      const given = this.held().types.get(call.args[index]!);
      let proves: Type[][] = [];
      if (yes && given !== undefined) {
        const gRec = this.cx.tables.typing.recOf(given);
        const gInner = gRec?.kind === "ref" ? gRec.to : given;
        const gLow = this.cx.tables.typing.lower(gInner);
        const tRec = this.cx.tables.typing.recOf(type);
        const tVal =
          tRec?.kind === "map" && tRec.key === "string"
            ? this.cx.tables.typing.lower(tRec.value)
            : undefined;
        if (
          this.cx.tables.typing.isUnknown(gLow) &&
          tVal !== undefined &&
          this.cx.tables.typing.isUnknown(tVal)
        )
          this.cx.unknownRecordPredicates.push({
            type,
            start: call.start,
            end: call.end,
          });
        const said = this.cx.tables.typing.toldApart(given, type);
        if (said !== undefined) proves.push(said.slice());
        const read =
          found !== undefined && found !== type
            ? this.cx.tables.typing.toldApart(given, found)
            : undefined;
        if (
          read !== undefined &&
          (said === undefined ||
            read.some((p) => !said.includes(p)) ||
            said.length !== read.length)
        )
          proves.push(read);
      }
      const leaves =
        no && left !== undefined && given !== undefined
          ? this.cx.tables.typing.toldApart(given, left)
          : undefined;
      this.noteNarrowing(call, {
        index,
        type,
        yes,
        no,
        found,
        left,
        forgets,
        wider,
        also,
        converts: converts || converted,
        converted,
        proves,
        leaves,
      });
      return;
    }
    const arg: Ref<Expr> = call.args[index]!;
    const place = placeText(arg);
    const given = this.held().types.get(arg)!;
    const lent = this.cx.tables.typing.recOf(given);
    const lowered = this.cx.tables.typing.lower(
      lent?.kind === "ref" ? lent.to : given,
    );
    // A string's own literal is named as a string, unless the parameter takes only literals.
    const among = this.cx.recOf(lent?.kind === "ref" ? lent.to : given);
    const wide =
      among?.kind === "param" &&
      among.among !== undefined &&
      this.cx.tables.typing.fits("string", among.among!)
        ? this.cx.tables.typing.widenLet(lowered)
        : lowered;
    const held = this.cx.tables.typing.show(wide);
    this.noteNarrowing(call, {
      index,
      type,
      yes,
      no,
      receiver: { holds, place, held },
    });
  }

  // Each arm calls the method on the member it matched, so whether that member is a T is known
  // here, and codegen checks only the answer.
  /** @throws {CompileError} */
  receiverNarrows(
    this: Mut<this>,
    call: Ref<Extract<Expr, { kind: "match" }>>,
    type: Type,
    yes: boolean,
    no: boolean,
  ): void {
    if (!yes && !no) return;
    const place = placeText(call.subject);
    for (const arm of call.arms) {
      const made = this.cx.tables.unionArms.get(arm.pattern.id);
      if (made === undefined || arm.body.kind !== "call") continue;
      const member = this.typeHere(made);
      const holds = this.cx.tables.typing.fits(member, type);
      const held = this.cx.tables.typing.show(member);
      this.noteNarrowing(arm.body, {
        index: 0,
        type,
        yes,
        no,
        receiver: { holds, place, held },
      });
    }
  }

  // A yes about an `unknown` stops at a number that no `number` is exactly only where some code it
  // holds for reads it as one.
  private numbersRead(this: Mut<this>): void {
    for (const call of new Set(this.state.numberReads.map((r) => r.call))) {
      const n = this.instance().predicates?.getById(call);
      if (n === undefined) continue;
      const noted = { ...n, exact: true };
      this.instance().predicates?.setValueById(call, noted);
    }
  }

  // Notes `at` as a read of what is known under `key` for each answer in force about it.
  private notesNumber(this: Mut<this>, key: string, at: usize): void {
    for (const facts of this.state.facts) {
      if (!facts.has(key)) continue;
      for (const k of facts.keys()) {
        const call = toldBy(key, k);
        if (call !== undefined) this.state.numberReads.push({ call, at });
      }
    }
  }

  // A variable narrowed to `read` is read at the node `at`, in a closure under the answers its
  // capture was made under too.
  numberRead(this: Mut<this>, lId: LocalId, at: usize, read: Type): void {
    if (!this.givesDouble(read)) return;
    this.notesNumber(bindingKey(lId), at);
    const outside = this.outsideOf(lId);
    if (
      outside !== undefined &&
      outside !== "this" &&
      this.state.outer !== undefined
    )
      this.outerChecker().numberRead(outside, at, read);
  }

  // `e` is passed or lent as an `unknown`: one declared as `unknown` hands on its held value
  // without extracting a narrowed number, and a reference to it keeps the value as held.
  lentUnknown(this: Mut<this>, e: Ref<Expr>, lent: boolean): Type | undefined {
    const declared = this.declaredAs(e);
    if (declared === undefined) return undefined;
    if (this.cx.tables.typing.isUnknown(declared)) {
      this.numberUnread(e.id);
      return declared;
    }
    if (lent && this.cx.kindOf(declared) === "ref") this.numberUnread(e.id);
    return undefined;
  }

  // The read at `at` doesn't take the number out: it asks only what kind of value it is, hands it on
  // as it is held, or names the place a write replaces.
  numberUnread(this: Mut<this>, at: usize): void {
    this.state.numberReads = this.state.numberReads.filter((r) => r.at !== at);
    if (this.state.outer !== undefined) this.outerChecker().numberUnread(at);
  }

  private givesDouble(this: Mut<this>, t: Type): boolean {
    const low = this.cx.tables.typing.lower(this.pointedTo(t));
    const r = this.cx.recOf(this.pointedTo(low));
    return (
      low === "f64" ||
      (r?.kind === "union" && r.unknown !== true && r.members.includes("f64"))
    );
  }

  private noteNarrowing(
    this: Mut<this>,
    call: Ref<Expr>,
    narrowing: Narrowing,
  ): void {
    let inst = this.instance();
    if (inst.predicates !== undefined)
      inst.predicates.set(cloneExpr(call), narrowing);
    else {
      let made = new NodeMap<Expr, Narrowing>();
      made.set(cloneExpr(call), narrowing);
      inst.predicates = made;
    }
  }

  typeChecked(e: Ref<Expr>): Type | undefined {
    return this.held().types.get(e);
  }

  readDeclared(e: Ref<Expr>): boolean {
    return this.exprsState.asDeclared.has(e.id);
  }

  localRead(e: Ref<Expr>): LocalId | undefined {
    return this.held().locals.get(e);
  }

  declaredAs(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const local = this.held().locals.get(e);
    return local !== undefined
      ? this.cx.tables.arenas.localOf(local).type
      : this.instance().narrowedFields?.get(e);
  }

  // A binding the condition itself writes isn't narrowed by it.
  /** @throws {CompileError} */
  proves(this: Mut<this>, e: Ref<Expr>): Guard {
    const proven = guard(this, e);
    const inside = this.state.written.filter(
      (w) => w.at >= e.start && w.at < e.end,
    );
    // A variable compared as declared, in a check it was already narrowed past, stays as narrow.
    let declared = new Set<LocalId>();
    // Each `&&` of a chain asks this of all of the chain before it, so it looks only when it may
    // find one.
    if (this.exprsState.asDeclared.size > 0)
      walk({ of: "expr", node: e }, (n) => {
        if (
          n.of === "expr" &&
          n.node.kind === "ident" &&
          this.exprsState.asDeclared.has(n.node.id)
        )
          declared.add(this.locals().get(n.node)!);
      });
    if (inside.length === 0 && declared.size === 0) return proven;
    const yes = this.keptFacts(proven.yes, inside, declared);
    const no = this.keptFacts(proven.no, inside, declared);
    return { yes, no };
  }

  // What a guard proves of the bindings its own condition doesn't write, a binding compared as
  // declared kept as narrow as it was.
  private keptFacts(
    this: Mut<this>,
    f: Ref<Facts>,
    inside: Ref<{ local: string; at: usize }[]>,
    declared: Ref<Set<LocalId>>,
  ): Facts {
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
    if (now === undefined) return t;
    const before = this.heldMembers(now);
    const left = this.heldMembers(t);
    // Where a generic body itself is checked, its type parameter may be any of the other's.
    if (left === undefined) return now;
    if (before === undefined) return t;
    let kept: Type[] = [];
    for (const m of left)
      if (before.some((k) => this.cx.tables.typing.fits(m, k))) kept.push(m);
    return kept.length === 0 ? t : this.cx.tables.typing.unionType(kept);
  }

  // The members of a type, a type parameter among them giving its argument's, or undefined where
  // that isn't known.
  private heldMembers(this: Mut<this>, t: Type): Type[] | undefined {
    let out: Type[] = [];
    for (const m of this.membersOf(t)) {
      const r = this.cx.recOf(m);
      if (r?.kind === "param" && r.concrete === undefined) return undefined;
      if (r?.kind === "param") {
        const held =
          r.within === true
            ? r.concrete!
            : this.cx.tables.typing.lowerKeepingBrands(m);
        out.push(...this.membersOf(held));
      } else out.push(m);
    }
    return out;
  }

  // A union's members, or the type alone.
  private membersOf(x: Type): Type[] {
    const r = this.cx.recOf(x);
    return r?.kind === "union" ? r.members.slice() : [x];
  }

  // Nested functions go right after the declarations of the variables they use, as early as
  // that allows, so a call before a function's own statement still finds it, as JavaScript's
  // hoisting does. A function using another goes after it. Functions calling one another are
  // lifted together, so each goes after what any of them uses.
  hoist(this: Mut<this>, list: Mut<Stmt[]>): void {
    // An async one takes over what it uses when it is made, so it stays where it is written.
    const functions = nestedFunctions(list);
    if (functions.length === 0) return;
    let uses = new Map<usize, Set<string>>();
    let named = new Map<usize, string>();
    for (const s of list) {
      if (
        s.kind !== "function" ||
        s.body === undefined ||
        !functions.includes(s.id)
      )
        continue;
      uses.set(s.id, freeNames(s.params, s.body));
      named.set(s.id, s.name);
    }
    const groups = mutualGroups(functions, named, uses);
    for (const [id, members] of groups) {
      let stmts: Stmt[] = [];
      for (const s of list)
        if (members.includes(s.id)) stmts.push(cloneStmt(s));
      this.state.groups.set(id, stmts);
    }
    for (let pass: usize = 0; pass < functions.length; pass++) {
      for (const id of functions) {
        let removed = list.splice(
          list.findIndex((s) => s.id === id),
          1,
        );
        const fn = removed.pop()!;
        const members: usize[] = groups.has(id)
          ? groups.get(id)!.slice()
          : [id];
        let used = new Set<string>();
        for (const m of members) {
          const called = uses.get(m)!;
          for (const n of called)
            if (!members.some((o) => named.get(o) === n)) used.add(n);
        }
        let at = 0;
        for (let i = 0; i < list.length; i++)
          if (declaredNames(list[i]!).some((n) => used.has(n))) at = i + 1;
        list.splice(at as i64, 0, fn);
      }
    }
  }

  // `name(...)` inside the nested function `name`: a call of itself, with its own captures.
  /** @throws {CompileError} */
  selfCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): { type: Type; what: string } | undefined {
    const name = (e.callee as Extract<Expr, { kind: "ident" }>).name;
    // A name the body declares itself is that, not the function.
    if (
      this.f().closure?.self !== name ||
      this.scopeList().some((scope) => scope.has(name))
    )
      return undefined;
    if (this.f().returnType === undefined) {
      if (this.f().async === true || this.f().generator === true)
        throw catalogued(
          "E0104",
          "check.selfCallReturnType",
          [name],
          e.start,
          e.end,
        );
      const guessed = this.cx.recursiveReturns.get(this.state.instanceId);
      if (guessed === undefined) {
        if (this.state.selfRecursed === undefined)
          this.state.selfRecursed = { start: e.start, end: e.end };
        throw catalogued(
          "E0104",
          "check.selfCallReturnType",
          [name],
          e.start,
          e.end,
        );
      }
    }
    const required = this.f().params.filter(
      (p) => !p.optional && !p.rest,
    ).length;
    if (e.args.length < required || e.args.length > this.f().params.length)
      throw catalogued(
        "E0501",
        "expr.expectedArgs",
        [
          required === this.f().params.length
            ? `${required}`
            : `${required}-${this.f().params.length}`,
          `${e.args.length}`,
        ],
        e.start,
        e.end,
      );
    e.args.forEach((a, i) => {
      const paramId = this.f().params[i as usize]!.id;
      const bound = this.locals().getById(paramId)!;
      const to = this.cx.localOf(bound).type;
      this.exprs().expect(a, to);
      const t = this.exprs().value(a);
      this.exprs().coerceAs(a, t, to, "expr.argumentNotAssignable", []);
    });
    this.cx.tables.selfCalls.add(cloneExpr(e));
    this.selfChanged(e.callee);
    const id = this.instance().id;
    this.calls().set(e, id);
    const declared =
      this.f().returnType !== undefined
        ? this.cx.resolver().resolveType(cloneTypeNode(this.f().returnType!))
        : this.cx.recursiveReturns.get(this.state.instanceId)!;
    if (this.f().async === true)
      return { type: this.boxedSelf(e, name, declared), what: `'${name}'` };
    const errorType = this.state.errorType;
    if (errorType !== undefined) this.raise(e, errorType, `'${name}'`);
    return { type: declared, what: `'${name}'` };
  }

  // A nested function's call of itself makes the changes the function makes to what it captures,
  // which an earlier check of the body found where they reach what was known at such a call.
  /** @throws {CompileError} */
  private selfChanged(this: Mut<this>, at: Ref<Expr>): void {
    const changes = (this.cx.selfChanges.get(this.f().start) ?? []).slice();
    let known = new Set<string>();
    if (this.state.knownAtSelf !== undefined)
      for (const k of this.state.knownAtSelf!) known.add(k);
    const captures = [...this.held().captures!.keys()];
    for (const alias of captures) {
      const name = this.cx.localOf(alias).name;
      for (const c of changes) {
        if (c.name !== name || c.assumed === true) continue;
        this.changesPath(alias, c.path, "change", at);
        if (c.whole) this.forgetsMember(alias, at);
      }
      const root = String(alias);
      for (const f of this.state.facts)
        for (const k of f.keys()) if (covers(root, k)) known.add(k);
      for (const c of changes)
        if (c.name === name && c.assumed === true)
          this.drop((k) => k === `${root}${c.path}`, at.start, at.end);
    }
    this.state.knownAtSelf = known;
  }

  // A check after a function's call of itself, refused as already decided by one before the call,
  // is there because the call may change what that found. The body is checked once more with
  // nothing known across such a call.
  private assumesChanged(this: Mut<this>): void {
    if (this.state.knownAtSelf === undefined) return;
    const node = this.f().start;
    if (this.cx.selfChanges.has(node)) return;
    let assumed: OwnChange[] = [];
    for (const k of this.state.knownAtSelf!) {
      const root = k.split(/[.[]/)[0]!;
      assumed.push({
        name: this.cx.localOf(keyId(root)).name,
        path: k.slice(root.length as i64),
        whole: false,
        assumed: true,
      });
    }
    if (assumed.length === 0) return;
    this.cx.selfChanges.set(node, assumed);
    this.cx.demanded++;
    this.cx.misled = true;
  }

  // Once a nested function calling itself is checked, what it changes is known. Changes reaching
  // what it knew of a capture at a call of itself have the body around it checked again.
  private changesKnown(this: Mut<this>, lentOn: Ref<Set<string>>): void {
    if (this.state.knownAtSelf === undefined) return;
    const node = this.f().start;
    let found = (this.cx.selfChanges.get(node) ?? []).slice();
    const before = found.length;
    let known = [...this.state.knownAtSelf!];
    // A capture read as narrowed where the function is made is so at every call of it.
    for (const r of this.state.narrowReads)
      if (!isPath(r.local)) known.push(r.local);
    const captures = [...this.held().captures!.keys()];
    for (const alias of captures) {
      const local = { ...this.cx.localOf(alias) };
      let own = this.state.ownChanges.filter((c) => c.name === local.name);
      for (const place of lentOn)
        if (place === String(local.id) || place.startsWith(`${local.id}.`))
          own.push({
            name: local.name,
            path: place.slice(String(local.id).length as i64),
            whole: false,
          });
      for (const c of own) {
        const cut = c.path.indexOf("[...]");
        const prefix = `${String(alias)}${cut < 0 ? c.path : c.path.slice(0, cut)}`;
        if (
          known.some((k) => covers(prefix, k) && (isPath(k) || c.whole)) &&
          !found.some(
            (x) =>
              x.assumed !== true &&
              x.name === c.name &&
              x.path === c.path &&
              x.whole === c.whole,
          )
        )
          found.push({ ...c });
      }
    }
    if (found.length === before) return;
    this.cx.selfChanges.set(node, found);
    this.cx.demanded++;
    this.cx.misled = true;
  }

  // Reports each trusted capture this closure was found to give another member.
  private replacesTrusted(this: Mut<this>): void {
    for (const [alias, at] of [...this.state.replacedAt])
      this.outlivesCheck(alias, { ...at });
  }

  // A closure can be called again after it gave a capture another member, so a check outside it says
  // nothing of what it reads there. The body around it is checked again with it reading that capture
  // as declared.
  private outlivesCheck(this: Mut<this>, alias: LocalId, at: Span): void {
    if (!this.state.trusted.has(alias)) return;
    const node = this.f().start;
    const name = this.cx.localOf(alias).name;
    let found = (this.cx.selfChanges.get(node) ?? []).slice();
    if (found.some((c) => c.whole && c.name === name)) return;
    found.push({ name, path: "", whole: true, at });
    this.cx.selfChanges.set(node, found);
    this.cx.demanded++;
    this.cx.misled = true;
  }

  // A check in a closure, refused as already decided by one outside it, may be there because the
  // closure goes on to give what it reads another member.
  private assumesReplaced(this: Mut<this>): void {
    if (this.cx.misled) return;
    const node = this.f().start;
    const known = this.cx.selfChanges.get(node) ?? [];
    const trusted = [...this.state.trusted].filter((alias) => {
      const name = this.cx.localOf(alias).name;
      return !known.some((c) => c.whole && c.name === name);
    });
    if (trusted.length === 0) return;
    const bodies = [this.statementsHere().slice()];
    const shared = this.takesShared(calledIn(bodies, []));
    for (const alias of trusted) {
      const name = this.cx.localOf(alias).name;
      if (!onlyReads(bodies[0]!, name, shared))
        this.cx.suspects.push({ node, name });
    }
  }

  // Whether a variable of this type, or what it refers to, holds one member of several.
  private holdsMember(this: Mut<this>, t: Type): boolean {
    const r = this.cx.recOf(t);
    return this.cx.kindOf(r?.kind === "ref" ? r.to : t) === "union";
  }

  // An async nested function's future can't hold another of itself, so calling itself gives that
  // future boxed, as a stored `Promise<T>`: throwing nothing and owning what it holds.
  /** @throws {CompileError} */
  private boxedSelf(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    declared: Type,
  ): Type {
    const boxed = this.cx.tables.typing.stored(declared);
    if (this.state.errorType !== undefined)
      throw new CompileError(
        "E0602",
        `'${name}' calls itself, so that call's future is boxed as a stored '${this.cx.tables.typing.show(declared)}', which can't throw yet; catch inside '${name}' instead`,
        e.start,
        e.end,
      );
    const ids = this.f().params.map((p) => p.id);
    let params: Type[] = [];
    for (const id of ids) {
      const bound = this.locals().getById(id)!;
      params.push(this.cx.localOf(bound).type);
    }
    for (const t of params) {
      const blocker = this.exprs().interop().unsent(t);
      if (blocker !== undefined)
        throw new CompileError(
          "E0303",
          `'${name}' calls itself, so that call's future is boxed as a stored '${this.cx.tables.typing.show(declared)}', which may be awaited on any thread, so it can't take a '${this.cx.tables.typing.show(blocker)}'`,
          e.start,
          e.end,
        );
    }
    const future = this.instance().future!;
    for (const at of [boxed, this.cx.tables.typing.lower(boxed)])
      this.told().stores.set(
        `${this.cx.tables.typing.keyId(future)} ${this.cx.tables.typing.keyId(at)}`,
        { methods: [], fields: [], clone: undefined },
      );
    return boxed;
  }

  // A `using` declaration's own rules, checked before its value is: it binds one plain name, to a
  // value given where it is declared. `usingBound` holds the rule on that value's type; the move
  // check (`use` in `src/moves.fsh`), `closure` here and `changesLocal` in `src/values.fsh` keep
  // the binding where it is.
  /** @throws {CompileError} */
  usingDeclared(
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
  ): void {
    if (s.keyword === "await using") this.awaitedHere(s);
    if (d.target.kind !== "ident")
      throw catalogued(
        "E0411",
        "check.usingOneName",
        [s.keyword],
        d.target.start,
        d.target.end,
      );
    if (d.init === undefined)
      throw catalogued(
        "E0406",
        "check.usingNeedsValue",
        [s.keyword, d.target.name],
        d.start,
        d.end,
      );
  }

  // An `await using` declaration awaits its value's disposer on each way out of its scope, so it
  // sits where an `await` written at each of them could.
  /** @throws {CompileError} */
  private awaitedHere(s: Ref<Stmt>): void {
    const at = { start: s.start, end: s.start + 11 };
    if (this.f().async !== true || this.cx.tables.timerMains.hasId(this.f().id))
      throw catalogued("E0301", "check.awaitUsingAsync", [], at.start, at.end);
    let where: string | undefined = undefined;
    if (this.state.generatorType !== undefined)
      where = "check.awaitUsingGenerator";
    else if (this.state.targets.some((t) => t.kind === "arm"))
      where = "check.awaitUsingArm";
    else if (this.state.finalizing > 0) where = "check.awaitUsingFinally";
    if (where !== undefined)
      throw catalogued("E0411", where!, [], at.start, at.end);
  }

  // A `using` binding just declared holds an instance of a class with a disposer, which runs
  // where the binding's scope ends, and is marked as never leaving that scope.
  /** @throws {CompileError} */
  usingBound(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    name: string,
    value: Ref<Expr>,
  ): void {
    const local = this.locals().get(s)!;
    const type = this.cx.localOf(local).type;
    const shown = this.cx.tables.typing.show(type);
    if (this.cx.tables.typing.isOption(type))
      throw catalogued(
        "E0411",
        "check.usingOption",
        [name, s.keyword, shown],
        value.start,
        value.end,
      );
    if (s.keyword === "await using") {
      if (!this.asyncDisposable(type))
        throw catalogued(
          "E0411",
          this.cx.tables.typing.disposable(type)
            ? "check.awaitUsingSyncDisposer"
            : "check.awaitUsingNoDisposer",
          [name, shown],
          value.start,
          value.end,
        );
    } else if (!this.cx.tables.typing.disposable(type))
      throw catalogued(
        "E0411",
        "check.usingNoDisposer",
        [name, shown],
        value.start,
        value.end,
      );
    this.cx.tables.arenas.localMut(local).using = true;
  }

  // Whether a type is a class with an async disposer, its own or a base's.
  /** @throws {CompileError} */
  private asyncDisposable(this: Mut<this>, t: Type): boolean {
    let c: ClassType | undefined =
      this.cx.kindOf(t) === "class" ? (t as ClassType) : undefined;
    while (c !== undefined) {
      if (this.cx.registry().classOf(c).methods.has(ASYNC_DISPOSE)) return true;
      c = this.cx.tables.typing.rec(c).base;
    }
    return false;
  }

  // `let x: T` declares a variable that holds nothing until assigned; the moves check refuses
  // every use before that, as TypeScript's definite assignment does.
  /** @throws {CompileError} */
  unassigned(
    this: Mut<this>,
    s: Ref<Stmt>,
    d: Ref<Declarator>,
    name: string,
  ): undefined {
    if (d.type === undefined) return this.typedLater(s, d, name);
    const resolved = this.cx.resolver().resolveType(d.type);
    const type = this.cx.tables.typing.stored(resolved);
    if (
      this.cx.tables.typing.lower(type) === "void" &&
      !this.exprs().voidStands()
    )
      throw catalogued("E0118", "check.letVoid", [name], d.start, d.end);
    if (this.cx.isInterface(type))
      throw catalogued("E0406", "check.letInterface", [name], d.start, d.end);
    const r = this.cx.recOf(type);
    if (r?.kind === "function" && r.generic !== undefined)
      throw catalogued(
        "E0406",
        "check.letGenericFunction",
        [name],
        d.start,
        d.end,
      );
    this.declare(name, type, true, false, cloneStmt(s), undefined, undefined);
    return undefined;
  }

  // `let x;` takes the type of the first value assigned to it. Until a pass has met that
  // assignment, `x` holds a stand-in no read may see; the assignment demands its value's type and
  // the body is checked again, declaring `x` with it.
  /** @throws {CompileError} */
  private typedLater(
    this: Mut<this>,
    s: Ref<Stmt>,
    d: Ref<Declarator>,
    name: string,
  ): undefined {
    const assigned =
      name.startsWith("choice ") ||
      this.statementsHere().some((b) =>
        someNode(
          { of: "stmt", node: b },
          (n) =>
            n.of === "expr" &&
            n.node.kind === "assign" &&
            n.node.op === "=" &&
            n.node.target.kind === "ident" &&
            n.node.target.name === name,
        ),
      );
    if (!assigned)
      throw catalogued(
        "E0406",
        "check.letNeverAssigned",
        [name],
        d.start,
        d.end,
      );
    const demanded = this.cx.firstTypes.get(d.id);
    this.declare(
      name,
      demanded !== undefined ? demanded : "never",
      true,
      false,
      cloneStmt(s),
      undefined,
      undefined,
    );
    const local = this.locals().get(s)!;
    this.cx.candidates.set(local, cloneDeclarator(d));
    return undefined;
  }

  // Facts proven before a statement that carry past it, less any it gave another member.
  // What still holds after a case that falls into the next, less what its statements ended.
  fallingFacts(proven: Facts, mark: usize, ends: Ref<Facts>): Facts {
    return new Map<string, Type>(
      [...this.current(proven, mark)].filter(([l]) => !ends.has(l)),
    );
  }

  current(proven: Facts, mark: usize): Facts {
    const gone = this.state.changed.slice(mark as i64);
    return gone.length === 0
      ? proven
      : new Map(
          [...proven].filter(([l]) => isPath(l) || !gone.includes(keyId(l))),
        );
  }

  assumeFacts(this: Mut<this>, proven: Facts): void {
    this.state.facts.push(proven);
  }

  needsAnswer(this: Mut<this>, side: string): boolean {
    if (this.cx.needed.has(side)) return true;
    if (!this.cx.doubted.includes(side)) this.cx.doubted.push(side);
    return false;
  }

  // An inferred result may hold what a predicate's answer left more of than is of its type, which a
  // caller was given as that type, so the body is checked again with only that left. A number left
  // as it is held is what its `number` says it is, and one turned into the type is of it.
  private givesNarrowed(this: Mut<this>, gives: Type): void {
    if (typeof gives === "string") return;
    // Nothing a predicate leaves is read as a literal some code wrote.
    const known = this.cx.recOf(gives);
    const members: Type[] =
      known?.kind === "union" ? known.members.slice() : [gives];
    if (members.every((m) => this.cx.recOf(m)?.kind === "literal")) return;
    // A closure gives only what it reads, under its own predicates or those it is written under.
    const f = this.f();
    const closure = f.closure !== undefined;
    const [start, end] = [f.start, f.end];
    let wider: string[] = [];
    for (const x of this.cx.doubted.slice()) {
      if (!x.endsWith(WIDER) || x.endsWith(`${NUMBERS}${WIDER}`)) continue;
      const within = sideAt(x) >= start && sideAt(x) < end;
      if (!closure || within || this.inForce(x)) wider.push(x);
    }
    if (wider.length === 0) return;
    for (const side of wider) this.cx.needed.add(side);
    this.cx.demanded++;
    this.cx.misled = true;
  }

  // Whether the code being checked is written under the answer `side` says.
  private inForce(this: Mut<this>, side: string): boolean {
    for (const facts of this.state.facts)
      for (const k of facts.keys()) if (suspectOf(k) === side) return true;
    return this.state.outer !== undefined && this.outerChecker().inForce(side);
  }

  // The answers an error in `node` may be due to: those in force about a value the error's own code
  // reads, or else those asked for within `node`, or else every one in force. Of these, the ones with
  // the most readings left are to be read another way, so one already read rightly stays as it is.
  doubts(
    this: Mut<this>,
    e: Ref<CompileError>,
    at: Ref<Span>,
    node: AnyNode,
  ): void {
    if (this.cx.doubted.length === 0 || this.cx.blames(e)) return;
    // Of several answers about one value, the last given says what it is read as.
    let within: [string, string][] = [];
    for (const facts of this.state.facts)
      for (const k of facts.keys()) {
        const side = suspectOf(k);
        if (side === undefined) continue;
        const about = doubtedIn(k);
        const before = within.findIndex(([x]) => x === about);
        if (before >= 0) within.splice(before, 1);
        within.push([about, side]);
      }
    let read: string[] = [];
    if (within.length > 0)
      holdsNode(node, (n) => {
        if (n.of !== "expr" || n.node.start < e.start || n.node.end > e.end)
          return false;
        const key = this.writtenKey(n.node);
        if (key !== undefined) read.push(key);
        return false;
      });
    const asked = this.cx.doubted.filter(
      (x) => sideAt(x) >= at.start && sideAt(x) < at.end,
    );
    const pools: string[][] = [
      within.filter(([k]) => read.includes(k)).map(([_, side]) => side),
      asked,
      within.map(([_, side]) => side),
    ];
    let sides: string[] = [];
    for (const pool of pools) {
      const least = leastTried(pool);
      if (least.length === 0) continue;
      if (sides.length === 0 || triedOf(sides[0]!) === 2) sides = least;
      if (triedOf(sides[0]!) < 2) break;
    }
    if (sides.length > 0)
      this.cx.blamed = { sides, message: e.message, start: e.start };
  }

  forgetFacts(this: Mut<this>): void {
    this.state.facts.pop();
    this.lostWith();
  }

  // What was narrowed only by facts whose scope has ended was lost to that, whatever changed it.
  lostWith(this: Mut<this>): void {
    if (this.state.lost.length === 0) return;
    const levels = this.state.facts.length;
    this.state.lost = this.state.lost.filter((l) => l.level < levels);
  }

  // The key `e` would narrow under, whether or not it still can.
  private writtenKey(this: Mut<this>, e: Ref<Expr>): string | undefined {
    if (e.kind === "this") return "this";
    if (e.kind === "ident") {
      const id = this.locals().get(e);
      return id === undefined ? undefined : bindingKey(id);
    }
    if (e.kind !== "member") return undefined;
    const root = this.writtenKey(e.object);
    return root === undefined ? undefined : fieldKey(root, e.name);
  }

  // Adds to an error at a member of `e` where a check of `e` stopped holding, if one had.
  explainsLost(this: Mut<this>, e: Ref<Expr>, err: Mut<CompileError>): void {
    const key = this.writtenKey(e);
    if (key === undefined || this.factOf(key) !== undefined) return;
    const last = this.state.lost.findLast((l) => l.key === key);
    if (last === undefined) {
      const id = e.kind === "ident" ? this.locals().get(e) : undefined;
      const at = id !== undefined ? this.replacedInside(id) : undefined;
      if (at !== undefined)
        err.notes.push(
          noted(
            "check.closureReplaces",
            [this.cx.localOf(id!).name],
            at.start,
            at.end,
          ),
        );
      return;
    }
    const root = key.split(/[.[]/)[0]!;
    const name = root === "this" ? root : this.cx.localOf(keyId(root)).name;
    err.notes.push(
      noted(
        "check.lostNarrowing",
        [`${name}${key.slice(root.length as i64)}`],
        last.start,
        last.end,
      ),
    );
  }

  // An arrow function: its own type, and its body checked here, where it is written.
  /** @throws {CompileError} */
  closure(
    this: Mut<this>,
    e: Ref<Arrow>,
    expected: FunctionType | undefined,
    unsafeGiven: boolean | undefined,
    owningGiven: boolean | undefined,
  ): ClosureType {
    const unsafe = unsafeGiven === true;
    // An async arrow's future usually outlives the call making it, so it owns its captures.
    const owning = owningGiven === true || e.async;
    // The closure's body is its own copy, as the arena owns it beside the arrow.
    let value: Expr | undefined = undefined;
    const bodyNodeId = nextId(this.cx.tables.ids);
    let stmts: Stmt[] = [];
    if (!Array.isArray(e.body)) {
      const v = cloneExpr(e.body as Expr);
      stmts.push({
        id: nextId(this.cx.tables.ids),
        kind: "return",
        value: cloneExpr(v),
        start: v.start,
        end: v.end,
      });
      value = v;
    } else {
      for (const s of e.body as Stmt[]) stmts.push(cloneStmt(s));
      // Defaults lowered an expression body into statements ending in its return.
      const last = stmts.at(-1);
      if (
        last !== undefined &&
        last.kind === "return" &&
        last.value !== undefined &&
        this.cx.tables.arrowValues.has(last.value)
      )
        value = cloneExpr(last.value);
    }
    let params: Param[] = [];
    for (const p of e.params) params.push(cloneParam(p));
    // Lower a tuple-typed rest parameter on an arrow into positional parameters (plus a trailing
    // array rest if the tuple has one) and a prologue binding that constructs the tuple.
    if (params.length > 0 && params[params.length - 1]!.rest) {
      const restParam = cloneParam(params[params.length - 1]!);
      const fixedCount: usize = params.length - 1;
      if (
        restParam.pattern.kind === "ident" &&
        !restParam.comptime &&
        restParam.default === undefined &&
        restParam.modifiers.length === 0 &&
        restParam.decorators.length === 0
      ) {
        let restTuple: ObjectType | undefined = undefined;
        if (restParam.type !== undefined) {
          const resolved = this.cx.resolver().resolveType(restParam.type!);
          const lowered = this.cx.tables.typing.lower(resolved);
          if (this.cx.tables.typing.isTuple(lowered)) {
            const candidate = lowered as ObjectType;
            if (this.cx.tables.typing.tailOf(candidate).length === 0)
              restTuple = candidate;
          }
        }
        if (restTuple !== undefined) {
          const tr = this.cx.tables.typing.rec(restTuple);
          const elems = this.cx.tables.typing.elementsOf(restTuple);
          const req = tr.required ?? elems.length;
          const at = { start: restParam.start, end: restParam.end };
          params.pop();
          let tupleElems: Extract<Expr, { kind: "array" }>["elements"] = [];
          for (let j: usize = 0; j < elems.length; j++) {
            const hidden = `argument ${fixedCount + j}`;
            const hp: Param = {
              id: nextId(this.cx.tables.ids),
              pattern: {
                id: nextId(this.cx.tables.ids),
                kind: "ident",
                name: hidden,
                ...at,
              },
              type: undefined,
              optional: j >= req,
              rest: false,
              default: undefined,
              modifiers: [],
              decorators: [],
              comptime: false,
              ...at,
            };
            this.cx.tables.presetParams.set(cloneParam(hp), elems[j]!);
            params.push(hp);
            tupleElems.push({
              id: nextId(this.cx.tables.ids),
              kind: "ident",
              name: hidden,
              ...at,
            });
          }
          if (tr.rest !== undefined) {
            const hiddenRest = `argument ${fixedCount + elems.length}`;
            const hr: Param = {
              id: nextId(this.cx.tables.ids),
              pattern: {
                id: nextId(this.cx.tables.ids),
                kind: "ident",
                name: hiddenRest,
                ...at,
              },
              type: undefined,
              optional: false,
              rest: true,
              default: undefined,
              modifiers: [],
              decorators: [],
              comptime: false,
              ...at,
            };
            this.cx.tables.presetParams.set(
              cloneParam(hr),
              this.cx.tables.typing.arrayType(tr.rest),
            );
            params.push(hr);
            tupleElems.push({
              id: nextId(this.cx.tables.ids),
              kind: "spread",
              value: {
                id: nextId(this.cx.tables.ids),
                kind: "ident",
                name: hiddenRest,
                ...at,
              },
              ...at,
            });
          }
          const init: Expr = {
            id: nextId(this.cx.tables.ids),
            kind: "array",
            elements: tupleElems,
            start: at.start,
            end: at.end,
          };
          const decl: Declarator = {
            id: nextId(this.cx.tables.ids),
            target: clonePattern(restParam.pattern),
            type: cloneTypeNode(restParam.type!),
            init,
            ...at,
          };
          const binding: Stmt = {
            id: nextId(this.cx.tables.ids),
            kind: "let",
            keyword: "const",
            declarations: [decl],
            ...at,
          };
          this.cx.tables.prologues.add(cloneStmt(binding));
          stmts.unshift(binding);
        }
      }
    }
    const parent = this.instance().id;
    const self = this.cx.tables.nestedFunctions.get(e);
    const made: true | undefined = this.cx.tables.madeArrows.has(e)
      ? true
      : undefined;
    const givesRefs: true | undefined = this.cx.tables.elementArrows.has(e)
      ? true
      : undefined;
    const jsThrows: true | undefined = this.cx.tables.jsThrowing.has(e)
      ? true
      : undefined;
    const name = this.f().name;
    const marks = this.cx.tables.nestedMarks.get(e.id);
    const bodyId = this.cx.tables.arenas.addBody({
      id: bodyNodeId,
      name,
      params,
      returnType:
        e.returnType === undefined ? undefined : cloneTypeNode(e.returnType),
      throws: e.throws === undefined ? undefined : cloneTypeNode(e.throws),
      start: e.start,
      end: e.end,
      async: e.async ? true : undefined,
      blocking: marks?.blocking,
      noPanic: marks?.noPanic,
      constantTime: marks?.constantTime,
      signalSafe: marks?.signalSafe,
      noAlloc: marks?.noAlloc,
      contracts: cloneContracts(this.cx.tables.ids, marks?.contracts),
      hints: marks?.hints?.slice(),
      mustUse: marks?.mustUse,
      budget: marks?.budget,
      closure: {
        value,
        parent,
        expected,
        move: e.move || owning,
        unsafe,
        self,
        made,
        givesRefs,
        jsThrows,
      },
      body: stmts,
    }).bodyId;
    let siblings: usize = 0;
    for (const c of this.cx.closures)
      if (
        bodyOf(this.cx.tables.arenas, this.cx.tables.arenas.instanceOf(c))
          .closure!.parent === parent
      )
        siblings++;
    const symbol = `${this.instance().symbol}.closure${siblings}`;
    const bindings = new Map<string, Type>([...this.instance().bindings]);
    const concrete = this.instance().concrete;
    const depth = this.instance().depth;
    let added = this.cx.tables.arenas.addInstance({
      body: bodyId,
      symbol,
      bindings,
      concrete,
      depth,
      returns: "void",
      ...emptyTables(this.cx.tables.session.plain === true),
    });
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
    // One written where a check leaves nothing of a value never runs, so it isn't compiled.
    if (
      this.ruledOut() ||
      this.cx.tables.typing.unrunning > 0 ||
      this.instance().retired === true
    ) {
      this.cx.tables.arenas.instanceMut(innerId).retired = true;
      this.cx.unrunClosures = true;
    }
    const outerSight = this.cx.resolver().enterSight(this.state.sight);
    let innerPasses: usize = 0;
    try {
      for (;;) {
        this.cx.checkInstance(innerId, this.state, this.st, this.exprsState);
        if (this.cx.done.has(innerId)) break;
        innerPasses++;
        if (innerPasses > 4) {
          const innerBody = bodyOf(
            this.cx.tables.arenas,
            this.cx.tables.arenas.instanceOf(innerId),
          );
          throw catalogued(
            "E0104",
            "check.selfCallReturnType",
            [innerBody.name],
            innerBody.start,
            innerBody.end,
          );
        }
        const innerTree = bodyOf(
          this.cx.tables.arenas,
          this.cx.tables.arenas.instanceOf(innerId),
        ).tree;
        this.cx.forget(innerId);
        this.cx.closures.push(innerId);
        {
          let inst = this.cx.tables.arenas.instanceMut(innerId);
          inst.captures = new Map<LocalId, LocalId | "this">();
          inst.captureUses = new Map<LocalId, Expr>();
          inst.changed = new Set<LocalId>();
          inst.moved = new Set<LocalId>();
          inst.inner = undefined;
        }
        this.cx.tables.rewrites.startOver(innerTree);
      }
    } finally {
      this.cx.recursiveReturns.delete(innerId);
      this.cx.resolverState.sight = outerSight;
    }
    // Copies of the locals, which are only read here.
    const captured = [
      ...this.cx.tables.arenas.instanceOf(innerId).captures!,
    ].map(([alias, from]): [Local, Local | "this"] => [
      { ...this.cx.localOf(alias) },
      from === "this" ? from : { ...this.cx.localOf(from) },
    ]);
    const moved = [...this.cx.tables.arenas.instanceOf(innerId).moved!].map(
      (id): Local => ({ ...this.cx.localOf(id) }),
    );
    // A closure owning what it captures holds a nested function it uses as made here, so it
    // borrows what that function uses, as this body has it.
    if (
      e.async ||
      bodyOf(this.cx.tables.arenas, this.cx.tables.arenas.instanceOf(innerId))
        .closure!.move
    ) {
      for (const [, from] of captured) {
        if (from === "this" || !this.nestedLocal(from.localId)) continue;
        const of = this.cx.closureBodies.get(
          this.cx.tables.typing.lower(from.type) as ClosureType,
        )!;
        const nestedCaptures = [
          ...this.cx.tables.arenas.instanceOf(of).captures!,
        ];
        const nestedChanged = this.cx.tables.arenas.instanceOf(of).changed === undefined ? undefined : this.cx.tables.arenas.instanceOf(of).changed.clone();
        const changedAliases: LocalId[] =
          nestedChanged !== undefined ? [...nestedChanged] : [];
        let env: LocalId[] = [];
        for (const [alias, x] of nestedCaptures) {
          const at = cloneExpr(e);
          const mine = this.reach(x as LocalId, at);
          if (changedAliases.includes(alias))
            this.exprs().changesLocal(mine, "", "change", at, false);
          for (const assigns of changesIn(this.cx.tables.arenas, of, alias))
            this.notesChange(mine, assigns, at);
          env.push(mine);
        }
        const plain = this.cx.tables.session.plain === true;
        let held = this.instance();
        const before = held.made !== undefined ? held.made.get(e) : undefined;
        let made: { of: InstanceId; env: LocalId[] }[] =
          before !== undefined ? before : [];
        made.push({ of, env });
        if (held.made === undefined)
          held.made = new NodeMap<Expr, { of: InstanceId; env: LocalId[] }[]>();
        if (held.made !== undefined && plain) held.made.setId(e.id, made);
        else if (held.made !== undefined) held.made.set(cloneExpr(e), made);
      }
    }
    // A nested function runs whenever it is called, so it can't take over what it uses.
    const nested = this.cx.tables.nestedFunctions.get(e);
    // A `using` binding stays in its scope, which a closure holding it may outlive.
    const kept = captured.find(
      ([alias, from]) =>
        from !== "this" &&
        from.using === true &&
        (e.move || owning || moved.some((m) => m.localId === alias.localId)),
    );
    if (kept !== undefined) {
      const at = this.captureSpan(innerId, kept[0].localId, e);
      const held = this.cx.tables.typing.show(kept[0].type);
      throw catalogued(
        "E0215",
        nested !== undefined
          ? "check.usingCapturedNested"
          : "check.usingCapturedClosure",
        [kept[0].name, held, nested ?? ""],
        at.start,
        at.end,
      );
    }
    // An async closure's future starts with its own copy of what the closure holds. A value that
    // only moves has no copy to give it, so the one call such a closure has moves its captures
    // into its future; a nested function, which runs whenever it is called, can't do that.
    const movesIn = e.async
      ? captured.find(
          ([alias, from]) =>
            from !== "this" && this.cx.tables.typing.holdsMoveOnly(alias.type),
        )
      : undefined;
    if (movesIn !== undefined && nested !== undefined) {
      const at = this.captureSpan(innerId, movesIn[0].localId, e);
      throw catalogued(
        "E0202",
        "check.asyncNestedMovesIn",
        [nested, movesIn[0].name],
        at.start,
        at.end,
      );
    }
    if (nested !== undefined) {
      const self = captured.find(([, from]) => from === "this");
      if (self !== undefined)
        throw catalogued(
          "E0708",
          "check.nestedThis",
          [nested],
          this.captureSpan(innerId, self[0].localId, e).start,
          this.captureSpan(innerId, self[0].localId, e).end,
        );
      // An async one takes its own copy of what it uses when it is made, which a later change
      // to a `let` wouldn't reach, as it would in JavaScript.
      const changing = e.async
        ? captured.find(
            ([, from]) => from !== "this" && from.mutable && !from.param,
          )
        : undefined;
      if (changing !== undefined)
        throw catalogued(
          "E0210",
          "check.asyncNestedLaterCopy",
          [nested, changing[0].name],
          this.captureSpan(innerId, changing[0].localId, e).start,
          this.captureSpan(innerId, changing[0].localId, e).end,
        );
      if (e.async)
        for (const [alias, from] of captured)
          if (from !== "this" && from.param && from.mutable)
            this.state.copiedParams.push({
              local: { ...from },
              nested,
              at: this.captureSpan(innerId, alias.localId, e),
            });
      if (moved.length > 0) {
        const first: Ref<Local> = moved[0]!;
        throw catalogued(
          "E0202",
          "check.nestedMoves",
          [nested, first.name],
          this.captureSpan(innerId, first.localId, e).start,
          this.captureSpan(innerId, first.localId, e).end,
        );
      }
    }
    // A shared value's `update` callback lends its parameter only through its fields.
    if (
      this.f().closure?.expected !== undefined &&
      this.cx.tables.typing.sharedCallbacks.has(this.f().closure!.expected!)
    ) {
      for (const [alias, from] of captured) {
        const ref = from === "this" ? undefined : this.cx.recOf(from.type);
        const held =
          from === "this"
            ? undefined
            : ref?.kind === "ref"
              ? ref.to
              : from.type;
        if (
          from !== "this" &&
          from.param &&
          held !== undefined &&
          this.cx.tables.typing.interiorMutable(held)
        ) {
          const at = this.captureSpan(innerId, alias.localId, e);
          const key = this.cx.tables.typing.rcCallbacks.has(
            this.f().closure!.expected!,
          )
            ? "check.rcUpdateCapture"
            : "check.sharedUpdateCapture";
          throw catalogued("E0304", key, [alias.name], at.start, at.end);
        }
      }
    }
    // A closure holds what it moves, or everything under `move`, and borrows the rest; `this`
    // is a reference either way.
    // In an instance, what a type parameter stands for is laid out.
    let fields: Field[] = [];
    for (const [alias, from] of captured) {
      const lent = lentOnOf(this.cx.tables.arenas, innerId, alias.localId);
      const changes =
        lent.length > 0 ||
        this.cx.tables.arenas.instanceOf(innerId).changed!.has(alias.localId);
      for (const path of lent)
        this.changesPath(
          from === "this" ? from : from.localId,
          path,
          "mutably borrow",
          e,
        );
      const takes = this.cx.tables.arenas
        .instanceOf(innerId)
        .moved!.has(alias.localId);
      const held =
        from === "this"
          ? this.cx.tables.typing.refType(this.st.self!.type, changes)
          : e.move || owning || takes
            ? from.type
            : this.cx.tables.typing.refType(from.type, changes);
      fields.push({ name: alias.name, type: this.laidOut(concrete, held) });
    }
    // Calling an async arrow gives its future, whose frame holds a copy of what it captured.
    // An async arrow's call only makes its future, which carries what it throws.
    const futureOf = this.cx.tables.arenas.instanceOf(innerId).future;
    const thrown = this.cx.tables.arenas.instanceOf(innerId).throws;
    const brandedReturns =
      this.cx.tables.arenas.instanceOf(innerId).branded?.returns;
    const throws =
      futureOf !== undefined
        ? undefined
        : thrown !== undefined
          ? this.laidOut(concrete, thrown)
          : undefined;
    let names: string[] = [];
    let paramTypes: Type[] = [];
    const bodyParams = this.cx.tables.arenas.bodyOf(bodyId).params.clone();
    for (const p of bodyParams) {
      const left = p.optional || this.cx.tables.defaulted.has(p);
      names.push(`${writtenName(this.cx.tables, p)}${left ? "?" : ""}`);
      const id = this.cx.tables.arenas.instanceOf(innerId).locals.get(p)!;
      const brandedParams =
        this.cx.tables.arenas.instanceOf(innerId).branded?.params;
      const branded =
        brandedParams !== undefined ? brandedParams.get(id) : undefined;
      paramTypes.push(
        branded !== undefined ? branded : this.cx.localOf(id).type,
      );
    }
    const returns: Type =
      futureOf !== undefined
        ? futureOf
        : brandedReturns !== undefined
          ? brandedReturns
          : this.cx.tables.arenas.instanceOf(innerId).returns;
    let movedName: string | undefined =
      moved.length > 0
        ? moved[0]!.name
        : movesIn !== undefined
          ? movesIn[0].name
          : undefined;
    if (movedName === "%") {
      const movedType = moved.length > 0 ? moved[0]!.type : movesIn![0].type;
      const raw = this.cx.recOf(movedType);
      const inner = raw?.kind === "ref" ? this.cx.recOf(raw.to) : raw;
      if (inner?.kind === "closure") {
        if (
          inner.once !== undefined &&
          inner.once !== "" &&
          inner.once !== "%"
        ) {
          movedName = inner.once;
        } else {
          const moveField = inner.fields.find(
            (f) =>
              f.name !== "%" && this.cx.tables.typing.holdsMoveOnly(f.type),
          );
          if (moveField !== undefined) movedName = moveField.name;
        }
      }
    }
    const rest =
      bodyParams.length > 0 && bodyParams[bodyParams.length - 1]!.rest;
    const closureType = this.cx.tables.typing.closureType(
      names,
      paramTypes,
      returns,
      fields,
      movedName,
      this.cx.tables.arenas.instanceOf(innerId).concrete,
      throws,
      rest,
      this.cx.tables.constructArrows.has(e),
    );
    const type = madeBy(
      this.cx.tables.typing,
      closureType,
      this.cx.tables.arenas.instanceOf(innerId).symbol,
    );
    // Printed as Node prints it: an async one, or one standing for an async function, as such.
    const shownName = this.cx.tables.arrowNames.get(e);
    const runsAsync =
      e.async ||
      (this.cx.tables.madeArrows.has(e) &&
        this.cx.tables.typing.kindOf(returns) === "future");
    this.cx.tables.typing.functionLabels.set(
      closureType,
      `${runsAsync ? "AsyncFunction" : "Function"}${shownName !== undefined && shownName !== "" ? `: ${shownName}` : " (anonymous)"}`,
    );
    // One throwing what the function type it is given as doesn't take can't be given as it.
    const given =
      expected !== undefined ? this.cx.tables.typing.rec(expected) : undefined;
    const givenThrows = given !== undefined ? given.throws : undefined;
    const givenReturns = given !== undefined ? given.returns : undefined;
    if (
      expected !== undefined &&
      givenReturns !== undefined &&
      throws !== undefined &&
      e.throws !== undefined &&
      !this.cx.tables.typing.openThrows.has(expected) &&
      jsThrows !== true &&
      !(
        givenThrows !== undefined &&
        this.cx.tables.typing.fits(throws, givenThrows)
      )
    ) {
      const args = [
        this.cx.tables.typing.show(throws),
        this.cx.tables.typing.show(expected),
        givenThrows !== undefined
          ? this.cx.tables.typing.show(givenThrows)
          : "",
      ];
      throw catalogued(
        "E0602",
        givenThrows !== undefined
          ? "check.closureThrowsGiven"
          : "check.closureThrowsGivenNothing",
        args,
        e.throws.start,
        e.throws.end,
      );
    }
    // An async one's future throws, which only a function type whose Promise throws as much takes.
    const failing =
      futureOf !== undefined
        ? this.cx.tables.typing.rec(futureOf).throws
        : undefined;
    const promised =
      givenReturns !== undefined
        ? this.cx.tables.typing.promiseThrows(givenReturns)
        : undefined;
    if (
      expected !== undefined &&
      givenReturns !== undefined &&
      failing !== undefined &&
      !this.cx.tables.typing.openThrows.has(expected) &&
      this.cx.tables.typing.promiseElement(givenReturns) !== undefined &&
      !(promised !== undefined && this.cx.tables.typing.fits(failing, promised))
    ) {
      const raised = this.cx.tables.arenas.instanceOf(innerId).raisedAt;
      const at =
        e.throws !== undefined
          ? { start: e.throws.start, end: e.throws.end }
          : raised !== undefined
            ? { start: raised.start, end: raised.end }
            : { start: e.start, end: e.end };
      const args = [
        this.cx.tables.typing.show(failing),
        this.cx.tables.typing.show(expected),
        promised !== undefined ? this.cx.tables.typing.show(promised) : "",
      ];
      throw catalogued(
        "E0602",
        promised !== undefined
          ? "check.asyncClosureThrowsOther"
          : "check.asyncClosureThrows",
        args,
        at.start,
        at.end,
      );
    }
    // Each run of a timer's function would start from the closures it holds as they were given.
    if (this.cx.tables.timerWrappers.has(e))
      for (const [alias, from] of captured) {
        const lost =
          from === "this" ? undefined : this.changedInside(from.type);
        if (lost === undefined) continue;
        const at = this.captureSpan(innerId, alias.localId, e);
        throw catalogued(
          "E0210",
          "check.timerCapturedChange",
          [lost],
          at.start,
          at.end,
        );
      }
    // Each call's future works on its own copy of the captures, so a change would be lost.
    const changed =
      e.async && this.cx.tables.arenas.instanceOf(innerId).changed!.size > 0
        ? {
            ...this.cx.localOf(
              [...this.cx.tables.arenas.instanceOf(innerId).changed!][0]!,
            ),
          }
        : undefined;
    if (changed !== undefined) {
      const at = this.captureSpan(innerId, changed.localId, e);
      if (this.cx.tables.timerWrappers.has(e))
        throw catalogued(
          "E0210",
          "check.timerCapturedChange",
          [changed.name],
          at.start,
          at.end,
        );
      throw catalogued(
        "E0210",
        "check.asyncArrowCapturedChange",
        [changed.name],
        at.start,
        at.end,
      );
    }
    // Its future holds the captures as it holds parameters, for what crosses threads.
    const innerFuture = this.cx.tables.arenas.instanceOf(innerId).future;
    if (innerFuture !== undefined && !this.state.stopped) {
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
  closureParam(
    this: Mut<this>,
    p: Ref<Param>,
    i: usize,
    expected: FunctionType | undefined,
  ): Type {
    const takes =
      expected !== undefined
        ? this.cx.tables.typing.rec(expected).params
        : undefined;
    const given =
      takes !== undefined && i < takes.length ? takes[i] : undefined;
    if (
      expected !== undefined &&
      takes !== undefined &&
      given === undefined &&
      p.type === undefined
    ) {
      const n = takes.length;
      throw catalogued(
        "E0506",
        n === 1 ? "check.closureExtraParamOne" : "check.closureExtraParam",
        [this.cx.tables.typing.show(expected), `${n}`, paramName(p)],
        p.start,
        p.end,
      );
    }
    if (p.comptime)
      throw unsupported("unsupported.comptimeParametersOnClosures", p);
    // A function type gathering its last arguments into an array is met by a closure that gathers them too.
    const gathers =
      expected !== undefined &&
      takes !== undefined &&
      this.cx.tables.typing.rec(expected).rest === true &&
      i + 1 === takes.length;
    if (gathers && !p.rest)
      throw new CompileError(
        "E0506",
        `'${this.cx.tables.typing.show(expected!)}' gathers its last arguments into an array, so this closure takes them as '...${paramName(p)}'`,
        p.start,
        p.end,
      );
    if (p.rest && expected !== undefined && !gathers)
      throw new CompileError(
        "E0506",
        `'${this.cx.tables.typing.show(expected)}' passes its arguments one by one, so this closure can't gather them into '...${paramName(p)}'`,
        p.start,
        p.end,
      );
    const plain =
      !p.optional &&
      p.default === undefined &&
      p.modifiers.length === 0 &&
      p.decorators.length === 0 &&
      paramName(p) !== "this";
    // A declared function's parameter, named as a value, is typed where the function is declared.
    // A closure is one compiled function, so a function it takes is a stored callable.
    const written =
      this.cx.tables.presetParams.get(p) ??
      (p.type === undefined && given !== undefined && plain
        ? given
        : this.cx.resolver().paramType(p));
    const w = this.cx.recOf(written);
    const type =
      w?.kind === "function" && w.generic === undefined
        ? this.cx.tables.typing.stored(written)
        : written;
    const to = this.cx.isRef(type) ? this.cx.tables.typing.rec(type).to : type;
    if (this.cx.kindOf(to) === "interface")
      throw unsupported("unsupported.closureParametersInterfaceTypes", p);
    return type;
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
  scopedAssuming(
    this: Mut<this>,
    proven: Ref<Facts>,
    owner: usize,
    field: string,
    stmts: Ref<Stmt[]>,
  ): Facts {
    this.assumeFacts(new Map<string, Type>([...proven]));
    try {
      return this.scoped(owner, field, stmts);
    } finally {
      this.forgetFacts();
    }
  }

  // Marks the generator being checked as one whose `return()` may throw, when `at` leaves the
  // outermost `finally` around it: a jump to the `target`th place open or an error to the `handler`th,
  // counted from 1, 0 for neither. `return()` runs only a `finally` whose `try` a `yield` stops in.
  private throwsLate(
    this: Mut<this>,
    at: Span,
    target: usize,
    handler: usize,
  ): void {
    const generator = this.state.generatorType;
    if (generator === undefined || this.state.finalizers.length === 0) return;
    const left: Ref<Finalizer> = this.state.finalizers[0]!;
    if (!left.yields || target > left.targets || handler > left.handlers)
      return;
    const r = this.cx.tables.typing.rec(generator);
    if (r.kind === "generator" && r.throwsLate === undefined)
      this.cx.tables.typing.setRec(generator, { ...r, throwsLate: at });
  }

  /** @throws {CompileError} */
  jumpTarget(this: Mut<this>, s: Ref<Jump>): Stmt {
    const fits = (t: Ref<Target>) =>
      s.label === undefined
        ? t.kind === "loop" || (s.kind === "break" && t.kind === "switch")
        : t.label === s.label;
    let at = this.state.targets.length;
    while (
      at > 0 &&
      !(
        this.state.targets[at - 1]!.kind === "arm" ||
        fits(this.state.targets[at - 1]!)
      )
    )
      at--;
    this.throwsLate({ start: s.start, end: s.end }, at, 0);
    const found: Ref<Target> | undefined =
      at > 0 ? this.state.targets[at - 1] : undefined;
    // A match arm is a body of its own, as an arrow's is.
    if (found?.kind === "arm" && this.state.targets.some((t) => fits(t))) {
      throw catalogued("E0604", "check.armJump", [s.kind], s.start, s.end);
    }
    const target = found?.kind === "arm" ? undefined : found;
    if (s.label === undefined) {
      if (target !== undefined) return cloneStmt(target.stmt);
      throw catalogued(
        "E0604",
        s.kind === "break" ? "check.breakOutside" : "check.continueOutside",
        [],
        s.start,
        s.end,
      );
    }
    if (target === undefined) {
      let labels: string[] = [];
      for (const t of this.state.targets)
        if (t.label !== undefined) labels.push(t.label!);
      throw catalogued(
        "E0604",
        "check.labelNotFound",
        [s.label, didYouMean(s.label, labels)],
        s.start,
        s.end,
      );
    }
    if (s.kind === "break") return cloneStmt(target.stmt);
    if (target.loop === undefined)
      throw catalogued("E0604", "check.continueLabel", [], s.start, s.end);
    return cloneStmt(target.loop);
  }

  // Whether control never reaches the end of these statements, leaving by `return`, `break`
  // or `continue`.
  // Whether a check made here rules out what a variable or field holds, which the narrowing
  // marks by giving it the type `never`.
  ruledOut(): boolean {
    return this.state.facts.some((m) => [...m.values()].includes("never"));
  }

  leaves(stmts: Ref<Stmt[]>): boolean {
    const last = stmts.at(-1);
    if (
      alwaysReturns(
        stmts,
        this.cx.broken,
        this.cx.continued,
        this.cx.exhaustive,
      ) ||
      last?.kind === "break" ||
      last?.kind === "continue" ||
      (last?.kind === "block" && this.leaves(last.body))
    )
      return true;
    // A list checked before ends with the scope an `await using` declaration opened, and what
    // awaits its disposer after it: it leaves when the scope's own statements do.
    if (stmts.length < 2 || last === undefined || !endsAwaited(last))
      return false;
    const scope: Ref<Stmt> = stmts[stmts.length - 2]!;
    return scope.kind === "try"
      ? this.leaves(scope.block)
      : scope.kind === "block" && this.leaves(scope.body);
  }

  /** @throws {CompileError} */
  scoped(
    this: Mut<this>,
    owner: usize,
    field: string,
    stmts: Ref<Stmt[]>,
  ): Facts {
    this.pushScope(new Map<string, LocalId>());
    const ends = this.statements(owner, field, stmts, false);
    this.popScope();
    return ends;
  }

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
  ): void {
    // A destructuring's own variable, named for its pattern, may repeat; nothing names it.
    if (
      this.innerScope().has(name) &&
      !name.startsWith("[") &&
      !name.startsWith("{")
    )
      throw catalogued(
        "E0402",
        "check.redeclare",
        [name],
        node.start,
        node.end,
      );
    const where = at ?? node.start;
    const outer = this.peek(name);
    // A lowering's copy of a binding is declared where the binding is, and names a compiler made up
    // aren't identifiers.
    if (outer !== undefined && SHADOWABLE.test(name)) {
      const outerAt = this.cx.localOf(outer).at;
      if (outerAt !== undefined && outerAt !== where)
        this.told().shadows.push({ name, at: where, outer: outerAt });
    }
    const localId = this.cx.tables.arenas.addLocal({
      name,
      type,
      mutable,
      param,
      id: this.cx.nextLocal++,
      constAt,
      at: where,
    }).localId;
    const depth = this.scopeList().length;
    this.state.depths.set(localId, depth);
    this.innerScope().set(name, localId);
    this.cx.tables.declarations.add(node.id);
    if (this.cx.tables.session.plain !== true) this.locals().set(node, localId);
    else {
      const id = node.id;
      const kept = declaringName(node);
      if (kept === undefined) this.locals().setId(id, localId);
      else this.locals().set(kept, localId);
    }
  }

  lookup(
    this: Mut<this>,
    name: string,
    at: Ref<Expr | ObjectProp> | undefined,
  ): LocalId | undefined {
    for (
      let k = this.scopeList().length;
      k > (this.state.hidden ? 1 : 0);
      k--
    ) {
      const i = k - 1;
      const local = this.scopeList()[i]!.get(name);
      if (local !== undefined) return local;
    }
    const outside =
      this.state.outer !== undefined
        ? this.outerChecker().lookup(name, at)
        : undefined;
    if (outside === undefined) return undefined;
    // A local generic function holds nothing to capture.
    return this.cx.localOf(outside).generic !== undefined
      ? outside
      : this.capture(outside, at);
  }

  // Whether a binding is the one a sync nested function's declaration makes, or a closure's
  // capture of it.
  nestedLocal(this: Mut<this>, lId: LocalId): boolean {
    const written = this.cx.localOf(lId).type;
    const type = this.cx.tables.typing.lower(written);
    const closure = this.cx.recOf(type);
    if (!this.cx.tables.nestedBindings.has(lId) || closure?.kind !== "closure")
      return false;
    const nested = this.cx.tables.arenas.instanceOf(
      this.cx.closureBodies.get(type as ClosureType),
    );
    return (
      nested === undefined ||
      bodyOf(this.cx.tables.arenas, nested).async !== true
    );
  }

  peek(this: Mut<this>, name: string): LocalId | undefined {
    for (
      let k = this.scopeList().length;
      k > (this.state.hidden ? 1 : 0);
      k--
    ) {
      const i = k - 1;
      const local = this.scopeList()[i]!.get(name);
      if (local !== undefined) return local;
    }
    return this.state.outer !== undefined
      ? this.outerChecker().peek(name)
      : undefined;
  }

  inScope(this: Mut<this>): string[] {
    let out: string[] = [];
    for (
      let i: usize = this.state.hidden ? 1 : 0;
      i < this.scopeList().length;
      i++
    )
      for (const name of this.scopeList()[i]!.keys()) out.push(name);
    if (this.state.outer !== undefined)
      for (const name of this.outerChecker().inScope()) out.push(name);
    return out;
  }

  // By the binding itself, not its name, which a body in between may have taken for another.
  reach(
    this: Mut<this>,
    l: LocalId,
    at: Ref<Expr | ObjectProp> | undefined,
  ): LocalId {
    if (
      this.capturesHas(l) ||
      this.scopeList().some((scope) => [...scope.values()].includes(l))
    )
      return l;
    if (this.state.outer === undefined) return l;
    const reached = this.outerChecker().reach(l, at);
    return this.capture(reached, at);
  }

  // A generic function written in a body, or a generic arrow a const holds, is a generic
  // function of its own, instantiated per call, taking what it uses of the body around it.
  /** @throws {CompileError} */
  lift(
    this: Mut<this>,
    s: Ref<Stmt>,
    name: string,
    fn: Func,
    overloaded: boolean,
  ): undefined {
    this.lifted(
      cloneStmt(s),
      name,
      fn,
      `'${name}'`,
      overloaded,
      undefined,
      undefined,
    );
    const empty = this.cx.tables.rewrites.replaceStmt(s, {
      id: 0,
      kind: "empty",
      start: s.start,
      end: s.end,
    });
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
    const symbol = this.lifted(
      cloneStmt(s),
      fn.name,
      fn,
      `'${name}'`,
      true,
      name,
      target,
    );
    const id = this.cx.byName.get(symbol)!;
    const had = this.cx.tables.arenas.bodyOf(implementation).overloads === undefined ? undefined : this.cx.tables.arenas.bodyOf(implementation).overloads.clone();
    let ids: BodyId[] = had !== undefined ? had!.slice() : [];
    if (!ids.includes(id)) ids.push(id);
    // In the order the signatures are written, which messages list and calls try them in, whatever
    // order the statements were checked in.
    let starts = new Map<BodyId, i64>();
    for (const b of ids)
      starts.set(b, this.cx.tables.arenas.bodyOf(b).start as i64);
    ids.sort((a, b) => starts.get(a)! - starts.get(b)!);
    let body = this.cx.tables.arenas.bodyMut(implementation);
    body.overloads = ids;
    const empty = this.cx.tables.rewrites.replaceStmt(s, {
      id: 0,
      kind: "empty",
      start: s.start,
      end: s.end,
    });
    return this.statement(empty) as undefined;
  }

  // Whether a function written in a body takes an interface, or a reference to one, which makes
  // it generic as a declared function's interface parameter does: one instance per concrete type.
  /** @throws {CompileError} */
  takesInterface(this: Mut<this>, params: Ref<Param[]>): boolean {
    for (const p of params) {
      if (
        p.type === undefined ||
        p.optional ||
        p.rest ||
        p.default !== undefined
      )
        continue;
      const t = this.cx.resolver().resolveType(p.type!);
      const to = this.cx.isRef(t) ? this.cx.tables.typing.rec(t).to : t;
      if (this.cx.kindOf(to) === "interface") return true;
    }
    return false;
  }

  // A generic arrow written as a value is a generic function of its own, as one a const holds
  // is, and the arrow becomes its name.
  /** @throws {CompileError} */
  liftArrow(this: Mut<this>, e: Ref<Extract<Expr, { kind: "arrow" }>>): Expr {
    const made = arrowFunction(this.cx.tables.ids, "", { ...e }, e);
    const symbol = this.lifted(
      cloneExpr(e),
      "",
      made,
      "this arrow",
      false,
      undefined,
      undefined,
    );
    return this.cx.tables.rewrites.replace(e, {
      id: 0,
      kind: "ident",
      name: symbol,
      start: e.start,
      end: e.end,
    });
  }

  // The names the scope of a generic class's instance gives its type parameters.
  scopeNames(): string[] {
    const scope = this.f().scope === undefined ? undefined : this.f().scope.clone();
    return scope === undefined ? [] : [...scope.keys()];
  }

  // Lifts a generic or overloaded function out of the body around it, once per place it is
  // written. `who` names it in messages. An overload signature's function calls its
  // implementation, `implName`, by `implSymbol`, the name that was lifted to. Whether it is
  // overloaded comes from the caller: `fn` is an implicit type parameter, and an argument made by
  // spreading a statement has no `overloadNames` or `signature` field to read here.
  /** @throws {CompileError} */
  lifted(
    this: Mut<this>,
    key: Stmt | Expr,
    name: string,
    fn: Func,
    who: string,
    overloaded: boolean,
    implName: string | undefined,
    implSymbol: string | undefined,
  ): string {
    const implFrom = implName ?? "";
    let used = this.liftedUses(
      fn,
      name,
      who,
      liftKind(fn, overloaded),
      !overloaded && name !== "",
      implFrom,
      [],
    );
    const known = this.cx.tables.liftedFunctions.get(key);
    if (known !== undefined) return known.symbol;
    const symbol = this.liftSymbol(name, fn.start);
    used.siblings.set(name, { symbol, env: used.env.slice() });
    const replaces = this.replacedIn(
      [fn.body.slice()],
      [name, ...fn.params.flatMap((p) => patternNames(p.pattern))],
      used.env,
      used.siblings,
      implSymbol,
    );
    this.liftedAs(
      key,
      name,
      fn,
      symbol,
      used.env,
      used.siblings,
      implFrom,
      implSymbol ?? "",
      replaces,
    );
    return symbol;
  }

  // The locals lifted functions take that they may give another member: any they do more than
  // read, or pass on to a function lifted before them that may.
  private replacedIn(
    this: Mut<this>,
    bodies: Ref<Stmt[][]>,
    names: Ref<string[]>,
    env: Ref<string[]>,
    siblings: Ref<Map<string, { symbol: string; env: string[] }>>,
    impl: string | undefined,
  ): string[] {
    let called: string[] = impl !== undefined ? [impl] : [];
    for (const s of siblings.values()) called.push(s.symbol);
    const shared = this.takesShared(calledIn(bodies, names));
    let out: string[] = [];
    for (const n of env) {
      const lId = this.lookup(n, undefined)!;
      const type = this.cx.localOf(lId).type;
      const mutable = this.cx.localOf(lId).mutable;
      const r = this.cx.recOf(type);
      // Lent shared, or as the shared reference it is, so the function can't give it another.
      if (!(r?.kind === "ref" ? r.mutable : mutable)) continue;
      let replaced = bodies.some((b) => !onlyReads(b, n, shared));
      for (const symbol of called) {
        const body = this.cx.byName.get(symbol);
        if (body === undefined) continue;
        const theirs = this.cx.tables.arenas.bodyOf(body).replaces === undefined ? undefined : this.cx.tables.arenas.bodyOf(body).replaces.clone();
        if (theirs !== undefined && theirs.includes(n)) replaced = true;
      }
      if (replaced) out.push(n);
    }
    return out;
  }

  // Which parameters each of these functions of the program takes as `Ref`, with `console` when it
  // is the global one. A name a local has is left out.
  private takesShared(
    this: Mut<this>,
    called: string[],
  ): Map<string, boolean[]> {
    let shared = new Map<string, boolean[]>();
    for (const n of called) {
      if (this.lookup(n, undefined) !== undefined) continue;
      const id = this.cx.byName.get(n);
      if (n === "console") {
        if (id === undefined && !this.cx.classes.has(n)) shared.set(n, []);
        continue;
      }
      if (id === undefined) continue;
      const body = this.cx.tables.arenas.bodyOf(id);
      if (body.overloads !== undefined) continue;
      shared.set(
        n,
        body.params.map((p) => p.type?.kind === "ref" && p.type.name === "Ref"),
      );
    }
    return shared;
  }

  // A group of nested functions that call each other, lifted together when the first of them is
  // met: each takes every local any of them uses, so each can pass them on to the others.
  /** @throws {CompileError} */
  liftGroup(this: Mut<this>, s: Ref<Stmt>): undefined {
    if (!this.cx.tables.liftedFunctions.has(s)) {
      let members: Stmt[] = [];
      const group = this.state.groups.get(s.id)!;
      for (const m of group) members.push(cloneStmt(m));
      let names: string[] = [];
      for (const m of members) if (m.kind === "function") names.push(m.name);
      let env: string[] = [];
      let siblings = new Map<string, { symbol: string; env: string[] }>();
      for (const m of members) {
        if (m.kind !== "function" || m.body === undefined) continue;
        const used = this.liftedUses(
          { ...m, body: m.body.slice() },
          m.name,
          `'${m.name}'`,
          liftKind({ ...m, body: m.body.slice() }, false),
          true,
          "",
          names,
        );
        for (const n of used.env) if (!env.includes(n)) env.push(n);
        for (const [n, l] of used.siblings)
          siblings.set(n, { symbol: l.symbol, env: l.env.slice() });
      }
      for (const m of members)
        if (m.kind === "function")
          siblings.set(m.name, {
            symbol: this.liftSymbol(m.name, m.start),
            env: env.slice(),
          });
      let bodies: Stmt[][] = [];
      let declared = names.slice();
      for (const m of members)
        if (m.kind === "function" && m.body !== undefined) {
          bodies.push(m.body.slice());
          for (const p of m.params)
            for (const n of patternNames(p.pattern)) declared.push(n);
        }
      const replaces = this.replacedIn(
        bodies,
        declared,
        env,
        siblings,
        undefined,
      );
      for (const m of members) {
        if (m.kind !== "function" || m.body === undefined) continue;
        this.liftedAs(
          cloneStmt(m),
          m.name,
          { ...m, body: m.body.slice() },
          siblings.get(m.name)!.symbol,
          env,
          siblings,
          "",
          "",
          replaces,
        );
      }
    }
    const empty = this.cx.tables.rewrites.replaceStmt(s, {
      id: 0,
      kind: "empty",
      start: s.start,
      end: s.end,
    });
    return this.statement(empty) as undefined;
  }

  // The locals of this body a function lifted out of it takes, and the functions lifted before it
  // that it calls, after refusing what it can't take. It is checked apart from the body around
  // it, so a name that body declares anywhere, before or after, a sibling generic function or a
  // type parameter included, would mean something else inside it. A named function takes the
  // locals in sight that it uses as parameters of its own, and calls a function lifted before it
  // in sight by what it was lifted to, passing on what that one takes. `group` names the
  // functions lifted with it, which it calls as they are lifted.
  /** @throws {CompileError} */
  liftedUses(
    this: Mut<this>,
    fn: Ref<Func>,
    name: string,
    who: string,
    kind: string,
    capturing: boolean,
    implName: string,
    group: Ref<string[]>,
  ): {
    env: string[];
    siblings: Map<string, { symbol: string; env: string[] }>;
  } {
    if (
      holdsNode(
        { of: "stmts", node: fn.body },
        (n) => n.of === "expr" && n.node.kind === "this",
      )
    ) {
      throw catalogued(
        "E0409",
        liftedKey(kind, "This"),
        [who],
        fn.start,
        fn.end,
      );
    }
    // Names are added one by one: fishc 0.1.5, which builds this source, leaves a call spread into
    // a literal in this generic method untyped, and its codegen can't compile it.
    let around = new Set<string>();
    for (const n of declaredIn(this.f(), this.statementsHere())) around.add(n);
    for (const n of this.scopeNames()) around.add(n);
    for (const scope of this.scopeList())
      for (const n of scope.keys()) around.add(n);
    let env: string[] = [];
    let siblings = new Map<string, { symbol: string; env: string[] }>();
    // A name it declares in an inner block, a loop's variable say, may still mean a local in
    // sight elsewhere in it, so only one with none in sight is its own.
    const ownNames = declaredIn(fn, fn.body);
    let uses: string[] = [];
    for (const n of freeNames(fn.params, fn.body)) uses.push(n);
    for (let k: usize = 0; k < uses.length; k++) {
      const n = uses[k]!;
      if (
        n === name ||
        n === implName ||
        group.includes(n) ||
        env.includes(n) ||
        siblings.has(n)
      )
        continue;
      const local = this.lookup(n, undefined);
      if ((!around.has(n) || ownNames.has(n)) && local === undefined) continue;
      const sibling =
        capturing && local !== undefined
          ? this.cx.localOf(local).generic
          : undefined;
      if (sibling !== undefined) {
        const lifted = this.cx.tables.arenas.bodyOf(sibling);
        const takes: string[] =
          lifted.env !== undefined ? lifted.env.slice() : [];
        siblings.set(n, { symbol: lifted.name, env: takes.slice() });
        for (const m of takes) uses.push(m);
        continue;
      }
      const type = local !== undefined ? this.cx.localOf(local).type : "void";
      if (
        !capturing ||
        local === undefined ||
        this.cx.tables.nestedBindings.has(local) ||
        !isConcrete(this.cx.tables.typing, type)
      )
        throw catalogued(
          "E0409",
          liftedKey(kind, "OuterName"),
          [who, n],
          fn.start,
          fn.end,
        );
      env.push(n);
    }
    const outer = (n: AnyNode) => {
      if (n.of !== "typeNode" || n.node.kind !== "ref") return false;
      const name = n.node.name;
      return around.has(name) && !fn.typeParams.some((p) => p.name === name);
    };
    const typed =
      fn.params.some((p) => holdsNode({ of: "param", node: p }, outer)) ||
      (fn.returnType !== undefined &&
        holdsNode({ of: "typeNode", node: fn.returnType }, outer)) ||
      holdsNode({ of: "stmts", node: fn.body }, outer);
    if (typed)
      throw catalogued(
        "E0409",
        liftedKey(kind, "OuterTypes"),
        [who],
        fn.start,
        fn.end,
      );
    return { env, siblings };
  }

  // Named by where it sits in the body around it, so it keeps its name whatever was lifted before
  // it, and by its place in the file when two bodies named alike lift at the same place.
  liftSymbol(this: Mut<this>, name: string, start: usize): string {
    const enclosing = this.f();
    const symbol = `${enclosing.name}.${name !== "" ? name : "arrow"}+${start - enclosing.start}`;
    if (!this.cx.byName.has(symbol)) return symbol;
    let apart = `${symbol}@${start}`;
    // Each instance with a body of its own lifts the function anew.
    for (let k = 2; this.cx.byName.has(apart); k++)
      apart = `${symbol}@${start}.${k}`;
    return apart;
  }

  // Adds a lifted function as `symbol`, taking the locals `env` names after its own parameters.
  // Its calls of itself and of `siblings` call what they were lifted to, passing on what each
  // takes; an overload signature's function calls its implementation, `implFrom`, as `implTo`.
  liftedAs(
    this: Mut<this>,
    key: Stmt | Expr,
    name: string,
    fn: Func,
    symbol: string,
    env: Ref<string[]>,
    siblings: Ref<Map<string, { symbol: string; env: string[] }>>,
    implFrom: string,
    implTo: string,
    replaces: Ref<string[]>,
  ): void {
    const id = nextId(this.cx.tables.ids);
    let rewrites = new Rewrites();
    walk({ of: "stmts", node: fn.body }, (n) => {
      if (
        n.of === "expr" &&
        n.node.kind === "call" &&
        n.node.callee.kind === "ident" &&
        siblings.has(n.node.callee.name)
      ) {
        const callee: Ref<Extract<Expr, { kind: "ident" }>> = n.node.callee;
        let args: Expr[] = n.node.args.slice();
        const to = siblings.get(callee.name)!;
        for (const m of to.env)
          args.push({
            id: nextId(this.cx.tables.ids),
            kind: "ident",
            name: m,
            start: callee.start,
            end: callee.end,
          });
        rewrites.replace(n.node, {
          ...n.node,
          callee: { ...callee, name: to.symbol },
          args,
        });
      }
      if (
        implTo !== "" &&
        n.of === "expr" &&
        n.node.kind === "call" &&
        n.node.callee.kind === "ident" &&
        n.node.callee.name === implFrom
      )
        rewrites.replace(n.node.callee, {
          ...n.node.callee,
          name: implTo,
        });
    });
    let statements = fn.body.slice();
    rebuiltStmts(statements, rewrites);
    this.cx.tables.liftedFunctions.set(key, { name, symbol });
    let params: Param[] = fn.params.slice();
    let scope = new Map<string, Type>();
    for (const n of env) {
      const lId = this.lookup(n, undefined)!;
      // Named apart from any type, as a name with a space in it can't be written.
      const held = `typeof ${n}`;
      const t = this.cx.localOf(lId).type;
      const mutable = this.cx.localOf(lId).mutable;
      const at = { start: fn.start, end: fn.start };
      scope.set(held, t);
      const named: TypeNode = {
        id: nextId(this.cx.tables.ids),
        kind: "ref",
        name: held,
        args: [],
        ...at,
      };
      // Lent for the call: mutably when the body around it may change it, as a reference as it is.
      const type: TypeNode = this.cx.isRef(t)
        ? named
        : {
            id: nextId(this.cx.tables.ids),
            kind: "ref",
            name: mutable ? "Mut" : "Ref",
            args: [named],
            ...at,
          };
      params.push({
        id: nextId(this.cx.tables.ids),
        pattern: {
          id: nextId(this.cx.tables.ids),
          kind: "ident",
          name: n,
          ...at,
        },
        type,
        optional: false,
        rest: false,
        default: undefined,
        modifiers: [],
        decorators: [],
        comptime: false,
        ...at,
      });
    }
    const added = this.cx.addBody({
      ...fn,
      id,
      name: symbol,
      params,
      body: statements,
    });
    if (env.length > 0) {
      let body = this.cx.tables.arenas.bodyMut(added);
      body.scope = scope;
      body.env = env.slice();
      body.replaces = replaces.slice();
    }
    this.cx.byName.set(symbol, added);
    this.cx.funcs.push(added);
    this.cx.noteLifted(symbol);
  }

  // Whether `this` may be used: a constructor's can't until every field is assigned, nor can
  // a closure's made before then.
  thisReady(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.state.outer !== undefined
      ? this.outerChecker().thisReady(e)
      : this.state.unset.size === 0 || e.id === this.state.exempt;
  }

  // A closure changing what it captures captures it mutably, if it may change where the
  // closure is made.
  /** @throws {CompileError} */
  changesCapture(
    this: Mut<this>,
    lId: LocalId | undefined,
    path: string,
    action: string,
    target: Ref<Expr>,
    throughMut: boolean,
  ): void {
    const alias = lId !== undefined ? lId : this.captureOf("this")!;
    const held = this.outsideOf(alias)!;
    let inst = this.instance();
    if (inst.changed !== undefined) inst.changed.add(alias);
    // A binding lent as the member a check narrowed it to keeps that member.
    const given = this.types().get(target);
    const whole =
      path === "" &&
      ((action === "assign to" && this.exprsState.updating !== target.id) ||
        (action === "mutably borrow" &&
          (given === undefined || this.holdsMember(given)))) &&
      this.state.keepsMember !== target.id;
    if (whole) this.replacedHere(alias, target);
    if (this.f().closure?.self !== undefined)
      this.state.ownChanges.push({
        name: this.cx.localOf(alias).name,
        path,
        whole,
      });
    if (this.state.outer === undefined) return;
    if (held === "this") {
      this.outerChecker().changesThis(path, action, target);
      return;
    }
    const type = this.cx.localOf(held).type;
    const name = this.cx.localOf(held).name;
    // What a `move` closure holds is its own to change, unless the change goes through a
    // mutable reference it holds a copy of; as in Rust, only a copy of a `let` may change.
    if (
      this.f().closure!.move &&
      !(this.cx.isRef(type) && (path !== "" || throughMut))
    ) {
      this.outerChecker().changedOutside(held);
      if (this.outerChecker().constant(held)) {
        const at = this.cx.localOf(held).constAt;
        const fixes: Fix[] =
          at !== undefined
            ? [
                {
                  kind: "mut",
                  message: `change 'const' to 'let' on '${name}'`,
                  edits: [{ start: at, end: at + 5, text: "let" }],
                },
              ]
            : [];
        throw withFixes(
          catalogued(
            "E0207",
            "check.closureConstant",
            [action, name, path],
            target.start,
            target.end,
          ),
          fixes,
        );
      }
      return;
    }
    if (
      path === "" &&
      action === "assign to" &&
      this.cx.isRef(type) &&
      !this.cx.tables.typing.rec(type).mutable
    )
      throw unsupported(
        "unsupported.closuresPointCapturedReferencesElsewhere",
        target,
      );
    // The body around has no type for what is written in here.
    let outer = this.outerChecker();
    outer.state.keepsMember = path === "" && !whole ? target.id : undefined;
    outer.changesLocal(held, path, action, target, throughMut);
  }

  // A `move` closure's change to its copy of a variable, which only a `let` may make, so the
  // variable it copies, wherever that is declared, can't be a `const`.
  changedOutside(this: Mut<this>, lId: LocalId): void {
    this.cx.tables.changed.add(lId);
    const from = this.outsideOf(lId);
    if (from !== undefined && from !== "this" && this.state.outer !== undefined)
      this.outerChecker().changedOutside(from);
  }

  constant(this: Mut<this>, lId: LocalId): boolean {
    const from = this.outsideOf(lId);
    if (from !== undefined && from !== "this" && this.state.outer !== undefined)
      return this.outerChecker().constant(from);
    return !this.cx.localOf(lId).mutable;
  }

  // `throw` returns an error of the type the function declares, or goes to a catch. A value
  // the error type takes is converted to it; another may be wrapped.
  /** @throws {CompileError} */
  thrown(this: Mut<this>, at: Ref<Expr>, thrownValue: Ref<Expr>): void {
    this.thrownAt(cloneExpr(at), { start: at.start, end: at.end }, thrownValue);
  }

  /** @throws {CompileError} */
  thrownAt(
    this: Mut<this>,
    at: Expr | Stmt,
    span: { start: usize; end: usize },
    thrownValue: Ref<Expr>,
  ): void {
    const errorType =
      this.state.handlers.length === 0 ? this.state.errorType : undefined;
    if (errorType !== undefined) this.exprs().expect(thrownValue, errorType);
    const type = this.exprs().value(thrownValue);
    // A function or a future thrown goes into the boxed one the clause names, as one returned does, a
    // parameter's by the function type it is written as.
    const r = this.cx.recOf(type);
    const thrown = r?.kind === "param" ? (r.bound ?? type) : type;
    const t = this.cx.recOf(thrown);
    const promise =
      t?.kind === "future"
        ? this.cx.tables.typing.promiseInterface(t.gives, t.throws)
        : undefined;
    const held =
      promise !== undefined
        ? this.cx.tables.typing.stored(promise)
        : t?.kind === "closure" || t?.kind === "function"
          ? this.cx.tables.typing.heldArgument(thrown)
          : type;
    const into =
      errorType !== undefined &&
      (this.cx.tables.typing.fits(held, errorType) ||
        this.exprs().adapt(thrownValue, errorType));
    if (into)
      this.exprs().coerceAs(
        thrownValue,
        type,
        this.state.errorType!,
        "expr.cantThrowHere",
        [this.who()],
      );
    const raised = into
      ? this.state.errorType!
      : this.types().get(thrownValue)!;
    this.raiseAt(at, span, raised, "'throw'", true);
  }

  // Records what `at` raises and what that becomes. A build that keeps nothing for a later reader
  // stores it by id: nothing there reads the node but the error that points at a closure's first
  // raise it lets out, which `raisedAt` keeps.
  /** @throws {CompileError} */
  raised(this: Mut<this>, at: Expr | Stmt, raise: Raise, caught = false): void {
    const target = raise.param ?? raise.to;
    if (
      raise.from !== target &&
      typeof raise.from !== "string" &&
      typeof target !== "string" &&
      !this.cx.tables.typing.takesWhole(raise.from, target) &&
      this.cx.tables.typing.holdsMoveOnly(target) &&
      this.cx.tables.typing.rebuilds(raise.from, target)
    )
      throw catalogued(
        "E0101",
        "expr.neverRebuilt",
        [
          this.cx.tables.typing.show(raise.from),
          this.cx.tables.typing.show(target),
        ],
        at.start,
        at.end,
      );
    const plain = this.cx.tables.session.plain === true;
    let instance = this.instance();
    if (!caught && instance.raisedAt === undefined)
      instance.raisedAt = { start: at.start, end: at.end };
    if (plain) instance.raises.setId(at.id, raise);
    else instance.raises.set(at, raise);
  }

  // An error raised by a call or a `throw` goes to the function's caller, which needs a
  // `throws` clause it fits.
  /** @throws {CompileError} */
  raise(this: Mut<this>, at: Ref<Expr>, type: Type, what: string): void {
    this.raiseAt(
      cloneExpr(at),
      { start: at.start, end: at.end },
      type,
      what,
      at.kind === "throw",
    );
  }

  // A task group's child fails where the group is awaited, not where it is spawned, so its
  // error goes to what the group's closure throws whatever `try` the spawn is in.
  /** @throws {CompileError} */
  raisePast(this: Mut<this>, at: Ref<Expr>, type: Type): void {
    if (this.cx.tables.typing.holdsRef(type))
      throw unsupported("unsupported.errorsHoldingReferences", at);
    if (this.cx.tables.typing.isNever(type)) return;
    if (this.state.inferring !== undefined) {
      this.state.inferring!.push([cloneExpr(at), type]);
      return;
    }
    const errorType = this.state.errorType;
    if (
      errorType === undefined ||
      !this.cx.tables.typing.fits(type, errorType)
    ) {
      const args = [
        this.cx.tables.typing.show(type),
        errorType !== undefined ? this.cx.tables.typing.show(errorType) : "",
      ];
      throw catalogued(
        "E0602",
        errorType !== undefined
          ? "check.taskThrows"
          : "check.taskThrowsNothing",
        args,
        at.start,
        at.end,
      );
    }
    this.raised(cloneExpr(at), { from: type, to: errorType });
  }

  // `site` raises the error, written at `span`; `throwing` when it is a `throw`.
  /** @throws {CompileError} */
  raiseAt(
    this: Mut<this>,
    at: Expr | Stmt,
    span: { start: usize; end: usize },
    type: Type,
    what: string,
    throwing: boolean,
  ): void {
    if (this.cx.tables.typing.holdsRef(type))
      throw unsupported("unsupported.errorsHoldingReferences", span);
    if (this.cx.tables.typing.isNever(type)) return;
    this.throwsLate(
      { start: span.start, end: span.end },
      0,
      this.state.handlers.length,
    );
    if (this.state.handlers.length > 0) {
      this.state.handlers[this.state.handlers.length - 1]!.push([at, type]);
      return;
    }
    // An error comptime code doesn't catch is a compile error where it runs, so it may throw any.
    // A const's first raise is kept: one comptime can't compute is then not made at run time, as
    // nothing could take its error.
    if (this.f().comptime !== undefined || this.state.comptimeDepth > 0) {
      if (this.f().comptime === "const" && this.state.comptimeDepth === 0) {
        let instance = this.instance();
        if (instance.raisedAt === undefined)
          instance.raisedAt = { start: span.start, end: span.end };
      }
      return;
    }
    // Nothing calls the start-up code to take an error, so one it lets out panics where raised.
    if (
      this.f().name === START_UP &&
      this.f().closure === undefined &&
      this.f().self === undefined
    ) {
      this.raised(at, { from: type, to: type });
      return;
    }
    if (this.state.built)
      throw catalogued(
        "E0602",
        "check.constructorThrowsLate",
        [],
        span.start,
        span.end,
      );
    if (this.state.inferring !== undefined) {
      this.state.inferring!.push([at, type]);
      return;
    }
    if (
      this.state.errorType === undefined &&
      this.state.contextual !== undefined
    ) {
      const args = [
        this.cx.tables.typing.show(this.cx.tables.typing.widenLet(type)),
        this.cx.tables.typing.show(this.state.contextual),
        what,
      ];
      throw catalogued(
        "E0602",
        throwing
          ? "check.closureThrowsContextual"
          : "check.callThrowsContextual",
        args,
        span.start,
        span.end,
      );
    }
    if (this.state.errorType === undefined) {
      throw catalogued(
        "E0602",
        throwing ? "check.mustDeclareThrow" : "check.mustDeclareThrows",
        [this.who(), this.cx.tables.typing.show(type), what],
        span.start,
        span.end,
      );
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
    if (union !== undefined && union.kind === "union")
      for (const m of union.members) candidates.push(m);
    else candidates.push(errorType);
    let classes: ClassType[] = [];
    for (const m of candidates)
      if (typeof m !== "string" && this.cx.tables.typing.kindOf(m) === "class")
        classes.push(m as ClassType);
    let wrappers: { wrapper: ClassType; param: Type; via: InstanceId }[] = [];
    for (const c of classes) {
      const id = this.cx.registry().classIdOf(c);
      let taking: BodyId[] = [];
      for (const [x, body] of this.cx.registry().wrapsOf(id))
        if (this.cx.tables.typing.fits(type, x)) taking.push(body);
      for (const body of taking) {
        const made = this.cx.instancing().wrapping(body, type, span);
        if (made !== undefined) wrappers.push({ wrapper: c, ...made });
      }
    }
    const shown = this.cx.tables.typing.show(type);
    if (wrappers.length === 0) {
      const wrapper =
        classes.length > 0 ? this.cx.tables.typing.rec(classes[0]!).name : "";
      const key = throwing
        ? classes.length > 0
          ? "check.throwWrongFrom"
          : "check.throwWrong"
        : classes.length > 0
          ? "check.raiseWrongFrom"
          : "check.raiseWrong";
      throw catalogued(
        "E0602",
        key,
        [
          shown,
          this.cx.tables.typing.show(errorType),
          this.who(),
          what,
          wrapper,
        ],
        span.start,
        span.end,
      );
    }
    if (wrappers.length > 1) {
      const both = wrappers
        .map((w) => `'${this.cx.tables.typing.rec(w.wrapper).name}'`)
        .join(" and ");
      throw catalogued(
        "E0602",
        throwing ? "check.throwWrappedTwice" : "check.raiseWrappedTwice",
        [shown, both, what],
        span.start,
        span.end,
      );
    }
    this.raised(at, { from: type, to: errorType, ...wrappers[0]! });
  }

  // The name of what a closure of the type changes of its own, or one it holds does.
  private changedInside(this: Mut<this>, type: Type): string | undefined {
    const held = this.cx.tables.typing.lower(type);
    if (this.cx.tables.typing.recOf(held)?.kind !== "closure") return undefined;
    const of = this.cx.closureBodies.get(held as ClosureType);
    if (of === undefined) return undefined;
    const inner = this.cx.tables.arenas.instanceOf(of);
    if (inner.changed !== undefined)
      for (const l of inner.changed) return this.cx.localOf(l).name.clone();
    let types: Type[] = [];
    if (inner.captures !== undefined)
      for (const from of inner.captures.values())
        if (from !== "this") types.push(this.cx.localOf(from).type);
    for (const t of types) {
      const lost = this.changedInside(t);
      if (lost !== undefined) return lost;
    }
    return undefined;
  }

  // Notes the captures among the places a closure's body lent mutably, whether there are any.
  private lendsOn(this: Mut<this>, places: Ref<Set<string>>): boolean {
    const captures = this.held().captures === undefined ? undefined : this.held().captures.clone();
    if (captures === undefined || places.size === 0) return false;
    const changed = this.held().changed === undefined ? undefined : this.held().changed.clone();
    let found = new Map<LocalId, string[]>();
    for (const [alias, from] of captures) {
      if (changed !== undefined && changed.has(alias)) continue;
      const root = from === "this" ? "this" : String(this.cx.localOf(alias).id);
      let paths: string[] = [];
      for (const place of places)
        if (place === root || place.startsWith(`${root}.`))
          paths.push(place.slice(root.length as i64).split(".[]")[0]!);
      if (paths.length > 0) found.set(alias, paths);
    }
    if (found.size === 0) return false;
    this.instance().lentOn = found;
    return true;
  }

  // What each value borrows from was copied as its call was checked, before replacements inside it
  // were made or put in place. The move check follows what each part gives by its form, so it
  // reads the copies as the body's tree now is.
  private sourcesRebuilt(this: Mut<this>): void {
    const ids = this.instance().borrowsFrom.ids();
    for (const id of ids) {
      const from = this.instance().borrowsFrom.getById(id)!;
      let now: Expr[] = [];
      for (const x of from)
        now.push(rebuiltExpr(cloneExpr(x), this.cx.tables.rewrites));
      this.instance().borrowsFrom.setValueById(id, now);
    }
  }

  // The body as this check read it, kept apart, when the check read or made a replacement the
  // body's tree doesn't hold: its own, another instance's since the tree was rebuilt, or one
  // left by a check that stopped part way. The tree holds the first lowering and stays as it
  // is, and this instance is compiled from what its tables were filled against. Nothing to do
  // when the check read the tree as it stands.
  private lowerApart(this: Mut<this>, bodyId: BodyId): void {
    if (!this.cx.tables.rewrites.sawLate()) return;
    let own = cloneSignature(this.cx.tables.arenas.bodyOf(bodyId));
    const edited = this.cx.tables.rewrites.listIn(own.tree, 0, "top");
    let statements =
      edited !== undefined
        ? edited
        : cloneStmts(this.cx.tables.arenas.treeOf(own.tree));
    let written = own.params.splice(0);
    while (written.length > 0)
      own.params.push(rebuiltParam(written.shift()!, this.cx.tables.rewrites));
    this.cx.tables.rewrites.startRebuild(own.tree);
    rebuiltStmts(statements, this.cx.tables.rewrites);
    this.cx.tables.rewrites.endApart();
    const at = this.cx.tables.arenas.addLowered(own, statements);
    this.cx.tables.arenas.instanceMut(this.state.instanceId).lowered = at;
  }

  // Runs the move check. A generic body passed it with nothing known of its type parameters, so an
  // error about a copy only an instance makes says which calls asked for that instance.
  /** @throws {CompileError} */
  movesChecked(this: Mut<this>, origins: Origin[]): MoveResult {
    try {
      return this.movesRun(origins);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      if (
        this.cx.tables.session.borrows !== undefined &&
        e.borrows.length > 0
      ) {
        for (const b of e.borrows)
          this.cx.tables.session.borrows.push({ ...b });
      }
      if (e.code !== "E0204") throw e;
      let named = e.clone();
      const id = this.instance().id;
      named.notes = named.notes.concat(this.cx.instancing().askedFor(id));
      throw named;
    }
  }

  // The move check of this body. `tables` is read-only; only `typing` is passed mutably so
  // `checkMoves` can lower and intern types without aliasing `tables`.
  /** @throws {CompileError} */
  movesRun(this: Mut<this>, origins: Origin[]): MoveResult {
    const mark = timingStart(this.cx.tables);
    const instanceId = this.instance().id;
    let typing = replace(this.cx.tables.typing, new Typing());
    try {
      const instance = this.cx.tables.arenas.instanceOf(instanceId);
      const body = bodyOf(this.cx.tables.arenas, instance);
      const statements = this.cx.tables.arenas.treeOf(body.tree);
      return checkMoves(
        this.cx.tables,
        typing,
        body,
        statements,
        instance,
        origins,
      );
    } finally {
      this.cx.tables.typing = typing;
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
    return this.cx.tables.typing.isCopy(t)
      ? t
      : this.cx.tables.typing.refType(t, false);
  }

  // Whether an expression gives a reference.
  givesRef(this: Mut<this>, x: Ref<Expr>): boolean {
    const t = this.types().get(x)!;
    return this.cx.isRef(t);
  }

  // Where a closure's use of a capture is, for messages, or the closure when none is recorded.
  captureSpan(inner: InstanceId, alias: LocalId, closure: Ref<Span>): Span {
    const uses = this.cx.tables.arenas.instanceOf(inner).captureUses === undefined ? undefined : this.cx.tables.arenas.instanceOf(inner).captureUses.clone();
    const use = uses !== undefined ? uses.get(alias) : undefined;
    return use !== undefined
      ? { start: use.start, end: use.end }
      : { start: closure.start, end: closure.end };
  }

  // Where a message about what a body gives points: its return type, else an arrow's value when
  // `value` asks for it, else the whole body.
  returnSpan(value = false): Span {
    const f = this.f();
    if (f.returnType !== undefined)
      return { start: f.returnType.start, end: f.returnType.end };
    if (value && f.closure !== undefined && f.closure.value !== undefined)
      return { start: f.closure.value.start, end: f.closure.value.end };
    return { start: f.start, end: f.end };
  }

  // Who throws, in messages: the function, or the closure or nested function it is in.
  who(): string {
    const self = this.f().closure?.self;
    return self !== undefined
      ? `'${self}'`
      : this.f().closure !== undefined
        ? "this closure"
        : `'${this.f().name}'`;
  }

  noteThis(this: Mut<this>, e: Ref<Expr>): void {
    if (
      this.held().captures === undefined ||
      [...this.held().captures!.values()].includes("this")
    )
      return;
    const alias = this.cx.tables.arenas.addLocal({
      name: "this",
      type: this.st.self!.type,
      mutable: false,
      param: false,
      id: this.cx.nextLocal++,
    }).localId;
    let inst = this.instance();
    if (inst.captures !== undefined) inst.captures.set(alias, "this");
    if (inst.captureUses !== undefined)
      inst.captureUses.set(alias, cloneExpr(e));
    if (this.state.outer !== undefined) this.outerChecker().noteThis(e);
  }

  // The class this copy of a base's member was written in, as `viewed`, the class `self` is seen
  // as here, embeds it, so `super` and what lends `this` as that class find it above `this`.
  private declaredIn(
    self: ClassType | undefined,
    viewed: ClassType | undefined,
  ): ClassType | undefined {
    const declared = this.f().declared;
    if (declared === undefined || viewed === undefined) return declared;
    const typing: Ref<Typing> = this.cx.tables.typing;
    let from = self;
    let seen: ClassType | undefined = viewed;
    while (from !== undefined && seen !== undefined && from !== declared) {
      from = typing.recClass(from!).base;
      seen = typing.recClass(seen!).base;
    }
    return from === declared ? seen : declared;
  }

  // Who a closure's body counts as for access to private members: its function's class.
  closureOwner(b: Ref<Body>): Body["owner"] {
    let outer = b.closure !== undefined ? b.closure.parent : undefined;
    let declared = b.declared;
    let owner = b.owner;
    while (outer !== undefined) {
      const at = bodyOf(
        this.cx.tables.arenas,
        this.cx.tables.arenas.instanceOf(outer),
      );
      declared = at.declared;
      owner = at.owner;
      outer = at.closure !== undefined ? at.closure.parent : undefined;
    }
    return (
      declared ??
      (owner !== undefined && owner === this.state.enclosing?.type
        ? this.st.self!.type
        : owner)
    );
  }

  // A variable's type where something narrowed it: a captured one as it was where the closure
  // was made.
  narrowed(this: Mut<this>, lId: LocalId): Type | undefined {
    const outside = this.outsideOf(lId);
    const known = this.factOf(bindingKey(lId));
    if (known !== undefined)
      return this.cx.tables.typing.widelyLent(known) ? undefined : known;
    if (
      outside === undefined ||
      outside === "this" ||
      this.state.outer === undefined
    )
      return undefined;
    // One a function calling itself replaces is no longer as it was where the function was made.
    const node = this.f().start;
    const name = this.cx.localOf(lId).name;
    if (
      (this.cx.selfChanges.get(node) ?? []).some(
        (c) => c.whole && c.name === name,
      )
    )
      return undefined;
    const told = !this.outerChecker().reassigned(outside)
      ? this.outerChecker().narrowed(outside)
      : undefined;
    if (told !== undefined) this.state.trusted.add(lId);
    return told;
  }

  // What a narrowed `unknown` may be read as where the type it is narrowed to doesn't fit.
  alsoRead(this: Mut<this>, e: Ref<Expr>): Type[] {
    if (e.kind === "member") {
      const key = this.pathKey(e);
      return key === undefined ? [] : this.othersOf(key);
    }
    if (e.kind !== "ident") return [];
    const l = this.locals().get(e);
    return l === undefined ? [] : this.alsoReadLocal(l);
  }

  // Whether an answer before already has `e` read as another kind of number than it may be held as.
  private readsConverted(this: Mut<this>, e: Ref<Expr>): boolean {
    const key = this.writtenKey(e);
    if (key === undefined) return false;
    for (const facts of this.state.facts)
      for (const k of facts.keys())
        if (suspectOf(k)?.endsWith(CONVERTED) === true && doubtedIn(k) === key)
          return true;
    return (
      this.state.outer !== undefined && this.outerChecker().readsConverted(e)
    );
  }

  unchecked(this: Mut<this>): boolean {
    for (const facts of this.state.facts)
      for (const k of facts.keys()) {
        const side = suspectOf(k);
        if (side !== undefined && !settled(side)) return true;
      }
    return this.state.outer !== undefined && this.outerChecker().unchecked();
  }

  private alsoReadLocal(this: Mut<this>, l: LocalId): Type[] {
    const key = bindingKey(l);
    if (this.factOf(key) !== undefined) return this.othersOf(key);
    if (this.narrowed(l) === undefined) return [];
    return this.outerChecker().alsoReadLocal(this.outsideOf(l) as LocalId);
  }

  private othersOf(this: Mut<this>, key: string): Type[] {
    let others: Type[] = [];
    const add = (t: Type) => {
      if (!others.includes(t)) others.push(t);
    };
    let top: Type | undefined = undefined;
    for (let i = this.state.facts.length; i > 0; i--) {
      const frame: Ref<Facts> = this.state.facts[i - 1]!;
      const cur = frame.get(key);
      if (cur === undefined) continue;
      if (top === undefined) top = cur;
      else if (cur !== top) add(cur);
      const said = frame.get(saidKey(key));
      const before = frame.get(beforeKey(key));
      if (said !== undefined) add(said);
      if (before !== undefined) add(before);
      for (const [k, t] of frame) {
        if (k !== saidKey(key) && k !== beforeKey(key) && otherAbout(k) === key)
          add(t);
      }
      if (cur === top) {
        const now = this.pointedTo(cur);
        if (isNumeric(now)) {
          const held = this.numberHeld(key, i);
          if (held !== undefined) add(held);
        }
      }
    }
    return others;
  }

  private pointedTo(t: Type): Type {
    const r = this.cx.recOf(t);
    return r?.kind === "ref" ? r.to : t;
  }

  // The kind of number a value that is a number is held as, where an answer in the first `levels`
  // of what is known turned it into another.
  private numberHeld(
    this: Mut<this>,
    key: string,
    levels: usize,
  ): Type | undefined {
    for (let i = levels; i > 0; i--) {
      const known: Ref<Facts> = this.state.facts[i - 1]!;
      const before = known.get(beforeKey(key));
      if (before === undefined) continue;
      if (!turnsNumber(known, key)) return undefined;
      const whole = this.pointedTo(before);
      const r = this.cx.recOf(whole);
      const held =
        r?.kind === "union" ? r.members.find((m) => isNumeric(m)) : undefined;
      return held === undefined || whole === before
        ? held
        : this.cx.tables.typing.refType(held, false);
    }
    return undefined;
  }

  // Where a closure gives a variable it captures another member, which a check outside it doesn't
  // survive: this closure, or one it is written in.
  private replacedInside(this: Mut<this>, lId: LocalId): Span | undefined {
    const outside = this.outsideOf(lId);
    if (
      outside === undefined ||
      outside === "this" ||
      this.state.outer === undefined
    )
      return undefined;
    const node = this.f().start;
    const name = this.cx.localOf(lId).name;
    const change = (this.cx.selfChanges.get(node) ?? []).find(
      (c) => c.at !== undefined && c.name === name,
    );
    if (change !== undefined) return { ...change.at! };
    return this.outerChecker().replacedInside(outside);
  }

  // A closure's body reads a variable it captures through a binding of its own, standing
  // for it.
  capture(
    this: Mut<this>,
    fromId: LocalId,
    at: Ref<Expr | ObjectProp> | undefined,
  ): LocalId {
    let alias = this.captureOf(fromId);
    if (alias === undefined) {
      const name = this.cx.localOf(fromId).name;
      const type = this.cx.localOf(fromId).type;
      const made = this.cx.tables.arenas.addLocal({
        name,
        type,
        mutable: false,
        param: false,
        id: this.cx.nextLocal++,
      }).localId;
      this.state.depths.set(made, 0);
      let inst = this.instance();
      if (inst.captures !== undefined) inst.captures.set(made, fromId);
      if (this.cx.tables.nestedBindings.has(fromId))
        this.cx.tables.nestedBindings.add(made);
      alias = made;
    }
    if (at !== undefined) this.noteCaptureUse(alias, at);
    return alias;
  }

  // The binding a closure reads `from` through, when it has made one.
  private captureOf(from: LocalId | "this"): LocalId | undefined {
    if (this.held().captures === undefined) return undefined;
    for (const [alias, l] of this.held().captures!)
      if (l === from) return alias;
    return undefined;
  }

  // Where a closure first uses what one of its bindings captures.
  private noteCaptureUse(
    this: Mut<this>,
    alias: LocalId,
    at: Ref<Expr | ObjectProp>,
  ): void {
    let inst = this.instance();
    if (inst.captureUses === undefined || inst.captureUses.has(alias)) return;
    inst.captureUses.set(alias, useOf(at));
  }

  // What the body a closure is written in knows of one of its bindings.
  outerNarrowed(this: Mut<this>, lId: LocalId): Type | undefined {
    return this.outerChecker().narrowed(lId);
  }

  destructuring(this: Mut<this>): Destructuring<Checker, BodyChecker> {
    return new Destructuring<Checker, BodyChecker>(this);
  }

  control(this: Mut<this>): Control<Checker, BodyChecker> {
    return new Control<Checker, BodyChecker>(this);
  }

  // The parts' methods the body checker and the other part re-enter.
  partIdent(this: Mut<this>, name: string, at: Ref<Span>): Expr {
    return this.destructuring().partIdent(name, at);
  }

  /** @throws {CompileError} */
  separate(this: Mut<this>, list: Mut<Stmt[]>): void {
    this.destructuring().separate(list);
  }

  pausesApart(this: Mut<this>, list: Mut<Stmt[]>): void {
    this.destructuring().pausesApart(list, []);
  }

  /** @throws {CompileError} */
  earlySettled(this: Mut<this>, list: Mut<Stmt[]>, i: usize): boolean {
    return this.destructuring().earlySettled(list, i);
  }

  /** @throws {CompileError} */
  pipeApart(this: Mut<this>, list: Mut<Stmt[]>, i: usize): boolean {
    return this.destructuring().pipeApart(list, i);
  }

  /** @throws {CompileError} */
  statements(
    this: Mut<this>,
    owner: usize,
    field: string,
    given: Ref<Stmt[]>,
    top: boolean,
  ): Facts {
    return this.control().statements(owner, field, given, top);
  }

  /** @throws {CompileError} */
  declaredType(
    this: Mut<this>,
    s: Ref<Stmt>,
    d: Ref<Declarator>,
  ): Type | undefined {
    return this.destructuring().declaredType(s, d);
  }

  /** @throws {CompileError} */
  destructured(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): undefined {
    return this.destructuring().destructured(s, d, pattern);
  }

  /** @throws {CompileError} */
  tupleLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    tuple: ObjectType,
  ): Stmt {
    return this.destructuring().tupleLoop(s, tuple);
  }

  /** @throws {CompileError} */
  loopPattern(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): Stmt {
    return this.destructuring().loopPattern(s, d, pattern);
  }

  /** @throws {CompileError} */
  loopPart(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
  ): undefined {
    return this.destructuring().loopPart(s, d);
  }

  /** @throws {CompileError} */
  rewritten(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    this.destructuring().rewritten(lId, at);
  }

  joined(
    this: Mut<this>,
    after: Facts | undefined,
    entry: Ref<Facts[]>,
    branches: Ref<[boolean, Facts, Facts][]>,
  ): Facts | undefined {
    return this.destructuring().joined(after, entry, branches);
  }

  settles(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): Facts | undefined {
    return this.destructuring().settles(e);
  }

  /** @throws {CompileError} */
  statement(this: Mut<this>, written: Ref<Stmt>): Facts | undefined {
    checkStack(this.cx.tables.checkFloor, written.start, written.end);
    return this.control().statement(written);
  }

  /** @throws {CompileError} */
  ifStatement(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "if" }>>,
  ): Facts | undefined {
    return this.control().ifStatement(s);
  }

  /** @throws {CompileError} */
  statementOf(this: Mut<this>, s: Ref<Stmt>): Facts | undefined {
    return this.control().statementOf(s);
  }

  /** @throws {CompileError} */
  awaitLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    name: string,
    mutable: boolean,
    through: Type,
    object: Type,
  ): void {
    this.control().awaitLoop(s, name, mutable, through, object);
  }

  /** @throws {CompileError} */
  yielding(this: Mut<this>, e: Ref<Extract<Expr, { kind: "yield" }>>): Type {
    return this.control().yielding(e);
  }

  /** @throws {CompileError} */
  awaiting(this: Mut<this>, e: Ref<Expr>): void {
    this.control().awaiting(e);
  }

  /** @throws {CompileError} */
  fieldAssignment(
    this: Mut<this>,
    s: Ref<Stmt>,
  ): Extract<Expr, { kind: "member" }> | undefined {
    return this.control().fieldAssignment(s);
  }
}

// The `this` a body sees: a closure's is that of the function it is written in.
export function selfOf(arenas: Ref<Arenas>, f: Ref<Body>): Body["self"] {
  if (f.closure !== undefined)
    return selfOf(arenas, bodyOf(arenas, arenas.instanceOf(f.closure.parent)));
  if (f.self === undefined) return undefined;
  return f.self.owned !== undefined
    ? {
        type: f.self.type,
        constructor: f.self.constructor,
        mutable: f.self.mutable,
        owned: f.self.owned,
      }
    : {
        type: f.self.type,
        constructor: f.self.constructor,
        mutable: f.self.mutable,
      };
}

function hasBody(f: Ref<Declared>): f is Func {
  return f.body !== undefined;
}

// An abstract class a type holds as a value, not one embedded as a concrete class's base.
function abstractPart(typing: Ref<Typing>, t: Type): ClassType | undefined {
  let bases = new TypeSet<Type>();
  let found: ClassType | undefined = undefined;
  typing.holdsPart(
    t,
    (u) => {
      if (typeof u === "string") return false;
      const r = typing.recRef(u);
      if (r.kind !== "class") return false;
      if (r.base !== undefined) bases.add(r.base);
      if (r.abstract === true && !bases.has(u)) found = u as ClassType;
      return found !== undefined;
    },
    true,
  );
  return found;
}

// Where a compiled instance reaches one that isn't compiled: the expression's span and the name
// it called by, the instance, and how it got there, as the catalog's message for it.
type Reach = {
  start: usize;
  end: usize;
  named: string | undefined;
  target: InstanceId;
  through: string;
};

function reachAt(at: Ref<Expr>, target: InstanceId, through: string): Reach {
  let named: string | undefined = undefined;
  if (at.kind === "call" || at.kind === "new") named = calledName(at.callee);
  return { start: at.start, end: at.end, named, target, through };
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
  const r = typing.recRef(t);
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
  for (const t of i.bindings.values())
    if (abstractPart(tables.typing, t) !== undefined) return true;
  return (
    b.closure !== undefined &&
    checkedOnly(tables, tables.arenas.instanceOf(b.closure!.parent))
  );
}

// The span that starts first, the earlier one where two start together.
function earliestOf(
  spans: Ref<Expr[]>,
): { start: usize; end: usize } | undefined {
  let first: { start: usize; end: usize } | undefined = undefined;
  for (const e of spans)
    if (first === undefined || e.start < first.start)
      first = { start: e.start, end: e.end };
  return first;
}

// The type an argument crosses into JS as: the stored callable a callback meets, or its own.
function crossingType(
  typing: Ref<Typing>,
  i: Ref<Instance>,
  a: Ref<Expr>,
): Type {
  const to = i.coercions.get(a);
  return to !== undefined &&
    typing.holdsPart(
      to,
      (u) => typeof u !== "string" && typing.kindOf(u) === "dyn",
    )
    ? to
    : i.types.get(a)!;
}

function calledName(callee: Ref<Expr>): string | undefined {
  if (callee.kind === "ident" || callee.kind === "member") return callee.name;
  return undefined;
}

// The name the call of id `id` in `body` is written with.
function calleeNamed(body: Ref<Stmt[]>, id: usize): string | undefined {
  let name: string | undefined = undefined;
  walk({ of: "stmts", node: body }, (n) => {
    if (n.of !== "expr" || n.node.id !== id) return;
    if (n.node.kind === "call" || n.node.kind === "new")
      name = calledName(n.node.callee);
  });
  return name;
}

/** @throws {CompileError} */
export function unreached(
  typing: Ref<Typing>,
  equalities: Ref<Tables["equalities"]>,
  arenas: Ref<Arenas>,
  compiled: Ref<InstanceId[]>,
  dropped: (i: Ref<Instance>) => boolean,
) {
  for (const each of compiled) {
    const i = arenas.instanceOf(each);
    let hit: Reach | undefined = undefined;
    for (const at of i.calls.ids()) {
      const target = i.calls.getById(at)!;
      if (hit === undefined && dropped(arenas.instanceOf(target))) {
        const span = i.calls.spanById(at)!;
        hit = {
          start: span.start,
          end: span.end,
          named: calleeNamed(statementsOf(arenas, i), at),
          target,
          through: "check.abstractReach",
        };
      }
    }
    for (const [at, target] of i.setters)
      if (hit === undefined && dropped(arenas.instanceOf(target)))
        hit = reachAt(at, target, "check.abstractReach");
    if (i.dyns !== undefined) {
      for (const at of i.dyns.keys()) {
        const table = i.dyns.get(at)!;
        let targets: InstanceId[] = [];
        for (const t of table.methods) if (t !== undefined) targets.push(t);
        for (const t of table.fields) if (t !== undefined) targets.push(t);
        if (table.setters !== undefined)
          for (const t of table.setters) if (t !== undefined) targets.push(t);
        if (table.setters !== undefined)
          for (const t of table.setters) if (t !== undefined) targets.push(t);
        if (table.clone !== undefined && table.clone !== "copy")
          targets.push(table.clone);
        for (const t of targets)
          if (hit === undefined && dropped(arenas.instanceOf(t)))
            hit = reachAt(at, t, "check.abstractReachDyn");
      }
    }
    // A comparison of values runs each class's `equals` it reaches, through objects and unions.
    for (const [e] of i.types) {
      if (hit !== undefined) break;
      if (
        e.kind !== "binary" ||
        (e.op !== "===" && e.op !== "!==" && e.op !== "==" && e.op !== "!=")
      )
        continue;
      const left = comparedBy(
        typing,
        equalities,
        i.types.getById(e.left!),
        new TypeSet<Type>(),
      );
      const right = comparedBy(
        typing,
        equalities,
        i.types.getById(e.right!),
        new TypeSet<Type>(),
      );
      for (const t of left)
        if (hit === undefined && dropped(arenas.instanceOf(t)))
          hit = {
            start: e.start,
            end: e.end,
            named: undefined,
            target: t,
            through: "check.abstractReachCompare",
          };
      for (const t of right)
        if (hit === undefined && dropped(arenas.instanceOf(t)))
          hit = {
            start: e.start,
            end: e.end,
            named: undefined,
            target: t,
            through: "check.abstractReachCompare",
          };
    }
    if (hit === undefined) continue;
    const target = arenas.instanceOf(hit.target);
    const body = bodyOf(arenas, target);
    let abstract = body.abstract === true ? body.owner : undefined;
    if (abstract === undefined)
      for (const t of target.bindings.values())
        if (abstract === undefined) abstract = abstractPart(typing, t);
    if (abstract === undefined) abstract = body.declared;
    if (abstract === undefined) abstract = body.owner;
    const root = bodyOf(arenas, arenas.instanceOf(closureRoot(arenas, i.id)));
    const member = (
      root.owner !== undefined
        ? root.name.slice(
            (shortened(typing.rec(root.owner).name).length + 1) as i64,
          )
        : root.name
    ).replace(/#.*$/, "");
    // The name the call wrote, rather than the prelude function it may run.
    const named = hit.named !== undefined ? hit.named : undigested(body.name);
    throw catalogued(
      "E0701",
      hit.through,
      [
        abstract === undefined ? "undefined" : typing.rec(abstract).name,
        named,
        member,
      ],
      hit.start,
      hit.end,
    );
  }
}

// Each `equals` a comparison of two values runs, as codegen finds them: a class's own stops the
// search, and otherwise its base and fields, an object's fields and a union's members compare.
function comparedBy(
  typing: Ref<Typing>,
  equalities: Ref<Tables["equalities"]>,
  t: Type | undefined,
  seen: Mut<TypeSet<Type>>,
): InstanceId[] {
  let out: InstanceId[] = [];
  comparedInto(typing, equalities, t, seen, out);
  return out;
}

function comparedInto(
  typing: Ref<Typing>,
  equalities: Ref<Tables["equalities"]>,
  t: Type | undefined,
  seen: Mut<TypeSet<Type>>,
  out: Mut<InstanceId[]>,
): void {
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
    for (const f of r.fields)
      comparedInto(typing, equalities, f.type, seen, out);
    return;
  }
  if (r.kind === "union")
    for (const u of r.members) comparedInto(typing, equalities, u, seen, out);
  if (r.kind === "object")
    for (const f of r.fields)
      comparedInto(typing, equalities, f.type, seen, out);
}

function closureRoot(arenas: Ref<Arenas>, i: InstanceId): InstanceId {
  const closure = bodyOf(arenas, arenas.instanceOf(i)).closure === undefined ? undefined : bodyOf(arenas, arenas.instanceOf(i)).closure.clone();
  return closure !== undefined ? closureRoot(arenas, closure.parent) : i;
}

// The key `Checker.lentBy` holds a lender under: a function, its set of only-called parameters,
// and what an instance spells to that set. The first two hold no `;`, so no two keys collide.
function lenderKey(body: BodyId, spelled: string, key: string): string {
  return `${body};${spelled};${key}`;
}

function isWordChar(src: string, i: i64): boolean {
  if (i < 0 || i >= (src.length as i64)) return false;
  return /[\w$]/.test(src[i as usize]!);
}

// How a place is written, as a type predicate's panic names it.
function placeText(x: Ref<Expr>): string {
  if (x.kind === "member") return `${placeText(x.object)}.${x.name}`;
  return x.kind === "ident" ? x.name : "this";
}

// Whether a comptime value can initialize a `@threadLocal` global statically without runtime
// allocation or thread-exit drops: primitives, null pointers, fixed-size arrays, and plain
// objects/classes/variants whose fields are themselves constant.
function isConstantTlsValue(
  typing: Mut<Typing>,
  tagged: Ref<Value>,
  type: Type,
): boolean {
  const v: Ref<Value> =
    typeof tagged === "object" && tagged.kind === "member"
      ? tagged.value
      : tagged;
  const r = typeof type === "string" ? undefined : typing.rec(type);
  if (r?.kind === "literal") return true;
  if (isInteger(type)) return typeof v === "bigint";
  if (isFloat(type)) return typeof v === "number";
  if (type === "boolean") return typeof v === "boolean";
  if (typeof v !== "object" || r === undefined) return false;
  if (r.kind === "pointer") {
    return (
      v.kind === "pointer" &&
      v.at.length === 1 &&
      v.at[0]!.to === undefined &&
      v.at[0]!.index === 0n
    );
  }
  if (r.kind === "fixed" && r.simd !== true) {
    if (v.kind !== "array" || v.items.length !== r.size) return false;
    for (const item of v.items)
      if (!isConstantTlsValue(typing, item, r.element)) return false;
    return true;
  }
  if (r.kind === "object" || r.kind === "class" || r.kind === "variant") {
    if (r.kind === "class" && r.base !== undefined) {
      if (!isConstantTlsValue(typing, v, r.base)) return false;
    }
    let i: usize = 0;
    for (const f of typing.storedFields(type as Exclude<Type, string>)) {
      const ok =
        v.kind === "variant"
          ? i < v.args.length && isConstantTlsValue(typing, v.args[i]!, f.type)
          : v.kind === "record"
            ? v.fields.has(f.name) &&
              isConstantTlsValue(typing, v.fields.get(f.name)!, f.type)
            : false;
      i++;
      if (!ok) return false;
    }
    return true;
  }
  return false;
}
