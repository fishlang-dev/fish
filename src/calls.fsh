import {
  barredKey,
  readsFor,
  type SqlSchemaFile,
  type Category,
} from "./compilation.fsh";
import { checkQuery, parseSchema, type SqlType } from "./sql.fsh";
import {
  FILE_SPAN,
  fileIndexAt,
  stdModuleAt,
  textAt,
  writtenAt,
  writtenSpan,
  type SourceFile,
} from "./program.fsh";
import { rustClassOf } from "./rust.fsh";
import { chainFrom, cloneSignature, inheritedId } from "./classes.fsh";
import { catalogued, CompileError, noted } from "./diag.fsh";
import { didYouMean, suggestion } from "./suggest.fsh";
import type { BinaryOp, Expr, Param, Span, Stmt, TypeNode } from "./parser.fsh";
import { made } from "./match.fsh";
import { fields } from "./resolve.fsh";
import {
  ASYNC_DISPOSE,
  ASYNC_ITERATOR,
  DISPOSE,
  ITERATOR,
  isFloat,
  isInteger,
  isNumeric,
  leastArgs,
  literalBase,
  TypeMap,
  TypeSet,
  type DynType,
  type FutureType,
  type InterfaceType,
  type Typing,
} from "./typing.fsh";
import type {
  DynRecord,
  ArrayType,
  Bound,
  ClassType,
  Method,
  ClosureType,
  Field,
  CallbackType,
  FunctionType,
  LiteralType,
  ObjectType,
  RefType,
  Type,
  UnionType,
} from "./typing.fsh";
import { substituted, typeParamsOf } from "./generics.fsh";
import { unsupported } from "./unsupported.fsh";
import { isAsyncIteratorKey, isIteratorKey, unknownKey } from "./keys.fsh";
import { STD_BASE } from "./std.fsh";
import {
  parseArgsArgs,
  typedParseArgs,
  writtenCommands,
  writtenFields,
} from "./parseargs.fsh";
import { loadEnvCall } from "./loadenv.fsh";
import { objectsCall, parseCsvCall, recordsCall } from "./csv.fsh";
import {
  parseTomlCall,
  readTextNow,
  tomlConstant,
  tomlShape,
  toTomlCall,
} from "./tomlread.fsh";
import { holesOf, quoted } from "./quote.fsh";
import { foreignDefaults, holdsNull } from "./defaults.fsh";
import {
  NEW_TARGET,
  type Arenas,
  type BodyId,
  type ClassId,
  type LocalId,
  type Body,
  changesIn,
  lentOnOf,
} from "./arenas.fsh";
import { nextId, NodeSet, walkWhile } from "./nodes.fsh";
import { cloneExpr, cloneParam, cloneTypeNode, idOfExpr } from "./rebuild.fsh";
import {
  type Call,
  type Context,
  ROUTE_METHODS,
  arity,
  bitIntrinsic,
  isClassType,
  makesPromise,
  renumbered,
  routerState,
  spanned,
  genericIn,
  boundFunction,
  callNode,
  cloneElements,
  cloneTypeNodes,
  disposedByHand,
  isArray,
  isRefType,
  keyText,
  kindOf,
  literalKey,
  notByHand,
  optionalFunction,
  printable,
  recOf,
  formatPlan,
  stringLike,
  withArgs,
  constParams,
} from "./context.fsh";
import { Expecting, madeLiteral } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { definedClasses, readStylesheet } from "./css.fsh";
import {
  expectationCall,
  fakeOverridesExpr,
  inlineSourceHash,
  isFakeWrapped,
  type InlineSite,
  type MatchField,
} from "./matchers.fsh";

// Extracts recursive field structure from an object literal for `toMatchObject`.
function objectLiteralMatchFields(e: Ref<Expr>): MatchField[] | undefined {
  if (e.kind !== "object") return undefined;
  let out: MatchField[] = [];
  for (const p of e.props) {
    if (p.kind !== "property") return undefined;
    const key = keyText(p.key);
    if (key === "") return undefined;
    if (p.value.kind === "object") {
      const sub = objectLiteralMatchFields(p.value);
      if (sub === undefined) return undefined;
      out.push({ name: key, nested: sub });
    } else {
      out.push({ name: key, nested: [] });
    }
  }
  return out;
}

// Extracts recursive field structure from an object or class type for `toMatchObject`.
function typeMatchFields(
  typing: Ref<Typing>,
  t: Type,
  depth: usize,
): MatchField[] | undefined {
  if (depth > 8) return undefined;
  const r = recOf(typing, t);
  if (r === undefined) return undefined;
  if (r.kind === "object" && r.tuple !== true) {
    let out: MatchField[] = [];
    for (const f of r.fields) {
      const sub = typeMatchFields(typing, f.type, depth + 1);
      let nested: MatchField[] = [];
      if (sub !== undefined) nested = sub;
      out.push({ name: f.name, nested });
    }
    return out;
  }
  if (r.kind === "class" && r.fields.length > 0) {
    let out: MatchField[] = [];
    for (const f of r.fields) {
      if (f.access !== undefined && f.access !== "public") continue;
      const sub = typeMatchFields(typing, f.type, depth + 1);
      let nested: MatchField[] = [];
      if (sub !== undefined) nested = sub;
      out.push({ name: f.name, nested });
    }
    return out;
  }
  return undefined;
}

// Whether a type still holds an unsubstituted type parameter anywhere inside it, including
// inside references and function signatures.
function hasOpenParam(typing: Ref<Typing>, start: Type): boolean {
  let seen = new TypeSet<Type>();
  let stack: Type[] = [start];
  while (stack.length > 0) {
    const t = stack.pop()!;
    if (typeof t === "string") continue;
    if (seen.has(t)) continue;
    seen.add(t);
    const r = typing.recRef(t);
    if (r.kind === "param") {
      if (r.concrete === undefined) return true;
      stack.push(r.concrete);
    } else if (r.kind === "ref") stack.push(r.to);
    else if (r.kind === "union") {
      for (const m of r.members) stack.push(m);
    } else if (r.kind === "array" || r.kind === "fixed") stack.push(r.element);
    else if (r.kind === "map") {
      stack.push(r.key);
      stack.push(r.value);
    } else if (r.kind === "object" || r.kind === "variant") {
      for (const f of r.fields) stack.push(f.type);
    } else if (r.kind === "dyn") {
      const callable = typing.callableOf.get(r.of);
      if (callable !== undefined) stack.push(callable);
      else stack.push(r.of);
    } else if (r.kind === "function") {
      for (const p of r.params) stack.push(p);
      stack.push(r.returns);
      if (r.throws !== undefined) stack.push(r.throws);
    } else if (r.kind === "interface") {
      for (const f of r.fields) stack.push(f.type);
      for (const m of r.methods) {
        for (const p of m.params) stack.push(p);
        stack.push(m.returns);
        if (m.throws !== undefined) stack.push(m.throws);
      }
    }
  }
  return false;
}

// Calls: what a callee is and what it returns, arrows given where a function is wanted, generic
// functions as values, nested functions and closures.
// std:math's bit operations, which take any integer type.
const BIT_FUNCTIONS = [
  "countOnes",
  "leadingZeros",
  "trailingZeros",
  "rotateLeft",
  "rotateRight",
  "swapBytes",
];

// std's functions that aren't async but keep their callback to call it later.
const KEEPS_CALLBACK = ["nextTick", "debounce", "throttle"];

export class Calls<C extends Context> {
  ctx: Mut<C>;

  constructor(ctx: Mut<C>) {
    this.ctx = ctx;
  }

  typing(): Ref<Typing> {
    return this.ctx.typing();
  }

  expecting(this: Mut<this>): Expecting<C> {
    return new Expecting(this.ctx);
  }

  receivers(this: Mut<this>): Receivers<C> {
    return new Receivers(this.ctx);
  }

  interop(this: Mut<this>): Interop<C> {
    return new Interop(this.ctx);
  }

  builtins(this: Mut<this>): Builtins<C> {
    return new Builtins(this.ctx);
  }

  /** @throws {CompileError} */
  callSpread(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    // The catch made around a route's handler answers with the helper its error's type picks.
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "router caught" &&
      e.args.length === 1
    ) {
      const name = this.interop().caughtBy(e.args[0]!);
      const tables = this.ctx.tables();
      const named = tables.rewrites.replace(
        { id: idOfExpr(e.callee) },
        {
          id: 0,
          kind: "ident",
          name,
          start: e.callee.start,
          end: e.callee.end,
        },
      );
      const made = this.ctx
        .tables()
        .rewrites.replace(e, { ...callNode(e), callee: cloneExpr(named) });
      if (made.kind === "call") return this.callNamed(made);
    }
    const variant = this.ctx.view().promiseVariants.get(e);
    if (variant !== undefined) {
      const given = this.ctx.resolveType(variant.typeArgs[0]!);
      const nothing = this.ctx.tables().typing.lower(given) === "void";
      const tables = this.ctx.tables();
      const named = tables.rewrites.replace(
        { id: idOfExpr(e.callee) },
        {
          id: 0,
          kind: "ident",
          name: nothing ? `${variant.name} void` : variant.name,
          start: e.callee.start,
          end: e.callee.end,
        },
      );
      const later = this.ctx.tables();
      const made = later.rewrites.replace(e, {
        ...callNode(e),
        callee: cloneExpr(named),
        typeArgs: cloneTypeNodes(
          nothing ? variant.typeArgs.slice(1) : variant.typeArgs,
        ),
      });
      if (made.kind === "call") return this.callNamed(made);
    }
    return this.callNamed(e);
  }

  /** @throws {CompileError} */
  callNamed(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const result = this.callee(e);
    // A call checked as another form, as `isDeepStrictEqual` is, has its own type already.
    const now = this.ctx.tables().rewrites.rewritten(e);
    if (now === undefined) return this.callResult(e, result);
    return now.kind === "call" ? this.callResult(now, result) : result;
  }

  /** @throws {CompileError} */
  private callResult(
    this: Mut<this>,
    e: Ref<Call>,
    result: { type: Type; what: string },
  ): { type: Type; what: string } {
    if (this.ctx.held().optionalCallables?.has(e) === true)
      return {
        type:
          result.type === "void"
            ? "void"
            : this.receivers().optional(result.type, {
                start: e.start,
                end: e.end,
              }),
        what: result.what,
      };
    if (e.optional && !this.ctx.view().optionalCalls.has(e))
      throw unsupported("unsupported.optionalCalls", e);
    if (
      e.callee.kind !== "member" ||
      !(this.receivers().linked(e.callee) || e.optional) ||
      result.type === "void"
    )
      return result;
    return {
      type: this.receivers().optional(result.type, {
        start: e.start,
        end: e.end,
      }),
      what: result.what,
    };
  }

  // `super(...)`: the base class's constructor run on this object.
  /** @throws {CompileError} */
  superCalled(
    this: Mut<this>,
    e: Ref<Call>,
    constructor: BodyId,
  ): { type: Type; what: string } {
    this.expectFrom(constructor, e.args);
    let argTypes: Type[] = [];
    for (const a of e.args) argTypes.push(this.ctx.value(a));
    const noTypeArgs: TypeNode[] = [];
    const baseType = this.ctx.view().arenas.bodyOf(constructor).self!.type;
    const baseId = this.ctx.classOf(baseType);
    const currentTarget =
      (this.ctx.instance().bindings.get(NEW_TARGET) as ClassType | undefined) ??
      this.ctx.st.self!.type;
    const target =
      currentTarget !== baseType &&
      constructorUsesNewTarget(this.ctx.view().arenas, baseId)
        ? currentTarget
        : undefined;
    const instance = this.ctx.instantiate(
      constructor,
      noTypeArgs,
      e.args,
      argTypes.slice(),
      e,
      target,
    );
    this.ctx.args(e.args, argTypes, instance, e);
    this.ctx.calls().set(e, instance);
    const error = this.ctx.errorOf(instance);
    if (error !== undefined) this.ctx.raise(e, error, "'super'");
    return { type: "void", what: "'super'" };
  }

  // The call `spawnBlocking` makes of a function it was given by name or value must take no
  // arguments and give no Promise.
  /** @throws {CompileError} */
  blockingRun(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "ident" }>>,
  ): void {
    const sync = catalogued(
      "E0305",
      "expr.spawnBlockingSync",
      [],
      callee.start,
      callee.end,
    );
    const declared =
      this.ctx.lookup(callee.name, undefined) === undefined
        ? this.ctx.view().arenas.bodyOf(this.ctx.byName().get(callee.name))
        : undefined;
    let wrong: CompileError | undefined;
    if (declared !== undefined) {
      let needed: usize = 0;
      for (const p of declared.params)
        if (!p.optional && p.default === undefined && !p.rest) needed++;
      wrong =
        declared.async === true
          ? sync
          : needed > 0
            ? catalogued(
                "E0305",
                "expr.spawnBlockingTakes",
                [`${needed}`],
                callee.start,
                callee.end,
              )
            : undefined;
    } else {
      const t = this.ctx.value(callee);
      const through = this.expecting().heldBy(t)!;
      const r = recOf(this.typing(), through);
      const callable = this.expecting().isCallable(through);
      const stored = callable
        ? this.typing().callableOf.get((r as DynRecord).of)
        : undefined;
      const fn = callable
        ? recOf(this.typing(), stored)
        : r?.kind === "closure" || r?.kind === "function"
          ? r
          : undefined;
      wrong =
        fn?.kind !== "closure" && fn?.kind !== "function"
          ? catalogued(
              "E0305",
              "expr.spawnBlockingFunction",
              [this.typing().show(t)],
              callee.start,
              callee.end,
            )
          : fn.params.length > 0
            ? catalogued(
                "E0305",
                "expr.spawnBlockingTakes",
                [`${fn.params.length}`],
                callee.start,
                callee.end,
              )
            : kindOf(this.typing(), fn.returns) === "future"
              ? sync
              : undefined;
    }
    if (wrong !== undefined) throw wrong;
  }

  /** @throws {CompileError} */
  private callee(
    this: Mut<this>,
    given: Ref<Call>,
  ): { type: Type; what: string } {
    // `c[Symbol.iterator]()` and `c[Symbol.asyncIterator]()` call the method that key names.
    const now = this.ctx.tables().rewrites.rewritten(given.callee);
    if (now !== undefined) notByHand(now);
    else notByHand(given.callee);
    const keyed =
      now !== undefined
        ? this.iteratorCallee(given, now)
        : this.iteratorCallee(given, given.callee);
    if (keyed !== undefined && keyed.kind === "call")
      return this.calleeKeyed(keyed);
    return this.calleeKeyed(given);
  }

  // A call whose callee is `c[Symbol.iterator]` or `c[Symbol.asyncIterator]`, made a call of the
  // method that key names.
  private iteratorCallee(
    this: Mut<this>,
    e: Ref<Call>,
    key: Ref<Expr>,
  ): Expr | undefined {
    if (
      key.kind !== "index" ||
      !(isIteratorKey(key.index) || isAsyncIteratorKey(key.index))
    )
      return undefined;
    const tables = this.ctx.tables();
    const member = tables.rewrites.replace(key, {
      id: 0,
      kind: "member",
      object: cloneExpr(key.object),
      name: isIteratorKey(key.index) ? ITERATOR : ASYNC_ITERATOR,
      optional: key.optional,
      start: key.start,
      end: key.end,
    });
    const later = this.ctx.tables();
    return later.rewrites.replace(e, {
      ...callNode(e),
      callee: cloneExpr(member),
    });
  }

  /** @throws {CompileError} */
  private calleeKeyed(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    // `t[0](x)` calls a tuple's element, as a field holding a callable is called.
    this.untuple(e.callee);
    const now = this.ctx.tables().rewrites.rewritten(e.callee);
    if (now !== undefined) {
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, {
        ...callNode(e),
        callee: cloneExpr(now),
      });
      if (made.kind === "call") return this.ctx.calleeNow(made);
    }
    return this.ctx.calleeNow(e);
  }

  // std:math's `countOnes(x)` and its kin on x's own integer type: the counts give a u32, and a
  // rotation takes its amount as a u32, as the overflow-named shifts do.
  /** @throws {CompileError} */
  bitCall(
    this: Mut<this>,
    args: Ref<Expr[]>,
    name: string,
    at: Span,
    shown: string = name,
  ): Type {
    const rotate = name === "rotateLeft" || name === "rotateRight";
    if (
      args.length !== (rotate ? 2 : 1) ||
      args[0]!.kind === "spread" ||
      args.at(-1)!.kind === "spread"
    )
      throw catalogued(
        "E0504",
        rotate ? "expr.bitRotateArgs" : "expr.bitArgs",
        [shown],
        at.start,
        at.end,
      );
    const x: Ref<Expr> = args[0]!;
    // The type is taken from the body's table, since the one `read` gives lives only as long as
    // the call being checked, and this one is returned.
    this.ctx.read(x);
    const t = this.ctx.tables().typing.lower(this.ctx.held().types.get(x)!);
    if (!isInteger(t))
      throw catalogued(
        "E0111",
        "expr.bitInteger",
        [shown, this.typing().show(t)],
        x.start,
        x.end,
      );
    if (rotate) {
      const by: Ref<Expr> = args[1]!;
      const n = this.ctx.read(by);
      if (n !== "u32" && !this.ctx.takesNumber(by, "u32"))
        throw catalogued(
          "E0111",
          "expr.bitRotateBy",
          [shown, this.typing().show(n)],
          by.start,
          by.end,
        );
    }
    return rotate || name === "swapBytes" ? t : "u32";
  }

  // Branch-hint intrinsics: `likely(cond)` and `unlikely(cond)` return `cond` with an LLVM expect
  // hint, and `assume(cond)` (inside `unsafe`) emits `@llvm.assume(cond)` returning `void`.
  /** @throws {CompileError} */
  hintCall(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    if (e.optional)
      throw catalogued("E0505", "expr.alwaysThere", [name], e.start, e.end);
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.bitTypeArgs", [name], e.start, e.end);
    if (name === "assume")
      this.expecting().needsUnsafe(
        "'assume'",
        { start: e.callee.start, end: e.callee.end },
        "assuming a false condition is undefined behaviour",
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.hintArgs", [name], e.start, e.end);
    const cond: Ref<Expr> = e.args[0]!;
    const t = this.ctx.read(cond);
    if (t !== "boolean")
      throw catalogued(
        "E0111",
        "expr.hintBoolean",
        [name, this.typing().show(t)],
        cond.start,
        cond.end,
      );
    this.ctx.tables().hintCalls.setId(e.id, name);
    const ret: Type = name === "assume" ? "void" : "boolean";
    return { type: ret, what: `'${name}'` };
  }

  // Loop invariant declaration: `invariant(cond)` inside a loop body.
  /** @throws {CompileError} */
  invariantCall(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (e.optional)
      throw catalogued("E0505", "expr.alwaysThere", ["invariant"], e.start, e.end);
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.bitTypeArgs", ["invariant"], e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.invariantArgs", [], e.start, e.end);
    const cond: Ref<Expr> = e.args[0]!;
    const t = this.ctx.read(cond);
    if (t !== "boolean")
      throw catalogued(
        "E0111",
        "expr.invariantBoolean",
        [this.typing().show(t)],
        cond.start,
        cond.end,
      );
    const tb = this.ctx.tables();
    tb.loopInvariants.setId(
      e.id,
      textAt(tb.files, { start: cond.start, end: cond.end }),
    );
    return { type: "void", what: "'invariant'" };
  }

  // Pre-state snapshot inside `@ensures(...)`: `old(expr)`.
  /** @throws {CompileError} */
  oldCall(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (!this.ctx.st.inEnsures)
      throw catalogued("E0612", "expr.oldOutsideEnsures", [], e.start, e.end);
    if (e.optional)
      throw catalogued("E0505", "expr.alwaysThere", ["old"], e.start, e.end);
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.bitTypeArgs", ["old"], e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.oldArgs", [], e.start, e.end);
    const inner: Ref<Expr> = e.args[0]!;
    const t = this.ctx.read(inner);
    const storedT = this.typing().unfold(t);
    if (!isInteger(storedT) && !isFloat(storedT) && storedT !== "boolean")
      throw catalogued(
        "E0612",
        "expr.oldNonCopy",
        [this.typing().show(t)],
        inner.start,
        inner.end,
      );
    this.ctx.tables().contractOlds.addId(e.id);
    return { type: t, what: "'old'" };
  }

  /** @throws {CompileError} */
  calleeFound(
    this: Mut<this>,
    e: Ref<Call>,
    foundId: BodyId | undefined,
  ): { type: Type; what: string } {
    const callee: Ref<Expr> = e.callee;
    // A package's function declared with several signatures is checked against the first that
    // takes the arguments, as TypeScript picks one.
    const targetId = this.targetFor(e, foundId);
    const target =
      targetId === undefined
        ? undefined
        : cloneSignature(this.ctx.view().arenas.bodyOf(targetId));
    // A package's const is a value; one holding a function would be a function crossing from JS.
    if (target !== undefined && target.js?.const === true) {
      const held = this.ctx.resolveType(target.returnType!);
      const kind = kindOf(this.typing(), held);
      const callable =
        kind === "function" ||
        kind === "closure" ||
        boundFunction(this.typing(), held) !== undefined;
      const viewed = this.ctx.tables().typing.jsView(held);
      throw callable
        ? catalogued(
            "E1005",
            "expr.jsFunctionValue",
            [target.js.name, target.js.module],
            e.start,
            e.end,
          )
        : catalogued(
            "E0503",
            "expr.notCallable",
            [this.typing().show(viewed)],
            e.start,
            e.end,
          );
    }
    const asserting =
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:assert"
        ? target.name.replace(/-fsh\d+$/, "")
        : undefined;
    if (asserting === "ok") return this.assertion(e);
    if (asserting === "fail") return this.assertFail(e);
    if (asserting === "__errText") return this.assertErrText(e);
    if (
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:events" &&
      target.name.replace(/-fsh\d+$/, "") === "__errorMessage"
    )
      return this.eventEmitterErrorMessage(e);
    // Helpers `throws` and `rejects` lower to are ordinary calls.
    if (
      asserting !== undefined &&
      asserting !== "__threw" &&
      asserting !== "__checkErr"
    )
      return this.assertionOf(e, asserting, target!.name);
    const memName =
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:mem"
        ? target.name.replace(/-fsh\d+$/, "")
        : undefined;
    const mem =
      memName === "take"
        ? "take"
        : memName === "replace"
          ? "replace"
          : memName === "swap"
            ? "swap"
            : undefined;
    if (mem === "take" && e.args.length === 1 && e.typeArgs.length === 0)
      return this.take(e, foundId);
    if (mem !== undefined) this.ctx.tables().memCalls.setId(e.id, mem);
    const bits =
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:math"
        ? target.name.replace(/-fsh\d+$/, "")
        : undefined;
    const canonicalBits = bits !== undefined ? bitIntrinsic(bits) : undefined;
    if (bits !== undefined && canonicalBits !== undefined) {
      if (e.optional)
        throw catalogued("E0505", "expr.alwaysThere", [bits], e.start, e.end);
      if (e.typeArgs.length > 0)
        throw catalogued("E0106", "expr.bitTypeArgs", [bits], e.start, e.end);
      const type = this.bitCall(
        e.args,
        canonicalBits,
        { start: e.start, end: e.end },
        bits,
      );
      this.ctx.tables().bitCalls.setId(e.id, canonicalBits);
      return { type, what: `'${bits}'` };
    }
    // std:util's functions that take any values, as Node's do, given their meaning here.
    const util =
      target !== undefined &&
      callee.kind === "ident" &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:util"
        ? target.name.replace(/-fsh\d+$/, "")
        : undefined;
    if (util === "format") {
      if (e.optional)
        throw catalogued(
          "E0505",
          "expr.alwaysThere",
          ["format"],
          e.start,
          e.end,
        );
      this.builtins().refuseSpread(e.args);
      this.shown(e.args);
      this.jsonFormatted(e.args);
      this.ctx.tables().formatCalls.addId(e.id);
      return { type: "string", what: "'format'" };
    }
    if (util === "inspect") {
      this.inspected(e.args, { start: e.start, end: e.end }, "inspect");
      this.ctx.tables().inspectCalls.addId(e.id);
      return { type: "string", what: "'inspect'" };
    }
    // `parseArgs<T>()` reads the arguments into T, through std's port with specs from its fields.
    if (
      util === "parseArgs" &&
      e.typeArgs.length === 1 &&
      !this.ctx.view().parsedArgs.has(e)
    ) {
      if (e.optional)
        throw catalogued(
          "E0505",
          "expr.alwaysThere",
          ["parseArgs"],
          e.start,
          e.end,
        );
      const cli = writtenCommands(e.typeArgs[0]!, this.ctx.decls());
      const tb = this.ctx.tables();
      const typed = typedParseArgs(tb.ids, e, cli, tb.files, target!.name);
      for (const inner of typed.inners) tb.parsedArgs.addId(inner.id);
      const made = this.ctx.tables().rewrites.replace(e, typed.call);
      return { type: this.ctx.value(made), what: "'parseArgs'" };
    }
    // std:env's `loadEnv<T>()` and `liveEnv<T>()` read each field of T from the variable of its name.
    const env: string =
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:env"
        ? target.name.replace(/-fsh\d+$/, "")
        : "";
    if (env === "loadEnv" || env === "liveEnv") {
      if (e.optional)
        throw catalogued("E0505", "expr.alwaysThere", [env], e.start, e.end);
      if (e.typeArgs.length !== 1)
        throw catalogued("E0504", "expr.loadEnvTypeArg", [env], e.start, e.end);
      const members = writtenFields(
        e.typeArgs[0]!,
        this.ctx.decls(),
        `'${env}<T>()'`,
      );
      const tb = this.ctx.tables();
      const made = tb.rewrites.replace(
        e,
        loadEnvCall(tb.ids, e, members, target!.name, env),
      );
      return { type: this.ctx.value(made), what: `'${env}'` };
    }
    // std:csv's `parseCsv<Row>(text)` and `toCsv(rows)` read and write by the fields of the rows' type.
    const csv =
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:csv"
        ? target.name.replace(/-fsh\d+$/, "")
        : undefined;
    if (csv === "parseCsv" || csv === "toCsv")
      return this.csvCall(e, csv!, target!.name);
    // std:toml's `parseToml<T>(text)` reads by the fields of T, while compiling when it can, and
    // `toToml(value)` writes a typed value as TOML 1.0.
    const toml =
      target !== undefined &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:toml"
        ? target.name.replace(/-fsh\d+$/, "")
        : undefined;
    if (toml === "parseToml") return this.tomlCall(e, target!.name);
    if (toml === "toToml") return this.tomlWriteCall(e, target!.name);
    // `parseArgs(config)` calls std's port with the arguments its literal says, once.
    if (util === "parseArgs" && !this.ctx.view().parsedArgs.has(e)) {
      if (e.optional)
        throw catalogued(
          "E0505",
          "expr.alwaysThere",
          ["parseArgs"],
          e.start,
          e.end,
        );
      this.builtins().refuseSpread(e.args);
      const tb = this.ctx.tables();
      const made = tb.rewrites.replace(
        e,
        withArgs(e, parseArgsArgs(tb.ids, e)),
      );
      this.ctx.tables().parsedArgs.addId(made.id);
      if (made.kind === "call")
        return this.calleeUtil(made, target?.bodyId, util);
    }
    return this.calleeUtil(e, target?.bodyId, util);
  }
  // `parseToml<T>(text)` as a constant of T when the text is a literal or std:comptime's readText of
  // a file, read while compiling, and otherwise as std's reader of T's fields.
  /** @throws {CompileError} */
  private tomlCall(
    this: Mut<this>,
    e: Ref<Call>,
    stub: string,
  ): { type: Type; what: string } {
    if (e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        ["parseToml"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length !== 1)
      throw catalogued("E0504", "expr.parseTomlTypeArg", [], e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.parseTomlArgs", [], e.start, e.end);
    const shape = tomlShape(e.typeArgs[0]!, this.ctx.decls());
    const arg: Ref<Expr> = e.args[0]!;
    let text: string | undefined = undefined;
    let where = "this TOML";
    if (arg.kind === "string") text = arg.value;
    else if (arg.kind === "template" && arg.exprs.length === 0)
      text = arg.quasis[0]!;
    else if (
      arg.kind === "call" &&
      arg.callee.kind === "ident" &&
      arg.args.length === 1 &&
      arg.args[0]!.kind === "string"
    ) {
      const named = this.ctx
        .view()
        .arenas.bodyOf(this.ctx.byName().get(arg.callee.name));
      const path: Ref<Expr> = arg.args[0]!;
      if (
        named !== undefined &&
        named.name.replace(/-fsh\d+$/, "") === "readText" &&
        stdModuleAt(this.ctx.view().files, named.start) === "std:comptime" &&
        path.kind === "string"
      ) {
        text = readTextNow(
          readsFor(this.ctx.view(), arg.start),
          path.value,
          arg,
        );
        where = `'${path.value}'`;
      }
    }
    const tb = this.ctx.tables();
    const made = tb.rewrites.replace(
      e,
      text === undefined
        ? parseTomlCall(tb.ids, e, shape, stub)
        : tomlConstant(tb.ids, e, shape, text!, where),
    );
    return { type: this.ctx.value(made), what: "'parseToml'" };
  }

  // `toToml(value)` as std's writer of a typed value into TOML 1.0.
  /** @throws {CompileError} */
  private tomlWriteCall(
    this: Mut<this>,
    e: Ref<Call>,
    stub: string,
  ): { type: Type; what: string } {
    if (e.optional)
      throw catalogued("E0505", "expr.alwaysThere", ["toToml"], e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.toTomlArgs", [], e.start, e.end);
    const arg: Ref<Expr> = e.args[0]!;
    const probe = spanned(
      renumbered(cloneExpr(arg), this.ctx.tables().ids),
      arg,
    );
    const read = this.ctx.read(probe);
    const tb = this.ctx.tables();
    const made = tb.rewrites.replace(
      e,
      toTomlCall(tb.ids, e, read, tb.typing, stub),
    );
    return { type: this.ctx.value(made), what: "'toToml'" };
  }

  // `parseCsv<Row>(text)` as std's reader of the rows' fields, and `toCsv(rows)` as std's writer of
  // string-array records or of the fields of objects or instances: an object type's in its sorted
  // order, as `Object.keys` gives them, an instance's public ones in declaration order.
  /** @throws {CompileError} */
  private csvCall(
    this: Mut<this>,
    e: Ref<Call>,
    which: string,
    stub: string,
  ): { type: Type; what: string } {
    const what = `'${which}'`;
    if (e.optional)
      throw catalogued("E0505", "expr.alwaysThere", [which], e.start, e.end);
    if (which === "parseCsv") {
      if (e.typeArgs.length !== 1)
        throw catalogued("E0504", "expr.parseCsvTypeArg", [], e.start, e.end);
      const members = writtenFields(
        e.typeArgs[0]!,
        this.ctx.decls(),
        "'parseCsv<Row>(text)'",
      );
      const tb = this.ctx.tables();
      const made = tb.rewrites.replace(
        e,
        parseCsvCall(tb.ids, e, members, stub),
      );
      return { type: this.ctx.value(made), what };
    }
    if (
      (e.args.length !== 1 && e.args.length !== 2) ||
      e.args.some((a) => a.kind === "spread")
    )
      throw catalogued("E0504", "expr.toCsvArgs", [], e.start, e.end);
    const rows: Ref<Expr> = e.args[0]!;
    const probe = spanned(
      renumbered(cloneExpr(rows), this.ctx.tables().ids),
      rows,
    );
    const read = this.ctx.read(probe);
    let held = this.ctx.tables().typing.unfolded(read);
    const ref = recOf(this.typing(), held);
    if (ref?.kind === "ref") held = ref.to;
    const array = recOf(this.typing(), held);
    if (array?.kind !== "array")
      throw catalogued(
        "E0504",
        "expr.toCsvArray",
        [this.typing().show(held)],
        rows.start,
        rows.end,
      );
    const element = array.element;
    const inner = recOf(this.typing(), element);
    if (inner?.kind === "array" && inner.element === "string") {
      const tb = this.ctx.tables();
      const made = tb.rewrites.replace(e, recordsCall(tb.ids, e, stub));
      return { type: this.ctx.value(made), what };
    }
    let all: Field[] = [];
    if (inner?.kind === "object" && !this.typing().isTuple(element))
      for (const f of inner.fields) all.push({ ...f });
    else if (inner?.kind === "class")
      all = this.typing().allFields(element as ClassType);
    else
      throw catalogued(
        "E0504",
        "expr.toCsvRows",
        [this.typing().show(element)],
        rows.start,
        rows.end,
      );
    let fields: Field[] = [];
    let optional: boolean[] = [];
    for (const f of all) {
      if ((f.access ?? "public") !== "public") continue;
      const present = this.ctx.tables().typing.withoutNull(f.type);
      const base = this.typing().widenLet(present);
      if (base !== "string" && base !== "boolean" && !isNumeric(base))
        throw catalogued(
          "E0504",
          "expr.toCsvFields",
          [f.name, this.typing().show(f.type)],
          rows.start,
          rows.end,
        );
      optional.push(this.typing().isOption(f.type));
      fields.push({ ...f });
    }
    if (fields.length === 0)
      throw catalogued(
        "E0504",
        "expr.toCsvNoColumns",
        [this.typing().show(element)],
        rows.start,
        rows.end,
      );
    const tb = this.ctx.tables();
    const made = tb.rewrites.replace(
      e,
      objectsCall(tb.ids, e, fields, optional, stub),
    );
    return { type: this.ctx.value(made), what };
  }

  // A package's function declared with several signatures is checked against the first that
  // takes the arguments, as TypeScript picks one; an overloaded function against its overloads.
  /** @throws {CompileError} */
  private targetFor(
    this: Mut<this>,
    e: Ref<Call>,
    foundId: BodyId | undefined,
  ): BodyId | undefined {
    if (foundId === undefined) return undefined;
    // A copy, since checking the arguments may change the arenas.
    const body = { ...this.ctx.view().arenas.bodyOf(foundId) };
    if (body.js !== undefined && body.js.overloads !== undefined)
      return this.interop().jsOverload(e, body).bodyId;
    if (body.overloads !== undefined && e.implementation !== true)
      return this.interop().overload(e, body).bodyId;
    return foundId;
  }

  /** @throws {CompileError} */
  private calleeUtil(
    this: Mut<this>,
    e: Ref<Call>,
    targetId: BodyId | undefined,
    util: string | undefined,
  ): { type: Type; what: string } {
    const callee: Ref<Expr> = e.callee;
    const target =
      targetId === undefined
        ? undefined
        : cloneSignature(this.ctx.view().arenas.bodyOf(targetId));
    // Fish's value equality, which `===` already is.
    if (util === "isDeepStrictEqual") {
      if (e.args.length !== 2)
        throw catalogued(
          "E0504",
          "expr.isDeepStrictEqualArgs",
          [],
          e.start,
          e.end,
        );
      this.builtins().refuseSpread(e.args);
      const left: Ref<Expr> = e.args[0]!;
      const right: Ref<Expr> = e.args[1]!;
      const compared: Expr = {
        id: 0,
        kind: "binary",
        op: "===",
        left: cloneExpr(left),
        right: cloneExpr(right),
        start: e.start,
        end: e.end,
      };
      const equality = this.ctx.tables().rewrites.replace(e, compared);
      this.ctx.tables().sameValues.addId(equality.id);
      return { type: this.ctx.value(equality), what: "'isDeepStrictEqual'" };
    }
    if (target !== undefined && this.ctx.macroBody(target.bodyId))
      throw catalogued(
        "E0503",
        "expr.macroCalled",
        [target.name],
        e.start,
        e.end,
      );
    if (target === undefined) {
      if (
        callee.kind === "ident" &&
        this.ctx.byName().has(`const ${callee.name}`)
      )
        throw catalogued(
          "E0801",
          "expr.constFunctionValue",
          [callee.name],
          callee.start,
          callee.end,
        );
      throw callee.kind === "ident"
        ? catalogued(
            "E0401",
            "expr.unknownFunction",
            [
              callee.name,
              didYouMean(callee.name, this.ctx.names(callee.start)),
            ],
            callee.start,
            callee.end,
          )
        : catalogued(
            "E0401",
            "expr.unknownFunctionExpression",
            [],
            callee.start,
            callee.end,
          );
    }
    if (
      target.foreign === true &&
      target.rust === undefined &&
      target.probe !== true
    )
      this.expecting().needsUnsafe(
        `calling the C function '${target.name}'`,
        { start: callee.start, end: callee.end },
        "the compiler can't check what C code does",
      );
    if (target.js !== undefined)
      this.ctx.tables().jsCalls.set(cloneExpr(e), { ...target.js });
    const query =
      target.name.replace(/-fsh\d+$/, "") === "sql" &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:query";
    if (query && !this.ctx.view().tagCalls.has(e))
      throw catalogued("E1109", "expr.sqlTagged", [], e.start, e.end);
    // A C or Rust function has no body to run a default in, so a call leaving trailing arguments
    // out is checked as one passing each default, or null for an optional one, in their place.
    if (
      target.foreign === true &&
      target.variadic !== true &&
      e.args.length < target.params.length &&
      !e.args.some((a) => a.kind === "spread")
    ) {
      const left: Ref<Param> = target.params[e.args.length]!;
      if (left.default !== undefined || left.optional) {
        // The call may be checked before the declaration, so a default it can't copy is refused here.
        foreignDefaults(target.params, target.rust !== undefined);
        let args: Expr[] = [];
        for (const a of e.args) args.push(cloneExpr(a));
        for (let i = e.args.length; i < target.params.length; i++) {
          const p: Ref<Param> = target.params[i]!;
          if (p.default !== undefined)
            args.push(renumbered(cloneExpr(p.default), this.ctx.tables().ids));
          else if (p.optional)
            args.push({
              id: nextId(this.ctx.tables().ids),
              kind: "null",
              start: e.end,
              end: e.end,
            });
          else break;
        }
        const tb = this.ctx.tables();
        const filled = tb.rewrites.replace(e, { ...callNode(e), args });
        if (filled.kind === "call")
          return this.calleeUtil(filled, targetId, util);
      }
    }
    // So is a call leaving out comptime parameters with defaults, which their instance is made for.
    const comptimeLeft: Ref<Param> | undefined =
      target.foreign !== true && e.args.length < target.params.length
        ? target.params[e.args.length]!
        : undefined;
    if (
      comptimeLeft !== undefined &&
      comptimeLeft.comptime &&
      comptimeLeft.default !== undefined &&
      !e.args.some((a) => a.kind === "spread")
    ) {
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      for (let i = e.args.length; i < target.params.length; i++) {
        const p: Ref<Param> = target.params[i]!;
        if (!p.comptime || p.default === undefined) break;
        args.push(renumbered(cloneExpr(p.default), this.ctx.tables().ids));
      }
      const tb = this.ctx.tables();
      const filled = tb.rewrites.replace(e, { ...callNode(e), args });
      if (filled.kind === "call")
        return this.calleeUtil(filled, targetId, util);
    }
    if (target.foreign === true && target.rust === undefined) {
      for (const a of e.args)
        if (
          a.kind === "call" &&
          a.callee.kind === "ident" &&
          a.callee.name === "cString"
        )
          this.ctx.st.cArgs.add(cloneExpr(a));
      const called = this.cCall(e, target.bodyId);
      if (called !== undefined) return called;
    }
    // An async callback's Promise is awaited inside the run by std's own async method, since
    // awaiting it only after 'run' returned would leave the store behind.
    const storageRun =
      target.name.endsWith(".run") &&
      callee.kind === "member" &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:async_hooks";
    const job: Ref<Expr> | undefined =
      storageRun && e.args.length === 2 ? e.args[1]! : undefined;
    if (
      storageRun &&
      callee.kind === "member" &&
      job !== undefined &&
      job.kind === "arrow" &&
      job.async &&
      job.params.length === 0
    ) {
      const awaited: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: cloneExpr(job),
        typeArgs: [],
        args: [],
        optional: false,
        start: job.start,
        end: job.end,
      };
      this.ctx.value(awaited);
      this.ctx.exprsState.once.add(awaited.id);
      const method: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(callee.object),
        name: "__runAsync",
        optional: callee.optional,
        start: callee.start,
        end: callee.end,
      };
      const tb = this.ctx.tables();
      const made = tb.rewrites.replace(e, {
        ...callNode(e),
        callee: method,
        args: [cloneExpr(e.args[0]!), awaited],
      });
      return this.receivers().callMade(made);
    }
    // node:worker_threads' Worker and MessagePort event listeners: dispatch literal event names
    // with distinct callback signatures to their typed methods so parameter types are inferred.
    const wtEventArg: Ref<Expr> | undefined =
      callee.kind === "member" &&
      (callee.name === "on" ||
        callee.name === "once" ||
        callee.name === "addListener") &&
      e.args.length === 2 &&
      stdModuleAt(this.ctx.tables().files, target.start) ===
        "std:worker_threads"
        ? e.args[0]!
        : undefined;
    if (
      callee.kind === "member" &&
      wtEventArg !== undefined &&
      wtEventArg.kind === "string"
    ) {
      const ev = wtEventArg.value;
      const isOnce = callee.name === "once";
      const mapped =
        ev === "exit"
          ? isOnce
            ? "onceExit"
            : "onExit"
          : ev === "error"
            ? isOnce
              ? "onceError"
              : "onError"
            : ev === "online"
              ? isOnce
                ? "onceOnline"
                : "onOnline"
              : ev === "close"
                ? isOnce
                  ? "onceClose"
                  : "onClose"
                : undefined;
      if (mapped !== undefined) {
        const method: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "member",
          object: cloneExpr(callee.object),
          name: mapped,
          optional: callee.optional,
          start: callee.start,
          end: callee.end,
        };
        const tb = this.ctx.tables();
        const made = tb.rewrites.replace(e, {
          ...callNode(e),
          callee: method,
          args: [cloneExpr(e.args[1]!)],
        });
        return this.receivers().callMade(made);
      }
    }
    // std:test's matchers needing the value's own type, and `.not` before a matcher.
    if (
      callee.kind === "member" &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:test"
    ) {
      const objType = this.ctx.held().types.getById(callee.object.id);
      let isStringValue = false;
      if (objType !== undefined) {
        const r = recOf(this.typing(), objType);
        if (
          r?.kind === "class" &&
          r.generic !== undefined &&
          r.generic.args.length > 0
        ) {
          const valType = r.generic.args[0]!;
          isStringValue =
            valType === "string" || stringLike(this.typing(), valType);
        }
      }
      let matchFields: MatchField[] | undefined = undefined;
      if (callee.name === "toMatchObject" && e.args.length === 1) {
        const expectedArg: Ref<Expr> = e.args[0]!;
        if (expectedArg.kind === "object") {
          matchFields = objectLiteralMatchFields(expectedArg);
        } else if (expectedArg.kind === "ident") {
          const local = this.ctx.peek(`${expectedArg.name}`);
          if (local !== undefined) {
            const localType = this.ctx.view().arenas.localOf(local).type;
            matchFields = typeMatchFields(this.typing(), localType, 0);
          }
        }
      }
      const tb = this.ctx.tables();
      let inlineSite: InlineSite | undefined = undefined;
      if (callee.name === "toMatchInlineSnapshot") {
        const fi = fileIndexAt(tb.files, e.start);
        if (fi >= 0) {
          const sf: Ref<SourceFile> = tb.files[fi as usize]!;
          const ws = writtenSpan(tb.files, e);
          const wc = writtenSpan(tb.files, callee);
          if (
            sf.path !== undefined &&
            wc.end >= sf.base &&
            ws.end > wc.end &&
            ws.end - sf.base <= sf.src.length
          ) {
            const argsStart = wc.end - sf.base;
            const argsEnd = ws.end - sf.base;
            const argsSlice = sf.src
              .slice(argsStart as i64, argsEnd as i64)
              .trim();
            if (argsSlice.startsWith("(") && argsSlice.endsWith(")")) {
              inlineSite = {
                file: sf.path!,
                argsStart,
                argsEnd,
                hash: inlineSourceHash(sf.src),
              };
            }
          }
        }
      }
      const call = expectationCall(
        tb.ids,
        e,
        callee.object,
        callee.name,
        isStringValue,
        matchFields,
        inlineSite,
      );
      if (call !== undefined) {
        const made = tb.rewrites.replace(e, call);
        return this.receivers().callMade(made);
      }
    }
    // std:test's `fn()` / `fn<[Args]>()` with no implementation defaults to a void no-op mock.
    if (
      e.args.length === 0 &&
      e.typeArgs.length <= 1 &&
      /^fn(-fsh\d+)?$/.test(target.name) &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:test"
    ) {
      const tb = this.ctx.tables();
      const at = { start: e.start, end: e.end };
      let params: Param[] = [];
      if (e.typeArgs.length === 1) {
        params.push({
          ...at,
          id: nextId(tb.ids),
          pattern: {
            id: nextId(tb.ids),
            kind: "ident",
            name: "_args",
            ...at,
          },
          type: cloneTypeNode(e.typeArgs[0]!),
          optional: false,
          rest: true,
          default: undefined,
          modifiers: [],
          decorators: [],
          comptime: false,
        });
      }
      const voidType: TypeNode = {
        id: nextId(tb.ids),
        kind: "ref",
        name: "void",
        args: [],
        ...at,
      };
      const noop: Expr = {
        id: nextId(tb.ids),
        kind: "arrow",
        move: false,
        async: false,
        typeParams: [],
        params,
        returnType: voidType,
        throws: undefined,
        body: [],
        ...at,
      };
      let typeArgs: TypeNode[] = [];
      if (e.typeArgs.length === 1) {
        typeArgs.push(cloneTypeNode(e.typeArgs[0]!));
        typeArgs.push({
          id: nextId(tb.ids),
          kind: "ref",
          name: "void",
          args: [],
          ...at,
        });
      }
      const made = tb.rewrites.replace(e, {
        ...callNode(e),
        typeArgs,
        args: [noop],
      });
      return this.receivers().callMade(made);
    }
    // std:test's `fake<T>(seed?, overrides?)`: validates that T has a JSON form at compile time
    // and encodes `overrides` (typed as `Partial<T>`) to JSON for runtime merging.
    if (
      /^fake(-fsh\d+)?$/.test(target.name) &&
      stdModuleAt(this.ctx.tables().files, target.start) === "std:test" &&
      !isFakeWrapped(e)
    ) {
      if (e.optional)
        throw catalogued("E0505", "expr.alwaysThere", ["fake"], e.start, e.end);
      this.builtins().refuseSpread(e.args);
      if (e.typeArgs.length !== 1)
        throw new CompileError(
          "E0106",
          "'fake' takes one type argument, as in 'fake<User>()'",
          e.start,
          e.end,
        );
      if (e.args.length > 2)
        throw new CompileError(
          "E0504",
          "'fake' takes at most a seed and overrides",
          e.args[2]!.start,
          e.args[2]!.end,
        );
      const written = cloneTypeNode(e.typeArgs[0]!);
      const writtenSpan = { start: written.start, end: written.end };
      this.validateFakeType(written, writtenSpan);
      if (e.args.length === 2) {
        const tb = this.ctx.tables();
        const encoded = fakeOverridesExpr(tb.ids, written, e.args[1]!);
        const made = tb.rewrites.replace(e, {
          ...callNode(e),
          args: [cloneExpr(e.args[0]!), encoded],
        });
        return this.receivers().callMade(made);
      }
    }
    if (target.variadic === true) return this.variadicCall(e, target.bodyId);
    if (
      target.params.length > 0 &&
      target.params[target.params.length - 1]!.rest &&
      !this.ctx.view().tagCalls.has(e)
    ) {
      const packed = this.builtins().packRest(e, e.args, target.params);
      if (packed !== undefined && packed.kind === "call")
        return this.calleeArgs(packed, target.bodyId);
    } else this.builtins().refuseSpread(e.args);
    const made = this.calleeArgs(e, target.bodyId);
    if (query) this.sqlChecked(cloneExpr(e));
    if (storageRun && kindOf(this.typing(), made.type) === "future") {
      throw catalogued(
        "E0305",
        "expr.asyncLocalRun",
        [],
        e.args[1]!.start,
        e.args[1]!.end,
      );
    }
    return made;
  }

  // Validates at compile time that `fake<T>()` can synthesize a value of `T` via JSON.
  /** @throws {CompileError} */
  private validateFakeType(
    this: Mut<this>,
    written: Ref<TypeNode>,
    at: Ref<Span>,
  ): void {
    const t = this.ctx.resolveType(written);
    this.interop().jsonable(t, at, "read from");
    if (this.typing().holdsRef(t))
      throw catalogued(
        "E0509",
        "expr.jsonParseRefs",
        [this.typing().show(t)],
        at.start,
        at.end,
      );
    if (this.ctx.tables().typing.holdsPattern(t))
      throw unsupported("unsupported.templateLiteralPatternTypesInJson", at);
    if (
      this.typing().holdsPart(
        t,
        (u) =>
          this.typing().isTuple(u) &&
          this.typing().tailOf(u as ObjectType).length > 0,
      )
    )
      throw unsupported(
        "unsupported.tuplesWithElementsAfterRestInJsonParse",
        at,
      );
    if (this.typing().holdsPart(t, (u) => this.typing().disposable(u)))
      throw catalogued(
        "E0509",
        "expr.jsonParseDisposable",
        [],
        at.start,
        at.end,
      );
    if (
      this.typing().holdsPart(t, (u) => {
        const r = recOf(this.typing(), u);
        return r !== undefined && r.kind === "class" && r.raw === true;
      })
    )
      throw catalogued("E0509", "expr.jsonParseRaw", [], at.start, at.end);
    const hidden = this.typing().holdsPart(t, (u) => {
      const r = recOf(this.typing(), u);
      return (
        r !== undefined &&
        r.kind === "class" &&
        r.date !== true &&
        r.fields.some((f) => f.name.startsWith("#"))
      );
    });
    if (hidden)
      throw catalogued("E0509", "expr.jsonParsePrivate", [], at.start, at.end);
  }

  // A call of a C function taking a function pointer, whose arguments are each checked here: one
  // for a function pointer names a top-level function rather than making a closure of it. None
  // for a C function taking no function pointer, whose call is checked as any call is.
  /** @throws {CompileError} */
  private cCall(
    this: Mut<this>,
    e: Ref<Call>,
    targetId: BodyId,
  ): { type: Type; what: string } | undefined {
    const instance = this.ctx.instanceOf(targetId, undefined);
    const params = this.ctx.paramTypes(instance);
    if (!params.some((t) => kindOf(this.typing(), t) === "function"))
      return undefined;
    this.builtins().refuseSpread(e.args);
    const body = cloneSignature(this.ctx.view().arenas.bodyOf(targetId));
    const variadic = body.variadic === true;
    if (
      e.args.length < params.length ||
      (!variadic && e.args.length > params.length)
    ) {
      const one = params.length === 1;
      throw catalogued(
        "E0501",
        variadic
          ? one
            ? "expr.atLeastOneArg"
            : "expr.atLeastArgs"
          : one
            ? "expr.expectedOneArg"
            : "expr.expectedArgs",
        [`${params.length}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    }
    for (let i: usize = 0; i < params.length; i++) {
      const a: Ref<Expr> = e.args[i]!;
      const p = params[i]!;
      if (kindOf(this.typing(), p) === "function") {
        this.cCallback(a, p as FunctionType);
        continue;
      }
      this.ctx.expect(a, p);
      const t = this.ctx.value(a);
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
    const declared =
      a.kind === "ident" && this.ctx.lookup(a.name, undefined) === undefined
        ? this.expecting().bodyNamed(a.name)
        : undefined;
    if (declared === undefined || a.kind !== "ident")
      throw catalogued(
        "E1002",
        "expr.cFunctionPointer",
        [shown],
        a.start,
        a.end,
      );
    const f = cloneSignature(declared!);
    if (
      genericIn(f) ||
      f.foreign === true ||
      f.async === true ||
      f.generator === true ||
      f.throws !== undefined ||
      f.js !== undefined ||
      f.comptime !== undefined ||
      f.overloads !== undefined ||
      f.self !== undefined
    ) {
      throw catalogued("E1002", "expr.cCallbackKind", [a.name], a.start, a.end);
    }
    for (const p of f.params)
      if (
        this.ctx.view().defaulted.has(p) ||
        p.optional ||
        p.rest ||
        p.comptime
      )
        throw catalogued(
          "E1002",
          "expr.cCallbackDefaults",
          [a.name],
          a.start,
          a.end,
        );
    const called = this.ctx.instanceOf(f.bodyId, undefined);
    const params = this.ctx.paramTypes(called);
    const returns = this.ctx.returnOf(called, a);
    const r = this.ctx.typing().rec(wanted);
    let same = params.length === r.params.length && returns === r.returns;
    for (let i: usize = 0; same && i < params.length; i++)
      if (params[i]! !== r.params[i]!) same = false;
    if (!same)
      throw catalogued(
        "E1002",
        "expr.cCallbackType",
        [a.name, shown],
        a.start,
        a.end,
      );
    this.ctx.tables().cCallbacks.setId(a.id, called);
    this.ctx.types().set(a, wanted);
  }

  // The arguments after a variadic C function's fixed ones, each on its own type, which crosses to
  // C as it is.
  /** @throws {CompileError} */
  private variadicArgs(this: Mut<this>, args: Ref<Expr[]>, fixed: usize): void {
    for (let i: usize = fixed; i < args.length; i++) {
      const a: Ref<Expr> = args[i]!;
      const type = this.ctx.value(a);
      const widened = this.ctx.typing().widenLet(type);
      if (widened !== type) this.ctx.coerce(a, type, widened, "");
      if (
        !isNumeric(widened) &&
        widened !== "boolean" &&
        kindOf(this.typing(), widened) !== "pointer"
      ) {
        throw catalogued(
          "E1002",
          "expr.cVariadicArg",
          [this.ctx.typing().show(widened)],
          a.start,
          a.end,
        );
      }
    }
  }

  // A variadic C function's call: its fixed arguments checked as any call's, through a copy of the
  // call holding only them, then each argument after them on its own type, which crosses to C
  // as it is.
  /** @throws {CompileError} */
  private variadicCall(
    this: Mut<this>,
    e: Ref<Call>,
    targetId: BodyId,
  ): { type: Type; what: string } {
    this.builtins().refuseSpread(e.args);
    const fixed = this.ctx.view().arenas.bodyOf(targetId).params.length;
    if (e.args.length < fixed)
      throw catalogued(
        "E0501",
        fixed === 1 ? "expr.atLeastOneArg" : "expr.atLeastArgs",
        [`${fixed}`, `${e.args.length}`],
        e.start,
        e.end,
      );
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
    if (file === undefined)
      throw catalogued("E1109", "expr.sqlNoSchema", [], at.start, at.end);
    if (file!.text === undefined)
      throw catalogued(
        "E1109",
        "expr.sqlSchemaUnread",
        [file!.written],
        at.start,
        at.end,
      );
    const tables = parseSchema(file!.text!, file!.written, at);
    let parts: string[] = [];
    for (const s of strings.elements)
      if (s !== undefined && s.kind === "string") parts.push(s.value);
    let spans: Span[] = [];
    for (const v of values.elements)
      if (v !== undefined) spans.push({ start: v.start, end: v.end });
    const shape = checkQuery(tables, parts, at, spans);
    for (
      let i: usize = 0;
      i < values.elements.length && i < shape.params.length;
      i++
    ) {
      const v: Ref<Expr | undefined> = values.elements[i]!;
      if (v === undefined) continue;
      const given = this.ctx.types().get(v!);
      if (given === undefined || recOf(this.typing(), given)?.kind === "param")
        continue;
      const wanted = this.sqlValueType(
        shape.params[i]!.type,
        shape.params[i]!.nullable,
      );
      const fits =
        this.ctx.tables().typing.fits(given!, wanted) ||
        (shape.params[i]!.type === "real" &&
          this.ctx.tables().typing.fits(given!, "i64"));
      if (!fits)
        throw catalogued(
          "E1109",
          "expr.sqlValue",
          [
            this.typing().show(this.typing().widenLet(given!)),
            this.typing().show(wanted),
            shape.params[i]!.why,
          ],
          v!.start,
          v!.end,
        );
    }
    if (e.typeArgs.length === 0) return;
    const written = { start: e.typeArgs[0]!.start, end: e.typeArgs[0]!.end };
    const row = this.ctx.resolveType(e.typeArgs[0]!);
    const lowered = this.ctx.tables().typing.lower(row);
    const r = recOf(this.typing(), lowered);
    if (r?.kind === "param") return;
    if (r === undefined || r.kind !== "object" || r.tuple === true)
      throw catalogued(
        "E1109",
        "expr.sqlRowType",
        [this.typing().show(row)],
        written.start,
        written.end,
      );
    let fields: { name: string; type: Type; optional: boolean }[] = [];
    for (const f of r.fields)
      fields.push({
        name: f.name,
        type: f.type,
        optional: f.optional !== undefined,
      });
    let names: string[] = [];
    for (const c of shape.columns) names.push(c.name);
    for (const f of fields) {
      const found = names.indexOf(f.name);
      if (found < 0) {
        if (f.optional) continue;
        throw names.length === 0
          ? catalogued(
              "E1109",
              "expr.sqlNoRows",
              [f.name],
              written.start,
              written.end,
            )
          : catalogued(
              "E1109",
              "expr.sqlNoColumn",
              [f.name, names.join(", ")],
              written.start,
              written.end,
            );
      }
      const column = this.sqlValueType(
        shape.columns[found as usize]!.type,
        shape.columns[found as usize]!.nullable,
      );
      if (!this.ctx.tables().typing.fits(column, f.type))
        throw catalogued(
          "E1109",
          "expr.sqlColumnType",
          [f.name, this.typing().show(column), this.typing().show(f.type)],
          written.start,
          written.end,
        );
    }
  }

  // A JSX element's markup, whose literal parts hold its class attributes folded in as
  // ` class="..."` (a quote in text or a value is escaped, so that is only ever an attribute), or a
  // class array's string literals: each class checked against the stylesheet and noted as used.
  /** @throws {CompileError} */
  cssChecked(this: Mut<this>, e: Expr): void {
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
        for (const x of p.elements)
          if (x !== null && x.kind === "string")
            this.cssNames(x.value, { start: x.start, end: x.end }, "");
      } else if (p.kind === "string" && markup) {
        const written = textAt(this.ctx.tables().files, {
          start: p.start,
          end: p.end,
        });
        let from: i64 = 0;
        for (const m of p.value.matchAll(/ class="([^"]*)"/g)) {
          from = written.indexOf("class", from);
          if (from < 0) from = 0;
          const names = m[1]!
            .replaceAll("&lt;", "<")
            .replaceAll("&gt;", ">")
            .replaceAll("&quot;", '"')
            .replaceAll("&#39;", "'")
            .replaceAll("&amp;", "&");
          from = this.cssNames(
            names,
            { start: p.start, end: p.end },
            written,
            from,
          );
        }
      }
    }
  }

  // Each of `names`, split on spaces, refused unless `defined` has it, else noted as used. A name
  // is pointed at where `written`, the source of `at`, has it from `from`, else at all of `at`;
  // gives where the search goes on from.
  /** @throws {CompileError} */
  private cssNames(
    this: Mut<this>,
    names: string,
    at: Ref<Span>,
    written: string,
    from: i64 = 0,
  ): i64 {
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
      for (const d of this.ctx.tables().cssDefined!)
        near.push(d.replaceAll("-", "_"));
      const close = suggestion(name.replaceAll("-", "_"), near);
      const sheet = this.ctx.tables().css!.written;
      throw close === undefined
        ? catalogued("E1110", "expr.cssUnknownClass", [name, sheet], start, end)
        : catalogued(
            "E1110",
            "expr.cssUnknownClassNear",
            [name, sheet, close!.replaceAll("_", "-")],
            start,
            end,
          );
    }
    return next;
  }

  // The classes the stylesheet fish.toml names under [jsx] defines, read once.
  /** @throws {CompileError} */
  private cssClasses(this: Mut<this>, at: Ref<Span>): void {
    if (this.ctx.tables().cssDefined !== undefined) return;
    const file: Ref<SqlSchemaFile> = this.ctx.tables().css!;
    if (file.text === undefined)
      throw catalogued(
        "E1110",
        "expr.cssSheetUnread",
        [file.written],
        at.start,
        at.end,
      );
    const defined = definedClasses(
      readStylesheet(file.text!, file.written, at),
    );
    this.ctx.tables().cssDefined = defined;
  }

  // The schema fish.toml names under [sql], as written and its text.
  private schemaFile(
    this: Mut<this>,
  ): { written: string; text?: string } | undefined {
    const named: Ref<SqlSchemaFile | undefined> = this.ctx.tables().sql;
    if (named === undefined) return undefined;
    return { written: named!.written, text: named!.text };
  }

  // The Fish type a column of `type` gives, and a value for one takes.
  private sqlValueType(
    this: Mut<this>,
    type: SqlType,
    nullable: boolean,
  ): Type {
    let base: Type = "i64";
    if (type === "real") base = "f64";
    else if (type === "text") base = "string";
    else if (type === "blob") base = this.ctx.tables().typing.arrayType("u8");
    return nullable ? this.ctx.tables().typing.unionType([base, "null"]) : base;
  }

  /** @throws {CompileError} */
  private calleeArgs(
    this: Mut<this>,
    e: Ref<Call>,
    targetId: BodyId,
  ): { type: Type; what: string } {
    this.expectFrom(targetId, e.args);
    this.expectWritten(targetId, e);
    // An arrow given to a generic body is checked once the other arguments decide its types.
    const consts: usize[] =
      e.typeArgs.length === 0
        ? constParams(this.ctx.view().arenas.bodyOf(targetId))
        : [];
    let given: (Type | undefined)[] = [];
    for (let i: usize = 0; i < e.args.length; i++) {
      const a: Ref<Expr> = e.args[i]!;
      this.meetsLater(a);
      given.push(
        this.isArrowNow(a)
          ? undefined
          : consts.includes(i)
            ? this.ctx.constArg(a)
            : this.ctx.value(a),
      );
    }
    const targetBody = this.ctx.view().arenas.bodyOf(targetId);
    const isEventTargetAdd =
      targetBody.start >= STD_BASE &&
      targetBody.name.startsWith("EventTarget<") &&
      targetBody.name.endsWith(".addEventListener");
    const isEventEmitterListen =
      stdModuleAt(this.ctx.view().files, targetBody.start) === "std:events" &&
      (targetBody.name.startsWith("EventEmitter<") ||
        targetBody.name.startsWith("EventEmitter-fsh")) &&
      (targetBody.name.endsWith(".on") || targetBody.name.endsWith(".once"));
    const isEventEmitterOnce =
      isEventEmitterListen && targetBody.name.endsWith(".once");
    const eventEmitterOwner = isEventEmitterListen
      ? targetBody.owner
      : undefined;
    const canStoreCallable =
      targetBody.foreign !== true && targetBody.js === undefined;
    if (isEventTargetAdd && e.args.length >= 2) {
      const listenerArg: Ref<Expr> = e.args[1]!;
      const rewritten = this.ctx.tables().rewrites.rewritten(listenerArg);
      const checked: Ref<Expr> =
        rewritten !== undefined ? rewritten : listenerArg;
      if (checked.kind === "arrow" && checked.async)
        throw catalogued(
          "E0305",
          "expr.eventTargetAsyncListener",
          [],
          listenerArg.start,
          listenerArg.end,
        );
    }
    const bounds = this.ctx.implicitOf(targetId);
    const syncSite = this.syncRouteHandlerSite(e, targetId);
    for (let i: usize = 0; i < e.args.length; i++) {
      // A function named as a value became an arrow as it was checked.
      if (!this.isArrowNow(e.args[i]!)) continue;
      // A generic function type's parameter takes the arrow as the family it is.
      const r = recOf(this.typing(), bounds.get(i));
      const want =
        r?.kind === "function" && r.generic !== undefined
          ? undefined
          : this.ctx.callbackType(
              targetId,
              e.typeArgs,
              e.args,
              given.slice(),
              i,
              e,
            );
      const owningUntyped = syncSite !== undefined && i === syncSite.hIdx;
      const storedCallable =
        (canStoreCallable && !bounds.has(i)) || owningUntyped;
      let opened: FunctionType[] = [];
      if (syncSite !== undefined && i === syncSite.hIdx && syncSite.catches) {
        const argRef: Ref<Expr> = e.args[i]!;
        const curArg = this.ctx.tables().rewrites.rewritten(argRef) ?? argRef;
        const preset = this.ctx.exprsState.expecting.get(curArg);
        if (
          preset !== undefined &&
          !this.ctx.tables().typing.openThrows.has(preset!)
        )
          opened.push(preset!);
        if (want !== undefined) {
          const wt = want!.type;
          if (
            !this.ctx.tables().typing.openThrows.has(wt) &&
            !opened.includes(wt)
          )
            opened.push(wt);
          if (storedCallable) {
            const dyn = this.ctx.tables().typing.callableType(wt);
            const canonical = this.typing().callableOf.get(
              this.typing().rec(dyn).of,
            );
            if (
              canonical !== undefined &&
              !this.ctx.tables().typing.openThrows.has(canonical!) &&
              !opened.includes(canonical!)
            )
              opened.push(canonical!);
          }
        }
      }
      for (const ft of opened) this.ctx.tables().typing.openThrows.add(ft);
      try {
        given[i] = this.arrowArg(
          e.args[i]!,
          want,
          storedCallable,
          owningUntyped,
        );
      } finally {
        for (const ft of opened) this.ctx.tables().typing.openThrows.delete(ft);
      }
    }
    let argTypes: Type[] = [];
    for (const t of given) argTypes.push(t!);
    if (syncSite !== undefined) {
      const syncWrapped = this.syncRouteHandler(
        e,
        targetId,
        argTypes,
        syncSite.hIdx,
        syncSite.helper,
        syncSite.state,
        syncSite.catches,
      );
      if (syncWrapped !== undefined) return syncWrapped;
    }
    if (isEventTargetAdd && e.args.length >= 2 && argTypes.length >= 2)
      this.checkEventTargetListener(e.args[1]!, argTypes[1]!);
    let activeTargetId = targetId;
    if (isEventEmitterListen && e.args.length >= 2 && argTypes.length >= 2) {
      const isAsync = this.checkEventEmitterListener(
        e.args[1]!,
        argTypes[1]!,
        isEventEmitterOnce,
      );
      const siblingName = isEventEmitterOnce
        ? isAsync
          ? "__onceAsync"
          : "__onceSync"
        : isAsync
          ? "__onAsync"
          : "__onSync";
      if (eventEmitterOwner !== undefined) {
        const sibling = this.expecting().inheritedOf(
          eventEmitterOwner,
          "methods",
          siblingName,
        );
        if (sibling !== undefined) activeTargetId = sibling.bodyId;
      }
    }
    const target = {
      name: this.ctx.view().arenas.bodyOf(activeTargetId).name,
      js: this.ctx.view().arenas.bodyOf(activeTargetId).js !== undefined,
      async: this.ctx.view().arenas.bodyOf(activeTargetId).async === true,
      generator:
        this.ctx.view().arenas.bodyOf(activeTargetId).generator === true,
    };
    // The array iterators clone elements: a generic body's instance checks the real element.
    if (
      (target.name === "array entries" || target.name === "array values") &&
      argTypes.length > 0
    ) {
      const arg2237_1 = isRefType(this.typing(), argTypes[0]!)
        ? this.typing().rec(argTypes[0] as RefType).to
        : argTypes[0]!;
      const array = this.ctx.tables().typing.lower(arg2237_1);
      if (isArray(this.typing(), array)) {
        const element = this.typing().rec(array as ArrayType).element;
        this.receivers().clonable(
          element,
          e,
          target.name.slice("array ".length as i64),
        );
      }
    }
    if (target.js) this.ctx.tables().jsCrossings.addId(e.id);
    if (target.js && !this.ctx.view().jsCalledAt.has(targetId))
      this.ctx.tables().jsCalledAt.set(targetId, cloneExpr(e));
    // Its declaration was refused before a call reached it: this call is where that counts.
    const tb = this.ctx.tables();
    let refused = target.js
      ? tb.typing.jsUncalled.get(tb.arenas.bodyOf(targetId))
      : undefined;
    if (refused !== undefined) {
      if (refused.notes.length === 0)
        refused.notes.push(
          noted(
            "expr.calledHere",
            [this.ctx.view().arenas.bodyOf(targetId).js!.name],
            e.start,
            e.end,
          ),
        );
      throw refused;
    }
    if (!target.js) {
      let mutArgs: usize[] = [];
      {
        const bodyParams = this.ctx.view().arenas.bodyOf(activeTargetId).params.clone();
        let offset: usize = 0;
        if (bodyParams.length > 0) {
          const firstPat = bodyParams[0]!.pattern.clone();
          if (firstPat.kind === "ident" && firstPat.name === "this") offset = 1;
        }
        for (let i: usize = 0; i < e.args.length && i < argTypes.length; i++) {
          const pi = i + offset;
          if (pi >= bodyParams.length) break;
          const pt = bodyParams[pi]!.type.clone();
          if (pt !== undefined && pt.kind === "ref" && pt.name === "Mut")
            mutArgs.push(i);
        }
      }
      for (const i of mutArgs) {
        const kept = this.ctx.keptOrRead(e.args[i]!);
        if (kept === argTypes[i]!) continue;
        const unfolded = this.typing().unfold(kept);
        const kr =
          typeof unfolded === "string"
            ? undefined
            : recOf(this.typing(), unfolded);
        if (kr?.kind === "object" || kr?.kind === "class") {
          argTypes[i] = kept;
        }
      }
      const implicitBounds = this.ctx.implicitOf(activeTargetId);
      for (let i: usize = 0; i < e.args.length && i < argTypes.length; i++) {
        const bound = implicitBounds.get(i);
        if (bound === undefined || e.args[i]!.kind !== "object") continue;
        argTypes[i] = this.ctx.adaptFields(e.args[i]!, argTypes[i]!, bound);
      }
    }
    const instance = this.ctx.instantiate(
      activeTargetId,
      e.typeArgs,
      e.args,
      argTypes.slice(),
      e,
      undefined,
    );
    this.ctx.args(e.args, argTypes, instance, e);
    this.ctx.calls().set(e, instance);
    if (target.js)
      for (const a of e.args)
        this.interop().givenToJs(a, this.ctx.held().types.get(a)!);
    if (target.js) this.interop().jsThrown(e, e.args, `'${target.name}'`);
    // An async function's call only makes its future; its error comes at the `await`.
    // The error a call raises is the implementation's own, since that is what it gives, or what
    // an abstract declaration says it may.
    // A generic declaration is the call's own target, whose instance has the call's type arguments.
    const abstractDeclared =
      e.callee.kind === "member"
        ? this.receivers().abstractDeclaration(e.callee, "methods")?.bodyId
        : undefined;
    const generic =
      abstractDeclared !== undefined &&
      this.ctx.view().arenas.bodyOf(abstractDeclared).typeParams !==
        undefined &&
      this.ctx.view().arenas.bodyOf(abstractDeclared).typeParams!.length > 0;
    const declared = generic ? undefined : abstractDeclared;
    let error = this.ctx.errorOf(instance);
    if (error === undefined && declared !== undefined) {
      const declaredInstance = this.ctx.instanceOf(declared, undefined);
      error = this.ctx.errorOf(declaredInstance);
    }
    if (error !== undefined && !target.async && !target.generator)
      this.ctx.raise(e, error, `'${target.name}'`);
    const resulting =
      declared !== undefined
        ? this.ctx.instanceOf(declared, undefined)
        : instance;
    const type = this.ctx.resultOf(resulting, e);
    // A returned reference borrows what its lifetime says; a value holding references, what
    // was lent to the call, its receiver included.
    if (this.typing().holdsRef(type)) {
      const lent = this.expecting().lent(e.args);
      const selfBody = this.ctx.view().arenas.instanceOf(instance).body;
      const self = this.ctx.view().arenas.bodyOf(selfBody).self !== undefined;
      const sources =
        e.callee.kind === "member" && self
          ? this.ctx.sourcesOf(instance, e.args, e.callee.object, e, lent)
          : this.ctx.sourcesOf(instance, e.args, undefined, e, lent);
      this.expecting().borrowsAt(e, sources);
    }
    return { type, what: `'${target.name}'` };
  }

  // A literal given to a function copies references as the parameter it is met with then says,
  // which may only share them.
  private meetsLater(this: Mut<this>, a: Ref<Expr>): void {
    if (a.kind !== "object" && a.kind !== "array") return;
    this.ctx.exprsState.meets.set(a.id, "void");
    if (a.kind === "array") {
      for (const x of a.elements) if (x !== undefined) this.meetsLater(x);
      return;
    }
    for (const p of a.props)
      if (p.kind === "property") this.meetsLater(p.value);
  }

  // Whether an expression, as checking has it so far, is an arrow.
  private isArrowNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return now !== undefined ? now.kind === "arrow" : e.kind === "arrow";
  }

  // An arrow argument's type, checked against the callback type it is given for, if any.
  /** @throws {CompileError} */
  private checkEventTargetListener(
    this: Mut<this>,
    listenerExpr: Ref<Expr>,
    listenerType: Type,
  ): void {
    const c = recOf(this.typing(), listenerType);
    let ret: Type | undefined = undefined;
    let throws: Type | undefined = undefined;
    let isAsync = false;
    if (c?.kind === "closure") {
      const body = this.ctx.closureBody(listenerType as ClosureType);
      const closureBody = this.ctx.view().arenas.instanceOf(body).body;
      isAsync = this.ctx.view().arenas.bodyOf(closureBody).async === true;
      ret = c.returns;
      throws = c.throws;
    } else if (c?.kind === "dyn" && this.typing().callableOf.has(c.of)) {
      const fn = this.typing().rec(this.typing().callableOf.get(c.of)!);
      ret = fn.returns;
      throws = fn.throws;
    } else if (c?.kind === "function") {
      ret = c.returns;
      throws = c.throws;
    }
    if (ret !== undefined) {
      const lowered = this.ctx.tables().typing.lower(ret);
      const rr = recOf(this.typing(), lowered);
      if (
        rr?.kind === "future" ||
        (rr?.kind === "dyn" &&
          this.typing().promiseElement(rr.of) !== undefined)
      ) {
        isAsync = true;
        if (throws === undefined) {
          if (rr.kind === "future") throws = rr.throws;
          else throws = this.typing().promiseThrows(lowered);
        }
      }
    }
    if (isAsync)
      throw catalogued(
        "E0305",
        "expr.eventTargetAsyncListener",
        [],
        listenerExpr.start,
        listenerExpr.end,
      );
    if (throws !== undefined)
      throw catalogued(
        "E0602",
        "expr.eventTargetThrowingListener",
        [this.typing().show(throws)],
        listenerExpr.start,
        listenerExpr.end,
      );
  }

  /** @throws {CompileError} */
  private checkEventEmitterListener(
    this: Mut<this>,
    listenerExpr: Ref<Expr>,
    listenerType: Type,
    isOnce: boolean,
  ): boolean {
    const c = recOf(this.typing(), listenerType);
    let ret: Type | undefined = undefined;
    let throws: Type | undefined = undefined;
    let isAsync = false;
    if (c?.kind === "closure") {
      const body = this.ctx.closureBody(listenerType as ClosureType);
      const closureBody = this.ctx.view().arenas.instanceOf(body).body;
      isAsync = this.ctx.view().arenas.bodyOf(closureBody).async === true;
      ret = c.returns;
      throws = c.throws;
    } else if (c?.kind === "dyn" && this.typing().callableOf.has(c.of)) {
      const fn = this.typing().rec(this.typing().callableOf.get(c.of)!);
      ret = fn.returns;
      throws = fn.throws;
    } else if (c?.kind === "function") {
      ret = c.returns;
      throws = c.throws;
    }
    if (ret !== undefined) {
      const lowered = this.ctx.tables().typing.lower(ret);
      const rr = recOf(this.typing(), lowered);
      if (
        rr?.kind === "future" ||
        (rr?.kind === "dyn" &&
          this.typing().promiseElement(rr.of) !== undefined)
      ) {
        isAsync = true;
        if (throws === undefined) {
          if (rr.kind === "future") throws = rr.throws;
          else throws = this.typing().promiseThrows(lowered);
        }
      }
    }
    if (throws !== undefined)
      throw catalogued(
        "E0602",
        "expr.eventEmitterThrowingListener",
        [isOnce ? "once" : "on", this.typing().show(throws)],
        listenerExpr.start,
        listenerExpr.end,
      );
    return isAsync;
  }

  // Identifies a call to std's Router, StateRouter or serve that takes an async Response handler
  // or middleware, returning the handler argument index, std wrapper name, optional state type,
  // and whether thrown errors are converted to HTTP responses (route methods only).
  private syncRouteHandlerSite(
    this: Mut<this>,
    e: Ref<Call>,
    targetId: BodyId,
  ):
    | { hIdx: usize; helper: string; state: Type | undefined; catches: boolean }
    | undefined {
    const body = this.ctx.view().arenas.bodyOf(targetId);
    if (body.start < STD_BASE || e.start >= STD_BASE) return undefined;
    if (body.owner === undefined) {
      if (body.name !== "serve" || e.args.length !== 2) return undefined;
      return {
        hIdx: 1,
        helper: "router sync handler",
        state: undefined,
        catches: false,
      };
    }
    if (e.callee.kind !== "member") return undefined;
    const owner = body.owner!;
    const named = this.typing().rec(owner).name;
    const state = routerState(this.typing(), owner);
    if (named !== "Router" && state === undefined) return undefined;
    const m = e.callee.name;
    if (ROUTE_METHODS.includes(m) && e.args.length >= 2)
      return {
        hIdx: 1,
        helper:
          state !== undefined
            ? "router sync state handler"
            : "router sync handler",
        state,
        catches: true,
      };
    if (m === "route" && e.args.length === 3)
      return {
        hIdx: 2,
        helper:
          state !== undefined
            ? "router sync state handler"
            : "router sync handler",
        state,
        catches: true,
      };
    if (m === "notFound" && e.args.length === 1)
      return {
        hIdx: 0,
        helper:
          state !== undefined
            ? "router sync state handler"
            : "router sync handler",
        state,
        catches: false,
      };
    if (m === "use" && e.args.length === 1)
      return {
        hIdx: 0,
        helper:
          state !== undefined
            ? "router sync state middleware"
            : "router sync middleware",
        state,
        catches: false,
      };
    return undefined;
  }

  // Wraps a synchronous handler or middleware returning Response at a call to Router, StateRouter
  // or serve into an async one via std's helper (or a try/catch pipe arrow when a route handler
  // can throw), keeping Router's and serve's methods single-compiled.
  /** @throws {CompileError} */
  private syncRouteHandler(
    this: Mut<this>,
    e: Ref<Call>,
    targetId: BodyId,
    argTypes: Ref<Type[]>,
    hIdx: usize,
    helper: string,
    state: Type | undefined,
    catches: boolean,
  ): { type: Type; what: string } | undefined {
    if (hIdx >= argTypes.length) return undefined;
    const responseClass = this.ctx.classes().get("Response");
    if (responseClass === undefined) return undefined;
    const responseType = this.ctx.view().arenas.classOf(responseClass!).type;
    const givenType = argTypes[hIdx]!;
    const gr = recOf(this.typing(), givenType);
    let ret: Type | undefined = undefined;
    let throws: Type | undefined = undefined;
    let paramCount: usize = 0;
    if (gr?.kind === "closure" || gr?.kind === "function") {
      ret = gr.returns;
      throws = gr.throws;
      paramCount = gr.params.length;
    } else if (gr?.kind === "dyn" && this.typing().callableOf.has(gr.of)) {
      const sig = this.typing().rec(this.typing().callableOf.get(gr.of)!);
      ret = sig.returns;
      throws = sig.throws;
      paramCount = sig.params.length;
    }
    const loweredRet =
      ret !== undefined ? this.ctx.tables().typing.lower(ret!) : undefined;
    const retRec =
      loweredRet !== undefined ? recOf(this.typing(), loweredRet!) : undefined;
    const promiseResponse =
      loweredRet !== undefined &&
      (this.typing().promiseElement(loweredRet!) === responseType ||
        (retRec?.kind === "dyn" &&
          this.typing().promiseElement(retRec.of) === responseType) ||
        (retRec?.kind === "future" && retRec.gives === responseType));
    const throwingRoute =
      catches &&
      throws !== undefined &&
      (ret === responseType || ret === "never" || promiseResponse);
    if (!throwingRoute && (ret !== responseType || throws !== undefined))
      return undefined;
    if (!throwingRoute && !this.ctx.byName().has(helper)) return undefined;
    const origArg: Ref<Expr> = e.args[hIdx]!;
    const currentArg = this.ctx.tables().rewrites.rewritten(origArg) ?? origArg;
    const at: Span = { start: origArg.start, end: origArg.end };
    let wrappedArg: Expr;
    if (throwingRoute) {
      let returnsVoid = false;
      if (gr?.kind === "closure") {
        const cb = this.ctx.closureBody(givenType as ClosureType);
        returnsVoid = this.ctx.view().arenas.instanceOf(cb).returns === "void";
      }
      let hasReturn = true;
      const bodyStmts: Ref<Stmt[]> | undefined =
        currentArg.kind === "arrow" && Array.isArray(currentArg.body)
          ? currentArg.body
          : currentArg.kind === "function"
            ? currentArg.body
            : undefined;
      if (bodyStmts !== undefined) {
        hasReturn = false;
        walkWhile({ of: "stmts", node: bodyStmts }, (n) => {
          if (hasReturn) return false;
          if (
            n.of === "expr" &&
            (n.node.kind === "arrow" ||
              n.node.kind === "function" ||
              n.node.kind === "class")
          )
            return false;
          if (
            n.of === "stmt" &&
            (n.node.kind === "function" || n.node.kind === "class")
          )
            return false;
          if (
            n.of === "stmt" &&
            n.node.kind === "return" &&
            n.node.value !== undefined
          ) {
            hasReturn = true;
            return false;
          }
          return true;
        });
      }
      const noValue = returnsVoid || !hasReturn;
      wrappedArg = this.interop().wrapThrowingSyncRoute(
        currentArg,
        paramCount,
        state,
        promiseResponse && !noValue,
        noValue,
        at,
      );
    } else {
      const tb = this.ctx.tables();
      let typeArgs: TypeNode[] = [];
      if (state !== undefined) {
        const slot: TypeNode = {
          id: nextId(tb.ids),
          kind: "ref",
          name: "fsh_state",
          args: [],
          start: at.start,
          end: at.end,
        };
        tb.presetTypes.set(cloneTypeNode(slot), state!);
        typeArgs.push(slot);
      }
      wrappedArg = {
        id: nextId(tb.ids),
        kind: "call",
        callee: {
          id: nextId(tb.ids),
          kind: "ident",
          name: helper,
          start: at.start,
          end: at.end,
        },
        typeArgs,
        args: [cloneExpr(currentArg)],
        optional: false,
        start: at.start,
        end: at.end,
      };
    }
    const tb = this.ctx.tables();
    let newArgs: Expr[] = [];
    let onceIds: usize[] = [];
    for (let j: usize = 0; j < e.args.length; j++) {
      const a: Ref<Expr> = e.args[j]!;
      const cur = tb.rewrites.rewritten(a) ?? a;
      onceIds.push(cur.id);
      newArgs.push(cloneExpr(cur));
    }
    newArgs[hIdx] = wrappedArg;
    const made = tb.rewrites.replace(e, withArgs(e, newArgs));
    for (const id of onceIds) this.ctx.exprsState.once.add(id);
    if (made.kind === "call") return this.calleeFound(made, targetId);
    return undefined;
  }

  /** @throws {CompileError} */
  private arrowArg(
    this: Mut<this>,
    written: Ref<Expr>,
    want: CallbackType | undefined,
    stored: boolean,
    owningUntyped: boolean,
  ): Type {
    const open = want !== undefined && want.open;
    const now = this.ctx.tables().rewrites.rewritten(written);
    if (now !== undefined)
      return this.arrowArgNow(now, want?.type, open, stored, owningUntyped);
    return this.arrowArgNow(written, want?.type, open, stored, owningUntyped);
  }

  /** @throws {CompileError} */
  private arrowArgNow(
    this: Mut<this>,
    a: Ref<Expr>,
    want: FunctionType | undefined,
    open: boolean,
    stored: boolean,
    owningUntyped: boolean,
  ): Type {
    if (want !== undefined) {
      const expected: Type = stored
        ? this.ctx.tables().typing.callableType(want)
        : want;
      this.ctx.expect(a, expected);
      if (!open && this.typing().rec(want).returns === "void")
        this.expecting().ignoresResult(a);
    } else if (owningUntyped && a.kind === "arrow") {
      this.ctx.exprsState.owning.add(a.id);
    }
    return this.ctx.value(a);
  }

  // `` quote`a + ${x}` ``: the Ast value of the text, an expression's or a statement's, and of
  // `quoteType`, a type's; each splice takes a node of the category its place holds.
  /** @throws {CompileError} */
  quote(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "tagged" }>>,
    asType: boolean,
  ): Type {
    if (e.typeArgs.length > 0)
      throw catalogued("E1105", "expr.quoteTypeArgs", [], e.start, e.end);
    let q = quoted(this.ctx.tables(), e, asType);
    q.asExpressions.clear();
    q.names.clear();
    q.listed.clear();
    q.lists.clear();
    const astExpr = this.astType("AstExpr", e);
    const astStmt = this.astType("AstStmt", e);
    const astType = this.astType("AstType", e);
    const types: Record<Category, Type> = {
      AstExpr: astExpr,
      AstStmt: astStmt,
      AstType: astType,
    };
    const categories = holesOf(this.ctx.tables().typing, q, types, {
      start: e.start,
      end: e.end,
    });
    for (let i: usize = 0; i < categories.length; i++) {
      let category = categories[i]!;
      const t = this.ctx.value(q.holes[i]!);
      // An `AstStmt[]` where a statement goes in a list of them puts its statements there.
      const statements = this.ctx.tables().typing.arrayType(astStmt);
      if (
        category === "AstStmt" &&
        !this.ctx.tables().typing.fits(t, astStmt) &&
        this.ctx.tables().typing.fits(t, statements)
      ) {
        if (!q.listed.has(i))
          throw catalogued(
            "E1105",
            "expr.spliceStatements",
            [],
            q.holes[i]!.start,
            q.holes[i]!.end,
          );
        q.lists.add(i);
        this.ctx.coerce(q.holes[i]!, t, statements, "");
        continue;
      }
      // An expression where a statement goes is the statement `e;`.
      if (
        category === "AstStmt" &&
        !this.ctx.tables().typing.fits(t, astStmt) &&
        this.ctx.tables().typing.fits(t, astExpr)
      ) {
        q.asExpressions.add(i);
        category = "AstExpr";
      }
      const wanted =
        category === "AstExpr"
          ? astExpr
          : category === "AstStmt"
            ? astStmt
            : astType;
      this.ctx.coerceAs(
        q.holes[i]!,
        t,
        wanted,
        category === "AstExpr"
          ? "expr.spliceExpression"
          : category === "AstStmt"
            ? "expr.spliceStatement"
            : "expr.spliceType",
        [category],
      );
    }
    const given =
      q.category === "AstExpr"
        ? astExpr
        : q.category === "AstStmt"
          ? astStmt
          : astType;
    const tables = this.ctx.tables();
    // What this check found of its splices is kept with the quote, which the rest read from there.
    tables.parsedQuotes.setId(e.id, q);
    tables.quotes.setId(e.id, {
      AstExpr: astExpr,
      AstStmt: astStmt,
      AstType: astType,
    });
    return given;
  }

  // One of the Ast types a quote's splices take, as std declares it.
  /** @throws {CompileError} */
  private astType(this: Mut<this>, name: Category, at: Ref<Span>): Type {
    const id2327_1 = nextId(this.ctx.tables().ids);
    return this.ctx.resolveType({
      id: id2327_1,
      kind: "ref",
      name,
      args: [],
      start: at.start,
      end: at.end,
    });
  }

  // An arrow passed where a function type is declared takes its parameter types from it.
  /** @throws {CompileError} */
  expectFrom(this: Mut<this>, target: BodyId, list: Ref<Expr[]>): void {
    const bounds = this.ctx.implicitOf(target);
    const f = this.ctx.view().arenas.bodyOf(target);
    let own = (f.typeParams?.length ?? 0) > 0 || bounds.size > 0;
    for (const p of f.params) if (p.comptime) own = true;
    const generic = own || (f.scope?.size ?? 0) > 0;
    // A method of a generic class's instance whose type arguments are all decided has its
    // parameter types too, which an object literal given for a dictionary needs to become one,
    // alone or among rest arguments packed into an array.
    let scoped = !own && f.scope !== undefined && f.scope.size > 0;
    if (scoped)
      for (const t of f.scope!.values())
        if (
          this.typing().holdsPart(
            t,
            (u) => kindOf(this.typing(), u) === "param",
          )
        )
          scoped = false;
    const literal = (a: Ref<Expr>) =>
      a.kind === "object" || a.kind === "array" || madeLiteral(a);
    if (scoped && !list.some((a) => literal(a))) scoped = false;
    let known: Type[] = [];
    if (!generic || scoped) {
      const instance = this.ctx.instanceOf(target, undefined);
      known = this.ctx.paramTypes(instance);
    }
    for (let i: usize = 0; i < list.length; i++)
      this.expectArg(
        target,
        list[i]!,
        i,
        bounds,
        known,
        !generic || (scoped && literal(list[i]!)),
      );
  }

  // A `Promise.resolve(...)` or `new Promise` given for a `Promise<T>` parameter of a call that
  // writes T, as `id<string>(Promise.resolve("hi"))`, takes that T rather than its own argument's.
  // A packed variadic rest argument with explicit type arguments takes the resolved tuple type.
  /** @throws {CompileError} */
  private expectWritten(this: Mut<this>, target: BodyId, e: Ref<Call>): void {
    if (e.typeArgs.length === 0) return;
    const params = typeParamsOf(this.ctx.view().arenas.bodyOf(target));
    if (e.typeArgs.length !== params.length) return;
    const bounds = this.ctx.implicitOf(target);
    for (let i: usize = 0; i < e.args.length; i++) {
      const t = bounds.get(i);
      if (
        !makesPromise(e.args[i]!) ||
        recOf(this.typing(), t)?.kind !== "interface"
      )
        continue;
      const p = recOf(
        this.typing(),
        this.typing().promiseElement(t as InterfaceType),
      );
      const name = p?.kind === "param" ? p.name : "";
      let k: i64 = -1;
      for (let j: usize = 0; j < params.length; j++)
        if (params[j]!.name === name) k = j as i64;
      if (k < 0) continue;
      const given = this.ctx.resolveType(
        cloneTypeNode(e.typeArgs[k as usize]!),
      );
      const want = this.ctx.tables().typing.promiseInterface(given);
      this.ctx.expect(e.args[i]!, want);
    }
    let restNode: TypeNode | undefined = undefined;
    let last: usize;
    {
      const body = this.ctx.view().arenas.bodyOf(target);
      last = body.params.length;
      if (
        last > 0 &&
        body.params[last - 1]!.rest &&
        body.params[last - 1]!.type !== undefined &&
        e.args.length === last &&
        e.args[last - 1]!.kind === "array"
      ) {
        restNode = cloneTypeNode(body.params[last - 1]!.type!);
      }
    }
    if (restNode !== undefined) {
      let map = new Map<string, TypeNode>();
      for (let j: usize = 0; j < params.length; j++)
        map.set(params[j]!.name, cloneTypeNode(e.typeArgs[j]!));
      const sub = substituted(this.ctx.tables().ids, restNode, map);
      let resolved: Type | undefined = undefined;
      try {
        resolved = this.ctx.resolveType(sub);
      } catch (err) {
        if (!(err instanceof CompileError)) throw err;
      }
      if (resolved !== undefined && this.typing().isTuple(resolved))
        this.ctx.expect(e.args[last - 1]!, resolved);
    }
  }

  // What `expectFrom` expects of the argument at `i`.
  /** @throws {CompileError} */
  private expectArg(
    this: Mut<this>,
    target: BodyId,
    a: Ref<Expr>,
    i: usize,
    bounds: Ref<Map<usize, Bound>>,
    known: Ref<Type[]>,
    isKnown: boolean,
  ): void {
    if (madeLiteral(a)) {
      const callee = this.ctx.view().arenas.bodyOf(target);
      const named =
        i < callee.params.length &&
        callee.params[i]!.type !== undefined &&
        (callee.typeParams?.length ?? 0) === 0 &&
        (callee.scope?.size ?? 0) === 0;
      let met: Type | undefined = bounds.get(i);
      if (met === undefined && isKnown && i < known.length) met = known[i]!;
      else if (met === undefined && named)
        met = this.ctx.writtenParamType(target, i);
      const arrows =
        met !== undefined ? this.expecting().withArrows(a, met) : undefined;
      if (arrows !== undefined) {
        this.expectArgNow(target, arrows, i, bounds, known, isKnown);
        return;
      }
    }
    this.expectArgNow(target, a, i, bounds, known, isKnown);
  }

  /** @throws {CompileError} */
  private expectArgNow(
    this: Mut<this>,
    target: BodyId,
    a: Ref<Expr>,
    i: usize,
    bounds: Ref<Map<usize, Bound>>,
    known: Ref<Type[]>,
    isKnown: boolean,
  ): void {
    const js = this.ctx.view().arenas.bodyOf(target).js !== undefined;
    const t = bounds.get(i);
    const r = recOf(this.typing(), t);
    const variadicCallback =
      r?.kind === "function" &&
      r.rest === true &&
      r.params.length > 0 &&
      recOf(this.typing(), r.params[r.params.length - 1]!)?.kind === "param";
    if (r?.kind === "function" && !variadicCallback) {
      const want = js
        ? this.ctx.tables().typing.jsTakes(t as FunctionType)
        : t!;
      if (js) this.ctx.tables().jsThrowing.addId(a.id);
      this.ctx.expect(a, want);
      if (r.returns === "void") this.expecting().ignoresResult(a);
    }
    // A `new Promise` given for a `Promise<T>` parameter takes its T from there, unless T is still
    // a type parameter: then it is typed from its own arguments, and the call infers T from it.
    const promised =
      r?.kind === "interface"
        ? this.typing().promiseElement(t as InterfaceType)
        : undefined;
    const typing = this.typing();
    const open =
      promised !== undefined &&
      makesPromise(a) &&
      typing.holdsPart(promised, (u) => typing.kindOf(u) === "param");
    if (promised !== undefined && !open) this.ctx.expect(a, t as InterfaceType);
    if (
      t !== undefined &&
      (r?.kind === "object" || r?.kind === "interface") &&
      !hasOpenParam(this.typing(), t)
    )
      this.expecting().meetsDeclared(a, t);
    // An arrow in an object literal given for an object-typed parameter takes its field's type,
    // and a value for a Dyn field is boxed into it.
    if (t !== undefined && r?.kind === "object" && a.kind === "object") {
      for (const p of a.props) {
        if (p.kind !== "property") continue;
        const declared = this.typing().field(
          t as ObjectType,
          keyText(p.key),
        )?.type;
        const fieldOpen =
          declared !== undefined && hasOpenParam(this.typing(), declared);
        const boxes =
          declared !== undefined &&
          this.expecting().boxedIn(declared) !== undefined;
        const dict =
          p.value.kind === "object" &&
          declared !== undefined &&
          (this.expecting().dictOf(declared) !== undefined ||
            this.expecting().optionalDict(declared) !== undefined);
        if (
          declared !== undefined &&
          !fieldOpen &&
          (p.value.kind === "arrow" ||
            boxes ||
            dict ||
            this.expecting().untold(p.value))
        )
          this.ctx.expect(p.value, declared);
      }
    }
    // A parameter of a function that isn't generic has its type before the call; an arrow
    // given to a package is a callback JS keeps, so it owns what it captures.
    const param = isKnown && i < known.length ? known[i] : undefined;
    // A callback given to a package may throw: JS gets its error as an exception.
    if (
      js &&
      param !== undefined &&
      recOf(this.typing(), param)?.kind === "function"
    )
      this.ctx.tables().jsThrowing.addId(a.id);
    if (a.kind !== "arrow" && param !== undefined) {
      const want = js ? this.ctx.tables().typing.jsTakes(param) : param;
      this.ctx.expect(a, want);
    }
    if (a.kind === "arrow" && param !== undefined && js) {
      const want = this.ctx.tables().typing.jsTakes(param);
      this.ctx.expect(a, want);
    }
    // An arrow for an optional callback, a static setter's callable, or a union holding one
    // callable, is stored as that callable. A function generic only through other parameters still
    // writes this one's type.
    const callee = this.ctx.view().arenas.bodyOf(target);
    const plain =
      !isKnown &&
      a.kind === "arrow" &&
      !bounds.has(i) &&
      i < callee.params.length &&
      callee.params[i]!.type !== undefined &&
      (callee.typeParams?.length ?? 0) === 0 &&
      (callee.scope?.size ?? 0) === 0 &&
      callee.self === undefined &&
      !callee.params.some((p) => p.comptime);
    const callback =
      param !== undefined
        ? param
        : plain
          ? this.ctx.writtenParamType(target, i)
          : undefined;
    const optional =
      callback !== undefined && !js
        ? recOf(this.typing(), callback)
        : undefined;
    if (
      a.kind === "arrow" &&
      optional !== undefined &&
      (optional.kind === "union"
        ? optional.members.some((m) => this.expecting().isCallable(m))
        : this.expecting().isCallable(callback!))
    )
      this.ctx.expect(a, callback!);
    // In a generic function, an arrow for a parameter written as an optional function is stored,
    // so it owns what it captures.
    if (!isKnown && a.kind === "arrow") {
      const params = this.ctx.view().arenas.bodyOf(target).params.clone();
      if (i < params.length && optionalFunction(params[i]!))
        this.ctx.exprsState.owning.add(a.id);
      // std's async functions keep a callback in their future and may run it on other threads,
      // as a parallel map does, so it owns what it captures, as `spawnBlocking`'s does.
      const taken = i < params.length && params[i]!.type?.kind === "function";
      const body = this.ctx.view().arenas.bodyOf(target);
      const start = body.start;
      const async = body.async === true && start >= STD_BASE;
      const keeps = KEEPS_CALLBACK.includes(body.name);
      if (taken && (async || (keeps && this.interop().fromStd(start))))
        this.ctx.exprsState.owning.add(a.id);
    }
    // A literal for a tuple parameter or variadic tuple rest parameter is a tuple of its parts.
    if (
      !isKnown &&
      (a.kind === "array" || this.ctx.view().tupleLiterals.has(a))
    ) {
      let written: TypeNode | undefined = undefined;
      let shapeVariadic = false;
      {
        const calleeBody = this.ctx.view().arenas.bodyOf(target);
        if (
          i < calleeBody.params.length &&
          calleeBody.params[i]!.type !== undefined
        ) {
          written = cloneTypeNode(calleeBody.params[i]!.type!);
          const isRest = calleeBody.params[i]!.rest;
          if (written.kind === "ref" && written.args.length === 0) {
            const refName = written.name;
            if (isRest) {
              shapeVariadic = typeParamsOf(calleeBody).some(
                (tp) => tp.name === refName,
              );
            } else {
              shapeVariadic = this.isTupleConstrainedParam(calleeBody, refName);
            }
          }
        }
      }
      if (shapeVariadic) this.ctx.exprsState.shaped.add(a.id);
      else if (written !== undefined) this.expectShaped(a, written);
    }
  }

  // Whether `name` is a type parameter of `body` constrained to `unknown[]`, `readonly unknown[]`,
  // or a tuple type.
  private isTupleConstrainedParam(body: Ref<Body>, name: string): boolean {
    for (const tp of typeParamsOf(body)) {
      if (tp.name !== name || tp.constraint === undefined) continue;
      const c: Ref<TypeNode> =
        tp.constraint.kind === "operator" && tp.constraint.op === "readonly"
          ? tp.constraint.type
          : tp.constraint;
      if (c.kind === "tuple") return true;
      if (
        c.kind === "array" &&
        c.element.kind === "ref" &&
        c.element.name === "unknown"
      )
        return true;
    }
    return false;
  }

  // A literal given for a parameter written as a tuple, `readonly` or not, takes its shape.
  private expectShaped(
    this: Mut<this>,
    a: Ref<Expr>,
    written: Ref<TypeNode>,
  ): void {
    if (written.kind === "operator" && written.op === "readonly") {
      this.expectShaped(a, written.type);
      return;
    }
    if (written.kind !== "tuple") return;
    this.ctx.exprsState.shaped.add(a.id);
    let odd = false;
    let variadicSpread = false;
    for (const n of written.elements) {
      if (n.optional || n.rest) odd = true;
      if (
        n.rest &&
        n.type.kind !== "array" &&
        !(
          n.type.kind === "ref" &&
          (n.type.name === "Array" || n.type.name === "ReadonlyArray")
        )
      )
        variadicSpread = true;
    }
    if (odd && !variadicSpread)
      this.ctx.exprsState.shapedBy.setId(a.id, {
        id: written.id,
        kind: "tuple",
        elements: cloneElements(written.elements),
        start: written.start,
        end: written.end,
      });
  }

  // A generic function named as a value: its own type, each call of which instantiates it.
  /** @throws {CompileError} */
  genericValue(this: Mut<this>, f: Ref<Body>, e: Ref<Expr>): Type {
    if (f.foreign === true)
      throw unsupported(
        f.rust !== undefined
          ? "unsupported.rustFunctionsAsValues"
          : "unsupported.cFunctionsAsValues",
        e,
      );
    return this.ctx
      .tables()
      .typing.genericFunctionType(f.name, "a generic function");
  }

  // The generic function a generic function value names, when the callee is a local or a field
  // holding one; read for nothing else, it is called directly, in this instance.
  /** @throws {CompileError} */
  genericTarget(
    this: Mut<this>,
    callee: Ref<Expr>,
    receiver: Type | undefined,
  ): Ref<Body> | undefined {
    let held: Type | undefined = undefined;
    if (callee.kind === "ident") {
      const localId = this.ctx.lookup(callee.name, undefined);
      const local =
        localId === undefined
          ? undefined
          : this.ctx.view().arenas.localOf(localId);
      if (local === undefined) return undefined;
      held = local.type;
      const localKey = local.localId;
      if (this.ctx.tables().session.plain === true)
        this.ctx.locals().setId(callee.id, localKey);
      else this.ctx.locals().set(cloneExpr(callee), localKey);
    } else if (
      callee.kind === "member" &&
      this.pure(callee) &&
      receiver !== undefined &&
      (kindOf(this.typing(), receiver) === "class" ||
        kindOf(this.typing(), receiver) === "object")
    ) {
      if (
        kindOf(this.typing(), receiver) === "class" &&
        this.expecting().inheritedOf(
          receiver as ClassType as ClassType,
          "methods",
          callee.name,
        ) !== undefined
      )
        return undefined;
      held = this.typing().field(
        receiver as ObjectType | ClassType as ClassType | ObjectType,
        callee.name,
      )?.type;
      // A getter on the way runs code the direct call would skip.
      const t = this.expecting().heldBy(held);
      const r = recOf(this.typing(), t);
      if (
        r?.kind === "closure" &&
        r.generic !== undefined &&
        this.throughGetter(callee)
      )
        throw unsupported(
          "unsupported.callsGenericFunctionValueReadThrough",
          callee,
        );
    }
    if (held === undefined) return undefined;
    const t = this.expecting().heldBy(held)!;
    const r = recOf(this.typing(), t);
    return r?.kind === "closure" && r.generic !== undefined
      ? this.ctx.view().arenas.bodyOf(this.ctx.byName().get(r.generic))
      : undefined;
  }

  // A name or `this`, or fields read from one, which reading has no effect of its own unless a
  // getter is on the way.
  private pure(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.pureNow(now) : this.pureNow(given);
  }

  private pureNow(this: Mut<this>, e: Ref<Expr>): boolean {
    return (
      e.kind === "ident" ||
      e.kind === "this" ||
      (e.kind === "member" && !e.optional && this.pure(e.object))
    );
  }

  /** @throws {CompileError} */
  private throughGetter(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.throughGetterNow(now)
      : this.throughGetterNow(given);
  }

  /** @throws {CompileError} */
  private throughGetterNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "member") return false;
    const object = this.ctx.held().types.get(e.object);
    const held = this.expecting().heldBy(object);
    const getter =
      kindOf(this.typing(), held) === "class" &&
      this.expecting().inheritedOf(held as ClassType, "getters", e.name) !==
        undefined;
    return getter || this.throughGetter(e.object);
  }

  // The nested function a name calls, unless it is async, whose future holds what it uses. A
  // closure owning what it captures, async or `move`, takes the function as made where it is.
  nestedFunction(this: Mut<this>, name: string): LocalId | undefined {
    if (this.ctx.st.owning) return undefined;
    const local = this.ctx.peek(name);
    return local !== undefined && this.ctx.nestedLocal(local)
      ? local
      : undefined;
  }

  // `name(...)` on a nested function builds its environment for the call from this body's
  // bindings for what it captures, so a closure calling it captures those, not the function,
  // and changes what the function changes.
  /** @throws {CompileError} */
  nestedCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "ident" }>>,
    local: LocalId,
  ): { type: Type; what: string } {
    this.nestedEnv(e, local, callee);
    const type = this.ctx.view().arenas.localOf(local).type;
    return this.closureCall(e, callee, type);
  }

  // Records this body's bindings for what a nested function captures, captured if need be,
  // each changing where the function changes it.
  /** @throws {CompileError} */
  nestedEnv(
    this: Mut<this>,
    e: Ref<Expr>,
    local: LocalId,
    at: Ref<Extract<Expr, { kind: "ident" }>>,
  ): void {
    this.ctx.tables().nestedUsed.add(local);
    const written = this.ctx.view().arenas.localOf(local).type;
    const lowered = this.ctx.tables().typing.lower(written);
    const called = this.ctx.closureBody(lowered as ClosureType);
    const captures = [
      ...this.ctx.view().arenas.instanceOf(called).captures!.entries(),
    ];
    let env: LocalId[] = [];
    for (const [alias, id] of captures) {
      // A closure captures it here, where the variable is named only through the function.
      const from = id as LocalId;
      const name = this.ctx.view().arenas.localOf(from).name;
      const id2714_1 = nextId(this.ctx.tables().ids);
      const mine = this.ctx.reach(from, {
        id: id2714_1,
        kind: "ident",
        name,
        start: at.start,
        end: at.end,
      });
      const changed = this.ctx.view().arenas.instanceOf(called).changed === undefined ? undefined : this.ctx.view().arenas.instanceOf(called).changed.clone();
      if (changed !== undefined && changed.has(alias))
        this.ctx.exprsChangesLocal(mine, "", "change", at, false);
      for (const assigns of changesIn(this.ctx.view().arenas, called, alias))
        this.ctx.notesChange(mine, assigns, at);
      for (const path of lentOnOf(this.ctx.view().arenas, called, alias))
        this.ctx.changesPath(mine, path, "mutably borrow", at);
      const replaced = this.ctx.view().arenas.instanceOf(called).replaced === undefined ? undefined : this.ctx.view().arenas.instanceOf(called).replaced.clone();
      if (replaced !== undefined && replaced.has(alias))
        this.ctx.replaces(mine, at);
      env.push(mine);
    }
    this.ctx.envOf(e, called, env);
  }

  // A call of a closure held by a variable runs the closure's body.
  /** @throws {CompileError} */
  closureCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Expr>,
    known?: Type,
  ): { type: Type; what: string } {
    const held = known ?? this.ctx.value(callee);
    const name = callee.kind === "ident" ? `'${callee.name}'` : "this function";
    if (
      this.typing().constructs(held) &&
      !this.ctx.view().constructCalls.has(e)
    )
      throw new CompileError(
        "E0503",
        `${name} constructs a class, which takes 'new', as in 'new ${callee.kind === "ident" ? callee.name : "C"}(...)'`,
        callee.start,
        callee.end,
      );
    const through = this.expecting().heldBy(held)!;
    // A generic function value reached here isn't a name or a field, which `callee` calls.
    const r = recOf(this.typing(), through);
    if (r?.kind === "closure" && r.generic !== undefined)
      throw unsupported(
        "unsupported.callsGenericFunctionValueIsntName",
        callee,
      );
    if (this.expecting().isCallable(through))
      return this.interop().callableCall(e, callee, through as DynType);
    if (this.expecting().isMockFn(through)) {
      const tb = this.ctx.tables();
      const method: Expr = {
        id: nextId(tb.ids),
        kind: "member",
        object: cloneExpr(callee),
        name: "call",
        optional: false,
        start: callee.start,
        end: callee.end,
      };
      const made = tb.rewrites.replace(e, {
        ...callNode(e),
        callee: method,
      });
      return this.receivers().callMade(made);
    }
    // A parameter of a function type calls it through its signature; its instance, the
    // closure it was given.
    if (this.typing().isPoison(held)) {
      for (const a of e.args) {
        if (a.kind === "spread") this.ctx.value(a.value);
        else this.ctx.value(a);
      }
      return { type: held, what: "value" };
    }
    const bound = boundFunction(this.typing(), held);
    const type = recOf(this.typing(), bound !== undefined ? bound : held);
    if (
      type === undefined ||
      (type.kind !== "closure" && type.kind !== "function")
    ) {
      const bound = boundFunction(this.typing(), held);
      throw catalogued(
        "E0503",
        "expr.notCallable",
        [this.typing().show(bound !== undefined ? bound : held)],
        callee.start,
        callee.end,
      );
    }
    if (type.kind === "function" && type.generic !== undefined) {
      const got = this.receivers().familyCall(e, type, name);
      if (got.throws !== undefined) this.ctx.raise(e, got.throws, name);
      return got;
    }
    if (e.typeArgs.length > 0)
      throw callee.kind === "ident"
        ? catalogued("E0106", "expr.noTypeArgs", [callee.name], e.start, e.end)
        : catalogued("E0106", "expr.functionNoTypeArgs", [], e.start, e.end);
    if (type.rest === true) {
      const packed = this.expecting().packRestOf(e, type.params.length);
      if (packed !== undefined && packed.kind === "call")
        return this.closureCall(packed, packed.callee, held);
    }
    const params: Type[] = type.params.slice();
    const declaredThrows = type.throws;
    const declaredReturns = type.returns;
    const closure =
      type.kind === "closure"
        ? this.ctx.closureBody(
            (bound !== undefined ? bound : held) as ClosureType,
          )
        : undefined;
    if (closure !== undefined) {
      const closureBody = this.ctx.view().arenas.instanceOf(closure).body;
      const params = this.ctx
        .view()
        .arenas.bodyOf(closureBody)
        .params.map((p) => cloneParam(p));
      arity(e.args.length, params, e);
    } else if (
      e.args.length > params.length ||
      e.args.length < leastArgs(type.names, params.length)
    ) {
      throw catalogued(
        "E0501",
        params.length === 1 ? "expr.expectedOneArg" : "expr.expectedArgs",
        [`${params.length}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    }
    let i: usize = 0;
    for (const a of e.args) {
      if (a.kind !== "arrow" || this.expecting().isCallable(params[i]!))
        this.ctx.expect(a, params[i]!);
      const t = this.ctx.value(a);
      let shown: Type = params[i]!;
      if (closure !== undefined) {
        const closureBody = this.ctx.view().arenas.instanceOf(closure).body;
        const written = this.ctx.view().arenas.bodyOf(closureBody).params.clone();
        const param = i < written.length ? cloneParam(written[i]!) : undefined;
        const defaulted =
          param !== undefined ? this.defaultedArg(a, t, param) : undefined;
        if (defaulted !== undefined) shown = defaulted;
      }
      this.coerceArg(a, t, params[i]!, shown);
      i++;
    }
    const given = this.ctx.tables().typing.lower(held);
    const run = recOf(this.typing(), given);
    if (run?.kind === "closure") {
      const body = this.ctx.closureBody(given as ClosureType);
      this.ctx.calls().set(e, body);
    }
    // The closure it runs throws what it throws, which its function type may only widen.
    const error = run?.kind === "closure" ? run.throws : declaredThrows;
    if (error !== undefined) this.ctx.raise(e, error, name);
    // Where the signature says `Promise<T>`, the call gives the future of the closure it was given.
    const returns =
      run?.kind === "closure" &&
      this.typing().promiseElement(declaredReturns) !== undefined
        ? run.returns
        : declaredReturns;
    const promised = this.typing().promiseThrows(declaredReturns);
    if (promised !== undefined && returns !== declaredReturns)
      this.ctx.exprsState.promisedThrows.set(cloneExpr(e), promised);
    // An async arrow's future holds a copy of what it captured, references too.
    if (
      kindOf(this.typing(), returns) === "future" &&
      this.typing().holdsRef(returns)
    )
      this.expecting().borrowsAt(e, [cloneExpr(callee)]);
    return { type: this.ctx.tables().typing.unfolded(returns), what: name };
  }

  // `t[0]` on a tuple reads its field `0`: the index is a number written in place naming one of
  // its elements, and the expression becomes that field's read.
  /** @throws {CompileError} */
  untuple(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.untupleNow(now) : this.untupleNow(given);
  }

  // `t.at(k)` on a tuple, k a number written in place: the element at k, counted from the end
  // when negative, as JavaScript's `at` counts. Anything else is left to the method call.
  /** @throws {CompileError} */
  tupleAt(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } | undefined {
    if (
      e.args.length !== 1 ||
      e.typeArgs.length > 0 ||
      callee.optional ||
      e.optional
    )
      return undefined;
    const a: Ref<Expr> = e.args[0]!;
    const k =
      a.kind === "int"
        ? a.value
        : a.kind === "unary" && a.op === "-" && a.operand.kind === "int"
          ? -a.operand.value
          : undefined;
    if (k === undefined) return undefined;
    if (callee.object.kind === "ident")
      this.ctx.exprsState.objects.add(callee.object.id);
    const through = this.ctx.value(callee.object);
    this.ctx.exprsState.once.add(callee.object.id);
    const held = isRefType(this.typing(), through)
      ? this.typing().rec(through).to
      : through;
    if (
      !this.typing().isTuple(held) ||
      this.typing().rec(held as ObjectType).match === true
    )
      return undefined;
    const tuple = held as ObjectType;
    const r = this.typing().rec(tuple);
    const head = BigInt(this.typing().elementsOf(tuple).length);
    const tail = BigInt(this.typing().tailOf(tuple).length);
    let name: string | undefined = undefined;
    const required = r.required !== undefined ? BigInt(r.required) : head;
    if (k >= 0n && k < required) name = String(k);
    else if (k < 0n && -k <= tail) name = String(k);
    else if (
      k < 0n &&
      r.rest === undefined &&
      r.required === undefined &&
      -k <= head
    )
      name = String(head + k);
    if (name === undefined)
      throw catalogued(
        "E0117",
        "expr.tupleNoElementAt",
        [this.typing().show(tuple), `${k}`],
        a.start,
        a.end,
      );
    const at = { start: e.start, end: e.end };
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "member",
      object: cloneExpr(callee.object),
      name,
      optional: false,
      ...at,
    });
    return this.receivers().callMade(made);
  }

  /** @throws {CompileError} */
  private untupleNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    // Named as the object of an index, as the index's own check would name it.
    if (e.object.kind === "ident") this.ctx.exprsState.objects.add(e.object.id);
    const through = this.ctx.value(e.object);
    // Whatever reads the object next, the index's check or the field's, takes this type, so a
    // chain of indexes is checked once, not once per level and again for each.
    this.ctx.exprsState.once.add(e.object.id);
    const held = isRefType(this.typing(), through)
      ? this.typing().rec(through).to
      : through;
    const r = recOf(this.typing(), held);
    const object =
      r?.kind === "shared" ? this.ctx.tables().typing.lower(r.of) : held;
    if (!this.typing().isTuple(object)) return this.keyRead(e, object);
    // Parts of the index the read is made of, copied, since the read is built from them.
    const parts = { ...e };
    const count = this.typing().elementsOf(object as ObjectType).length;
    if (e.index.kind !== "int")
      throw catalogued(
        "E0117",
        "expr.tupleComputedIndex",
        [this.typing().show(object)],
        e.index.start,
        e.index.end,
      );
    const n = e.index.value;
    // Past the elements before a rest that more elements follow, an index may land in either.
    const tail = this.typing().tailOf(object as ObjectType).length;
    if (n >= BigInt(count) && tail > 0)
      throw catalogued(
        "E0117",
        "expr.tuplePastRest",
        [this.typing().show(object), `${count}`],
        e.index.start,
        e.index.end,
      );
    // Past a rest tuple's fixed elements, an index reads its array, panicking past the end.
    if (
      n >= BigInt(count) &&
      this.typing().rec(object as ObjectType).rest !== undefined
    ) {
      const at = { start: e.index.start, end: e.index.end };
      const array: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: parts.object,
        name: "...",
        optional: false,
        start: e.object.start,
        end: e.object.end,
      };
      this.ctx.tables().restStarts.setId(array.id, count);
      const tb = this.ctx.tables();
      tb.rewrites.replace(e, {
        ...e,
        object: array,
        index: {
          id: nextId(tb.ids),
          kind: "int",
          value: n - BigInt(count),
          ...at,
        },
      });
      return true;
    }
    if (n >= BigInt(count))
      throw catalogued(
        "E0117",
        "expr.tupleIndex",
        [this.typing().show(object), `${count}`, `${n}`],
        e.index.start,
        e.index.end,
      );
    if (e.optional)
      throw unsupported("unsupported.optionalIndexExpressions", e);
    const tables = this.ctx.tables();
    tables.rewrites.replace(e, {
      id: 0,
      kind: "member",
      object: parts.object,
      name: String(n),
      optional: false,
      start: e.start,
      end: e.end,
    });
    return true;
  }

  // The directory of the package whose file holds the offset `at`, none for std's own code.
  private packageAt(at: usize): string | undefined {
    const files: Ref<SourceFile[]> = this.ctx.view().files;
    const place = writtenAt(files, at);
    const f = files.findLast((x) => place >= x.base);
    return f === undefined || f.std || place - f.base >= (FILE_SPAN as usize)
      ? undefined
      : f.pkg;
  }

  // Refuses a dependency's call at `e` of a static method, running `body` of the class a type
  // it was given stands for, when that is one of std's needing what the dependency may not use.
  /** @throws {CompileError} */
  private heldTo(e: Ref<Call>, body: BodyId): void {
    const dir = this.packageAt(e.start);
    if (dir === undefined || this.ctx.view().packages === undefined) return;
    const b = this.ctx.view().arenas.bodyOf(body);
    const owner = b.declared ?? b.owner;
    const start = b.start;
    if (owner === undefined) return;
    const shown = this.typing().show(owner).split("<")[0]!;
    const tables = this.ctx.view();
    const module = stdModuleAt(tables.files, start);
    if (module === undefined && start < STD_BASE) return;
    const from = module?.slice("std:".length as i64) ?? "";
    const refused = tables.packages!.barred.get(barredKey(dir, from, shown));
    if (refused === undefined) return;
    let error = refused.clone();
    error.start = e.start;
    error.end = e.end;
    throw error;
  }

  // Whether no value of type `t` can be called.
  private onlyData(t: Type): boolean {
    const r = recOf(this.typing(), t);
    if (r?.kind === "union") return r.members.every((m) => this.onlyData(m));
    return (
      typeof t === "string" ||
      ["literal", "object", "array", "map"].includes(
        kindOf(this.typing(), t) ?? "",
      )
    );
  }

  // Whether a value of type `t`, used at `at`, may be a Router, or a class extending one, in code a
  // dependency may have written.
  private mayRoute(t: Type, at: usize): boolean {
    const own = this.packageAt(at);
    const tables = this.ctx.view();
    if (tables.packages === undefined) return false;
    if (tables.packages!.placed && own === tables.packages!.root) return false;
    const typing = this.typing();
    let left: Type[] = [t];
    while (left.length > 0) {
      const c = left.pop()!;
      const r = recOf(typing, c);
      if (r?.kind === "param") {
        // No Router's when the bound gives it a type that can't be called.
        const field = typing
          .fieldsOf(c as Exclude<Type, string>)
          .find((f) => f.name === "static");
        if (field === undefined || !this.onlyData(field.type)) return true;
      }
      if (/^(State)?Router\b/.test(typing.show(c))) return true;
      if (r?.kind === "union") for (const m of r.members) left.push(m);
      if (r?.kind === "class" && r.base !== undefined) left.push(r.base);
    }
    return false;
  }

  // The union of literal keys a type names, when it has at least two literal members.
  literalKeyUnion(t: Type): UnionType | undefined {
    const deref = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const dr = recOf(this.typing(), deref);
    const unwrapped =
      dr?.kind === "param" ? (dr.concrete ?? dr.bound ?? deref) : deref;
    const ur = recOf(this.typing(), unwrapped);
    if (ur?.kind !== "union" || ur.members.length < 2) return undefined;
    for (const m of ur.members) {
      if (recOf(this.typing(), m)?.kind !== "literal") return undefined;
    }
    return unwrapped as UnionType;
  }

  // `o[k]` on an object or class with a finite union of literal keys reads the matching field
  // through a switch, returning the union of field types, borrowed where a field doesn't copy.
  // When writing (`o[k] = v`), every referenced field must be writable and share one type.
  /** @throws {CompileError} */
  keyUnionIndex(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    object: Type,
    linked: boolean,
  ): Type | undefined {
    const writing = this.ctx.exprsState.writing === e.id;
    const r = recOf(this.typing(), object);
    const shaped = (k: string | undefined) => k === "object" || k === "class";
    if (writing) {
      if (!shaped(r?.kind)) return undefined;
    } else if (
      !shaped(r?.kind) &&
      r?.kind !== "param" &&
      !(
        r?.kind === "union" &&
        r.members.every((m) =>
          shaped(kindOf(this.typing(), this.typing().unboxed(m))),
        )
      )
    )
      return undefined;
    if (linked) throw unsupported("unsupported.optionalIndexExpressions", e);
    const rawKey = this.ctx.value(e.index);
    const keyUnion = this.literalKeyUnion(rawKey);
    if (keyUnion === undefined) return undefined;
    let resultTypes: Type[] = [];
    const keyMembers = [...this.typing().rec(keyUnion).members];
    for (const m of keyMembers) {
      const mr = this.typing().rec(m as LiteralType);
      const name = literalKey(mr.value);
      if (name === "static" && this.mayRoute(object, e.start))
        throw unknownKey(e.index, "keys.static", []);
      if (name === DISPOSE || name === ASYNC_DISPOSE)
        throw disposedByHand(e, name === ASYNC_DISPOSE);
      if (name.startsWith("#"))
        throw catalogued(
          "E0502",
          "expr.privateFieldName",
          [name, this.receivers().placeText(e.object)],
          e.index.start,
          e.index.end,
        );
      let leafTypes: Type[] = [];
      this.fieldsForKey(object, name, e, leafTypes, writing);
      if (writing) {
        for (const fieldType of leafTypes) resultTypes.push(fieldType);
        continue;
      }
      for (const fieldType of leafTypes) {
        const read = this.expecting().readFrom(e.id, e.object, fieldType);
        if (this.typing().isCopy(read)) {
          resultTypes.push(read);
        } else if (
          this.typing().isOption(read) &&
          this.typing().rec(read).members.length === 2
        ) {
          const rawInner = this.typing()
            .rec(read)
            .members.find((x) => x !== "null")!;
          const inner = this.ctx.tables().typing.unfolded(rawInner);
          const lent = this.ctx.tables().typing.refType(inner, false);
          resultTypes.push(this.ctx.tables().typing.unionType([lent, "null"]));
        } else {
          resultTypes.push(this.ctx.tables().typing.refType(read, false));
        }
      }
    }
    if (writing) {
      const first = resultTypes[0]!;
      for (let i: usize = 1; i < resultTypes.length; i++) {
        if (resultTypes[i]! !== first) {
          let shown: string[] = [];
          for (const t of resultTypes) {
            const s = this.typing().show(t);
            if (!shown.includes(s)) shown.push(s);
          }
          throw new CompileError(
            "E0109",
            `cannot assign to '${this.receivers().placeText(e)}' because its keys refer to fields of different types (${shown.join(", ")})`,
            e.start,
            e.end,
          );
        }
      }
      return first;
    }
    const result = this.ctx.tables().typing.unionType(resultTypes);
    if (this.typing().holdsRef(result))
      this.expecting().borrowsAt(e, [cloneExpr(e.object)]);
    return result;
  }

  /** @throws {CompileError} */
  private fieldsForKey(
    this: Mut<this>,
    owner: Type,
    name: string,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    out: Mut<Type[]>,
    writing = false,
  ): void {
    const unwrapped = this.ctx.tables().typing.unfolded(owner);
    const r = recOf(this.typing(), unwrapped);
    if (r?.kind === "union") {
      const members = [...r.members];
      for (const m of members) this.fieldsForKey(m, name, e, out, writing);
      return;
    }
    if (r?.kind === "param") {
      const f = this.typing()
        .fieldsOf(unwrapped as Exclude<Type, string>)
        .find((x) => x.name === name);
      if (f === undefined) {
        const names = this.typing()
          .fieldsOf(unwrapped as Exclude<Type, string>)
          .map((x) => x.name);
        throw catalogued(
          "E0502",
          "expr.noProperty",
          [name, this.typing().show(unwrapped), didYouMean(name, names)],
          e.index.start,
          e.index.end,
        );
      }
      out.push(this.ctx.tables().typing.unfolded(f.type));
      return;
    }
    if (r?.kind === "class") this.expecting().cls(unwrapped as ClassType);
    const f = this.typing().field(unwrapped as ObjectType | ClassType, name);
    if (f === undefined) {
      const names = this.typing()
        .fieldsOf(unwrapped as ObjectType | ClassType)
        .map((x) => x.name);
      throw catalogued(
        "E0502",
        "expr.noProperty",
        [name, this.typing().show(unwrapped), didYouMean(name, names)],
        e.index.start,
        e.index.end,
      );
    }
    if (r?.kind === "class") {
      const declaring = this.receivers().declaring(
        unwrapped as ClassType,
        name,
      );
      this.expecting().visible(f.access, declaring, name, e);
    }
    if (writing && f.readonly === true)
      throw catalogued(
        "E0208",
        "expr.readOnlyProperty",
        [f.name],
        e.start,
        e.end,
      );
    out.push(this.ctx.tables().typing.unfolded(f.type));
  }

  // `o[K]` on an object or an instance, with a key known while compiling, reads the field it names.
  /** @throws {CompileError} */
  private keyRead(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    object: Type,
  ): boolean {
    const r = recOf(this.typing(), object);
    const shaped = (k: string | undefined) => k === "object" || k === "class";
    // A type parameter, an object-typed parameter's included, reads its fields as a member does.
    if (
      !shaped(r?.kind) &&
      r?.kind !== "param" &&
      !(
        r?.kind === "union" &&
        r.members.every((m) =>
          shaped(kindOf(this.typing(), this.typing().unboxed(m))),
        )
      )
    )
      return false;
    notByHand(e);
    // Reading or writing by a finite union of literal keys is checked as a key-union index rather
    // than rewritten to a single member access.
    if (
      e.index.kind !== "string" &&
      e.index.kind !== "int" &&
      e.index.kind !== "float" &&
      e.index.kind !== "template" &&
      !(
        e.index.kind === "member" &&
        e.index.object.kind === "ident" &&
        e.index.object.name === "Symbol"
      )
    ) {
      const rawKey = this.ctx.value(e.index);
      this.ctx.exprsState.once.add(e.index.id);
      if (this.literalKeyUnion(rawKey) !== undefined) return false;
    }
    const name = this.ctx.knownKey(e.index);
    // What a dependency may do is read off the names it writes, so this one is written as a name.
    if (name === "static" && this.mayRoute(object, e.start))
      throw unknownKey(e.index, "keys.static", []);
    if (name === DISPOSE || name === ASYNC_DISPOSE)
      throw disposedByHand(e, name === ASYNC_DISPOSE);
    if (name.startsWith("#"))
      throw catalogued(
        "E0502",
        "expr.privateFieldName",
        [name, this.receivers().placeText(e.object)],
        e.index.start,
        e.index.end,
      );
    if (e.optional)
      throw unsupported("unsupported.optionalIndexExpressions", e);
    const parts = { ...e };
    const tables = this.ctx.tables();
    if (name.startsWith("__")) tables.keyed.add(e.end);
    tables.rewrites.replace(e, {
      id: 0,
      kind: "member",
      object: parts.object,
      name,
      optional: false,
      start: e.start,
      end: e.end,
    });
    return true;
  }

  // `take(place)` as `take<T>(place, empty)`: T is read from the place alone and passed, so the
  // empty value put in takes no part in inferring it, and is checked against it as any argument is.
  /** @throws {CompileError} */
  private take(
    this: Mut<this>,
    e: Ref<Call>,
    foundId: BodyId | undefined,
  ): { type: Type; what: string } {
    const place: Ref<Expr> = e.args[0]!;
    const given = this.ctx.value(place);
    this.ctx.exprsState.once.add(place.id);
    const lent = recOf(this.typing(), given);
    const t = lent !== undefined && lent.kind === "ref" ? lent.to : given;
    const typeArg = this.interop().presetNode(t, {
      start: e.start,
      end: e.end,
    });
    const empty = this.emptyFor(t, place);
    const made = this.ctx.tables().rewrites.replace(e, {
      ...callNode(e),
      args: [cloneExpr(place), empty],
      typeArgs: [typeArg],
    });
    if (made.kind !== "call")
      throw catalogued("E0504", "expr.takeArgs", [], e.start, e.end);
    return this.calleeFound(made, foundId);
  }

  // The value `take` leaves in a place: its type's default.
  /** @throws {CompileError} */
  private emptyFor(this: Mut<this>, t: Type, place: Ref<Expr>): Expr {
    const found = this.defaultOf(t, { start: place.start, end: place.end });
    if (found !== undefined) return found;
    throw catalogued(
      "E0504",
      "expr.takeNoEmpty",
      [this.typing().show(t)],
      place.start,
      place.end,
    );
  }

  // `T.default()`, and `default of<T>()` that `@derive(Default)` writes: T's default value, made
  // in each instance, since a type parameter's is known only there.
  /** @throws {CompileError} */
  typeDefault(
    this: Mut<this>,
    e: Ref<Call>,
    t: Type,
  ): { type: Type; what: string } {
    const what = "'default()'";
    if (e.args.length > 0 || e.optional)
      throw catalogued("E0504", "expr.defaultArgs", [], e.start, e.end);
    // Each instance rewrites the call into its own type's default, so the body is checked and
    // compiled per instance, from a copy of its own, rather than once with a placeholder.
    const r = recOf(this.typing(), t);
    if (r !== undefined && r.kind === "param" && r.concrete === undefined)
      throw catalogued(
        "E0114",
        "typefns.typeParamNotYet",
        [what, r.name],
        e.start,
        e.end,
      );
    const found = this.defaultOf(t, { start: e.start, end: e.end });
    if (found === undefined)
      throw catalogued(
        "E0504",
        "expr.noDefault",
        [this.typing().show(t)],
        e.start,
        e.end,
      );
    const at = { start: e.start, end: e.end };
    // A literal takes the type asked for, as `0 as u8` and `null as string | null` do. An empty
    // array goes where it is wanted as `[]` does, since `as` refuses 'never[]'.
    const typed: Expr =
      found.kind === "call" || found.kind === "array"
        ? found
        : {
            id: nextId(this.ctx.tables().ids),
            kind: "as",
            expr: found,
            type: this.interop().presetNode(t, at),
            ...at,
          };
    const made = this.ctx.tables().rewrites.replace(e, typed);
    return { type: this.ctx.value(made), what };
  }

  // `T.parse(s)` on a type parameter: a static method its bound's interface declares, checked
  // against that signature with `this` standing for T, and in an instance running the static
  // method of the class T stands for. A body checked per instance sees the class itself, whose
  // static is called as any. Undefined when T's bound declares no static of the name and the call
  // may mean something else, as `T.default()` does.
  /** @throws {CompileError} */
  typeStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    name: string,
  ): { type: Type; what: string } | undefined {
    const at = { start: callee.object.start, end: callee.object.end };
    const node: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name,
      args: [],
      ...at,
    };
    const t = this.ctx.resolveType(node);
    const what = `'${name}.${callee.name}'`;
    if (isClassType(this.typing(), t)) {
      const own = this.expecting().inheritedOf(t, "statics", callee.name);
      if (own === undefined) return undefined;
      const ownId = own.bodyId;
      const access = own.access;
      const declaring = own.declared !== undefined ? own.declared! : own.owner!;
      this.expecting().visible(access, declaring, callee.name, callee);
      this.heldTo(e, ownId);
      return this.calleeFound(e, ownId);
    }
    const r = recOf(this.typing(), t);
    if (r === undefined || r.kind !== "param") return undefined;
    const concreteType = r.concrete;
    const trait = recOf(this.typing(), r.bound);
    let found: Method | undefined = undefined;
    let self: Type | undefined = undefined;
    if (
      trait !== undefined &&
      trait.kind === "interface" &&
      trait.statics !== undefined
    ) {
      for (const m of trait.statics)
        if (found === undefined && m.name === callee.name) found = { ...m };
      self = trait.self;
    }
    if (found === undefined || self === undefined) {
      if (callee.name === "default") return undefined;
      throw catalogued(
        "E0502",
        "expr.noStaticOnParameter",
        [callee.name, name],
        callee.start,
        callee.end,
      );
    }
    if (e.optional || callee.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        [`${name}.${callee.name}`],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.noTypeArgsExpected", [], e.start, e.end);
    const count = found.params.length;
    const least = found.least ?? count;
    if (e.args.length < count && e.args.length >= least) {
      const filled = this.expecting().fillNulls(e, count);
      if (
        filled !== undefined &&
        filled.kind === "call" &&
        filled.callee.kind === "member"
      )
        return this.typeStatic(filled, filled.callee, name);
    }
    if (e.args.length !== count)
      throw catalogued(
        "E0501",
        count === 1 ? "expr.expectedOneArg" : "expr.expectedArgs",
        [`${count}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    let swap = new TypeMap<Type, Type>();
    swap.set(self, t);
    for (let i: usize = 0; i < e.args.length; i++) {
      const given = this.ctx.value(e.args[i]!);
      const wanted = this.ctx.tables().typing.replaced(found.params[i]!, swap);
      this.ctx.coerceAs(
        e.args[i]!,
        given,
        wanted,
        "expr.argumentNotAssignable",
        [],
      );
    }
    const returns = this.ctx.tables().typing.replaced(found.returns, swap);
    const throws =
      found.throws !== undefined
        ? this.ctx.tables().typing.replaced(found.throws, swap)
        : undefined;
    if (throws !== undefined && !this.typing().isNever(throws))
      this.ctx.raise(e, throws, what);
    const concrete =
      concreteType !== undefined && isClassType(this.typing(), concreteType)
        ? concreteType
        : undefined;
    if (concrete === undefined) return { type: returns, what };
    // The instance runs the class's own static, chosen when the call's bound was checked.
    const target = this.expecting().inheritedOf(
      concrete,
      "statics",
      callee.name,
    )!;
    const targetId = target.bodyId;
    const async = target.async === true;
    this.heldTo(e, targetId);
    let argTypes: Type[] = [];
    for (const a of e.args) {
      const coerced = this.ctx.held().coercions.get(a);
      argTypes.push(
        coerced !== undefined ? coerced : this.ctx.held().types.get(a)!,
      );
    }
    const instance = this.ctx.instantiate(
      targetId,
      e.typeArgs,
      e.args,
      argTypes.slice(),
      e,
      undefined,
    );
    this.ctx.calls().set(e, instance);
    this.receivers().storesCallbacks(e.args, argTypes, instance);
    const error = this.ctx.errorOf(instance);
    if (error !== undefined && error !== throws && !async)
      this.ctx.raise(e, error, what);
    return { type: returns, what };
  }

  // A type's default value, as Rust's `Default` gives it: zero, false, the empty string, array,
  // Map or Set, null for a type holding it, and `C.default()` for a class that has one.
  /** @throws {CompileError} */
  private defaultOf(
    this: Mut<this>,
    t: Type,
    place: Ref<Span>,
  ): Expr | undefined {
    const lowered = this.ctx.tables().typing.lower(t);
    const r = recOf(this.typing(), lowered);
    const at = { start: place.start, end: place.end };
    const id = nextId(this.ctx.tables().ids);
    if (lowered === "string") return { id, kind: "string", value: "", ...at };
    if (lowered === "boolean") return { id, kind: "bool", value: false, ...at };
    if (lowered === "f64" || lowered === "f32")
      return { id, kind: "float", value: 0, ...at };
    if (lowered === "bigint") return { id, kind: "bigint", value: 0n, ...at };
    if (isNumeric(lowered)) return { id, kind: "int", value: 0n, ...at };
    if (r !== undefined && r.kind === "union" && r.members.includes("null"))
      return { id, kind: "null", ...at };
    if (r !== undefined && r.kind === "array")
      return { id, kind: "array", elements: [], ...at };
    if (r !== undefined && r.kind === "map" && r.dict !== true) {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: r.set ? "Set" : "Map",
        ...at,
      };
      const typeArgs: TypeNode[] = r.set
        ? [this.interop().presetNode(r.key, at)]
        : [
            this.interop().presetNode(r.key, at),
            this.interop().presetNode(r.value, at),
          ];
      return { id, kind: "new", callee, typeArgs, args: [], ...at };
    }
    const named =
      r !== undefined && r.kind === "class"
        ? this.defaulting(lowered as ClassType)
        : undefined;
    if (named === undefined) return undefined;
    const object: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: named!,
      ...at,
    };
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object,
      name: "default",
      optional: false,
      ...at,
    };
    return {
      id,
      kind: "call",
      callee,
      typeArgs: [],
      args: [],
      optional: false,
      ...at,
    };
  }

  // The name a class with a static `default` is declared under, for a call of it.
  // A generic class's instance and a class local to a function aren't found by name yet.
  /** @throws {CompileError} */
  private defaulting(this: Mut<this>, t: ClassType): string | undefined {
    const c = this.ctx.classOf(t);
    const tb = this.ctx.tables();
    if (
      inheritedId(tb.arenas, tb.arenas.classOf(c), "statics", "default") ===
      undefined
    )
      return undefined;
    for (const [name, id] of this.ctx.classes()) if (id === c) return name;
    return undefined;
  }

  // `assert(cond, message?)`, checked here so its panic can name the call's place.
  /** @throws {CompileError} */
  assertion(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0 || e.args.length < 1 || e.args.length > 2)
      throw catalogued("E0504", "expr.assertArgs", [], e.start, e.end);
    this.ctx.condition(e.args[0]!);
    if (e.args.length > 1) {
      const t = this.ctx.read(e.args[1]!);
      // A message read where narrowing left nothing (a value narrowed to never) is code that can't run.
      if (t !== "never" && !stringLike(this.ctx.tables().typing, t))
        throw catalogued(
          "E0504",
          "expr.assertMessage",
          [this.typing().show(t)],
          e.args[1]!.start,
          e.args[1]!.end,
        );
      if (t !== "string" && t !== "never")
        this.ctx.coerce(e.args[1]!, t, "string", "");
    }
    const tb = this.ctx.tables();
    tb.asserts.setId(
      e.id,
      textAt(tb.files, { start: e.args[0]!.start, end: e.args[0]!.end }),
    );
    return { type: "void", what: "'assert'" };
  }

  // Extracts error text for `rejects` regex/substring matching once the caught error's
  // inferred type is known: a string-like error is used directly, others read `.message`.
  /** @throws {CompileError} */
  private assertErrText(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    const arg: Ref<Expr> = e.args[0]!;
    let isStr = false;
    if (arg.kind === "ident") {
      const local = this.ctx.lookup(arg.name, undefined);
      if (local !== undefined) {
        const t = this.ctx.view().arenas.localOf(local).type;
        isStr = t === "string" || stringLike(this.ctx.tables().typing, t);
      }
    }
    if (isStr) {
      const made = this.ctx.tables().rewrites.replace(e, cloneExpr(arg));
      return { type: this.ctx.read(made), what: "'rejects'" };
    }
    const member: Expr = {
      id: 0,
      kind: "member",
      object: cloneExpr(arg),
      name: "message",
      optional: false,
      start: arg.start,
      end: arg.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, member);
    return { type: this.ctx.read(made), what: "'rejects'" };
  }

  /** @throws {CompileError} */
  private eventEmitterErrorMessage(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    const arg: Ref<Expr> = e.args[0]!;
    let raw: Type | undefined = undefined;
    if (arg.kind === "ident") {
      const local = this.ctx.lookup(arg.name, undefined);
      if (local !== undefined) raw = this.ctx.view().arenas.localOf(local).type;
    }
    const bare =
      raw !== undefined && isRefType(this.typing(), raw)
        ? this.typing().rec(raw as RefType).to
        : raw;
    const lowered =
      bare !== undefined ? this.ctx.tables().typing.lower(bare) : undefined;
    if (
      lowered !== undefined &&
      (lowered === "string" || stringLike(this.typing(), lowered))
    ) {
      const cloneCall: Expr = {
        id: 0,
        kind: "call",
        callee: {
          id: 0,
          kind: "member",
          object: cloneExpr(arg),
          name: "clone",
          optional: false,
          start: arg.start,
          end: arg.end,
        },
        typeArgs: [],
        args: [],
        optional: false,
        start: e.start,
        end: e.end,
      };
      const made = this.ctx.tables().rewrites.replace(e, cloneCall);
      return { type: this.ctx.read(made), what: "'__errorMessage'" };
    }
    if (
      lowered !== undefined &&
      (kindOf(this.typing(), lowered) === "class" ||
        kindOf(this.typing(), lowered) === "object")
    ) {
      const msgField = this.typing().field(
        lowered as ClassType | ObjectType,
        "message",
      )?.type;
      if (
        msgField !== undefined &&
        (msgField === "string" || stringLike(this.typing(), msgField))
      ) {
        const cloneMsg: Expr = {
          id: 0,
          kind: "call",
          callee: {
            id: 0,
            kind: "member",
            object: {
              id: 0,
              kind: "member",
              object: cloneExpr(arg),
              name: "message",
              optional: false,
              start: arg.start,
              end: arg.end,
            },
            name: "clone",
            optional: false,
            start: arg.start,
            end: arg.end,
          },
          typeArgs: [],
          args: [],
          optional: false,
          start: e.start,
          end: e.end,
        };
        const made = this.ctx.tables().rewrites.replace(e, cloneMsg);
        return { type: this.ctx.read(made), what: "'__errorMessage'" };
      }
    }
    if (
      lowered !== undefined &&
      typeof lowered === "string" &&
      [
        "i64",
        "i32",
        "i16",
        "i8",
        "u64",
        "u32",
        "u16",
        "u8",
        "usize",
        "isize",
        "f64",
        "f32",
        "boolean",
        "bigint",
      ].includes(lowered)
    ) {
      const strCall: Expr = {
        id: 0,
        kind: "call",
        callee: {
          id: 0,
          kind: "ident",
          name: "String",
          start: e.start,
          end: e.end,
        },
        typeArgs: [],
        args: [cloneExpr(arg)],
        optional: false,
        start: e.start,
        end: e.end,
      };
      const made = this.ctx.tables().rewrites.replace(e, strCall);
      return { type: this.ctx.read(made), what: "'__errorMessage'" };
    }
    const fallback: Expr = {
      id: 0,
      kind: "string",
      value: "Unhandled 'error' event",
      start: e.start,
      end: e.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, fallback);
    return { type: this.ctx.read(made), what: "'__errorMessage'" };
  }

  // `assert.fail(message?)`: unconditionally panics at the call site, typed `never`.
  /** @throws {CompileError} */
  private assertFail(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (
      e.typeArgs.length > 0 ||
      e.args.length > 1 ||
      e.args.some((a) => a.kind === "spread")
    )
      throw new CompileError(
        "E0504",
        "'fail' takes an optional message, as in 'fail(\"unreachable\")'",
        e.start,
        e.end,
      );
    if (e.args.length > 0) {
      const t = this.ctx.read(e.args[0]!);
      if (t !== "never" && !stringLike(this.ctx.tables().typing, t))
        throw catalogued(
          "E0504",
          "expr.assertMessage",
          [this.typing().show(t)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      if (t !== "string" && t !== "never")
        this.ctx.coerce(e.args[0]!, t, "string", "");
    }
    this.ctx.tables().panics.setId(e.id, e.args.length > 0 ? "" : "Failed");
    return { type: "never", what: "'fail'" };
  }

  // `assert.match(str, pattern, message?)` and `assert.doesNotMatch(str, pattern, message?)`.
  /** @throws {CompileError} */
  private assertMatch(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    if (
      e.typeArgs.length > 0 ||
      e.args.length < 2 ||
      e.args.length > 3 ||
      e.args.some((a) => a.kind === "spread")
    )
      throw new CompileError(
        "E0504",
        `'${name}' takes a string, a regular expression and an optional message, as in '${name}(text, /pattern/)'`,
        e.start,
        e.end,
      );
    const first: Ref<Expr> = e.args[0]!;
    const second: Ref<Expr> = e.args[1]!;
    const given: Ref<Expr> | undefined =
      e.args.length > 2 ? e.args[2]! : undefined;
    const tested: Expr = {
      id: this.nextNode(),
      kind: "call",
      callee: {
        id: this.nextNode(),
        kind: "member",
        object: cloneExpr(second),
        name: "test",
        optional: false,
        start: second.start,
        end: second.end,
      },
      typeArgs: [],
      args: [cloneExpr(first)],
      optional: false,
      start: first.start,
      end: second.end,
    };
    const cond: Expr =
      name === "doesNotMatch"
        ? {
            id: this.nextNode(),
            kind: "unary",
            op: "!",
            operand: tested,
            start: first.start,
            end: second.end,
          }
        : tested;
    const regexShown =
      second.kind === "regex" ? ` /${second.pattern}/${second.flags}` : "";
    const defaultMsg: Expr = {
      id: this.nextNode(),
      kind: "string",
      value:
        name === "doesNotMatch"
          ? `The input was expected to not match the regular expression${regexShown}.`
          : `The input did not match the regular expression${regexShown}.`,
      start: e.start,
      end: e.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: cloneExpr(e.callee),
      typeArgs: [],
      args: [cond, given === undefined ? defaultMsg : cloneExpr(given)],
      optional: e.optional,
      start: e.start,
      end: e.end,
    });
    if (made.kind !== "call")
      throw new CompileError(
        "E0504",
        `'${name}' matches a string against a regular expression`,
        e.start,
        e.end,
      );
    return this.assertion(made);
  }

  // `assert.doesNotThrow(fn, message?)`: runs `fn` inside a try/catch that also handles
  // functions that cannot throw, panicking at the call site if `fn` throws.
  /** @throws {CompileError} */
  private assertDoesNotThrow(
    this: Mut<this>,
    e: Ref<Call>,
    stdName: string,
  ): { type: Type; what: string } {
    if (
      e.typeArgs.length > 0 ||
      e.args.length < 1 ||
      e.args.length > 2 ||
      e.args.some((a) => a.kind === "spread")
    )
      throw new CompileError(
        "E0504",
        "'doesNotThrow' takes a function and an optional message, as in 'doesNotThrow(() => parse(\"ok\"))'",
        e.start,
        e.end,
      );
    const first: Ref<Expr> = e.args[0]!;
    const given: Ref<Expr> | undefined =
      e.args.length > 1 ? e.args[1]! : undefined;
    const at: Span = { start: e.start, end: e.end };
    const callFn: Expr = {
      id: this.nextNode(),
      kind: "call",
      callee: cloneExpr(first),
      typeArgs: [],
      args: [],
      optional: false,
      start: first.start,
      end: first.end,
    };
    const msgExpr = this.assertPrefixedMessage(
      "Got unwanted exception",
      given,
      at,
    );
    const notThrew: Expr = {
      id: this.nextNode(),
      kind: "unary",
      op: "!",
      operand: {
        id: this.nextNode(),
        kind: "ident",
        name: "__assert_threw",
        ...at,
      },
      ...at,
    };
    const okCall = this.assertOkCall(
      stdName.replace("doesNotThrow", "ok"),
      notThrew,
      msgExpr,
      at,
    );
    const body: Stmt[] = [
      this.letBoolStmt("__assert_threw", false, at),
      {
        id: this.nextNode(),
        kind: "try",
        block: [
          {
            id: this.nextNode(),
            kind: "expr",
            expr: callFn,
            start: first.start,
            end: first.end,
          },
        ],
        param: {
          id: this.nextNode(),
          kind: "ident",
          name: "assert no throw",
          ...at,
        },
        paramType: undefined,
        handler: [this.assignBoolStmt("__assert_threw", true, at)],
        finalizer: undefined,
        ...at,
      },
      {
        id: this.nextNode(),
        kind: "expr",
        expr: okCall,
        ...at,
      },
    ];
    const iife: Expr = {
      id: 0,
      kind: "call",
      callee: {
        id: this.nextNode(),
        kind: "arrow",
        move: false,
        async: false,
        typeParams: [],
        params: [],
        returnType: {
          id: this.nextNode(),
          kind: "ref",
          name: "void",
          args: [],
          ...at,
        },
        body,
        ...at,
      },
      typeArgs: [],
      args: [],
      optional: false,
      ...at,
    };
    const made = this.ctx.tables().rewrites.replace(e, iife);
    return this.receivers().callMade(made);
  }

  // `assert.rejects(asyncFnOrPromise, expected?, message?)` and
  // `assert.doesNotReject(asyncFnOrPromise, message?)`: lowered to an async IIFE returning
  // `Promise<void>` so both async functions and promises of any value type (including `void`)
  // work, and panics report the call site.
  /** @throws {CompileError} */
  private assertAsync(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    stdName: string,
  ): { type: Type; what: string } {
    const maxArgs: usize = name === "rejects" ? 3 : 2;
    if (
      e.typeArgs.length > 0 ||
      e.args.length < 1 ||
      e.args.length > maxArgs ||
      e.args.some((a) => a.kind === "spread")
    ) {
      const usage =
        name === "rejects"
          ? "an async function or promise, an optional expected pattern or predicate, and an optional message, as in 'await rejects(fetchData(), /timeout/)'"
          : "an async function or promise and an optional message, as in 'await doesNotReject(fetchData())'";
      throw new CompileError(
        "E0504",
        `'${name}' takes ${usage}`,
        e.start,
        e.end,
      );
    }
    const first: Ref<Expr> = e.args[0]!;
    const at: Span = { start: e.start, end: e.end };
    const callable = this.isAsyncCallableTarget(first);
    const targetExpr: Expr = callable
      ? {
          id: this.nextNode(),
          kind: "call",
          callee: cloneExpr(first),
          typeArgs: [],
          args: [],
          optional: false,
          start: first.start,
          end: first.end,
        }
      : cloneExpr(first);
    const awaited: Expr = {
      id: this.nextNode(),
      kind: "unary",
      op: "await",
      operand: targetExpr,
      start: first.start,
      end: first.end,
    };
    const okName = stdName.replace(name, "ok");

    if (name === "doesNotReject") {
      const given: Ref<Expr> | undefined =
        e.args.length > 1 ? e.args[1]! : undefined;
      const msgExpr = this.assertPrefixedMessage(
        "Got unwanted rejection",
        given,
        at,
      );
      const notRejected: Expr = {
        id: this.nextNode(),
        kind: "unary",
        op: "!",
        operand: {
          id: this.nextNode(),
          kind: "ident",
          name: "__assert_rejected",
          ...at,
        },
        ...at,
      };
      const okCall = this.assertOkCall(okName, notRejected, msgExpr, at);
      const body: Stmt[] = [
        this.letBoolStmt("__assert_rejected", false, at),
        {
          id: this.nextNode(),
          kind: "try",
          block: [
            {
              id: this.nextNode(),
              kind: "expr",
              expr: awaited,
              start: first.start,
              end: first.end,
            },
          ],
          param: {
            id: this.nextNode(),
            kind: "ident",
            name: "assert no throw",
            ...at,
          },
          paramType: undefined,
          handler: [this.assignBoolStmt("__assert_rejected", true, at)],
          finalizer: undefined,
          ...at,
        },
        {
          id: this.nextNode(),
          kind: "expr",
          expr: okCall,
          ...at,
        },
      ];
      const iife = this.asyncVoidIife(body, at);
      const made = this.ctx.tables().rewrites.replace(e, iife);
      return { type: this.ctx.read(made), what: "'doesNotReject'" };
    }

    // `rejects`: determine whether arg 2 is an expected matcher or a message.
    let expected: Ref<Expr> | undefined = undefined;
    let given: Ref<Expr> | undefined = undefined;
    if (e.args.length === 3) {
      expected = e.args[1]!;
      given = e.args[2]!;
    } else if (e.args.length === 2) {
      const second: Ref<Expr> = e.args[1]!;
      const kind = this.expectedKindOf(second);
      if (kind === "regex" || kind === "fn") expected = second;
      else given = second;
    }

    let body: Stmt[] = [this.letBoolStmt("__assert_rejected", false, at)];
    if (expected === undefined) {
      body.push({
        id: this.nextNode(),
        kind: "try",
        block: [
          {
            id: this.nextNode(),
            kind: "expr",
            expr: awaited,
            start: first.start,
            end: first.end,
          },
        ],
        param: undefined,
        paramType: undefined,
        handler: [this.assignBoolStmt("__assert_rejected", true, at)],
        finalizer: undefined,
        ...at,
      });
      const rejIdent: Expr = {
        id: this.nextNode(),
        kind: "ident",
        name: "__assert_rejected",
        ...at,
      };
      const rejMsg = this.assertPrefixedMessage(
        "Missing expected rejection",
        given,
        at,
      );
      const okCall = this.assertOkCall(okName, rejIdent, rejMsg, at);
      body.push({
        id: this.nextNode(),
        kind: "expr",
        expr: okCall,
        ...at,
      });
    } else {
      const exp: Ref<Expr> = expected!;
      const expKind = this.expectedKindOf(exp);
      const errIdent: Expr = {
        id: this.nextNode(),
        kind: "ident",
        name: "__assert_err",
        ...at,
      };
      let matchExpr: Expr;
      if (expKind === "fn") {
        matchExpr = {
          id: this.nextNode(),
          kind: "call",
          callee: {
            id: this.nextNode(),
            kind: "ident",
            name: stdName.replace("rejects", "__checkErr"),
            start: exp.start,
            end: exp.end,
          },
          typeArgs: [],
          args: [errIdent, cloneExpr(exp)],
          optional: false,
          start: exp.start,
          end: exp.end,
        };
      } else {
        const errText: Expr = {
          id: this.nextNode(),
          kind: "call",
          callee: {
            id: this.nextNode(),
            kind: "ident",
            name: stdName.replace("rejects", "__errText"),
            ...at,
          },
          typeArgs: [],
          args: [errIdent],
          optional: false,
          ...at,
        };
        if (expKind === "regex") {
          matchExpr = {
            id: this.nextNode(),
            kind: "call",
            callee: {
              id: this.nextNode(),
              kind: "member",
              object: cloneExpr(exp),
              name: "test",
              optional: false,
              start: exp.start,
              end: exp.end,
            },
            typeArgs: [],
            args: [errText],
            optional: false,
            start: exp.start,
            end: exp.end,
          };
        } else {
          matchExpr = {
            id: this.nextNode(),
            kind: "call",
            callee: {
              id: this.nextNode(),
              kind: "member",
              object: errText,
              name: "includes",
              optional: false,
              start: exp.start,
              end: exp.end,
            },
            typeArgs: [],
            args: [cloneExpr(exp)],
            optional: false,
            start: exp.start,
            end: exp.end,
          };
        }
      }

      body.push(this.letBoolStmt("__assert_matched", false, at));
      body.push({
        id: this.nextNode(),
        kind: "try",
        block: [
          {
            id: this.nextNode(),
            kind: "expr",
            expr: awaited,
            start: first.start,
            end: first.end,
          },
        ],
        param: {
          id: this.nextNode(),
          kind: "ident",
          name: "__assert_err",
          ...at,
        },
        paramType: undefined,
        handler: [
          this.assignBoolStmt("__assert_rejected", true, at),
          {
            id: this.nextNode(),
            kind: "expr",
            expr: {
              id: this.nextNode(),
              kind: "assign",
              op: "=",
              target: {
                id: this.nextNode(),
                kind: "ident",
                name: "__assert_matched",
                ...at,
              },
              value: matchExpr,
              ...at,
            },
            ...at,
          },
        ],
        finalizer: undefined,
        ...at,
      });

      if (given === undefined) {
        const rejIdent: Expr = {
          id: this.nextNode(),
          kind: "ident",
          name: "__assert_rejected",
          ...at,
        };
        const missingMsg: Expr = {
          id: this.nextNode(),
          kind: "string",
          value: "Missing expected rejection.",
          ...at,
        };
        const rejOk = this.assertOkCall(okName, rejIdent, missingMsg, at);
        body.push({
          id: this.nextNode(),
          kind: "expr",
          expr: rejOk,
          ...at,
        });
        const matchIdent: Expr = {
          id: this.nextNode(),
          kind: "ident",
          name: "__assert_matched",
          ...at,
        };
        const mismatchMsg: Expr = {
          id: this.nextNode(),
          kind: "string",
          value: "The rejection did not match the expected error.",
          ...at,
        };
        const matchOk = this.assertOkCall(okName, matchIdent, mismatchMsg, at);
        body.push({
          id: this.nextNode(),
          kind: "expr",
          expr: matchOk,
          ...at,
        });
      } else {
        const msg: Ref<Expr> = given!;
        // Evaluate `msg` once on failure and move it into at most one branch.
        const msgIdent: Expr = {
          id: this.nextNode(),
          kind: "ident",
          name: "__assert_msg",
          start: msg.start,
          end: msg.end,
        };
        const msgDecl: Stmt = {
          id: this.nextNode(),
          kind: "let",
          keyword: "const",
          declarations: [
            {
              id: this.nextNode(),
              target: {
                id: this.nextNode(),
                kind: "ident",
                name: "__assert_msg",
                start: msg.start,
                end: msg.end,
              },
              type: {
                id: this.nextNode(),
                kind: "ref",
                name: "string",
                args: [],
                start: msg.start,
                end: msg.end,
              },
              init: cloneExpr(msg),
              start: msg.start,
              end: msg.end,
            },
          ],
          start: msg.start,
          end: msg.end,
        };
        const missingFalse: Expr = {
          id: this.nextNode(),
          kind: "bool",
          value: false,
          ...at,
        };
        const missingText: Expr = {
          id: this.nextNode(),
          kind: "binary",
          op: "+",
          left: {
            id: this.nextNode(),
            kind: "string",
            value: "Missing expected rejection: ",
            ...at,
          },
          right: msgIdent,
          start: msg.start,
          end: msg.end,
        };
        const missingOk = this.assertOkCall(
          okName,
          missingFalse,
          missingText,
          at,
        );
        const mismatchFalse: Expr = {
          id: this.nextNode(),
          kind: "bool",
          value: false,
          ...at,
        };
        const mismatchText: Expr = {
          id: this.nextNode(),
          kind: "ident",
          name: "__assert_msg",
          start: msg.start,
          end: msg.end,
        };
        const mismatchOk = this.assertOkCall(
          okName,
          mismatchFalse,
          mismatchText,
          at,
        );
        const failBranch: Stmt = {
          id: this.nextNode(),
          kind: "if",
          cond: {
            id: this.nextNode(),
            kind: "unary",
            op: "!",
            operand: {
              id: this.nextNode(),
              kind: "ident",
              name: "__assert_rejected",
              ...at,
            },
            ...at,
          },
          then: [
            {
              id: this.nextNode(),
              kind: "expr",
              expr: missingOk,
              ...at,
            },
          ],
          else: [
            {
              id: this.nextNode(),
              kind: "expr",
              expr: mismatchOk,
              ...at,
            },
          ],
          ...at,
        };
        body.push({
          id: this.nextNode(),
          kind: "if",
          cond: {
            id: this.nextNode(),
            kind: "binary",
            op: "||",
            left: {
              id: this.nextNode(),
              kind: "unary",
              op: "!",
              operand: {
                id: this.nextNode(),
                kind: "ident",
                name: "__assert_rejected",
                ...at,
              },
              ...at,
            },
            right: {
              id: this.nextNode(),
              kind: "unary",
              op: "!",
              operand: {
                id: this.nextNode(),
                kind: "ident",
                name: "__assert_matched",
                ...at,
              },
              ...at,
            },
            ...at,
          },
          then: [msgDecl, failBranch],
          else: undefined,
          ...at,
        });
      }
    }

    const iife = this.asyncVoidIife(body, at);
    const made = this.ctx.tables().rewrites.replace(e, iife);
    try {
      return { type: this.ctx.read(made), what: "'rejects'" };
    } catch (err) {
      if (
        err instanceof CompileError &&
        err.code === "E0603" &&
        err.start === at.start
      )
        throw new CompileError(
          "E0504",
          "'rejects' takes an async function or promise that can reject, and this one can't, so the assertion would always fail",
          first.start,
          first.end,
        );
      throw err;
    }
  }

  private asyncVoidIife(this: Mut<this>, body: Stmt[], at: Ref<Span>): Expr {
    return {
      id: 0,
      kind: "call",
      callee: {
        id: this.nextNode(),
        kind: "arrow",
        move: false,
        async: true,
        typeParams: [],
        params: [],
        returnType: {
          id: this.nextNode(),
          kind: "ref",
          name: "Promise",
          args: [
            { id: this.nextNode(), kind: "ref", name: "void", args: [], ...at },
          ],
          ...at,
        },
        body,
        ...at,
      },
      typeArgs: [],
      args: [],
      optional: false,
      ...at,
    };
  }

  private letBoolStmt(
    this: Mut<this>,
    name: string,
    initial: boolean,
    at: Ref<Span>,
  ): Stmt {
    return {
      id: this.nextNode(),
      kind: "let",
      keyword: "let",
      declarations: [
        {
          id: this.nextNode(),
          target: { id: this.nextNode(), kind: "ident", name, ...at },
          type: undefined,
          init: { id: this.nextNode(), kind: "bool", value: initial, ...at },
          ...at,
        },
      ],
      ...at,
    };
  }

  private assignBoolStmt(
    this: Mut<this>,
    name: string,
    value: boolean,
    at: Ref<Span>,
  ): Stmt {
    return {
      id: this.nextNode(),
      kind: "expr",
      expr: {
        id: this.nextNode(),
        kind: "assign",
        op: "=",
        target: { id: this.nextNode(), kind: "ident", name, ...at },
        value: { id: this.nextNode(), kind: "bool", value, ...at },
        ...at,
      },
      ...at,
    };
  }

  private assertOkCall(
    this: Mut<this>,
    okName: string,
    cond: Expr,
    message: Expr,
    at: Ref<Span>,
  ): Expr {
    return {
      id: this.nextNode(),
      kind: "call",
      callee: { id: this.nextNode(), kind: "ident", name: okName, ...at },
      typeArgs: [],
      args: [cond, message],
      optional: false,
      ...at,
    };
  }

  private assertPrefixedMessage(
    this: Mut<this>,
    prefix: string,
    given: Ref<Expr> | undefined,
    at: Ref<Span>,
  ): Expr {
    const base: Expr = {
      id: this.nextNode(),
      kind: "string",
      value: given === undefined ? `${prefix}.` : `${prefix}: `,
      ...at,
    };
    return given === undefined
      ? base
      : {
          id: this.nextNode(),
          kind: "binary",
          op: "+",
          left: base,
          right: cloneExpr(given),
          start: given.start,
          end: given.end,
        };
  }

  private isAsyncCallableTarget(this: Mut<this>, first: Ref<Expr>): boolean {
    if (first.kind === "arrow" || first.kind === "function") return true;
    if (first.kind === "ident") {
      const local = this.ctx.lookup(first.name, undefined);
      if (local !== undefined) {
        const t = this.ctx.view().arenas.localOf(local).type;
        const k = kindOf(this.ctx.tables().typing, t);
        return k === "function" || k === "closure";
      }
      return this.ctx.byName().has(first.name);
    }
    return false;
  }

  private expectedKindOf(
    this: Mut<this>,
    expr: Ref<Expr>,
  ): "regex" | "fn" | "string" {
    if (expr.kind === "regex") return "regex";
    if (expr.kind === "arrow" || expr.kind === "function") return "fn";
    if (
      expr.kind === "new" &&
      expr.callee.kind === "ident" &&
      expr.callee.name === "RegExp"
    )
      return "regex";
    if (expr.kind === "ident") {
      const local = this.ctx.lookup(expr.name, undefined);
      if (local !== undefined) {
        const t = this.ctx.view().arenas.localOf(local).type;
        const k = kindOf(this.ctx.tables().typing, t);
        if (k === "regex") return "regex";
        if (k === "function" || k === "closure") return "fn";
        return "string";
      }
      if (this.ctx.byName().has(expr.name)) return "fn";
    }
    return "string";
  }

  // node:assert's comparisons and `throws`, made assertions so they panic at the call. Each
  // comparison is `===` (`!==` for notEqual), Fish's value equality; the strict ones compare floats
  // as SameValue, as Node's do. `throws` asserts std's `__threw(fn)`, failing as Node words it.
  /** @throws {CompileError} */
  private assertionOf(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    stdName: string,
  ): { type: Type; what: string } {
    if (name === "match" || name === "doesNotMatch")
      return this.assertMatch(e, name);
    if (name === "doesNotThrow") return this.assertDoesNotThrow(e, stdName);
    if (name === "rejects" || name === "doesNotReject")
      return this.assertAsync(e, name, stdName);
    const takes: usize = name === "throws" ? 1 : 2;
    if (
      e.typeArgs.length > 0 ||
      e.args.length < takes ||
      e.args.length > takes + 1 ||
      e.args.some((a) => a.kind === "spread")
    ) {
      const usage =
        name === "throws"
          ? "a function that throws and an optional message, as in 'throws(() => parse(\"\"))'"
          : "the actual value, the expected one and an optional message, as in 'strictEqual(sum, 3)'";
      throw new CompileError(
        "E0504",
        `'${name}' takes ${usage}`,
        e.start,
        e.end,
      );
    }
    const first: Ref<Expr> = e.args[0]!;
    const given: Ref<Expr> | undefined =
      e.args.length > takes ? e.args[takes]! : undefined;
    if (name !== "throws") {
      const second: Ref<Expr> = e.args[1]!;
      const op: BinaryOp = name === "notEqual" ? "!==" : "===";
      const compared: Expr = {
        id: this.nextNode(),
        kind: "binary",
        op,
        left: cloneExpr(first),
        right: cloneExpr(second),
        start: first.start,
        end: second.end,
      };
      if (name !== "equal" && name !== "notEqual")
        this.ctx.tables().sameValues.addId(compared.id);
      const shown = `${textAt(this.ctx.tables().files, { start: first.start, end: first.end })} ${op} ${textAt(this.ctx.tables().files, { start: second.start, end: second.end })}`;
      const made = this.ctx.tables().rewrites.replace(e, {
        id: 0,
        kind: "call",
        callee: cloneExpr(e.callee),
        typeArgs: [],
        args: given === undefined ? [compared] : [compared, cloneExpr(given)],
        optional: e.optional,
        start: e.start,
        end: e.end,
      });
      if (made.kind !== "call")
        throw new CompileError(
          "E0504",
          `'${name}' compares two values`,
          e.start,
          e.end,
        );
      const checked = this.assertion(made);
      this.ctx.tables().asserts.setId(made.id, shown);
      return checked;
    }
    const threw: Expr = {
      id: this.nextNode(),
      kind: "call",
      callee: {
        id: this.nextNode(),
        kind: "ident",
        name: stdName.replace("throws", "__threw"),
        start: first.start,
        end: first.end,
      },
      typeArgs: [],
      args: [cloneExpr(first)],
      optional: false,
      start: first.start,
      end: first.end,
    };
    const missing: Expr = {
      id: this.nextNode(),
      kind: "string",
      value:
        given === undefined
          ? "Missing expected exception."
          : "Missing expected exception: ",
      start: e.start,
      end: e.end,
    };
    const message: Expr =
      given === undefined
        ? missing
        : {
            id: this.nextNode(),
            kind: "binary",
            op: "+",
            left: missing,
            right: cloneExpr(given),
            start: given.start,
            end: given.end,
          };
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: cloneExpr(e.callee),
      typeArgs: [],
      args: [threw, message],
      optional: e.optional,
      start: e.start,
      end: e.end,
    });
    if (made.kind !== "call")
      throw new CompileError(
        "E0504",
        "'throws' takes a function",
        e.start,
        e.end,
      );
    try {
      const result = this.assertion(made);
      const threwId = this.ctx.held().calls.get(made.args[0]!);
      const threwErr =
        threwId !== undefined
          ? this.ctx.view().arenas.instanceOf(threwId).bindings.get("E")
          : undefined;
      if (threwErr !== undefined && this.typing().isNever(threwErr))
        throw new CompileError(
          "E0504",
          "'throws' takes a function that can throw, and this one can't, so the assertion would always fail",
          first.start,
          first.end,
        );
      return result;
    } catch (err) {
      // `__threw` infers what the function throws, which one that can't throw doesn't say.
      if (
        err instanceof CompileError &&
        err.code === "E0104" &&
        err.start === first.start
      )
        throw new CompileError(
          "E0504",
          "'throws' takes a function that can throw, and this one can't, so the assertion would always fail",
          first.start,
          first.end,
        );
      throw err;
    }
  }

  private nextNode(this: Mut<this>): usize {
    return nextId(this.ctx.tables().ids);
  }

  /** @throws {CompileError} */
  coerceArg(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    shown: Type,
  ): void {
    this.ctx.coerceShown(a, type, to, shown, "expr.argumentNotAssignable", []);
  }

  // A parameter with a default takes a value of its declared type, which this gives: leaving the
  // argument out gives the default, so a null or an Option where none is declared is refused.
  /** @throws {CompileError} */
  defaultedArg(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    p: Ref<Param>,
  ): Type | undefined {
    // A synthesized inherited constructor forwards its own defaulted parameter
    // (already lowered to an Option under a hidden name) directly to super().
    if (
      a.kind === "ident" &&
      a.name.endsWith(" given") &&
      this.ctx.st.superCall !== undefined
    )
      return undefined;
    const declared = this.ctx.view().declaredTypes.get(p);
    if (declared === undefined || holdsNull(this.ctx.tables().typing, declared))
      return declared;
    if (holdsNull(this.ctx.tables().typing, type))
      throw catalogued("E0108", "expr.defaultedNull", [], a.start, a.end);
    return declared;
  }

  // `util.inspect(x, options)` and `console.dir(x, options)`: the value, shown as Node shows it,
  // and options written as a literal of `depth`, `compact` and `breakLength`, each read on its own.
  /** @throws {CompileError} */
  inspected(this: Mut<this>, args: Ref<Expr[]>, at: Span, name: string): void {
    const callee = name === "inspect" ? name : `console.${name}`;
    const what = `'${callee}'`;
    if (
      args.length === 0 ||
      args.length > 2 ||
      args.some((a) => a.kind === "spread")
    )
      throw new CompileError(
        "E0504",
        `${what} takes a value, then its options, as in '${callee}(x, { depth: 4 })'`,
        at.start,
        at.end,
      );
    this.shown(args.slice(0, 1));
    if (args.length === 2) {
      const options: Ref<Expr> = args[1]!;
      if (options.kind !== "object")
        throw catalogued(
          "E0801",
          "expr.inspectOptionsPlace",
          [what],
          options.start,
          options.end,
        );
      for (const p of options.props) {
        const key = p.kind === "property" ? keyText(p.key) : "";
        if (
          p.kind !== "property" ||
          (key !== "depth" && key !== "compact" && key !== "breakLength")
        )
          throw p.kind === "property" && key !== ""
            ? catalogued(
                "E0801",
                "expr.inspectOption",
                [key, what],
                p.start,
                p.end,
              )
            : catalogued(
                "E0801",
                "expr.inspectOptionShape",
                [what],
                p.start,
                p.end,
              );
        const read = this.ctx.read(p.value);
        const lowered = this.ctx.tables().typing.lower(read);
        const t = literalBase(this.typing(), lowered);
        const fits =
          isNumeric(t) ||
          (key === "depth" && t === "null") ||
          (key === "compact" && t === "boolean");
        if (!fits)
          throw new CompileError(
            "E0101",
            `the inspect option '${key}' takes ${key === "depth" ? "a number, or null for no limit" : key === "compact" ? "a boolean or a number" : "a number"}, not '${this.typing().show(this.typing().widenLet(t))}'`,
            p.value.start,
            p.value.end,
          );
      }
    }
  }

  // `%j` writes its argument as `JSON.stringify` does: a literal format's must have a JSON form,
  // and after a format read at run time each argument with one has its JSON built.
  /** @throws {CompileError} */
  jsonFormatted(this: Mut<this>, args: Ref<Expr[]>, from: usize = 0) {
    if (args.length < from + 2) return;
    const first: Ref<Expr> = args[from]!;
    if (first.kind === "string") {
      const specs = formatPlan(first.value, args.length - from).specs;
      for (let i: usize = 0; i < specs.length; i++) {
        const a: Ref<Expr> = args[from + 1 + i]!;
        if (specs[i] !== "j" || a.kind === "string") continue;
        const t = this.printedType(a);
        this.interop().jsonable(
          t,
          { start: a.start, end: a.end },
          "written as",
        );
      }
      return;
    }
    for (let i = from + 1; i < args.length; i++) {
      const a: Ref<Expr> = args[i]!;
      if (a.kind === "string") continue;
      const t = this.printedType(a);
      if (!this.interop().writable(t)) continue;
      let instance = this.ctx.instance();
      if (instance.jsonArgs === undefined)
        instance.jsonArgs = new NodeSet<Expr>();
      instance.jsonArgs?.addId(a.id);
    }
  }

  // The type `shown` read for a printed argument. Reading it again would check it a second time,
  // without the expected types its first check had.
  private printedType(this: Mut<this>, a: Ref<Expr>): Type {
    const t = this.ctx.held().types.get(a)!;
    return isRefType(this.typing(), t) ? this.typing().rec(t as RefType).to : t;
  }

  // Values printed, or formatted as util.format does: what isn't a scalar is shown as Node's
  // util.inspect shows it.
  /** @throws {CompileError} */
  shown(this: Mut<this>, args: Ref<Expr[]>, from: usize = 0) {
    for (let i = from; i < args.length; i++) {
      const a: Ref<Expr> = args[i]!;
      const read = a.kind === "string" ? "void" : this.ctx.read(a);
      // A spread's array prints each of its elements.
      const spread = this.ctx.view().spreadArgs.has(a);
      const type = spread ? this.typing().rec(read as ArrayType).element : read;
      if (
        this.typing().holdsPart(
          type,
          (u) => rustClassOf(this.typing(), u) !== undefined,
          true,
        )
      )
        throw catalogued(
          "E1004",
          "expr.printRust",
          [this.typing().show(type)],
          a.start,
          a.end,
        );
      if (printable(this.typing(), type)) continue;
      if (!spread) this.ctx.tables().printed.addId(a.id);
      const part = this.typing().uninspectable(type);
      if (part === undefined) {
        // Node formats a function given to '%s' or a number's specifier from its source text,
        // which a native binary doesn't keep, and '%o' shows its hidden properties.
        const first: Ref<Expr> = args[from]!;
        const lowered = this.ctx.tables().typing.lower(type);
        const kind = this.typing().kindOf(lowered);
        const specs: string[] =
          i > from &&
          first.kind === "string" &&
          (kind === "closure" || kind === "dyn")
            ? formatPlan(first.value, args.length - from).specs
            : [];
        // Arguments past the format's specifiers are appended, as Node inspects them.
        const spec =
          i > from && i - from - 1 < specs.length
            ? specs[(i - from - 1) as usize]
            : undefined;
        if (spec !== undefined && spec !== "O")
          throw catalogued(
            "E0510",
            "expr.formatFunction",
            [spec],
            a.start,
            a.end,
          );
        continue;
      }
      const fn =
        typeof part !== "string" &&
        (this.typing().kindOf(part) === "function" ||
          this.typing().kindOf(part) === "closure" ||
          this.typing().kindOf(part) === "dyn");
      throw fn
        ? catalogued("E0510", "expr.printFunction", [], a.start, a.end)
        : catalogued(
            "E0510",
            "expr.printType",
            [this.typing().show(part)],
            a.start,
            a.end,
          );
    }
  }
}

// Whether `classId`'s constructor or any ancestor constructor in its `extends` chain reads `new.target`.
function constructorUsesNewTarget(
  arenas: Ref<Arenas>,
  classId: ClassId,
): boolean {
  for (const cid of chainFrom(arenas, classId)) {
    const ctor = arenas.bodyOf(arenas.classOf(cid).constructor);
    let found = false;
    walkWhile({ of: "stmts", node: arenas.treeOf(ctor.tree) }, (n) => {
      if (found) return false;
      if (
        n.of === "expr" &&
        n.node.kind === "meta" &&
        n.node.name === "new.target"
      ) {
        found = true;
        return false;
      }
      return true;
    });
    if (found) return true;
  }
  return false;
}
