// Unified inferred effect system tracking five orthogonal dimensions across the call graph:
// async, throws, blocking, allocates, and capabilities (net, fs, spawn, ffi, unsafe).
//
// Effects are represented as a monotonic bitmask (`EffectBits`) over a finite lattice and
// propagated to a fixed point across all compiled instances, separating call effects from
// poll effects for async and generator bodies. The same inferred table enforces `@noalloc`
// constraints, informs blocking call warnings, and formats `fishc check --effects` reports.
import {
  bodyOf,
  statementsOf,
  type Body,
  type Instance,
  type InstanceId,
} from "./arenas.fsh";
import { moduleNeeds, preludeNeeds } from "./capabilities.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten, integerMethod } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Capability } from "./manifest.fsh";
import type { Expr, ObjectProp, Span, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { isInteger, TypeMap, type Type } from "./typing.fsh";

// Bitmask over the compiler-known effect lattice.
export type EffectBits = u32;

export const EFF_NONE: EffectBits = 0 as u32;

// Capability bits (bits 0..4, matching `Capability` in `src/manifest.fsh`).
export const CAP_NET: EffectBits = 1 as u32;
export const CAP_FS: EffectBits = 2 as u32;
export const CAP_SPAWN: EffectBits = 4 as u32;
export const CAP_FFI: EffectBits = 8 as u32;
export const CAP_UNSAFE: EffectBits = 16 as u32;
export const CAP_ALL: EffectBits = 31 as u32;

// Orthogonal effect dimensions (bits 5..8).
export const EFF_ASYNC: EffectBits = 32 as u32;
export const EFF_THROWS: EffectBits = 64 as u32;
export const EFF_BLOCKING: EffectBits = 128 as u32;
export const EFF_ALLOC: EffectBits = 256 as u32;

export const EFF_ALL: EffectBits = 511 as u32;

// Structured projection of `EffectBits` across all five effect dimensions.
export type EffectSet = {
  bits: EffectBits;
  async: boolean;
  throws: boolean;
  throwsType?: string;
  blocking: boolean;
  allocates: boolean;
  capabilities: Capability[];
};

// Direct heap allocation site recorded for `@noalloc` diagnostics.
export type AllocSite = {
  reason: string;
  start: usize;
  end: usize;
};

// Awaited future edge recorded during AST scanning for transitive effect and witness propagation.
export type AwaitedFutureEdge = {
  target: InstanceId;
  start: usize;
  end: usize;
  raises: boolean;
};

// Inferred effects for one compiled function, method, constructor, or closure instance.
export type InstanceEffects = {
  id: InstanceId;
  name: string;
  // Direct effects performed by this body before call-graph propagation.
  own: EffectBits;
  // Transitive effects incurred by invoking this instance synchronously.
  // For async and generator functions, calling only constructs the future or generator.
  call: EffectBits;
  // Transitive effects of running this instance's body to completion (equals `call` for sync).
  poll: EffectBits;
  // Structured summary of `poll` across all five orthogonal dimensions.
  summary: EffectSet;
  // First direct heap allocation site in this body, if any.
  firstAlloc?: AllocSite;
  // First indirect call site (closure, Dyn, or function value) whose allocation behavior is opaque.
  firstIndirectCall?: Span;
  // Whether calling this instance synchronously may transitively perform an indirect call.
  callIndirect: boolean;
  // Whether running this instance's body to completion may transitively perform an indirect call.
  pollIndirect: boolean;
  // Awaited future edges from `await` expressions inside this body.
  awaitedFutures: AwaitedFutureEdge[];
};

// Effect inference result for all compiled instances in a program.
export type EffectTable = {
  byInstance: Map<InstanceId, InstanceEffects>;
  order: InstanceId[];
};

// Lattice join (least upper bound): union of two effect sets.
export function effectJoin(a: EffectBits, b: EffectBits): EffectBits {
  return (a | b) as u32;
}

// Lattice meet (greatest lower bound): intersection of two effect sets.
export function effectMeet(a: EffectBits, b: EffectBits): EffectBits {
  return (a & b) as u32;
}

// Whether `bits` includes all flags in `flag`.
export function effectHas(bits: EffectBits, flag: EffectBits): boolean {
  return (bits & flag) === flag;
}

// Whether `sub` is contained within `sup` (sub <= sup in the effect lattice).
export function effectSubset(sub: EffectBits, sup: EffectBits): boolean {
  return (sub & (~sup as u32)) === (0 as u32);
}

// Maps a `Capability` tag from `src/manifest.fsh` to its bit in `EffectBits`.
export function capabilityBit(cap: Capability): EffectBits {
  switch (cap) {
    case "net":
      return CAP_NET;
    case "fs":
      return CAP_FS;
    case "spawn":
      return CAP_SPAWN;
    case "ffi":
      return CAP_FFI;
    case "unsafe":
      return CAP_UNSAFE;
  }
}

// Extracts the `Capability` list from an effect bitmask in canonical order.
export function capabilitiesOf(bits: EffectBits): Capability[] {
  let out: Capability[] = [];
  if (effectHas(bits, CAP_NET)) out.push("net");
  if (effectHas(bits, CAP_FS)) out.push("fs");
  if (effectHas(bits, CAP_SPAWN)) out.push("spawn");
  if (effectHas(bits, CAP_FFI)) out.push("ffi");
  if (effectHas(bits, CAP_UNSAFE)) out.push("unsafe");
  return out;
}

// Builds a structured `EffectSet` from a bitmask and optional throws type description.
export function effectSetOf(
  bits: EffectBits,
  throwsType: string | undefined = undefined,
): EffectSet {
  return {
    bits,
    async: effectHas(bits, EFF_ASYNC),
    throws: effectHas(bits, EFF_THROWS),
    throwsType,
    blocking: effectHas(bits, EFF_BLOCKING),
    allocates: effectHas(bits, EFF_ALLOC),
    capabilities: capabilitiesOf(bits),
  };
}

// Human-readable list of effect labels for a bitmask (`["pure"]` when empty).
export function effectNames(bits: EffectBits): string[] {
  if (bits === EFF_NONE) return ["pure"];
  let out: string[] = [];
  if (effectHas(bits, EFF_ASYNC)) out.push("async");
  if (effectHas(bits, EFF_THROWS)) out.push("throws");
  if (effectHas(bits, EFF_BLOCKING)) out.push("blocking");
  if (effectHas(bits, EFF_ALLOC)) out.push("allocates");
  for (const cap of capabilitiesOf(bits)) out.push(`cap:${cap}`);
  return out;
}

// Formats an `EffectSet` as a compact comma-separated string.
export function formatEffectSet(set: Ref<EffectSet>): string {
  if (set.bits === EFF_NONE) return "pure";
  let parts: string[] = [];
  if (set.async) parts.push("async");
  if (set.throws) {
    parts.push(
      set.throwsType !== undefined ? `throws(${set.throwsType!})` : "throws",
    );
  }
  if (set.blocking) parts.push("blocking");
  if (set.allocates) parts.push("allocates");
  for (const cap of set.capabilities) parts.push(`cap:${cap}`);
  return parts.join(", ");
}

// Returns whether `id` has the `EFF_BLOCKING` call effect in `table`.
export function isBlockingInstance(
  table: Ref<EffectTable>,
  id: InstanceId,
): boolean {
  const entry = table.byInstance.get(id);
  return entry !== undefined && effectHas(entry.call, EFF_BLOCKING);
}

// Returns the structured `EffectSet` for `id`, or undefined if not in `table`.
export function effectsOf(
  table: Ref<EffectTable>,
  id: InstanceId,
): EffectSet | undefined {
  const entry = table.byInstance.get(id);
  if (entry === undefined) return undefined;
  return effectSetOf(entry.summary.bits, entry.summary.throwsType);
}

// Methods on dynamic collections and strings that allocate on the heap.
const ALLOCATING_METHODS = new Set<string>([
  "push",
  "unshift",
  "concat",
  "slice",
  "splice",
  "map",
  "filter",
  "flatMap",
  "flat",
  "toReversed",
  "toSorted",
  "toSpliced",
  "join",
  "split",
  "repeat",
  "replace",
  "replaceAll",
  "padStart",
  "padEnd",
  "toLowerCase",
  "toUpperCase",
  "trim",
  "trimStart",
  "trimEnd",
  "substring",
  "substr",
  "clone",
  "toString",
  "entries",
  "keys",
  "values",
]);

// Free built-in functions that allocate on the heap.
const ALLOCATING_BUILTINS = new Set<string>([
  "copyFrom",
  "uninitializedArray",
  "shared",
  "String",
]);

type DirectScan = {
  own: EffectBits;
  firstAlloc: AllocSite | undefined;
  firstIndirectCall: Span | undefined;
  awaitedFutures: AwaitedFutureEdge[];
};

// Built-in classes whose `new` expression allocates heap backing storage directly.
const HEAP_BUILTIN_CLASSES = new Set<string>([
  "Set",
  "Error",
  "TypeError",
  "RangeError",
  "SyntaxError",
  "ReferenceError",
  "URIError",
  "EvalError",
  "AggregateError",
  "IoError",
  "Buffer",
  "Request",
  "Response",
  "Headers",
  "URL",
  "URLSearchParams",
  "Router",
  "StateRouter",
  "RegExp",
]);

function recordAlloc(
  scan: Mut<DirectScan>,
  reason: string,
  start: usize,
  end: usize,
): void {
  scan.own = effectJoin(scan.own, EFF_ALLOC);
  if (scan.firstAlloc === undefined || start < scan.firstAlloc!.start)
    scan.firstAlloc = { reason, start, end };
}

function recordIndirect(scan: Mut<DirectScan>, start: usize, end: usize): void {
  if (
    scan.firstIndirectCall === undefined ||
    start < scan.firstIndirectCall!.start
  )
    scan.firstIndirectCall = { start, end };
}

function addCapabilities(
  scan: Mut<DirectScan>,
  caps: Ref<Capability[] | undefined>,
): void {
  if (caps === undefined) return;
  for (const c of caps) scan.own = effectJoin(scan.own, capabilityBit(c));
}

function inStdOffset(tables: Ref<Tables>, offset: usize): boolean {
  return offset >= STD_BASE || stdModuleAt(tables.files, offset) !== undefined;
}

function bareType(tables: Ref<Tables>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = tables.typing.recRef(t);
  if (r.kind === "ref") return bareType(tables, r.to);
  if (r.kind === "brand") return bareType(tables, r.base);
  if (r.kind === "recursive") return bareType(tables, r.of);
  return t;
}

// Whether a call site in `id` is only constructing an inline closure expression.
function isClosureConstruction(b: Ref<Body>, at: Ref<Span | undefined>): boolean {
  return (
    b.closure !== undefined &&
    at !== undefined &&
    at.start === b.start &&
    at.end === b.end
  );
}

// Capabilities inherent to a std body, reusing `src/capabilities.fsh`'s tables.
function stdBodyCapabilities(tables: Ref<Tables>, b: Ref<Body>): EffectBits {
  let bits: EffectBits = EFF_NONE;
  const rawMod = stdModuleAt(tables.files, b.start);
  if (rawMod !== undefined) {
    const mod = rawMod.startsWith("std:")
      ? rawMod.slice("std:".length as i64)
      : rawMod;
    const rawName = b.name;
    const spaceIdx = rawName.indexOf(" ");
    const clean = spaceIdx >= 0 ? rawName.slice(0, spaceIdx) : rawName;
    const dotIdx = clean.indexOf(".");
    const member = dotIdx >= 0 ? clean.slice(dotIdx + 1) : clean;
    const owner = dotIdx >= 0 ? clean.slice(0, dotIdx) : clean;
    let needs = moduleNeeds(mod, member);
    if (needs === undefined && owner !== member) needs = moduleNeeds(mod, owner);
    if (needs === undefined) needs = moduleNeeds(mod, "*");
    if (needs !== undefined) {
      for (const c of needs) bits = effectJoin(bits, capabilityBit(c));
    }
    return bits;
  }
  if (b.start >= STD_BASE) {
    const rawName = b.name;
    const spaceIdx = rawName.indexOf(" ");
    const clean = spaceIdx >= 0 ? rawName.slice(0, spaceIdx) : rawName;
    const dotIdx = clean.indexOf(".");
    const head = dotIdx >= 0 ? clean.slice(0, dotIdx) : clean;
    const member = dotIdx >= 0 ? clean.slice(dotIdx + 1) : clean;
    if (
      (head === "Router" || head === "StateRouter") &&
      member === "static"
    ) {
      bits = effectJoin(bits, CAP_FS);
    }
    const needs = preludeNeeds(head);
    if (needs !== undefined) {
      for (const c of needs) bits = effectJoin(bits, capabilityBit(c));
    }
  }
  return bits;
}

function scanStmts(
  tables: Ref<Tables>,
  id: InstanceId,
  futureOwners: Ref<TypeMap<Type, InstanceId>>,
  scan: Mut<DirectScan>,
  list: Ref<Stmt[]>,
): void {
  for (const s of list) scanStmt(tables, id, futureOwners, scan, s);
}

function scanStmt(
  tables: Ref<Tables>,
  id: InstanceId,
  futureOwners: Ref<TypeMap<Type, InstanceId>>,
  scan: Mut<DirectScan>,
  s: Ref<Stmt>,
): void {
  switch (s.kind) {
    case "expr":
      scanExpr(tables, id, futureOwners, scan, s.expr);
      return;
    case "let":
      for (const d of s.declarations) {
        if (d.init !== undefined)
          scanExpr(tables, id, futureOwners, scan, d.init);
      }
      return;
    case "return":
      if (s.value !== undefined)
        scanExpr(tables, id, futureOwners, scan, s.value);
      return;
    case "throw":
      scanExpr(tables, id, futureOwners, scan, s.value);
      return;
    case "try":
      scanStmts(tables, id, futureOwners, scan, s.block);
      if (s.handler !== undefined)
        scanStmts(tables, id, futureOwners, scan, s.handler);
      if (s.finalizer !== undefined)
        scanStmts(tables, id, futureOwners, scan, s.finalizer);
      return;
    case "if":
      scanExpr(tables, id, futureOwners, scan, s.cond);
      scanStmts(tables, id, futureOwners, scan, s.then);
      if (s.else !== undefined)
        scanStmts(tables, id, futureOwners, scan, s.else);
      return;
    case "while":
    case "doWhile":
      scanExpr(tables, id, futureOwners, scan, s.cond);
      scanStmts(tables, id, futureOwners, scan, s.body);
      return;
    case "for":
      if (s.init !== undefined)
        scanStmt(tables, id, futureOwners, scan, s.init);
      if (s.test !== undefined)
        scanExpr(tables, id, futureOwners, scan, s.test);
      if (s.update !== undefined)
        scanExpr(tables, id, futureOwners, scan, s.update);
      scanStmts(tables, id, futureOwners, scan, s.body);
      return;
    case "forOf":
      if (s.await === true) scan.own = effectJoin(scan.own, EFF_ASYNC);
      scanExpr(tables, id, futureOwners, scan, s.right);
      scanStmts(tables, id, futureOwners, scan, s.body);
      return;
    case "forIn":
      scanExpr(tables, id, futureOwners, scan, s.right);
      scanStmts(tables, id, futureOwners, scan, s.body);
      return;
    case "switch":
      scanExpr(tables, id, futureOwners, scan, s.discriminant);
      for (const c of s.cases) {
        if (c.test !== undefined)
          scanExpr(tables, id, futureOwners, scan, c.test);
        scanStmts(tables, id, futureOwners, scan, c.body);
      }
      return;
    case "labeled":
      scanStmt(tables, id, futureOwners, scan, s.body);
      return;
    case "unsafe":
      scan.own = effectJoin(scan.own, CAP_UNSAFE);
      scanStmts(tables, id, futureOwners, scan, s.body);
      return;
    case "block":
    case "comptime":
      scanStmts(tables, id, futureOwners, scan, s.body);
      return;
    default:
      return;
  }
}

function scanProp(
  tables: Ref<Tables>,
  id: InstanceId,
  futureOwners: Ref<TypeMap<Type, InstanceId>>,
  scan: Mut<DirectScan>,
  p: Ref<ObjectProp>,
): void {
  if (p.kind === "property") {
    if (typeof p.key !== "string")
      scanExpr(tables, id, futureOwners, scan, p.key);
    scanExpr(tables, id, futureOwners, scan, p.value);
  } else if (p.kind === "spread") {
    scanExpr(tables, id, futureOwners, scan, p.value);
  }
}

function scanExpr(
  tables: Ref<Tables>,
  id: InstanceId,
  futureOwners: Ref<TypeMap<Type, InstanceId>>,
  scan: Mut<DirectScan>,
  e: Ref<Expr>,
): void {
  const inst = tables.arenas.instanceOf(id);

  // Check compiler-recorded FFI and file I/O expression sites.
  if (
    tables.jsCalls.has(e) ||
    tables.jsNews.has(e) ||
    tables.jsStatics.has(e) ||
    tables.jsEvaluations.has(e)
  ) {
    scan.own = effectJoin(scan.own, CAP_FFI);
  }
  if (tables.fileCalls.has(e) || tables.syncFileCalls.has(e)) {
    scan.own = effectJoin(scan.own, CAP_FS);
  }
  if (tables.syncFileCalls.has(e)) {
    scan.own = effectJoin(scan.own, EFF_BLOCKING);
  }

  switch (e.kind) {
    case "int":
    case "float":
    case "bool":
    case "null":
    case "this":
    case "string":
      return;
    case "bigint":
      recordAlloc(scan, "bigint literal", e.start, e.end);
      return;
    case "ident": {
      if (inst.locals.get(e) === undefined) {
        addCapabilities(scan, preludeNeeds(e.name));
      }
      return;
    }
    case "template":
      if (e.exprs.length > 0)
        recordAlloc(scan, "string interpolation", e.start, e.end);
      for (const x of e.exprs) scanExpr(tables, id, futureOwners, scan, x);
      return;
    case "tagged":
      recordAlloc(scan, "tagged template", e.start, e.end);
      scanExpr(tables, id, futureOwners, scan, e.tag);
      scanExpr(tables, id, futureOwners, scan, e.template);
      return;
    case "spread":
      scanExpr(tables, id, futureOwners, scan, e.value);
      return;
    case "array": {
      const t = inst.types.get(e);
      let isStackValue = false;
      if (t !== undefined && typeof t !== "string") {
        const r = tables.typing.recRef(t!);
        if (r.kind === "fixed" || (r.kind === "object" && r.tuple === true))
          isStackValue = true;
      }
      if (!isStackValue) recordAlloc(scan, "array literal", e.start, e.end);
      for (const x of e.elements)
        if (x !== undefined) scanExpr(tables, id, futureOwners, scan, x);
      return;
    }
    case "object": {
      // Plain object literals are stack-allocated value types in Fish; scan their property
      // expressions so any heap allocation inside a property value is still recorded.
      for (const p of e.props) scanProp(tables, id, futureOwners, scan, p);
      return;
    }
    case "member": {
      scanExpr(tables, id, futureOwners, scan, e.object);
      if (
        e.object.kind === "ident" &&
        inst.locals.get(e.object) === undefined
      ) {
        addCapabilities(scan, moduleNeeds(e.object.name, e.name));
      }
      return;
    }
    case "index":
      scanExpr(tables, id, futureOwners, scan, e.object);
      scanExpr(tables, id, futureOwners, scan, e.index);
      return;
    case "unary": {
      if (e.op === "await") {
        scan.own = effectJoin(scan.own, EFF_ASYNC);
        const opType = inst.types.get(e.operand);
        if (opType !== undefined) {
          const owner = futureOwners.get(bareType(tables, opType!));
          if (owner !== undefined) {
            scan.awaitedFutures.push({
              target: owner,
              start: e.start,
              end: e.end,
              raises: inst.raises.has(e),
            });
          }
        }
      }
      scanExpr(tables, id, futureOwners, scan, e.operand);
      if (inst.types.get(e) === "bigint")
        recordAlloc(scan, "bigint operation", e.start, e.end);
      return;
    }
    case "update":
      scanExpr(tables, id, futureOwners, scan, e.operand);
      if (inst.types.get(e) === "bigint")
        recordAlloc(scan, "bigint operation", e.start, e.end);
      return;
    case "binary": {
      scanExpr(tables, id, futureOwners, scan, e.left);
      scanExpr(tables, id, futureOwners, scan, e.right);
      const resType = inst.types.get(e);
      if (e.op === "+" && resType === "string")
        recordAlloc(scan, "string concatenation", e.start, e.end);
      if (resType === "bigint")
        recordAlloc(scan, "bigint operation", e.start, e.end);
      return;
    }
    case "conditional":
      scanExpr(tables, id, futureOwners, scan, e.cond);
      scanExpr(tables, id, futureOwners, scan, e.then);
      scanExpr(tables, id, futureOwners, scan, e.else);
      return;
    case "assign": {
      scanExpr(tables, id, futureOwners, scan, e.target);
      scanExpr(tables, id, futureOwners, scan, e.value);
      const resType = inst.types.get(e);
      if (e.op === "+=" && resType === "string")
        recordAlloc(scan, "string concatenation", e.start, e.end);
      if (resType === "bigint")
        recordAlloc(scan, "bigint operation", e.start, e.end);
      return;
    }
    case "destructure":
      scanExpr(tables, id, futureOwners, scan, e.value);
      return;
    case "match":
      scanExpr(tables, id, futureOwners, scan, e.subject);
      for (const arm of e.arms) {
        if (arm.guard !== undefined)
          scanExpr(tables, id, futureOwners, scan, arm.guard);
        if (arm.body.kind === "block")
          scanStmt(tables, id, futureOwners, scan, arm.body);
        else scanExpr(tables, id, futureOwners, scan, arm.body);
      }
      return;
    case "throw":
      scanExpr(tables, id, futureOwners, scan, e.value);
      return;
    case "yield":
      if (e.value !== undefined)
        scanExpr(tables, id, futureOwners, scan, e.value);
      return;
    case "arrow":
    case "function":
      recordAlloc(scan, "closure allocation", e.start, e.end);
      return;
    case "unsafe":
      scan.own = effectJoin(scan.own, CAP_UNSAFE);
      scanExpr(tables, id, futureOwners, scan, e.expr);
      return;
    case "instantiation":
    case "nonNull":
    case "as":
    case "satisfies":
    case "assertion":
    case "matches":
    case "matchesPattern":
      scanExpr(tables, id, futureOwners, scan, e.expr);
      return;
    case "pipe":
      scanExpr(tables, id, futureOwners, scan, e.value);
      scanExpr(tables, id, futureOwners, scan, e.body);
      return;
    case "sequence":
      for (const x of e.exprs) scanExpr(tables, id, futureOwners, scan, x);
      return;
    case "new": {
      if (e.args !== undefined) {
        for (const a of e.args) scanExpr(tables, id, futureOwners, scan, a);
      }
      const t = inst.types.get(e);
      if (t !== undefined && typeof t !== "string") {
        const r = tables.typing.recRef(t!);
        // Stack-allocated value types (`Atomic`, `Cell`, and plain value classes whose
        // constructor does not allocate) do not directly heap-allocate. Heap-backed
        // collections, synchronization primitives, and built-in heap classes do.
        const isHeapNew =
          r.kind === "array" ||
          r.kind === "map" ||
          r.kind === "shared" ||
          r.kind === "block" ||
          (r.kind === "interior" &&
            (r.which === "Lock" || r.which === "RwLock")) ||
          (r.kind === "class" &&
            (HEAP_BUILTIN_CLASSES.has(r.name) || r.rust !== undefined));
        if (isHeapNew) {
          recordAlloc(scan, `new ${tables.typing.show(t!)}`, e.start, e.end);
        }
      }
      return;
    }
    case "call": {
      if (e.callee.kind === "member")
        scanExpr(tables, id, futureOwners, scan, e.callee.object);
      else scanExpr(tables, id, futureOwners, scan, e.callee);
      for (const a of e.args) scanExpr(tables, id, futureOwners, scan, a);

      // Detect allocating collection/string methods.
      if (e.callee.kind === "member") {
        const recType = inst.types.get(e.callee.object);
        const methodName = e.callee.name;
        if (recType !== undefined) {
          const bareRec = bareType(tables, recType!);
          if (typeof bareRec === "string") {
            if (bareRec === "string" && ALLOCATING_METHODS.has(methodName)) {
              recordAlloc(scan, `string.${methodName}()`, e.start, e.end);
            }
          } else {
            const r = tables.typing.recRef(bareRec);
            if (r.kind === "array" && ALLOCATING_METHODS.has(methodName)) {
              recordAlloc(scan, `Array.${methodName}()`, e.start, e.end);
            } else if (
              r.kind === "map" &&
              (methodName === "set" ||
                methodName === "clone" ||
                methodName === "keys" ||
                methodName === "values" ||
                methodName === "entries")
            ) {
              recordAlloc(scan, `Map.${methodName}()`, e.start, e.end);
            } else if (
              r.kind === "class" &&
              r.name === "Set" &&
              (methodName === "add" ||
                methodName === "clone" ||
                methodName === "keys" ||
                methodName === "values" ||
                methodName === "entries")
            ) {
              recordAlloc(scan, `Set.${methodName}()`, e.start, e.end);
            }
          }
          if (
            isInteger(bareRec) &&
            integerMethod(methodName) !== undefined &&
            inst.calls.get(e) === undefined
          ) {
            return;
          }
        }
        // Static allocating helpers like JSON.stringify / JSON.parse / Array.from.
        if (
          e.callee.object.kind === "ident" &&
          inst.locals.get(e.callee.object) === undefined
        ) {
          const objName = e.callee.object.name;
          if (
            (objName === "JSON" &&
              (methodName === "stringify" || methodName === "parse")) ||
            (objName === "Array" && methodName === "from")
          ) {
            recordAlloc(scan, `${objName}.${methodName}()`, e.start, e.end);
          }
        }
      }

      // Free built-ins that allocate or spawn.
      if (e.callee.kind === "ident" && inst.locals.get(e.callee) === undefined) {
        const name = e.callee.name;
        if (ALLOCATING_BUILTINS.has(name))
          recordAlloc(scan, `${name}()`, e.start, e.end);
      }

      // Indirect call through a closure, boxed Dyn (callable or interface method), or function value.
      if (inst.calls.get(e) === undefined) {
        let isIndirect = false;
        if (e.callee.kind === "member") {
          const objType = inst.types.get(e.callee.object);
          if (objType !== undefined) {
            const bareObj = bareType(tables, objType!);
            if (typeof bareObj !== "string" && tables.typing.recRef(bareObj).kind === "dyn") {
              isIndirect = true;
            }
          }
        }
        if (!isIndirect) {
          const calleeType = inst.types.get(e.callee);
          if (calleeType !== undefined) {
            const bareCallee = bareType(tables, calleeType!);
            if (typeof bareCallee !== "string") {
              const r = tables.typing.recRef(bareCallee);
              if (
                r.kind === "closure" ||
                r.kind === "function" ||
                r.kind === "dyn"
              ) {
                isIndirect = true;
              }
            }
          }
        }
        if (isIndirect) recordIndirect(scan, e.start, e.end);
      }
      return;
    }
    default:
      return;
  }
}

// Infers the unified `EffectTable` across all compiled instances using a monotonic fixed point.
export function inferEffects(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): EffectTable {
  // Map each async function's future type to its owning InstanceId for O(1) await resolution.
  let futureOwners = new TypeMap<Type, InstanceId>();
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    if (inst.future !== undefined) {
      futureOwners.set(bareType(tables, inst.future!), id);
    }
  }

  let scans = new Map<InstanceId, DirectScan>();
  let pollBits = new Map<InstanceId, EffectBits>();
  let callBits = new Map<InstanceId, EffectBits>();
  let pollIndirects = new Map<InstanceId, boolean>();
  let callIndirects = new Map<InstanceId, boolean>();

  // Compute direct (own) effects for every compiled instance.
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    let scan: DirectScan = {
      own: EFF_NONE,
      firstAlloc: undefined,
      firstIndirectCall: undefined,
      awaitedFutures: [],
    };

    if (body.async === true) scan.own = effectJoin(scan.own, EFF_ASYNC);
    if (inst.throws !== undefined || body.throws !== undefined)
      scan.own = effectJoin(scan.own, EFF_THROWS);
    if (body.blocking === true) scan.own = effectJoin(scan.own, EFF_BLOCKING);
    if (
      body.foreign === true ||
      body.js !== undefined ||
      body.rust !== undefined
    ) {
      scan.own = effectJoin(scan.own, CAP_FFI);
    }

    // Capabilities from std module / prelude tables.
    const stdCaps = stdBodyCapabilities(tables, body);
    if (stdCaps !== EFF_NONE) scan.own = effectJoin(scan.own, stdCaps);

    // Boxing into a Dyn allocates on the heap.
    if (
      (inst.dyns !== undefined && inst.dyns.size > 0) ||
      (inst.boxedMembers !== undefined && inst.boxedMembers.size > 0)
    ) {
      recordAlloc(scan, "Dyn boxing", body.start, body.end);
    }

    if (body.foreign !== true) {
      scanStmts(
        tables,
        id,
        futureOwners,
        scan,
        statementsOf(tables.arenas, inst),
      );
      if (body.closure !== undefined && body.closure.value !== undefined) {
        scanExpr(tables, id, futureOwners, scan, body.closure.value!);
      }
    }

    const own = scan.own;
    const isDeferred = body.async === true || body.generator === true;
    const initCall = isDeferred
      ? EFF_NONE
      : tables.blockingTasks.has(body.start)
        ? (own & (~EFF_BLOCKING as u32))
        : own;
    const directIndirect = scan.firstIndirectCall !== undefined;

    scans.set(id, scan);
    pollBits.set(id, own);
    callBits.set(id, initCall);
    pollIndirects.set(id, directIndirect);
    callIndirects.set(id, isDeferred ? false : directIndirect);
  }

  // Propagate effects and indirect-call reachability across the call graph until fixed point.
  let changed = true;
  while (changed) {
    changed = false;
    for (const id of compiled) {
      const inst = tables.arenas.instanceOf(id);
      const body = bodyOf(tables.arenas, inst);
      if (body.foreign === true) continue;

      const prevPoll = pollBits.get(id) ?? EFF_NONE;
      const prevCall = callBits.get(id) ?? EFF_NONE;
      const prevPollInd = pollIndirects.get(id) ?? false;
      const prevCallInd = callIndirects.get(id) ?? false;
      let nextPoll = prevPoll;
      let nextPollInd = prevPollInd;
      const canThrowOut = inst.throws !== undefined || body.throws !== undefined;
      const stdSyncNoBlock =
        inStdOffset(tables, body.start) &&
        !body.name.includes(" ") &&
        body.blocking !== true;

      // Direct calls and getter calls.
      for (const at of inst.calls.ids()) {
        const callee = inst.calls.getById(at);
        if (callee === undefined) continue;
        const calleeInst = tables.arenas.instanceOf(callee);
        const calleeBody = bodyOf(tables.arenas, calleeInst);
        const span = inst.calls.spanById(at);
        if (
          calleeBody.closure?.parent === id &&
          isClosureConstruction(calleeBody, span)
        ) {
          continue;
        }
        let propagated = callBits.get(callee) ?? EFF_NONE;
        if (!canThrowOut || inst.raises.getById(at) === undefined) {
          propagated = (propagated & (~EFF_THROWS as u32)) as u32;
        }
        if (stdSyncNoBlock) {
          propagated = (propagated & (~EFF_BLOCKING as u32)) as u32;
        }
        nextPoll = effectJoin(nextPoll, propagated);
        if (callIndirects.get(callee) === true) nextPollInd = true;
      }

      // Accessor setter calls.
      for (const [e, callee] of inst.setters) {
        let propagated = callBits.get(callee) ?? EFF_NONE;
        if (!canThrowOut || !inst.raises.has(e)) {
          propagated = (propagated & (~EFF_THROWS as u32)) as u32;
        }
        if (stdSyncNoBlock) {
          propagated = (propagated & (~EFF_BLOCKING as u32)) as u32;
        }
        nextPoll = effectJoin(nextPoll, propagated);
        if (callIndirects.get(callee) === true) nextPollInd = true;
      }

      // Awaited futures pull in the awaited async body's `poll` effects.
      const scan = scans.get(id);
      if (scan !== undefined) {
        for (const aw of scan.awaitedFutures) {
          let propagated = pollBits.get(aw.target) ?? EFF_NONE;
          if (!canThrowOut || !aw.raises) {
            propagated = (propagated & (~EFF_THROWS as u32)) as u32;
          }
          nextPoll = effectJoin(nextPoll, propagated);
          if (pollIndirects.get(aw.target) === true) nextPollInd = true;
        }
      }

      // Inline synchronous closures written directly inside this body.
      if (inst.inner !== undefined) {
        for (const c of inst.inner) {
          const ci = tables.arenas.instanceOf(c);
          const cb = bodyOf(tables.arenas, ci);
          if (
            ci.retired === true ||
            cb.closure === undefined ||
            cb.closure.parent !== id ||
            cb.async === true ||
            cb.generator === true ||
            tables.blockingTasks.has(cb.start)
          ) {
            continue;
          }
          let propagated = pollBits.get(c) ?? EFF_NONE;
          if (inst.throws === undefined && body.throws === undefined) {
            propagated = (propagated & (~EFF_THROWS as u32)) as u32;
          }
          if (stdSyncNoBlock || cb.blocking === true) {
            if (stdSyncNoBlock)
              propagated = (propagated & (~EFF_BLOCKING as u32)) as u32;
          }
          nextPoll = effectJoin(nextPoll, propagated);
          if (pollIndirects.get(c) === true) nextPollInd = true;
        }
      }

      const isDeferred = body.async === true || body.generator === true;
      const nextCall = isDeferred
        ? EFF_NONE
        : tables.blockingTasks.has(body.start)
          ? ((nextPoll & (~EFF_BLOCKING as u32)) as u32)
          : nextPoll;
      const nextCallInd = isDeferred ? false : nextPollInd;

      if (
        nextPoll !== prevPoll ||
        nextCall !== prevCall ||
        nextPollInd !== prevPollInd ||
        nextCallInd !== prevCallInd
      ) {
        pollBits.set(id, nextPoll);
        callBits.set(id, nextCall);
        pollIndirects.set(id, nextPollInd);
        callIndirects.set(id, nextCallInd);
        changed = true;
      }
    }
  }

  // Assemble the `EffectTable`.
  let byInstance = new Map<InstanceId, InstanceEffects>();
  let order: InstanceId[] = [];
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    const scan = scans.get(id)!;
    const poll = pollBits.get(id) ?? EFF_NONE;
    const call = callBits.get(id) ?? EFF_NONE;
    const throwsType =
      inst.throws !== undefined ? tables.typing.show(inst.throws!) : undefined;
    const entry: InstanceEffects = {
      id,
      name: bodyWritten(body),
      own: scan.own,
      call,
      poll,
      summary: effectSetOf(poll, throwsType),
      firstAlloc: scan.firstAlloc,
      firstIndirectCall: scan.firstIndirectCall,
      callIndirect: callIndirects.get(id) ?? false,
      pollIndirect: pollIndirects.get(id) ?? false,
      awaitedFutures: scan.awaitedFutures.map((aw) => ({
        target: aw.target,
        start: aw.start,
        end: aw.end,
        raises: aw.raises,
      })),
    };
    byInstance.set(id, entry);
    order.push(id);
  }
  return { byInstance, order };
}

// Reconstructs a shortest call chain from `start` to an instance with a direct heap allocation,
// following calls, setters, awaited futures, and inline closures.
function traceAllocChain(
  tables: Ref<Tables>,
  table: Ref<EffectTable>,
  start: InstanceId,
): { chain: string[]; reason: string } | undefined {
  let queue: { id: InstanceId; chain: string[] }[] = [];
  let visited = new Set<InstanceId>();
  const startEntry = table.byInstance.get(start);
  if (startEntry === undefined) return undefined;
  queue.push({ id: start, chain: [startEntry.name] });
  visited.add(start);

  while (queue.length > 0) {
    const cur = queue.shift()!;
    const entry = table.byInstance.get(cur.id);
    if (entry === undefined) continue;
    if (entry.firstAlloc !== undefined) {
      return { chain: cur.chain, reason: entry.firstAlloc!.reason };
    }
    const inst = tables.arenas.instanceOf(cur.id);
    for (const at of inst.calls.ids()) {
      const callee = inst.calls.getById(at);
      if (callee === undefined || visited.has(callee)) continue;
      const ce = table.byInstance.get(callee);
      if (ce === undefined || !effectHas(ce.call, EFF_ALLOC)) continue;
      visited.add(callee);
      queue.push({ id: callee, chain: [...cur.chain, ce.name] });
    }
    for (const callee of inst.setters.values()) {
      if (visited.has(callee)) continue;
      const ce = table.byInstance.get(callee);
      if (ce === undefined || !effectHas(ce.call, EFF_ALLOC)) continue;
      visited.add(callee);
      queue.push({ id: callee, chain: [...cur.chain, ce.name] });
    }
    for (const aw of entry.awaitedFutures) {
      if (visited.has(aw.target)) continue;
      const ce = table.byInstance.get(aw.target);
      if (ce === undefined || !effectHas(ce.poll, EFF_ALLOC)) continue;
      visited.add(aw.target);
      queue.push({ id: aw.target, chain: [...cur.chain, ce.name] });
    }
    if (inst.inner !== undefined) {
      for (const c of inst.inner) {
        if (visited.has(c)) continue;
        const ci = tables.arenas.instanceOf(c);
        const cb = bodyOf(tables.arenas, ci);
        if (
          ci.retired === true ||
          cb.closure === undefined ||
          cb.closure.parent !== cur.id ||
          cb.async === true ||
          cb.generator === true ||
          tables.blockingTasks.has(cb.start)
        ) {
          continue;
        }
        const ce = table.byInstance.get(c);
        if (ce === undefined || !effectHas(ce.poll, EFF_ALLOC)) continue;
        visited.add(c);
        queue.push({ id: c, chain: [...cur.chain, ce.name] });
      }
    }
  }
  return undefined;
}

// Reconstructs a shortest call chain from `start` to an instance with a direct indirect call,
// following calls, setters, awaited futures, and inline closures.
function traceIndirectChain(
  tables: Ref<Tables>,
  table: Ref<EffectTable>,
  start: InstanceId,
): string[] | undefined {
  let queue: { id: InstanceId; chain: string[] }[] = [];
  let visited = new Set<InstanceId>();
  const startEntry = table.byInstance.get(start);
  if (startEntry === undefined) return undefined;
  queue.push({ id: start, chain: [startEntry.name] });
  visited.add(start);

  while (queue.length > 0) {
    const cur = queue.shift()!;
    const entry = table.byInstance.get(cur.id);
    if (entry === undefined) continue;
    if (entry.firstIndirectCall !== undefined) {
      return cur.chain;
    }
    const inst = tables.arenas.instanceOf(cur.id);
    for (const at of inst.calls.ids()) {
      const callee = inst.calls.getById(at);
      if (callee === undefined || visited.has(callee)) continue;
      const ce = table.byInstance.get(callee);
      if (ce === undefined || !ce.callIndirect) continue;
      visited.add(callee);
      queue.push({ id: callee, chain: [...cur.chain, ce.name] });
    }
    for (const callee of inst.setters.values()) {
      if (visited.has(callee)) continue;
      const ce = table.byInstance.get(callee);
      if (ce === undefined || !ce.callIndirect) continue;
      visited.add(callee);
      queue.push({ id: callee, chain: [...cur.chain, ce.name] });
    }
    for (const aw of entry.awaitedFutures) {
      if (visited.has(aw.target)) continue;
      const ce = table.byInstance.get(aw.target);
      if (ce === undefined || !ce.pollIndirect) continue;
      visited.add(aw.target);
      queue.push({ id: aw.target, chain: [...cur.chain, ce.name] });
    }
    if (inst.inner !== undefined) {
      for (const c of inst.inner) {
        if (visited.has(c)) continue;
        const ci = tables.arenas.instanceOf(c);
        const cb = bodyOf(tables.arenas, ci);
        if (
          ci.retired === true ||
          cb.closure === undefined ||
          cb.closure.parent !== cur.id ||
          cb.async === true ||
          cb.generator === true ||
          tables.blockingTasks.has(cb.start)
        ) {
          continue;
        }
        const ce = table.byInstance.get(c);
        if (ce === undefined || !ce.pollIndirect) continue;
        visited.add(c);
        queue.push({ id: c, chain: [...cur.chain, ce.name] });
      }
    }
  }
  return undefined;
}

// Finds the earliest outgoing edge (call, setter, awaited future, or inline closure) in `id`
// that matches `checkCall` (for synchronous edges) or `checkPoll` (for awaited/inline edges).
function earliestViolatingEdge(
  tables: Ref<Tables>,
  table: Ref<EffectTable>,
  id: InstanceId,
  entry: Ref<InstanceEffects>,
  checkCall: (e: Ref<InstanceEffects>) => boolean,
  checkPoll: (e: Ref<InstanceEffects>) => boolean,
): { callee: InstanceId; span: Span } | undefined {
  const inst = tables.arenas.instanceOf(id);
  const body = bodyOf(tables.arenas, inst);
  let bestCallee: InstanceId | undefined = undefined;
  let bestSpan: Span = { start: body.start, end: body.end };

  for (const at of inst.calls.ids()) {
    const callee = inst.calls.getById(at);
    if (callee === undefined) continue;
    const ce = table.byInstance.get(callee);
    if (ce === undefined || !checkCall(ce)) continue;
    const span = inst.calls.spanById(at);
    const s: Span =
      span !== undefined ? { start: span.start, end: span.end } : { start: body.start, end: body.end };
    if (bestCallee === undefined || s.start < bestSpan.start) {
      bestCallee = callee;
      bestSpan = s;
    }
  }
  for (const [e, callee] of inst.setters) {
    const ce = table.byInstance.get(callee);
    if (ce === undefined || !checkCall(ce)) continue;
    const written: Ref<Expr> = e;
    if (bestCallee === undefined || written.start < bestSpan.start) {
      bestCallee = callee;
      bestSpan = { start: written.start, end: written.end };
    }
  }
  for (const aw of entry.awaitedFutures) {
    const ce = table.byInstance.get(aw.target);
    if (ce === undefined || !checkPoll(ce)) continue;
    if (bestCallee === undefined || aw.start < bestSpan.start) {
      bestCallee = aw.target;
      bestSpan = { start: aw.start, end: aw.end };
    }
  }
  if (inst.inner !== undefined) {
    for (const c of inst.inner) {
      const ci = tables.arenas.instanceOf(c);
      const cb = bodyOf(tables.arenas, ci);
      if (
        ci.retired === true ||
        cb.closure === undefined ||
        cb.closure.parent !== id ||
        cb.async === true ||
        cb.generator === true ||
        tables.blockingTasks.has(cb.start)
      ) {
        continue;
      }
      const ce = table.byInstance.get(c);
      if (ce === undefined || !checkPoll(ce)) continue;
      if (bestCallee === undefined || cb.start < bestSpan.start) {
        bestCallee = c;
        bestSpan = { start: cb.start, end: cb.end };
      }
    }
  }
  if (bestCallee === undefined) return undefined;
  return { callee: bestCallee!, span: bestSpan };
}

// Checks every compiled `@noalloc` instance against the inferred effect table, throwing `E0613`
// at the earliest violation in source order.
/** @throws {CompileError} */
export function checkNoAlloc(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  table: Ref<EffectTable>,
): void {
  let first: CompileError | undefined = undefined;
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.noAlloc !== true || body.foreign === true) continue;
    const entry = table.byInstance.get(id);
    if (entry === undefined) continue;

    let err: CompileError | undefined = undefined;
    if (entry.firstAlloc !== undefined) {
      const site = entry.firstAlloc!;
      err = catalogued(
        "E0613",
        "effects.noallocDirect",
        [entry.name, site.reason],
        site.start,
        site.end,
      );
    } else if (entry.firstIndirectCall !== undefined) {
      const span = entry.firstIndirectCall!;
      err = catalogued(
        "E0613",
        "effects.noallocIndirect",
        [entry.name],
        span.start,
        span.end,
      );
    } else if (effectHas(entry.poll, EFF_ALLOC)) {
      const edge = earliestViolatingEdge(
        tables,
        table,
        id,
        entry,
        (ce) => effectHas(ce.call, EFF_ALLOC),
        (ce) => effectHas(ce.poll, EFF_ALLOC),
      );
      if (edge !== undefined) {
        const traced = traceAllocChain(tables, table, edge.callee);
        const calleeName =
          table.byInstance.get(edge.callee)?.name ??
          bodyWritten(
            bodyOf(tables.arenas, tables.arenas.instanceOf(edge.callee)),
          );
        const chain =
          traced !== undefined
            ? `${entry.name} -> ${traced.chain.join(" -> ")}`
            : `${entry.name} -> ${calleeName}`;
        const reason =
          traced !== undefined ? traced.reason : "heap allocation";
        err = catalogued(
          "E0613",
          "effects.noallocTransitive",
          [entry.name, calleeName, reason, chain],
          edge.span.start,
          edge.span.end,
        );
      } else {
        err = catalogued(
          "E0613",
          "effects.noallocDirect",
          [entry.name, "heap allocation"],
          body.start,
          body.end,
        );
      }
    } else if (entry.pollIndirect) {
      const edge = earliestViolatingEdge(
        tables,
        table,
        id,
        entry,
        (ce) => ce.callIndirect,
        (ce) => ce.pollIndirect,
      );
      if (edge !== undefined) {
        const traced = traceIndirectChain(tables, table, edge.callee);
        const calleeName =
          table.byInstance.get(edge.callee)?.name ??
          bodyWritten(
            bodyOf(tables.arenas, tables.arenas.instanceOf(edge.callee)),
          );
        const chain =
          traced !== undefined
            ? `${entry.name} -> ${traced.join(" -> ")}`
            : `${entry.name} -> ${calleeName}`;
        err = catalogued(
          "E0613",
          "effects.noallocIndirectTransitive",
          [entry.name, calleeName, chain],
          edge.span.start,
          edge.span.end,
        );
      } else {
        err = catalogued(
          "E0613",
          "effects.noallocIndirect",
          [entry.name],
          body.start,
          body.end,
        );
      }
    }

    if (err !== undefined && (first === undefined || err.start < first!.start))
      first = err;
  }
  if (first !== undefined) throw first!;
}

// One user-visible function entry in a `--effects` report.
export type EffectReportEntry = {
  name: string;
  noAlloc: boolean;
  async: boolean;
  throws: boolean;
  throwsType?: string;
  blocking: boolean;
  allocates: boolean;
  capabilities: Capability[];
  effects: string[];
};

// Collects user-defined compiled functions and methods for `fishc check --effects` reporting,
// excluding std internals, compiler-generated wrappers, and retired instances. Effects across
// multiple monomorphized instances of the same function are joined via `effectJoin`.
export function collectEffectReport(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  table: Ref<EffectTable>,
): EffectReportEntry[] {
  let out: EffectReportEntry[] = [];
  let bitsByIndex: EffectBits[] = [];
  let indexByKey = new Map<string, usize>();
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    if (inst.retired === true) continue;
    const body = bodyOf(tables.arenas, inst);
    if (
      body.foreign === true ||
      body.closure !== undefined ||
      inStdOffset(tables, body.start) ||
      tables.generated.has(body)
    ) {
      continue;
    }
    const entry = table.byInstance.get(id);
    if (entry === undefined) continue;
    const key = `${entry.name}@${body.start}`;
    const existing = indexByKey.get(key);
    if (existing !== undefined) {
      const idx = existing!;
      const joined = effectJoin(bitsByIndex[idx]!, entry.summary.bits);
      bitsByIndex[idx] = joined;
      const cur: Ref<EffectReportEntry> = out[idx]!;
      const curName = cur.name;
      const curNoAlloc = cur.noAlloc;
      const throwsType = cur.throwsType ?? entry.summary.throwsType;
      const set = effectSetOf(joined, throwsType);
      out[idx] = {
        name: curName,
        noAlloc: curNoAlloc || body.noAlloc === true,
        async: set.async,
        throws: set.throws,
        throwsType: set.throwsType,
        blocking: set.blocking,
        allocates: set.allocates,
        capabilities: set.capabilities,
        effects: effectNames(joined),
      };
      continue;
    }
    indexByKey.set(key, out.length);
    bitsByIndex.push(entry.summary.bits);
    out.push({
      name: entry.name,
      noAlloc: body.noAlloc === true,
      async: entry.summary.async,
      throws: entry.summary.throws,
      throwsType: entry.summary.throwsType,
      blocking: entry.summary.blocking,
      allocates: entry.summary.allocates,
      capabilities: [...entry.summary.capabilities],
      effects: effectNames(entry.summary.bits),
    });
  }
  return out;
}

// Formats a `fishc check --effects` report in human-readable or JSON form.
export function formatEffectsReport(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  table: Ref<EffectTable>,
  asJson: boolean,
): string {
  const entries = collectEffectReport(tables, compiled, table);
  if (asJson) {
    let rows: string[] = [];
    for (const e of entries) {
      const caps = e.capabilities.map((c) => JSON.stringify(c)).join(", ");
      const effs = e.effects.map((x) => JSON.stringify(x)).join(", ");
      const throwsPart =
        e.throwsType !== undefined
          ? `, "throwsType": ${JSON.stringify(e.throwsType!)}`
          : "";
      rows.push(
        `  {"name": ${JSON.stringify(e.name)}, "noAlloc": ${e.noAlloc ? "true" : "false"}, "async": ${e.async ? "true" : "false"}, "throws": ${e.throws ? "true" : "false"}${throwsPart}, "blocking": ${e.blocking ? "true" : "false"}, "allocates": ${e.allocates ? "true" : "false"}, "capabilities": [${caps}], "effects": [${effs}]}`,
      );
    }
    return `{\n  "functions": [\n${rows.join(",\n")}\n  ]\n}`;
  }
  if (entries.length === 0) return "No user functions checked.";
  let width: usize = 0;
  for (const e of entries) if (e.name.length > width) width = e.name.length;
  let lines: string[] = [];
  for (const e of entries) {
    const tag = e.noAlloc ? " [@noalloc]" : "";
    const summary = formatEffectSet({
      bits:
        ((e.async ? EFF_ASYNC : EFF_NONE) |
          (e.throws ? EFF_THROWS : EFF_NONE) |
          (e.blocking ? EFF_BLOCKING : EFF_NONE) |
          (e.allocates ? EFF_ALLOC : EFF_NONE) |
          e.capabilities.reduce(
            (acc: EffectBits, c: Capability) => effectJoin(acc, capabilityBit(c)),
            EFF_NONE,
          )) as u32,
      async: e.async,
      throws: e.throws,
      throwsType: e.throwsType,
      blocking: e.blocking,
      allocates: e.allocates,
      capabilities: e.capabilities.clone(),
    });
    lines.push(`${e.name.padEnd(width)}  ${summary}${tag}`);
  }
  return lines.join("\n");
}
