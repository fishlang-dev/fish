import assert from "std:assert";
import {
  bodyOf,
  statementsOf,
  type Arenas,
  type DynTable,
  type InstanceId,
  type LocalId,
  type Instance,
  type Body,
  type Narrowing,
} from "./arenas.fsh";
import { catalogued, CompileError, NOTE, noted, type Note } from "./diag.fsh";
import { message as messageOf } from "./messages.fsh";
import { nextId } from "./ids.fsh";
import { clonePattern, cloneStmts } from "./rebuild.fsh";
import { target } from "std:build";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { replace } from "std:mem";
import { fileAt, stdModuleAt } from "./program.fsh";
import { traceAt, traceEnter, traceExit, traceOn } from "./comptrace.fsh";
import { readable } from "./reads.fsh";
import { sizeOf } from "./sizes.fsh";
import { BROTLI_DICT, STD_BASE } from "./std.fsh";
import { built, quoted, type Builder } from "./quote.fsh";
import type { Expr, Param, Pattern, Span, Stmt } from "./parser.fsh";
import {
  WASM_NESTING,
  WORKER_NESTING,
  floatEquality,
  readsFor,
  timingEnd,
  timingStart,
  type Categories,
  type FloatEquality,
  type Quote,
  type Started,
  type Tables,
  type Free,
  type Record,
  type Items,
  type Variant,
  type Table,
  type Member,
  type Place,
  type Pointer,
  type PointerAt,
  type Value,
  type Step,
} from "./compilation.fsh";
import {
  integerInfo,
  range,
  redundantBang,
  refinementHolds,
  refinementWants,
  type LiteralType,
  isFloat,
  isInteger,
  isNumeric,
  type ArrayType,
  type BrandType,
  type ClassType,
  type DynType,
  type Integer,
  type MapType,
  type ObjectType,
  type PointerType,
  type Type,
  type UnionType,
  type VariantType,
  type Typing,
  undigested,
} from "./typing.fsh";
import { bindings, templateBounds } from "./match.fsh";
import { integerMethod, isDyn } from "./context.fsh";
import { category, ofKind } from "./narrow.fsh";
import type { BytecodeChunk } from "./compilation.fsh";
import {
  argsFitBytecode,
  executeBytecode,
  getOrCompileBytecode,
  isPlainBytecodeTarget,
  type BcExecOutcome,
  type BcHost,
  type BcResult,
} from "./comptime_bc.fsh";
import {
  cloneComptimeDeps,
  comptimeCacheKey,
  encodeArgs,
  encodeValue,
  exprDigest,
  instanceDigest,
  lookupComptimeCache,
  mergeComptimeDeps,
  newComptimeDeps,
  recordComptimeHit,
  recordComptimeMiss,
  sha256Bytes,
  shouldUseComptimeCache,
  storeComptimeCache,
  type ComptimeDeps,
} from "./comptime_cache.fsh";

// Comptime: Fish code run while compiling, by interpreting the checked program. What it computes
// is baked into the binary. It is pure computation: anything that would reach outside the
// program, or wait, is refused at the comptime site.

// The most steps one evaluation may take and the deepest its calls may nest, unless the session
// gives its own, and the longest string it may make.
const STEPS = 10_000_000;
const DEPTH = 1000;
// How much stack a run may take. fishc's `main` is async, so its code runs on workers.
const NESTING: usize = target.os === "wasi" ? WASM_NESTING : WORKER_NESTING;
const LONGEST: usize = 1 << 28;
const INFINITY: f64 = 1.0 / 0.0;

// Where this thread's stack ends for now, near enough, as an address; it grows downwards.
export function stackEnd(): usize {
  const here: u8 = 0;
  return unsafe { ptrOf(here) as usize };
}

// The address a run starting now may not grow the stack past, when it may take `most` bytes of it.
export function stackFloor(most: usize): usize {
  const end = stackEnd();
  return end > most ? end - most : 0;
}

// What an optional link meeting an empty Option makes of the rest of its chain.
type Short = { kind: "short" };

function short(): Short {
  return { kind: "short" };
}

// std's crypto functions that take random bytes, which comptime refuses as it refuses Math.random.
const RANDOM = new Set([
  "getRandomValues",
  "randomBytes",
  "randomInt",
  "randomUUID",
  "randomUUIDv7",
  "encrypt",
  "generateKeyPair",
  "generateKeyPairSync",
]);

// A comptime call a panic or a thrown error unwound through: the function called, and where.
type Called = { name: string; start: usize; end: usize };

// How many calls a backtrace keeps at each end of a deeper chain.
const KEPT: usize = 5;

// The calls a failure unwound through, innermost first, as notes, leaving out the one made at
// `site`, which the error itself points at. A chain deeper than twice KEPT keeps its ends and
// says how many calls it left out between them.
function backtrace<S extends Span>(calls: Ref<Called[]>, site: Ref<S>): Note[] {
  let shown: Called[] = [];
  for (const c of calls)
    if (c.start !== site.start || c.end !== site.end)
      shown.push({ name: c.name, start: c.start, end: c.end });
  const deep = shown.length > 2 * KEPT;
  let out: Note[] = [];
  for (let i: usize = 0; i < shown.length; i++) {
    if (deep && i >= KEPT && i < shown.length - KEPT) continue;
    const c: Ref<Called> = shown[i]!;
    if (deep && i === shown.length - KEPT)
      out.push(
        noted(
          "comptime.calledAfter",
          [c.name, `${shown.length - 2 * KEPT}`],
          c.start,
          c.end,
        ),
      );
    else out.push(noted("comptime.called", [c.name], c.start, c.end));
  }
  return out;
}

// A panic, or a refusal, while compiling: where it happened, and what it says; `assertion`
// marks a false `assert`, which fails the build at the assert itself.
class Stop {
  message: string;
  at: Span;
  panic: boolean;
  assertion: boolean;
  // Set by `process.exit(code)` in program-interpret mode: unwinds straight out of `runProgram`.
  exited: boolean = false;
  exitCode: i64 = 0;
  // The catalog's key and arguments of a refusal's message, or "" for a panic's or an assertion's.
  key: string = "";
  args: string[] = [];
  constructor(message: string, at: Span, panic: boolean, assertion = false) {
    this.message = message;
    this.at = at;
    this.panic = panic;
    this.assertion = assertion;
  }
}

function exitedStop(code: i64, at: Span): Stop {
  let s = new Stop(`process exited with code ${code}`, at, false, false);
  s.exited = true;
  s.exitCode = code;
  return s;
}

// A `return`, unwinding to its function's call or to its match arm.
class Return {
  value: Value;
  constructor(value: Value) {
    this.value = value;
  }
}

// A `break` or `continue`, unwinding to the statement it leaves or repeats.
class Jump {
  target: usize;
  again: boolean;
  // The serial of the generator's call it ends, which no statement stops, or 0.
  closes: usize;
  // What the loop's body left that generator's loop by, a `break` aside. A closing jump that is
  // `again` comes from a later `yield`, which ends the generator with no more `finally` blocks run.
  left: Failure[] = [];
  constructor(target: usize, again: boolean, closes: usize = 0) {
    this.target = target;
    this.again = again;
    this.closes = closes;
  }
}

// An error thrown and not yet caught.
class Thrown {
  value: Value;
  at: Span;
  // Whether it has passed what raises it in the function it is leaving, which wraps it.
  raised = false;
  constructor(value: Value, at: Span) {
    this.value = value;
    this.at = at;
  }
}

// A node's span, as a panic or an error keeps it.
// A refusal whose message is the catalog's `key` with `args`.
function stopped(key: string, args: string[], at: Span): Stop {
  let s = new Stop(messageOf(key, args), at, false);
  s.key = key;
  s.args = args;
  return s;
}

function span<S extends Span>(at: Ref<S>): Span {
  return { start: at.start, end: at.end };
}

// The `for...of` loop a generator's call runs the body of at each value it yields: the frame it is
// in, and the local each value goes to.
type Loop = {
  frame: usize;
  id: usize;
  body: Stmt[];
  local: LocalId;
};

// The generator's call at `start` to `end` is read to its end where it is made: by a loop, or
// into an array.
type Reading = { start: usize; end: usize; by: Loop[] };

// A call's locals, the temporaries its places name, and the place of its `this`; a generator's
// call, the loop reading it, or what it has yielded so far, and the jump that ends it once that loop
// has left. `serial` tells this call from a later one given its index.
type Frame = {
  instance: InstanceId;
  locals: Map<LocalId, Value>;
  temps: Map<usize, Value>;
  self: Place | undefined;
  generator: boolean;
  by: Loop[];
  ended: Jump[];
  yields: Value[];
  serial: usize;
};

// What the checker lends to comptime so calls to functions not yet checked can pause for them.
export type CheckingHost = {
  done: Ref<Set<InstanceId>>;
  inProgress: Ref<Set<InstanceId>>;
  deferred: Ref<Set<InstanceId>>;
};

// What runs comptime code: the compilation's tables, and checking a function before comptime
// runs it, as a comptime argument may call one the checker hasn't reached yet. When `checking`
// is omitted, every function is already checked.
export class ComptimeHost<T extends Tables> {
  tables: Mut<T>;
  private checking: CheckingHost | undefined;
  needCheck: InstanceId | undefined = undefined;
  // When true, skips bytecode compilation and executes every function in the tree walker.
  forceTreeWalker = false;
  // Lazily populated symbol -> InstanceId index for on-disk comptime cache callee validation.
  symbolIndex = new Map<string, InstanceId>();
  symbolIndexCount: { n: usize } = { n: 0 };

  constructor(tables: Mut<T>, checking?: CheckingHost) {
    this.tables = tables;
    this.checking = checking;
  }

  /** @throws {CompileError} */
  ensureChecked(this: Mut<this>, id: InstanceId): boolean {
    if (this.checking === undefined) return true;
    if (this.checking!.inProgress.has(id)) return false;
    if (!this.checking!.done.has(id) || this.checking!.deferred.has(id)) {
      this.needCheck = id;
      throw new CompileError("E1101", "need check", 0, 0);
    }
    return true;
  }
}

// The value of `comptime expr`, written in `instance`.
/** @throws {CompileError} */
export function comptimeValue(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  site: Ref<Extract<Expr, { kind: "comptime" }>>,
): Value {
  const expectedType = host.tables.arenas.instanceOf(instance).types.get(site.expr);
  kept(host.tables, expectedType, site);
  const frame = seeded(host.tables, instance);
  let cacheKey: string | undefined = undefined;
  if (shouldUseComptimeCache(host.tables, site.expr.start, host.forceTreeWalker)) {
    const digest = exprDigest(
      host.tables,
      instance,
      site.expr.start,
      site.expr.end,
      frame.locals,
    );
    if (digest !== undefined) {
      const key = comptimeCacheKey(host.tables.session, digest!, "0\n");
      cacheKey = key;
      const hit = lookupComptimeCache(
        host.tables,
        host.symbolIndex,
        host.symbolIndexCount,
        key,
        expectedType,
      );
      if (hit !== undefined) {
        recordComptimeHit(host.tables.session);
        for (const n of hit!.notes) {
          host.tables.comptimeNotes.push(
            new CompileError(NOTE, n.message, site.start, site.end),
          );
        }
        return hit!.value;
      }
      recordComptimeMiss(host.tables.session);
    }
  }
  let run = new Interpreter(host);
  if (cacheKey !== undefined) run.deps = newComptimeDeps();
  try {
    const f = run.enter(frame);
    const v = run.expr(f, site.expr);
    if (cacheKey !== undefined && run.deps !== undefined && !run.deps!.uncacheable) {
      const encoded = encodeValue(run.host.tables.typing, v);
      if (encoded !== undefined) {
        storeComptimeCache(run.host.tables, cacheKey!, encoded!, run.deps!);
      }
    }
    return v;
  } catch (e) {
    throw run.failure(e as Failure, site);
  } finally {
    run.finish();
  }
}

// Runs a `comptime { }` block written in `instance`, for what it checks.
/** @throws {CompileError} */
export function comptimeBlock(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  site: Ref<Extract<Stmt, { kind: "comptime" }>>,
) {
  const frame = seeded(host.tables, instance);
  let run = new Interpreter(host);
  try {
    const f = run.enter(frame);
    run.block(f, site.body);
  } catch (e) {
    throw run.failure(e as Failure, site);
  } finally {
    run.finish();
  }
}

// Comptime runs a generator to its end and holds what it yielded, which is no generator the
// program could run, so what comptime gives the program can't be one.
/** @throws {CompileError} */
function kept<S extends Span>(
  tables: Ref<Tables>,
  t: Type | undefined,
  site: Ref<S>,
) {
  if (tables.typing.kindOf(t) !== "generator") return;
  throw catalogued("E1101", "comptime.keptGenerator", [], site.start, site.end);
}

// A comptime parameter's argument at a call written in `instance`.
/** @throws {CompileError} */
export function comptimeArgument(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  arg: Ref<Expr>,
): Value {
  const frame = seeded(host.tables, instance);
  let run = new Interpreter(host);
  try {
    const f = run.enter(frame);
    return run.expr(f, arg);
  } catch (e) {
    throw run.failure(e as Failure, arg);
  } finally {
    run.finish();
  }
}

// A quote's value with the names spelled `from`, in nodes its quotes made at `spans`, renamed.
function renamed(
  spans: Ref<Set<string>>,
  v: Value,
  from: string,
  to: string,
): Value {
  if (isMember(v))
    return {
      kind: "member",
      type: v.type,
      value: renamed(spans, v.value, from, to),
    };
  if (isItems(v)) {
    let items: Value[] = [];
    for (const x of v.items) items.push(renamed(spans, copyValue(x), from, to));
    return { kind: "array", items, quote: v.quote };
  }
  if (!isRecord(v)) return v;
  const kind = v.fields.get("kind");
  const at = `${spanPart(v.fields.get("start"))}:${spanPart(v.fields.get("end"))}`;
  const name = v.fields.get("name");
  let fields = new Map<string, Value>();
  for (const [k, x] of v.fields)
    fields.set(k, renamed(spans, copyValue(x), from, to));
  if (
    spans.has(at) &&
    typeof name === "string" &&
    (kind === "ident" || kind === "ref" || kind === "variant")
  ) {
    let parts = name.split(".");
    if (parts[0] === from) {
      parts[0] = to;
      fields.set("name", parts.join("."));
    }
  }
  return { kind: "record", type: v.type, fields, quote: v.quote };
}

// The value of `call`, written in `instance`, when the interpreter can run it within `steps`, or
// undefined when it refuses, panics, throws or runs out: a release build folds a call this way
// and emits the call itself otherwise, so whatever the call would do at run time still happens.
export function comptimeFold(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  call: Ref<Expr>,
  steps: i64,
): Value | undefined {
  const frame = seeded(host.tables, instance);
  let run = new Interpreter(host);
  run.limit = steps;
  run.folding = true;
  try {
    const f = run.enter(frame);
    return run.expr(f, call);
  } catch (_e) {
    return undefined;
  } finally {
    run.finish();
  }
}

// A function run while compiling with the given arguments, as a macro runs on a declaration;
// a failure is reported at `site`.
/** @throws {CompileError} */
export function comptimeCall(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  args: Value[],
  site: Ref<Span>,
): Value {
  const body = bodyOf(
    host.tables.arenas,
    host.tables.arenas.instanceOf(instance),
  );
  let cacheKey: string | undefined = undefined;
  if (shouldUseComptimeCache(host.tables, body.start, host.forceTreeWalker)) {
    const argsEnc = encodeArgs(host.tables.typing, args);
    const digest =
      argsEnc !== undefined ? instanceDigest(host.tables, instance) : undefined;
    if (argsEnc !== undefined && digest !== undefined) {
      const key = comptimeCacheKey(host.tables.session, digest!, argsEnc!);
      cacheKey = key;
      const expectedType = host.tables.arenas.instanceOf(instance).returns;
      const hit = lookupComptimeCache(
        host.tables,
        host.symbolIndex,
        host.symbolIndexCount,
        key,
        expectedType,
      );
      if (hit !== undefined) {
        recordComptimeHit(host.tables.session);
        for (const n of hit!.notes) {
          host.tables.comptimeNotes.push(
            new CompileError(NOTE, n.message, site.start, site.end),
          );
        }
        return hit!.value;
      }
      recordComptimeMiss(host.tables.session);
    }
  }
  let run = new Interpreter(host);
  if (cacheKey !== undefined) run.deps = newComptimeDeps();
  try {
    const v = run.call(instance, args, undefined, site);
    if (cacheKey !== undefined && run.deps !== undefined && !run.deps!.uncacheable) {
      const encoded = encodeValue(run.host.tables.typing, v);
      if (encoded !== undefined) {
        storeComptimeCache(run.host.tables, cacheKey!, encoded!, run.deps!);
      }
    }
    return v;
  } catch (e) {
    throw run.failure(e as Failure, site);
  } finally {
    run.finish();
  }
}

// What running a test's function while compiling came to: it returned; it failed, panicking,
// failing an `assert` or throwing an error it didn't catch, with the error saying where and how
// the report labels it; or it did what comptime code refuses, such as I/O, and has to run natively.
export type TestRun =
  | { kind: "passed" }
  | { kind: "failed"; label: string; error: CompileError }
  | { kind: "refused"; reason: string };

// Runs the test function `instance`, which takes no arguments, as `fishc test --interpret` does;
// with `checkUnsafe`, as `--check-unsafe` does, running its `unsafe` code with raw pointers checked.
export function comptimeTest(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  site: Ref<Span>,
  checkUnsafe = false,
): TestRun {
  let run = new Interpreter(host);
  run.checkingUnsafe = checkUnsafe;
  try {
    run.call(instance, [], undefined, site);
    return { kind: "passed" };
  } catch (e) {
    if (e instanceof Thrown)
      return {
        kind: "failed",
        label: "threw",
        error: traced(
          new CompileError(
            "E1101",
            described(run.host.tables.typing, e.value),
            e.at.start,
            e.at.end,
          ),
          run.unwound,
          site,
        ),
      };
    if (e instanceof Stop && (e.panic || e.assertion))
      return {
        kind: "failed",
        label: "panicked",
        error: traced(
          new CompileError("E1101", e.message, e.at.start, e.at.end),
          run.unwound,
          site,
        ),
      };
    if (e instanceof Stop) return { kind: "refused", reason: e.message };
    if (e instanceof CompileError)
      return { kind: "refused", reason: e.message };
    return { kind: "refused", reason: "a return or a jump left the test" };
  } finally {
    run.finish();
  }
}

// `error` with the backtrace of `calls` added to its notes.
function traced<S extends Span>(
  error: CompileError,
  calls: Ref<Called[]>,
  site: Ref<S>,
): CompileError {
  let out = error;
  out.notes = out.notes.concat(backtrace(calls, site));
  return out;
}

// How a quoted tree, or a declaration a macro takes, becomes a value while compiling: each
// splice is its hole's value, of the type its hole was written as. A hole made by quotes names
// what they leave free, `frees`, in nodes they made at `spans`.
export class AstValues implements Builder<Value> {
  holes: Value[];
  types: (Type | undefined)[];
  frees: (Free | undefined)[];
  spans: Set<string>[];
  at: Span;

  constructor(
    holes: Value[],
    types: (Type | undefined)[],
    frees: (Free | undefined)[],
    spans: Set<string>[],
    at: Ref<Span>,
  ) {
    this.holes = holes;
    this.types = types;
    this.frees = frees;
    this.spans = spans;
    this.at = { start: at.start, end: at.end };
  }

  // A name a hole's quotes leave free means this quote's binding of it; what this quote leaves
  // free, a quote around it may bind.
  prepare(this: Mut<this>, scope: Ref<Map<string, string>>, free: Mut<Free>) {
    for (let i: usize = 0; i < this.holes.length; i++) {
      if (this.frees[i] === undefined) continue;
      for (const [name, spelling] of this.frees[i]!) {
        const to = scope.get(name);
        if (to === undefined) {
          free.set(name, spelling);
          continue;
        }
        const held = copyValue(this.holes[i]);
        this.holes[i] = renamed(this.spans[i]!, held, spelling, to);
      }
    }
  }

  record(type: ObjectType, fields: Map<string, Value>): Value {
    return { kind: "record", type, fields };
  }

  array(items: Value[]): Value {
    return { kind: "array", items };
  }

  member(value: Value, _of: Type, member: Type): Value {
    return { kind: "member", type: member, value };
  }

  splice(typing: Mut<Typing>, i: usize, into: Type): Value {
    return retag(typing, copyValue(this.holes[i]), this.types[i], into);
  }

  spliceList(typing: Mut<Typing>, i: usize, into: Type): Value[] {
    let out: Value[] = [];
    const held = copyValue(this.holes[i]);
    if (!isItems(held)) return out;
    const t = this.types[i];
    const r =
      t !== undefined && typeof t !== "string" ? typing.rec(t) : undefined;
    const element =
      r !== undefined && r.kind === "array" ? r.element : undefined;
    for (const x of held.items)
      out.push(retag(typing, copyValue(x), element, into));
    return out;
  }

  // A splice where a name goes: the name of the identifier it is.
  /** @throws {CompileError} */
  name(i: usize): Value {
    const named = identName(this.holes[i]);
    if (named !== undefined) return named;
    throw catalogued(
      "E1101",
      "comptime.spliceName",
      [],
      this.at.start,
      this.at.end,
    );
  }

  int(n: bigint): Value {
    return n;
  }

  text(s: string): Value {
    return s;
  }

  boolean(b: boolean): Value {
    return b;
  }

  float(f: f64): Value {
    return f;
  }

  literal(value: string | bigint | boolean): Value {
    return value;
  }

  none(): Value {
    return null;
  }
}

// A comptime string array's binding: a literal type standing for exactly that array, so equal
// arrays share an instance. It is never the interned literal of an ordinary string, which a
// string parameter may be given with the same text.
export function stringsType(tables: Mut<Tables>, items: string[]): LiteralType {
  const t = tables.typing.standInLiteral(`strings ${JSON.stringify(items)}`);
  tables.stringArrays.set(t, items);
  return t;
}

// The value an instance's comptime parameter was given, from the literal type it is keyed by.
export function comptimeParameter(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
  p: Ref<Param>,
): Value {
  const name = p.pattern.kind === "ident" ? p.pattern.name : "";
  const t = instance.bindings.get(`comptime ${name}`);
  if (t === undefined || typeof t === "string") return undefined;
  const r = tables.typing.rec(t);
  if (r.kind !== "literal") return undefined;
  const strings = tables.stringArrays.get(t as LiteralType);
  if (strings !== undefined) {
    let items: Value[] = [];
    for (const x of strings) items.push(x);
    return { kind: "array", items };
  }
  // An enum's member keeps which enum it is, as members of two enums may share a value.
  return r.owner !== undefined
    ? { kind: "member", type: t, value: r.value }
    : r.value;
}

// A frame for comptime code in an instance, which knows the instance's comptime parameters.
function seeded(tables: Ref<Tables>, instance: InstanceId): Frame {
  return {
    instance,
    locals: known(tables, tables.arenas.instanceOf(instance)),
    temps: new Map<usize, Value>(),
    self: undefined,
    generator: false,
    by: [],
    ended: [],
    yields: [],
    serial: 0,
  };
}

// The comptime parameters an instance can read, by local: its own, and in a closure, those of
// the functions it is written in, through what it captures.
function known(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
): Map<LocalId, Value> {
  const body = bodyOf(tables.arenas, instance);
  const parent = body.closure !== undefined ? body.closure.parent : undefined;
  const outer =
    parent !== undefined
      ? known(tables, tables.arenas.instanceOf(parent))
      : new Map<LocalId, Value>();
  let locals = new Map<LocalId, Value>();
  for (const p of body.params)
    if (p.comptime === true)
      locals.set(
        instance.locals.get(p)!,
        comptimeParameter(tables, instance, p),
      );
  if (instance.captures !== undefined) {
    for (const [alias, from] of instance.captures)
      if (from !== "this" && outer.has(from))
        locals.set(alias, copyValue(outer.get(from)));
  }
  return locals;
}

// A top-level const's value, or a `comptime { }` block run at the top level: its body.
/** @throws {CompileError} */
export function comptimeBody(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
): Value {
  if (host.tables.constants.has(instance))
    return host.tables.constants.get(instance);
  const body = bodyOf(
    host.tables.arenas,
    host.tables.arenas.instanceOf(instance),
  );
  const site: Span = { start: body.start, end: body.end };
  const expectedType = host.tables.arenas.instanceOf(instance).returns;
  kept(host.tables, expectedType, site);
  let cacheKey: string | undefined = undefined;
  if (shouldUseComptimeCache(host.tables, body.start, host.forceTreeWalker)) {
    const digest = instanceDigest(host.tables, instance);
    if (digest !== undefined) {
      const key = comptimeCacheKey(host.tables.session, digest!, "0\n");
      cacheKey = key;
      const hit = lookupComptimeCache(
        host.tables,
        host.symbolIndex,
        host.symbolIndexCount,
        key,
        expectedType,
      );
      if (hit !== undefined) {
        recordComptimeHit(host.tables.session);
        for (const n of hit!.notes) {
          host.tables.comptimeNotes.push(
            new CompileError(NOTE, n.message, site.start, site.end),
          );
        }
        let recorded = newComptimeDeps();
        for (const dep of hit!.files) recorded.files.set(dep.path, dep.sha256);
        for (const cid of hit!.calleeIds) recorded.callees.add(cid);
        host.tables.constDeps.set(instance, recorded);
        host.tables.constants.set(instance, copyValue(hit!.value));
        return hit!.value;
      }
      recordComptimeMiss(host.tables.session);
    }
  }
  let run = new Interpreter(host);
  if (cacheKey !== undefined) run.deps = newComptimeDeps();
  try {
    const v = run.constant(instance, site);
    run.host.tables.constants.set(instance, copyValue(v));
    if (cacheKey !== undefined && run.deps !== undefined) {
      if (!run.deps!.uncacheable) {
        const encoded = encodeValue(run.host.tables.typing, v);
        if (encoded !== undefined) {
          storeComptimeCache(run.host.tables, cacheKey!, encoded!, run.deps!);
        }
      }
      run.host.tables.constDeps.set(instance, cloneComptimeDeps(run.deps!));
    }
    return v;
  } catch (e) {
    throw run.failure(e as Failure, site);
  } finally {
    run.finish();
  }
}

// One line printed by an interpreted program, with which stream it belongs on.
export type OutputLine = {
  stream: "stdout" | "stderr";
  args: [Value, Type][];
};

// Options for running a checked program in the interpreter (`fishc run --interpret`).
export type InterpretOptions = {
  argv: string[];
  env?: Map<string, string>;
  cwd?: string;
};

// The outcome of running a checked program in the interpreter:
// - `exited`: `main()` returned (or called `process.exit(code)`), with exit code and captured output.
// - `failed`: `main()` panicked, failed an assertion, or threw an uncaught error.
// - `fallback`: the program hit a construct the interpreter does not run (unsafe, FFI, sockets,
//   threads, etc.) and should be compiled and run natively instead.
export type ProgramRun =
  | { kind: "exited"; exitCode: i64; output: OutputLine[] }
  | { kind: "failed"; label: string; error: CompileError; output: OutputLine[] }
  | { kind: "fallback"; reason: string };

// Runs the program's `main()` in the interpreter without LLVM codegen or clang. Pure Fish,
// `console.*`, `Math.*`, `JSON.*`, `process.argv`/`exitCode`/`exit`/`env`, basic sync `std:fs`
// and `std:path`, and simple `async`/`await` execute directly; unsupported constructs such as
// `unsafe`, C/Rust FFI, or native sockets/threads return `{ kind: "fallback", reason }` so the
// caller can seamlessly compile and run natively.
export function runProgram(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
  options: InterpretOptions,
): ProgramRun {
  const body = bodyOf(
    host.tables.arenas,
    host.tables.arenas.instanceOf(instance),
  );
  const site: Span = { start: body.start, end: body.end };
  let run = new Interpreter(host);
  run.printing = true;
  run.programMode = true;
  run.programArgv = [...options.argv];
  run.programCwd = options.cwd;
  if (options.env !== undefined) {
    for (const [k, v] of options.env!) run.programEnv.set(k, v);
    run.programEnvExplicit = true;
  }
  let exitCode: i64 = 0;
  let failedLabel = "";
  let failedError: CompileError | undefined = undefined;
  let fallbackReason: string | undefined = undefined;
  try {
    const inits = [...run.host.tables.inits];
    for (const initId of inits) run.call(initId, [], undefined, site);
    const result = run.call(instance, [], undefined, site);
    const settled = run.unwrapPromise(result, site);
    exitCode =
      run.programExitCode ??
      (typeof settled === "bigint" ? (Number(settled.toString())! as i64) : 0);
  } catch (e) {
    if (e instanceof Stop && e.exited) exitCode = e.exitCode;
    else if (e instanceof Thrown) {
      failedLabel = "threw";
      failedError = traced(
        new CompileError(
          "E1101",
          described(run.host.tables.typing, e.value),
          e.at.start,
          e.at.end,
        ),
        run.unwound,
        site,
      );
    } else if (e instanceof Stop && (e.panic || e.assertion)) {
      failedLabel = "panicked";
      failedError = traced(
        new CompileError("E1101", e.message, e.at.start, e.at.end),
        run.unwound,
        site,
      );
    } else if (e instanceof Stop) {
      if (run.hadSideEffects) {
        failedLabel = "stopped";
        failedError = traced(
          new CompileError(
            "E1101",
            `cannot fall back to native after external side effects: ${e.message}`,
            e.at.start,
            e.at.end,
          ),
          run.unwound,
          site,
        );
      } else fallbackReason = e.message;
    } else if (e instanceof CompileError) {
      if (run.hadSideEffects) {
        failedLabel = "stopped";
        failedError = traced(
          new CompileError(
            "E1101",
            `cannot fall back to native after external side effects: ${e.message}`,
            e.start,
            e.end,
          ),
          run.unwound,
          site,
        );
      } else fallbackReason = e.message;
    } else if (run.hadSideEffects) {
      failedLabel = "stopped";
      failedError = new CompileError(
        "E1101",
        "cannot fall back to native after external side effects: a return or a jump left main",
        site.start,
        site.end,
      );
    } else fallbackReason = "a return or a jump left main";
  } finally {
    run.finish();
  }
  if (fallbackReason !== undefined)
    return { kind: "fallback", reason: fallbackReason! };
  if (failedError !== undefined)
    return {
      kind: "failed",
      label: failedLabel,
      error: failedError!,
      output: run.output,
    };
  return { kind: "exited", exitCode, output: run.output };
}

// Runs the function `instance`, which takes no arguments, as a program's `main()` would run: what
// it printed, in order, and the failure that stopped it, if one did.
export function runMain(
  host: Mut<ComptimeHost<Tables>>,
  instance: InstanceId,
): { printed: [Value, Type][][]; failure?: CompileError } {
  const body = bodyOf(
    host.tables.arenas,
    host.tables.arenas.instanceOf(instance),
  );
  const site: Span = { start: body.start, end: body.end };
  let run = new Interpreter(host);
  run.printing = true;
  let failure: CompileError | undefined = undefined;
  try {
    const inits = [...run.host.tables.inits];
    for (const initId of inits) run.call(initId, [], undefined, site);
    const _v = run.call(instance, [], undefined, site);
  } catch (e) {
    failure = run.failure(e as Failure, site);
  } finally {
    run.finish();
  }
  return { printed: run.printed, failure };
}

const constName = (arenas: Ref<Arenas>, c: InstanceId) =>
  bodyOf(arenas, arenas.instanceOf(c)).name.slice("const ".length as i64);

// What comptime code may throw out of a run.
type Failure = CompileError | Stop | Return | Jump | Thrown;

class Interpreter implements BcHost {
  host: Mut<ComptimeHost<Tables>>;
  // When set, `console.*` calls are kept here, each its arguments' values and types, rather than
  // refused: how the playground runs `main()`.
  printing = false;
  printed: [Value, Type][][] = [];
  output: OutputLine[] = [];
  // When set, runs a whole program in edit-loop interpret mode (`fishc run --interpret`), allowing
  // pure std, `process.*`, basic sync `std:fs`/`std:path`, and synchronous `async`/`await`.
  programMode = false;
  hadSideEffects = false;
  programArgv: string[] = [];
  programEnv = new Map<string, string | null>();
  programEnvExplicit = false;
  programCwd: string | undefined = undefined;
  programExitCode: i64 | undefined = undefined;
  private promiseId: usize = 0;
  private promises = new Map<usize, { ok: boolean; value: Value; at: Span }>();
  // How many top-level consts this run is inside, outside a `comptime` within them: such a const
  // that prints runs as the program starts instead, so printing there stops the run.
  private inConst: usize = 0;
  // When set, `console.*` calls are refused: a release build folding a call must leave one that
  // prints to run at run time.
  folding = false;
  // When the run started, for the compilation's timings.
  private started: Started;
  // Whether `--trace-comptime` records this run's calls.
  private tracing: boolean;
  // The address the stack may not grow past, and whether this run set it: one that another run's
  // call started, to check a function, keeps to the other's.
  private floor: usize;
  private outermost: boolean;

  constructor(host: Mut<ComptimeHost<Tables>>) {
    const outermost = host.tables.comptimeFloor === undefined;
    const floor = host.tables.comptimeFloor ?? stackFloor(NESTING);
    host.tables.comptimeFloor = floor;
    this.floor = floor;
    this.outermost = outermost;
    const started = timingStart(host.tables);
    this.host = host;
    this.started = started;
    this.tracing = traceOn();
  }

  // Ends the run, adding its time to the comptime stage's.
  finish(this: Mut<this>) {
    if (this.outermost) this.host.tables.comptimeFloor = undefined;
    timingEnd(this.host.tables, "comptime", this.started);
  }

  private failureToBc(e: Failure): BcResult {
    if (e instanceof CompileError) return { kind: "compileError", error: e };
    if (e instanceof Thrown)
      return {
        kind: "throw",
        value: e.value,
        start: e.at.start,
        end: e.at.end,
      };
    if (e instanceof Stop) {
      if (e.exited)
        return {
          kind: "exited",
          exitCode: e.exitCode,
          start: e.at.start,
          end: e.at.end,
        };
      if (e.panic || e.assertion)
        return {
          kind: "panic",
          message: e.message,
          assertion: e.assertion,
          start: e.at.start,
          end: e.at.end,
        };
      return {
        kind: "stop",
        key: e.key,
        args: e.args,
        start: e.at.start,
        end: e.at.end,
      };
    }
    return {
      kind: "panic",
      message: "internal error: unexpected control transfer in comptime",
      assertion: false,
      start: 0,
      end: 0,
    };
  }

  callFn(
    this: Mut<this>,
    callee: InstanceId,
    args: Value[],
    start: usize,
    end: usize,
    steps: i64,
    depth: i64,
  ): BcExecOutcome {
    this.steps = steps;
    const prevDepth = this.depth;
    this.depth = depth;
    const at: Span = { start, end };
    try {
      const v = this.call(callee, args, undefined, at);
      return { result: { kind: "return", value: v }, steps: this.steps };
    } catch (e) {
      return { result: this.failureToBc(e as Failure), steps: this.steps };
    } finally {
      this.depth = prevDepth;
    }
  }

  readConst(
    this: Mut<this>,
    id: InstanceId,
    start: usize,
    end: usize,
    steps: i64,
    depth: i64,
  ): BcExecOutcome {
    this.steps = steps;
    const prevDepth = this.depth;
    this.depth = depth;
    const at: Span = { start, end };
    try {
      const v = this.constant(id, at);
      return { result: { kind: "return", value: v }, steps: this.steps };
    } catch (e) {
      return { result: this.failureToBc(e as Failure), steps: this.steps };
    } finally {
      this.depth = prevDepth;
    }
  }

  ensureChecked(this: Mut<this>, id: InstanceId): BcResult | undefined {
    try {
      if (!this.host.ensureChecked(id))
        return {
          kind: "stop",
          key: "comptime.stillChecking",
          args: [this.body(id).name.clone()],
          start: 0,
          end: 0,
        };
      return undefined;
    } catch (e) {
      return { kind: "compileError", error: e as CompileError };
    }
  }

  getCompiledChunk(
    this: Mut<this>,
    callee: InstanceId,
  ): BytecodeChunk | undefined {
    const chunk = getOrCompileBytecode(this.host.tables, callee);
    if (chunk === undefined) return undefined;
    this.host.tables.ranWhileCompiling.add(callee);
    if (this.deps !== undefined) this.deps!.callees.add(callee);
    return chunk;
  }

  calleeName(this: Ref<this>, callee: InstanceId): string {
    return this.body(callee).name.clone();
  }

  recordUnwound(this: Mut<this>, name: string, start: usize, end: usize): void {
    this.unwound.push({ name, start, end });
  }

  clearUnwound(this: Mut<this>): void {
    this.unwound = [];
  }

  isFastDirectEligible(this: Ref<this>, callee: InstanceId): boolean {
    return (
      !this.tracing &&
      !this.programMode &&
      !this.checkingUnsafe &&
      isPlainBytecodeTarget(this.host.tables, callee)
    );
  }

  // A panic, a refusal or an error comptime code didn't catch, as the compile error at the
  // comptime site that reports it, noting where inside it happened. A `return` or a jump never
  // leaves the function it is in.
  failure<S extends Span>(
    this: Mut<this>,
    e: Failure,
    site: Ref<S>,
  ): CompileError {
    if (e instanceof CompileError) return e;
    assert(
      !(e instanceof Return) && !(e instanceof Jump),
      "internal error: a return or a jump left comptime code",
    );
    const stop =
      e instanceof Thrown
        ? stopped(
            "comptime.threw",
            [described(this.host.tables.typing, e.value)],
            span(e.at),
          )
        : e;
    const inside = stop.at.start !== site.start || stop.at.end !== site.end;
    if (stop.assertion) {
      let out = traced(
        new CompileError("E1101", stop.message, stop.at.start, stop.at.end),
        this.unwound,
        site,
      );
      if (inside)
        out.notes.push(
          noted("comptime.whileRunning", [], site.start, site.end),
        );
      return out;
    }
    let out = stop.panic
      ? catalogued(
          "E1101",
          "comptime.panicked",
          [stop.message],
          site.start,
          site.end,
        )
      : stop.key !== ""
        ? catalogued("E1101", stop.key, stop.args, site.start, site.end)
        : new CompileError("E1101", stop.message, site.start, site.end);
    if (inside)
      out.notes.push(
        noted(
          stop.panic ? "comptime.panickedHere" : "comptime.here",
          [],
          stop.at.start,
          stop.at.end,
        ),
      );
    return traced(out, this.unwound, site);
  }

  // What `table` holds for `v`, when `v` is a quote's value or a clone of one.
  private quoteEntry<T>(
    table: Ref<Map<usize, T>>,
    v: Ref<Value>,
  ): T | undefined {
    const q = quoteOf(v);
    return q === undefined ? undefined : table.get(q);
  }

  // The instance a frame runs, and the body an instance checks.
  private inst(f: usize): Ref<Instance> {
    return this.host.tables.arenas.instanceOf(this.frames[f]!.instance);
  }

  private body(id: InstanceId): Ref<Body> {
    return bodyOf(
      this.host.tables.arenas,
      this.host.tables.arenas.instanceOf(id),
    );
  }

  private calledAt(f: usize, e: Ref<Expr>): InstanceId | undefined {
    return this.inst(f).calls.get(e);
  }
  private steps = 0;
  // A step limit of the run's own, in place of the session's.
  limit: i64 | undefined = undefined;
  private depth = 0;
  // The frames of the calls running, innermost last; a place names its frame by its index here.
  private frames: Frame[] = [];
  // The calls the panic or the thrown error now unwinding has left, innermost first.
  unwound: Called[] = [];
  private serials: usize = 0;
  // The generator calls being made that are read to their end where they are, innermost last.
  private readings: Reading[] = [];
  // When set, as `fishc test --check-unsafe` runs a test, `unsafe` code runs with every raw pointer
  // checked; `storages` stamps the arrays pointers are taken into, and `exposed` holds the
  // pointers cast to integers, an address naming one by its place here.
  checkingUnsafe = false;
  private storages: usize = 0;
  private exposed: Pointer[] = [];
  // Cached cloned bodies per instance so repeated calls don't re-clone the AST.
  private cachedBodies = new Map<InstanceId, shared<{ stmts: Stmt[] }>>();
  // Per-evaluation dependency recorder for the on-disk comptime cache.
  deps: ComptimeDeps | undefined = undefined;

  enter(this: Mut<this>, frame: Frame): usize {
    this.frames.push(frame);
    return this.frames.length - 1;
  }

  // A place holding a value no variable holds, alive until its frame returns.
  // ponytail: a frame keeps every temporary until it returns, so a long loop grows it; STEPS bounds it.
  private temp(this: Mut<this>, f: usize, v: Value): Place {
    const index = this.frames[f]!.temps.size;
    this.frames[f]!.temps.set(index, v);
    return { kind: "place", of: "temp", frame: f, index, path: [] };
  }

  // The place of a part of what a place holds; an accessor's value is its getter's copy, whose
  // parts a temporary holds.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private extend(this: Mut<this>, p: Ref<Place>, step: Step): Place {
    if (p.of === "local")
      return {
        kind: "place",
        of: "local",
        frame: p.frame,
        local: p.local,
        path: [...p.path, step],
      };
    if (p.of === "temp")
      return {
        kind: "place",
        of: "temp",
        frame: p.frame,
        index: p.index,
        path: [...p.path, step],
      };
    const v = this.read(p);
    const held = this.temp(this.frames.length - 1, v);
    return this.extend(held, step);
  }

  // A block's statements; the checker lets no `return`, `break` or `continue` leave it.
  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  block(this: Mut<this>, f: usize, body: Ref<Stmt[]>): Value {
    this.statements(f, body);
    return undefined;
  }

  // A const's value, computed once; one that reads itself never ends, so it is refused.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  constant<S extends Span>(this: Mut<this>, c: InstanceId, at: Ref<S>): Value {
    if (this.deps !== undefined) {
      this.deps!.callees.add(c);
      if (this.host.tables.constDeps.has(c))
        mergeComptimeDeps(this.deps!, this.host.tables.constDeps.get(c)!);
    }
    if (this.host.tables.constants.has(c))
      return this.host.tables.constants.get(c);
    if (this.host.tables.computing.has(c)) {
      const computing = [...this.host.tables.computing];
      throw stopped(
        "comptime.needsItself",
        [
          constName(this.host.tables.arenas, c),
          this.cycle(computing.slice(computing.indexOf(c))),
        ],
        span(at),
      );
    }
    this.host.tables.computing.add(c);
    const plain = this.body(c).comptime === "const";
    if (plain) this.inConst++;
    const prevDeps: ComptimeDeps | undefined =
      this.deps !== undefined ? cloneComptimeDeps(this.deps!) : undefined;
    this.deps = newComptimeDeps();
    let computedOk = false;
    try {
      const v = this.call(c, [], undefined, at);
      this.host.tables.constants.set(c, copyValue(v));
      computedOk = true;
      return v;
    } finally {
      this.host.tables.computing.delete(c);
      if (plain) this.inConst--;
      let restored = prevDeps;
      if (computedOk && this.deps !== undefined) {
        const collected = cloneComptimeDeps(this.deps!);
        if (restored !== undefined) {
          mergeComptimeDeps(restored!, collected);
          for (const n of collected.notes)
            restored!.notes.push({
              message: n.message,
              start: n.start,
              end: n.end,
            });
        }
        this.host.tables.constDeps.set(c, collected);
      }
      this.deps = restored;
    }
  }

  // How consts reading each other in a ring do it, naming their files when they are in several.
  private cycle(ring: Ref<InstanceId[]>): string {
    if (ring.length < 2) return "";
    let files: string[] = [];
    for (const c of ring)
      files.push(fileAt(this.host.tables.files, this.body(c).start));
    let distinct = new Set<string>();
    for (const x of files) distinct.add(x);
    const several = distinct.size > 1;
    let named: string[] = [];
    for (let i: usize = 0; i <= ring.length; i++) {
      const at = i === ring.length ? 0 : i;
      named.push(
        `'${constName(this.host.tables.arenas, ring[at]!)}'${several ? ` in '${files[at]!}'` : ""}`,
      );
    }
    return `: ${named[0]!} reads ${named.slice(1).join(", which reads ")}`;
  }

  /** @throws {Stop} */
  private step<S extends Span>(this: Mut<this>, at: Ref<S>) {
    const limit = this.limit ?? this.host.tables.session.comptimeSteps ?? STEPS;
    if (++this.steps > limit)
      throw stopped("comptime.steps", [grouped(limit)], span(at));
    // What a call takes depends on what it nests, so no count of calls alone keeps to the stack.
    if (stackEnd() < this.floor)
      throw stopped("comptime.stack", [`${this.depth}`], span(at));
  }

  // `readText` and `readBytes` from std:comptime: a file of the package holding the code that
  // calls them, which its fish.toml lists under `[comptime] reads`, as text or as its bytes.
  /** @throws {Stop} */
  private readFile<S extends Span>(
    this: Mut<this>,
    name: string,
    args: Value[],
    at: Ref<S>,
  ): Value {
    let given = args;
    const written = given.length > 0 ? given.shift()! : undefined;
    if (typeof written !== "string")
      throw stopped("comptime.readPath", [name], span(at));
    if (
      name === "readBytes" &&
      written === "src/std/brotli-dict.bin" &&
      (at.start >= STD_BASE ||
        stdModuleAt(this.host.tables.files, at.start) !== undefined)
    ) {
      let items: Value[] = [];
      for (const b of BROTLI_DICT) items.push(BigInt(b));
      return { kind: "array", items };
    }
    const reads = readsFor(this.host.tables, at.start);
    if (reads === undefined)
      throw stopped("comptime.readsNone", [name, written], span(at));
    const found = readable(reads!, written);
    if ("why" in found) throw stopped(found.key, found.args, span(at));
    try {
      const bytes = readFileSync(found.path);
      if (this.deps !== undefined)
        this.deps!.files.set(found.path, sha256Bytes(bytes));
      if (name === "readText") return readFileSync(found.path, "utf8");
      let items: Value[] = [];
      for (const b of bytes) items.push(BigInt(b));
      return { kind: "array", items };
    } catch (_e) {
      throw stopped("comptime.unreadable", [written], span(at));
    }
  }

  // `declarationOf` from std:comptime: the declaration a name refers to in the file of the
  // declaration a macro is applied to, as an `AstStmt`, or null for a name not declared or
  // imported there.
  /** @throws {CompileError | Stop} */
  private declaration<S extends Span>(
    this: Mut<this>,
    callee: InstanceId,
    args: Value[],
    at: Ref<S>,
  ): Value {
    if (this.deps !== undefined) this.deps!.uncacheable = true;
    let given = args;
    const name = given.length > 0 ? given.shift()! : undefined;
    if (typeof name !== "string")
      throw stopped("comptime.declarationName", [], span(at));
    const last = this.host.tables.hygienes.length;
    if (last === 0)
      throw stopped("comptime.declarationOutsideMacro", [], span(at));
    const found = this.host.tables.hygienes[last - 1]!.declarations.get(name);
    if (found === undefined)
      return { kind: "member", type: "null", value: null };
    // The type it returns, 'AstStmt | null', is each of AstStmt's members and null.
    const t = this.host.tables.arenas.instanceOf(callee).returns;
    const types: Categories = { AstExpr: t, AstStmt: t, AstType: t };
    const quote: Quote = {
      tree: { of: "stmt", node: found },
      category: "AstStmt",
      holes: [],
      asExpressions: new Set(),
      names: new Set(),
      listed: new Set(),
      lists: new Set(),
    };
    let values = new AstValues([], [], [], [], { start: 0, end: 0 });
    let scope = new Map<string, string>();
    let free: Free = new Map();
    return built<Value, AstValues>(
      this.host.tables,
      quote,
      types,
      undefined,
      values,
      scope,
      free,
    );
  }

  // `typeName`, `fieldsOf` and `variantsOf` from std:comptime: what the instance's type argument
  // is, as data.
  /** @throws {Stop} */
  private reflect<S extends Span>(
    this: Mut<this>,
    callee: InstanceId,
    name: string,
    at: Ref<S>,
  ): Value {
    if (this.deps !== undefined) this.deps!.callees.add(callee);
    const instance = this.host.tables.arenas.instanceOf(callee);
    const bound = instance.bindings.get(name === "variantsOf" ? "E" : "T");
    const returns = instance.returns;
    const typing: Ref<Typing> = this.host.tables.typing;
    const t = concreteOf(typing, bound);
    if (t === undefined)
      throw stopped("comptime.reflectConcrete", [name], span(at));
    const shown = typing.show(t);
    if (name === "typeName") return shown;
    if (name === "variantsOf") {
      const names = memberNames(typing, t);
      if (names === undefined)
        throw stopped("comptime.variantsOfEnum", [shown], span(at));
      let items: Value[] = [];
      for (const n of names) items.push(n);
      return { kind: "array", items };
    }
    const kind = typing.kindOf(t);
    if (typeof t === "string" || (kind !== "object" && kind !== "class"))
      throw stopped(
        name === "__queryFields"
          ? "comptime.queryObject"
          : "comptime.fieldsOfObject",
        [shown],
        span(at),
      );
    const fields =
      kind === "class" ? typing.allFields(t as ClassType) : typing.fieldsOf(t);
    const r = typeof returns === "string" ? undefined : typing.rec(returns);
    const info = r !== undefined && r.kind === "array" ? r.element : undefined;
    let items: Value[] = [];
    for (const f of fields) {
      if ((f.access ?? "public") !== "public" || f.name.startsWith("#"))
        continue;
      let entry = new Map<string, Value>();
      entry.set("name", f.name);
      if (name === "__queryFields") {
        const read = queryRead(typing, f.type);
        entry.set("kind", read.kind);
        entry.set("many", read.many);
        entry.set("empty", read.empty || f.optional !== undefined);
      } else entry.set("type", typing.show(f.type));
      items.push({ kind: "record", type: info as ObjectType, fields: entry });
    }
    return { kind: "array", items };
  }

  // Code that reaches outside the program, or waits, which comptime never runs.
  /** @throws {Stop} */
  private refuse<S extends Span>(
    this: Mut<this>,
    key: string,
    at: Ref<S>,
    args: string[] = [],
  ): never {
    throw stopped(key, args, span(at));
  }

  // A source of randomness, whose one value comptime would bake into every run.
  /** @throws {Stop} */
  private random<S extends Span>(
    this: Mut<this>,
    key: string,
    at: Ref<S>,
    args: string[] = [],
  ): never {
    throw stopped(key, args, span(at));
  }

  // Pure code the interpreter doesn't run yet.
  /** @throws {Stop} */
  private unsupported<S extends Span>(
    this: Mut<this>,
    key: string,
    at: Ref<S>,
    args: string[] = [],
  ): never {
    throw stopped(key, args, span(at));
  }

  /** @throws {Stop} */
  private panic<S extends Span>(
    this: Mut<this>,
    message: string,
    at: Ref<S>,
  ): never {
    throw new Stop(message, span(at), true);
  }

  // What a place holds, an accessor's read through its getter.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private read(this: Mut<this>, p: Ref<Place>): Value {
    return this.readAs(p, false);
  }

  // What a place holds, or its outline.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private readAs(this: Mut<this>, p: Ref<Place>, brief: boolean): Value {
    if (brief && (p.of === "accessor" || p.of === "char")) {
      const whole = this.readAs(p, false);
      return outline(whole);
    }
    if (p.of === "accessor") {
      if (p.through !== undefined) return this.readThrough(copyPlace(p));
      if (p.getter !== undefined)
        return this.call(p.getter, [], copyPlace(p.self), p.at);
      const self = this.readValue(p.self);
      return isRecord(self) ? self.fields.get(p.name) : undefined;
    }
    if (p.of === "char") return p.text[toIndex(p.index)];
    const followed = this.reached(p, brief);
    if (followed.kind === "value") return followed.value;
    let at = followed.place;
    for (const step of followed.rest) at = this.extend(at, copyStep(step));
    return this.readAs(at, brief);
  }

  // The outline of what a place holds, without its union's tag.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private outlined(this: Mut<this>, p: Ref<Place>): Value {
    let v = this.readAs(p, true);
    while (isPlace(v) || isMember(v))
      v = isPlace(v) ? this.readAs(v, true) : v.value;
    return v;
  }

  // Follows a local's or a temporary's place from what its frame holds, lent where it is: a Map's
  // `get` would copy it whole.
  private reached(this: Mut<this>, p: Ref<Place>, brief: boolean): Followed {
    let found: Followed = { kind: "value", value: undefined };
    if (p.of === "local")
      this.frames[p.frame]!.locals.update(p.local, (v: Mut<Value>) => {
        found = follow(v, p.path, 0, brief);
      });
    if (p.of === "temp")
      this.frames[p.frame]!.temps.update(p.index, (v: Mut<Value>) => {
        found = follow(v, p.path, 0, brief);
      });
    return found;
  }

  // Writes `v` where a place is, an accessor's through its setter; `inner` keeps a union's tag
  // around what is there. A `Mut` met on the way is written through.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private write(this: Mut<this>, p: Ref<Place>, v: Value, inner = false): void {
    if (p.of === "accessor") {
      if (p.through !== undefined) this.writeThrough(copyPlace(p), v);
      else this.call(p.setter!, [v], copyPlace(p.self), p.at);
      return;
    }
    if (p.of === "char")
      return this.unsupported(
        "comptime.unsupportedChangingStringCharacter",
        p.at,
      );
    const followed = this.reached(p, true);
    if (followed.kind === "through" && followed.rest.length > 0) {
      let at = followed.place;
      for (const step of followed.rest) at = this.extend(at, copyStep(step));
      this.write(at, v, inner);
      return;
    }
    if (p.of === "local")
      putIn(this.frames[p.frame]!.locals, p.local, p.path, 0, v, inner);
    else putIn(this.frames[p.frame]!.temps, p.index, p.path, 0, v, inner);
  }

  // The Dyn an expression gives, whose fields the value it holds may give by accessors.
  private dynAt(f: usize, e: Ref<Expr>): DynType | undefined {
    const t = deref(this.host.tables.typing, this.inst(f).types.get(e));
    return t !== undefined && isDyn(this.host.tables.typing, t) ? t : undefined;
  }

  // What the value a Dyn holds runs for each of the interface's members.
  private dynTable(
    this: Mut<this>,
    held: Ref<Value>,
    dyn: DynType,
  ): DynTable | undefined {
    if (!isRecord(held)) return undefined;
    const key = dynKey(this.host.tables.typing, held.type, dyn);
    const table = this.host.tables.comptimeDyns.get(key);
    return table === undefined ? undefined : table.clone();
  }

  // Where a field named through a Dyn lives: in the value it holds, or behind its accessors.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private dynField(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    dyn: DynType,
  ): Place {
    const self = this.holder(f, e.object);
    const held = this.readValue(self);
    const table = this.dynTable(held, dyn);
    const of = this.host.tables.typing.rec(dyn).of;
    const fields = this.host.tables.typing.rec(of).fields;
    const i = fields.findIndex((x) => x.name === e.name);
    if (table === undefined || i < 0)
      return this.unsupported("comptime.unsupportedReading", e, [e.name]);
    return {
      kind: "place",
      of: "accessor",
      self,
      name: e.name,
      getter: table.fields[i as usize],
      setter: table.setters?.[i as usize],
      through: fields[i as usize]!.type,
      at: span(e),
    };
  }

  // A field read through a Dyn, as the type its interface declares.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private readThrough(this: Mut<this>, p: Place): Value {
    if (p.of !== "accessor") return undefined;
    if (p.getter !== undefined) {
      const v = this.call(p.getter, [], copyPlace(p.self), p.at);
      const gives = this.host.tables.arenas.instanceOf(p.getter).returns;
      return retag(this.host.tables.typing, v, gives, p.through);
    }
    const self = this.readValue(p.self);
    if (!isRecord(self)) return undefined;
    const keeps = this.host.tables.typing.field(self.type, p.name)?.type;
    const v = copyValue(self.fields.get(p.name));
    return retag(this.host.tables.typing, v, keeps, p.through);
  }

  // A field written through a Dyn: as the type its setter takes, or the one the value keeps. One
  // given by a getter alone can't be, which is only known once the Dyn holds the value.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private writeThrough(this: Mut<this>, p: Place, v: Value): void {
    if (p.of !== "accessor") return;
    if (p.setter !== undefined) {
      if (!this.host.ensureChecked(p.setter))
        throw stopped(
          "comptime.stillChecking",
          [this.body(p.setter).name],
          span(p.at),
        );
      const params = this.body(p.setter).params.slice(0, 1);
      const local = this.host.tables.arenas
        .instanceOf(p.setter)
        .locals.get(params[0]!)!;
      const takes = this.host.tables.arenas.localOf(local).type;
      const given = retag(this.host.tables.typing, v, p.through, takes);
      this.call(p.setter, [given], copyPlace(p.self), p.at);
      return;
    }
    const self = this.readValue(p.self);
    if (!isRecord(self)) return;
    if (p.getter !== undefined)
      this.panic(
        `cannot set '${p.name}' through a Dyn: '${this.host.tables.typing.show(self.type)}' gives it with a getter alone`,
        p.at,
      );
    const keeps = this.host.tables.typing.field(self.type, p.name)?.type;
    if (keeps === undefined)
      this.panic(
        `cannot set '${p.name}' through a Dyn: '${this.host.tables.typing.show(self.type)}' leaves it out`,
        p.at,
      );
    const given = retag(this.host.tables.typing, v, p.through, keeps);
    const at = this.extend(p.self, { kind: "field", name: p.name });
    this.write(at, given);
  }

  // Writes what an operator made of what a place held, in the union's member `tag` it was held as.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private rewrite(
    this: Mut<this>,
    p: Ref<Place>,
    v: Value,
    tag: Type | undefined,
  ): void {
    if (tag === undefined) {
      this.write(p, v);
      return;
    }
    const type = this.host.tables.typing.plainOf(tag);
    this.write(p, { kind: "member", type, value: v });
  }

  // A value without a union's tag, read through a `Mut`'s place.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private unwrap(this: Mut<this>, v: Value): Value {
    if (isPlace(v)) {
      const read = this.read(v);
      return this.unwrap(read);
    }
    return isMember(v) ? this.unwrap(v.value) : v;
  }

  // An expression's value without its union's tag, for what takes it as one member's type. What
  // only passes a value on takes `expr`, whose tag tells apart members holding the same value, as
  // an instance and a Dyn it is boxed in do.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private valueOf(this: Mut<this>, f: usize, e: Ref<Expr>): Value {
    const v = this.expr(f, e);
    return this.unwrap(v);
  }

  // What a place holds, without its union's tag.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private readValue(this: Mut<this>, p: Ref<Place>): Value {
    const v = this.read(p);
    return this.unwrap(v);
  }

  private typeOf(f: usize, e: Ref<Expr>): Type {
    return this.metType(f, e)!;
  }

  // The type `expr` gives an expression's value as: the one it meets, or its own where it meets
  // none.
  private metType(f: usize, e: Ref<Expr>): Type | undefined {
    return this.inst(f).coercions.get(e) ?? this.inst(f).types.get(e);
  }

  // The type an expression has where it is written, whatever type it then meets: what an operator
  // works in, as `-3` and `1 - 4` are integers in an `i64 | null`. A reference's is what it refers to.
  private ownType(f: usize, e: Ref<Expr>): Type {
    const own = this.inst(f).types.get(e)!;
    return deref(this.host.tables.typing, own) ?? own;
  }

  // An instance's comparison through its class's `equals`, or nothing for other records.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private equals<S extends Span>(
    this: Mut<this>,
    a: Ref<Record>,
    b: Ref<Record>,
    at: Ref<S>,
  ): boolean | undefined {
    if (this.host.tables.typing.kindOf(a.type) !== "class") return undefined;
    const method = this.host.tables.equalities.get(a.type as ClassType);
    if (method === undefined) return undefined;
    const self = this.temp(this.frames.length - 1, copyValue(a));
    return this.call(method, [copyValue(b)], self, at) === true;
  }

  // Which member of its union a value is: its tag, or else the type it is written as, a literal
  // standing for its base type.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private memberType(
    this: Mut<this>,
    v: Ref<Value>,
    t: Type | undefined,
  ): Type | undefined {
    if (isPlace(v)) {
      const read = this.read(v);
      return this.memberType(read, t);
    }
    if (isMember(v)) return this.memberType(v.value, v.type);
    const own = deref(this.host.tables.typing, t);
    if (own === undefined || typeof own === "string") return own;
    const kind = this.host.tables.typing.kindOf(own);
    if (kind === "union")
      return memberOf(this.host.tables.typing, v, own as UnionType);
    if (kind === "literal")
      return this.host.tables.typing.baseOf(own as LiteralType);
    return own;
  }

  // A value of type `t` as a string, written as the member of its union it is.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private shown(this: Mut<this>, v: Value, t: Type): string {
    const own = this.memberType(v, t);
    return display(
      this.unwrap(v),
      own !== undefined ? this.host.tables.typing.lower(own) : undefined,
    );
  }

  // Whether a value of type `from` is one of a union's members `kept`, a literal among them by its tag.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private among(
    this: Mut<this>,
    v: Ref<Value>,
    from: Type | undefined,
    kept: Ref<Type[]>,
  ): boolean {
    if (isMember(v) && listed(this.host.tables.typing, kept, v.type))
      return true;
    const own = this.memberType(v, from);
    return own !== undefined && listed(this.host.tables.typing, kept, own);
  }

  // `===` on two values of the types they are written as: a union compares its member, then the
  // value it holds. Instances of a class with an `equals` compare through it when `at` is given,
  // as they do at run time. `floats` is how it takes floats.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private equal<S extends Span>(
    this: Mut<this>,
    a: Ref<Value>,
    ta: Type | undefined,
    b: Ref<Value>,
    tb: Type | undefined,
    at: Ref<S> | undefined,
    floats: FloatEquality,
  ): boolean {
    const ma = this.memberType(a, ta);
    const mb = this.memberType(b, tb);
    // A literal stands for its base type: members of two enums that share a value are equal, as
    // they are at run time.
    if (ma !== undefined && mb !== undefined) {
      const pa = this.host.tables.typing.plainOf(ma);
      const pb = this.host.tables.typing.plainOf(mb);
      // Numbers of the different kinds Fish has are equal by value, as JavaScript's one kind is.
      if (pa !== pb && isNumeric(pa) && isNumeric(pb))
        return sameNumber(
          this.unwrap(copyValue(a)),
          this.unwrap(copyValue(b)),
          floats,
        );
      // Two types of objects or arrays may hold equal values; any others are never equal.
      if (pa !== pb && !(this.structural(pa) && this.structural(pb)))
        return false;
    }
    return this.same(a, ma ?? mb, b, mb ?? ma, at, floats);
  }

  // Whether a type is an object's, a tuple's or an array's, told by its parts and not its name.
  private structural(this: Mut<this>, t: Type): boolean {
    const kind = kindOf(
      this.host.tables.typing,
      this.host.tables.typing.unfold(t),
    );
    return kind === "object" || kind === "array" || kind === "fixed";
  }

  // Two values no longer in a union: primitives by value, and variants, objects and arrays part
  // by part, each part as the type it is declared.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private same<S extends Span>(
    this: Mut<this>,
    x: Ref<Value>,
    tx: Type | undefined,
    y: Ref<Value>,
    ty: Type | undefined,
    at: Ref<S> | undefined,
    floats: FloatEquality,
  ): boolean {
    if (stackEnd() < this.floor)
      throw stopped(
        "comptime.stack",
        [`${this.depth}`],
        at !== undefined ? span(at) : { start: 0 as usize, end: 0 as usize },
      );
    if (isPlace(x)) {
      const read = this.read(x);
      return this.same(read, tx, y, ty, at, floats);
    }
    if (isMember(x)) return this.same(x.value, tx, y, ty, at, floats);
    if (isPlace(y)) {
      const read = this.read(y);
      return this.same(x, tx, read, ty, at, floats);
    }
    if (isMember(y)) return this.same(x, tx, y.value, ty, at, floats);
    const a: Ref<Value> = x;
    const b: Ref<Value> = y;
    if (isVariant(a) && isVariant(b)) {
      if (a.type !== b.type || a.args.length !== b.args.length) return false;
      const r = this.host.tables.typing.rec(a.type);
      let declared: Type[] = [];
      if (r.kind === "variant") for (const f of r.fields) declared.push(f.type);
      for (let i: usize = 0; i < a.args.length; i++) {
        const t = i < declared.length ? declared[i]! : undefined;
        if (!this.equal(a.args[i]!, t, b.args[i]!, t, at, floats)) return false;
      }
      return true;
    }
    if (isRecord(a) && isRecord(b)) {
      const written = at === undefined ? undefined : this.equals(a, b, at);
      if (written !== undefined) return written;
      let names: string[] = [];
      for (const [k] of a.fields) names.push(k);
      for (const [k] of b.fields) if (!a.fields.has(k)) names.push(k);
      for (const k of names) {
        const t = this.fieldTypeAs(a, tx, k);
        const u = this.fieldTypeAs(b, ty, k);
        const p: Value = t === "null" ? null : (a.fields.get(k) ?? null);
        const q: Value = u === "null" ? null : (b.fields.get(k) ?? null);
        if (!this.equal(p, t, q, u, at, floats)) return false;
      }
      return true;
    }
    if (isItems(a) && isItems(b)) {
      if (a.items.length !== b.items.length) return false;
      const t = this.elementAs(tx);
      const u = this.elementAs(ty);
      for (let i: usize = 0; i < a.items.length; i++) {
        if (!this.equal(a.items[i]!, t, b.items[i]!, u, at, floats))
          return false;
      }
      return true;
    }
    if (isPointer(a) && isPointer(b)) return samePointer(a, b);
    if (typeof a === "number" && typeof b === "number")
      return equalFloats(a, b, floats);
    return samePrimitive(a, b);
  }

  // A record's field type as `type` declares it, "null" where that object type has none or the
  // record lacks the field.
  private fieldTypeAs(
    this: Mut<this>,
    v: Ref<Record>,
    type: Type | undefined,
    name: string,
  ): Type | undefined {
    const whole =
      type === undefined ? undefined : this.host.tables.typing.unfold(type);
    const held =
      whole === undefined || typeof whole === "string" ? v.type : whole;
    const field = this.host.tables.typing.field(held, name);
    if (
      field === undefined &&
      kindOf(this.host.tables.typing, held) === "object"
    )
      return "null";
    if (!v.fields.has(name)) return "null";
    return field === undefined ? undefined : field.type;
  }

  private elementAs(this: Mut<this>, type: Type | undefined): Type | undefined {
    return elementOf(
      this.host.tables.typing,
      type === undefined ? undefined : this.host.tables.typing.unfold(type),
    );
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  call<S extends Span>(
    this: Mut<this>,
    callee: InstanceId,
    args: Value[],
    self: Place | undefined,
    at: Ref<S>,
  ): Value {
    const start = this.body(callee).start;
    // std's own functions are left out of a trace, though program code they call back is kept.
    if (
      !this.tracing ||
      start >= STD_BASE ||
      stdModuleAt(this.host.tables.files, start) !== undefined
    )
      return this.invoke(callee, args, self, at);
    let shown: string[] = [];
    for (const x of args) shown.push(inspected(x, true));
    const symbol = this.host.tables.arenas.instanceOf(callee).symbol;
    const name = undigested(symbol);
    const entry = traceEnter(
      "call",
      [name, this.body(callee).name],
      traceAt(this.host.tables.files, at.start),
      shown,
    );
    try {
      const v = this.invoke(callee, args, self, at);
      traceExit(entry, inspected(v, true));
      return v;
    } catch (e) {
      traceExit(entry, undefined);
      throw e;
    }
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private invoke<S extends Span>(
    this: Mut<this>,
    callee: InstanceId,
    args: Value[],
    self: Place | undefined,
    at: Ref<S>,
  ): Value {
    const deepest = this.host.tables.session.comptimeDepth ?? DEPTH;
    if (++this.depth > deepest)
      throw stopped("comptime.depth", [`${deepest}`], span(at));
    try {
      // std's own name for it: one another file of the program declares too is linked as `name-fsh2`.
      const named = this.body(callee).name.replace(/-fsh\d+$/, "");
      // std's prelude asks for a query type's fields through a stub of its own, as it imports nothing.
      const reading =
        stdModuleAt(this.host.tables.files, this.body(callee).start) ===
          "std:comptime" ||
        (named === "__queryFields" && this.body(callee).start >= STD_BASE);
      if (reading && named === "declarationOf")
        return this.declaration(callee, args, at);
      if (reading)
        return named === "readText" || named === "readBytes"
          ? this.readFile(named, args, at)
          : this.reflect(callee, named, at);
      if (this.programMode) {
        const hooked = this.programStdCall(callee, named, args, at);
        if (hooked.handled) return hooked.value;
      }
      const body = this.body(callee);
      const name = body.name;
      // An Error made while compiling has no frames of the program to record.
      if (
        (name === "__stackCapture" || name === "__stackCaptureFrom") &&
        body.start >= STD_BASE
      )
        return { kind: "array", items: [] };
      if (name === "__stackShort" && body.start >= STD_BASE) return false;
      const crypto =
        RANDOM.has(named) &&
        stdModuleAt(this.host.tables.files, body.start) === "std:crypto";
      const isAsync = body.async === true;
      const generator = body.generator === true;
      const foreign = body.foreign === true;
      const rust = body.rust !== undefined;
      const js = body.js !== undefined ? body.js.module : undefined;
      if (crypto) this.random("comptime.randomCrypto", at, [named]);
      if (isAsync && !this.programMode)
        this.refuse("comptime.refusedAsync", at);
      if (foreign)
        this.refuse(rust ? "comptime.refusedRust" : "comptime.refusedC", at, [
          name,
        ]);
      if (js !== undefined)
        this.refuse("comptime.refusedPackage", at, [name, js]);
      if (!this.host.ensureChecked(callee))
        throw stopped("comptime.stillChecking", [name], span(at));
      this.host.tables.ranWhileCompiling.add(callee);
      if (this.deps !== undefined) this.deps!.callees.add(callee);
      const broken = this.claimed(callee, args);
      if (
        !this.host.forceTreeWalker &&
        !generator &&
        !isAsync &&
        self === undefined &&
        broken === undefined &&
        !this.checkingUnsafe &&
        argsFitBytecode(args)
      ) {
        const chunk = getOrCompileBytecode(this.host.tables, callee);
        if (chunk !== undefined) {
          const limit =
            this.limit ?? this.host.tables.session.comptimeSteps ?? STEPS;
          const curSteps = this.steps;
          const curFloor = this.floor;
          const curDepth = this.depth;
          const out = executeBytecode(
            this,
            chunk,
            args,
            curSteps,
            limit,
            curFloor,
            curDepth,
            deepest,
          );
          this.steps = out.steps;
          const res = out.result;
          if (res.kind === "return") return res.value;
          if (res.kind === "throw")
            throw new Thrown(res.value, { start: res.start, end: res.end });
          if (res.kind === "panic")
            throw new Stop(
              res.message,
              { start: res.start, end: res.end },
              true,
              res.assertion,
            );
          if (res.kind === "stop")
            throw stopped(res.key, res.args, {
              start: res.start,
              end: res.end,
            });
          if (res.kind === "exited")
            throw exitedStop(res.exitCode, { start: res.start, end: res.end });
          throw res.error;
        }
      }
      const by: Loop[] = generator ? this.reader(callee, at) : [];
      this.serials++;
      let frame: Frame = {
        instance: callee,
        locals: new Map<LocalId, Value>(),
        temps: new Map<usize, Value>(),
        self,
        generator,
        by,
        ended: [],
        yields: [],
        serial: this.serials,
      };
      let given = args;
      const params = this.body(callee).params.clone();
      const instance = this.host.tables.arenas.instanceOf(callee);
      for (let i: usize = 0; i < params.length; i++) {
        const v: Value = given.length > 0 ? (given.shift() ?? null) : null;
        frame.locals.set(instance.locals.get(params[i]!)!, v);
      }
      // The body runs as a cached shared copy, as checking another function may move the arena.
      const code = cacheBody(
        this.cachedBodies,
        callee,
        statementsOf(
          this.host.tables.arenas,
          this.host.tables.arenas.instanceOf(callee),
        ),
      );
      const f = this.enter(frame);
      // ponytail: a generator no loop reads where it is called runs to its end, and its call gives
      // every value it yielded; a lazy one, resumed per value, if comptime needs endless ones kept.
      let items: Value[] = [];
      try {
        try {
          this.statements(f, code.stmts);
        } catch (e) {
          // A loop that has left goes by what its body left by, however the `finally` blocks end, but
          // for an error they throw where the body threw none.
          const out: Ref<Jump[]> = this.frames[f]!.ended;
          const left =
            out.length > 0 &&
            !(e instanceof Stop) &&
            !(e instanceof CompileError) &&
            !(
              e instanceof Thrown &&
              !out[0]!.left.some((x) => x instanceof Thrown)
            );
          // A generator's `return` ends what it yields.
          if (!left && !(e instanceof Return)) throw e;
          if (!generator && broken === undefined) throw e;
        }
        const ends = this.frames[f]!.ended.pop();
        if (ends !== undefined) throw ends;
        for (const x of this.frames[f]!.yields) items.push(copyValue(x));
      } finally {
        this.frames.pop();
      }
      if (broken !== undefined) this.panic(broken, at);
      const returned: Value = generator ? { kind: "array", items } : undefined;
      return isAsync && this.programMode
        ? this.makePromise(true, returned, span(at))
        : returned;
    } catch (e) {
      if (e instanceof Return)
        return this.body(callee).async === true && this.programMode
          ? this.makePromise(true, e.value, span(at))
          : e.value;
      if (e instanceof Thrown) {
        if (this.body(callee).async === true && this.programMode)
          return this.makePromise(false, e.value, span(e.at));
        e.raised = false;
      }
      if (e instanceof Stop || e instanceof Thrown) {
        const name = this.body(callee).name;
        this.unwound.push({ name, start: at.start, end: at.end });
      }
      throw e;
    } finally {
      this.depth--;
    }
  }

  // What is wrong if an `asserts c` function returns, or nothing where `c` is true.
  private claimed(callee: InstanceId, args: Ref<Value[]>): string | undefined {
    const body = this.body(callee);
    const says = this.body(callee).returnType === undefined ? undefined : this.body(callee).returnType.clone();
    if (says?.kind !== "predicate" || !says.asserts || says.type !== undefined)
      return undefined;
    const at = body.params.findIndex(
      (p) => p.pattern.kind === "ident" && p.pattern.name === says.name,
    );
    if (at < 0 || at >= (args.length as i64)) return undefined;
    const given: Ref<Value> = args[at as usize]!;
    if (given === true) return undefined;
    return `the assertion function '${body.name}' returned, but '${says.name}' is false`;
  }

  // The arguments of a call: a `Mut` parameter takes its argument's place, the rest values.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private args(
    this: Mut<this>,
    f: usize,
    callee: InstanceId,
    list: Ref<Expr[]>,
  ): Value[] {
    // What gathers a generator's values into an array reads it to its end at once.
    const body = this.body(callee);
    const whole = body.name === "array collect";
    return list.map((a) =>
      whole ? this.readWhole(f, a, []) : this.expr(f, a),
    );
  }

  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private statements(this: Mut<this>, f: usize, list: Ref<Stmt[]>): void {
    // Each comptime call nests these frames, so the commonest statements run here, apart from
    // `statement`'s large one, to nest as deep as the stack allows.
    for (const s of list) {
      if (s.kind === "expr") {
        this.step(s);
        this.expr(f, s.expr);
      } else if (s.kind === "return") {
        this.step(s);
        throw new Return(
          s.value !== undefined ? this.expr(f, s.value) : undefined,
        );
      } else if (s.kind === "if" && s.cond.kind !== "matchesPattern") {
        this.step(s);
        if (this.valueOf(f, s.cond) === true) this.statements(f, s.then);
        else if (s.else !== undefined) this.statements(f, s.else);
      } else if (s.kind === "let") {
        this.step(s);
        this.declare(f, s);
      } else if (s.kind === "block") {
        this.step(s);
        this.statements(f, s.body);
      } else this.statement(f, s);
    }
  }

  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private declare(
    this: Mut<this>,
    f: usize,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
  ): void {
    // The checker gives a declaration one name, its local keyed by the statement.
    const local = this.inst(f).locals.get(s);
    if (local === undefined || s.declarations.length !== 1)
      return this.unsupported("comptime.unsupportedDestructuring", s);
    const v =
      s.declarations[0]!.init !== undefined
        ? this.expr(f, s.declarations[0]!.init!)
        : undefined;
    this.frames[f]!.locals.set(local, v);
  }

  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private statement(this: Mut<this>, f: usize, s: Ref<Stmt>): void {
    this.step(s);
    switch (s.kind) {
      case "expr":
        this.expr(f, s.expr);
        return;
      case "let":
        this.declare(f, s);
        return;
      case "return":
        throw new Return(
          s.value !== undefined ? this.expr(f, s.value) : undefined,
        );
      case "if":
        if (
          s.cond.kind === "matchesPattern" &&
          bindings(s.cond.pattern).length > 0
        ) {
          const subject = this.expr(f, s.cond.expr);
          if (this.tests(f, s.cond.pattern, subject)) {
            this.bind(f, s.cond.pattern, subject);
            this.statements(f, s.then);
          } else if (s.else !== undefined) this.statements(f, s.else);
          return;
        }
        if (this.valueOf(f, s.cond) === true) this.statements(f, s.then);
        else if (s.else !== undefined) this.statements(f, s.else);
        return;
      case "block":
        this.statements(f, s.body);
        return;
      case "comptime": {
        const outer = this.inConst;
        this.inConst = 0;
        try {
          this.statements(f, s.body);
        } finally {
          this.inConst = outer;
        }
        return;
      }
      case "unsafe":
        if (!this.checkingUnsafe)
          return this.refuse("comptime.refusedUnsafe", s);
        this.statements(f, s.body);
        return;
      case "while":
        while (this.valueOf(f, s.cond) === true)
          if (!this.loopBody(f, s.id, s.body)) break;
        return;
      case "doWhile":
        do if (!this.loopBody(f, s.id, s.body)) break;
        while (this.valueOf(f, s.cond) === true);
        return;
      case "for":
        if (s.init !== undefined) this.statement(f, s.init);
        while (s.test === undefined || this.valueOf(f, s.test) === true) {
          this.step(s);
          if (!this.loopBody(f, s.id, s.body)) break;
          if (s.update !== undefined && s.update.kind === "sequence")
            for (const part of s.update.exprs) this.expr(f, part);
          else if (s.update !== undefined) this.expr(f, s.update);
        }
        return;
      case "forOf": {
        const local = this.inst(f).locals.getById(s.left.id)!;
        if (s.mutable === true) {
          this.eachLent(f, s, local);
          return;
        }
        if (this.generates(f, s.right)) {
          this.eachYielded(f, s, s.right, local);
          return;
        }
        const over = this.valueOf(f, s.right);
        // The items may be the very array a constant holds, so each is copied, not taken.
        const items = this.iterated(over, s.right);
        for (let i: usize = 0; i < items.length; i++) {
          this.frames[f]!.locals.set(local, copyValue(items[i]));
          if (!this.loopBody(f, s.id, s.body)) break;
        }
        return;
      }
      case "switch":
        this.switched(f, s);
        return;
      case "break":
      case "continue":
        throw new Jump(this.inst(f).jumps.get(s)!.id, s.kind === "continue");
      case "labeled":
        try {
          this.statement(f, s.body);
        } catch (e) {
          if (!(e instanceof Jump) || e.target !== s.id) throw e;
        }
        return;
      case "throw": {
        const thrown = new Thrown(this.expr(f, s.value), span(s));
        throw this.raised(f, s.id, thrown);
      }
      case "try":
        this.attempt(f, s);
        return;
      case "empty":
      case "debugger":
        return;
      default:
        return this.unsupported("comptime.unsupportedStatement", s, [s.kind]);
    }
  }

  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private switched(
    this: Mut<this>,
    f: usize,
    s: Ref<Extract<Stmt, { kind: "switch" }>>,
  ): void {
    const v = this.expr(f, s.discriminant);
    const subject = this.metType(f, s.discriminant);
    let at: usize = s.cases.length;
    for (let i: usize = 0; i < s.cases.length && at === s.cases.length; i++) {
      if (s.cases[i]!.test === undefined) continue;
      const tested = this.expr(f, s.cases[i]!.test!);
      const testType = this.metType(f, s.cases[i]!.test!);
      if (
        this.equal<Span>(
          copyValue(v),
          subject,
          tested,
          testType,
          undefined,
          "eq",
        )
      )
        at = i;
    }
    for (let i: usize = 0; i < s.cases.length && at === s.cases.length; i++)
      if (s.cases[i]!.test === undefined) at = i;
    if (at === s.cases.length) return;
    try {
      for (let i = at; i < s.cases.length; i++)
        this.statements(f, s.cases[i]!.body);
    } catch (e) {
      if (!(e instanceof Jump) || e.target !== s.id) throw e;
    }
  }

  // A `try`: its catch takes a thrown error; its `finally` runs however the block is left, but
  // not for a panic, which skips both, as it does at run time.
  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private attempt(
    this: Mut<this>,
    f: usize,
    s: Ref<Extract<Stmt, { kind: "try" }>>,
  ): void {
    let left: Failure | undefined = undefined;
    try {
      this.statements(f, s.block);
    } catch (e) {
      const failed = e as Failure;
      if (failed instanceof Thrown && s.handler !== undefined) {
        this.unwound = [];
        const local =
          s.param !== undefined ? this.inst(f).locals.get(s) : undefined;
        if (local !== undefined)
          this.frames[f]!.locals.set(local, failed.value);
        try {
          this.statements(f, s.handler);
        } catch (again) {
          left = again as Failure;
        }
      } else left = failed;
    }
    // A panic skips the `finally`, as it does at run time, and so does an error compiling.
    if (left instanceof Stop || left instanceof CompileError) throw left;
    const over = left instanceof Jump && left.closes > 0 && left.again;
    if (s.finalizer !== undefined && !over) this.statements(f, s.finalizer);
    if (left !== undefined) throw left;
  }

  // `for (const x of mut xs)`: `x` is each element's place, which the body changes the array through.
  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private eachLent(
    this: Mut<this>,
    f: usize,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    local: LocalId,
  ): void {
    const array = this.holder(f, s.right);
    const length = this.outlined(array);
    if (typeof length !== "bigint")
      return this.unsupported("comptime.unsupportedLoopingOverThis", s.right);
    // The array is borrowed while the loop runs, so its length stays.
    for (let i = 0n; i < length; i++) {
      const at = this.extend(array, { kind: "element", index: i });
      this.frames[f]!.locals.set(local, at);
      if (!this.loopBody(f, s.id, s.body)) break;
    }
  }

  // Whether an expression calls a generator, whichever way a conditional in it goes.
  private generates(f: usize, e: Ref<Expr>): boolean {
    if (e.kind === "conditional")
      return this.generates(f, e.then) && this.generates(f, e.else);
    const made = e.kind === "call" ? this.calledAt(f, e) : undefined;
    return made !== undefined && this.body(made).generator === true;
  }

  // `for (const x of g())`: the generator runs, and each value it yields runs the loop's body, so
  // what either changes or throws comes in the order it does at run time.
  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private eachYielded(
    this: Mut<this>,
    f: usize,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    right: Ref<Expr>,
    local: LocalId,
  ): void {
    if (right.kind === "conditional") {
      if (this.valueOf(f, right.cond) === true)
        this.eachYielded(f, s, right.then, local);
      else this.eachYielded(f, s, right.else, local);
      return;
    }
    if (s.kind !== "forOf") return;
    const body = cloneStmts(s.body);
    const next = this.serials;
    try {
      this.readWhole(f, right, [{ frame: f, id: s.id, body, local }]);
    } catch (e) {
      if (!(e instanceof Jump) || e.closes <= next) throw e;
      const left = e.left.pop();
      if (left !== undefined) throw left;
    }
  }

  // The value of an expression that is read to its end where it is, by a loop when `by` holds one.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private readWhole(
    this: Mut<this>,
    f: usize,
    e: Ref<Expr>,
    by: Loop[],
  ): Value {
    const outer = this.readings.length;
    this.readings.push({ start: e.start, end: e.end, by });
    try {
      return this.valueOf(f, e);
    } finally {
      while (this.readings.length > outer) this.readings.pop();
    }
  }

  // The loop reading a generator's call, if one does. One kept to be read later has run by then,
  // so it is refused if that could show: if it changes what it was lent, or throws.
  /** @throws {Stop} */
  private reader<S extends Span>(
    this: Mut<this>,
    callee: InstanceId,
    at: Ref<S>,
  ): Loop[] {
    const last = this.readings.length;
    if (
      last > 0 &&
      this.readings[last - 1]!.start === at.start &&
      this.readings[last - 1]!.end === at.end
    )
      return this.readings.pop()!.by;
    const body = this.body(callee);
    const instance = this.host.tables.arenas.instanceOf(callee);
    const shows =
      this.host.tables.typing.generatorThrows(instance.returns) !== undefined ||
      body.self?.mutable === true ||
      body.params.some((p) => {
        const local = instance.locals.get(p)!;
        return this.host.tables.typing.holdsMut(
          this.host.tables.arenas.localOf(local).type,
        );
      });
    if (shows) return this.unsupported("comptime.unsupportedKeptGenerator", at);
    return [];
  }

  // Gives a generator's value to the loop reading it, or keeps it.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private yielded(this: Mut<this>, f: usize, v: Value): void {
    const serial = this.frames[f]!.serial;
    if (this.frames[f]!.ended.length > 0) throw new Jump(0, true, serial);
    const by = this.frames[f]!.by.pop();
    if (by === undefined) {
      this.frames[f]!.yields.push(v);
      return;
    }
    this.frames[by.frame]!.locals.set(by.local, copyValue(v));
    let on = false;
    let failed: Failure | undefined = undefined;
    try {
      on = this.loopBody(by.frame, by.id, by.body);
    } catch (e) {
      failed = e as Failure;
    }
    this.frames[f]!.by.push(by);
    if (failed instanceof Stop || failed instanceof CompileError) throw failed;
    if (on) return;
    // The generator ends where it is, its `finally` blocks run, as its `return()` ends it.
    let ends = new Jump(0, false, serial);
    if (failed !== undefined) ends.left.push(failed);
    this.frames[f]!.ended.push(ends);
    throw new Jump(0, false, serial);
  }

  // Runs a loop's body once: false when a `break` leaves the loop.
  /** @throws {CompileError | Jump | Return | Stop | Thrown} */
  private loopBody(
    this: Mut<this>,
    f: usize,
    target: usize,
    body: Ref<Stmt[]>,
  ): boolean {
    try {
      this.statements(f, body);
      return true;
    } catch (e) {
      if (e instanceof Jump && e.target === target) return e.again;
      throw e;
    }
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  expr(this: Mut<this>, f: usize, e: Ref<Expr>): Value {
    const v = this.link(f, e);
    return isShort(v) ? this.typed(f, e, null) : v;
  }

  // An expression's value; a member or call in an optional chain that met an empty Option
  // gives short(), which ends the chain as an empty Option.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private link(
    this: Mut<this>,
    f: usize,
    e: Ref<Expr>,
    keep = false,
    lent = false,
  ): Value | Short {
    this.step(e);
    // A place lent to a `Mut`: the place itself, which reads and writes go through.
    const [own, target] = [
      this.inst(f).types.get(e),
      this.inst(f).coercions.get(e) ?? this.inst(f).types.get(e),
    ];
    const lends = mutable(this.host.tables.typing, target) && own !== "null";
    if (lends && !mutable(this.host.tables.typing, own) && namesPlace(e))
      return this.place(f, e);
    // A call skips `raw`, whose frame is large, for the same reason as in `statements`.
    const v =
      this.inst(f).raises.getById(e.id) !== undefined
        ? this.raising(f, e)
        : e.kind === "call"
          ? this.callExpr(f, e, this.inst(f).types.get(e) ?? "void")
          : this.raw(f, e);
    if (e.kind === "call" && this.inst(f).predicates?.has(e) === true)
      this.guarded(f, e, isShort(v) ? undefined : typeof v !== "boolean" || v);
    if (isShort(v) || (keep && isPlace(v))) return v;
    // Changing the copy a cast gave here would lose what may reach a place at run time.
    if (lends && !isPlace(v) && castsPlace(e))
      return this.unsupported("comptime.unsupportedChangingThis", e);
    // A fixed array is copied where it is read, as it is at run time, so writing the copy leaves
    // the place it came from as it was. One only read from, by an index or its length, isn't.
    const held = deref(this.host.tables.typing, own);
    const copied =
      !lent &&
      held !== undefined &&
      typeof held !== "string" &&
      this.host.tables.typing.kindOf(held) === "fixed";
    return this.typed(f, e, copied && !isPlace(v) ? copyValue(v) : v);
  }

  // An expression that may throw, apart from `link`, whose frame every expression on the stack takes.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private raising(this: Mut<this>, f: usize, e: Ref<Expr>): Value | Short {
    try {
      return e.kind === "call"
        ? this.callExpr(f, e, this.inst(f).types.get(e) ?? "void")
        : this.raw(f, e);
    } catch (failed) {
      throw failed instanceof Thrown ? this.raised(f, e.id, failed) : failed;
    }
  }

  // An error leaving the expression or `throw` with the id `at`, wrapped by its class's static
  // `from` where the function throws that instead.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private raised(this: Mut<this>, f: usize, at: usize, e: Thrown): Thrown {
    if (e.raised) return e;
    const found = this.inst(f).raises.getById(at);
    if (found === undefined) return e;
    e.raised = true;
    const from = found.from;
    const param = found.param;
    const via = found.via;
    if (via === undefined) return e;
    const taken = retag(this.host.tables.typing, e.value, from, param);
    const thrownAt = span(e.at);
    e.value = this.call(via, [taken], undefined, thrownAt);
    return e;
  }

  // `x as B & Range<1, 100>` and the like: x made its base, then checked, as it is at run time.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private refined(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): Value {
    const held = this.expr(f, e.expr);
    const from = this.host.tables.typing.lower(
      this.inst(f).coercions.get(e.expr) ?? this.typeOf(f, e.expr),
    );
    // Once the instance is lowered, only its spelled type still names the refinement.
    const to = deref(
      this.host.tables.typing,
      this.inst(f).spelled?.get(e) ?? this.inst(f).types.get(e),
    )!;
    const b = this.host.tables.typing.rec(
      to as Exclude<Type, string> as BrandType,
    );
    // A union gives only the member held as the base: a number converted first could pass a check
    // its own value fails.
    if (
      kindOf(this.host.tables.typing, from) === "union" &&
      this.memberType(held, from) !== b.base
    )
      this.panic(
        `'as ${this.host.tables.typing.show(to)}' failed: union held another member`,
        e,
      );
    const bare = this.unwrap(held);
    const v = this.convert(bare, b.base, e);
    if (
      (typeof v === "bigint" ||
        typeof v === "number" ||
        typeof v === "string") &&
      !refinementHolds(b.refine!, v)
    )
      this.panic(
        `'as ${this.host.tables.typing.show(to)}' failed: the value is not ${refinementWants(b.refine!, b.base)}`,
        e,
      );
    return v;
  }

  // A value a cast finds to be one of a type's literals, by its value alone.
  /** @throws {Stop} */
  private valuedAs(
    this: Mut<this>,
    v: Ref<Value>,
    to: Type,
    e: Ref<Expr>,
  ): Value {
    const literal = literalOfValue(this.host.tables.typing, v, to);
    if (literal === undefined) {
      const shown = this.host.tables.typing.show(to);
      this.panic(`'as ${shown}' failed: union held another member`, e);
    }
    const value = this.host.tables.typing.recLiteral(literal!).value;
    return retag(this.host.tables.typing, value, literal, to);
  }

  // Checks a type predicate's answer against the argument it narrows, as running code does.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private guarded(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    answer: boolean | undefined,
  ): void {
    if (answer === undefined) return;
    const n: Narrowing = { ...this.inst(f).predicates!.get(e)! };
    if (answer ? !n.yes : !n.no) return;
    if (n.receiver !== undefined) {
      if (n.receiver.holds === answer) return;
      // Known from the types alone, and the code after it was checked as code that never runs.
      this.lied(f, e, n, n.receiver.place, n.receiver.held, answer);
    }
    const arg: Ref<Expr> | undefined =
      n.index < e.args.length ? e.args[n.index]! : undefined;
    if (arg === undefined || (arg.kind !== "ident" && arg.kind !== "member"))
      return;
    if (this.inst(f).consumes.has(arg.id)) return;
    const local =
      arg.kind === "ident" ? this.inst(f).locals.get(arg) : undefined;
    if (local !== undefined && !this.frames[f]!.locals.has(local)) return;
    const own =
      local !== undefined
        ? this.host.tables.arenas.localOf(local).type
        : this.inst(f).types.get(arg)!;
    const read = this.raw(f, arg);
    if (isShort(read)) return;
    const v = isPlace(read) ? this.read(read) : read;
    const held = misjudged(this.host.tables.typing, v, own, n, answer);
    if (held !== undefined) this.lied(f, e, n, placeName(arg), held, answer);
    if (
      !answer ||
      (n.converts !== true &&
        !(n.exact === true && holdsUnknown(this.host.tables.typing, own)))
    )
      return;
    const kind = inexact(this.host.tables.typing, v, own, n);
    if (kind === undefined) return;
    const name = this.body(this.calledAt(f, e)!).name.clone();
    const shown = this.host.tables.typing.show(n.type);
    this.panic(
      `the type predicate '${name}' said '${placeName(arg)}' is '${shown}', but the number it holds has no exact '${shown}', as it is a '${kind}'`,
      e,
    );
  }

  /** @throws {Stop} */
  private lied(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    n: Ref<Narrowing>,
    place: string,
    held: string,
    answer: boolean,
  ): never {
    const name = this.body(this.calledAt(f, e)!).name.clone();
    const shown = n.said ?? this.host.tables.typing.show(n.type);
    const is = answer ? "is" : "is not";
    this.panic(
      `the type predicate '${name}' said '${place}' ${is} '${shown}', but it holds a '${held}'`,
      e,
    );
  }

  // A value as the type it meets: a `Mut` stays a place, anything else reads through one; a float
  // where a literal meets one; a union's value tagged with the member its type says, in fields and
  // Converts a number held inside an unknown/union to `t`, panicking when a bigint has no exact float.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private turnedChecked(
    this: Mut<this>,
    v: Ref<Value>,
    t: Type | undefined,
    at: Span,
  ): Value {
    if (
      isMember(v) &&
      t !== undefined &&
      kindOf(this.host.tables.typing, t) !== "literal"
    ) {
      const inner = payload(v);
      const kind = this.host.tables.typing.lower(t);
      if (typeof inner === "bigint" && isFloat(kind)) {
        const near = fit(toFloat(inner), kind);
        if (near - near !== 0 || bigOf(near) !== inner)
          this.panic(
            `the number has no exact '${this.host.tables.typing.show(kind)}'`,
            at,
          );
        return near;
      }
    }
    return turned(this.host.tables.typing, v, t);
  }

  // elements too; a member out of its union where a check narrowed it.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private typed(this: Mut<this>, f: usize, e: Ref<Expr>, value: Value): Value {
    const own = this.inst(f).types.get(e);
    const target = this.inst(f).coercions.get(e) ?? own;
    if (isPlace(value) && mutable(this.host.tables.typing, target))
      return value;
    const read = isPlace(value) ? this.read(value) : value;
    const held =
      this.inst(f).dyns?.has(e) === true ? this.boxed(f, e, read) : read;
    const to = deref(this.host.tables.typing, target);
    const given = this.turnedChecked(held, to, { start: e.start, end: e.end });
    if (given !== undefined) return given;
    const from = deref(this.host.tables.typing, own);
    // It enters a union as the kind it is read as.
    const v =
      this.turnedChecked(held, from, { start: e.start, end: e.end }) ?? held;
    const x = floatIn(v);
    if (x !== undefined && to !== undefined && !isFloat(to)) {
      const literal = literalOfFloat(this.host.tables.typing, x, to);
      if (literal !== undefined) {
        const value = this.host.tables.typing.recLiteral(literal).value;
        return retag(this.host.tables.typing, value, literal, to);
      }
    }
    if (
      (e.kind === "ident" || e.kind === "member") &&
      noLiteralOf(this.host.tables.typing, v, to)
    ) {
      const shown = this.host.tables.typing.show(to!);
      this.panic(
        `a type predicate said a value is '${shown}', but it isn't`,
        e,
      );
    }
    // The check says which Dyn of a union a value is boxed into, as it fits no member as it is.
    const boxed = this.inst(f).boxedMembers?.get(e);
    if (boxed !== undefined)
      return { kind: "member", type: boxed, value: this.unwrap(v) };
    if (
      !isMember(v) &&
      kindOf(this.host.tables.typing, from) === "union" &&
      this.host.tables.typing.optionRef(from) === undefined
    ) {
      const member = soleMember(this.host.tables.typing, v, from as UnionType);
      if (member === undefined) {
        // A number whose place needs no tag may be read, after a type predicate, as another kind.
        const n = numberFor(
          this.host.tables.typing,
          v,
          typeof v === "bigint" ? "i64" : "f64",
          from as UnionType,
        );
        if (n !== undefined) return retag(this.host.tables.typing, n, from, to);
        return this.unsupported("comptime.unsupportedExpression", e, [
          expressionKind(e.kind),
        ]);
      }
      const held: Value = {
        kind: "member",
        type: member,
        value: v === undefined ? null : v,
      };
      return retag(this.host.tables.typing, held, from, to);
    }
    return retag(this.host.tables.typing, v, from, to);
  }

  // A value put in a Dyn at `e`: held as the type it is boxed as, whose table is kept to run the
  // accessors the Dyn reaches.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private boxed(this: Mut<this>, f: usize, e: Ref<Expr>, value: Value): Value {
    const found = this.inst(f).dyns?.get(e);
    const table = found === undefined ? undefined : found.clone();
    const into =
      this.inst(f).boxedMembers?.get(e) ?? this.inst(f).coercions.get(e);
    const own = deref(this.host.tables.typing, this.inst(f).types.get(e));
    let v = this.unwrap(value);
    if (table === undefined || into === undefined || !isRecord(v)) return v;
    if (own === undefined || !isDyn(this.host.tables.typing, into)) return v;
    const held = this.host.tables.typing.lower(own);
    const kind = this.host.tables.typing.kindOf(held);
    if (kind === "object" || kind === "class")
      v.type = held as ObjectType | ClassType;
    const key = dynKey(this.host.tables.typing, v.type, into);
    this.host.tables.comptimeDyns.set(key, table);
    return v;
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private raw(this: Mut<this>, f: usize, e: Ref<Expr>): Value | Short {
    // A call giving nothing has no type recorded, since no value is void.
    const type = this.inst(f).types.get(e) ?? "void";
    // Those that recursion most often nests in, apart from `simple`'s large frame.
    switch (e.kind) {
      case "tagged":
        return this.quote(f, e);
      case "template":
        return this.template(f, e);
      case "conditional":
        return this.valueOf(f, e.cond) === true
          ? this.expr(f, e.then)
          : this.expr(f, e.else);
      case "unary":
        return this.unary(f, e);
      case "binary":
        return this.binary(f, e);
      case "assign":
        return this.assign(f, e);
      case "as":
        return this.cast(f, e, type);
      case "new":
        return this.construct(f, e, type);
      case "member":
        return this.member(f, e, type);
      case "index":
        return this.indexed(f, e, e.object, e.optional);
      case "call":
        return this.callExpr(f, e, type);
      case "match":
        return this.match(f, e);
      default:
        return this.simple(f, e, type);
    }
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private simple(
    this: Mut<this>,
    f: usize,
    e: Ref<Expr>,
    type: Type,
  ): Value | Short {
    switch (e.kind) {
      case "int":
        return isFloat(type) ? fit(toFloat(e.value), type) : e.value;
      case "float":
        return fit(e.value, type as "f32" | "f64");
      case "bigint":
        return e.value;
      // A regex is its compiled program, which comptime only hands on; its flags and pattern
      // stand for it, as \`flags/pattern\`.
      case "regex":
        return `${e.flags}/${e.pattern}`;
      case "bool":
        return e.value;
      case "string":
        return e.value;
      case "null":
        return null;
      case "ident": {
        const literal = literalValue(this.host.tables.typing, type);
        if (literal !== undefined && !this.inst(f).locals.has(e))
          return literal;
        const read = this.calledAt(f, e);
        if (read !== undefined && this.body(read).comptime === "const")
          return this.constant(read, e);
        const local = this.inst(f).locals.get(e);
        if (local === undefined && e.name === "undefined") return null;
        if (local === undefined || !this.frames[f]!.locals.has(local))
          throw stopped("comptime.runtimeValue", [e.name], span(e));
        return this.frames[f]!.locals.get(local);
      }
      case "this": {
        if (this.frames[f]!.self === undefined)
          return this.unsupported("comptime.unsupportedThis", e);
        const self = copyPlace(this.frames[f]!.self!);
        return this.read(self);
      }
      case "comptime": {
        const outer = this.inConst;
        this.inConst = 0;
        try {
          return this.expr(f, e.expr);
        } finally {
          this.inConst = outer;
        }
      }
      case "update": {
        const at = this.place(f, e.operand);
        const held = this.read(at);
        const tag = isMember(held) ? held.type : undefined;
        const old = numberOf(this.unwrap(held));
        const one: bigint | f64 = typeof old === "bigint" ? 1n : 1.0;
        const next = this.numeric(
          e.op === "++" ? "+" : "-",
          old,
          one,
          this.ownType(f, e.operand),
          e,
        );
        this.rewrite(at, copyValue(next), tag);
        return e.prefix ? next : old;
      }
      case "satisfies":
        return this.expr(f, e.expr);
      case "nonNull": {
        // An overload's body narrows the implementation's value to the signature's return type.
        if (e.narrows !== undefined) {
          const from = this.inst(f).types.get(e.expr);
          const held = this.expr(f, e.expr);
          if (from === type) return held;
          const kept =
            kindOf(this.host.tables.typing, type) === "union"
              ? membersOf(this.host.tables.typing, type)
              : [type];
          if (!this.among(held, from, kept))
            this.panic(
              "the implementation returned a value this overload signature doesn't declare",
              e,
            );
          return retag(this.host.tables.typing, held, from, type);
        }
        if (redundantBang(e)) return this.expr(f, e.expr);
        const v = this.expr(f, e.expr);
        if (this.isNull(v))
          this.panic("called `Option::unwrap()` on a `None` value", e);
        return v;
      }
      case "object": {
        let fields = new Map<string, Value>();
        for (const p of e.props) {
          if (p.kind === "property" && typeof p.key === "string") {
            const v = this.expr(f, p.value);
            const rawField =
              typeof type === "string"
                ? undefined
                : this.host.tables.typing.field(type, p.key)?.type;
            if (rawField !== undefined) {
              const fieldType = this.host.tables.typing.lower(rawField);
              const rawFrom = this.metType(f, p.value);
              const from =
                rawFrom === undefined
                  ? undefined
                  : this.host.tables.typing.lower(rawFrom);
              const to = deref(this.host.tables.typing, fieldType);
              const converted =
                this.turnedChecked(v, to, span(p.value)) ??
                retag(this.host.tables.typing, v, from, fieldType);
              fields.set(p.key, converted);
            } else fields.set(p.key, v);
          } else if (p.kind === "shorthand") {
            const local = this.inst(f).locals.get(p)!;
            if (!this.frames[f]!.locals.has(local))
              throw stopped("comptime.runtimeValue", [p.name], span(p));
            const raw = this.frames[f]!.locals.get(local);
            const rawField =
              typeof type === "string"
                ? undefined
                : this.host.tables.typing.field(type, p.name)?.type;
            const fieldType =
              rawField === undefined
                ? undefined
                : this.host.tables.typing.lower(rawField);
            const held =
              isPlace(raw) && !mutable(this.host.tables.typing, fieldType)
                ? this.read(raw)
                : raw;
            if (fieldType !== undefined) {
              const from = this.host.tables.typing.lower(
                this.host.tables.arenas.localOf(local).type,
              );
              const to = deref(this.host.tables.typing, fieldType);
              const converted =
                this.turnedChecked(held, to, span(p)) ??
                retag(this.host.tables.typing, held, from, fieldType);
              fields.set(p.name, converted);
            } else fields.set(p.name, held);
          } else return this.unsupported("comptime.unsupportedThisProperty", p);
        }
        return { kind: "record", type: type as ObjectType, fields };
      }
      case "array": {
        let items: Value[] = [];
        for (const x of e.elements) {
          if (x === undefined)
            return this.unsupported("comptime.unsupportedHoleInArray", e);
          if (x.kind === "spread") {
            const spread = this.valueOf(f, x.value);
            const parts = this.iterated(spread, x);
            const from = this.typeOf(f, x.value);
            for (const v of this.gathered(parts, from, type))
              items.push(cloned(this.host.tables, v));
          } else items.push(this.expr(f, x));
        }
        return { kind: "array", items };
      }
      case "matchesPattern":
        const tested = this.expr(f, e.expr);
        return this.tests(f, e.pattern, tested);
      case "throw": {
        const thrown = new Thrown(this.expr(f, e.value), span(e));
        throw this.raised(f, e.id, thrown);
      }
      // A `yield` adds to what the generator's call gives; nothing is sent back in.
      case "yield": {
        if (!this.frames[f]!.generator)
          return this.unsupported("comptime.unsupportedYieldHere", e);
        const v = e.value === undefined ? undefined : this.expr(f, e.value);
        if (!e.delegate) {
          this.yielded(f, v);
          return undefined;
        }
        const items = this.iterated(v, e);
        for (const x of items) this.yielded(f, copyValue(x));
        return undefined;
      }
      // A pipe over a place was rewritten to its body; any other binds its value to `%`, a
      // local the checker keys by the pipe, for its body to read.
      case "pipe": {
        const local = this.inst(f).locals.get(e);
        if (local === undefined)
          return this.unsupported("comptime.unsupportedPipe", e);
        const topic = this.expr(f, e.value);
        this.frames[f]!.locals.set(local, topic);
        return this.expr(f, e.body);
      }
      case "unsafe":
        if (!this.checkingUnsafe)
          return this.refuse("comptime.refusedUnsafe", e);
        return this.expr(f, e.expr);
      default:
        return this.unsupported("comptime.unsupportedExpression", e, [
          expressionKind(e.kind),
        ]);
    }
  }

  // A quote's value: its tree as records of the Ast types, each splice its hole's value.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private quote(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "tagged" }>>,
  ): Value {
    const types = this.host.tables.quotes.get(e);
    if (types === undefined)
      return this.unsupported("comptime.unsupportedThisTaggedTemplate", e);
    const asType = e.tag.kind === "ident" && e.tag.name === "quoteType";
    const q = quoted(this.host.tables, e, asType);
    let values: Value[] = [];
    let holeTypes: (Type | undefined)[] = [];
    for (const x of q.holes) {
      values.push(this.expr(f, x));
      holeTypes.push(this.inst(f).types.get(x));
    }
    // A quote spliced in shares its bindings with this one, and a name it leaves free means
    // this one's binding of it; what this one leaves free, a quote around it may bind.
    let scope = new Map<string, string>();
    let spans = new Set<string>();
    for (const v of values) {
      for (const part of quotesIn(v)) {
        const bound = this.quoteEntry(this.host.tables.quoteScopes, part);
        if (bound !== undefined) for (const [k, x] of bound) scope.set(k, x);
        const made = this.quoteEntry(this.host.tables.quotedSpans, part);
        if (made !== undefined) for (const x of made) spans.add(x);
      }
    }
    spans.add(`${e.start}:${e.end}`);
    let free: Free = new Map<string, string>();
    let frees: (Free | undefined)[] = [];
    let within: Set<string>[] = [];
    for (const v of values) {
      let inner: Free = new Map<string, string>();
      let leaves = false;
      let made = new Set<string>();
      for (const part of quotesIn(v)) {
        const q = quoteOf(part);
        const own =
          q === undefined ? undefined : this.host.tables.quoteFrees.get(q);
        if (own !== undefined) {
          leaves = true;
          for (const [k, x] of own) inner.set(k, x);
        }
        const spans =
          q === undefined ? undefined : this.host.tables.quotedSpans.get(q);
        if (spans !== undefined) for (const x of spans) made.add(x);
      }
      frees.push(leaves ? inner : undefined);
      within.push(made);
    }
    let made: Value;
    try {
      made = built<Value, AstValues>(
        this.host.tables,
        q,
        types,
        span(e),
        new AstValues(values, holeTypes, frees, within, e),
        scope,
        free,
      );
    } catch (err) {
      if (err instanceof CompileError && err.code === "E1101")
        throw err.key !== ""
          ? stopped(err.key, err.args, span(e))
          : new Stop(err.message, span(e), false);
      throw err;
    }
    if (!quotable(made)) return made;
    const at = nextId(this.host.tables.quoteValues);
    made = withQuote(made, at);
    this.host.tables.quoteScopes.set(at, scope);
    this.host.tables.quoteFrees.set(at, free);
    this.host.tables.quotedSpans.set(at, spans);
    return made;
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private template(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "template" }>>,
  ): Value {
    let text = e.quasis.length > 0 ? e.quasis[0]! : "";
    for (let i: usize = 0; i < e.exprs.length; i++) {
      const shown = this.expr(f, e.exprs[i]!);
      const after = i + 1 < e.quasis.length ? e.quasis[i + 1]! : "";
      const part = this.shown(shown, this.typeOf(f, e.exprs[i]!));
      text = this.joined(text, part + after, e);
    }
    return text;
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private cast(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    written: Type,
  ): Value {
    if (this.inst(f).refinedAs?.has(e) === true) return this.refined(f, e);
    // Where a value is lent, the check records a reference to the type written.
    const type = deref(this.host.tables.typing, written)!;
    // A union of numbers is converted from whichever it holds.
    if (this.host.tables.numericAs.has(e)) {
      const held = this.valueOf(f, e.expr);
      return this.convert(held, type, e);
    }
    const from = this.host.tables.typing.lower(
      this.inst(f).coercions.get(e.expr) ?? this.typeOf(f, e.expr),
    );
    if (
      typeof from !== "string" &&
      this.host.tables.typing.kindOf(from) === "union" &&
      from !== type &&
      !this.host.tables.typing.fits(from, type)
    ) {
      const held = this.expr(f, e.expr);
      const kept =
        kindOf(this.host.tables.typing, type) === "union"
          ? membersOf(this.host.tables.typing, type)
          : [type];
      const own = isMember(held) ? held.type : this.memberType(held, from);
      if (
        !this.among(held, from, kept) &&
        (own === undefined || !this.host.tables.typing.fits(own, type))
      ) {
        const number = this.host.tables.typing.numberIn(type);
        if (
          own === undefined ||
          number === undefined ||
          !this.host.tables.typing.castsTo(own, number)
        )
          return this.valuedAs(held, type, e);
        const bare = this.unwrap(held);
        const made = this.convert(bare, number, e);
        return number === type
          ? made
          : retag(this.host.tables.typing, made, number, type);
      }
      return retag(this.host.tables.typing, held, from, type);
    }
    const held = this.expr(f, e.expr);
    // Lent to a `Mut`, a choice between places gives the one it chose.
    const target = this.inst(f).coercions.get(e) ?? written;
    if (isPlace(held) && mutable(this.host.tables.typing, target)) return held;
    if (
      kindOf(this.host.tables.typing, type) === "union" &&
      (isMember(held) || this.host.tables.typing.fits(from, type))
    )
      return retag(this.host.tables.typing, held, from, type);
    const converted = this.unwrap(held);
    // A brand beside literals of its base is held as that base, told from them by its value.
    if (
      (typeof from === "string"
        ? isNumeric(from) || from === "string"
        : false) &&
      hasLiterals(this.host.tables.typing, type)
    )
      return this.valuedAs(converted, type, e);
    if (
      this.checkingUnsafe &&
      (isPointer(converted) ||
        kindOf(this.host.tables.typing, type) === "pointer")
    )
      return this.pointerCast(converted, from, type, e);
    return this.convert(converted, type, e);
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private indexed(
    this: Mut<this>,
    f: usize,
    e: Ref<Expr>,
    of: Ref<Expr>,
    optional: boolean,
  ): Value | Short {
    const object = this.link(f, of, false, true);
    if (isShort(object)) return short();
    if (optional && this.isNull(object)) return short();
    const made = !isPlace(object);
    const at = this.place(f, e, object);
    const v = this.read(at);
    // The temporary holding the whole object is done with, though its frame keeps its place.
    if (made && at.of === "temp")
      this.frames[at.frame]!.temps.set(at.index, null);
    return v;
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private construct(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    type: Type,
  ): Value {
    if (this.host.tables.typing.disposable(type))
      throw stopped("comptime.disposable", [], span(e));
    const kind = kindOf(this.host.tables.typing, type);
    let which: string | undefined = undefined;
    let isSet = false;
    if (typeof type !== "string") {
      const r = this.host.tables.typing.rec(type);
      if (r.kind === "interior") which = r.which;
      if (r.kind === "map") isSet = r.set === true;
    }
    if (
      kind === "interior" &&
      which !== "Cell" &&
      e.args !== undefined &&
      e.args.length === 1
    )
      return { kind: "interior", value: this.expr(f, e.args[0]!) };
    if (kind === "map") {
      let made: Table = {
        kind: "map",
        type: type as MapType,
        entries: new Map(),
      };
      if (e.args !== undefined && e.args.length > 0) {
        const from = this.valueOf(f, e.args[0]!);
        if (from !== null && from !== undefined) {
          const items = this.iterated(from, e.args[0]!);
          for (let i: usize = 0; i < items.length; i++) {
            const item = copyValue(items[i]);
            if (isSet) this.put(made, item, undefined);
            else {
              const [k, v] = this.pair(item);
              this.put(made, k, v);
            }
          }
        }
      }
      return made;
    }
    if (kind !== "class") {
      const shown = this.host.tables.typing.show(type);
      return this.refuse("comptime.refusedNew", e, [shown]);
    }
    const ctor = this.calledAt(f, e)!;
    const classType = type as ClassType;
    let fields = new Map<string, Value>();
    const made: Value = { kind: "record", type: classType, fields };
    const self = this.temp(f, made);
    const args: Value[] =
      e.args !== undefined ? this.args(f, ctor, e.args) : [];
    this.call(ctor, args, copyPlace(self), e);
    return this.read(self);
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private member(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    type: Type,
  ): Value | Short {
    const newTarget = this.inst(f).newTargets?.get(e);
    if (typeof newTarget === "string") return newTarget;
    if (
      this.host.tables.maths.has(e) &&
      e.object.kind === "ident" &&
      e.object.name === "Math"
    ) {
      const c = mathConstant(e.name);
      if (c !== undefined) return c;
    }
    // An enum's member, as `Color.Red`, is known from its type alone.
    const literal = literalValue(this.host.tables.typing, type);
    if (literal !== undefined) return literal;
    const r =
      typeof type === "string" ? undefined : this.host.tables.typing.rec(type);
    if (r?.kind === "variant" && r.fields.length === 0 && enumName(e.object))
      return { kind: "variant", type: type as VariantType, args: [] };
    const getter = this.calledAt(f, e);
    if (getter !== undefined) {
      const self = this.receiver(f, e.object);
      if (isShort(self)) return short();
      if (e.optional && this.readValue(self) === null) return short();
      return this.call(getter, [], self, e);
    }
    const dyn = this.dynAt(f, e.object);
    if (dyn !== undefined) {
      const at = this.dynField(f, e, dyn);
      return this.read(at);
    }
    const linked = this.link(f, e.object, false, true);
    if (isShort(linked)) return short();
    const object = this.unwrap(linked);
    if (object === null && e.optional) return short();
    return this.memberValue(e, object);
  }

  // A member read from a value: a length, a size, or a field.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private memberValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    object: Value,
  ): Value {
    if (e.name === "length" && typeof object === "string")
      return BigInt(object.length);
    if (isItems(object) && e.name === "length")
      return BigInt(object.items.length);
    if (isTable(object) && e.name === "size")
      return BigInt(object.entries.size);
    if (
      isRecord(object) &&
      this.host.tables.typing.isTuple(object.type) &&
      e.name === "length"
    )
      return this.tupleLength(object);
    if (isRecord(object)) return object.fields.get(e.name);
    return this.unsupported("comptime.unsupportedReading", e, [e.name]);
  }

  // A tuple's length, as at run time: its required elements, up to the last optional one there,
  // then its rest.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private tupleLength(this: Mut<this>, t: Ref<Record>): bigint {
    const type = t.type as ObjectType;
    const count = this.host.tables.typing.elementsOf(type).length;
    let length = this.host.tables.typing.rec(type).required ?? count;
    for (let i = length; i < count; i++)
      if (this.unwrap(t.fields.get(String(i))) !== null) length = i + 1;
    const rest = t.fields.get("...");
    return BigInt(
      length +
        (isItems(rest) ? rest.items.length : 0) +
        this.host.tables.typing.tailOf(type).length,
    );
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private callExpr(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: Type,
  ): Value | Short {
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "console"
    ) {
      if (!this.printing && this.inConst > 0)
        this.refuse("comptime.refusedPrint", e, [callee.name]);
      if (this.folding)
        this.refuse("comptime.refusedNamed", e, [`console.${callee.name}`]);
      // Printed while compiling, a line is a note at the call, as the build reports a warning.
      if (!this.printing) {
        let parts: string[] = [];
        for (const a of e.args) {
          const v = this.valueOf(f, a);
          if (this.host.tables.spreadArgs.has(a) && isItems(v))
            for (const x of v.items) parts.push(inspected(x, false));
          else parts.push(inspected(v, false));
        }
        const noteMsg = parts.join(" ");
        this.host.tables.comptimeNotes.push(
          new CompileError(NOTE, noteMsg, e.start, e.end),
        );
        if (this.deps !== undefined)
          this.deps!.notes.push({ message: noteMsg, start: e.start, end: e.end });
        return undefined;
      }
      let line: [Value, Type][] = [];
      for (const a of e.args) {
        // The checker types no string literal it prints, since codegen folds it into the format.
        const t: Type = a.kind === "string" ? "string" : this.typeOf(f, a);
        const v = this.expr(f, a);
        // A spread prints each element as a value of its own.
        if (this.host.tables.spreadArgs.has(a) && isItems(v)) {
          const lowered = this.host.tables.typing.lower(t) as ArrayType;
          const element = this.host.tables.typing.rec(lowered).element;
          for (const x of v.items) line.push([copyValue(x), element]);
        } else line.push([copyValue(v), t]);
      }
      if (this.programMode) {
        let copy: [Value, Type][] = [];
        for (const [v, t] of line) copy.push([copyValue(v), t]);
        const stream: "stdout" | "stderr" =
          callee.name === "error" || callee.name === "warn"
            ? "stderr"
            : "stdout";
        this.output.push({
          stream,
          args: copy,
        });
      }
      this.printed.push(line);
      return undefined;
    }
    if (this.host.tables.clocks.has(e)) {
      const clock = this.host.tables.clocks.get(e)!;
      if (this.programMode) {
        if (clock === "Math.random") return Math.random();
        if (clock === "Date.now") return BigInt(Date.now());
        if (clock === "performance.now") return performance.now();
      }
      if (clock === "Math.random") this.random("comptime.randomMath", e);
    }
    if (this.host.tables.maths.has(e) && callee.kind === "member")
      return this.mathCall(f, callee.name, e, type);
    if (this.host.tables.parses.has(e))
      return this.parseCall(f, this.host.tables.parses.get(e)!, e);
    if (this.host.tables.jsonCalls.has(e)) {
      const which = this.host.tables.jsonCalls.get(e)!;
      return which === "stringify"
        ? this.jsonStringifyCall(f, e)
        : this.jsonParseCall(f, e, type);
    }
    // A data-carrying enum's member, as `Shape.Circle(2)`.
    const r =
      typeof type === "string" ? undefined : this.host.tables.typing.rec(type);
    if (
      r?.kind === "variant" &&
      callee.kind === "member" &&
      enumName(callee.object)
    ) {
      return {
        kind: "variant",
        type: type as VariantType,
        args: e.args.map((a) => this.expr(f, a)),
      };
    }
    const dbgText = this.host.tables.dbgTexts.get(e);
    if (dbgText !== undefined) return `${dbgText} =`;
    if (this.host.tables.asserts.has(e)) {
      if (this.expr(f, e.args[0]!) === true) return undefined;
      const said =
        e.args.length > 1
          ? display(this.valueOf(f, e.args[1]!), undefined)
          : `assertion failed: ${this.host.tables.asserts.get(e) ?? ""}`;
      throw new Stop(said, span(e), true, true);
    }
    const said = this.host.tables.panics.get(e);
    if (said !== undefined) {
      const message =
        e.args.length > 0
          ? display(this.valueOf(f, e.args[0]!), undefined)
          : said === ""
            ? "explicit panic"
            : said;
      throw new Stop(
        e.args.length > 0 && said !== "" ? `${said}: ${message}` : message,
        span(e),
        true,
        true,
      );
    }
    // `FixedArray.filled<T, N>(v)`: N copies of `v`.
    if (this.host.tables.fixedFills.has(e) && r?.kind === "fixed") {
      const fill = this.expr(f, e.args[0]!);
      let items: Value[] = [];
      for (let i: usize = 0; i < r.size; i++) items.push(copyValue(fill));
      return { kind: "array", items };
    }
    const target = this.calledAt(f, e);
    if (
      this.checkingUnsafe &&
      target === undefined &&
      callee.kind === "ident" &&
      (callee.name === "ptrOf" || callee.name === "mutPtrOf")
    )
      return this.pointerTo(f, e.args[0]!, type);
    if (
      this.checkingUnsafe &&
      target === undefined &&
      callee.kind === "ident" &&
      callee.name === "nullPtr"
    )
      return this.nullPointer(type);
    if (
      target === undefined &&
      callee.kind === "ident" &&
      (callee.name === "uninitialized" ||
        callee.name === "uninitializedArray" ||
        callee.name === "assumeInitialized" ||
        callee.name === "dataPtr" ||
        callee.name === "mutDataPtr") &&
      !this.inst(f).types.has(callee)
    )
      return this.unsupported("comptime.unsupportedCalling", e, [callee.name]);
    if (
      this.checkingUnsafe &&
      target === undefined &&
      callee.kind === "ident" &&
      (callee.name === "volatileRead" || callee.name === "volatileWrite") &&
      !this.inst(f).types.has(callee)
    ) {
      const held = this.expr(f, e.args[0]!);
      if (isShort(held)) return held;
      if (!isPointer(held))
        return this.unsupported("comptime.unsupportedCalling", e, [
          callee.name,
        ]);
      if (callee.name === "volatileRead") {
        const at = this.followed(held, e);
        return copyValue(this.readValue(at));
      }
      const v = this.expr(f, e.args[1]!);
      if (isShort(v)) return v;
      const at = this.followed(held, e);
      this.write(at, copyValue(v));
      return undefined;
    }
    if (
      this.checkingUnsafe &&
      target === undefined &&
      callee.kind === "ident" &&
      callee.name === "atomicFence" &&
      !this.inst(f).types.has(callee)
    )
      return undefined;
    if (
      target === undefined &&
      callee.kind === "ident" &&
      callee.name === "asm" &&
      !this.inst(f).types.has(callee)
    )
      return this.refuse("comptime.refusedUnsafe", e);
    if (
      this.checkingUnsafe &&
      target === undefined &&
      callee.kind === "ident" &&
      (callee.name === "atomicLoad" ||
        callee.name === "atomicStore" ||
        callee.name === "atomicSwap" ||
        callee.name === "atomicExchange") &&
      !this.inst(f).types.has(callee)
    ) {
      const held = this.expr(f, e.args[0]!);
      if (isShort(held)) return held;
      if (!isPointer(held))
        return this.unsupported("comptime.unsupportedCalling", e, [
          callee.name,
        ]);
      if (callee.name === "atomicLoad") {
        const at = this.followed(held, e);
        return copyValue(this.readValue(at));
      }
      const v = this.expr(f, e.args[1]!);
      if (isShort(v)) return v;
      const at = this.followed(held, e);
      const old =
        callee.name === "atomicStore"
          ? undefined
          : copyValue(this.readValue(at));
      this.write(at, copyValue(v));
      return old;
    }
    if (
      target !== undefined &&
      (callee.kind === "super" ||
        (callee.kind === "member" && callee.object.kind === "super"))
    ) {
      const args = this.args(f, target, e.args);
      const self =
        this.frames[f]!.self === undefined
          ? undefined
          : this.taken(f, target, copyPlace(this.frames[f]!.self!));
      return this.call(target, args, self, e);
    }
    if (
      target !== undefined &&
      callee.kind === "member" &&
      this.body(target).self !== undefined
    ) {
      const self = this.receiver(f, callee.object);
      if (isShort(self)) return short();
      if ((callee.optional || e.optional) && this.readValue(self) === null)
        return short();
      const own = this.taken(f, target, self);
      const args = this.args(f, target, e.args);
      return this.call(target, args, own, e);
    }
    if (this.host.tables.bitCalls.has(e)) {
      const name = this.host.tables.bitCalls.get(e)!;
      const rotate = name === "rotateLeft" || name === "rotateRight";
      const method =
        callee.kind === "member" && e.args.length === (rotate ? 1 : 0);
      const targetExpr: Ref<Expr> =
        callee.kind === "member" && e.args.length === (rotate ? 1 : 0)
          ? callee.object
          : e.args[0]!;
      const x = bigOfValue(this.valueOf(f, targetExpr));
      const integer = this.host.tables.typing.lower(
        this.typeOf(f, targetExpr),
      ) as Integer;
      const by = rotate
        ? bigOfValue(this.valueOf(f, method ? e.args[0]! : e.args[1]!))
        : 0n;
      return this.bitValue(name, x, by, integer);
    }
    if (this.host.tables.hintCalls.has(e)) {
      const name = this.host.tables.hintCalls.get(e)!;
      const cond = this.valueOf(f, e.args[0]!) as boolean;
      if (name === "assume") {
        if (!cond) this.panic("assumed condition was false", e);
        return undefined;
      }
      return cond;
    }
    if (target !== undefined) {
      const args = this.args(f, target, e.args);
      return this.call(target, args, undefined, e);
    }
    return this.builtinCall(f, e, type);
  }

  // A call of something built in, apart from the program's own calls, which nest.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private builtinCall(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: Type,
  ): Value | Short {
    const callee: Ref<Expr> = e.callee;
    if (
      this.programMode &&
      callee.kind === "ident" &&
      (callee.name === "fileReadSync" ||
        callee.name === "fileWriteSync" ||
        callee.name === "pathExists")
    ) {
      return this.programFsCall(f, callee.name, e);
    }
    if (
      callee.kind === "ident" &&
      (callee.name === "sizeOf" || callee.name === "alignOf") &&
      this.inst(f).types.has(callee)
    ) {
      const measured = this.host.tables.typing.lower(
        this.inst(f).types.get(callee)!,
      );
      if (this.deps !== undefined && typeof measured !== "string")
        this.deps!.uncacheable = true;
      const [size, align] = sizeOf(this.host.tables.typing, measured);
      return BigInt(callee.name === "sizeOf" ? size : align);
    }
    if (
      callee.kind === "ident" &&
      callee.name === "String" &&
      e.args.length === 1
    ) {
      const given = this.expr(f, e.args[0]!);
      return this.shown(given, this.typeOf(f, e.args[0]!));
    }
    // `String.fromCharCode` and `String.fromCodePoint`, their arguments gathered into one array.
    const built = this.host.tables.stringBuilds.get(e);
    if (built !== undefined) {
      const list = this.valueOf(f, e.args[0]!);
      let codes: f64[] = [];
      if (isItems(list))
        for (const x of list.items) codes.push(toFloat(bigOfValue(x)));
      let text = "";
      if (built === "units") {
        for (const c of codes) text += String.fromCharCode(c as u16);
        return text;
      }
      for (const c of codes)
        if (c > 0x10ffff) this.panic(`invalid code point ${c}`, e);
      for (const c of codes) text += String.fromCodePoint(c as u32);
      return text;
    }
    // A static call on something that isn't a value, like `TcpListener.bind`, is std's own.
    if (callee.kind === "member" && !this.inst(f).types.has(callee.object))
      return this.refuse("comptime.refusedNamed", e, [callee.name]);
    if (callee.kind === "member") {
      const self = this.receiver(f, callee.object);
      if (isShort(self)) return short();
      if (
        (callee.name === "push" ||
          callee.name === "set" ||
          callee.name === "add") &&
        !callee.optional &&
        !e.optional
      ) {
        const fast = this.mutateCollection(f, callee, self, e);
        if (fast.done) return fast.value;
      }
      let held = this.readValue(self);
      if (held === null && (callee.optional || e.optional)) return short();
      if (isPointer(held)) return this.pointerCall(f, callee.name, held, e);
      if (this.host.tables.integerCalls.has(e)) {
        const by =
          e.args.length > 0 ? bigOfValue(this.valueOf(f, e.args[0]!)) : 0n;
        const objectType = this.typeOf(f, callee.object);
        const integer = this.host.tables.typing.lower(objectType) as Integer;
        return this.integerValue(
          callee.name,
          bigOfValue(held),
          by,
          integer,
          type,
          e,
        );
      }
      const dyn = this.dynAt(f, callee.object);
      if (dyn !== undefined && this.host.tables.dynCalls.has(e))
        return this.unsupported("comptime.unsupportedCalling", e, [
          callee.name,
        ]);
      if (dyn !== undefined && callee.name === "clone") {
        const table = this.dynTable(held, dyn);
        if (table === undefined)
          return this.unsupported("comptime.unsupportedCalling", e, ["clone"]);
        if (table.clone === undefined)
          this.panic(
            "this Dyn's value can't be cloned: its type holds an Atomic, a Lock, a JoinHandle or something else changed or awaited in one place",
            e,
          );
        if (table.clone !== "copy") return this.call(table.clone, [], self, e);
      }
      if (callee.name === "clone") {
        let whole = this.read(self);
        while (isPlace(whole)) whole = this.read(whole);
        return cloned(this.host.tables, whole);
      }
      if (typeof held === "string") {
        // A regex is held as its text here, so a string method given one would read it as a string.
        for (const a of e.args)
          if (this.host.tables.typing.kindOf(this.typeOf(f, a)) === "regex")
            this.unsupported("comptime.unsupportedWithRegex", a, [callee.name]);
        let args: Value[] = [];
        for (const a of e.args) args.push(this.valueOf(f, a));
        return this.stringMethod(callee.name, held, args, e);
      }
      if (isItems(held)) {
        // Growing or shrinking may move the buffer, so the pointers taken into it dangle.
        if (
          callee.name === "push" &&
          this.host.tables.spreadArgs.has(e.args[0]!)
        ) {
          const gathered = this.valueOf(f, e.args[0]!);
          const from = this.typeOf(f, e.args[0]!);
          const into = this.typeOf(f, callee.object);
          if (isItems(gathered))
            for (const x of this.gathered(gathered.items, from, into))
              held.items.push(copyValue(x));
          held.storage = undefined;
          this.write(self, held, true);
          return undefined;
        }
        if (callee.name === "push") {
          held.items.push(this.expr(f, e.args[0]!));
          held.storage = undefined;
          this.write(self, held, true);
          return undefined;
        }
        if (callee.name === "pop") {
          const last = held.items.length > 0 ? held.items.pop() : null;
          held.storage = undefined;
          this.write(self, held, true);
          return last;
        }
      }
      if (isTable(held)) return this.tableMethod(f, callee.name, self, held, e);
      return this.unsupported("comptime.unsupportedCalling", e, [callee.name]);
    }
    const timer = this.host.tables.timerNames.get(e);
    const called =
      timer !== undefined
        ? timer
        : callee.kind === "ident"
          ? callee.name
          : undefined;
    return called !== undefined
      ? this.refuse("comptime.refusedNamed", e, [called])
      : this.refuse("comptime.refusedThisCall", e);
  }

  // Mutates an Array (`push`) or Map/Set (`set`/`add`) in place without cloning the collection.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private mutateCollection(
    this: Mut<this>,
    f: usize,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    self: Ref<Place>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): { done: boolean; value: Value } {
    const target = this.peekCollection(self);
    if (target === undefined) return { done: false, value: undefined };
    if (callee.name === "push" && target.kind === "items") {
      let added: Value[] = [];
      if (this.host.tables.spreadArgs.has(e.args[0]!)) {
        const gathered = this.valueOf(f, e.args[0]!);
        const from = this.typeOf(f, e.args[0]!);
        const into = this.typeOf(f, callee.object);
        if (isItems(gathered))
          for (const x of this.gathered(gathered.items, from, into))
            added.push(copyValue(x));
      } else added.push(this.expr(f, e.args[0]!));
      this.pushInPlace(target.place, added);
      return { done: true, value: undefined };
    }
    if (
      (callee.name === "set" || callee.name === "add") &&
      target.kind === "table" &&
      target.tableType !== undefined
    ) {
      let args: Value[] = [];
      for (const a of e.args) args.push(this.expr(f, a));
      const k: Value = args.shift();
      const v: Value = args.shift();
      const keyType = this.host.tables.typing.rec(target.tableType!).key;
      const name = this.keyName(k, keyType);
      const keyVal = this.keyValue(k);
      this.putInPlace(target.place, name, keyVal, v);
      return { done: true, value: copyPlace(self) };
    }
    return { done: false, value: undefined };
  }

  private peekOnce(this: Mut<this>, p: Ref<Place>): Peeked {
    let found: Peeked = { kind: "other" };
    if (p.of === "local")
      this.frames[p.frame]!.locals.update(p.local, (v: Mut<Value>) => {
        found = peekTarget(v, p.path, 0);
      });
    else if (p.of === "temp")
      this.frames[p.frame]!.temps.update(p.index, (v: Mut<Value>) => {
        found = peekTarget(v, p.path, 0);
      });
    return found;
  }

  // Resolves a place to a local/temp holding an Array or Map/Set without cloning it.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private peekCollection(
    this: Mut<this>,
    p: Ref<Place>,
  ):
    | { place: Place; kind: "items" | "table"; tableType: MapType | undefined }
    | undefined {
    let cur = copyPlace(p);
    while (cur.of === "local" || cur.of === "temp") {
      const found = this.peekOnce(cur);
      if (found.kind === "through") {
        let at = found.place;
        for (const step of found.rest) at = this.extend(at, copyStep(step));
        cur = at;
        continue;
      }
      if (found.kind === "items")
        return { place: cur, kind: "items", tableType: undefined };
      if (found.kind === "table")
        return { place: cur, kind: "table", tableType: found.tableType };
      return undefined;
    }
    return undefined;
  }

  private pushInPlace(this: Mut<this>, p: Ref<Place>, added: Value[]): void {
    if (p.of === "local")
      pushIn(this.frames[p.frame]!.locals, p.local, p.path, 0, added);
    else if (p.of === "temp")
      pushIn(this.frames[p.frame]!.temps, p.index, p.path, 0, added);
  }

  private putInPlace(
    this: Mut<this>,
    p: Ref<Place>,
    name: string,
    keyVal: Value,
    val: Value,
  ): void {
    if (p.of === "local")
      putEntryIn(
        this.frames[p.frame]!.locals,
        p.local,
        p.path,
        0,
        name,
        keyVal,
        val,
      );
    else if (p.of === "temp")
      putEntryIn(
        this.frames[p.frame]!.temps,
        p.index,
        p.path,
        0,
        name,
        keyVal,
        val,
      );
  }

  // A Map's or a Set's method, on the table `self` holds; `get` and the arrays of entries hand
  // out clones, as at run time, and `set` and `add` hand back the table's place, to chain.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private tableMethod(
    this: Mut<this>,
    f: usize,
    name: string,
    self: Place,
    table: Table,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): Value {
    let args: Value[] = [];
    for (const a of e.args) args.push(this.expr(f, a));
    const isSet = this.host.tables.typing.rec(table.type).set === true;
    const key = this.host.tables.typing.rec(table.type).key;
    let held = table;
    switch (name) {
      case "set":
      case "add": {
        const k: Value = args.shift();
        const v: Value = args.shift();
        this.put(held, k, v);
        this.write(self, held, true);
        return self;
      }
      case "get": {
        const found = held.entries.get(
          this.keyName(args.length > 0 ? args[0] : null, key),
        );
        return found !== undefined ? cloned(this.host.tables, found[1]) : null;
      }
      case "has":
        return held.entries.has(
          this.keyName(args.length > 0 ? args[0] : null, key),
        );
      case "delete": {
        const had = held.entries.delete(
          this.keyName(args.length > 0 ? args[0] : null, key),
        );
        this.write(self, held, true);
        return had;
      }
      case "clear":
        held.entries.clear();
        this.write(self, held, true);
        return undefined;
      case "keys":
      case "values":
      case "entries": {
        let listed = this.iterated(held, e);
        if (name === "entries" || isSet)
          return { kind: "array", items: listed };
        let items: Value[] = [];
        while (listed.length > 0) {
          const x: Value = listed.shift() ?? null;
          items.push(
            isRecord(x)
              ? copyValue(x.fields.get(name === "keys" ? "0" : "1"))
              : x,
          );
        }
        return { kind: "array", items };
      }
      default:
        return this.unsupported(
          isSet
            ? "comptime.unsupportedSetMethod"
            : "comptime.unsupportedMapMethod",
          e,
          [name],
        );
    }
  }

  // Puts a key and its value in a table: a key already there keeps its place, as JavaScript's does.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private put(this: Mut<this>, table: Mut<Table>, k: Value, v: Value) {
    const type = this.host.tables.typing.rec(table.type).key;
    const name = this.keyName(k, type);
    const was = table.entries.get(name);
    // As at run time, a float key of -0 is kept as 0.
    const key: Value = was !== undefined ? copyValue(was[0]) : this.keyValue(k);
    const entry: [Value, Value] = [key, v];
    table.entries.set(name, entry);
  }

  // A key as a table keeps it: as at run time, a float key of -0 is kept as 0.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private keyValue(this: Mut<this>, k: Value): Value {
    const v = this.unwrap(copyValue(k));
    return v === 0 ? 0 : k;
  }

  // The string a key of `type` is compared by, which for a float is SameValueZero's: `String` names
  // every NaN alike and -0 as 0.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private keyName(
    this: Mut<this>,
    k: Ref<Value>,
    type: Type | undefined,
  ): string {
    if (isPlace(k)) {
      const read = this.read(k);
      return this.keyName(read, type);
    }
    if (isMember(k)) return this.keyName(payload(k), k.type);
    const v = k;
    const member = this.memberType(v, type);
    const whole =
      member === undefined ? undefined : this.host.tables.typing.unfold(member);
    if (member !== whole && kindOf(this.host.tables.typing, whole) === "union")
      return this.keyName(v, whole);
    // A tuple or an instance is a key by its type and fields, and an enum's value by its member and
    // what it carries, each part led by its length so that no two keys run together. Numbers are
    // keys by value alone, whichever kind they are held as.
    if (isRecord(v)) {
      const held =
        whole === undefined || typeof whole === "string" ? v.type : whole;
      let parts: string[] = [];
      for (const [name, x] of v.fields) {
        const field = this.host.tables.typing.field(held, name);
        const t = field === undefined ? undefined : field.type;
        const named = this.keyName(x, t);
        parts.push(keyPart(name) + keyPart(named));
      }
      // A constructor may assign its fields in any order.
      parts.sort();
      return `r${held},${parts.join("")}`;
    }
    if (isVariant(v)) {
      const r = this.host.tables.typing.rec(v.type);
      let declared: Type[] = [];
      if (r.kind === "variant") for (const x of r.fields) declared.push(x.type);
      let parts = `v${v.type}`;
      for (let i: usize = 0; i < v.args.length; i++) {
        const t = i < declared.length ? declared[i]! : undefined;
        const named = this.keyName(v.args[i], t);
        parts += `,${keyPart(named)}`;
      }
      return parts;
    }
    if (isItems(v)) {
      const t = elementOf(this.host.tables.typing, whole);
      let parts = "a";
      for (const a of v.items) {
        const named = this.keyName(a, t);
        parts += keyPart(named);
      }
      return parts;
    }
    if (typeof v === "boolean") return `b${v}`;
    if (typeof v === "string") return `s${v}`;
    if (typeof v === "bigint") return `i${v.toString()}`;
    return typeof v === "number" ? `i${String(v)}` : "i";
  }

  // A Map's entry as the pair of its key and value.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private pair(this: Mut<this>, item: Value): [Value, Value] {
    const v = this.unwrap(item);
    if (isItems(v)) return [copyValue(v.items[0]), copyValue(v.items[1])];
    if (isRecord(v))
      return [copyValue(v.fields.get("0")), copyValue(v.fields.get("1"))];
    assert(false, "internal error: a Map's entry that isn't a pair");
    return [null, null];
  }

  // The items of a `from` as elements of an array of type `into`.
  private gathered(
    this: Mut<this>,
    items: Ref<Value[]>,
    from: Type,
    into: Type,
  ): Value[] {
    const was = elementOf(
      this.host.tables.typing,
      deref(this.host.tables.typing, from),
    );
    const to = elementOf(
      this.host.tables.typing,
      deref(this.host.tables.typing, into),
    );
    let out: Value[] = [];
    for (const x of items)
      out.push(
        was === undefined
          ? copyValue(x)
          : retag(this.host.tables.typing, copyValue(x), was, to),
      );
    return out;
  }

  // What looping over a value visits: a string's characters, an array's elements, a Set's
  // members, or a Map's entries as pairs of clones. A dictionary's entries come in the order
  // JavaScript gives an object's keys: integer keys first, from smallest.
  /** @throws {Stop} */
  private iterated<S extends Span>(
    this: Mut<this>,
    over: Value,
    at: Ref<S>,
  ): Value[] {
    if (typeof over === "string") {
      let chars: Value[] = [];
      for (const c of over) chars.push(c);
      return chars;
    }
    if (isItems(over)) return over.items;
    if (!isTable(over))
      return this.unsupported("comptime.unsupportedLoopingOverThis", at);
    const r = this.host.tables.typing.rec(over.type);
    const dict = r.dict === true;
    const isSet = r.set === true;
    const keyType = r.key;
    const valueType = r.value;
    let entries: [Value, Value][] = [];
    for (const entry of over.entries.values())
      entries.push([copyValue(entry[0]), copyValue(entry[1])]);
    if (dict) {
      // JavaScript's order of an object's keys: integer keys first, from smallest.
      let numbered: { at: f64; entry: [Value, Value] }[] = [];
      let rest: [Value, Value][] = [];
      while (entries.length > 0) {
        const entry = entries.shift()!;
        const index = integerKey(entry[0]);
        if (index !== undefined) numbered.push({ at: index, entry });
        else rest.push(entry);
      }
      numbered.sort((a, b) => a.at - b.at);
      while (numbered.length > 0) entries.push(numbered.shift()!.entry);
      while (rest.length > 0) entries.push(rest.shift()!);
    }
    let out: Value[] = [];
    if (isSet) {
      for (const entry of entries) out.push(cloned(this.host.tables, entry[0]));
      return out;
    }
    const tuple = this.host.tables.typing.tupleType([keyType, valueType]);
    for (const entry of entries) {
      let fields = new Map<string, Value>();
      fields.set("0", cloned(this.host.tables, entry[0]));
      fields.set("1", cloned(this.host.tables, entry[1]));
      out.push({ kind: "record", type: tuple, fields });
    }
    return out;
  }

  /** @throws {Stop} */
  private stringMethod<S extends Span>(
    this: Mut<this>,
    name: string,
    s: string,
    args: Ref<Value[]>,
    at: Ref<S>,
  ): Value {
    const more = args.length > 1;
    switch (name) {
      case "charCodeAt": {
        const i = bigArg(args, 0);
        if (i < 0n || i >= BigInt(s.length))
          this.panic(
            `index out of bounds: the len is ${s.length} but the index is ${i}`,
            at,
          );
        return BigInt(s.charCodeAt(toIndex(i)));
      }
      case "indexOf":
        return BigInt(
          more
            ? s.indexOf(textArg(args, 0), intArg(args, 1))
            : s.indexOf(textArg(args, 0)),
        );
      case "replaceAll":
        return s.replaceAll(textArg(args, 0), textArg(args, 1));
      case "concat": {
        let out = s;
        for (let i: usize = 0; i < args.length; i++)
          out = out + textArg(args, i);
        return out;
      }
      case "lastIndexOf":
        return BigInt(
          more
            ? s.lastIndexOf(textArg(args, 0), intArg(args, 1))
            : s.lastIndexOf(textArg(args, 0)),
        );
      case "at": {
        const c = s.at(intArg(args, 0));
        return c === undefined ? null : c;
      }
      case "charAt":
        return s.charAt(intArg(args, 0));
      case "codePointAt": {
        const point = s.codePointAt(intArg(args, 0) as usize);
        return point === undefined ? null : BigInt(point);
      }
      case "includes":
        return more
          ? s.includes(textArg(args, 0), intArg(args, 1))
          : s.includes(textArg(args, 0));
      case "startsWith":
        return more
          ? s.startsWith(textArg(args, 0), intArg(args, 1))
          : s.startsWith(textArg(args, 0));
      case "endsWith":
        return more
          ? s.endsWith(textArg(args, 0), intArg(args, 1))
          : s.endsWith(textArg(args, 0));
      case "split": {
        let items: Value[] = [];
        if (args.length === 0 || args[0] === null) items.push(s);
        else
          for (const part of more
            ? s.split(textArg(args, 0), intArg(args, 1) as usize)
            : s.split(textArg(args, 0)))
            items.push(part);
        return { kind: "array", items };
      }
      case "trim":
        return s.trim();
      case "trimStart":
        return s.trimStart();
      case "trimEnd":
        return s.trimEnd();
      case "toUpperCase":
        return s.toUpperCase();
      case "toLowerCase":
        return s.toLowerCase();
      case "localeCompare": {
        const t = textArg(args, 0);
        return s < t ? -1n : s > t ? 1n : 0n;
      }
      case "replace":
        return s.replace(textArg(args, 0), textArg(args, 1));
      case "padStart": {
        const width = Math.max(
          0,
          Math.min(intArg(args, 0), (LONGEST as i64) + 1),
        ) as usize;
        return this.joined(
          "",
          more ? s.padStart(width, textArg(args, 1)) : s.padStart(width),
          at,
        );
      }
      case "padEnd": {
        const width = Math.max(
          0,
          Math.min(intArg(args, 0), (LONGEST as i64) + 1),
        ) as usize;
        return this.joined(
          "",
          more ? s.padEnd(width, textArg(args, 1)) : s.padEnd(width),
          at,
        );
      }
      case "repeat": {
        const count = bigArg(args, 0);
        if (count < 0n)
          this.panic("Invalid count value: " + count.toString(), at);
        if (BigInt(s.length) * count > BigInt(LONGEST)) this.tooLong(at);
        return s.repeat(intArg(args, 0) as usize);
      }
      case "slice":
        return more
          ? s.slice(intArg(args, 0), intArg(args, 1))
          : s.slice(intArg(args, 0));
      case "substring":
        return more
          ? s.substring(intArg(args, 0), intArg(args, 1))
          : s.substring(intArg(args, 0));
      default:
        return this.unsupported("comptime.unsupportedStringMethod", at, [name]);
    }
  }

  /** @throws {Stop} */
  private tooLong<S extends Span>(this: Mut<this>, at: Ref<S>): never {
    throw stopped("comptime.longString", [grouped(LONGEST as i64)], span(at));
  }

  // Two strings joined, within the longest string comptime makes.
  /** @throws {Stop} */
  private joined<S extends Span>(
    this: Mut<this>,
    a: string,
    b: string,
    at: Ref<S>,
  ): string {
    if (a.length + b.length > LONGEST) this.tooLong(at);
    return a + b;
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private unary(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): Value {
    if (e.op === "await") {
      if (!this.programMode) this.refuse("comptime.refusedAwait", e);
      let awaited = this.expr(f, e.operand);
      while (isPlace(awaited)) awaited = this.read(awaited);
      return this.unwrapPromise(awaited, e);
    }
    if (e.op === "delete") {
      const whole =
        this.host.tables.typing.optionRef(this.inst(f).types.get(e.operand)) !==
        undefined;
      const at = this.place(f, e.operand, undefined, whole);
      this.write(at, null);
      return true;
    }
    let held = this.expr(f, e.operand);
    while (isPlace(held)) held = this.read(held);
    if (e.op === "typeof") {
      const from = this.typeOf(f, e.operand);
      const member =
        kindOf(this.host.tables.typing, from) === "union"
          ? memberOf(this.host.tables.typing, held, from as UnionType)
          : from;
      if (member === "bigint") return "bigint";
      return typeofValue(held);
    }
    const v = this.unwrap(held);
    const type = this.negatedIn(this.ownType(f, e));
    if (e.op === "!") return v !== true;
    if (type === "bigint")
      return e.op === "-"
        ? -bigOfValue(v)
        : e.op === "~"
          ? ~bigOfValue(v)
          : this.unsupported("comptime.unsupportedOperator", e, [e.op]);
    if (e.op === "+") return v;
    if (e.op === "-")
      return typeof v === "number"
        ? fit(-v, type)
        : this.checked(-bigOfValue(v), type as Integer, "negate", e);
    if (e.op === "~") return wrap(~bigOfValue(v), type as Integer);
    return this.unsupported("comptime.unsupportedOperator", e, [e.op]);
  }

  // The type a unary operator works in: a literal's base type, as for a union of literals, which
  // `as const` gives a negative literal.
  private negatedIn(this: Mut<this>, given: Type): Type {
    if (typeof given === "string") return given;
    const r = this.host.tables.typing.rec(given);
    if (r.kind === "literal")
      return this.host.tables.typing.baseOf(given as LiteralType);
    if (r.kind !== "union" || r.members.length === 0) return given;
    for (const m of r.members)
      if (kindOf(this.host.tables.typing, m) !== "literal") return given;
    return this.host.tables.typing.baseOf(r.members[0]! as LiteralType);
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private binary(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Value {
    const newTarget = this.inst(f).newTargets?.get(e);
    if (typeof newTarget === "boolean") return newTarget;
    if (e.op === "&&")
      return this.valueOf(f, e.left) === true ? this.expr(f, e.right) : false;
    if (e.op === "||")
      return this.valueOf(f, e.left) === true ? true : this.expr(f, e.right);
    if (e.op === "??") {
      const v = this.expr(f, e.left);
      return this.isNull(v) ? this.expr(f, e.right) : v;
    }
    if (e.op === "in") {
      // Told by the member or the type the value is held as: a record may carry its literal's own.
      const given = this.expr(f, e.right);
      const own = this.memberType(given, this.ownType(f, e.right));
      const tests = this.host.tables.keyTests.get(e);
      const said =
        tests === undefined || own === undefined
          ? undefined
          : tests.get(this.host.tables.typing.unboxed(own));
      if (said === "yes" || said === "no") return said === "yes";
      const v = this.unwrap(given);
      if (!isRecord(v)) return false;
      const key = e.left.kind === "string" ? e.left.value : "";
      const held = v.fields.get(key);
      return held !== undefined && !this.isNull(held);
    }
    if (e.op === "instanceof") {
      // Told by the member a value is held as, so an instance boxed in a Dyn is none.
      const v = this.expr(f, e.left);
      const held = this.memberType(v, this.ownType(f, e.left));
      const kind = this.host.tables.kindTests.get(e);
      if (kind !== undefined)
        return (
          held !== undefined && ofKind(this.host.tables.typing, held, kind)
        );
      return (
        held !== undefined &&
        this.host.tables.typing.isSubclass(
          this.host.tables.typing.unboxed(held),
          this.inst(f).types.get(e.right)!,
        )
      );
    }
    const a = this.expr(f, e.left);
    const b = this.expr(f, e.right);
    switch (e.op) {
      case "===":
      case "!==": {
        const same = this.equal(
          a,
          this.metType(f, e.left),
          b,
          this.metType(f, e.right),
          e,
          floatEquality(this.host.tables, e),
        );
        return same === (e.op === "===");
      }
      case "<":
      case "<=":
      case ">":
      case ">=": {
        const x = this.unwrap(a);
        const y = this.unwrap(b);
        return compared(e.op, x, y);
      }
    }
    if (
      e.op === "+" &&
      category(this.host.tables.typing, this.ownType(f, e)) === "string"
    ) {
      const left = this.shown(a, this.typeOf(f, e.left));
      const right = this.shown(b, this.typeOf(f, e.right));
      return this.joined(left, right, e);
    }
    const x = this.unwrap(a);
    const y = this.unwrap(b);
    return this.numeric(e.op, numberOf(x), numberOf(y), this.ownType(f, e), e);
  }

  // Whether a value is an empty Option, through any place and union tag it is in.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private isNull(this: Mut<this>, v: Ref<Value>): boolean {
    if (isPlace(v)) {
      const read = this.read(v);
      return this.isNull(read);
    }
    if (isMember(v)) return this.isNull(v.value);
    return v === null || v === undefined;
  }

  // The place is found first, then the value; a compound assignment reads the place once.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private assign(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): Value {
    return this.assigned(f, e)[1];
  }

  // Where an assignment writes, and the value it gives.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private assigned(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): [Place, Value] {
    // An assignment to an Option of a `Mut` replaces it, where one a check narrowed is through it.
    const whole =
      e.op === "=" &&
      this.host.tables.typing.optionRef(this.inst(f).types.get(e.target)) !==
        undefined;
    if (e.op === "=") {
      const target = unwrapBang(e.target);
      if (target.kind === "index") {
        // Evaluate object and index before the right side, then check bounds after it.
        const base = this.holder(f, target.object);
        const i = bigOfValue(this.valueOf(f, target.index));
        const v = this.expr(f, e.value);
        const held = this.outlined(base);
        const length =
          typeof held === "string"
            ? BigInt(held.length)
            : typeof held === "bigint"
              ? held
              : this.unsupported("comptime.unsupportedIndexingThis", target);
        const before = BigInt(
          this.host.tables.restStarts.get(target.object) ?? 0,
        );
        checkedIndex(i, length, before, target);
        if (typeof held === "string")
          return this.unsupported(
            "comptime.unsupportedChangingStringCharacter",
            target,
          );
        const at = this.extend(base, { kind: "element", index: i });
        this.write(at, copyValue(v));
        return [at, v];
      }
      const at = this.place(f, e.target, undefined, whole);
      const v = this.expr(f, e.value);
      this.write(at, copyValue(v));
      return [at, v];
    }
    const at = this.place(f, e.target, undefined, whole);
    const op = e.op.slice(0, -1);
    const old = this.read(at);
    if (op === "&&" || op === "||" || op === "??") {
      const keep =
        op === "??"
          ? !this.isNull(old)
          : (this.unwrap(copyValue(old)) === true) === (op === "||");
      if (keep) return [at, old];
      const v = this.expr(f, e.value);
      this.write(at, copyValue(v));
      return [at, v];
    }
    const tag = isMember(old) ? old.type : undefined;
    const x = this.unwrap(old);
    const y = this.expr(f, e.value);
    let v: Value;
    if (op === "+" && typeof x === "string") {
      const added = this.shown(y, this.typeOf(f, e.value));
      v = this.joined(x, added, e);
    } else {
      const by = numberOf(this.unwrap(y));
      v = this.numeric(op, numberOf(x), by, this.ownType(f, e.target), e);
    }
    this.rewrite(at, copyValue(v), tag);
    return [at, v];
  }

  // Where an expression's value lives: a variable, a `Mut` parameter's place, an object's field,
  // or an array's element, its index read once. With `whole`, a `Mut` held there is itself the
  // value, not the place it points to.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private place(
    this: Mut<this>,
    f: usize,
    target: Ref<Expr>,
    object?: Value,
    whole = false,
  ): Place {
    if (target.kind === "nonNull" && redundantBang(target))
      return this.place(f, target.expr, object);
    // The place written, or a temporary holding the value a setter took.
    if (target.kind === "assign") {
      const [at, v] = this.assigned(f, target);
      return at.of === "accessor" ? this.temp(f, copyValue(v)) : at;
    }
    // The place a call's `Mut` points to.
    if (target.kind === "call") {
      const v = this.link(f, target, true);
      if (isPlace(v)) return v;
    }
    if (target.kind === "this") {
      if (this.frames[f]!.self === undefined)
        return this.unsupported("comptime.unsupportedThis", target);
      return copyPlace(this.frames[f]!.self!);
    }
    if (target.kind === "ident") {
      const local = this.inst(f).locals.get(target);
      if (local === undefined || !this.frames[f]!.locals.has(local))
        throw stopped("comptime.runtimeTarget", [target.name], span(target));
      const own: Place = {
        kind: "place",
        of: "local",
        frame: f,
        local,
        path: [],
      };
      if (whole) return own;
      const held = this.readAs(own, true);
      return isPlace(held) ? held : own;
    }
    if (target.kind === "member" && this.inst(f).setters.has(target)) {
      const self = this.holder(f, target.object);
      const getter = this.calledAt(f, target);
      return {
        kind: "place",
        of: "accessor",
        self,
        name: target.name,
        getter,
        setter: this.inst(f).setters.get(target)!,
        at: span(target),
      };
    }
    const dyn =
      target.kind === "member" ? this.dynAt(f, target.object) : undefined;
    if (target.kind === "member" && dyn !== undefined)
      return this.dynField(f, target, dyn);
    if (target.kind === "member") {
      const base = this.holder(f, target.object);
      const brief = this.outlined(base);
      if (isRecord(brief)) {
        const held = brief.fields.get(target.name);
        if (isPlace(held) && !whole) return held;
        return this.extend(base, { kind: "field", name: target.name });
      }
      const holder = this.readValue(base);
      // A part of a value that isn't an object's, like an array's length, which is only read.
      if (typeof holder === "string" || isItems(holder) || isTable(holder)) {
        const part = this.memberValue(target, holder);
        return this.temp(f, part);
      }
    }
    if (target.kind === "index") {
      const base =
        object === undefined
          ? this.holder(f, target.object)
          : isPlace(object)
            ? object
            : this.temp(f, object);
      const held = this.outlined(base);
      if (isRecord(held)) {
        const keyVal = this.valueOf(f, target.index);
        const key =
          typeof keyVal === "string"
            ? keyVal
            : typeof keyVal === "bigint"
              ? keyVal.toString()
              : typeof keyVal === "number"
                ? String(keyVal)
                : typeof keyVal === "boolean"
                  ? keyVal
                    ? "true"
                    : "false"
                  : this.unsupported(
                      "comptime.unsupportedIndexingThis",
                      target,
                    );
        const got = held.fields.get(key);
        if (isPlace(got) && !whole) return got;
        return this.extend(base, { kind: "field", name: key });
      }
      const i = bigOfValue(this.valueOf(f, target.index));
      const length =
        typeof held === "string"
          ? BigInt(held.length)
          : typeof held === "bigint"
            ? held
            : this.unsupported("comptime.unsupportedIndexingThis", target);
      // A rest tuple's array is named as the tuple, its fixed elements counted in.
      const before = BigInt(
        this.host.tables.restStarts.get(target.object) ?? 0,
      );
      // The bounds are checked where the place is taken, as a borrow of an element checks them.
      checkedIndex(i, length, before, target);
      if (typeof held === "string")
        return {
          kind: "place",
          of: "char",
          text: held,
          index: i,
          length,
          before,
          at: span(target),
        };
      return this.extend(base, { kind: "element", index: i });
    }
    return this.unsupported("comptime.unsupportedChangingThis", target);
  }

  // Whether an expression names where a value lives, so its place can be taken without reading
  // it first.
  private placeable(f: usize, e: Ref<Expr>): boolean {
    switch (e.kind) {
      case "nonNull":
        return redundantBang(e) && this.placeable(f, e.expr);
      case "assign":
        return true;
      case "call": {
        const type = this.inst(f).types.get(e);
        return (
          mutable(this.host.tables.typing, type) &&
          kindOf(this.host.tables.typing, type!) === "ref"
        );
      }
      case "this":
        return this.frames[f]!.self !== undefined;
      case "ident": {
        const local = this.inst(f).locals.get(e);
        return local !== undefined && this.frames[f]!.locals.has(local);
      }
      case "member":
        return (
          !e.optional &&
          this.inst(f).calls.get(e) === undefined &&
          this.placeable(f, e.object)
        );
      case "index":
        return !e.optional && this.placeable(f, e.object);
    }
    return false;
  }

  // A method's receiver: the place it names, or a temporary holding its value, so what the
  // method changes reaches where the value lives.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private receiver(this: Mut<this>, f: usize, e: Ref<Expr>): Place | Short {
    if (this.placeable(f, e)) return this.place(f, e);
    const v = this.link(f, e, true);
    if (isShort(v)) return short();
    return isPlace(v) ? v : this.temp(f, v);
  }

  // The object a method works on: a copy of its own for one that takes over a value that copies.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private taken(
    this: Mut<this>,
    f: usize,
    target: InstanceId,
    self: Place,
  ): Place {
    const own = this.body(target).self === undefined ? undefined : this.body(target).self.clone();
    if (own?.owned !== true || !this.host.tables.typing.isCopy(own.type))
      return self;
    const v = copyValue(this.readValue(self));
    return this.temp(f, v);
  }

  // Where the value a member or an index is read from lives.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private holder(this: Mut<this>, f: usize, e: Ref<Expr>): Place {
    const p = this.receiver(f, e);
    if (!isShort(p)) return p;
    const empty = this.typed(f, e, null);
    return this.temp(f, empty);
  }

  // `ptrOf(x)` and `mutPtrOf(x)` while checking unsafe code: a pointer to where `x` lives.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private pointerTo(
    this: Mut<this>,
    f: usize,
    arg: Ref<Expr>,
    type: Type,
  ): Value {
    const where = span(arg);
    if (!this.placeable(f, arg))
      return this.unsupported("comptime.unsupportedPointerTarget", where);
    const at = copyPlace(this.place(f, arg));
    return this.pointerAt(at, type, where);
  }

  // A pointer to `at`, into its array when `at` is an element of one, whose storage is stamped so
  // a later move of it is seen.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private pointerAt(
    this: Mut<this>,
    at: Place,
    type: Type,
    where: Span,
  ): Value {
    if (at.of === "accessor" || at.of === "char")
      return this.unsupported("comptime.unsupportedPointerTarget", where);
    const [size, align] = this.pointee(type);
    const serial = this.frames[at.frame]!.serial;
    const last =
      at.path.length > 0 ? copyStep(at.path[at.path.length - 1]!) : undefined;
    if (last === undefined || last.kind !== "element")
      return {
        kind: "pointer",
        at: [
          {
            to: at,
            inArray: false,
            index: 0n,
            length: 1n,
            serial,
            storage: 0,
            size,
            align,
          },
        ],
      };
    let steps: Step[] = [];
    for (let i: usize = 0; i + 1 < at.path.length; i++)
      steps.push(copyStep(at.path[i]!));
    const array: Place =
      at.of === "local"
        ? {
            kind: "place",
            of: "local",
            frame: at.frame,
            local: at.local,
            path: steps,
          }
        : {
            kind: "place",
            of: "temp",
            frame: at.frame,
            index: at.index,
            path: steps,
          };
    const held = this.readValue(array);
    if (!isItems(held))
      return this.unsupported("comptime.unsupportedPointerTarget", where);
    const length = BigInt(held.items.length);
    let storage = held.storage ?? 0;
    if (storage === 0) {
      this.storages++;
      storage = this.storages;
      let stamped = copyValue(held);
      if (isItems(stamped)) stamped.storage = storage;
      this.write(array, stamped, true);
    }
    return {
      kind: "pointer",
      at: [
        {
          to: array,
          inArray: true,
          index: last.index,
          length,
          serial,
          storage,
          size,
          align,
        },
      ],
    };
  }

  // `nullPtr<T>()`, and the address 0 cast to a pointer.
  private nullPointer(this: Mut<this>, type: Type): Pointer {
    const [size, align] = this.pointee(type);
    return {
      kind: "pointer",
      at: [
        {
          to: undefined,
          inArray: false,
          index: 0n,
          length: 0n,
          serial: 0,
          storage: 0,
          size,
          align,
        },
      ],
    };
  }

  // The size and alignment of what a pointer type points at, at least 1 so addresses can count by it.
  private pointee(this: Mut<this>, type: Type): [bigint, bigint] {
    const to = this.pointeeType(type);
    const [size, align] = sizeOf(this.host.tables.typing, to);
    return [BigInt(size > 0 ? size : 1), BigInt(align > 0 ? align : 1)];
  }

  private pointeeType(this: Mut<this>, type: Type): Type {
    const pointer = this.host.tables.typing.lower(type) as PointerType;
    const to = this.host.tables.typing.rec(pointer).to;
    return this.host.tables.typing.lower(to);
  }

  // A raw pointer's method while checking unsafe code: `offset` checked to stay within its
  // allocation or one past its end, a read or write checked by `followed`.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private pointerCall(
    this: Mut<this>,
    f: usize,
    name: string,
    held: Pointer,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): Value {
    const p: Ref<PointerAt> = held.at[0]!;
    switch (name) {
      case "isNull":
        return p.to === undefined;
      case "offset": {
        const by = bigOfValue(this.valueOf(f, e.args[0]!));
        if (p.to === undefined)
          return this.panic(
            "undefined behavior: pointer arithmetic on a null pointer",
            e,
          );
        const to = p.index + by;
        if (to < 0n || to > p.length)
          this.panic(
            `undefined behavior: out-of-bounds pointer arithmetic: offset ${by} from element ${p.index} of an allocation of ${p.length}`,
            e,
          );
        return movedTo(held, to);
      }
      case "read":
      case "readVolatile": {
        const at = this.followed(held, e);
        return copyValue(this.readValue(at));
      }
      case "write":
      case "writeVolatile": {
        const v = this.expr(f, e.args[0]!);
        const at = this.followed(held, e);
        this.write(at, copyValue(v));
        return undefined;
      }
    }
    return this.unsupported("comptime.unsupportedCalling", e, [name]);
  }

  // Where a read or write through `p` lands, once it is known to point somewhere: not null, into a
  // call that hasn't returned, into the array storage it was taken from, and inside the allocation.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private followed(
    this: Mut<this>,
    pointer: Ref<Pointer>,
    e: Ref<Expr>,
  ): Place {
    const p: Ref<PointerAt> = pointer.at[0]!;
    if (p.to === undefined)
      return this.panic("undefined behavior: null pointer dereference", e);
    const to = copyPlace(p.to);
    if (to.of === "accessor" || to.of === "char")
      return this.unsupported("comptime.unsupportedPointerTarget", e);
    if (
      to.frame >= this.frames.length ||
      this.frames[to.frame]!.serial !== p.serial
    )
      this.panic(
        "undefined behavior: use after free: the pointer points at a local of a call that has returned",
        e,
      );
    if (p.inArray) {
      const held = this.readValue(to);
      if (!isItems(held) || held.storage !== p.storage)
        this.panic(
          "undefined behavior: use after free: the array the pointer points into grew, shrank or was replaced after the pointer was taken",
          e,
        );
    }
    if (p.index < 0n || p.index >= p.length)
      this.panic(
        `undefined behavior: out-of-bounds access: element ${p.index} of an allocation of ${p.length}`,
        e,
      );
    return p.inArray
      ? this.extend(to, { kind: "element", index: p.index })
      : to;
  }

  // `as` to or from a raw pointer while checking unsafe code. A pointer cast to an integer is an
  // address naming it, `exposed` here, and a byte offset; cast back, the address is that pointer
  // again, its offset checked against the alignment of what it now points at. Reading memory as
  // another type, or through an address no pointer gave, can't be checked, so the test isn't.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private pointerCast(
    this: Mut<this>,
    v: Value,
    from: Type,
    type: Type,
    e: Ref<Expr>,
  ): Value {
    const toPointer = kindOf(this.host.tables.typing, type) === "pointer";
    if (isPointer(v) && !toPointer) {
      const p: Ref<PointerAt> = v.at[0]!;
      if (p.to === undefined) return this.convert(0n, type, e);
      this.exposed.push(movedTo(v, 0n));
      return this.convert(
        (BigInt(this.exposed.length) << 32n) + p.index * p.size,
        type,
        e,
      );
    }
    if (isPointer(v)) {
      const same = this.pointeeType(from) === this.pointeeType(type);
      if (!same)
        return this.refuse("comptime.refusedPointerCast", e, [
          this.host.tables.typing.show(type),
        ]);
      return copyValue(v);
    }
    const address = bigOfValue(v);
    if (address === 0n) return this.nullPointer(type);
    const id = address >> 32n;
    if (id < 1n || id > BigInt(this.exposed.length))
      return this.refuse("comptime.refusedAddress", e, [`${address}`]);
    const bytes = address & 0xffffffffn;
    const [size, align] = this.pointee(type);
    const base = movedTo(this.exposed[toIndex(id - 1n)]!, 0n);
    if (bytes % align !== 0n)
      this.panic(
        `undefined behavior: misaligned pointer: byte ${bytes} of its allocation, for a value aligned to ${align} bytes`,
        e,
      );
    if (size !== base.at[0]!.size || bytes % size !== 0n)
      return this.refuse("comptime.refusedPointerCast", e, [
        this.host.tables.typing.show(type),
      ]);
    return movedTo(base, bytes / size);
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private match(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "match" }>>,
  ): Value {
    const subject = this.expr(f, e.subject);
    for (const arm of e.arms) {
      if (!this.tests(f, arm.pattern, subject)) continue;
      if (arm.guard !== undefined) {
        this.bind(f, arm.pattern, copyValue(subject));
        if (this.valueOf(f, arm.guard) !== true) continue;
      } else {
        this.bind(f, arm.pattern, subject);
      }
      if (arm.body.kind !== "block") return this.expr(f, arm.body);
      // A block arm gives its value by `return`, which never leaves the function.
      try {
        this.statements(f, arm.body.body);
        return undefined;
      } catch (r) {
        if (r instanceof Return) return r.value;
        throw r;
      }
    }
    return this.unsupported("comptime.unsupportedThisMatch", e);
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private tests(
    this: Mut<this>,
    f: usize,
    p: Ref<Pattern>,
    value: Ref<Value>,
  ): boolean {
    const kind = this.inst(f).patterns.get(p)!.kind;
    if (kind === "any") return true;
    const marked = this.inst(f).patterns.get(p)!;
    if (marked.kind === "at")
      return this.tests(f, clonePattern(marked.pattern), value);
    if (kind === "or") {
      const alternatives = this.subPatterns(f, p);
      for (const alt of alternatives)
        if (this.tests(f, alt, value)) return true;
      return false;
    }
    if (isPlace(value)) {
      const read = this.read(value);
      return this.tests(f, clonePattern(p), read);
    }
    const tags = tagsOf(value);
    const tag = tags.length > 0 ? tags[0]! : undefined;
    const v = unwrappedRef(value);
    const info = this.inst(f).patterns.get(p)!;
    const t = info.type;
    const union =
      typeof t !== "string" && this.host.tables.typing.kindOf(t) === "union";
    switch (info.kind) {
      case "literal": {
        const member = info.member;
        if (member !== undefined) {
          const named = literalValue(this.host.tables.typing, member);
          const lit: Value =
            named !== undefined
              ? named
              : this.host.tables.typing.rec(member).value;
          return this.equal<Span>(v, tag ?? t, lit, member, undefined, "eq");
        }
        if (p.kind !== "literal") return false;
        const written = this.expr(f, p.value);
        const own = this.metType(f, p.value);
        return this.equal<Span>(v, tag ?? t, written, own, undefined, "eq");
      }
      case "none":
        return v === null;
      case "some": {
        const arg = clonePattern(info.arg);
        if (v === null || v === undefined) return false;
        if (tag !== undefined) {
          const inner: Value = {
            kind: "member",
            type: tag,
            value: copyValue(v),
          };
          return this.tests(f, arg, inner);
        }
        return this.tests(f, arg, v);
      }
      case "variant": {
        const variant = info.variant;
        const args = this.subPatterns(f, p);
        if (!isVariant(v) || (union && v.type !== variant)) return false;
        const missing: Value = undefined;
        for (let i: usize = 0; i < args.length; i++) {
          if (i < v.args.length) {
            if (!this.tests(f, args[i]!, v.args[i]!)) return false;
          } else if (!this.tests(f, args[i]!, missing)) {
            return false;
          }
        }
        return true;
      }
      case "object": {
        let shapes: Type[] = [];
        for (const s of info.shapes) shapes.push(s);
        let keys: string[] = [];
        for (const field of info.fields) keys.push(field[0]);
        const subs = this.subPatterns(f, p);
        if (
          !isRecord(v) ||
          (union && !holdsOne(this.host.tables.typing, v, tags, t, shapes))
        )
          return false;
        for (let i: usize = 0; i < keys.length; i++) {
          const k = keys[i]!;
          const fv: Value = v.fields.has(k) ? v.fields.get(k)! : undefined;
          if (!this.tests(f, subs[i]!, fv)) return false;
        }
        return true;
      }
      case "range": {
        if (typeof v === "bigint") return info.low <= v && v <= info.high;
        if (typeof v !== "string" || [...v].length !== 1) return false;
        const point = BigInt(v.codePointAt(0)!);
        return info.low <= point && point <= info.high;
      }
      case "template":
        return (
          typeof v === "string" && templateBounds(v, info.quasis) !== undefined
        );
      // The interpreter holds a regex as its text, with no engine to run it.
      case "regex":
        return this.unsupported("comptime.regexPattern", p);
      case "typed": {
        const held = info.held.slice();
        return (
          !union ||
          tag === undefined ||
          holdsOne(this.host.tables.typing, v, tags, t, held)
        );
      }
      case "array": {
        const items = this.subPatterns(f, p);
        if (!isItems(v) || v.items.length !== items.length) return false;
        for (let i: usize = 0; i < items.length; i++)
          if (!this.tests(f, items[i]!, v.items[i]!)) return false;
        return true;
      }
    }
    return true;
  }

  // The patterns inside a pattern, in the order its information lists them: a variant's
  // arguments, an object's fields, an array's elements, an Option's value or the alternatives.
  private subPatterns(this: Mut<this>, f: usize, p: Ref<Pattern>): Pattern[] {
    const info = this.inst(f).patterns.get(p)!;
    let out: Pattern[] = [];
    if (info.kind === "variant")
      for (const a of info.args) out.push(clonePattern(a));
    if (info.kind === "object")
      for (const field of info.fields) out.push(clonePattern(field[1]));
    if (info.kind === "array")
      for (const a of info.items) out.push(clonePattern(a));
    if (info.kind === "or")
      for (const a of info.alternatives) out.push(clonePattern(a));
    if (info.kind === "template")
      for (const h of info.holes) out.push(clonePattern(h));
    if (info.kind === "typed") out.push(clonePattern(info.arg));
    if (info.kind === "some") out.push(clonePattern(info.arg));
    return out;
  }

  /** @throws {CompileError | Jump | Stop | Thrown} */
  private bind(this: Mut<this>, f: usize, p: Ref<Pattern>, value: Value): void {
    const info = this.inst(f).patterns.get(p)!;
    const kind = info.kind;
    let keys: string[] = [];
    if (info.kind === "object")
      for (const field of info.fields) keys.push(field[0]);
    if (kind === "any") {
      if (p.kind !== "ident") return;
      const local = this.inst(f).locals.getById(p.id)!;
      this.frames[f]!.locals.set(local, value);
      return;
    }
    if (info.kind === "at") {
      this.bind(f, clonePattern(info.pattern), copyValue(value));
      this.bind(f, clonePattern(info.target), value);
      return;
    }
    const subs = this.subPatterns(f, p);
    // The alternative that matched binds the names every alternative shares.
    if (kind === "or") {
      for (const alt of subs) {
        if (!this.tests(f, alt, value)) continue;
        this.bind(f, alt, value);
        return;
      }
      return;
    }
    if (kind === "some" || kind === "typed") {
      const held = isPlace(value) ? this.read(value) : value;
      this.bind(f, subs[0]!, held);
      return;
    }
    const v = this.unwrap(value);
    if (kind === "variant" && isVariant(v))
      for (let i: usize = 0; i < subs.length; i++)
        this.bind(
          f,
          subs[i]!,
          i < v.args.length ? copyValue(v.args[i]) : undefined,
        );
    if (kind === "object" && isRecord(v))
      for (let i: usize = 0; i < subs.length; i++)
        this.bind(f, subs[i]!, copyValue(v.fields.get(keys[i]!)));
    if (info.kind === "object" && info.rest !== undefined && isRecord(v)) {
      const restType = info.rest[1] as ObjectType;
      let fields = new Map<string, Value>();
      const kept = this.host.tables.typing
        .rec(restType)
        .fields.map((field) => field.name);
      for (const name of kept) fields.set(name, copyValue(v.fields.get(name)));
      this.bind(f, clonePattern(info.rest[0]), {
        kind: "record",
        type: restType,
        fields,
      });
    }
    if (info.kind === "template" && typeof v === "string") {
      const bounds = templateBounds(v, info.quasis)!;
      for (let i: usize = 0; i < subs.length; i++)
        this.bind(f, subs[i]!, v.slice(bounds[i]![0], bounds[i]![1]));
    }
    if (kind === "array" && isItems(v))
      for (let i: usize = 0; i < subs.length; i++)
        this.bind(
          f,
          subs[i]!,
          i < v.items.length ? copyValue(v.items[i]) : undefined,
        );
  }

  // An arithmetic or bitwise operator on numbers of `type`, panicking where the program would.
  // A bigint's operators as JavaScript has them, panicking where it throws a RangeError.
  /** @throws {Stop} */
  private bigNumeric<S extends Span>(
    this: Mut<this>,
    op: string,
    a: bigint,
    b: bigint,
    at: Ref<S>,
  ): Value {
    if ((op === "/" || op === "%") && b === 0n)
      this.panic("Division by zero", at);
    if (op === "**" && b < 0n) this.panic("Exponent must be non-negative", at);
    if (
      ((op === "**" || op === "<<") && tooBig(op, a, b)) ||
      (op === ">>" && b < 0n && tooBig("<<", a, -b))
    )
      throw stopped("comptime.tooLarge", [], span(at));
    switch (op) {
      case "+":
        return a + b;
      case "-":
        return a - b;
      case "*":
        return a * b;
      case "/":
        return a / b;
      case "%":
        return a % b;
      case "**":
        return a ** b;
      case "&":
        return a & b;
      case "|":
        return a | b;
      case "^":
        return a ^ b;
      case "<<":
        return a << b;
      case ">>":
        return a >> b;
    }
    return this.unsupported("comptime.unsupportedOperatorOnBigint", at, [op]);
  }

  /** @throws {Stop} */
  private numeric<S extends Span>(
    this: Mut<this>,
    op: string,
    a: bigint | f64,
    b: bigint | f64,
    type: Type,
    at: Ref<S>,
  ): Value {
    if (typeof a === "number" || typeof b === "number") {
      const x = floatOfValue(a);
      const y = floatOfValue(b);
      const v =
        op === "+"
          ? x + y
          : op === "-"
            ? x - y
            : op === "*"
              ? x * y
              : op === "/"
                ? x / y
                : op === "%"
                  ? x % y
                  : op === "**"
                    ? x ** y
                    : undefined;
      if (v === undefined)
        return this.unsupported("comptime.unsupportedOperatorOnFloats", at, [
          op,
        ]);
      return fit(v, type);
    }
    if (type === "bigint")
      return this.bigNumeric(op, a as bigint, b as bigint, at);
    if (!isInteger(type)) {
      const shown = this.host.tables.typing.show(type);
      return this.unsupported("comptime.unsupportedOperatorOn", at, [
        op,
        shown,
      ]);
    }
    const { bits, signed } = integerInfo(type);
    switch (op) {
      case "+":
        return this.checked(a + b, type, "add", at);
      case "-":
        return this.checked(a - b, type, "subtract", at);
      case "*":
        return this.checked(a * b, type, "multiply", at);
      case "/":
      case "%": {
        const remainder = op === "%";
        if (b === 0n)
          this.panic(
            remainder
              ? "attempt to calculate the remainder with a divisor of zero"
              : "attempt to divide by zero",
            at,
          );
        if (signed && b === -1n && a === -(1n << BigInt(bits - 1)))
          this.panic(
            `attempt to ${remainder ? "calculate the remainder" : "divide"} with overflow`,
            at,
          );
        return remainder ? a % b : a / b;
      }
      // By squaring, as the program does: the base squares only while bits of the exponent remain.
      case "**": {
        let [result, base, exponent] = [1n, a, b];
        while (exponent > 0n) {
          this.step(at);
          if ((exponent & 1n) !== 0n)
            result = this.checked(result * base, type, "multiply", at);
          exponent >>= 1n;
          if (exponent > 0n)
            base = this.checked(base * base, type, "multiply", at);
        }
        return result;
      }
      case "&":
        return wrap(a & b, type);
      case "|":
        return wrap(a | b, type);
      case "^":
        return wrap(a ^ b, type);
      case "<<":
      case ">>":
      case ">>>": {
        const amount = unsigned(b, bits);
        if (amount > BigInt(bits - 1))
          this.panic(
            `attempt to shift ${op === "<<" ? "left" : "right"} with overflow`,
            at,
          );
        if (op === "<<") return wrap(a << amount, type);
        return op === ">>" && signed
          ? a >> amount
          : wrap(unsigned(a, bits) >> amount, type);
      }
    }
    return this.unsupported("comptime.unsupportedOperator", at, [op]);
  }

  // Bit intrinsics evaluated at compile time on any integer width.
  private bitValue(name: string, x: bigint, by: bigint, type: Integer): bigint {
    const { bits } = integerInfo(type);
    const width = BigInt(bits);
    const mask = (1n << width) - 1n;
    const u = x & mask;
    if (name === "leadingZeros") {
      if (u === 0n) return width;
      let count = 0n;
      for (let bit = width - 1n; bit >= 0n; bit--) {
        if (((u >> bit) & 1n) !== 0n) break;
        count++;
      }
      return count;
    }
    if (name === "trailingZeros") {
      if (u === 0n) return width;
      let count = 0n;
      for (let bit = 0n; bit < width; bit++) {
        if (((u >> bit) & 1n) !== 0n) break;
        count++;
      }
      return count;
    }
    if (name === "countOnes") {
      let count = 0n;
      let cur = u;
      while (cur !== 0n) {
        if ((cur & 1n) !== 0n) count++;
        cur >>= 1n;
      }
      return count;
    }
    if (name === "swapBytes") {
      const bytes = bits / 8;
      let swapped = 0n;
      for (let i: usize = 0; i < bytes; i++) {
        const byte = (u >> BigInt(i * 8)) & 0xffn;
        swapped |= byte << BigInt((bytes - 1 - i) * 8);
      }
      return wrap(swapped, type);
    }
    const shift = (by & 0xffffffffn) % width;
    if (shift === 0n) return wrap(u, type);
    const rotated =
      name === "rotateLeft"
        ? ((u << shift) | (u >> (width - shift))) & mask
        : ((u >> shift) | (u << (width - shift))) & mask;
    return wrap(rotated, type);
  }

  // `x.checkedAdd(y)` and its kin, as the program computes them: the exact result, then null,
  // the wrapped value, the nearest bound, or the wrapped value and whether it overflowed.
  /** @throws {Stop} */
  private integerValue<S extends Span>(
    this: Mut<this>,
    name: string,
    a: bigint,
    b: bigint,
    type: Integer,
    result: Type,
    at: Ref<S>,
  ): Value {
    const method = integerMethod(name)!;
    const family = method[0];
    const operation = method[1];
    const { bits, signed } = integerInfo(type);
    const [min, max] = range(type);
    let exact: bigint;
    let over: boolean | undefined = undefined;
    switch (operation) {
      case "Add":
        exact = a + b;
        break;
      case "Sub":
        exact = a - b;
        break;
      case "Mul":
        exact = a * b;
        break;
      case "Neg":
        exact = -a;
        break;
      case "Div":
      case "Rem": {
        if (b === 0n && family === "checked") return null;
        if (b === 0n)
          this.panic(
            operation === "Div"
              ? "attempt to divide by zero"
              : "attempt to calculate the remainder with a divisor of zero",
            at,
          );
        // MIN % -1 is 0, which fits, but Rust counts it as overflowing with MIN / -1.
        over = signed && a === min && b === -1n;
        exact = operation === "Div" ? a / b : a % b;
        break;
      }
      case "Shl":
      case "Shr": {
        const amount = b & BigInt(bits - 1);
        exact = operation === "Shl" ? wrap(a << amount, type) : a >> amount;
        over = b >= BigInt(bits);
        break;
      }
      default: {
        // By squaring, as the program does, so a power that fits never overflows on the way.
        let [power, base, exponent] = [1n, a, b];
        let past = false;
        while (exponent > 0n) {
          this.step(at);
          if ((exponent & 1n) !== 0n) {
            if (wrap(power * base, type) !== power * base) past = true;
            power = wrap(power * base, type);
          }
          exponent >>= 1n;
          if (exponent > 0n) {
            if (wrap(base * base, type) !== base * base) past = true;
            base = wrap(base * base, type);
          }
        }
        over = past;
        // A negative base to an odd power is past MIN.
        if (family === "saturating" && over)
          return a < 0n && (b & 1n) === 1n ? min : max;
        exact = power;
      }
    }
    if (over === undefined) over = wrap(exact, type) !== exact;
    const wrapped = wrap(exact, type);
    if (family === "checked") return over ? null : wrapped;
    if (family === "wrapping") return wrapped;
    if (family === "saturating")
      return !over ? wrapped : exact < min ? min : max;
    let fields = new Map<string, Value>();
    fields.set("0", wrapped);
    fields.set("1", over);
    return { kind: "record", type: result as ObjectType, fields };
  }

  // Comptime checks overflow in every build: a value that would wrap in a release build is a
  // compile error rather than a different number baked.
  /** @throws {Stop} */
  private checked<S extends Span>(
    this: Mut<this>,
    v: bigint,
    type: Integer,
    verb: string,
    at: Ref<S>,
  ): bigint {
    if (wrap(v, type) !== v) this.panic(`attempt to ${verb} with overflow`, at);
    return v;
  }

  // `x as T` between numbers, as Rust's `as` converts: integers wrap, floats truncate and saturate.
  /** @throws {Stop} */
  private convert<S extends Span>(
    this: Mut<this>,
    given: Value,
    to: Type,
    at: Ref<S>,
  ): Value {
    if (!isNumeric(to)) return given;
    const v: Value = typeof given === "boolean" ? (given ? 1n : 0n) : given;
    if (isFloat(to))
      return typeof v === "bigint" && to === "f32"
        ? toF32(v)
        : fit(floatOfValue(v), to);
    if (typeof v === "bigint") return wrap(v, to);
    if (typeof v !== "number")
      return this.unsupported("comptime.unsupportedConvertingWithAs", at);
    if (v !== v) return 0n;
    const { bits, signed } = integerInfo(to);
    const min = signed ? -(1n << BigInt(bits - 1)) : 0n;
    const max = signed
      ? (1n << BigInt(bits - 1)) - 1n
      : (1n << BigInt(bits)) - 1n;
    if (v === INFINITY) return max;
    if (v === -INFINITY) return min;
    const t = bigOf(Math.trunc(v));
    return t < min ? min : t > max ? max : t;
  }

  // Wraps a synchronously settled async result in an interpreter-owned promise record.
  private makePromise(
    this: Mut<this>,
    ok: boolean,
    value: Value,
    at: Span,
  ): Value {
    this.promiseId++;
    const id = this.promiseId;
    this.promises.set(id, { ok, value, at });
    let fields = new Map<string, Value>();
    fields.set("__promiseId", BigInt(id));
    const promiseType = this.host.tables.typing.objectType([
      { name: "__promiseId", type: "i64" },
    ]);
    return { kind: "record", type: promiseType, fields };
  }

  // Unwraps an interpreter-owned promise record, returning its resolved value or rethrowing its
  // rejection; non-promise values pass through unchanged.
  /** @throws {Thrown} */
  unwrapPromise<S extends Span>(this: Mut<this>, v: Value, at: Ref<S>): Value {
    if (!isRecord(v) || !v.fields.has("__promiseId")) return v;
    const idVal = v.fields.get("__promiseId");
    const id = Number(bigOfValue(idVal).toString())! as usize;
    const settled = this.promises.get(id);
    if (settled === undefined) return v;
    if (settled.ok) return copyValue(settled.value);
    throw new Thrown(copyValue(settled.value), span(at));
  }

  // A lightweight record holding `{ message }` for runtime errors raised by interpreted std calls.
  private errorRecord(this: Mut<this>, message: string): Value {
    let fields = new Map<string, Value>();
    fields.set("message", message);
    const errType = this.host.tables.typing.objectType([
      { name: "message", type: "string" },
    ]);
    return { kind: "record", type: errType, fields };
  }

  // Reads an environment variable for an interpreted program, honoring any overlay writes/deletes.
  private envLookup(this: Ref<this>, name: string): string | null {
    if (this.programEnv.has(name)) return this.programEnv.get(name)!;
    if (this.programEnvExplicit) return null;
    return process.env[name] ?? null;
  }

  // All environment entries visible to an interpreted program, with overlay writes/deletes applied.
  private envEntries(this: Ref<this>): [string, string][] {
    let merged = new Map<string, string>();
    if (!this.programEnvExplicit) {
      for (const [k, v] of Object.entries(process.env)) merged.set(k, v);
    }
    for (const [k, v] of this.programEnv) {
      if (v === null) merged.delete(k);
      else merged.set(k, v);
    }
    let out: [string, string][] = [];
    for (const [k, v] of merged) out.push([k, v]);
    return out;
  }

  // Program-mode hooks for std:process and std:path functions that wrap runtime C calls.
  /** @throws {Stop} */
  private programStdCall<S extends Span>(
    this: Mut<this>,
    callee: InstanceId,
    named: string,
    args: Ref<Value[]>,
    at: Ref<S>,
  ): { handled: boolean; value: Value } {
    const mod = stdModuleAt(this.host.tables.files, this.body(callee).start);
    if (mod === "std:path" && named === "cwd") {
      return { handled: true, value: this.programCwd ?? process.cwd() };
    }
    if (mod !== "std:process") return { handled: false, value: undefined };
    switch (named) {
      case "argv": {
        let items: Value[] = [];
        for (const a of this.programArgv) items.push(a);
        return { handled: true, value: { kind: "array", items } };
      }
      case "execPath":
        return {
          handled: true,
          value: this.programArgv.length > 0 ? this.programArgv[0]! : "",
        };
      case "exitCode":
        return {
          handled: true,
          value:
            this.programExitCode !== undefined
              ? BigInt(this.programExitCode!)
              : null,
        };
      case "__exitCodeSet": {
        let raw: Value = args.length > 0 ? copyValue(args[0]!) : null;
        while (isMember(raw)) raw = raw.value;
        if (raw === null || raw === undefined) this.programExitCode = undefined;
        else this.programExitCode = Number(bigOfValue(raw).toString())! as i64;
        return { handled: true, value: undefined };
      }
      case "exit": {
        let raw: Value = args.length > 0 ? copyValue(args[0]!) : null;
        while (isMember(raw)) raw = raw.value;
        const code: i64 =
          raw !== null && raw !== undefined
            ? (Number(bigOfValue(raw).toString())! as i64)
            : (this.programExitCode ?? 0);
        throw exitedStop(code, span(at));
      }
      case "env": {
        const key = args.length > 0 ? textArg(args, 0) : "";
        return { handled: true, value: this.envLookup(key) };
      }
      case "__envEntries": {
        const tupleType = this.host.tables.typing.tupleType([
          "string",
          "string",
        ]);
        let items: Value[] = [];
        for (const [k, v] of this.envEntries()) {
          let fields = new Map<string, Value>();
          fields.set("0", k);
          fields.set("1", v);
          items.push({ kind: "record", type: tupleType, fields });
        }
        return { handled: true, value: { kind: "array", items } };
      }
      case "__envSet": {
        const key = textArg(args, 0);
        const val = textArg(args, 1);
        if (key !== "" && !key.includes("=")) this.programEnv.set(key, val);
        return { handled: true, value: undefined };
      }
      case "__envDelete": {
        const key = textArg(args, 0);
        this.programEnv.set(key, null);
        return { handled: true, value: true };
      }
      case "cwd":
        return { handled: true, value: this.programCwd ?? process.cwd() };
      case "platform":
        return { handled: true, value: process.platform };
      case "arch":
        return { handled: true, value: process.arch };
      default:
        return { handled: false, value: undefined };
    }
  }

  // Basic synchronous std:fs primitives in program-interpret mode.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private programFsCall(
    this: Mut<this>,
    f: usize,
    name: string,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): Value {
    const pathVal = this.valueOf(f, e.args[0]!);
    const path = typeof pathVal === "string" ? pathVal : "";
    if (name === "pathExists") return existsSync(path);
    if (name === "fileReadSync") {
      try {
        const bytes = readFileSync(path);
        let items: Value[] = [];
        for (const b of bytes) items.push(BigInt(b));
        return { kind: "array", items };
      } catch (err) {
        throw new Thrown(this.errorRecord(err.message), span(e));
      }
    }
    if (name === "fileWriteSync") {
      const dataVal = this.valueOf(f, e.args[1]!);
      let bytes: u8[] = [];
      if (isItems(dataVal)) {
        for (const x of dataVal.items)
          bytes.push(((Number(bigOfValue(x).toString())! as i64) & 0xff) as u8);
      }
      try {
        writeFileSync(path, bytes);
        this.hadSideEffects = true;
        return undefined;
      } catch (err) {
        throw new Thrown(this.errorRecord(err.message), span(e));
      }
    }
    return this.refuse("comptime.refusedNamed", e, [name]);
  }

  // Evaluates `Math.<name>(...)` calls directly in the interpreter.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private mathCall(
    this: Mut<this>,
    f: usize,
    name: string,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: Type,
  ): Value {
    const lowered = this.host.tables.typing.lower(type);
    const isIntResult = isInteger(lowered);
    let rawArgs: Value[] = [];
    for (const a of e.args) {
      const v = this.valueOf(f, a);
      if (this.host.tables.spreadArgs.has(a) && isItems(v)) {
        for (const x of v.items) rawArgs.push(copyValue(x));
      } else rawArgs.push(v);
    }
    const asFloat = (i: usize): f64 =>
      i < rawArgs.length ? floatOfValue(rawArgs[i]!) : 0.0 / 0.0;
    const asBig = (i: usize): bigint =>
      i < rawArgs.length ? bigOfValue(rawArgs[i]!) : 0n;
    if (
      isIntResult &&
      (name === "floor" ||
        name === "ceil" ||
        name === "round" ||
        name === "trunc")
    )
      return asBig(0);
    if (isIntResult && name === "abs") {
      const x = asBig(0);
      return x < 0n ? -x : x;
    }
    if (isIntResult && name === "sign") {
      const x = asBig(0);
      return x < 0n ? -1n : x > 0n ? 1n : 0n;
    }
    if (isIntResult && (name === "min" || name === "max")) {
      if (rawArgs.length === 0) return 0n;
      let best = asBig(0);
      for (let i: usize = 1; i < rawArgs.length; i++) {
        const cur = asBig(i);
        if (name === "min" ? cur < best : cur > best) best = cur;
      }
      return best;
    }
    switch (name) {
      case "abs":
        return Math.abs(asFloat(0));
      case "sign":
        return Math.sign(asFloat(0));
      case "floor":
        return Math.floor(asFloat(0));
      case "ceil":
        return Math.ceil(asFloat(0));
      case "round":
        return Math.round(asFloat(0));
      case "trunc":
        return Math.trunc(asFloat(0));
      case "sqrt":
        return Math.sqrt(asFloat(0));
      case "cbrt":
        return Math.cbrt(asFloat(0));
      case "pow":
        return Math.pow(asFloat(0), asFloat(1));
      case "exp":
        return Math.exp(asFloat(0));
      case "expm1":
        return Math.expm1(asFloat(0));
      case "log":
        return Math.log(asFloat(0));
      case "log2":
        return Math.log2(asFloat(0));
      case "log10":
        return Math.log10(asFloat(0));
      case "log1p":
        return Math.log1p(asFloat(0));
      case "sin":
        return Math.sin(asFloat(0));
      case "cos":
        return Math.cos(asFloat(0));
      case "tan":
        return Math.tan(asFloat(0));
      case "asin":
        return Math.asin(asFloat(0));
      case "acos":
        return Math.acos(asFloat(0));
      case "atan":
        return Math.atan(asFloat(0));
      case "atan2":
        return Math.atan2(asFloat(0), asFloat(1));
      case "sinh":
        return Math.sinh(asFloat(0));
      case "cosh":
        return Math.cosh(asFloat(0));
      case "tanh":
        return Math.tanh(asFloat(0));
      case "asinh":
        return Math.asinh(asFloat(0));
      case "acosh":
        return Math.acosh(asFloat(0));
      case "atanh":
        return Math.atanh(asFloat(0));
      case "fround":
        return Math.fround(asFloat(0));
      case "hypot": {
        let sum: f64 = 0.0;
        for (let i: usize = 0; i < rawArgs.length; i++) {
          const x = asFloat(i);
          sum += x * x;
        }
        return Math.sqrt(sum);
      }
      case "min": {
        if (rawArgs.length === 0) return INFINITY;
        let best = asFloat(0);
        for (let i: usize = 1; i < rawArgs.length; i++)
          best = Math.min(best, asFloat(i));
        return best;
      }
      case "max": {
        if (rawArgs.length === 0) return -INFINITY;
        let best = asFloat(0);
        for (let i: usize = 1; i < rawArgs.length; i++)
          best = Math.max(best, asFloat(i));
        return best;
      }
      case "clz32": {
        const n = Number((asBig(0) & 0xffffffffn).toString())! as u32;
        return BigInt(Math.clz32(n));
      }
      case "imul": {
        const a = Number((asBig(0) & 0xffffffffn).toString())! as i32;
        const b = Number((asBig(1) & 0xffffffffn).toString())! as i32;
        return BigInt(Math.imul(a, b));
      }
      default:
        return this.refuse("comptime.refusedNamed", e, [`Math.${name}`]);
    }
  }

  // Evaluates `parseInt`, `parseFloat`, and `Number(s)` calls.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private parseCall(
    this: Mut<this>,
    f: usize,
    name: "parseInt" | "parseFloat" | "Number",
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): Value {
    const raw = this.valueOf(f, e.args[0]!);
    const text = typeof raw === "string" ? raw : "";
    if (name === "parseInt") {
      const parsed =
        e.args.length > 1
          ? parseInt(
              text,
              Number(
                bigOfValue(this.valueOf(f, e.args[1]!)).toString(),
              )! as i64,
            )
          : parseInt(text);
      return parsed === null ? null : BigInt(parsed);
    }
    if (name === "parseFloat") {
      const parsed = parseFloat(text);
      return parsed === null ? null : parsed;
    }
    const parsed = Number(text);
    return parsed === null ? null : parsed;
  }

  // Evaluates `JSON.stringify(value[, replacer[, space]])`.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private jsonStringifyCall(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): Value {
    const v = this.valueOf(f, e.args[0]!);
    let indent = "";
    if (e.args.length >= 3) {
      const spRaw = this.valueOf(f, e.args[2]!);
      const sp = this.unwrap(spRaw);
      if (typeof sp === "string") indent = sp.slice(0, 10);
      else if (typeof sp === "bigint" || typeof sp === "number") {
        const n = Math.max(
          0,
          Math.min(10, Math.trunc(floatOfValue(sp)) as i64),
        );
        indent = " ".repeat(n as usize);
      }
    }
    return valueToJsonString(v, indent, 0);
  }

  // Evaluates `JSON.parse(text)` and typed `JSON.parse<T>(text)`.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private jsonParseCall(
    this: Mut<this>,
    f: usize,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: Type,
  ): Value {
    const raw = this.valueOf(f, e.args[0]!);
    const text = typeof raw === "string" ? raw : "";
    let parsed: Json;
    try {
      parsed = JSON.parse(text);
    } catch (err) {
      throw new Thrown(this.errorRecord(err.message), span(e));
    }
    return this.jsonToValue(parsed, type, e);
  }

  // Converts a parsed `Json` tree into an interpreter `Value` matching the checked target `type`.
  /** @throws {CompileError | Jump | Stop | Thrown} */
  private jsonToValue<S extends Span>(
    this: Mut<this>,
    j: Ref<Json>,
    type: Type,
    at: Ref<S>,
  ): Value {
    const lowered = this.host.tables.typing.lower(type);
    if (j === null) return null;
    if (lowered === "string") {
      if (typeof j !== "string")
        throw new Thrown(this.errorRecord("expected string in JSON"), span(at));
      return String(j);
    }
    if (lowered === "boolean") {
      if (typeof j !== "boolean")
        throw new Thrown(
          this.errorRecord("expected boolean in JSON"),
          span(at),
        );
      return j === true;
    }
    if (isFloat(lowered)) {
      if (typeof j !== "number")
        throw new Thrown(this.errorRecord("expected number in JSON"), span(at));
      return fit(j + 0.0, lowered);
    }
    if (isInteger(lowered)) {
      if (typeof j !== "number")
        throw new Thrown(
          this.errorRecord("expected integer in JSON"),
          span(at),
        );
      return wrap(bigOf(Math.trunc(j + 0.0)), lowered);
    }
    if (typeof lowered === "string") {
      if (typeof j === "string") return String(j);
      if (typeof j === "boolean") return j === true;
      if (typeof j === "number") return j + 0.0;
      return null;
    }
    const r = this.host.tables.typing.rec(lowered);
    if (r.kind === "union") {
      for (const m of r.members) {
        const ml = this.host.tables.typing.lower(m);
        if (typeof j === "string" && ml === "string")
          return { kind: "member", type: m, value: String(j) };
        if (typeof j === "boolean" && ml === "boolean")
          return { kind: "member", type: m, value: j === true };
        if (typeof j === "number" && (isFloat(ml) || isInteger(ml)))
          return {
            kind: "member",
            type: m,
            value: this.jsonToValue(j, m, at),
          };
        if (
          Array.isArray(j) &&
          typeof ml !== "string" &&
          this.host.tables.typing.rec(ml).kind === "array"
        )
          return {
            kind: "member",
            type: m,
            value: this.jsonToValue(j, m, at),
          };
        if (
          j instanceof Map &&
          typeof ml !== "string" &&
          (this.host.tables.typing.rec(ml).kind === "map" ||
            this.host.tables.typing.rec(ml).kind === "object" ||
            this.host.tables.typing.rec(ml).kind === "class")
        )
          return {
            kind: "member",
            type: m,
            value: this.jsonToValue(j, m, at),
          };
      }
      throw new Thrown(
        this.errorRecord("JSON value did not match target union type"),
        span(at),
      );
    }
    if (r.kind === "array") {
      if (!Array.isArray(j))
        throw new Thrown(this.errorRecord("expected array in JSON"), span(at));
      let items: Value[] = [];
      for (const elem of j) items.push(this.jsonToValue(elem, r.element, at));
      return { kind: "array", items };
    }
    if (r.kind === "map") {
      if (!(j instanceof Map))
        throw new Thrown(this.errorRecord("expected object in JSON"), span(at));
      let table: Table = {
        kind: "map",
        type: lowered as MapType,
        entries: new Map(),
      };
      for (const [k, v] of j) {
        const val = this.jsonToValue(v, r.value, at);
        this.put(table, String(k), val);
      }
      return table;
    }
    if (r.kind === "object" || r.kind === "class") {
      if (!(j instanceof Map))
        throw new Thrown(this.errorRecord("expected object in JSON"), span(at));
      let fields = new Map<string, Value>();
      for (const field of this.host.tables.typing.fieldsOf(lowered)) {
        let found: Ref<Json> | undefined = undefined;
        for (const [k, v] of j) if (k === field.name) found = v;
        if (found === undefined) {
          if (field.optional !== undefined) fields.set(field.name, null);
          else
            throw new Thrown(
              this.errorRecord(
                `missing required field '${field.name}' in JSON`,
              ),
              span(at),
            );
        } else {
          fields.set(field.name, this.jsonToValue(found!, field.type, at));
        }
      }
      return {
        kind: "record",
        type: lowered as ObjectType | ClassType,
        fields,
      };
    }
    throw new Thrown(
      this.errorRecord("unsupported target type for JSON.parse"),
      span(at),
    );
  }
}

function mathConstant(name: string): f64 | undefined {
  switch (name) {
    case "E":
      return Math.E;
    case "LN10":
      return Math.LN10;
    case "LN2":
      return Math.LN2;
    case "LOG2E":
      return Math.LOG2E;
    case "LOG10E":
      return Math.LOG10E;
    case "PI":
      return Math.PI;
    case "SQRT1_2":
      return Math.SQRT1_2;
    case "SQRT2":
      return Math.SQRT2;
    default:
      return undefined;
  }
}

function valueToJsonString(
  v: Ref<Value>,
  indent: string,
  depth: usize,
): string {
  if (isMember(v)) return valueToJsonString(v.value, indent, depth);
  if (v === null || v === undefined) return "null";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "bigint") return v.toString();
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "null";
  if (typeof v === "string") return JSON.stringify(v);
  const nextIndent = indent === "" ? "" : "\n" + indent.repeat(depth + 1);
  const closeIndent = indent === "" ? "" : "\n" + indent.repeat(depth);
  const sep = indent === "" ? "," : "," + nextIndent;
  const colon = indent === "" ? ":" : ": ";
  if (isItems(v)) {
    if (v.items.length === 0) return "[]";
    let parts: string[] = [];
    for (const x of v.items)
      parts.push(valueToJsonString(x, indent, depth + 1));
    return "[" + nextIndent + parts.join(sep) + closeIndent + "]";
  }
  if (isRecord(v)) {
    let parts: string[] = [];
    for (const [k, x] of v.fields) {
      if (x === undefined) continue;
      parts.push(
        JSON.stringify(k) + colon + valueToJsonString(x, indent, depth + 1),
      );
    }
    if (parts.length === 0) return "{}";
    return "{" + nextIndent + parts.join(sep) + closeIndent + "}";
  }
  if (isTable(v)) {
    let parts: string[] = [];
    for (const [_key, entry] of v.entries) {
      const k: Ref<Value> = entry[0];
      const val: Ref<Value> = entry[1];
      if (val === undefined) continue;
      const ks = typeof k === "string" ? String(k) : display(k, undefined);
      parts.push(
        JSON.stringify(ks) + colon + valueToJsonString(val, indent, depth + 1),
      );
    }
    if (parts.length === 0) return "{}";
    return "{" + nextIndent + parts.join(sep) + closeIndent + "}";
  }
  return "null";
}

// Whether `a ** b` or `a << b` would take more bits than a bigint JavaScript holds, 2^30.
function tooBig(op: string, a: bigint, b: bigint): boolean {
  const bits = BigInt((a < 0n ? -a : a).toString(2).length);
  if (op === "**")
    return a !== 0n && a !== 1n && a !== -1n && (bits - 1n) * b >= 1n << 30n;
  return a !== 0n && bits + b > 1n << 30n;
}

export function isRecord(v: Ref<Value>): v is Record {
  return v !== null && typeof v === "object" && v.kind === "record";
}

function isPointer(v: Ref<Value>): v is Pointer {
  return v !== null && typeof v === "object" && v.kind === "pointer";
}

// A copy of `p` at element `index` of the same allocation.
function movedTo(pointer: Ref<Pointer>, index: bigint): Pointer {
  const p: Ref<PointerAt> = pointer.at[0]!;
  let to: Place | undefined = undefined;
  if (p.to !== undefined) to = copyPlace(p.to);
  return {
    kind: "pointer",
    at: [
      {
        to,
        inArray: p.inArray,
        index,
        length: p.length,
        serial: p.serial,
        storage: p.storage,
        size: p.size,
        align: p.align,
      },
    ],
  };
}

// Whether two pointers hold the same address: both null, or the same element of the same place in
// the same call.
function samePointer(x: Ref<Pointer>, y: Ref<Pointer>): boolean {
  const a: Ref<PointerAt> = x.at[0]!;
  const b: Ref<PointerAt> = y.at[0]!;
  if (a.to === undefined || b.to === undefined)
    return a.to === undefined && b.to === undefined;
  return (
    a.serial === b.serial &&
    a.inArray === b.inArray &&
    a.index === b.index &&
    samePlace(a.to, b.to)
  );
}

function samePlace(a: Ref<Place>, b: Ref<Place>): boolean {
  if (a.of === "local" && b.of === "local")
    return (
      a.frame === b.frame && a.local === b.local && sameSteps(a.path, b.path)
    );
  if (a.of === "temp" && b.of === "temp")
    return (
      a.frame === b.frame && a.index === b.index && sameSteps(a.path, b.path)
    );
  return false;
}

function sameSteps(a: Ref<Step[]>, b: Ref<Step[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    const x = copyStep(a[i]!);
    const y = copyStep(b[i]!);
    if (x.kind === "field" && y.kind === "field" && x.name === y.name) continue;
    if (x.kind === "element" && y.kind === "element" && x.index === y.index)
      continue;
    return false;
  }
  return true;
}

export function isItems(v: Ref<Value>): v is Items {
  return v !== null && typeof v === "object" && v.kind === "array";
}

function isTable(v: Ref<Value>): v is Table {
  return v !== null && typeof v === "object" && v.kind === "map";
}

export function isMember(v: Ref<Value>): v is Member {
  return v !== null && typeof v === "object" && v.kind === "member";
}

function isVariant(v: Ref<Value>): v is Variant {
  return v !== null && typeof v === "object" && v.kind === "variant";
}

// A node's start or end, as a quote's spans name it.
function spanPart(v: Ref<Value>): string {
  return typeof v === "bigint" ? v.toString() : "";
}

// A copy of a value owning all its parts, as reading a value out of where it lives hands one over;
// a quote's value keeps naming its entries in the quote tables, and a `Mut` its place.
export function copyValue(v: Ref<Value>): Value {
  if (v === null || typeof v !== "object") return v;
  switch (v.kind) {
    case "record": {
      let fields = new Map<string, Value>();
      for (const [k, x] of v.fields) fields.set(k, copyValue(x));
      return { kind: "record", type: v.type, fields, quote: v.quote };
    }
    case "array":
      return {
        kind: "array",
        items: copyValues(v.items),
        quote: v.quote,
        storage: v.storage,
      };
    case "variant":
      return { kind: "variant", type: v.type, args: copyValues(v.args) };
    case "interior":
      return { kind: "interior", value: copyValue(v.value) };
    case "map": {
      let t: Table = { kind: "map", type: v.type, entries: new Map() };
      for (const [k, e] of v.entries)
        t.entries.set(k, [copyValue(e[0]), copyValue(e[1])]);
      return t;
    }
    case "member":
      return { kind: "member", type: v.type, value: copyValue(v.value) };
    case "place":
      return copyPlace(v);
    case "pointer":
      return movedTo(v, v.at[0]!.index);
  }
}

function copyNames(names: Ref<Free>): Free {
  let out: Free = new Map<string, string>();
  for (const [k, v] of names) out.set(k, v);
  return out;
}

function copyStrings(strings: Ref<Set<string>>): Set<string> {
  let out = new Set<string>();
  for (const x of strings) out.add(x);
  return out;
}

function copyValues(vs: Ref<Value[]>): Value[] {
  let out: Value[] = [];
  for (const x of vs) out.push(copyValue(x));
  return out;
}

function copyPlace(p: Ref<Place>): Place {
  switch (p.of) {
    case "local":
      return {
        kind: "place",
        of: "local",
        frame: p.frame,
        local: p.local,
        path: copySteps(p.path),
      };
    case "temp":
      return {
        kind: "place",
        of: "temp",
        frame: p.frame,
        index: p.index,
        path: copySteps(p.path),
      };
    case "accessor":
      return {
        kind: "place",
        of: "accessor",
        self: copyPlace(p.self),
        name: p.name,
        getter: p.getter,
        setter: p.setter,
        through: p.through,
        at: { start: p.at.start, end: p.at.end },
      };
    case "char":
      return {
        kind: "place",
        of: "char",
        text: p.text,
        index: p.index,
        length: p.length,
        before: p.before,
        at: { start: p.at.start, end: p.at.end },
      };
  }
}

function copySteps(steps: Ref<Step[]>): Step[] {
  let out: Step[] = [];
  for (const s of steps)
    out.push(
      s.kind === "field"
        ? { kind: "field", name: s.name }
        : { kind: "element", index: s.index },
    );
  return out;
}

// A quote's value, a record or an array inside any union's tag, marked as entry `q` of the
// quote tables.
function withQuote(v: Value, q: usize): Value {
  if (isMember(v))
    return { kind: "member", type: v.type, value: withQuote(v.value, q) };
  if (isRecord(v))
    return { kind: "record", type: v.type, fields: v.fields, quote: q };
  if (isItems(v)) return { kind: "array", items: v.items, quote: q };
  return v;
}

// Whether a value is a record or an array, inside any union's tag, which a quote marks.
function quotable(v: Ref<Value>): boolean {
  if (isMember(v)) return quotable(payload(v));
  return isRecord(v) || isItems(v);
}

// `<`, `<=`, `>` or `>=` on two values, as JavaScript compares numbers and strings.
function compared(op: string, a: Ref<Value>, b: Ref<Value>): boolean {
  if (typeof a === "string" && typeof b === "string")
    return op === "<"
      ? a < b
      : op === "<="
        ? a <= b
        : op === ">"
          ? a > b
          : a >= b;
  if (typeof a === "bigint" && typeof b === "bigint")
    return op === "<"
      ? a < b
      : op === "<="
        ? a <= b
        : op === ">"
          ? a > b
          : a >= b;
  const x = floatOfValue(a);
  const y = floatOfValue(b);
  return op === "<"
    ? x < y
    : op === "<="
      ? x <= y
      : op === ">"
        ? x > y
        : x >= y;
}

// A number a value holds, as an operator takes it.
function numberOf(v: Ref<Value>): bigint | f64 {
  if (typeof v === "bigint") return v;
  if (typeof v === "number") return v;
  return 0;
}

function floatOfValue(v: Ref<Value>): f64 {
  if (typeof v === "number") return v;
  if (typeof v === "bigint") return toFloat(v);
  return 0.0 / 0.0;
}

function bigOfValue(v: Ref<Value>): bigint {
  return typeof v === "bigint" ? v : 0n;
}

// A dictionary key that is an integer index, which JavaScript lists first.
function integerKey(k: Ref<Value>): f64 | undefined {
  if (typeof k !== "string" || !/^(0|[1-9]\d*)$/.test(k)) return undefined;
  const n = Number(k)!;
  return n < 4294967295 ? n : undefined;
}

// A value without its parts, for what asks where one is rather than what it holds: an array as its
// length, an object with the `Mut`s among its fields alone.
function outline(v: Ref<Value>): Value {
  if (isItems(v)) return BigInt(v.items.length);
  if (isMember(v))
    return { kind: "member", type: v.type, value: outline(v.value) };
  if (!isRecord(v)) return copyValue(v);
  let fields = new Map<string, Value>();
  for (const [k, x] of v.fields) if (isPlace(x)) fields.set(k, copyPlace(x));
  return { kind: "record", type: v.type, fields };
}

// What is at the end of `path` in `v`, or its outline when `brief`, or a `Mut` met on the way with
// the steps left after it.
type Followed =
  | { kind: "value"; value: Value }
  | { kind: "through"; place: Place; rest: Step[] };

function follow(
  v: Ref<Value>,
  path: Ref<Step[]>,
  i: usize,
  brief: boolean,
): Followed {
  if (i === path.length)
    return { kind: "value", value: brief ? outline(v) : copyValue(v) };
  if (isPlace(v)) {
    let rest: Step[] = [];
    for (let j = i; j < path.length; j++) rest.push(copyStep(path[j]!));
    return { kind: "through", place: copyPlace(v), rest };
  }
  if (isMember(v)) return follow(v.value, path, i, brief);
  const step = copyStep(path[i]!);
  if (step.kind === "field" && isRecord(v)) {
    // Looked for in turn, as `get` would copy the field whole.
    for (const [name, x] of v.fields)
      if (name === step.name) return follow(x, path, i + 1, brief);
  }
  if (step.kind === "element" && isItems(v)) {
    const at = toIndex(step.index);
    if (at < v.items.length) return follow(v.items[at], path, i + 1, brief);
  }
  return { kind: "value", value: undefined };
}

// `held` with `v` put at the end of `path`. A union's tag is kept on the way, and at the end
// too when `inner`, as when a call changes the value inside it.
function placed(
  held: Value,
  path: Ref<Step[]>,
  i: usize,
  v: Value,
  inner: boolean,
): Value {
  if (isMember(held) && (i < path.length || inner))
    return {
      kind: "member",
      type: held.type,
      value: placed(held.value, path, i, v, inner),
    };
  if (i === path.length) return v;
  const step = copyStep(path[i]!);
  if (step.kind === "field" && isRecord(held)) {
    putIn(held.fields, step.name, path, i + 1, v, inner);
    return held;
  }
  if (step.kind === "element" && isItems(held)) {
    const at = toIndex(step.index);
    // Taken out while it changes, so nothing is copied.
    let taken = held.items.splice(at as i64, 1, null);
    const old = taken.pop() ?? null;
    held.items[at] = placed(old, path, i + 1, v, inner);
    return held;
  }
  return held;
}

// Puts `v` at the end of `path` in what `held` has for `key`, changed where the Map holds it.
function putIn<K>(
  held: Mut<Map<K, Value>>,
  key: K,
  path: Ref<Step[]>,
  i: usize,
  v: Value,
  inner: boolean,
): void {
  if (!held.has(key.clone())) {
    held.set(key, placed(undefined, path, i, v, inner));
    return;
  }
  let given: Value[] = [v];
  held.update(key, (x: Mut<Value>) => {
    x = placed(replace<Value>(x, null), path, i, given.pop(), inner);
  });
}

type Peeked =
  | { kind: "items" }
  | { kind: "table"; tableType: MapType }
  | { kind: "through"; place: Place; rest: Step[] }
  | { kind: "other" };

function peekTarget(v: Ref<Value>, path: Ref<Step[]>, i: usize): Peeked {
  if (isPlace(v)) {
    let rest: Step[] = [];
    for (let j = i; j < path.length; j++) rest.push(copyStep(path[j]!));
    return { kind: "through", place: copyPlace(v), rest };
  }
  if (isMember(v)) return peekTarget(v.value, path, i);
  if (i === path.length) {
    if (isItems(v)) return { kind: "items" };
    if (isTable(v)) return { kind: "table", tableType: v.type };
    return { kind: "other" };
  }
  const step = copyStep(path[i]!);
  if (step.kind === "field" && isRecord(v)) {
    for (const [name, x] of v.fields)
      if (name === step.name) return peekTarget(x, path, i + 1);
  }
  if (step.kind === "element" && isItems(v)) {
    const at = toIndex(step.index);
    if (at < v.items.length) return peekTarget(v.items[at], path, i + 1);
  }
  return { kind: "other" };
}

function pushAt(
  held: Value,
  path: Ref<Step[]>,
  i: usize,
  added: Value[],
): Value {
  if (isMember(held))
    return {
      kind: "member",
      type: held.type,
      value: pushAt(held.value, path, i, added),
    };
  if (i === path.length) {
    if (isItems(held)) {
      let items = added;
      items.reverse();
      while (items.length > 0) held.items.push(items.pop()!);
      held.storage = undefined;
    }
    return held;
  }
  const step = copyStep(path[i]!);
  if (step.kind === "field" && isRecord(held)) {
    pushIn(held.fields, step.name, path, i + 1, added);
    return held;
  }
  if (step.kind === "element" && isItems(held)) {
    const at = toIndex(step.index);
    let taken = held.items.splice(at as i64, 1, null);
    const old = taken.pop() ?? null;
    held.items[at] = pushAt(old, path, i + 1, added);
    return held;
  }
  return held;
}

function pushIn<K>(
  held: Mut<Map<K, Value>>,
  key: K,
  path: Ref<Step[]>,
  i: usize,
  added: Value[],
): void {
  let box: Value[][] = [added];
  held.update(key, (x: Mut<Value>) => {
    x = pushAt(replace<Value>(x, null), path, i, box.pop()!);
  });
}

function putEntryAt(
  held: Value,
  path: Ref<Step[]>,
  i: usize,
  name: string,
  keyVal: Value,
  val: Value,
): Value {
  if (isMember(held))
    return {
      kind: "member",
      type: held.type,
      value: putEntryAt(held.value, path, i, name, keyVal, val),
    };
  if (i === path.length) {
    if (isTable(held)) {
      const was = held.entries.get(name);
      const key: Value = was !== undefined ? copyValue(was[0]) : keyVal;
      held.entries.set(name, [key, val]);
    }
    return held;
  }
  const step = copyStep(path[i]!);
  if (step.kind === "field" && isRecord(held)) {
    putEntryIn(held.fields, step.name, path, i + 1, name, keyVal, val);
    return held;
  }
  if (step.kind === "element" && isItems(held)) {
    const at = toIndex(step.index);
    let taken = held.items.splice(at as i64, 1, null);
    const old = taken.pop() ?? null;
    held.items[at] = putEntryAt(old, path, i + 1, name, keyVal, val);
    return held;
  }
  return held;
}

function putEntryIn<K>(
  held: Mut<Map<K, Value>>,
  key: K,
  path: Ref<Step[]>,
  i: usize,
  name: string,
  keyVal: Value,
  val: Value,
): void {
  let box: [Value, Value][] = [[keyVal, val]];
  held.update(key, (x: Mut<Value>) => {
    const [kv, v] = box.pop()!;
    x = putEntryAt(replace<Value>(x, null), path, i, name, kv, v);
  });
}

function expressionKind(kind: string): string {
  switch (kind) {
    case "arrow":
      return "closure";
    case "function":
      return "function";
    case "class":
      return "class";
    case "await":
      return "await";
    case "jsx":
      return "JSX";
    case "import":
      return "dynamic import";
    case "meta":
      return "import.meta";
    case "super":
      return "super";
    case "spread":
      return "spread";
    case "sequence":
      return "comma";
    default:
      return kind;
  }
}

function copyStep(s: Ref<Step>): Step {
  return s.kind === "field"
    ? { kind: "field", name: s.name }
    : { kind: "element", index: s.index };
}

// An argument a string method is given: an integer, as an index or count, or a string.
function bigArg(args: Ref<Value[]>, i: usize): bigint {
  return i < args.length ? bigOfValue(args[i]) : 0n;
}

function intArg(args: Ref<Value[]>, i: usize): i64 {
  return Number(bigArg(args, i).toString())! as i64;
}

function textArg(args: Ref<Value[]>, i: usize): string {
  if (i >= args.length) return "undefined";
  const v = copyValue(args[i]);
  return typeof v === "string" ? v : "undefined";
}

// `===` on two values that are neither records, arrays nor variants: equal primitives; a table or
// an interior is never `===` another value, as at run time.
function samePrimitive(a: Ref<Value>, b: Ref<Value>): boolean {
  if (typeof a === "bigint" && typeof b === "bigint") return a === b;
  if (typeof a === "string" && typeof b === "string") return a === b;
  if (typeof a === "boolean" && typeof b === "boolean") return a === b;
  if (a === null || a === undefined)
    return b === null || b === undefined ? a === b : false;
  return false;
}

// A part of a table's key, led by its length.
function keyPart(name: string): string {
  return `${name.length}:${name}`;
}

// The float a value is, through any union's tag.
function floatIn(v: Ref<Value>): f64 | undefined {
  if (isMember(v)) return floatIn(v.value);
  return typeof v === "number" ? v : undefined;
}

// The number literal of `to` that a check found a float to be, as `x === 1` does of an x that may
// be an f64, or undefined where `to` takes floats.
function literalOfFloat(
  typing: Ref<Typing>,
  x: f64,
  to: Type,
): LiteralType | undefined {
  let found: LiteralType | undefined = undefined;
  let members = membersOf(typing, to);
  if (members.length === 0) members.push(to);
  for (const m of members) {
    if (isFloat(typing.plainOf(m))) return undefined;
    const r = typing.recOf(m);
    if (r?.kind !== "literal" || typeof r.value !== "bigint") continue;
    if (toFloat(r.value) === x) found = m as LiteralType;
  }
  return found;
}

// Two numbers of different kinds, equal by value: integers exactly, and as floats when one is.
function sameNumber(
  a: Ref<Value>,
  b: Ref<Value>,
  floats: FloatEquality,
): boolean {
  if (typeof a === "bigint" && typeof b === "bigint") return a === b;
  const [x, y] = [floatOfValue(a), floatOfValue(b)];
  return equalFloats(x, y, floats);
}

function equalFloats(x: f64, y: f64, floats: FloatEquality): boolean {
  if (floats === "same") return Object.is(x, y);
  return x === y || (floats === "zero" && x !== x && y !== y);
}

// `b` as an unsigned integer of `bits` bits.
function unsigned(b: bigint, bits: usize): bigint {
  const size = 1n << BigInt(bits);
  const r = b % size;
  return r < 0n ? r + size : r;
}

// The name an identifier's record gives, through any union's tag.
function identName(v: Ref<Value>): Value | undefined {
  if (isMember(v)) return identName(payload(v));
  if (isRecord(v) && v.fields.get("kind") === "ident")
    return copyValue(v.fields.get("name"));
  return undefined;
}

// The string a value is, through any union's tag.
function textOf(v: Ref<Value>): string | undefined {
  if (isMember(v)) return textOf(payload(v));
  return typeof v === "string" ? v : undefined;
}

function isShort(v: Ref<Value | Short>): v is Short {
  return v !== null && typeof v === "object" && v.kind === "short";
}

function isPlace(v: Ref<Value | Short>): v is Place {
  return v !== null && typeof v === "object" && v.kind === "place";
}

// The type a reference refers to, or the type itself.
function deref(typing: Ref<Typing>, t: Type | undefined): Type | undefined {
  if (t === undefined || typeof t === "string") return t;
  const r = typing.rec(t);
  return r.kind === "ref" ? r.to : t;
}

// Names what a value of type `held` runs in a Dyn, as the checker's `dynMembers` does.
function dynKey(typing: Mut<Typing>, held: Type, dyn: Type): string {
  const to = typing.lower(dyn);
  return `${typing.keyId(held)} ${typing.keyId(to)}`;
}

// How std's req.query<T>() reads a field of the type: as "string", "integer", "float" or "boolean"
// text, every value of a repeated key when it is an array, and as null when left out if it holds null.
function queryRead(
  typing: Ref<Typing>,
  t: Type,
): { kind: string; many: boolean; empty: boolean } {
  let u = t;
  let empty = false;
  if (typeof u !== "string") {
    const r = typing.rec(u);
    if (r.kind === "union") {
      const kept = r.members.filter((m) => m !== "null");
      if (kept.length === 1 && kept.length < r.members.length) {
        u = kept[0]!;
        empty = true;
      }
    }
  }
  let many = false;
  if (typeof u !== "string") {
    const r = typing.rec(u);
    if (r.kind === "array") {
      u = r.element;
      many = true;
    }
  }
  const kind =
    u === "boolean"
      ? "boolean"
      : isInteger(u)
        ? "integer"
        : isFloat(u)
          ? "float"
          : "string";
  return { kind, many, empty };
}

// What a type argument stands for, through any type parameter an instance binds; undefined while
// it is still a parameter with nothing concrete behind it.
function concreteOf(
  typing: Ref<Typing>,
  t: Type | undefined,
): Type | undefined {
  if (t === undefined || typeof t === "string") return t;
  const r = typing.rec(t);
  if (r.kind !== "param") return t;
  return concreteOf(typing, r.concrete);
}

// The names of an enum's members, in its union's order, which is the order they were declared;
// undefined for a type that isn't members of one enum.
function memberNames(typing: Ref<Typing>, t: Type): string[] | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.rec(t);
  const members: Type[] = r.kind === "union" ? r.members : [t];
  let names: string[] = [];
  let owner: string | undefined = undefined;
  for (const m of members) {
    if (typeof m === "string") return undefined;
    const mr = typing.rec(m);
    const e =
      mr.kind === "literal" && mr.owner !== undefined
        ? mr.owner.enum
        : mr.kind === "variant"
          ? mr.enum
          : undefined;
    if (e === undefined || (owner !== undefined && owner !== e))
      return undefined;
    owner = e;
    names.push(
      mr.kind === "literal"
        ? mr.owner!.member
        : mr.kind === "variant"
          ? mr.member
          : "",
    );
  }
  return names;
}

// What a union's tag holds.
function payload(m: Ref<Member>): Ref<Value> {
  return m.value;
}

// An owned value without a union's tag.
function unwrapped(v: Value): Value {
  assert(
    !isPlace(v),
    "internal error: a place was read outside a run of the interpreter",
  );
  if (isMember(v)) return unwrapped(v.value);
  return v;
}

// Panics on an index outside a string or array of `length`, `before` counting a rest tuple's
// fixed elements in what the message says.
/** @throws {Stop} */
function checkedIndex<S extends Span>(
  i: bigint,
  length: bigint,
  before: bigint,
  at: Ref<S>,
) {
  if (i < 0n || i >= length)
    throw new Stop(
      `index out of bounds: the len is ${length + before} but the index is ${i + before}`,
      span(at),
      true,
    );
}

// Whether a type is a `Mut`, or an Option of one.
function mutable(typing: Ref<Typing>, t: Type | undefined): boolean {
  if (t === undefined || typeof t === "string") return false;
  const lent = typing.optionRef(t);
  if (lent !== undefined) return typing.rec(lent).mutable;
  const r = typing.rec(t);
  return r.kind === "ref" && r.mutable;
}

// Whether an expression casts what may name a place.
function castsPlace(e: Ref<Expr>): boolean {
  if (e.kind !== "as" && e.kind !== "satisfies") return false;
  const under = e.expr.kind;
  return (
    castsPlace(e.expr) ||
    namesPlace(e.expr) ||
    under === "conditional" ||
    under === "binary"
  );
}

// Whether an expression lent to a `Mut` names the place lent, rather than making a value or handing
// on what it wraps lends. A `!` the types make redundant says nothing of its operand's being lent.
function namesPlace(e: Ref<Expr>): boolean {
  if (e.kind === "nonNull" && redundantBang(e))
    return e.expr.kind !== "call" && e.expr.kind !== "new";
  return (
    e.kind === "ident" ||
    e.kind === "member" ||
    e.kind === "index" ||
    e.kind === "this" ||
    e.kind === "assign"
  );
}

// Whether a value is an empty Option, through any union tag it is in.
function empty(v: Ref<Value>): boolean {
  return isMember(v) ? empty(payload(v)) : v === null || v === undefined;
}

// The kind of a type's record, for a type that has one.
function kindOf(typing: Ref<Typing>, t: Type | undefined): string | undefined {
  if (t === undefined || typeof t === "string") return undefined;
  return typing.kindOf(t);
}

// A union's members, a copy the caller may hold while the typing changes.
function membersOf(typing: Ref<Typing>, t: Type): Type[] {
  if (typeof t === "string") return [];
  const r = typing.rec(t);
  if (r.kind !== "union") return [];
  let out: Type[] = [];
  for (const m of r.members) out.push(m);
  return out;
}

// The union a type's name stands for, where it holds itself, or else the type.
function unionNamed(
  typing: Ref<Typing>,
  t: Type | undefined,
): Type | undefined {
  if (t === undefined || kindOf(typing, t) !== "recursive") return t;
  const of = typing.unfold(t);
  return kindOf(typing, of) === "union" ? of : t;
}

// A value of type `given` as one of type `wanted`: entering a union it is tagged with the member its
// type is, and a union's fields and elements are tagged the same way, so each is baked as the
// member the program would hold.
function retag(
  typing: Mut<Typing>,
  value: Value,
  given: Type | undefined,
  wanted: Type | undefined,
): Value {
  const lowGiven = given === undefined ? undefined : typing.lower(given);
  const lowWanted = wanted === undefined ? undefined : typing.lower(wanted);
  const from = unionNamed(typing, lowGiven);
  const to = unionNamed(typing, lowWanted);
  // A `Mut` held in a field stays the place it points at.
  if (isPlace(value)) return value;
  // An Option of a reference that isn't empty is what the reference points to, as a reference is.
  const [lent, into] = [typing.optionRef(from), typing.optionRef(to)];
  if ((lent !== undefined || into !== undefined) && !empty(value)) {
    const was = lent !== undefined ? typing.rec(lent).to : from;
    const meant = into !== undefined ? typing.rec(into).to : to;
    return retag(typing, value, was, meant);
  }
  const toKind = kindOf(typing, to);
  const tag = isMember(value) ? value.type : undefined;
  // An unknown narrowed to a union with a number in it may hold an integer, which goes in as that.
  if (toKind === "union") {
    const n = numberFor(typing, value, tag ?? from, to as UnionType);
    if (n !== undefined) return n;
  }
  if (to === undefined || from === to)
    return toKind === "union" ? value : unwrapped(value);
  if (toKind === "union") {
    const union = to as UnionType;
    const members = membersOf(typing, union);
    if (tag !== undefined && members.includes(tag)) return value;
    let own = tag !== undefined ? unionNamed(typing, tag) : from;
    if (kindOf(typing, own) === "union")
      own = memberOf(typing, value, own as UnionType);
    const v = unwrapped(value);
    let member: Type;
    if (own !== undefined && members.includes(own)) member = own;
    else if (own !== undefined) {
      const fitting = typing.membersFor(own, union);
      member = fitting.length > 0 ? fitting[0]! : memberOf(typing, v, union);
    } else member = memberOf(typing, v, union);
    return {
      kind: "member",
      type: member,
      value: retag(typing, v, own, member),
    };
  }
  let v = unwrapped(value);
  if (isRecord(v) && (toKind === "object" || toKind === "class")) {
    let fields: { name: string; type: Type }[] = [];
    const r = typing.rec(to as Exclude<Type, string>);
    if (r.kind === "object" || r.kind === "class")
      for (const f of r.fields) fields.push({ name: f.name, type: f.type });
    // A field the value leaves out is an optional one, which is empty.
    for (const f of fields) {
      const held = v.fields.get(f.name);
      if (held === undefined && !v.fields.has(f.name)) {
        v.fields.set(f.name, retag(typing, null, "null", f.type));
        continue;
      }
      const had = typing.field(v.type, f.name);
      const was = had !== undefined ? had.type : undefined;
      v.fields.set(f.name, retag(typing, copyValue(held), was, f.type));
    }
  }
  if (isItems(v) && (toKind === "array" || toKind === "fixed")) {
    const element = elementOf(typing, from);
    const into = elementOf(typing, to);
    let items: Value[] = [];
    while (v.items.length > 0)
      items.push(retag(typing, v.items.shift() ?? null, element, into));
    v.items = items;
  }
  return v;
}

// The number `v` as a `t` where it is held as the other sort: an unknown narrowed to a number may hold
// an integer, and a float a type predicate said is an integer was told to be whole.
function turned(
  typing: Mut<Typing>,
  v: Ref<Value>,
  t: Type | undefined,
): Value {
  if (isMember(v)) return turned(typing, payload(v), t);
  if (typeof v !== "bigint" && typeof v !== "number") return undefined;
  if (t === undefined || kindOf(typing, t) === "literal") return undefined;
  const kind = typing.lower(t);
  if (typeof v === "bigint")
    return isFloat(kind) ? fit(toFloat(v), kind) : undefined;
  return isInteger(kind) ? bigOf(v) : undefined;
}

// A number held as `tag` as the member of another kind it enters `union` as, or undefined for any
// other value and where a member takes it as it is.
function numberFor(
  typing: Mut<Typing>,
  v: Ref<Value>,
  tag: Type | undefined,
  union: UnionType,
): Value {
  if (isMember(v)) return numberFor(typing, v.value, tag, union);
  if (tag === undefined || typing.membersFor(tag, union).length > 0)
    return undefined;
  const into = typing.numberInto(tag, union);
  if (into === undefined) return undefined;
  // One the kind doesn't have is a literal beside it.
  if (isInteger(into) && !isWhole(v, into)) return undefined;
  if (typeof v === "bigint")
    return {
      kind: "member",
      type: into,
      value: isInteger(into) ? v : fit(toFloat(v), into),
    };
  if (typeof v !== "number") return undefined;
  return {
    kind: "member",
    type: into,
    value: isInteger(into) ? bigOf(v) : fit(v, into),
  };
}

// An array's or fixed array's element.
function elementOf(typing: Ref<Typing>, t: Type | undefined): Type | undefined {
  if (t === undefined || typeof t === "string") return undefined;
  const r = typing.rec(t);
  return r.kind === "array" || r.kind === "fixed" ? r.element : undefined;
}

// The value an enum member's literal type stands for, or undefined for any other type.
function literalValue(typing: Ref<Typing>, type: Type | undefined): Value {
  if (type === undefined || typeof type === "string") return undefined;
  const r = typing.rec(type);
  return r.kind === "literal" && r.owner !== undefined ? r.value : undefined;
}

// Whether an expression names an enum rather than a value.
function enumName(e: Ref<Expr>): boolean {
  if (e.kind === "ident") return true;
  return e.kind === "member" && enumName(e.object);
}

function typeofValue(v: Ref<Value>): string {
  if (isMember(v)) return typeofValue(payload(v));
  if (typeof v === "bigint" || typeof v === "number") return "number";
  if (v === null) return "undefined";
  if (typeof v === "object") return "object";
  if (typeof v === "boolean") return "boolean";
  if (typeof v === "string") return "string";
  return "undefined";
}

// A copy owning all its parts, as `.clone()` makes. A clone of a quote's record is another entry
// of the quote tables, keeping its bindings and free names for a quote it is spliced into.
function cloned(tables: Mut<Tables>, v: Ref<Value>): Value {
  if (
    v === null ||
    typeof v !== "object" ||
    v.kind === "interior" ||
    v.kind === "pointer"
  )
    return copyValue(v);
  assert(
    v.kind !== "place",
    "internal error: a place was cloned outside a run of the interpreter",
  );
  if (v.kind === "member")
    return { kind: "member", type: v.type, value: cloned(tables, v.value) };
  if (v.kind === "array") {
    let items: Value[] = [];
    for (const x of v.items) items.push(cloned(tables, x));
    return { kind: "array", items };
  }
  if (v.kind === "variant") {
    let args: Value[] = [];
    for (const x of v.args) args.push(cloned(tables, x));
    return { kind: "variant", type: v.type, args };
  }
  if (v.kind === "map") {
    let t: Table = { kind: "map", type: v.type, entries: new Map() };
    for (const [k, e] of v.entries)
      t.entries.set(k, [cloned(tables, e[0]), cloned(tables, e[1])]);
    return t;
  }
  let fields = new Map<string, Value>();
  for (const [k, x] of v.fields) fields.set(k, cloned(tables, x));
  if (v.quote === undefined) return { kind: "record", type: v.type, fields };
  const was = v.quote;
  const at = nextId(tables.quoteValues);
  const scope = tables.quoteScopes.get(was);
  if (scope !== undefined) tables.quoteScopes.set(at, copyNames(scope));
  const free = tables.quoteFrees.get(was);
  if (free !== undefined) tables.quoteFrees.set(at, copyNames(free));
  const spans = tables.quotedSpans.get(was);
  if (spans !== undefined) tables.quotedSpans.set(at, copyStrings(spans));
  return { kind: "record", type: v.type, fields, quote: at };
}

// What a thrown value is, for the compile error reporting it.
function described(typing: Ref<Typing>, value: Ref<Value>): string {
  if (isMember(value)) return described(typing, payload(value));
  const v = value;
  if (isRecord(v)) {
    const r = typing.rec(v.type);
    const name = r.kind === "class" ? r.name : "an object";
    const held = v.fields.get("message");
    if (held === undefined) return name;
    const message = textOf(held);
    return message !== undefined ? `${name}: ${message}` : name;
  }
  return display(v, undefined);
}

// An integer wrapped to its type's bits, as the machine holds it.
function wrap(v: bigint, type: Integer): bigint {
  const info = integerInfo(type);
  const size = 1n << BigInt(info.bits);
  let r = v % size;
  if (r < 0n) r += size;
  return info.signed && r >= size >> 1n ? r - size : r;
}

function fit(v: f64, type: Type): f64 {
  return type === "f32" ? fround(v) : v;
}

// The f32 nearest a float, as Math.fround gives it.
function fround(v: f64): f64 {
  let held = new Float32Array(1);
  held[0] = v as f32;
  return held[0]! as f64;
}

// A bigint as the nearest float, read through its digits, which Fish and JavaScript both parse.
export function toFloat(b: bigint): f64 {
  return Number(b.toString())!;
}

// A bigint index as an array's or a string's index.
function toIndex(b: bigint): usize {
  return Number(b.toString())! as usize;
}

// A float with no fraction as a bigint, halving it into a 64-bit integer first, which leaves its
// value exact as only its exponent changes.
function bigOf(v: f64): bigint {
  let x = v;
  let shift = 0n;
  while (x >= 4611686018427387904 || x <= -4611686018427387904) {
    x = x / 2;
    shift += 1n;
  }
  return BigInt(x as i64) << shift;
}

// An integer as the f32 nearest it, rounding once, ties to even.
function toF32(v: bigint): f64 {
  const magnitude = v < 0n ? -v : v;
  const bits = magnitude.toString(2).length;
  if (bits <= 24) return fround(toFloat(v));
  const shift = BigInt(bits - 24);
  let mantissa = magnitude >> shift;
  const rest = magnitude - (mantissa << shift);
  const half = 1n << (shift - 1n);
  if (rest > half || (rest === half && (mantissa & 1n) === 1n)) mantissa += 1n;
  const rounded = fround(toFloat(mantissa << shift));
  return v < 0n ? -rounded : rounded;
}

// A value as a note shows it, after Node's `console.log`: a string as itself, or quoted inside an
// array or object, which show their items and fields.
function inspected(value: Ref<Value>, nested: boolean): string {
  if (isMember(value)) return inspected(payload(value), nested);
  const v = value;
  if (typeof v === "string") return nested ? JSON.stringify(v) : v;
  if (isItems(v))
    return v.items.length === 0
      ? "[]"
      : `[ ${v.items.map((x) => inspected(x, true)).join(", ")} ]`;
  if (isRecord(v)) {
    let fields: string[] = [];
    for (const [k, x] of v.fields) fields.push(`${k}: ${inspected(x, true)}`);
    return fields.length === 0 ? "{}" : `{ ${fields.join(", ")} }`;
  }
  return display(v, undefined);
}

// A value as `String(x)` and templates write it; an f32 as the shortest decimal naming it.
export function display(value: Ref<Value>, type: Type | undefined): string {
  if (isMember(value)) return display(payload(value), value.type);
  const v = value;
  if (typeof v === "number" && type === "f32") return shortestF32(v);
  if (typeof v === "number") return v === 0 ? "0" : String(v);
  if (v === null) return "null";
  if (typeof v === "bigint") return v.toString();
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "string") return v;
  if (typeof v === "object") return "[object Object]";
  return "undefined";
}

function shortestF32(v: f64): string {
  if (v === 0 || v - v !== 0) return v === 0 ? "0" : String(v);
  for (let digits: usize = 1; digits <= 9; digits++) {
    const near = Number(precision(v, digits))!;
    if (fround(near) === v) return String(near);
  }
  return String(v);
}

// A finite, nonzero float to `digits` significant digits, as `toPrecision` rounds it: exactly,
// halves away from zero, written as digits and a power of ten.
function precision(v: f64, digits: usize): string {
  let x = v < 0 ? -v : v;
  // `x` is `whole * 2^power` exactly.
  let power: i64 = 0;
  while (x !== Math.floor(x)) {
    x = x * 2;
    power -= 1;
  }
  let whole = bigOf(x);
  let exact: bigint;
  let ten: i64 = 0;
  if (power < 0) {
    exact = whole * 5n ** BigInt(-power);
    ten = power;
  } else exact = whole << BigInt(power);
  const text = exact.toString();
  if (text.length <= digits) return `${v < 0 ? "-" : ""}${text}e${ten}`;
  let head = digitsValue(text.slice(0, digits as i64));
  if (text.charCodeAt(digits) >= 53) head += 1n;
  const scale = (text.length as i64) - (digits as i64) + ten;
  return `${v < 0 ? "-" : ""}${String(head)}e${scale}`;
}

// A string of decimal digits as a bigint.
function digitsValue(text: string): bigint {
  let n = 0n;
  for (let i: usize = 0; i < text.length; i++)
    n = n * 10n + BigInt(text.charCodeAt(i) - 48);
  return n;
}

// A count as English writes it, its digits grouped in threes.
function grouped(n: i64): string {
  const digits = String(n);
  let out = "";
  for (let i: usize = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 === 0) out += ",";
    out += digits[i]!;
  }
  return out;
}

// Whether `kept` lists a union's member, which the union may hold in a block of its own.
function listed(typing: Ref<Typing>, kept: Ref<Type[]>, m: Type): boolean {
  return (
    kept.includes(m) ||
    kept.includes(typing.unboxed(m)) ||
    kept.includes(typing.unfold(m))
  );
}

// The type of each union's member a value is held as, the outermost first.
function tagsOf(v: Ref<Value>): Type[] {
  if (!isMember(v)) return [];
  return [v.type, ...tagsOf(payload(v))];
}

function unwrappedRef(v: Ref<Value>): Ref<Value> {
  return isMember(v) ? unwrappedRef(payload(v)) : v;
}

function cacheBody(
  bodies: Mut<Map<InstanceId, shared<{ stmts: Stmt[] }>>>,
  callee: InstanceId,
  stmts: Ref<Stmt[]>,
): shared<{ stmts: Stmt[] }> {
  if (!bodies.has(callee)) {
    bodies.set(callee, shared({ stmts: cloneStmts(stmts) }));
  }
  return bodies.get(callee)!.clone();
}

// Whether a pattern of a union `t` that takes `shapes` takes `v`, held as each of `tags`: a union may
// hold it inside another, and the shape is `t` itself where any member has it.
function holdsOne(
  typing: Mut<Typing>,
  v: Ref<Value>,
  tags: Ref<Type[]>,
  t: Type,
  shapes: Ref<Type[]>,
): boolean {
  if (listed(typing, shapes, t)) return true;
  for (const tag of tags) if (listed(typing, shapes, tag)) return true;
  if (isRecord(v) && listed(typing, shapes, v.type)) return true;
  const own = typing.unfold(tags.length > 0 ? tags[tags.length - 1]! : t);
  if (kindOf(typing, own) !== "union") return false;
  const member = memberOf(typing, v, own as UnionType);
  return listed(typing, shapes, member);
}

// The member of a union a value is when nothing says: its own type for an aggregate, the
// literal member with its value, or the member of its kind.
export function memberOf(
  typing: Mut<Typing>,
  value: Ref<Value>,
  union: UnionType,
): Type {
  const lowered = typing.lower(union);
  const target =
    kindOf(typing, lowered) === "union" ? (lowered as UnionType) : union;
  const lent = typing.optionRef(target);
  if (lent !== undefined && !empty(value)) {
    const to = typing.rec(lent).to;
    return kindOf(typing, to) === "union"
      ? memberOf(typing, value, to as UnionType)
      : to;
  }
  const m = membersOf(typing, target);
  if (isMember(value) && m.includes(value.type)) return value.type;
  if (isMember(value)) return memberOf(typing, payload(value), target);
  const v = value;
  if (v === null) return "null";
  if (isItems(v))
    return firstOfKind(
      typing,
      m,
      m.some((t) => kindOf(typing, t) === "array") ? "array" : "fixed",
    );
  if (v !== null && typeof v === "object" && v.kind === "interior")
    return firstOfKind(typing, m, "interior");
  if (isTable(v))
    return m.includes(v.type) ? v.type : firstOfKind(typing, m, "map");
  if (isRecord(v)) {
    const into = typing.membersFor(v.type, target);
    if (into.length > 0) return into[0]!;
    assert(false, "internal error: a record no member of its union holds");
  }
  if (isVariant(v)) {
    const into = typing.membersFor(v.type, target);
    if (into.length > 0) return into[0]!;
    assert(false, "internal error: a variant no member of its union holds");
  }
  for (const t of m) {
    if (typeof t === "string") continue;
    const r = typing.rec(t);
    if (r.kind === "literal" && r.value === v) return t;
  }
  if (typeof v === "bigint") {
    for (const t of m) if (isInteger(t)) return t;
    return "bigint";
  }
  if (typeof v === "number") {
    for (const t of m) if (isFloat(t)) return t;
  }
  if (typeof v === "string") return "string";
  return "boolean";
}

// The member of a union an untagged value is, or undefined where it could be more than one.
function soleMember(
  typing: Mut<Typing>,
  v: Ref<Value>,
  union: UnionType,
): Type | undefined {
  if (v === null || v === undefined) return "null";
  const members = membersOf(typing, union).filter((m) => m !== "null");
  if (members.length === 1) return members[0]!;
  const dyn = members.some((m) => kindOf(typing, m) === "dyn");
  if ((isRecord(v) || isVariant(v)) && !dyn && members.includes(v.type))
    return v.type;
  const could = members.filter((m) => mayHold(typing, m, v));
  return could.length === 1 ? could[0]! : undefined;
}

// Whether an untagged value could be one of `t`.
function mayHold(typing: Mut<Typing>, t: Type, v: Ref<Value>): boolean {
  const lowered = typing.lower(t);
  const whole = typing.unfold(lowered);
  const r = typing.recOf(whole);
  if (r?.kind === "literal") return r.value === v;
  const type = typing.plainOf(whole);
  if (typeof type === "string") {
    if (typeof v === "bigint") return isInteger(type) || type === "bigint";
    if (typeof v === "number") return isFloat(type);
    if (typeof v === "string") return type === "string";
    return typeof v === "boolean" && type === "boolean";
  }
  const kind = kindOf(typing, type);
  if (typeof v !== "object") return kind === "union";
  if (isRecord(v)) return kind === "dyn" || typing.fits(v.type, type);
  if (isVariant(v)) return typing.fits(v.type, type);
  if (isItems(v)) return kind === "array" || kind === "fixed";
  if (isTable(v)) return kind === "map";
  return true;
}

// The number or string literal of `to` that `v` equals.
function literalOfValue(
  typing: Ref<Typing>,
  v: Ref<Value>,
  to: Type,
): LiteralType | undefined {
  if (isMember(v)) return literalOfValue(typing, payload(v), to);
  if (typeof v === "number") return literalOfFloat(typing, v, to);
  if (typeof v !== "bigint" && typeof v !== "string") return undefined;
  let members = membersOf(typing, to);
  if (members.length === 0) members.push(to);
  for (const m of members) {
    const r = typing.recOf(m);
    if (r?.kind === "literal" && r.value === v) return m as LiteralType;
  }
  return undefined;
}

function hasLiterals(typing: Ref<Typing>, t: Type): boolean {
  if (kindOf(typing, t) === "literal") return true;
  return membersOf(typing, t).some((m) => kindOf(typing, m) === "literal");
}

// What a reference points to or a recursive type's block holds, each member that is a reference read
// as what it points to.
function pointedAt(typing: Mut<Typing>, t: Type): Type {
  const r = typing.recOf(t);
  if (r?.kind === "ref") return pointedAt(typing, r.to);
  if (r?.kind === "recursive") return pointedAt(typing, r.of);
  let members: Type[] = [];
  let lent = false;
  for (const m of membersOf(typing, t)) {
    if (kindOf(typing, m) === "ref") lent = true;
    members.push(deref(typing, m)!);
  }
  return lent ? typing.unionType(members) : t;
}

// How a place is written: a variable, `this`, or a field read off one.
export function placeName(x: Ref<Expr>): string {
  if (x.kind === "member") return `${placeName(x.object)}.${x.name}`;
  return x.kind === "ident" ? x.name : "this";
}

// The type `v`, of a `whole`, is held as.
function heldAs(typing: Mut<Typing>, v: Ref<Value>, whole: Type): Type {
  let tagged = whole;
  if (isMember(v)) tagged = v.type;
  else if (kindOf(typing, whole) === "union")
    tagged = memberOf(typing, v, whole as UnionType);
  return typing.lower(tagged);
}

function holdsUnknown(typing: Mut<Typing>, own: Type): boolean {
  const declared = typing.lower(own);
  const whole = pointedAt(typing, declared);
  return typing.isUnknown(whole);
}

// What the number `v`, declared `own`, is held as where a predicate's yes turns it into a kind that
// has no such number, decided as running code does.
function inexact(
  typing: Mut<Typing>,
  v: Ref<Value>,
  own: Type,
  n: Ref<Narrowing>,
): string | undefined {
  const declared = typing.lower(own);
  const whole = pointedAt(typing, declared);
  const held = heldAs(typing, v, whole);
  const named = typing.lower(n.type);
  return typing.numberInto(held, named) === undefined ||
    hasExactly(typing, v, held, named)
    ? undefined
    : typing.show(held);
}

// Whether the number `v`, held as a `held`, is turned into a kind of `named` that has exactly it.
function hasExactly(
  typing: Mut<Typing>,
  v: Ref<Value>,
  held: Type,
  named: Type,
): boolean {
  const into = typing.numberInto(held, named);
  if (into === undefined) return false;
  const x = unwrapped(copyValue(v));
  let exact = true;
  // A literal beside the kind may be the number it doesn't have.
  if (isInteger(into))
    exact = isWhole(x, into) || literalOfValue(typing, x, named) !== undefined;
  else if (typeof x === "bigint") {
    // The largest u128 is infinity as an f32, which is no integer.
    const near = into === "f32" ? toF32(x) : toFloat(x);
    exact = near - near === 0 && bigOf(near) === x;
  } else if (typeof x === "number" && into === "f32")
    exact = x !== x || fround(x) === x;
  return exact;
}

// What `v`, declared `own`, is held as where a type predicate's `answer` about it is wrong, decided
// as running code does.
function misjudged(
  typing: Mut<Typing>,
  v: Ref<Value>,
  own: Type,
  n: Ref<Narrowing>,
  answer: boolean,
): string | undefined {
  const declared = typing.lower(own);
  const whole = pointedAt(typing, declared);
  const union = kindOf(typing, whole) === "union";
  // A brand beside literals of its base is held as that base, told from them by its value, and what
  // an array or an object holds may tell of it.
  if (
    !union &&
    !isNumeric(whole) &&
    whole !== "string" &&
    (n.proves ?? []).length === 0 &&
    n.leaves === undefined
  )
    return undefined;
  const unknown = typing.isUnknown(whole);
  const held = heldAs(typing, v, whole);
  const named = typing.lower(n.type);
  const type = pointedAt(typing, named);
  let wrong: boolean;
  // The value is read as the type whatever it is held as, so only a lie is wrong, or a yes that
  // leaves the code after it nothing the value can be read as.
  if (answer)
    wrong =
      !isAmong(typing, v, held, type, true) ||
      (n.found !== undefined &&
        !leaves(typing, v, held, n.found) &&
        !leaves(typing, v, held, n.also));
  else if (
    n.left !== undefined &&
    (unknown || !union || n.forgets === true || n.converted === true)
  ) {
    // As running code does, only what the answer leaves tells of these.
    const lowered = typing.lower(n.left!);
    const left = pointedAt(typing, lowered);
    wrong =
      !isAmong(typing, v, held, left, unknown) &&
      !(n.converted === true && hasExactly(typing, v, held, left));
  } else wrong = union && isAmong(typing, v, held, type, unknown);
  const x = unwrapped(copyValue(v));
  if (answer) {
    for (const parts of n.proves ?? [])
      if (!hasTrait(typing, x, held, parts)) wrong = true;
  } else if (n.leaves !== undefined && !hasTrait(typing, x, held, n.leaves))
    wrong = true;
  return wrong ? typing.show(held) : undefined;
}

// Whether what a type predicate's yes leaves, `left`, has a kind that `v`, held as a `held`, can be
// read as.
function leaves(
  typing: Mut<Typing>,
  v: Ref<Value>,
  held: Type,
  left: Type | undefined,
): boolean {
  if (left === undefined) return false;
  const lowered = typing.lower(left);
  const type = pointedAt(typing, lowered);
  return isAmong(typing, v, held, type, true);
}

// Whether `v`, held as a `held`, is one of a type's `parts`, by its value where only that tells.
function hasTrait(
  typing: Mut<Typing>,
  v: Ref<Value>,
  held: Type,
  parts: Ref<Type[]>,
): boolean {
  if (isMember(v)) return hasTrait(typing, payload(v), held, parts);
  const traits = typing.traitsOf(held, parts);
  if (traits.length === 0) return true;
  for (const t of traits) {
    if (t.kind === "inside") {
      if (insideHolds(typing, v, held, t.type)) return true;
    } else if (
      typeof v !== "bigint" &&
      typeof v !== "number" &&
      typeof v !== "string"
    )
      return true;
    else if (t.kind === "refine") {
      if (refinementHolds(t.refine, v)) return true;
    } else if (t.kind === "pattern") {
      if (typeof v === "string" && typing.holesFit(v, t.quasis, t.holes))
        return true;
    } else if (literalOfValue(typing, v, t.type) !== undefined) return true;
  }
  return false;
}

// Whether everything in `v`, an array, a Map, a Set, a tuple or an object held as `held`, is what a
// `part` holds, by its value.
function insideHolds(
  typing: Mut<Typing>,
  v: Ref<Value>,
  held: Type,
  part: Type,
): boolean {
  if (v === null || typeof v !== "object") return true;
  if (isMember(v)) return insideHolds(typing, payload(v), held, part);
  const h = typing.recOf(held);
  const p = typing.recOf(part);
  if (v.kind === "array" && (h?.kind === "array" || h?.kind === "fixed")) {
    if (p?.kind !== "array" && p?.kind !== "fixed") return true;
    for (const x of v.items)
      if (!partHolds(typing, x, h.element, p.element)) return false;
  } else if (v.kind === "map" && h?.kind === "map" && p?.kind === "map") {
    for (const [k, x] of v.entries.values())
      if (
        !partHolds(typing, k, h.key, p.key) ||
        (!h.set && !partHolds(typing, x, h.value, p.value))
      )
        return false;
  } else if (v.kind === "record" && p?.kind === "object")
    for (const f of p.fields) {
      const own = typing.field(held as ObjectType, f.name);
      const x = v.fields.get(f.name);
      if (own === undefined || x === undefined) continue;
      if (!partHolds(typing, x, own.type, f.type)) return false;
    }
  return true;
}

// The same of one such part, declared an `own`, which a `part` holds as a `wants`.
function partHolds(
  typing: Mut<Typing>,
  x: Ref<Value>,
  own: Type,
  wants: Type,
): boolean {
  const low = typing.lower(own);
  const whole = pointedAt(typing, low);
  const held = heldAs(typing, x, whole);
  const parts = typing.heldParts(wants);
  return hasTrait(typing, x, held, parts);
}

// Whether `v`, held as a `held`, is one of `t`: by its type, or by equalling a literal, which no
// `bigint` does. An unknown gives any number as JavaScript's `number`, a whole one as an integer and
// one it has exactly as an `f32`.
function isAmong(
  typing: Mut<Typing>,
  v: Ref<Value>,
  held: Type,
  t: Type,
  unknown: boolean,
): boolean {
  if (typing.fits(held, t) || (unknown && typing.unknownGives(held, t)))
    return true;
  if (isMember(v)) return isAmong(typing, payload(v), held, t, unknown);
  if (held === "bigint") return false;
  // Only a value held as a plain number or string is told by its value to be another type's literal.
  const valued = unknown || isNumeric(held) || held === "string";
  let members = membersOf(typing, t);
  if (members.length === 0) members.push(t);
  for (const m of members) {
    const r = typing.recOf(m);
    if (r?.kind === "literal") {
      if (!valued) continue;
      if (typeof v === "number" && typeof r.value === "bigint") {
        if (toFloat(r.value) === v) return true;
      } else if (r.value === v) return true;
    } else if (
      unknown &&
      (m === "f64"
        ? typeof v === "bigint" || typeof v === "number"
        : m === "f32"
          ? isSingle(v)
          : m === "string"
            ? typeof v === "string"
            : isInteger(m) && isWhole(v, m))
    )
      return true;
  }
  return false;
}

// Whether an `f32` has exactly the number `v`.
function isSingle(v: Ref<Value>): boolean {
  if (typeof v === "number") return v !== v || fround(v) === v;
  const near = typeof v === "bigint" ? toF32(v) : 1.0 / 0.0;
  // The largest `u128` is nearest infinity.
  return near - near === 0 && bigOf(near) === bigOfValue(v);
}

// Whether the number `v` is a whole one in the range of `to`.
function isWhole(v: Ref<Value>, to: Integer): boolean {
  if (typeof v !== "bigint" && typeof v !== "number") return false;
  if (typeof v === "number" && (v - v !== 0 || v !== Math.floor(v)))
    return false;
  const n = typeof v === "bigint" ? v : bigOf(v);
  return wrap(n, to) === n;
}

// Whether `t` has only literals, and none is the number or string `v`, which a type predicate that
// answered wrongly leaves.
function noLiteralOf(
  typing: Ref<Typing>,
  v: Ref<Value>,
  t: Type | undefined,
): boolean {
  if (t === undefined || !hasLiterals(typing, t)) return false;
  if (isMember(v)) return noLiteralOf(typing, payload(v), t);
  if (typeof v !== "number" && typeof v !== "bigint" && typeof v !== "string")
    return false;
  const only = membersOf(typing, t).every(
    (m) => m === "null" || kindOf(typing, m) === "literal",
  );
  return only && literalOfValue(typing, v, t) === undefined;
}

// The first of a union's members whose record is of `kind`.
function firstOfKind(
  typing: Ref<Typing>,
  members: Ref<Type[]>,
  kind: string,
): Type {
  for (const t of members) if (kindOf(typing, t) === kind) return t;
  assert(false, `internal error: a union with no ${kind} member holds one`);
  return "never";
}

// The number naming a quote's value in the quote tables, when it is one or a clone of one.
// The quotes a splice's value holds: itself, or each statement of an array spliced into a list of
// statements, which share their bindings with the quote around them as one quote does.
function quotesIn(v: Ref<Value>): Value[] {
  if (isItems(v) && v.quote === undefined) return copyValues(v.items);
  return [copyValue(v)];
}

function quoteOf(v: Ref<Value>): usize | undefined {
  if (isMember(v)) return quoteOf(payload(v));
  if (isRecord(v)) return v.quote;
  if (isItems(v)) return v.quote;
  return undefined;
}

// The value inside a union's tag, for baking.
export function untagged(v: Value): Value {
  return unwrapped(v);
}

// Strips redundant non-null assertions around a target expression.
function unwrapBang<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  return e.kind === "nonNull" && redundantBang(e) ? unwrapBang(e.expr) : e;
}
