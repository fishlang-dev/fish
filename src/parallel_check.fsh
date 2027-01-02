// Deterministic parallel body checking support: partitions top-level bodies and declared classes
// across worker threads, clones isolated per-worker compilation state, transfers checked body
// instances and worker-created types back to the main checker without re-checking them, and merges
// diagnostics in canonical source order regardless of worker count or thread completion order.
import { replace } from "std:mem";
import type {
  BodyId,
  Instance,
  InstanceId,
  Local,
  LocalId,
  Raise,
} from "./arenas.fsh";
import {
  macroCompilation,
  type Compilation,
  type ModuleExport,
  type Packages,
  type VersionSpec,
} from "./compilation.fsh";
import { CompileError } from "./diag.fsh";
import type { NodeMap } from "./nodes.fsh";
import type { Expr, Param, Stmt } from "./parser.fsh";
import { writtenSpan, type SourceFile } from "./program.fsh";
import {
  idOf,
  Typing,
  type ClassType,
  type DynType,
  type Field,
  type Type,
  type TypeRecord,
  type UnionType,
} from "./typing.fsh";

// Minimum combined top-level body and declared class count before spawning worker threads.
export const DEFAULT_PARALLEL_CHECK_THRESHOLD: usize = 2;

// Upper bound on spawned parallel check workers to prevent excessive memory duplication.
export const MAX_CHECK_WORKERS: usize = 16;

// Per-worker disjoint AST node-id stride so synthetic nodes created on workers never collide.
export const WORKER_NODE_ID_STRIDE: usize = 1000000;

// One worker's deterministic slice of top-level bodies and declared classes.
export type CheckPartition = {
  workerIndex: usize;
  bodyIndices: usize[];
  classIndices: usize[];
};

// Canonical description of a callee `InstanceId` created inside a worker, resolved on main by
// `(body, remappedBindings)`.
export type CallTargetDesc = {
  workerId: InstanceId;
  body: BodyId;
  bindings: [string, Type][];
};

// A local variable allocated by a worker for a transferred body instance.
export type LocalTransfer = {
  workerId: LocalId;
  local: Local;
};

// One fully checked body instance from a worker, ready to merge into the main checker without
// re-checking the body on the main thread.
export class CheckedBodyTransfer {
  bodyId: BodyId;
  instance: Instance;
  locals: LocalTransfer[];
  changedLocals: LocalId[];
  constableLocals: LocalId[];
  declarations: usize[];
  callTargets: CallTargetDesc[];
  tree: Stmt[];
  params: Param[];
  paramsRebuilt: boolean;
  maxNodeId: usize;

  constructor(
    bodyId: BodyId,
    instance: Instance,
    locals: LocalTransfer[],
    changedLocals: LocalId[],
    constableLocals: LocalId[],
    declarations: usize[],
    callTargets: CallTargetDesc[],
    tree: Stmt[],
    params: Param[],
    paramsRebuilt: boolean,
    maxNodeId: usize,
  ) {
    this.bodyId = bodyId;
    this.instance = instance;
    this.locals = locals;
    this.changedLocals = changedLocals;
    this.constableLocals = constableLocals;
    this.declarations = declarations;
    this.callTargets = callTargets;
    this.tree = tree;
    this.params = params;
    this.paramsRebuilt = paramsRebuilt;
    this.maxNodeId = maxNodeId;
  }
}

// Checked body transfers, worker-created type records, diagnostics, and causal links returned by
// one parallel check worker.
export class CheckWorkerOutcome {
  workerIndex: usize;
  checkedBodies: usize;
  checkedClasses: usize;
  extraTypes: TypeRecord[];
  transfers: CheckedBodyTransfer[];
  errors: CompileError[];
  pendingErrors: CompileError[];
  bodyCauses: [CompileError, CompileError][];
  tryCallees: [CompileError, BodyId[]][];
  failed: [BodyId, CompileError][];
  unending: boolean;
  fatalError: string | undefined;

  constructor(
    workerIndex: usize,
    checkedBodies: usize,
    checkedClasses: usize,
    extraTypes: TypeRecord[],
    transfers: CheckedBodyTransfer[],
    errors: CompileError[],
    pendingErrors: CompileError[],
    bodyCauses: [CompileError, CompileError][],
    tryCallees: [CompileError, BodyId[]][],
    failed: [BodyId, CompileError][],
    unending: boolean,
    fatalError: string | undefined,
  ) {
    this.workerIndex = workerIndex;
    this.checkedBodies = checkedBodies;
    this.checkedClasses = checkedClasses;
    this.extraTypes = extraTypes;
    this.transfers = transfers;
    this.errors = errors;
    this.pendingErrors = pendingErrors;
    this.bodyCauses = bodyCauses;
    this.tryCallees = tryCallees;
    this.failed = failed;
    this.unending = unending;
    this.fatalError = fatalError;
  }
}

// Canonical merged diagnostics from all parallel check workers.
export type MergedCheckDiagnostics = {
  errors: CompileError[];
  bodyCauses: [CompileError, CompileError][];
  tryCallees: [CompileError, BodyId[]][];
  failed: [BodyId, CompileError][];
  unending: boolean;
  checkedBodies: usize;
  checkedClasses: usize;
  fatalError: string | undefined;
};

// Resolves the configured check worker count; defaults to 1 unless `--check-workers <n>` is set.
export function resolveCheckWorkers(configured: usize | undefined): usize {
  if (configured === undefined || configured < 1) return 1;
  return configured;
}

// Caps requested worker count against available work items and `MAX_CHECK_WORKERS`.
export function capCheckWorkers(requested: usize, totalWork: usize): usize {
  const capped =
    requested > MAX_CHECK_WORKERS ? MAX_CHECK_WORKERS : requested;
  return capped < totalWork ? capped : totalWork;
}

// Partitions `bodyCount` top-level bodies and `classCount` declared classes round-robin across
// `workers` partitions so each worker gets a balanced deterministic slice in ascending order.
export function partitionCheckWork(
  bodyCount: usize,
  classCount: usize,
  workers: usize,
): CheckPartition[] {
  const count: usize = workers < 1 ? 1 : workers;
  let out: CheckPartition[] = [];
  for (let w: usize = 0; w < count; w++) {
    out.push({ workerIndex: w, bodyIndices: [], classIndices: [] });
  }
  for (let i: usize = 0; i < bodyCount; i++) {
    out[i % count]!.bodyIndices.push(i);
  }
  for (let i: usize = 0; i < classCount; i++) {
    out[i % count]!.classIndices.push(i);
  }
  return out;
}

// Clones a `Compilation` for an isolated parallel check worker thread with fresh mutable arenas,
// typing, and rewrites, and forces single-threaded execution inside the worker.
export function workerCompilation(c: Ref<Compilation>): Compilation {
  let copy = macroCompilation(c);
  copy.session.reachableOnly = c.session.reachableOnly;
  copy.session.plain = c.session.plain;
  copy.session.moveWorkers = 1;
  copy.session.checkWorkers = 1;
  if (c.session.sandbox !== undefined) {
    copy.session.sandbox = {
      enabled: c.session.sandbox!.enabled,
      allowed: [...c.session.sandbox!.allowed],
    };
  }
  for (const [id, spec] of c.versionSpecs) {
    const clonedSpec: VersionSpec = {
      version: spec.version,
      migrate: spec.migrate,
      from: spec.from,
      start: spec.start,
      end: spec.end,
      migrateStart: spec.migrateStart,
      migrateEnd: spec.migrateEnd,
      fromStart: spec.fromStart,
      fromEnd: spec.fromEnd,
    };
    copy.versionSpecs.set(id, clonedSpec);
  }
  for (const id of c.strictJsonTypes) copy.strictJsonTypes.add(id);
  if (c.published !== undefined) {
    let pub = new Set<string>();
    for (const name of c.published!) pub.add(name);
    copy.published = pub;
  }
  if (c.moduleExports !== undefined) {
    let exps: ModuleExport[] = [];
    for (const e of c.moduleExports!) {
      exps.push({ ...e, at: { start: e.at.start, end: e.at.end } });
    }
    copy.moduleExports = exps;
  }
  if (c.packages !== undefined) {
    let barred = new Map<string, CompileError>();
    for (const [k, v] of c.packages!.barred) barred.set(k, v.clone());
    const pkgs: Packages = {
      root: c.packages!.root,
      placed: c.packages!.placed,
      barred,
    };
    copy.packages = pkgs;
  }
  if (c.editionWarnings !== undefined) {
    let ew: CompileError[] = [];
    for (const w of c.editionWarnings!) ew.push(w.clone());
    copy.editionWarnings = ew;
  }
  if (c.importWarnings !== undefined) {
    let iw: CompileError[] = [];
    for (const w of c.importWarnings!) iw.push(w.clone());
    copy.importWarnings = iw;
  }
  return copy;
}

// Re-interns a worker `Type` into `mainTyping`. Types at or below `baseTypeCount` already share
// identical ids with `mainTyping`; structural types above `baseTypeCount` are re-interned via
// `extraTypes`. Returns `undefined` if the type depends on a non-structural worker-only identity.
export function reinternWorkerType(
  t: Type,
  baseTypeCount: usize,
  extraTypes: Ref<TypeRecord[]>,
  mainTyping: Mut<Typing>,
  cache: Mut<Map<usize, Type>>,
): Type | undefined {
  if (typeof t === "string") return t;
  const id = idOf(t);
  if (id <= baseTypeCount) return t;
  const cached = cache.get(id);
  if (cached !== undefined) return cached;
  const idx = id - baseTypeCount - 1;
  if (idx >= extraTypes.length) return undefined;
  const rec: Ref<TypeRecord> = extraTypes[idx]!;
  let made: Type;
  if (rec.kind === "array") {
    const elem = reinternWorkerType(
      rec.element,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (elem === undefined) return undefined;
    made = mainTyping.arrayType(elem, rec.typed, rec.readonly);
  } else if (rec.kind === "fixed") {
    const elem = reinternWorkerType(
      rec.element,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (elem === undefined) return undefined;
    made = mainTyping.fixedType(
      elem,
      rec.size,
      rec.simd === true,
      rec.readonly,
    );
  } else if (rec.kind === "map") {
    const k = reinternWorkerType(
      rec.key,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    const v = reinternWorkerType(
      rec.value,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (k === undefined || v === undefined) return undefined;
    made = mainTyping.mapType(k, v, rec.set, rec.dict, rec.readonly);
  } else if (rec.kind === "ref") {
    const to = reinternWorkerType(
      rec.to,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (to === undefined) return undefined;
    made = mainTyping.refType(to, rec.mutable, rec.life);
  } else if (rec.kind === "pointer") {
    const to = reinternWorkerType(
      rec.to,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (to === undefined) return undefined;
    made = mainTyping.pointerType(to, rec.mutable);
  } else if (rec.kind === "shared") {
    const of = reinternWorkerType(
      rec.of,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (of === undefined) return undefined;
    made = mainTyping.sharedType(of, rec.which);
  } else if (rec.kind === "interior") {
    const of = reinternWorkerType(
      rec.of,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (of === undefined) return undefined;
    made = mainTyping.interiorType(rec.which, of);
  } else if (rec.kind === "handle" && rec.joined === undefined) {
    const gives = reinternWorkerType(
      rec.gives,
      baseTypeCount,
      extraTypes,
      mainTyping,
      cache,
    );
    if (gives === undefined) return undefined;
    let throws: Type | undefined = undefined;
    if (rec.throws !== undefined) {
      throws = reinternWorkerType(
        rec.throws,
        baseTypeCount,
        extraTypes,
        mainTyping,
        cache,
      );
      if (throws === undefined) return undefined;
    }
    made = mainTyping.handleType(gives, throws);
  } else if (
    rec.kind === "object" &&
    rec.rest === undefined &&
    rec.tuple !== true &&
    rec.match !== true &&
    rec.required === undefined &&
    rec.shape === undefined
  ) {
    let fields: Field[] = [];
    for (const f of rec.fields) {
      const ft = reinternWorkerType(
        f.type,
        baseTypeCount,
        extraTypes,
        mainTyping,
        cache,
      );
      if (ft === undefined) return undefined;
      fields.push({ ...f, type: ft });
    }
    made = mainTyping.objectType(
      fields,
      false,
      rec.readonly === true,
      rec.version,
      rec.strict === true,
    );
  } else if (rec.kind === "union" && rec.unknown !== true) {
    let members: Type[] = [];
    for (const m of rec.members) {
      const mt = reinternWorkerType(
        m,
        baseTypeCount,
        extraTypes,
        mainTyping,
        cache,
      );
      if (mt === undefined) return undefined;
      members.push(mt);
    }
    made = mainTyping.unionType(members, rec.name);
  } else if (rec.kind === "literal" && rec.owner === undefined) {
    made = mainTyping.literalType(rec.value);
  } else {
    return undefined;
  }
  cache.set(id, made);
  return made;
}

// Checks whether a worker `Type` can be re-interned into `mainTyping` without mutating `mainTyping`.
export function canReinternWorkerType(
  t: Type,
  baseTypeCount: usize,
  extraTypes: Ref<TypeRecord[]>,
  seen: Mut<Map<usize, boolean>>,
): boolean {
  if (typeof t === "string") return true;
  const id = idOf(t);
  if (id <= baseTypeCount) return true;
  const known = seen.get(id);
  if (known !== undefined) return known;
  const idx = id - baseTypeCount - 1;
  if (idx >= extraTypes.length) {
    seen.set(id, false);
    return false;
  }
  // Guard against unexpected cycles.
  seen.set(id, false);
  const rec: Ref<TypeRecord> = extraTypes[idx]!;
  let ok = false;
  if (rec.kind === "array" || rec.kind === "fixed") {
    ok = canReinternWorkerType(rec.element, baseTypeCount, extraTypes, seen);
  } else if (rec.kind === "map") {
    ok =
      canReinternWorkerType(rec.key, baseTypeCount, extraTypes, seen) &&
      canReinternWorkerType(rec.value, baseTypeCount, extraTypes, seen);
  } else if (rec.kind === "ref" || rec.kind === "pointer") {
    ok = canReinternWorkerType(rec.to, baseTypeCount, extraTypes, seen);
  } else if (rec.kind === "shared" || rec.kind === "interior") {
    ok = canReinternWorkerType(rec.of, baseTypeCount, extraTypes, seen);
  } else if (rec.kind === "handle" && rec.joined === undefined) {
    ok =
      canReinternWorkerType(rec.gives, baseTypeCount, extraTypes, seen) &&
      (rec.throws === undefined ||
        canReinternWorkerType(rec.throws, baseTypeCount, extraTypes, seen));
  } else if (
    rec.kind === "object" &&
    rec.rest === undefined &&
    rec.tuple !== true &&
    rec.match !== true &&
    rec.required === undefined &&
    rec.shape === undefined
  ) {
    ok = true;
    for (const f of rec.fields) {
      if (!canReinternWorkerType(f.type, baseTypeCount, extraTypes, seen)) {
        ok = false;
        break;
      }
    }
  } else if (rec.kind === "union" && rec.unknown !== true) {
    ok = true;
    for (const m of rec.members) {
      if (!canReinternWorkerType(m, baseTypeCount, extraTypes, seen)) {
        ok = false;
        break;
      }
    }
  } else if (rec.kind === "literal" && rec.owner === undefined) {
    ok = true;
  }
  seen.set(id, ok);
  return ok;
}

// Total deterministic ordering for diagnostics: source span start, then end, then code, then message.
export function compareDiagnostics(
  a: Ref<CompileError>,
  b: Ref<CompileError>,
): i64 {
  if (a.start !== b.start) return a.start < b.start ? -1 : 1;
  if (a.end !== b.end) return a.end < b.end ? -1 : 1;
  if (a.code !== b.code) return a.code < b.code ? -1 : 1;
  if (a.message !== b.message) return a.message < b.message ? -1 : 1;
  return 0;
}

// Merges worker outcomes in canonical `workerIndex` order, deduplicating diagnostics by written
// source span and message and sorting deterministically by source order.
export function mergeWorkerOutcomes(
  outcomes: Ref<CheckWorkerOutcome[]>,
  files: Ref<SourceFile[]>,
): MergedCheckDiagnostics {
  let ordered: usize[] = [];
  for (let i: usize = 0; i < outcomes.length; i++) ordered.push(i);
  ordered.sort((ai, bi) => {
    const a = outcomes[ai]!.workerIndex;
    const b = outcomes[bi]!.workerIndex;
    return a < b ? -1 : a > b ? 1 : 0;
  });

  let hasTopOrClassError = false;
  let checkedBodies: usize = 0;
  let checkedClasses: usize = 0;
  let unending = false;
  let fatalError: string | undefined = undefined;
  for (const idx of ordered) {
    const o: Ref<CheckWorkerOutcome> = outcomes[idx]!;
    checkedBodies += o.checkedBodies;
    checkedClasses += o.checkedClasses;
    if (o.errors.length > 0) hasTopOrClassError = true;
    if (o.unending) unending = true;
    if (fatalError === undefined && o.fatalError !== undefined)
      fatalError = o.fatalError;
  }

  let errors: CompileError[] = [];
  let seenSpans: { start: usize; end: usize; code: string; message: string }[] =
    [];
  const pushUnique = (e: Ref<CompileError>): void => {
    const at = writtenSpan(files, { start: e.start, end: e.end });
    for (const s of seenSpans) {
      if (
        s.start === at.start &&
        s.end === at.end &&
        s.code === e.code &&
        s.message === e.message
      )
        return;
    }
    seenSpans.push({
      start: at.start,
      end: at.end,
      code: e.code,
      message: e.message,
    });
    errors.push(e.clone());
  };

  let bodyCauses: [CompileError, CompileError][] = [];
  let tryCallees: [CompileError, BodyId[]][] = [];
  let failed: [BodyId, CompileError][] = [];
  let failedSeen = new Set<BodyId>();

  for (const idx of ordered) {
    const o: Ref<CheckWorkerOutcome> = outcomes[idx]!;
    for (const e of o.errors) pushUnique(e);
    if (!hasTopOrClassError) {
      for (const e of o.pendingErrors) pushUnique(e);
    }
    for (const pair of o.bodyCauses) {
      bodyCauses.push([pair[0].clone(), pair[1].clone()]);
    }
    for (const pair of o.tryCallees) {
      tryCallees.push([pair[0].clone(), [...pair[1]]]);
    }
    for (const pair of o.failed) {
      if (!failedSeen.has(pair[0])) {
        failedSeen.add(pair[0]);
        failed.push([pair[0], pair[1].clone()]);
      }
    }
  }

  errors.sort(compareDiagnostics);
  return {
    errors,
    bodyCauses,
    tryCallees,
    failed,
    unending,
    checkedBodies,
    checkedClasses,
    fatalError,
  };
}

// Validates that every `Type` and `CallTargetDesc` referenced by `transfer` can be re-interned
// into the main checker before any mutation occurs.
export function canTransferCheckedBody(
  transfer: Ref<CheckedBodyTransfer>,
  baseTypeCount: usize,
  baseBodyCount: usize,
  extraTypes: Ref<TypeRecord[]>,
  seen: Mut<Map<usize, boolean>>,
): boolean {
  const inst: Ref<Instance> = transfer.instance;
  if (!canReinternWorkerType(inst.returns, baseTypeCount, extraTypes, seen))
    return false;
  if (
    inst.throws !== undefined &&
    !canReinternWorkerType(inst.throws, baseTypeCount, extraTypes, seen)
  )
    return false;
  if (inst.signature !== undefined) {
    for (const t of inst.signature) {
      if (!canReinternWorkerType(t, baseTypeCount, extraTypes, seen))
        return false;
    }
  }
  if (inst.branded !== undefined) {
    if (
      !canReinternWorkerType(
        inst.branded.returns,
        baseTypeCount,
        extraTypes,
        seen,
      )
    )
      return false;
    for (const t of inst.branded.params.values()) {
      if (!canReinternWorkerType(t, baseTypeCount, extraTypes, seen))
        return false;
    }
  }
  for (const k of inst.types.ids()) {
    const t = inst.types.getById(k);
    if (
      t !== undefined &&
      !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
    )
      return false;
  }
  if (inst.spelled !== undefined) {
    for (const k of inst.spelled.ids()) {
      const t = inst.spelled.getById(k);
      if (
        t !== undefined &&
        !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
      )
        return false;
    }
  }
  for (const k of inst.coercions.ids()) {
    const t = inst.coercions.getById(k);
    if (
      t !== undefined &&
      !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
    )
      return false;
  }
  for (const k of inst.caught.ids()) {
    const t = inst.caught.getById(k);
    if (
      t !== undefined &&
      !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
    )
      return false;
  }
  for (const k of inst.raises.ids()) {
    const r = inst.raises.getById(k)!;
    if (
      !canReinternWorkerType(r.from, baseTypeCount, extraTypes, seen) ||
      !canReinternWorkerType(r.to, baseTypeCount, extraTypes, seen)
    )
      return false;
    if (
      r.wrapper !== undefined &&
      !canReinternWorkerType(r.wrapper, baseTypeCount, extraTypes, seen)
    )
      return false;
    if (
      r.param !== undefined &&
      !canReinternWorkerType(r.param, baseTypeCount, extraTypes, seen)
    )
      return false;
  }
  if (inst.narrowedFields !== undefined) {
    for (const k of inst.narrowedFields.ids()) {
      const t = inst.narrowedFields.getById(k);
      if (
        t !== undefined &&
        !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
      )
        return false;
    }
  }
  if (inst.boxedMembers !== undefined) {
    for (const k of inst.boxedMembers.ids()) {
      const t = inst.boxedMembers.getById(k);
      if (
        t !== undefined &&
        !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
      )
        return false;
    }
  }
  if (inst.optionalCallables !== undefined) {
    for (const k of inst.optionalCallables.ids()) {
      const t = inst.optionalCallables.getById(k);
      if (
        t !== undefined &&
        !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
      )
        return false;
    }
  }
  if (inst.everyNarrows !== undefined) {
    for (const k of inst.everyNarrows.ids()) {
      const t = inst.everyNarrows.getById(k);
      if (
        t !== undefined &&
        !canReinternWorkerType(t, baseTypeCount, extraTypes, seen)
      )
        return false;
    }
  }
  for (const t of inst.told.holds) {
    if (!canReinternWorkerType(t, baseTypeCount, extraTypes, seen))
      return false;
  }
  for (const lt of transfer.locals) {
    if (
      !canReinternWorkerType(lt.local.type, baseTypeCount, extraTypes, seen)
    )
      return false;
    if (lt.local.generic !== undefined && lt.local.generic > baseBodyCount)
      return false;
  }
  for (const ct of transfer.callTargets) {
    if (ct.body > baseBodyCount) return false;
    for (const pair of ct.bindings) {
      if (!canReinternWorkerType(pair[1], baseTypeCount, extraTypes, seen))
        return false;
    }
  }
  return true;
}

// Remaps all `Type`, `LocalId`, and `InstanceId` references inside a transferred `Instance`
// in place once `localMap` and `instMap` are populated and every type has been validated.
export function remapTransferredInstance(
  inst: Mut<Instance>,
  mainInstId: InstanceId,
  baseTypeCount: usize,
  extraTypes: Ref<TypeRecord[]>,
  mainTyping: Mut<Typing>,
  typeCache: Mut<Map<usize, Type>>,
  localMap: Ref<Map<LocalId, LocalId>>,
  instMap: Ref<Map<InstanceId, InstanceId>>,
): void {
  const mapT = (t: Type): Type =>
    reinternWorkerType(t, baseTypeCount, extraTypes, mainTyping, typeCache)!;
  inst.id = mainInstId;
  inst.returns = mapT(inst.returns);
  if (inst.throws !== undefined) inst.throws = mapT(inst.throws!);
  if (inst.signature !== undefined) {
    let sig: Type[] = [];
    for (const t of inst.signature!) sig.push(mapT(t));
    inst.signature = sig;
  }
  if (inst.resultLocal !== undefined) {
    const mapped = localMap.get(inst.resultLocal!);
    if (mapped !== undefined) inst.resultLocal = mapped;
  }
  if (inst.branded !== undefined) {
    let params = new Map<LocalId, Type>();
    for (const [lid, t] of inst.branded!.params) {
      params.set(localMap.get(lid) ?? lid, mapT(t));
    }
    inst.branded = { params, returns: mapT(inst.branded!.returns) };
  }
  for (const k of inst.types.ids()) {
    const t = inst.types.getById(k);
    if (t !== undefined) inst.types.setValueById(k, mapT(t));
  }
  if (inst.spelled !== undefined) {
    let spelled = replace<NodeMap<Expr, Type> | undefined>(
      inst.spelled,
      undefined,
    )!;
    for (const k of spelled.ids()) {
      const t = spelled.getById(k);
      if (t !== undefined) spelled.setValueById(k, mapT(t));
    }
    inst.spelled = spelled;
  }
  for (const k of inst.locals.ids()) {
    const lid = inst.locals.getById(k);
    if (lid !== undefined) {
      const mapped = localMap.get(lid);
      if (mapped !== undefined) inst.locals.setValueById(k, mapped);
    }
  }
  for (const k of inst.calls.ids()) {
    const cid = inst.calls.getById(k);
    if (cid !== undefined) {
      const mapped = instMap.get(cid);
      if (mapped !== undefined) inst.calls.setValueById(k, mapped);
    }
  }
  for (const k of inst.setters.ids()) {
    const sid = inst.setters.getById(k);
    if (sid !== undefined) {
      const mapped = instMap.get(sid);
      if (mapped !== undefined) inst.setters.setValueById(k, mapped);
    }
  }
  for (const k of inst.coercions.ids()) {
    const t = inst.coercions.getById(k);
    if (t !== undefined) inst.coercions.setValueById(k, mapT(t));
  }
  for (const k of inst.caught.ids()) {
    const t = inst.caught.getById(k);
    if (t !== undefined) inst.caught.setValueById(k, mapT(t));
  }
  for (const k of inst.raises.ids()) {
    const r = inst.raises.getById(k)!;
    const mapped: Raise = {
      from: mapT(r.from),
      to: mapT(r.to),
      wrapper:
        r.wrapper !== undefined ? (mapT(r.wrapper) as ClassType) : undefined,
      param: r.param !== undefined ? mapT(r.param) : undefined,
      via: r.via !== undefined ? (instMap.get(r.via) ?? r.via) : undefined,
    };
    inst.raises.setValueById(k, mapped);
  }
  if (inst.narrowedFields !== undefined) {
    let nf = replace<NodeMap<Expr, Type> | undefined>(
      inst.narrowedFields,
      undefined,
    )!;
    for (const k of nf.ids()) {
      const t = nf.getById(k);
      if (t !== undefined) nf.setValueById(k, mapT(t));
    }
    inst.narrowedFields = nf;
  }
  if (inst.boxedMembers !== undefined) {
    let bm = replace<NodeMap<Expr, DynType> | undefined>(
      inst.boxedMembers,
      undefined,
    )!;
    for (const k of bm.ids()) {
      const t = bm.getById(k);
      if (t !== undefined) bm.setValueById(k, mapT(t) as DynType);
    }
    inst.boxedMembers = bm;
  }
  if (inst.optionalCallables !== undefined) {
    let oc = replace<NodeMap<Expr, UnionType> | undefined>(
      inst.optionalCallables,
      undefined,
    )!;
    for (const k of oc.ids()) {
      const t = oc.getById(k);
      if (t !== undefined) oc.setValueById(k, mapT(t) as UnionType);
    }
    inst.optionalCallables = oc;
  }
  if (inst.everyNarrows !== undefined) {
    let en = replace<NodeMap<Expr, Type> | undefined>(
      inst.everyNarrows,
      undefined,
    )!;
    for (const k of en.ids()) {
      const t = en.getById(k);
      if (t !== undefined) en.setValueById(k, mapT(t));
    }
    inst.everyNarrows = en;
  }
  let holds: Type[] = [];
  for (const t of inst.told.holds) holds.push(mapT(t));
  inst.told.holds = holds;
}
