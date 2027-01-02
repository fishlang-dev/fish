// Deterministic parallel body checking support: partitions top-level bodies and declared classes
// across worker threads, clones isolated per-worker compilation state, and merges diagnostics in
// canonical source order regardless of worker count or thread completion order.
import type { BodyId } from "./arenas.fsh";
import {
  macroCompilation,
  type Compilation,
  type ModuleExport,
  type Packages,
} from "./compilation.fsh";
import { CompileError } from "./diag.fsh";
import { writtenSpan, type SourceFile } from "./program.fsh";

// Minimum combined top-level body and declared class count before spawning worker threads.
export const DEFAULT_PARALLEL_CHECK_THRESHOLD: usize = 2;

// One worker's deterministic slice of top-level bodies and declared classes.
export type CheckPartition = {
  workerIndex: usize;
  bodyIndices: usize[];
  classIndices: usize[];
};

// Diagnostics and causal links returned by one parallel check worker.
export class CheckWorkerOutcome {
  workerIndex: usize;
  checkedBodies: usize;
  checkedClasses: usize;
  errors: CompileError[];
  pendingErrors: CompileError[];
  bodyCauses: [CompileError, CompileError][];
  tryCallees: [CompileError, BodyId[]][];
  failed: [BodyId, CompileError][];
  unending: boolean;

  constructor(
    workerIndex: usize,
    checkedBodies: usize,
    checkedClasses: usize,
    errors: CompileError[],
    pendingErrors: CompileError[],
    bodyCauses: [CompileError, CompileError][],
    tryCallees: [CompileError, BodyId[]][],
    failed: [BodyId, CompileError][],
    unending: boolean,
  ) {
    this.workerIndex = workerIndex;
    this.checkedBodies = checkedBodies;
    this.checkedClasses = checkedClasses;
    this.errors = errors;
    this.pendingErrors = pendingErrors;
    this.bodyCauses = bodyCauses;
    this.tryCallees = tryCallees;
    this.failed = failed;
    this.unending = unending;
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
};

// Resolves the configured check worker count; defaults to 1 unless `--check-workers <n>` is set.
export function resolveCheckWorkers(configured: usize | undefined): usize {
  if (configured === undefined || configured < 1) return 1;
  return configured;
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
  for (const idx of ordered) {
    const o: Ref<CheckWorkerOutcome> = outcomes[idx]!;
    checkedBodies += o.checkedBodies;
    checkedClasses += o.checkedClasses;
    if (o.errors.length > 0) hasTopOrClassError = true;
    if (o.unending) unending = true;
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
  };
}
