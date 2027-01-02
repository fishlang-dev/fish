import { checkStack } from "./compilation.fsh";
import { soaElementClass } from "./soa.fsh";
import { stdModuleAt, writtenSpan } from "./program.fsh";
import { inherited, instantiated, shownName } from "./classes.fsh";
import { openParam } from "./typefns.fsh";
import { unsatisfied } from "./interfaces.fsh";
import { catalogued, CompileError, noted, withFixes } from "./diag.fsh";
import { message as messageOf } from "./messages.fsh";
import {
  binaryType,
  numericConversionFix,
  operandSpan,
  SUPPORTED_OPERATORS,
} from "./operators.fsh";
import type {
  BinaryOp,
  Expr,
  ObjectProp,
  Param,
  Span,
  TypeNode,
} from "./parser.fsh";
import { bindings, made } from "./match.fsh";
import { isUninitPod } from "./places.fsh";
import { fields } from "./resolve.fsh";
import {
  ASYNC_ITERATOR,
  EMBEDDED,
  ITERATOR,
  type ParamType,
  SLEEP,
  YIELD_NOW,
  integerInfo,
  isFloat,
  isInteger,
  isNumeric,
  type DynType,
  type HandleType,
  type BlockType,
  type SharedType,
  type InteriorType,
  type InterfaceType,
  takenFrom,
  type Typing,
} from "./typing.fsh";
import type {
  ArrayType,
  MapType,
  PointerType,
  Integer,
  UnionType,
  ClassType,
  Field,
  ObjectType,
  RefType,
  Type,
} from "./typing.fsh";
import {
  EXPRESSION_FORMS,
  IMPORT_META_MEMBERS,
  unsupported,
} from "./unsupported.fsh";
import { isSymbolFieldName, keyParts, leafOf, unknownKey } from "./keys.fsh";
import { isRegexEscape } from "./regex.fsh";
import { STD_BASE } from "./std.fsh";
import { inferredRef, takesLocal } from "./ownership.fsh";
import type {
  Arenas,
  BodyId,
  ClassId,
  InstanceId,
  LocalId,
} from "./arenas.fsh";
import { category, type Facts, JS_TYPEOF, literalValue } from "./narrow.fsh";
import {
  commonField,
  bothSides,
  objectsMeet,
  instanceofCheck,
  intoUnion,
  keyCheck,
  applyShape,
  literalShape,
  typeofComparison,
  noNumber,
  unionComparison,
  type Union,
} from "./unions.fsh";
import { nextId, NodeMap, NodeSet, renumberExpr } from "./nodes.fsh";
import {
  cloneExpr,
  cloneObjectProp,
  cloneParam,
  idOfExpr,
  idOfObjectProp,
  cloneTypeMember,
} from "./rebuild.fsh";
import { SIMD_MASKS, SIMD_TYPES, typedNamed } from "./typing.fsh";
import {
  validateAsmClobber,
  validateAsmConstraint,
  validateAsmTemplate,
} from "./inlineasm.fsh";
import {
  BYTE_DECODERS,
  COMBINERS,
  type Call,
  type Context,
  CONSOLE_LABELS,
  I64_MAX,
  MISMATCH,
  NUMBER_PREDICATES,
  RAW_ATOMIC_FETCH,
  RAW_ATOMIC_NAMES,
  TIMER_CALLS,
  TIMER_METHODS,
  validateAtomicFailureOrder,
  validateAtomicOrder,
  arity,
  binaryWith,
  bitShortIntrinsic,
  cloneTypeNodes,
  combinerNamed,
  computesKeys,
  constAssertion,
  enumText,
  expressionForm,
  holdsRefArray,
  integerMethod,
  isArray,
  isClassType,
  isDyn,
  isFixed,
  isInterface,
  isJsValueType,
  isObjectType,
  isPrint,
  isRefType,
  missingMember,
  isUnionType,
  joinedScope,
  kindOf,
  paramBound,
  recOf,
  renumbered,
  ruledOut,
  shownPath,
  socketNamed,
  stringLike,
  syncFileSignatures,
  templateWith,
  unionHolds,
  withArgs,
  withKey,
  integerNamed,
  voidStands,
  writtenEmpty,
} from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { Calls } from "./calls.fsh";
import { Coercion } from "./coercion.fsh";
import { Library, PANICS } from "./library.fsh";
import { writesObject, Operations } from "./operations.fsh";

// Expression checking inside one function body: every value gets a type, every name its
// binding, and every value meeting a narrower declared type its coercion. `Expressions` holds the
// entry points and hands each kind of expression to the part checking it.

export class Expressions<C extends Context> implements Union<C> {
  ctx: Mut<C>;

  constructor(ctx: Mut<C>) {
    this.ctx = ctx;
  }

  typing(): Ref<Typing> {
    return this.ctx.typing();
  }

  private isParam(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "ident") return false;
    const local = this.ctx.peek(e.name);
    return local !== undefined && this.ctx.view().arenas.localOf(local).param;
  }

  voidStands(this: Mut<this>): boolean {
    return voidStands(this.ctx);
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

  calls(this: Mut<this>): Calls<C> {
    return new Calls(this.ctx);
  }

  coercion(this: Mut<this>): Coercion<C> {
    return new Coercion(this.ctx);
  }

  library(this: Mut<this>): Library<C> {
    return new Library(this.ctx);
  }

  operations(this: Mut<this>): Operations<C> {
    return new Operations(this.ctx);
  }

  // Literals too large for an i64 that nothing gave a wider type.
  /** @throws {CompileError} */
  finish(this: Mut<this>) {
    for (const [power, exponent] of [...this.ctx.exprsState.powers]) {
      if (isInteger(this.ctx.held().types.get(power)!))
        throw catalogued(
          "E0110",
          "expr.integerPowerFloat",
          [],
          exponent.start,
          exponent.end,
        );
    }
    for (const e of [...this.ctx.exprsState.oversized]) {
      if (
        this.ctx.held().types.get(e) === "i64" &&
        !this.ctx.exprsState.fitted.has(e.id)
      )
        throw catalogued(
          "E0110",
          "expr.literalOverflowI64",
          [],
          e.start,
          e.end,
        );
    }
  }

  // An expression of only number literals and operators takes the number type it meets where
  // it is written, as `1` does in `let a: u8 = 1` or `a + 1`.
  // A float literal only becomes a float type.
  /** @throws {CompileError} */
  adapt(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.expecting().adaptNow(now, to)
      : this.expecting().adaptNow(given, to);
  }

  /** @throws {CompileError} */
  adaptFields(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.operations().adaptFields(now, type, to)
      : this.operations().adaptFields(given, type, to);
  }

  /** @throws {CompileError} */
  takesNumber(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    return this.adapt(given, to) || this.numberBeside(given, to) !== undefined;
  }

  literalOnly(this: Mut<this>, given: Ref<Expr>, floats: boolean): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.expecting().literalOnlyNow(now, floats)
      : this.expecting().literalOnlyNow(given, floats);
  }

  // What a closure or a generic enum's member is expected to be, from where it goes, since
  // neither can always tell its own type: a closure its parameters', an enum its type arguments.
  /** @throws {CompileError} */
  expect(this: Mut<this>, given: Ref<Expr>, t: Type): void {
    // Callers pass what a parameter list has, which may run out.
    if ((t as Type | undefined) === undefined) return;
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.expecting().expectKeyed(now, t);
    else this.expecting().expectKeyed(given, t);
  }

  // A call's type, `void` included, or any other expression's.
  /** @throws {CompileError} */
  result(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.expecting().resultNow(now)
      : this.expecting().resultNow(given);
  }

  // Only a statement may call a function that returns nothing.
  /** @throws {CompileError} */
  effect(this: Mut<this>, given: Ref<Expr>): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.expecting().effectNow(now);
    else this.expecting().effectNow(given);
    this.receivers().dropped(given);
  }

  // Checks a call: what it returns, and how a message names what it calls. A method called in
  // an optional chain gives an Option.
  /** @throws {CompileError} */
  call(this: Mut<this>, given: Ref<Call>): { type: Type; what: string } {
    try {
      const spread = this.builtins().spreadTuples(given);
      if (spread !== undefined && spread.kind === "call")
        return this.calls().callSpread(spread);
      const made = this.calls().callSpread(given);
      // With nothing given back, the change is lost wherever the call is.
      if (made.type === "void") this.receivers().changedFor(given.callee);
      return made;
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
      this.lostMember(given.callee, err);
      throw missingMember(given.callee, err);
    }
  }

  // A member some of a union's members lack, read where a check no longer holds, says what ended it.
  private lostMember(
    this: Mut<this>,
    e: Ref<Expr>,
    err: Mut<CompileError>,
  ): void {
    if (
      e.kind === "member" &&
      err.code === "E0502" &&
      err.start === e.start &&
      err.end === e.end &&
      err.notes.length === 0
    )
      this.ctx.explainsLost(e.object, err);
  }

  /** @throws {CompileError} */
  calleeNow(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const callee: Ref<Expr> = e.callee;
    if (this.ctx.view().blockingRuns.has(e) && callee.kind === "ident")
      this.calls().blockingRun(callee);
    if (
      e.optional &&
      callee.kind !== "member" &&
      callee.kind !== "super" &&
      (callee.kind !== "ident" ||
        this.ctx.lookup(callee.name, undefined) !== undefined)
    ) {
      const read = this.value(callee);
      const optional = this.coercion().optionalCallable(read);
      if (optional !== undefined) {
        const actual = this.ctx.tables().rewrites.rewritten(callee) ?? callee;
        const union = this.expecting().heldBy(read) as UnionType;
        return this.coercion().optionalCallableCall(e, actual, union, optional);
      }
    }
    if (e.optional && callee.kind !== "member")
      throw unsupported("unsupported.optionalCalls", e);
    if (callee.kind === "super") {
      if (
        this.ctx.st.superCall === undefined ||
        idOfExpr(this.ctx.st.superCall!) !== e.id
      )
        throw catalogued("E0703", "expr.superCallFirst", [], e.start, e.end);
      const base = this.expecting().cls(
        this.typing().rec(this.ctx.st.self!.type).base!,
      );
      const constructor = base.constructor;
      const baseType = base.type;
      this.ctx.types().set(callee, baseType);
      // A class with no constructor of its own passes the implementation's parameters on; its
      // `new` was already checked against the base's signatures.
      if (
        this.expecting()
          .clsNode(this.ctx.st.self!.type)
          .members.some((m) => m.kind === "constructor")
      )
        this.interop().constructorOverload(e, e.args, baseType, undefined);
      const params = this.ctx.view().arenas.bodyOf(constructor).params.clone();
      if (params.length > 0 && params[params.length - 1]!.rest) {
        const packed = this.builtins().packRest(e, e.args, params);
        if (packed !== undefined && packed.kind === "call")
          return this.calls().superCalled(packed, constructor);
      } else this.builtins().refuseSpread(e.args);
      return this.calls().superCalled(e, constructor);
    }
    if (callee.kind === "ident" && this.ctx.peek(callee.name) === undefined)
      this.interop().refuseThisless(e, callee.name);
    if (callee.kind === "member") {
      const given = this.interop().receiverCall(e, callee);
      if (given !== undefined) return given;
    }
    // A program's own `console` or `print` keeps its meaning.
    const printer =
      callee.kind === "ident"
        ? callee.name
        : callee.kind === "member" && callee.object.kind === "ident"
          ? callee.object.name
          : "";
    if (
      isPrint(callee) &&
      this.ctx.lookup(printer, undefined) === undefined &&
      !this.ctx.classes().has(printer) &&
      !this.ctx.byName().has(printer) &&
      !this.ctx.byName().has(`const ${printer}`) &&
      !this.ctx.enums().has(printer)
    ) {
      if (e.optional || (callee.kind === "member" && callee.optional))
        throw catalogued(
          "E0505",
          "expr.alwaysThere",
          [printer],
          e.start,
          e.end,
        );
      // `console.assert(condition, ...message)` prints its message only when the condition fails.
      const asserting = callee.kind === "member" && callee.name === "assert";
      if (asserting) {
        if (e.args.length === 0 || e.args[0]!.kind === "spread")
          throw catalogued(
            "E0504",
            "expr.consoleAssertArgs",
            [],
            e.start,
            e.end,
          );
      }
      if (
        callee.kind === "member" &&
        callee.name === "table" &&
        (e.args.length !== 1 || e.args[0]!.kind === "spread")
      )
        throw catalogued("E0504", "expr.consoleTableArgs", [], e.start, e.end);
      // A spread prints its elements in turn, as arguments of their own, from the array literal
      // it is made into.
      if (e.args.some((a) => a.kind === "spread")) {
        let args: Expr[] = [];
        for (const a of e.args) {
          if (a.kind !== "spread") {
            args.push(cloneExpr(a));
            continue;
          }
          const id = nextId(this.ctx.tables().ids);
          this.ctx.tables().spreadArgs.addId(id);
          args.push({
            id,
            kind: "array",
            elements: [cloneExpr(a)],
            start: a.start,
            end: a.end,
          });
        }
        const made = this.ctx.tables().rewrites.replace(e, { ...e, args });
        if (made.kind === "call") return this.calleeNow(made);
      }
      if (asserting) this.condition(e.args[0]!);
      this.ctx.tables().printCalls.addId(e.id);
      if (callee.kind === "member" && callee.name === "group") {
        this.ctx.tables().consoleGroups.addId(e.id);
        this.ctx.told().groups = true;
      }
      this.calls().shown(e.args, asserting ? 1 : 0);
      this.calls().jsonFormatted(e.args, asserting ? 1 : 0);
      return { type: "void", what: "printing" };
    }
    if (
      callee.kind === "ident" &&
      callee.name === "dbg" &&
      this.ctx.lookup("dbg", undefined) === undefined &&
      !this.ctx.classes().has("dbg") &&
      !this.ctx.byName().has("dbg") &&
      !this.ctx.byName().has("const dbg") &&
      !this.ctx.enums().has("dbg")
    )
      return this.builtins().dbg(e);
    // The header a debug build's `dbg(x)` writes, which codegen makes.
    if (callee.kind === "ident" && callee.name === "dbg at")
      return { type: "string", what: "'dbg'" };
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "console" &&
      (CONSOLE_LABELS.has(callee.name) || callee.name === "dir") &&
      this.ctx.lookup("console", undefined) === undefined &&
      !this.ctx.classes().has("console") &&
      !this.ctx.byName().has("console") &&
      !this.ctx.byName().has("const console")
    ) {
      if (callee.name !== "dir") return this.consoleCall(e, callee.name);
      if (e.optional || callee.optional || e.typeArgs.length > 0)
        throw new CompileError(
          "E0504",
          "'console.dir' is called plainly, as in 'console.dir(x, { depth: 4 })'",
          e.start,
          e.end,
        );
      this.calls().inspected(e.args, { start: e.start, end: e.end }, "dir");
      this.ctx.tables().inspectCalls.addId(e.id);
      return { type: "void", what: "'console.dir'" };
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Promise" &&
      COMBINERS.includes(callee.name) &&
      this.ctx.lookup("Promise", undefined) === undefined &&
      !this.ctx.classes().has("Promise")
    ) {
      const combiner = combinerNamed(callee.name);
      if (combiner !== undefined) return this.interop().combined(e, combiner);
    }
    // A static method of a package's class.
    const jsClass =
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      this.ctx.lookup(callee.object.name, undefined) === undefined
        ? this.ctx.view().jsClasses.get(callee.object.name)
        : undefined;
    if (jsClass !== undefined && callee.kind === "member") {
      let found = this.interop().jsStatics(jsClass, callee.name, e);
      if (found[0]!.kind !== "method")
        throw catalogued(
          "E0503",
          "expr.propertyNotMethod",
          [callee.name, jsClass.name],
          callee.start,
          callee.end,
        );
      let signatures: Type[][] = [];
      let generic: boolean[] = [];
      for (const x of found)
        if (x.kind === "method") {
          // A generic signature is chosen by its arity alone, so its type parameters read as JsValue.
          let open = new Map<string, Type>();
          for (const tp of x.typeParams)
            open.set(tp.name, this.ctx.tables().typing.blockType("JsValue"));
          signatures.push(
            this.interop().jsParams(
              x.params,
              x.typeParams.length > 0 ? open : undefined,
            ),
          );
          generic.push(x.typeParams.length > 0);
        }
      const k =
        found.length > 1
          ? this.interop().jsSignature(
              e,
              signatures,
              generic,
              "expr.jsNoSignature",
              [`${jsClass.name}.${callee.name}`],
            )
          : 0;
      const m = cloneTypeMember(found[k]!);
      if (m.kind !== "method")
        throw catalogued(
          "E0503",
          "expr.propertyNotMethod",
          [callee.name, jsClass.name],
          callee.start,
          callee.end,
        );
      // A generic one is typed for the call's type arguments, written or inferred.
      const scope =
        m.typeParams.length > 0
          ? this.interop().jsTypeArgs(
              m.typeParams,
              m.params,
              e.typeArgs,
              e.args,
              new Map<string, Type>(),
              `${jsClass.name}.${callee.name}`,
              e,
            )
          : undefined;
      const params = this.interop().jsParams(
        m.params,
        scope !== undefined
          ? joinedScope(scope, new Map<string, Type>())
          : undefined,
      );
      params.forEach((p) =>
        this.interop().crossing(
          p,
          "expr.jsStaticTakes",
          [`${jsClass.name}.${callee.name}`],
          e,
          true,
        ),
      );
      this.interop().jsArgs(
        e,
        params,
        m.params.map((p) => p.optional),
      );
      const returns =
        m.returns === undefined
          ? this.ctx.tables().typing.blockType("JsValue")
          : scope !== undefined
            ? this.ctx.resolveWith(m.returns, scope)
            : this.ctx.resolveType(m.returns);
      const viewed =
        returns === "void" ? "void" : this.ctx.tables().typing.jsView(returns);
      return {
        type: this.interop().crossing(
          viewed,
          "expr.jsStaticGives",
          [`${jsClass.name}.${callee.name}`],
          e,
        ),
        what: `'${callee.name}'`,
      };
    }
    if (
      callee.kind === "ident" &&
      TIMER_CALLS.has(callee.name) &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name)
    ) {
      const timer = this.interop().timerCall(e, callee.name);
      return this.call(timer);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Promise" &&
      callee.name === "withResolvers" &&
      this.ctx.lookup("Promise", undefined) === undefined &&
      !this.ctx.classes().has("Promise")
    ) {
      const inner = this.interop().promiseResolvers(e);
      return this.call(inner);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Promise" &&
      (callee.name === "resolve" || callee.name === "reject") &&
      this.ctx.lookup("Promise", undefined) === undefined &&
      !this.ctx.classes().has("Promise")
    ) {
      const settled =
        callee.name === "resolve"
          ? this.interop().promiseSettled(e, "resolve")
          : this.interop().promiseSettled(e, "reject");
      return this.call(settled);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Promise" &&
      callee.name === "try" &&
      this.ctx.lookup("Promise", undefined) === undefined &&
      !this.ctx.classes().has("Promise")
    ) {
      const ran = this.interop().promiseTry(e);
      return this.call(ran);
    }
    if (
      isRegexEscape(callee) &&
      this.ctx.lookup("RegExp", undefined) === undefined &&
      !this.ctx.classes().has("RegExp")
    )
      return this.library().regexEscape(e);
    // `T.default()` on a type parameter, and the `default of<T>()` that `@derive(Default)` writes.
    if (
      callee.kind === "ident" &&
      callee.name === "default of" &&
      e.typeArgs.length === 1
    ) {
      const t = this.ctx.resolveType(e.typeArgs[0]!);
      return this.calls().typeDefault(e, t);
    }
    // `T.parse(s)`: a static method of the type a type parameter stands for, which its bound declares.
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      this.ctx.instance().bindings.has(callee.object.name) &&
      this.ctx.lookup(callee.object.name, undefined) === undefined &&
      !this.ctx.classes().has(callee.object.name) &&
      !this.ctx.byName().has(callee.object.name)
    ) {
      const called = this.calls().typeStatic(e, callee, callee.object.name);
      if (called !== undefined) return called;
    }
    if (
      callee.kind === "member" &&
      callee.name === "default" &&
      callee.object.kind === "ident" &&
      this.ctx.lookup(callee.object.name, undefined) === undefined &&
      !this.ctx.classes().has(callee.object.name) &&
      !this.ctx.byName().has(callee.object.name)
    ) {
      const bound = this.ctx.instance().bindings.get(callee.object.name);
      if (bound !== undefined) return this.calls().typeDefault(e, bound);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "AbortSignal" &&
      this.ctx.lookup("AbortSignal", undefined) === undefined &&
      !this.ctx.classes().has("AbortSignal")
    ) {
      return this.builtins().signalStatic(e, callee);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      (callee.object.name === "TcpListener" ||
        callee.object.name === "TcpStream" ||
        callee.object.name === "UnixListener" ||
        callee.object.name === "UnixStream" ||
        callee.object.name === "UdpSocket") &&
      this.ctx.lookup(callee.object.name, undefined) === undefined &&
      !this.ctx.classes().has(callee.object.name)
    ) {
      const which = socketNamed(callee.object.name);
      if (which !== undefined)
        return this.interop().socketStatic(e, callee, which);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "FixedArray" &&
      this.ctx.lookup("FixedArray", undefined) === undefined &&
      !this.ctx.classes().has("FixedArray")
    )
      return this.library().filled(e, callee);
    const simdNamed =
      callee.kind === "ident"
        ? callee.name
        : callee.kind === "member" && callee.object.kind === "ident"
          ? callee.object.name
          : undefined;
    if (
      simdNamed !== undefined &&
      (SIMD_TYPES.has(simdNamed) || SIMD_MASKS.has(simdNamed)) &&
      this.ctx.lookup(simdNamed, undefined) === undefined &&
      !this.ctx.classes().has(simdNamed) &&
      !this.ctx.byName().has(simdNamed)
    )
      return this.library().simdStatic(e, callee, simdNamed);
    if (
      callee.kind === "ident" &&
      callee.name === "parsePattern" &&
      this.ctx.lookup("parsePattern", undefined) === undefined &&
      !this.ctx.byName().has("parsePattern")
    )
      return this.library().parsePattern(e);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Array" &&
      this.ctx.lookup("Array", undefined) === undefined &&
      !this.ctx.classes().has("Array")
    )
      return this.builtins().arrayStatic(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "JsValue" &&
      this.ctx.lookup("JsValue", undefined) === undefined &&
      !this.ctx.classes().has("JsValue") &&
      !this.ctx.byName().has("JsValue")
    )
      return this.interop().jsFrom(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Error" &&
      callee.name === "isError" &&
      this.ctx.lookup("Error", undefined) === undefined
    )
      return this.builtins().errorIsError(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Error" &&
      callee.name === "captureStackTrace" &&
      this.ctx.lookup("Error", undefined) === undefined
    )
      return this.builtins().errorCaptureStackTrace(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Iterator" &&
      callee.name === "from" &&
      this.library().unhidden("Iterator")
    )
      return this.builtins().iteratorFrom(e, callee);
    if (callee.kind === "member" && callee.object.kind === "ident") {
      const typed = typedNamed(callee.object.name);
      if (
        typed !== undefined &&
        this.ctx.lookup(callee.object.name, undefined) === undefined &&
        !this.ctx.classes().has(callee.object.name)
      )
        return typed === "Buffer"
          ? this.library().bufferStatic(e, callee)
          : this.library().typedStatic(e, callee, typed);
    }
    // `u8.fromBase64(s, options?)` and `u8.fromHex(s)`, TC39's Uint8Array statics on the byte type.
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "u8" &&
      callee.name !== "from" &&
      callee.name !== "saturate" &&
      this.ctx.lookup("u8", undefined) === undefined &&
      !this.ctx.byName().has("u8") &&
      !this.ctx.byName().has("const u8")
    ) {
      const helper = Object.keys(BYTE_DECODERS).includes(callee.name)
        ? BYTE_DECODERS[callee.name]
        : undefined;
      if (helper === undefined)
        throw catalogued(
          "E0502",
          "expr.u8NoStatic",
          [callee.name],
          callee.start,
          callee.end,
        );
      if (callee.optional || e.optional)
        throw catalogued(
          "E0505",
          "expr.u8AlwaysThere",
          [callee.name],
          e.start,
          e.end,
        );
      if (e.typeArgs.length > 0)
        throw catalogued(
          "E0106",
          "expr.u8NoTypeArgs",
          [callee.name],
          e.start,
          e.end,
        );
      const most: usize = callee.name === "fromBase64" ? 2 : 1;
      if (e.args.length < 1 || e.args.length > most)
        throw catalogued(
          "E0504",
          most === 1 ? "expr.fromHexArgs" : "expr.fromBase64Args",
          [],
          e.start,
          e.end,
        );
      const named: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: helper,
        start: callee.start,
        end: callee.end,
      };
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, { ...e, callee: named });
      return this.receivers().callMade(made);
    }
    if (
      callee.kind === "ident" &&
      callee.name === "__htmlRoute" &&
      this.ctx.lookup("__htmlRoute", undefined) === undefined &&
      !this.ctx.byName().has("__htmlRoute")
    )
      return this.builtins().htmlRoute(e);
    if (
      callee.kind === "ident" &&
      callee.name === "__htmlAttrs" &&
      this.ctx.lookup("__htmlAttrs", undefined) === undefined &&
      !this.ctx.byName().has("__htmlAttrs")
    )
      return this.builtins().htmlAttrs(e);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Object" &&
      this.ctx.lookup("Object", undefined) === undefined &&
      !this.ctx.classes().has("Object") &&
      !this.ctx.byName().has("Object") &&
      !this.ctx.byName().has("const Object") &&
      !this.ctx.enums().has("Object")
    )
      return this.builtins().objectStatic(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Map" &&
      callee.name === "groupBy" &&
      this.library().unhidden("Map")
    )
      return this.builtins().groupBy(e, callee, "Map");
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "BigInt" &&
      (callee.name === "asIntN" || callee.name === "asUintN") &&
      this.ctx.lookup("BigInt", undefined) === undefined &&
      !this.ctx.classes().has("BigInt") &&
      !this.ctx.byName().has("BigInt") &&
      !this.ctx.byName().has("const BigInt")
    )
      return this.builtins().bigWrap(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Symbol" &&
      (callee.name === "for" || callee.name === "keyFor") &&
      this.ctx.lookup("Symbol", undefined) === undefined &&
      !this.ctx.classes().has("Symbol") &&
      !this.ctx.byName().has("Symbol") &&
      !this.ctx.byName().has("const Symbol")
    )
      return this.builtins().symbolStatic(e, callee);
    if (callee.kind === "member" && this.expecting().isString(callee.object))
      return this.library().stringStatic(e, callee);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Rc" &&
      this.ctx.lookup("Rc", undefined) === undefined &&
      !this.ctx.classes().has("Rc") &&
      !this.ctx.byName().has("Rc")
    )
      return this.interop().ptrEq(e, callee);
    if (
      callee.kind === "member" &&
      this.library().isNumberGlobal(callee.object) &&
      NUMBER_PREDICATES[callee.name] !== undefined
    )
      return this.library().numberPredicate(e, callee);
    if (callee.kind === "member" && this.library().isMath(callee.object)) {
      if (callee.optional || e.optional)
        throw catalogued("E0505", "expr.mathAlwaysThere", [], e.start, e.end);
      return this.library().mathCall(e, callee.name);
    }
    const clock = this.library().clockOf(callee);
    if (clock !== undefined) {
      if (e.optional || (callee.kind === "member" && callee.optional))
        throw catalogued(
          "E0505",
          "expr.clockAlwaysThere",
          [clock.split(".")[0], clock],
          e.start,
          e.end,
        );
      if (e.typeArgs.length > 0)
        throw catalogued("E0106", "expr.noTypeArgs", [clock], e.start, e.end);
      if (e.args.length > 0)
        throw catalogued("E0504", "expr.noArgs", [clock], e.start, e.end);
      this.ctx.tables().clocks.setId(e.id, clock);
      const type: Type = clock === "Date.now" ? "i64" : "f64";
      return { type, what: `'${clock}'` };
    }
    if (callee.kind === "member" && callee.name === "at") {
      const read = this.calls().tupleAt(e, callee);
      if (read !== undefined) return read;
    }
    if (
      callee.kind === "ident" &&
      callee.name === "structuredClone" &&
      this.library().unhidden("structuredClone")
    )
      return this.library().structuredClone(e);
    const json = this.library().jsonOf(callee);
    if (
      json !== undefined &&
      (e.optional || (callee.kind === "member" && callee.optional))
    )
      throw catalogued("E0505", "expr.jsonAlwaysThere", [], e.start, e.end);
    if (json === "stringify") return this.library().stringify(e);
    if (json === "parse") return this.library().jsonParse(e);
    if (json === "rawJSON") return this.library().rawJson(e);
    if (json === "isRawJSON") return this.library().isRawJson(e);
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      (callee.name === "from" || callee.name === "saturate")
    ) {
      const target = integerNamed(callee.object.name);
      if (target !== undefined && this.library().unhidden(callee.object.name))
        return this.library().integerConversion(e, callee, target);
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      (callee.name === "toBits" || callee.name === "fromBits")
    ) {
      const target: "f64" | "f32" | undefined =
        callee.object.name === "f64"
          ? "f64"
          : callee.object.name === "f32"
            ? "f32"
            : undefined;
      if (target !== undefined && this.library().unhidden(callee.object.name))
        return this.library().floatBits(e, callee, target!);
    }
    const parser = this.library().parserOf(callee);
    if (
      parser !== undefined &&
      (e.optional || (callee.kind === "member" && callee.optional))
    )
      throw catalogued("E0505", "expr.alwaysThere", [parser], e.start, e.end);
    if (parser !== undefined) return this.library().parse(e, parser);
    if (
      callee.kind === "ident" &&
      PANICS[callee.name] !== undefined &&
      this.library().unhidden(callee.name)
    )
      return this.library().explicitPanic(e, callee.name);
    if (
      callee.kind === "ident" &&
      callee.name === "assert" &&
      (e.start >= STD_BASE ||
        (this.ctx.lookup("assert", undefined) === undefined &&
          !this.ctx.classes().has("assert") &&
          !this.ctx.byName().has("assert") &&
          !this.ctx.byName().has("const assert")))
    )
      return this.calls().assertion(e);
    // `new Array(n).fill(x)`: n copies of x, the only form `new Array(n)` takes.
    if (
      callee.kind === "member" &&
      callee.name === "fill" &&
      callee.object.kind === "new" &&
      callee.object.callee.kind === "ident" &&
      callee.object.callee.name === "Array" &&
      this.ctx.lookup("Array", undefined) === undefined &&
      !this.ctx.classes().has("Array")
    ) {
      const made: Ref<Extract<Expr, { kind: "new" }>> = callee.object;
      if (e.typeArgs.length > 0)
        throw catalogued("E0106", "expr.fillNoTypeArg", [], e.start, e.end);
      if (
        made.args === undefined ||
        made.args.length !== 1 ||
        e.args.length !== 1
      )
        throw catalogued("E0504", "expr.fillArgs", [], e.start, e.end);
      const n: Ref<Expr> = made.args![0]!;
      const x: Ref<Expr> = e.args[0]!;
      const calleeId = nextId(this.ctx.tables().ids);
      const length = this.builtins().arrayLength(n, true);
      const named: Expr = {
        id: calleeId,
        kind: "ident",
        name: "array filled",
        start: callee.start,
        end: callee.end,
      };
      const tables = this.ctx.tables();
      const filled = tables.rewrites.replace(e, {
        ...e,
        callee: named,
        args: [length, cloneExpr(x)],
        typeArgs: cloneTypeNodes(made.typeArgs),
      });
      this.ctx.tables().fills.addId(filled.id);
      return this.receivers().callMade(filled);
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
        if (err instanceof CompileError && err.start >= STD_BASE)
          throw catalogued(
            err.code,
            "expr.fillValue",
            [err.message],
            x.start,
            x.end,
          );
        throw err;
      } finally {
        this.ctx.tables().filling.delete(e);
      }
      // Every slot would hold a clone, and a clone of a reference is another reference.
      if (result !== undefined && holdsRefArray(this.typing(), result.type))
        throw unsupported("unsupported.arraysFilledWithReferences", x);
      const given = this.ctx.held().types.get(x)!;
      const t = this.ctx.tables().typing.lower(given);
      if (typeof t !== "string" && this.typing().kindOf(t) === "generator")
        throw catalogued("E0213", "expr.fillGenerator", [], x.start, x.end);
      this.receivers().clonable(t, { start: x.start, end: x.end });
      return result!;
    }
    // A length the user wrote, an `i64` or a `usize`; a fill's panics when negative, as JavaScript throws.
    if (callee.kind === "ident" && callee.name === "fill length") {
      const t = this.read(e.args[0]!);
      if (t !== "i64" && t !== "usize")
        throw catalogued(
          "E0504",
          "expr.arrayLength",
          [this.typing().show(t)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      return { type: "i64", what: "an array length" };
    }
    // `super.m(...)` the bases don't declare runs on the Map or Set the class embeds.
    if (
      callee.kind === "member" &&
      callee.object.kind === "super" &&
      this.receivers().superDelegated(callee.name)
    ) {
      const through = this.receivers().throughEmbedded(callee);
      const made = this.expecting().become(e, { ...e, callee: through });
      return this.receivers().callMade(made);
    }
    // The receiver is checked once, however its call is resolved.
    const receiver =
      callee.kind === "member"
        ? this.receivers().receiverType(callee)
        : undefined;
    if (
      callee.kind === "member" &&
      receiver !== undefined &&
      this.typing().isPoison(receiver)
    ) {
      for (const a of e.args) {
        if (a.kind === "spread") this.value(a.value);
        else this.value(a);
      }
      return { type: receiver, what: `'${callee.name}'` };
    }
    // A method a class extending Map or Set doesn't declare is the embedded collection's.
    if (
      callee.kind === "member" &&
      this.receivers().delegated(receiver, callee.name)
    ) {
      const through = this.receivers().throughEmbedded(callee);
      const made = this.expecting().become(e, { ...e, callee: through });
      return this.receivers().callMade(made);
    }
    // An interface's method with several signatures is called as the one its arguments take.
    const overload =
      callee.kind === "member" && receiver !== undefined
        ? this.interop().interfaceOverload(e, callee, receiver)
        : undefined;
    if (callee.kind === "member" && overload !== undefined) {
      const named: Expr = {
        id: callee.id,
        kind: "member",
        object: cloneExpr(callee.object),
        name: overload,
        optional: callee.optional,
        start: callee.start,
        end: callee.end,
      };
      const made = this.expecting().become(e, { ...e, callee: named });
      return this.receivers().callMade(made);
    }
    if (
      callee.kind === "member" &&
      callee.name === "clone" &&
      receiver !== undefined &&
      this.receivers().copies(receiver)
    ) {
      const wanted = this.ctx.exprsState.wanted.get(e);
      let cloned = receiver;
      if (wanted !== undefined) {
        const other = this.readOther(callee.object, receiver, wanted);
        if (other !== undefined) {
          this.ctx.types().set(callee.object, other);
          cloned = other;
        }
      }
      return this.receivers().cloned(e, callee, cloned);
    }
    if (
      callee.kind === "member" &&
      receiver !== undefined &&
      stringLike(this.ctx.tables().typing, receiver)
    )
      return this.library().stringCall(e, callee, receiver);
    // A bigint's digits, in base 10 or the radix given.
    if (callee.kind === "member" && receiver === "bigint") {
      if (callee.name !== "toString")
        throw catalogued(
          "E0502",
          "expr.bigintNoMethod",
          [callee.name],
          callee.start,
          callee.end,
        );
      if (e.args.length > 1)
        throw catalogued(
          "E0504",
          "expr.bigintToStringArgs",
          [],
          e.start,
          e.end,
        );
      if (e.args.length > 0) {
        const radix = this.value(e.args[0]!);
        this.coerceAs(e.args[0]!, radix, "i64", "expr.radixI64", []);
      }
      return { type: "string", what: "'toString'" };
    }
    if (callee.kind === "member" && receiver === "symbol") {
      if (callee.name !== "toString" && callee.name !== "valueOf")
        throw catalogued(
          "E0502",
          "expr.symbolNoMethod",
          [callee.name],
          callee.start,
          callee.end,
        );
      if (e.args.length !== 0)
        throw catalogued(
          "E0504",
          "expr.symbolMethodArgs",
          [callee.name],
          e.start,
          e.end,
        );
      const symType: Type = callee.name === "toString" ? "string" : "symbol";
      return {
        type: symType,
        what: `'${callee.name}'`,
      };
    }
    if (
      callee.kind === "member" &&
      receiver !== undefined &&
      isArray(this.typing(), receiver)
    )
      return this.library().arrayCall(e, callee, receiver);
    const recv = recOf(this.typing(), receiver);
    if (
      callee.kind === "member" &&
      callee.name === "at" &&
      recv?.kind === "union" &&
      !this.receivers().linked(callee) &&
      this.expecting().jsonValue(receiver!)
    )
      return this.library().jsonAt(e, callee);
    if (
      callee.kind === "member" &&
      recv?.kind === "map" &&
      recv.dict === true &&
      callee.name !== "clone" &&
      !this.ctx.view().dictCalls.has(e)
    ) {
      throw catalogued(
        "E0502",
        "expr.dictionaryNoMethods",
        [this.receivers().placeText(callee.object)],
        callee.start,
        callee.end,
      );
    }
    if (
      callee.kind === "member" &&
      recv?.kind === "map" &&
      callee.name !== "clone"
    ) {
      const result = this.builtins().mapCall(e, callee, receiver as MapType);
      // A class extending Map or Set gets itself back from `set` and `add`, as JavaScript's
      // `this`: the collection is its first field, so a pointer to one points at the other.
      const holder =
        callee.object.kind === "member" && callee.object.name === EMBEDDED
          ? cloneExpr(callee.object.object)
          : undefined;
      if (
        holder === undefined ||
        (callee.name !== "set" && callee.name !== "add")
      )
        return result;
      this.expecting().borrowsAt(e, [cloneExpr(holder)]);
      const held = this.ctx.held().types.get(holder)!;
      const embedding = isRefType(this.typing(), held)
        ? this.typing().rec(held).to
        : held;
      return {
        type: this.ctx.tables().typing.refType(embedding, true),
        what: result.what,
      };
    }
    if (callee.kind === "member" && receiver !== undefined) {
      const yields = this.typing().yieldsOf(receiver);
      if (yields !== undefined)
        return this.interop().generatorCall(e, callee, receiver, yields);
      const awaits = this.typing().yieldsOf(receiver, true);
      if (awaits !== undefined && recv?.kind !== "dyn")
        return this.interop().generatorCall(e, callee, receiver, awaits, true);
    }
    if (callee.kind === "member" && recv?.kind === "pointer")
      return this.builtins().pointerCall(e, callee, receiver as PointerType);
    if (callee.kind === "member" && recv?.kind === "interior")
      return this.builtins().interiorCall(e, callee, receiver as InteriorType);
    if (callee.kind === "member" && recv?.kind === "shared")
      return this.interop().sharedCall(e, callee, receiver as SharedType);
    if (callee.kind === "member" && recv?.kind === "block")
      return this.builtins().blockCall(e, callee, receiver as BlockType);
    if (
      callee.kind === "member" &&
      recv?.kind === "handle" &&
      callee.name !== "clone"
    )
      return this.builtins().handleCall(e, callee, receiver as HandleType);
    if (
      callee.kind === "member" &&
      (callee.name === "then" ||
        callee.name === "catch" ||
        callee.name === "finally") &&
      recv !== undefined &&
      (recv.kind === "future" ||
        (recv.kind === "dyn" &&
          this.typing().promiseElement(recv.of) !== undefined))
    )
      return this.interop().promiseChain(
        e,
        callee,
        receiver!,
        callee.name === "then"
          ? "then"
          : callee.name === "catch"
            ? "catch"
            : "finally",
      );
    if (
      callee.kind === "member" &&
      callee.name !== "clone" &&
      recv?.kind === "dyn"
    )
      return this.coercion().dynCall(e, callee, receiver as DynType);
    if (
      callee.kind === "ident" &&
      callee.name === "shared" &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has("shared")
    )
      return this.interop().sharedNew(e);
    if (
      callee.kind === "member" &&
      callee.name === "toString" &&
      receiver !== undefined &&
      isNumeric(this.ctx.tables().typing.lower(receiver))
    )
      return this.library().numberText(e);
    if (
      callee.kind === "member" &&
      callee.name === "toFixed" &&
      receiver !== undefined &&
      isNumeric(this.ctx.tables().typing.lower(receiver))
    )
      return this.library().toFixed(e);
    if (
      callee.kind === "member" &&
      (callee.name === "toPrecision" || callee.name === "toExponential") &&
      receiver !== undefined &&
      isNumeric(this.ctx.tables().typing.lower(receiver))
    )
      return this.library().toPrecision(
        e,
        callee.name === "toPrecision" ? "toPrecision" : "toExponential",
      );
    if (
      callee.kind === "member" &&
      callee.name === "toLocaleString" &&
      receiver !== undefined &&
      isNumeric(this.ctx.tables().typing.lower(receiver))
    )
      return this.library().toLocaleString(e, callee);
    // A timer's id is an i64, and TypeScript's number has none of Node's Timeout methods, so on
    // an i64 they are the timer's.
    if (
      callee.kind === "member" &&
      TIMER_METHODS.has(callee.name) &&
      e.args.length === 0 &&
      e.typeArgs.length === 0 &&
      !this.receivers().linked(callee) &&
      receiver !== undefined &&
      this.ctx.tables().typing.lower(receiver) === "i64"
    ) {
      const timer = this.interop().timerMethod(e, callee);
      return this.call(timer);
    }
    if (callee.kind === "member" && receiver !== undefined) {
      const lowered = this.ctx.tables().typing.lower(receiver);
      if (isInteger(lowered) && integerMethod(callee.name) !== undefined)
        return this.library().integerCall(e, callee, lowered as Integer);
      const bit = bitShortIntrinsic(callee.name);
      if (isInteger(lowered) && bit !== undefined)
        return this.library().integerBitCall(
          e,
          callee,
          lowered as Integer,
          bit,
        );
    }
    const rx =
      receiver === undefined ? undefined : this.library().asRegex(receiver);
    if (callee.kind === "member" && rx !== undefined) {
      const other = this.ctx.tables().typing.lower(receiver!) !== rx;
      return this.library().regexCall(e, callee, rx, other);
    }
    const lowered =
      receiver !== undefined
        ? this.ctx.tables().typing.lower(receiver)
        : undefined;
    const vector =
      callee.kind === "member" && lowered !== undefined
        ? this.typing().simd(lowered)
        : undefined;
    if (callee.kind === "member" && vector !== undefined)
      return this.library().simdMethod(e, callee, lowered!, vector);
    const fixedHeld =
      receiver !== undefined && isRefType(this.typing(), receiver)
        ? this.typing().rec(receiver).to
        : receiver;
    if (
      callee.kind === "member" &&
      fixedHeld !== undefined &&
      isFixed(this.typing(), fixedHeld)
    )
      return this.library().fixedMethod(e, callee);
    // A field holding a stored callable, through an object-typed parameter's bound too.
    const bound =
      recv?.kind === "param" ? recOf(this.typing(), recv.bound) : undefined;
    if (callee.kind === "member" && bound?.kind === "object") {
      const stored = this.typing().field(
        bound.kind === "object"
          ? (this.typing().rec(receiver as ParamType).bound as ObjectType)
          : (receiver as ObjectType),
        callee.name,
      );
      const held =
        stored === undefined ? undefined : this.expecting().heldBy(stored.type);
      if (held !== undefined && this.expecting().isCallable(held))
        return e.optional && this.receivers().linked(callee)
          ? this.coercion().optionalFieldCall(e, callee)
          : this.interop().callableCall(e, callee, held as DynType);
      const optional =
        held !== undefined ? recOf(this.typing(), held) : undefined;
      if (
        optional !== undefined &&
        optional.kind === "union" &&
        optional.members.some((m) => this.expecting().isCallable(m))
      )
        return this.coercion().optionalFieldCall(e, callee);
    }
    if (
      callee.kind === "member" &&
      (recv?.kind === "param" || recv?.kind === "interface")
    ) {
      return this.receivers().traitCall(
        e,
        callee,
        receiver as InterfaceType | ParamType,
      );
    }
    // A nested function's call of itself comes before any outer name it shares.
    const itself = callee.kind === "ident" ? this.ctx.selfCall(e) : undefined;
    if (itself !== undefined) return itself;
    if (callee.kind === "ident") {
      const nested = this.calls().nestedFunction(callee.name);
      if (nested !== undefined)
        return this.calls().nestedCall(e, callee, nested);
    }
    // A local generic function is called as the generic function it was lifted to, and a generic
    // function value read from a name or a field as the function it names.
    let lifted: BodyId | undefined = undefined;
    if (callee.kind === "ident") {
      const local = this.expecting().localGeneric(callee.name);
      // One taking locals of the body around it is passed them after the call's own arguments,
      // once: they are written at the callee, where no argument of the call's own can be.
      const env: string[] =
        local !== undefined && local.env !== undefined ? local.env.slice() : [];
      if (local !== undefined) lifted = local.bodyId;
      const enough = e.args.length >= env.length;
      const from = enough ? e.args.length - env.length : 0;
      const passed =
        enough &&
        env.every((n, i) => {
          const a: Ref<Expr> = e.args[from + (i as usize)]!;
          return a.kind === "ident" && a.name === n && a.start === callee.start;
        });
      if (lifted !== undefined && env.length > 0 && !passed) {
        let args: Expr[] = e.args.slice();
        for (const n of env)
          args.push({
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: n,
            start: callee.start,
            end: callee.end,
          });
        const tb = this.ctx.tables();
        const made = tb.rewrites.replace(e, withArgs(e, args));
        if (made.kind === "call") return this.calls().calleeFound(made, lifted);
      }
    }
    if (lifted === undefined) {
      const target = this.calls().genericTarget(callee, receiver);
      if (target !== undefined) lifted = target.bodyId;
    }
    if (
      callee.kind === "ident" &&
      lifted === undefined &&
      this.ctx.lookup(callee.name, undefined) !== undefined
    )
      return this.calls().closureCall(e, callee);
    // A field holding a stored callable, `this.onClick(e)`, when no method has that name.
    if (
      callee.kind === "member" &&
      receiver !== undefined &&
      (recv?.kind === "class" || recv?.kind === "object")
    ) {
      const stored = this.typing().field(
        receiver as ClassType | ObjectType,
        callee.name,
      );
      const storedType = stored === undefined ? undefined : stored.type;
      const method =
        recv.kind === "class" &&
        this.expecting().inheritedOf(
          receiver as ClassType,
          "methods",
          callee.name,
        ) !== undefined;
      const held =
        storedType === undefined
          ? undefined
          : this.expecting().heldBy(storedType);
      if (held !== undefined && !method && this.expecting().isCallable(held))
        return e.optional && this.receivers().linked(callee)
          ? this.coercion().optionalFieldCall(e, callee)
          : this.interop().callableCall(e, callee, held as DynType);
      // An optional one narrowed to present, after `if (o.onClick !== undefined)`.
      const optional =
        held !== undefined && !method ? recOf(this.typing(), held) : undefined;
      if (
        optional !== undefined &&
        optional.kind === "union" &&
        optional.members.some((m) => this.expecting().isCallable(m))
      )
        return this.coercion().optionalFieldCall(e, callee);
    }
    // One every member of a union holds alike is read as any shared field is, then called.
    if (
      callee.kind === "member" &&
      receiver !== undefined &&
      recv?.kind === "union" &&
      !e.optional &&
      !this.receivers().linked(callee)
    ) {
      const name = callee.name.clone();
      const alike = commonField(this.ctx.tables().typing, receiver, name);
      const held = this.expecting().heldBy(alike);
      if (held !== undefined && this.expecting().isCallable(held))
        return this.coercion().optionalFieldCall(e, callee);
    }
    if (callee.kind !== "ident" && callee.kind !== "member") {
      const given = this.value(callee);
      const held = this.expecting().heldBy(given)!;
      if (this.expecting().isCallable(held))
        return this.interop().callableCall(e, callee, held as DynType);
      if (typeof held !== "string" && this.typing().kindOf(held) === "closure")
        return this.calls().closureCall(e, callee, given);
    }
    // `Shape.Circle(1.5)` builds a variant from its payload.
    const named =
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      this.ctx.lookup(callee.object.name, undefined) === undefined
        ? this.ctx.enums().get(callee.object.name)
        : undefined;
    if (
      named !== undefined &&
      named.data !== undefined &&
      callee.kind === "member"
    ) {
      const ahead = this.receivers().expectedVariant(callee, named);
      if (ahead !== undefined) {
        for (let i: usize = 0; i < e.args.length; i++) {
          const fields = this.typing().rec(ahead).fields;
          if (i < fields.length) {
            const wanted = fields[i]!.type;
            this.expect(e.args[i]!, wanted);
          }
        }
      }
      let given: Type[] = [];
      for (const a of e.args) given.push(this.value(a));
      const v = this.receivers().variant(
        callee,
        named,
        false,
        [...given],
        cloneTypeNodes(e.typeArgs),
      );
      if (e.args.length !== this.typing().rec(v).fields.length) {
        const holds = this.typing().rec(v).fields.length;
        const key =
          holds === 1
            ? "expr.holdsOneValue"
            : e.args.length === 1
              ? "expr.holdsValuesOneGiven"
              : "expr.holdsValues";
        throw catalogued(
          "E0501",
          key,
          [this.typing().rec(v).name, `${holds}`, `${e.args.length}`],
          e.start,
          e.end,
        );
      }
      for (let i: usize = 0; i < e.args.length; i++) {
        const t = given[i]!;
        const held = this.typing().rec(v).fields[i]!.type;
        this.coerceAs(e.args[i]!, t, held, "expr.argumentNotHeld", [
          this.typing().rec(v).name,
        ]);
      }
      this.ctx.types().set(callee, v);
      return { type: v, what: `'${this.typing().rec(v).name}'` };
    }
    // `ptrOf(r)` and `mutPtrOf(m)`: a raw pointer to what a reference, or a place, holds. Making
    // one is safe; the borrow lasts only for the call.
    if (
      callee.kind === "ident" &&
      (callee.name === "ptrOf" || callee.name === "mutPtrOf") &&
      !this.ctx.byName().has(callee.name)
    ) {
      const mutable = callee.name === "mutPtrOf";
      if (e.args.length !== 1)
        throw catalogued("E0504", "expr.oneArg", [callee.name], e.start, e.end);
      const a: Ref<Expr> = e.args[0]!;
      const t = this.value(a);
      // A type parameter may stand for a reference in one instance and a value in another, and
      // the two point at different things.
      if (typeof t !== "string" && this.typing().kindOf(t) === "param")
        throw unsupported(
          "unsupported.callsOnTypeParameterValues",
          { start: a.start, end: a.end },
          [callee.name],
        );
      if (isRefType(this.typing(), t)) {
        if (mutable && !this.typing().rec(t).mutable)
          throw catalogued("E1006", "expr.mutPtrOfMut", [], a.start, a.end);
        const pointee = this.typing().rec(t).to;
        return {
          type: this.ctx.tables().typing.pointerType(pointee, mutable),
          what: `'${callee.name}'`,
        };
      }
      if (!this.place(a))
        throw catalogued(
          "E1006",
          "expr.pointerPlace",
          [callee.name],
          a.start,
          a.end,
        );
      if (mutable) this.changeable(a, "point mutably at");
      const lent = this.ctx.tables().typing.refType(t, mutable);
      let isHalfIndex = false;
      if (a.kind === "index") {
        const obj = this.ctx.held().types.get(a.object);
        const held =
          obj !== undefined && isRefType(this.typing(), obj)
            ? this.typing().rec(obj).to
            : obj;
        isHalfIndex =
          held !== undefined &&
          this.ctx.tables().typing.typedName(this.typing().unfold(held)) ===
            "Float16Array";
      }
      if (isHalfIndex) this.ctx.coercions().set(a, lent);
      else this.coerce(a, t, lent, "");
      return {
        type: this.ctx.tables().typing.pointerType(t, mutable),
        what: `'${callee.name}'`,
      };
    }
    // `dataPtr(arr)` and `mutDataPtr(arr)`: a raw pointer to an array's backing buffer, even when
    // its length is zero, so an uninitialized buffer can be filled before `assumeInitialized`.
    if (
      callee.kind === "ident" &&
      (callee.name === "dataPtr" || callee.name === "mutDataPtr") &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has(`const ${callee.name}`)
    ) {
      const mutable = callee.name === "mutDataPtr";
      if (e.typeArgs.length > 0)
        throw catalogued(
          "E0504",
          "expr.noTypeArgs",
          [callee.name],
          e.start,
          e.end,
        );
      if (e.args.length !== 1)
        throw catalogued("E0504", "expr.oneArg", [callee.name], e.start, e.end);
      const a: Ref<Expr> = e.args[0]!;
      const held = this.value(a);
      if (isRefType(this.typing(), held)) {
        if (mutable && !this.typing().rec(held).mutable)
          throw catalogued("E1006", "expr.dataPtrNeedsMut", [], a.start, a.end);
        const inner = this.typing().unfold(this.typing().rec(held).to);
        const rec = recOf(this.typing(), inner);
        if (rec?.kind !== "array")
          throw catalogued(
            "E1006",
            "expr.dataPtrNeedsArray",
            [callee.name, this.typing().show(held)],
            a.start,
            a.end,
          );
        if (this.ctx.tables().typing.typedName(inner) === "Float16Array")
          throw catalogued(
            "E1006",
            "expr.dataPtrFloat16",
            [callee.name],
            a.start,
            a.end,
          );
        if (soaElementClass(this.typing(), inner) !== undefined)
          throw catalogued(
            "E1006",
            "expr.soaDataPtr",
            [callee.name, this.typing().show(held)],
            a.start,
            a.end,
          );
        return {
          type: this.ctx.tables().typing.pointerType(rec.element, mutable),
          what: `'${callee.name}'`,
        };
      }
      const inner = this.typing().unfold(held);
      const rec = recOf(this.typing(), inner);
      if (rec?.kind !== "array")
        throw catalogued(
          "E1006",
          "expr.dataPtrNeedsArray",
          [callee.name, this.typing().show(held)],
          a.start,
          a.end,
        );
      if (this.ctx.tables().typing.typedName(inner) === "Float16Array")
        throw catalogued(
          "E1006",
          "expr.dataPtrFloat16",
          [callee.name],
          a.start,
          a.end,
        );
      if (soaElementClass(this.typing(), inner) !== undefined)
        throw catalogued(
          "E1006",
          "expr.soaDataPtr",
          [callee.name, this.typing().show(held)],
          a.start,
          a.end,
        );
      if (!this.place(a))
        throw catalogued(
          "E1006",
          "expr.dataPtrPlace",
          [callee.name],
          a.start,
          a.end,
        );
      if (mutable) this.changeable(a, "point mutably at");
      const lent = this.ctx.tables().typing.refType(held, mutable);
      this.coerce(a, held, lent, "");
      return {
        type: this.ctx.tables().typing.pointerType(rec.element, mutable),
        what: `'${callee.name}'`,
      };
    }
    // std's `blackBox` lends its parameter at its address, as `ptrOf` would, for the opaque call
    // that hides it from the optimizer. Its type may be a type parameter: each instance lends a
    // reference as itself and a value from its slot.
    if (
      callee.kind === "ident" &&
      callee.name === "__blackBoxAddress" &&
      e.start >= STD_BASE &&
      e.args.length === 1
    ) {
      const a: Ref<Expr> = e.args[0]!;
      const t = this.value(a);
      if (!isRefType(this.typing(), t)) {
        const lent = this.ctx.tables().typing.refType(t, false);
        this.coerce(a, t, lent, "");
      }
      return {
        type: this.ctx.tables().typing.pointerType("u8", false),
        what: "'blackBox'",
      };
    }
    // std's `__fnId(f)`: the u64 identity of a closure or stored callable, readable only by std.
    if (
      callee.kind === "ident" &&
      callee.name === "__fnId" &&
      (e.start >= STD_BASE ||
        stdModuleAt(this.ctx.tables().files, e.start) !== undefined) &&
      e.args.length === 1
    ) {
      const a: Ref<Expr> = e.args[0]!;
      const t = this.value(a);
      if (!isRefType(this.typing(), t)) {
        const lent = this.ctx.tables().typing.refType(t, false);
        this.coerce(a, t, lent, "");
      }
      return {
        type: "u64",
        what: "'__fnId'",
      };
    }
    // The literal classes a program's JSX writes, checked against the stylesheet fish.toml names.
    if (
      callee.kind === "ident" &&
      (callee.name === "__htmlOf" || callee.name === "__htmlClass") &&
      e.start < STD_BASE &&
      this.ctx.tables().css !== undefined &&
      stdModuleAt(this.ctx.tables().files, e.start) === undefined
    )
      this.calls().cssChecked(cloneExpr(e));
    // `Html.stylesheet()`'s text, shaken to those classes while compiling.
    if (
      callee.kind === "ident" &&
      callee.name === "__htmlStylesheet" &&
      e.start >= STD_BASE &&
      e.args.length === 0
    )
      return { type: "string", what: "'__htmlStylesheet'" };
    // `spawn(p)`: the future runs as a task of its own, on any thread, and its handle awaits it.
    // The std library's code calls the built-ins, whatever a program names its own functions.
    const inStd = e.start >= STD_BASE;
    // `spawnBlocking(f)` is `spawn(async () => f())` with the task polled on the blocking pool, so
    // f may block or compute for long without holding up the async workers. An `f` that is neither
    // an arrow nor a name is made here, on the caller's thread, as `f |> spawn(async () => %())`.
    if (
      callee.kind === "ident" &&
      callee.name === "spawnBlocking" &&
      (!this.ctx.byName().has("spawnBlocking") || inStd)
    ) {
      if (!this.ctx.st.async)
        throw catalogued(
          "E0301",
          "expr.spawnBlockingAsync",
          [],
          callee.start,
          callee.end,
        );
      if (e.args.length !== 1)
        throw catalogued("E0305", "expr.spawnBlockingArgs", [], e.start, e.end);
      const f: Ref<Expr> = e.args[0]!;
      if (f.kind === "arrow" && f.async)
        throw catalogued("E0305", "expr.spawnBlockingSync", [], f.start, f.end);
      if (f.kind === "arrow" && f.params.length > 0)
        throw catalogued(
          "E0305",
          "expr.spawnBlockingParams",
          [],
          f.start,
          f.end,
        );
      const made = f.kind !== "arrow" && f.kind !== "ident";
      const fn: Expr = made
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "topic",
            start: f.start,
            end: f.end,
          }
        : cloneExpr(f);
      const run: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: fn,
        typeArgs: [],
        args: [],
        optional: false,
        start: f.start,
        end: f.end,
      };
      if (f.kind !== "arrow") this.ctx.tables().blockingRuns.addId(run.id);
      this.ctx.tables().blockingTasks.add(f.start);
      const arrow: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "arrow",
        move: false,
        async: true,
        typeParams: [],
        params: [],
        returnType: undefined,
        body: run,
        start: f.start,
        end: f.end,
      };
      const task: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: cloneExpr(arrow),
        typeArgs: [],
        args: [],
        optional: false,
        start: f.start,
        end: f.end,
      };
      const spawned: Expr = made
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "pipe",
            value: cloneExpr(f),
            body: task,
            start: f.start,
            end: f.end,
          }
        : arrow;
      const blocking: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "blocking spawn",
        start: callee.start,
        end: callee.end,
      };
      const later = this.ctx.tables();
      const replaced = later.rewrites.replace(e, {
        ...e,
        callee: blocking,
        args: [spawned],
      });
      return this.receivers().callMade(replaced);
    }
    // std's `timer spawn` is `spawn` with the task's first poll run at once; `blocking spawn` is
    // what `spawnBlocking` becomes.
    const spawning =
      callee.kind === "ident" && callee.name === "blocking spawn"
        ? "spawnBlocking"
        : "spawn";
    if (
      callee.kind === "ident" &&
      ((callee.name === "spawn" &&
        (!this.ctx.byName().has("spawn") || inStd)) ||
        (callee.name === "timer spawn" && inStd) ||
        callee.name === "blocking spawn")
    ) {
      // std may spawn from sync code too: WebSocket's constructor starts its connection's task.
      if (
        !this.ctx.st.async &&
        !(spawning === "spawn" && (this.ctx.library() || inStd))
      )
        throw catalogued(
          "E0301",
          "expr.spawnAsync",
          [],
          callee.start,
          callee.end,
        );
      if (e.args.length !== 1)
        throw catalogued("E0305", "expr.spawnArgs", [], e.start, e.end);
      // `spawn(async () => ...)` runs the arrow's body as the task: its call is what is spawned.
      const given: Ref<Expr> = e.args[0]!;
      if (given.kind === "arrow" && given.async && given.params.length === 0) {
        const run: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "call",
          callee: cloneExpr(given),
          typeArgs: [],
          args: [],
          optional: false,
          start: given.start,
          end: given.end,
        };
        const then = this.ctx.tables();
        const made = then.rewrites.replace(e, { ...e, args: [run] });
        if (made.kind === "call") return this.interop().spawnOf(made, spawning);
      }
      return this.interop().spawnOf(e, spawning);
    }
    if (
      callee.kind === "ident" &&
      callee.name === "taskGroup" &&
      !this.ctx.byName().has("taskGroup") &&
      this.ctx.lookup("taskGroup", undefined) === undefined
    )
      return this.interop().taskGroup(e);
    // The group a `taskGroup` call hands its closure.
    if (callee.kind === "ident" && callee.name === "task group") {
      if (e.args.length === 1) {
        this.expect(e.args[0]!, "i64");
        const n = this.value(e.args[0]!);
        this.coerceAs(e.args[0]!, n, "i64", "expr.maxConcurrentI64", []);
      }
      return {
        type: this.ctx.tables().typing.blockType("TaskGroup"),
        what: "'taskGroup'",
      };
    }
    if (
      callee.kind === "ident" &&
      callee.name === "select" &&
      !this.ctx.byName().has("select") &&
      this.ctx.lookup("select", undefined) === undefined
    )
      return this.interop().select(e);
    // `sleep(ms)`: a future done once that many milliseconds have passed, holding no thread.
    if (
      callee.kind === "ident" &&
      callee.name === "sleep" &&
      (!this.ctx.byName().has("sleep") || inStd)
    ) {
      if (e.args.length !== 1 && e.args.length !== 2)
        throw catalogued("E0504", "expr.sleepArgs", [], e.start, e.end);
      this.expect(e.args[0]!, "i64");
      const t = this.value(e.args[0]!);
      this.coerceAs(e.args[0]!, t, "i64", "expr.sleepMillis", []);
      if (e.args.length === 1) return { type: SLEEP, what: "'sleep'" };
      this.interop().signalArgument(e.args[1]!, "'sleep'");
      const abort = this.interop().abortError();
      return {
        type: this.ctx.tables().typing.leafFuture("sleep", "void", abort, true),
        what: "'sleep'",
      };
    }
    // `fileRead(path)` and `fileWrite(path, bytes)`: the futures std:fs/promises is written over,
    // each a job on the runtime's blocking pool.
    if (
      callee.kind === "ident" &&
      (callee.name === "fileRead" || callee.name === "fileWrite") &&
      (inStd || stdModuleAt(this.ctx.tables().files, e.start) !== undefined)
    ) {
      const reading = callee.name === "fileRead";
      if (e.args.length !== (reading ? 1 : 2))
        throw catalogued(
          "E0504",
          reading ? "expr.takesPath" : "expr.takesPathAndBytes",
          [callee.name],
          e.start,
          e.end,
        );
      const path = this.value(e.args[0]!);
      this.coerceAs(e.args[0]!, path, "string", "expr.pathString", []);
      if (!reading) {
        const bytes = this.value(e.args[1]!);
        const wanted = this.ctx.tables().typing.arrayType("u8");
        this.coerceAs(e.args[1]!, bytes, wanted, "expr.bytesU8", []);
      }
      this.ctx.tables().fileCalls.addId(e.id);
      const io = this.interop().ioError();
      return {
        type: this.ctx
          .tables()
          .typing.leafFuture(reading ? "readFile" : "writeFile", "void", io),
        what: `'${callee.name}'`,
      };
    }
    // The blocking calls std:fs is written over, as `fileReadSync(path)`, run on the calling
    // thread.
    const sync =
      callee.kind === "ident" &&
      (inStd || stdModuleAt(this.ctx.tables().files, e.start) !== undefined)
        ? syncFileSignatures(this.ctx.tables().typing)[callee.name]
        : undefined;
    if (sync !== undefined) {
      const params = sync[0];
      const returns = sync[1];
      const throws = sync[2];
      const name = callee.kind === "ident" ? callee.name : "";
      if (e.args.length !== params.length)
        throw catalogued(
          "E0504",
          params.length === 1 ? "expr.oneArg" : "expr.takesArgs",
          [name, `${params.length}`],
          e.start,
          e.end,
        );
      for (let i: usize = 0; i < e.args.length; i++) {
        const t = this.value(e.args[i]!);
        this.coerceAs(
          e.args[i]!,
          t,
          params[i]!,
          "expr.argumentNotAssignable",
          [],
        );
      }
      if (throws) {
        const error = this.interop().ioError();
        this.ctx.raise(e, error, `'${name}'`);
      }
      this.ctx.tables().syncFileCalls.setId(e.id, name);
      return { type: returns, what: `'${name}'` };
    }
    // The std's timers: `timerSet(callback, ms, kind, loop)` hands a callable to the runtime,
    // starting the timer task `loop` once; `timerNext()` waits for the next one due, and
    // `timerClear(id)` drops one.
    if (
      callee.kind === "ident" &&
      (inStd || this.ctx.view().timerSets.has(e)) &&
      (callee.name === "timerSet" ||
        callee.name === "timerNext" ||
        callee.name === "timerClear")
    ) {
      this.ctx
        .tables()
        .timerCalls.setId(
          e.id,
          callee.name === "timerNext"
            ? "timerNext"
            : callee.name === "timerClear"
              ? "timerClear"
              : "timerSet",
        );
      const callback = this.ctx.tables().typing.timerCallback();
      if (callee.name === "timerNext")
        return {
          type: this.ctx.tables().typing.leafFuture("timerNext", callback),
          what: "'timerNext'",
        };
      if (callee.name === "timerClear") {
        this.builtins().coerceValue(e.args[0]!, "i64", "expr.timerId");
        return { type: "void", what: "'timerClear'" };
      }
      this.expect(e.args[0]!, callback);
      this.builtins().coerceValue(e.args[0]!, callback, "expr.timerRunsAsync");
      const delay = this.value(e.args[1]!);
      this.coerceAs(e.args[1]!, delay, "i64", "expr.delayMillis", []);
      this.builtins().coerceValue(e.args[2]!, "i64", "expr.timerKind");
      this.value(e.args[3]!);
      return { type: "i64", what: "'timerSet'" };
    }
    // std's `exitHookSet(listener, before)`: the runtime keeps a `process.on("exit")` or
    // "beforeExit" listener, owning what it captures, until it runs at a normal exit.
    if (
      callee.kind === "ident" &&
      callee.name === "exitHookSet" &&
      (inStd || stdModuleAt(this.ctx.tables().files, e.start) === "std:process")
    ) {
      if (e.args.length !== 2)
        throw new CompileError(
          "E0504",
          "'exitHookSet' takes the listener and whether it runs before exit",
          e.start,
          e.end,
        );
      const fn = this.ctx
        .tables()
        .typing.functionType(["code"], ["i64"], "void");
      const listener = this.ctx.tables().typing.callableType(fn);
      this.expect(e.args[0]!, listener);
      this.builtins().coerceValue(
        e.args[0]!,
        listener,
        "an exit listener takes the exit code",
      );
      this.builtins().coerceValue(
        e.args[1]!,
        "boolean",
        "whether the listener runs before exit is a 'boolean'",
      );
      this.ctx.tables().exitHooks.addId(e.id);
      return { type: "void", what: "'exitHookSet'" };
    }
    if (
      callee.kind === "ident" &&
      callee.name === "jsEvaluate" &&
      stdModuleAt(this.ctx.tables().files, e.start) === "std:engine"
    ) {
      this.builtins().coerceValue(
        e.args[0]!,
        "string",
        "expr.jsEvaluateSource",
      );
      this.ctx.tables().jsEvaluations.addId(e.id);
      return {
        type: this.ctx.tables().typing.blockType("JsValue"),
        what: "'jsEvaluate'",
      };
    }
    // `yieldNow()`: a future that is pending once, letting other tasks run.
    if (
      callee.kind === "ident" &&
      callee.name === "yieldNow" &&
      (!this.ctx.byName().has("yieldNow") || inStd)
    ) {
      if (e.args.length > 0)
        throw catalogued("E0504", "expr.yieldNowArgs", [], e.start, e.end);
      return { type: YIELD_NOW, what: "'yieldNow'" };
    }
    // `cString(s)`: a pointer to a NUL-terminated copy of `s` for C, which the enclosing block
    // owns and frees when it ends. In an async function or a generator the statement owns it
    // instead, freeing it before the statement pauses, so only a C call may be given it there.
    if (
      callee.kind === "ident" &&
      callee.name === "cString" &&
      !this.ctx.byName().has("cString")
    ) {
      if (e.args.length !== 1)
        throw catalogued("E1006", "expr.cStringArgs", [], e.start, e.end);
      if (
        (this.ctx.st.generator || this.ctx.st.async) &&
        !this.ctx.st.cArgs.has(e)
      )
        throw catalogued("E1006", "expr.cStringPauses", [], e.start, e.end);
      const t = this.value(e.args[0]!);
      this.coerceAs(e.args[0]!, t, "string", "expr.cStringArg", []);
      return {
        type: this.ctx.tables().typing.pointerType("u8", false),
        what: "'cString'",
      };
    }
    // `copyFrom(p, n)`: an array of its own holding a copy of the `n` elements at `p`. `viewFrom(p,
    // n)`: those elements read where they are, as an array borrowed for as long as the variable
    // holding `p`, which nothing frees.
    if (
      callee.kind === "ident" &&
      (callee.name === "copyFrom" || callee.name === "viewFrom") &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name)
    ) {
      const name = callee.name;
      this.expecting().needsUnsafe(
        `'${name}'`,
        { start: callee.start, end: callee.end },
        "the compiler can't check that the pointer points at that many elements",
      );
      if (e.args.length !== 2)
        throw catalogued("E1006", "expr.viewArgs", [name], e.start, e.end);
      const pointer: Ref<Expr> = e.args[0]!;
      const count: Ref<Expr> = e.args[1]!;
      const p = this.value(pointer);
      if (kindOf(this.typing(), p) !== "pointer")
        throw catalogued(
          "E1006",
          "expr.viewPointer",
          [name, this.ctx.typing().show(p)],
          pointer.start,
          pointer.end,
        );
      const element = this.ctx.typing().rec(p as PointerType).to;
      const r = recOf(this.typing(), element);
      const laidOut =
        isNumeric(element) ||
        element === "boolean" ||
        r?.kind === "pointer" ||
        (r?.kind === "class" && r.c === true);
      if (!laidOut)
        throw catalogued(
          "E1006",
          "expr.viewElement",
          [name, this.ctx.typing().show(element)],
          pointer.start,
          pointer.end,
        );
      const n = this.value(count);
      this.coerceAs(count, n, "usize", "expr.countUsize", [name]);
      const array = this.ctx.tables().typing.arrayType(element);
      if (name === "copyFrom") return { type: array, what: "'copyFrom'" };
      if (!this.place(pointer))
        throw catalogued(
          "E1006",
          "expr.viewFromPlace",
          [],
          pointer.start,
          pointer.end,
        );
      this.expecting().borrowsAt(e, [cloneExpr(pointer)]);
      return {
        type: this.ctx.tables().typing.refType(array, false),
        what: "'viewFrom'",
      };
    }
    // `fromCString(p)`: a new string from a C string's bytes, read up to its NUL.
    if (
      callee.kind === "ident" &&
      callee.name === "fromCString" &&
      !this.ctx.byName().has("fromCString")
    ) {
      this.expecting().needsUnsafe("'fromCString'", {
        start: callee.start,
        end: callee.end,
      });
      if (e.args.length !== 1)
        throw catalogued("E1006", "expr.fromCStringArgs", [], e.start, e.end);
      const want = this.ctx.tables().typing.pointerType("u8", false);
      const t = this.value(e.args[0]!);
      this.coerceAs(e.args[0]!, t, want, "expr.fromCStringArg", []);
      return { type: "string", what: "'fromCString'" };
    }
    // The time as an HTTP Date header gives it, for the std HTTP server alone.
    if (
      callee.kind === "ident" &&
      callee.name === "httpDate" &&
      e.start >= STD_BASE &&
      e.args.length === 0
    )
      return { type: "string", what: "'httpDate'" };
    // Removes serve's socket file once it stops listening.
    if (
      callee.kind === "ident" &&
      callee.name === "unixUnlink" &&
      e.start >= STD_BASE &&
      e.args.length === 1
    ) {
      this.value(e.args[0]!);
      return { type: "void", what: "'unixUnlink'" };
    }
    // A Map key's hash, for std's ConcurrentMap to pick a shard by and std:collections' hash tries.
    if (
      callee.kind === "ident" &&
      callee.name === "__keyHash" &&
      (e.start >= STD_BASE ||
        stdModuleAt(this.ctx.tables().files, e.start) !== undefined) &&
      e.args.length === 1
    ) {
      this.value(e.args[0]!);
      return { type: "u64", what: "'__keyHash'" };
    }
    // Whether a union of numbers holds a float, as 2 and 2.0 are equal: std's databases send each as
    // it is held.
    if (
      callee.kind === "ident" &&
      callee.name === "__holdsFloat" &&
      stdModuleAt(this.ctx.tables().files, e.start) !== undefined &&
      e.args.length === 1
    ) {
      this.value(e.args[0]!);
      return { type: "boolean", what: "'__holdsFloat'" };
    }
    // `===` that finds NaN equal to itself, for `includes` over objects.
    if (
      callee.kind === "ident" &&
      callee.name === "__sameValueZero" &&
      e.start >= STD_BASE &&
      e.args.length === 2
    ) {
      const equality = this.ctx.tables().rewrites.replace(e, {
        id: 0,
        kind: "binary",
        op: "===",
        left: cloneExpr(e.args[0]!),
        right: cloneExpr(e.args[1]!),
        start: e.start,
        end: e.end,
      });
      this.ctx.tables().sameZeros.addId(equality.id);
      return { type: this.value(equality), what: "'__sameValueZero'" };
    }
    // Milliseconds on a clock that only goes forward, for the std HTTP server's deadlines.
    if (
      callee.kind === "ident" &&
      callee.name === "nowMs" &&
      e.start >= STD_BASE &&
      e.args.length === 0
    )
      return { type: "i64", what: "'nowMs'" };
    // The signal the first SIGINT or SIGTERM aborts, for std:process's 'shutdown' and the HTTP server.
    if (
      callee.kind === "ident" &&
      callee.name === "shutdownSignal" &&
      (e.start >= STD_BASE ||
        stdModuleAt(this.ctx.tables().files, e.start) !== undefined) &&
      e.args.length === 0
    )
      return {
        type: this.ctx.tables().typing.blockType("AbortSignal"),
        what: "'shutdownSignal'",
      };
    // The signal a request budget of the std HTTP server's aborts when a limit goes over.
    if (
      callee.kind === "ident" &&
      callee.name === "__budgetSignal" &&
      e.start >= STD_BASE &&
      e.args.length === 1
    ) {
      this.value(e.args[0]!);
      return {
        type: this.ctx.tables().typing.blockType("AbortSignal"),
        what: "'__budgetSignal'",
      };
    }
    // The UTF-8 conversions behind the prelude's TextEncoder and TextDecoder, which only they call.
    if (
      callee.kind === "ident" &&
      (callee.name === "utf8Encode" || callee.name === "utf8Decode") &&
      this.ctx.st.owner !== undefined &&
      this.typing().rec(this.ctx.st.owner!).name ===
        (callee.name === "utf8Encode" ? "TextEncoder" : "TextDecoder")
    ) {
      this.value(e.args[0]!);
      const type: Type =
        callee.name === "utf8Encode"
          ? this.ctx.tables().typing.arrayType("u8")
          : "string";
      return { type, what: `'${callee.name}'` };
    }
    // `lazy(() => ...)` makes a top-level const; anywhere else, a value is simply computed in place.
    if (
      callee.kind === "ident" &&
      callee.name === "lazy" &&
      this.ctx.lookup("lazy", undefined) === undefined &&
      !this.ctx.byName().has("lazy") &&
      !this.ctx.byName().has("const lazy") &&
      !this.ctx.byName().has("lazy lazy")
    ) {
      throw catalogued("E0801", "expr.lazyTopLevel", [], e.start, e.end);
    }
    // Global bit intrinsics (`clz`, `ctz`, `popcount`, `bswap`, `rotl`, `rotr`) when not shadowed.
    if (callee.kind === "ident") {
      const canonical = bitShortIntrinsic(callee.name);
      if (
        canonical !== undefined &&
        this.ctx.lookup(callee.name, undefined) === undefined &&
        !this.ctx.classes().has(callee.name) &&
        !this.ctx.byName().has(callee.name) &&
        !this.ctx.byName().has(`const ${callee.name}`) &&
        !this.ctx.enums().has(callee.name)
      ) {
        if (e.optional)
          throw catalogued(
            "E0505",
            "expr.alwaysThere",
            [callee.name],
            e.start,
            e.end,
          );
        if (e.typeArgs.length > 0)
          throw catalogued(
            "E0106",
            "expr.bitTypeArgs",
            [callee.name],
            e.start,
            e.end,
          );
        const type = this.calls().bitCall(
          e.args,
          canonical,
          { start: e.start, end: e.end },
          callee.name,
        );
        this.ctx.tables().bitCalls.setId(e.id, canonical);
        return { type, what: `'${callee.name}'` };
      }
      if (
        (callee.name === "likely" ||
          callee.name === "unlikely" ||
          callee.name === "assume") &&
        this.ctx.lookup(callee.name, undefined) === undefined &&
        !this.ctx.classes().has(callee.name) &&
        !this.ctx.byName().has(callee.name) &&
        !this.ctx.byName().has(`const ${callee.name}`) &&
        !this.ctx.enums().has(callee.name)
      )
        return this.calls().hintCall(e, callee.name);
      if (
        callee.name === "invariant" &&
        this.ctx.lookup(callee.name, undefined) === undefined &&
        !this.ctx.classes().has(callee.name) &&
        !this.ctx.byName().has(callee.name) &&
        !this.ctx.byName().has(`const ${callee.name}`) &&
        !this.ctx.enums().has(callee.name)
      )
        return this.calls().invariantCall(e);
      if (
        callee.name === "old" &&
        this.ctx.lookup(callee.name, undefined) === undefined &&
        !this.ctx.classes().has(callee.name) &&
        !this.ctx.byName().has(callee.name) &&
        !this.ctx.byName().has(`const ${callee.name}`) &&
        !this.ctx.enums().has(callee.name)
      )
        return this.calls().oldCall(e);
    }
    // `sizeOf<T>()` and `alignOf<T>()`: T's size and alignment in bytes as laid out, which codegen
    // bakes in. The type measured is kept as the callee's, where codegen and comptime read it.
    if (
      callee.kind === "ident" &&
      (callee.name === "sizeOf" || callee.name === "alignOf") &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has(`const ${callee.name}`)
    ) {
      if (e.typeArgs.length !== 1 || e.args.length > 0)
        throw catalogued(
          "E0504",
          "expr.measureArgs",
          [callee.name],
          e.start,
          e.end,
        );
      const measured = this.ctx.resolveType(e.typeArgs[0]!);
      if (kindOf(this.typing(), measured) === "interface")
        throw catalogued(
          "E0504",
          callee.name === "sizeOf"
            ? "expr.interfaceNoSize"
            : "expr.interfaceNoAlignment",
          [this.ctx.typing().show(measured)],
          e.typeArgs[0]!.start,
          e.typeArgs[0]!.end,
        );
      this.ctx.types().set(callee, measured);
      return { type: "usize", what: `'${callee.name}'` };
    }
    // `nullPtr<T>()`: a pointer to nothing, which may be used as either kind.
    if (
      callee.kind === "ident" &&
      callee.name === "nullPtr" &&
      !this.ctx.byName().has("nullPtr")
    ) {
      this.expecting().needsUnsafe("'nullPtr'", {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length !== 1 || e.args.length > 0)
        throw catalogued("E1006", "expr.nullPtrArgs", [], e.start, e.end);
      const pointee = this.ctx.resolveType(e.typeArgs[0]!);
      return {
        type: this.ctx.tables().typing.pointerType(pointee, true),
        what: "'nullPtr'",
      };
    }
    // `uninitialized<T>()`: an uninitialized plain-data value inside `unsafe`, lowered to LLVM
    // `undef` so a buffer or `@c` struct can be filled without zeroing it first.
    if (
      callee.kind === "ident" &&
      callee.name === "uninitialized" &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has("const uninitialized")
    ) {
      this.expecting().needsUnsafe("'uninitialized'", {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length !== 1 || e.args.length > 0)
        throw catalogued("E1006", "expr.uninitializedArgs", [], e.start, e.end);
      const target = this.ctx.resolveType(e.typeArgs[0]!);
      if (!isUninitPod(this.typing(), target))
        throw catalogued(
          "E1006",
          "expr.uninitializedNotPod",
          ["uninitialized", this.typing().show(target)],
          e.typeArgs[0]!.start,
          e.typeArgs[0]!.end,
        );
      return { type: target, what: "'uninitialized'" };
    }
    // `uninitializedArray<T>(capacity)`: an array with `capacity` uninitialized slots and
    // `length = 0`, allocated without zeroing, for plain-data element types inside `unsafe`.
    if (
      callee.kind === "ident" &&
      callee.name === "uninitializedArray" &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has("const uninitializedArray")
    ) {
      this.expecting().needsUnsafe("'uninitializedArray'", {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length !== 1)
        throw catalogued(
          "E1006",
          "expr.uninitializedArrayArgs",
          [],
          e.start,
          e.end,
        );
      if (e.args.length !== 1)
        throw catalogued(
          "E0504",
          "expr.oneArg",
          ["uninitializedArray"],
          e.start,
          e.end,
        );
      const elem = this.ctx.resolveType(e.typeArgs[0]!);
      if (!isUninitPod(this.typing(), elem))
        throw catalogued(
          "E1006",
          "expr.uninitializedNotPod",
          ["uninitializedArray", this.typing().show(elem)],
          e.typeArgs[0]!.start,
          e.typeArgs[0]!.end,
        );
      const capArg: Ref<Expr> = e.args[0]!;
      this.expect(capArg, "i64");
      const capType = this.value(capArg);
      this.coerceAs(capArg, capType, "i64", "expr.argumentNotAssignable", []);
      return {
        type: this.ctx.tables().typing.arrayType(elem),
        what: "'uninitializedArray'",
      };
    }
    // `assumeInitialized(arr, count)`: marks the first `count` elements of a mutable plain-data
    // array initialized after checking `0 <= count <= capacity`, inside `unsafe`.
    if (
      callee.kind === "ident" &&
      callee.name === "assumeInitialized" &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has("const assumeInitialized")
    ) {
      this.expecting().needsUnsafe("'assumeInitialized'", {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length > 1)
        throw catalogued(
          "E0504",
          "expr.assumeInitializedTypeArgs",
          [],
          e.start,
          e.end,
        );
      if (e.args.length !== 2)
        throw catalogued(
          "E0504",
          "expr.takesArgs",
          ["assumeInitialized", "2"],
          e.start,
          e.end,
        );
      const givenType =
        e.typeArgs.length === 1
          ? this.ctx.resolveType(e.typeArgs[0]!)
          : undefined;
      const aArg: Ref<Expr> = e.args[0]!;
      const aHeld = this.value(aArg);
      let arrType: ArrayType;
      if (isRefType(this.typing(), aHeld)) {
        if (!this.typing().rec(aHeld).mutable)
          throw catalogued(
            "E1006",
            "expr.assumeInitializedNeedsMut",
            [],
            aArg.start,
            aArg.end,
          );
        const inner = this.typing().unfold(this.typing().rec(aHeld).to);
        if (recOf(this.typing(), inner)?.kind !== "array")
          throw catalogued(
            "E1006",
            "expr.assumeInitializedNeedsArray",
            [this.typing().show(aHeld)],
            aArg.start,
            aArg.end,
          );
        arrType = inner as ArrayType;
      } else {
        const inner = this.typing().unfold(aHeld);
        if (recOf(this.typing(), inner)?.kind !== "array")
          throw catalogued(
            "E1006",
            "expr.assumeInitializedNeedsArray",
            [this.typing().show(aHeld)],
            aArg.start,
            aArg.end,
          );
        if (!this.place(aArg))
          throw catalogued(
            "E1006",
            "expr.assumeInitializedNeedsMut",
            [],
            aArg.start,
            aArg.end,
          );
        this.changeable(aArg, "mark elements initialized in");
        const lent = this.ctx.tables().typing.refType(aHeld, true);
        this.coerce(aArg, aHeld, lent, "");
        arrType = inner as ArrayType;
      }
      const elem = this.typing().rec(arrType).element;
      if (
        givenType !== undefined &&
        this.typing().unfold(givenType) !== this.typing().unfold(elem)
      )
        throw catalogued(
          "E0504",
          "expr.volatileTypeMismatch",
          [
            "assumeInitialized",
            this.typing().show(givenType),
            this.typing().show(arrType),
          ],
          aArg.start,
          aArg.end,
        );
      if (!isUninitPod(this.typing(), elem))
        throw catalogued(
          "E1006",
          "expr.uninitializedNotPod",
          ["assumeInitialized", this.typing().show(elem)],
          aArg.start,
          aArg.end,
        );
      const nArg: Ref<Expr> = e.args[1]!;
      this.expect(nArg, "i64");
      const nType = this.value(nArg);
      this.coerceAs(nArg, nType, "i64", "expr.argumentNotAssignable", []);
      return { type: "void", what: "'assumeInitialized'" };
    }
    // `volatileRead(p)` and `volatileWrite(p, v)`: volatile loads and stores through raw
    // pointers, never merged or removed by the optimizer, for signal handlers and shared memory.
    if (
      callee.kind === "ident" &&
      (callee.name === "volatileRead" || callee.name === "volatileWrite") &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has(`const ${callee.name}`)
    ) {
      const reads = callee.name === "volatileRead";
      this.expecting().needsUnsafe(`'${callee.name}'`, {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length > 1)
        throw catalogued(
          "E0504",
          "expr.volatileTypeArgs",
          [callee.name],
          e.start,
          e.end,
        );
      if (reads ? e.args.length !== 1 : e.args.length !== 2)
        throw catalogued(
          "E0504",
          reads ? "expr.oneArg" : "expr.takesArgs",
          reads ? [callee.name] : [callee.name, "2"],
          e.start,
          e.end,
        );
      const givenType =
        e.typeArgs.length === 1
          ? this.ctx.resolveType(e.typeArgs[0]!)
          : undefined;
      const pArg: Ref<Expr> = e.args[0]!;
      const pHeld = this.value(pArg);
      const pRaw = isRefType(this.typing(), pHeld)
        ? this.typing().rec(pHeld).to
        : pHeld;
      const pType = this.typing().unfold(pRaw);
      const pRec = recOf(this.typing(), pType);
      if (pRec?.kind !== "pointer")
        throw catalogued(
          "E1006",
          "expr.volatileNeedsPtr",
          [callee.name, this.typing().show(pRaw)],
          pArg.start,
          pArg.end,
        );
      const ptr = pType as PointerType;
      if (isRefType(this.typing(), pHeld)) this.ctx.coercions().set(pArg, ptr);
      if (!reads && !pRec.mutable)
        throw catalogued(
          "E1006",
          "expr.pointerNeedsMut",
          [callee.name],
          pArg.start,
          pArg.end,
        );
      const { to } = pRec;
      if (
        givenType !== undefined &&
        this.typing().unfold(givenType) !== this.typing().unfold(to)
      )
        throw catalogued(
          "E0504",
          "expr.volatileTypeMismatch",
          [
            callee.name,
            this.typing().show(givenType),
            this.typing().show(pRaw),
          ],
          pArg.start,
          pArg.end,
        );
      const plain =
        isNumeric(to) ||
        to === "boolean" ||
        kindOf(this.typing(), to) === "pointer";
      if (!plain)
        throw unsupported("unsupported.rawReadsAndWrites", callee, [
          this.typing().show(to),
        ]);
      if (reads) return { type: to, what: "'volatileRead'" };
      const vArg: Ref<Expr> = e.args[1]!;
      this.expect(vArg, to);
      const vt = this.value(vArg);
      this.coerceAs(vArg, vt, to, "expr.argumentNotAssignable", []);
      return { type: "void", what: "'volatileWrite'" };
    }
    // `atomicFence(order?)`: a memory fence with the requested (or seq_cst) ordering.
    if (
      callee.kind === "ident" &&
      callee.name === "atomicFence" &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has(`const ${callee.name}`)
    ) {
      if (e.typeArgs.length > 0)
        throw catalogued(
          "E0504",
          "expr.atomicFenceTypeArgs",
          [],
          e.start,
          e.end,
        );
      if (e.args.length > 1)
        throw catalogued(
          "E0504",
          "expr.takesArgsOr",
          ["atomicFence", "0", "1"],
          e.start,
          e.end,
        );
      if (e.args.length === 1) {
        this.value(e.args[0]!);
        validateAtomicOrder(e.args[0]!, "atomicFence", "fence");
      }
      return { type: "void", what: "'atomicFence'" };
    }
    // Raw-memory atomic intrinsics (`atomicLoad`, `atomicStore`, `atomicSwap`, `atomicExchange`,
    // `atomicCompareExchange`, `atomicFetchAdd`/`Sub`/`And`/`Or`/`Xor`) on raw pointers inside
    // `unsafe`, with optional explicit memory orderings.
    if (
      callee.kind === "ident" &&
      RAW_ATOMIC_NAMES.has(callee.name) &&
      this.ctx.lookup(callee.name, undefined) === undefined &&
      !this.ctx.byName().has(callee.name) &&
      !this.ctx.byName().has(`const ${callee.name}`)
    ) {
      const name = callee.name;
      const isLoad = name === "atomicLoad";
      const isStore = name === "atomicStore";
      const isCas = name === "atomicCompareExchange";
      const isFetch = RAW_ATOMIC_FETCH.has(name);
      this.expecting().needsUnsafe(`'${name}'`, {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length > 1)
        throw catalogued(
          "E0504",
          "expr.volatileTypeArgs",
          [name],
          e.start,
          e.end,
        );
      const minArgs: usize = isLoad ? 1 : isCas ? 3 : 2;
      const maxArgs: usize = isCas ? 5 : minArgs + 1;
      if (e.args.length < minArgs || e.args.length > maxArgs)
        throw catalogued(
          "E0504",
          isCas ? "expr.takesRange" : "expr.takesArgsOr",
          [name, `${minArgs}`, `${maxArgs}`],
          e.start,
          e.end,
        );
      const givenType =
        e.typeArgs.length === 1
          ? this.ctx.resolveType(e.typeArgs[0]!)
          : undefined;
      const pArg: Ref<Expr> = e.args[0]!;
      const pHeld = this.value(pArg);
      const pRaw = isRefType(this.typing(), pHeld)
        ? this.typing().rec(pHeld).to
        : pHeld;
      const pType = this.typing().unfold(pRaw);
      const pRec = recOf(this.typing(), pType);
      if (pRec?.kind !== "pointer")
        throw catalogued(
          "E1006",
          "expr.atomicRawNeedsPtr",
          [name, this.typing().show(pRaw)],
          pArg.start,
          pArg.end,
        );
      const ptr = pType as PointerType;
      if (isRefType(this.typing(), pHeld)) this.ctx.coercions().set(pArg, ptr);
      if (!isLoad && !pRec.mutable)
        throw catalogued(
          "E1006",
          "expr.pointerNeedsMut",
          [name],
          pArg.start,
          pArg.end,
        );
      const { to } = pRec;
      if (
        givenType !== undefined &&
        this.typing().unfold(givenType) !== this.typing().unfold(to)
      )
        throw catalogued(
          "E0504",
          "expr.volatileTypeMismatch",
          [name, this.typing().show(givenType), this.typing().show(pRaw)],
          pArg.start,
          pArg.end,
        );
      const lowered = this.ctx.tables().typing.lower(to);
      if (lowered === "i128" || lowered === "u128")
        throw catalogued(
          "E1006",
          "expr.atomicRawWide",
          [name, this.typing().show(to)],
          pArg.start,
          pArg.end,
        );
      if (isFetch) {
        const bitwise =
          name === "atomicFetchAnd" ||
          name === "atomicFetchOr" ||
          name === "atomicFetchXor";
        if (!isInteger(lowered) && !(bitwise && lowered === "boolean"))
          throw catalogued(
            "E0504",
            bitwise
              ? "expr.atomicRawIntegerOrBoolean"
              : "expr.atomicRawInteger",
            [name, this.typing().show(to)],
            pArg.start,
            pArg.end,
          );
      } else if (
        !isInteger(lowered) &&
        lowered !== "boolean" &&
        kindOf(this.typing(), lowered) !== "pointer"
      ) {
        throw catalogued(
          "E0504",
          "expr.atomicRawKind",
          [name, this.typing().show(to)],
          pArg.start,
          pArg.end,
        );
      }
      for (let i: usize = 1; i < minArgs; i++) {
        const vArg: Ref<Expr> = e.args[i]!;
        this.expect(vArg, to);
        const vt = this.value(vArg);
        this.coerceAs(vArg, vt, to, "expr.argumentNotAssignable", []);
      }
      if (isCas) {
        let succ = "seq_cst";
        if (e.args.length >= 4) {
          const succArg: Ref<Expr> = e.args[3]!;
          this.value(succArg);
          succ = validateAtomicOrder(succArg, name, "rmw");
        }
        if (e.args.length === 5) {
          const failArg: Ref<Expr> = e.args[4]!;
          this.value(failArg);
          validateAtomicFailureOrder(failArg, name, succ);
        }
      } else if (e.args.length > minArgs) {
        const orderArg: Ref<Expr> = e.args[minArgs]!;
        this.value(orderArg);
        const mode: "load" | "store" | "rmw" = isLoad
          ? "load"
          : isStore
            ? "store"
            : "rmw";
        validateAtomicOrder(orderArg, name, mode);
      }
      return {
        type: isStore ? "void" : to,
        what: `'${name}'`,
      };
    }
    // `asm(template, opts?)` and `asm<T>(template, { out: "=r", ... })`: inline assembly inside
    // `unsafe`, lowered to LLVM inline asm.
    if (
      callee.kind === "ident" &&
      callee.name === "asm" &&
      this.ctx.lookup("asm", undefined) === undefined &&
      !this.ctx.byName().has("asm") &&
      !this.ctx.byName().has("const asm")
    ) {
      this.expecting().needsUnsafe("'asm'", {
        start: callee.start,
        end: callee.end,
      });
      if (e.typeArgs.length > 1)
        throw catalogued("E0504", "expr.asmTypeArgs", [], e.start, e.end);
      const retType =
        e.typeArgs.length === 1
          ? this.ctx.resolveType(e.typeArgs[0]!)
          : undefined;
      if (retType !== undefined) {
        const retLow = this.typing().unfold(retType);
        if (
          !(
            isNumeric(retLow) ||
            retLow === "boolean" ||
            kindOf(this.typing(), retLow) === "pointer"
          )
        )
          throw catalogued(
            "E1006",
            "expr.asmScalarType",
            ["return type", this.typing().show(retType)],
            e.typeArgs[0]!.start,
            e.typeArgs[0]!.end,
          );
      }
      if (retType !== undefined) {
        if (e.args.length !== 2)
          throw catalogued(
            "E0504",
            "expr.takesArgs",
            ["asm", "2"],
            e.start,
            e.end,
          );
      } else if (e.args.length < 1 || e.args.length > 2) {
        throw catalogued(
          "E0504",
          "expr.takesArgsOr",
          ["asm", "1", "2"],
          e.start,
          e.end,
        );
      }
      const tplArg: Ref<Expr> = e.args[0]!;
      if (tplArg.kind !== "string")
        throw catalogued(
          "E0504",
          "expr.asmTemplateLiteral",
          [],
          tplArg.start,
          tplArg.end,
        );
      const tpl = tplArg.value;
      let outCount: usize = 0;
      let inCount: usize = 0;
      let clobberCount: usize = 0;
      let sawOut = false;
      if (e.args.length === 2) {
        const opts: Ref<Expr> = e.args[1]!;
        if (opts.kind !== "object")
          throw catalogued(
            "E0504",
            "expr.asmOptionsObject",
            [],
            opts.start,
            opts.end,
          );
        let seen = new Set<string>();
        for (const prop of opts.props) {
          if (prop.kind !== "property" || typeof prop.key !== "string")
            throw catalogued(
              "E0504",
              "expr.asmOptionInvalid",
              [],
              prop.start,
              prop.end,
            );
          const key = prop.key;
          if (seen.has(key))
            throw catalogued(
              "E0504",
              "expr.asmOptionDuplicate",
              [key],
              prop.start,
              prop.end,
            );
          seen.add(key);
          const val: Ref<Expr> = prop.value;
          if (key === "out") {
            sawOut = true;
            if (retType !== undefined) {
              if (val.kind !== "string")
                throw catalogued(
                  "E0504",
                  "expr.asmDirectOutString",
                  [],
                  val.start,
                  val.end,
                );
              const bad = validateAsmConstraint(val.value, "retOut");
              if (bad !== undefined)
                throw catalogued(
                  "E0504",
                  "expr.asmConstraintInvalid",
                  ["output", val.value, bad],
                  val.start,
                  val.end,
                );
              outCount = 1;
            } else {
              if (val.kind !== "array")
                throw catalogued(
                  "E0504",
                  "expr.asmOutArray",
                  [],
                  val.start,
                  val.end,
                );
              for (const entry of val.elements) {
                if (
                  entry === undefined ||
                  entry.kind !== "array" ||
                  entry.elements.length !== 2 ||
                  entry.elements[0] === undefined ||
                  entry.elements[1] === undefined
                )
                  throw catalogued(
                    "E0504",
                    "expr.asmPair",
                    ["output", "target"],
                    entry !== undefined ? entry.start : val.start,
                    entry !== undefined ? entry.end : val.end,
                  );
                const cExpr: Ref<Expr> = entry.elements[0]!;
                const tExpr: Ref<Expr> = entry.elements[1]!;
                if (cExpr.kind !== "string")
                  throw catalogued(
                    "E0504",
                    "expr.asmConstraintLiteral",
                    ["output"],
                    cExpr.start,
                    cExpr.end,
                  );
                const bad = validateAsmConstraint(cExpr.value, "out");
                if (bad !== undefined)
                  throw catalogued(
                    "E0504",
                    "expr.asmConstraintInvalid",
                    ["output", cExpr.value, bad],
                    cExpr.start,
                    cExpr.end,
                  );
                const reads = cExpr.value.startsWith("+");
                const targetType = this.coercion().assignable(tExpr, reads);
                const targetLow = this.typing().unfold(targetType);
                if (
                  !(
                    isNumeric(targetLow) ||
                    targetLow === "boolean" ||
                    kindOf(this.typing(), targetLow) === "pointer"
                  )
                )
                  throw catalogued(
                    "E1006",
                    "expr.asmScalarType",
                    ["output", this.typing().show(targetType)],
                    tExpr.start,
                    tExpr.end,
                  );
                outCount++;
              }
            }
          } else if (key === "in") {
            if (val.kind !== "array")
              throw catalogued(
                "E0504",
                "expr.asmInArray",
                [],
                val.start,
                val.end,
              );
            for (const entry of val.elements) {
              if (
                entry === undefined ||
                entry.kind !== "array" ||
                entry.elements.length !== 2 ||
                entry.elements[0] === undefined ||
                entry.elements[1] === undefined
              )
                throw catalogued(
                  "E0504",
                  "expr.asmPair",
                  ["input", "value"],
                  entry !== undefined ? entry.start : val.start,
                  entry !== undefined ? entry.end : val.end,
                );
              const cExpr: Ref<Expr> = entry.elements[0]!;
              const vExpr: Ref<Expr> = entry.elements[1]!;
              if (cExpr.kind !== "string")
                throw catalogued(
                  "E0504",
                  "expr.asmConstraintLiteral",
                  ["input"],
                  cExpr.start,
                  cExpr.end,
                );
              const bad = validateAsmConstraint(cExpr.value, "in");
              if (bad !== undefined)
                throw catalogued(
                  "E0504",
                  "expr.asmConstraintInvalid",
                  ["input", cExpr.value, bad],
                  cExpr.start,
                  cExpr.end,
                );
              const held = this.value(vExpr);
              const raw = isRefType(this.typing(), held)
                ? this.typing().rec(held).to
                : held;
              const low = this.typing().unfold(raw);
              if (
                !(
                  isNumeric(low) ||
                  low === "boolean" ||
                  kindOf(this.typing(), low) === "pointer"
                )
              )
                throw catalogued(
                  "E1006",
                  "expr.asmScalarType",
                  ["input", this.typing().show(raw)],
                  vExpr.start,
                  vExpr.end,
                );
              if (isRefType(this.typing(), held))
                this.ctx.coercions().set(vExpr, raw);
              inCount++;
            }
          } else if (key === "clobbers") {
            if (val.kind !== "array")
              throw catalogued(
                "E0504",
                "expr.asmClobbersArray",
                [],
                val.start,
                val.end,
              );
            for (const entry of val.elements) {
              if (entry === undefined || entry.kind !== "string")
                throw catalogued(
                  "E0504",
                  "expr.asmClobbersArray",
                  [],
                  entry !== undefined ? entry.start : val.start,
                  entry !== undefined ? entry.end : val.end,
                );
              if (!validateAsmClobber(entry.value))
                throw catalogued(
                  "E0504",
                  "expr.asmClobberInvalid",
                  [entry.value],
                  entry.start,
                  entry.end,
                );
              clobberCount++;
            }
          } else if (key === "volatile") {
            if (val.kind !== "bool")
              throw catalogued(
                "E0504",
                "expr.asmVolatileBoolean",
                [],
                val.start,
                val.end,
              );
          } else {
            throw catalogued(
              "E0504",
              "expr.asmOptionUnknown",
              [key],
              prop.start,
              prop.end,
            );
          }
        }
      }
      if (retType !== undefined && !sawOut)
        throw catalogued(
          "E0504",
          "expr.asmDirectNeedsOut",
          [],
          e.start,
          e.end,
        );
      if (tpl.length === 0 && outCount === 0 && inCount === 0 && clobberCount === 0)
        throw catalogued(
          "E0504",
          "expr.asmTemplateEmpty",
          [],
          tplArg.start,
          tplArg.end,
        );
      const badOp = validateAsmTemplate(tpl, outCount + inCount);
      if (badOp !== undefined)
        throw catalogued(
          "E0504",
          "expr.asmTemplateOperand",
          [badOp, `${outCount + inCount}`],
          tplArg.start,
          tplArg.end,
        );
      return {
        type: retType !== undefined ? retType : "void",
        what: "'asm'",
      };
    }
    // `BigInt(x)`: an integer of any size as a bigint. A float is refused rather than checked
    // for a fraction while the program runs.
    if (
      callee.kind === "ident" &&
      callee.name === "BigInt" &&
      !this.ctx.byName().has("BigInt")
    ) {
      if (e.args.length !== 1)
        throw catalogued("E0504", "expr.bigIntArgs", [], e.start, e.end);
      const t = this.operand(e.args[0]!);
      if (t !== "bigint" && !isInteger(t))
        throw catalogued(
          "E0504",
          isFloat(t) ? "expr.bigIntFloat" : "expr.bigIntInteger",
          [this.typing().show(t)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      return { type: "bigint", what: "'BigInt'" };
    }
    // `Symbol(description?)`: a new unique symbol value.
    if (
      callee.kind === "ident" &&
      callee.name === "Symbol" &&
      this.ctx.lookup("Symbol", undefined) === undefined &&
      !this.ctx.classes().has("Symbol") &&
      !this.ctx.byName().has("Symbol") &&
      !this.ctx.byName().has("const Symbol")
    )
      return this.builtins().symbolNew(e);
    // `String(x)`: a string, number or boolean written as JavaScript writes it.
    if (
      callee.kind === "ident" &&
      callee.name === "String" &&
      (!this.ctx.byName().has("String") || inStd)
    ) {
      if (e.args.length !== 1)
        throw catalogued("E0504", "expr.stringArgs", [], e.start, e.end);
      const given = this.operand(e.args[0]!);
      if (given === "symbol") return { type: "string", what: "'String'" };
      if (this.operations().displays(given)) {
        const shown = this.operations().displayed(e.args[0]!, given);
        const made = this.ctx.tables().rewrites.replace(e, shown);
        return this.receivers().callMade(made);
      }
      this.operations().joined(e.args[0]!, given, "'String'");
      return { type: "string", what: "'String'" };
    }
    if (
      callee.kind === "ident" &&
      callee.name === "expectType" &&
      this.ctx.lookup("expectType", undefined) === undefined
    ) {
      const std = this.ctx
        .view()
        .arenas.bodyOf(this.ctx.byName().get("expectType"));
      if (std !== undefined && std.start >= STD_BASE)
        this.typeAsserted(e.typeArgs, e);
    }
    let foundId: BodyId | undefined = lifted;
    if (foundId === undefined && callee.kind === "ident") {
      const named = this.ctx
        .view()
        .arenas.bodyOf(this.ctx.byName().get(callee.name));
      if (named !== undefined) foundId = named.bodyId;
    } else if (foundId === undefined && callee.kind === "member") {
      const onUnion = this.receivers().unionCall(e, callee, receiver);
      if (onUnion !== undefined) return onUnion;
      foundId = this.receivers().method(callee, receiver).bodyId;
      const routed = this.interop().routeArgs(e, foundId);
      if (routed !== undefined) {
        const tb = this.ctx.tables();
        const made = tb.rewrites.replace(e, withArgs(e, routed));
        if (made.kind === "call")
          return this.calls().calleeFound(made, foundId);
      }
    }
    return this.calls().calleeFound(e, foundId);
  }

  // std's `expectType<T>()`: T must be the literal type `true`. Over `Equal<A, B>` the message names
  // the two types that differ.
  /** @throws {CompileError} */
  typeAsserted(this: Mut<this>, args: Ref<TypeNode[]>, at: Ref<Span>): void {
    if (args.length !== 1)
      throw catalogued("E0504", "expr.expectTypeArgs", [], at.start, at.end);
    const node: Ref<TypeNode> = args[0]!;
    const given = this.ctx.resolveType(node);
    if (given === this.ctx.tables().typing.literalType(true)) return;
    if (
      node.kind === "ref" &&
      node.name === "Equal" &&
      node.args.length === 2
    ) {
      const a = this.ctx.resolveType(node.args[0]!);
      const b = this.ctx.resolveType(node.args[1]!);
      throw catalogued(
        "E1121",
        "expr.expectTypeUnequal",
        [this.typing().show(a), this.typing().show(b)],
        node.start,
        node.end,
      );
    }
    throw catalogued(
      "E1121",
      "expr.expectTypeNotTrue",
      [this.typing().show(given)],
      node.start,
      node.end,
    );
  }

  /** @throws {CompileError} */
  constArg(this: Mut<this>, given: Ref<Expr>): Type {
    return this.library().constArg(given);
  }

  /** @throws {CompileError} */
  cGlobal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type {
    return this.operations().cGlobal(e, writing);
  }

  /** @throws {CompileError} */
  threadLocal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type {
    return this.operations().threadLocal(e, writing);
  }

  /** @throws {CompileError} */
  constKeyed(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "object" && computesKeys(e)) {
      const keyed = this.keyed(e);
      return this.library().constTypeNow(keyed);
    }
    return this.library().constTypeNow(e);
  }

  // A `subarray` is a copy, so a write to it would be lost where JavaScript's reaches the array
  // it views: it is read, and never bound with 'let', assigned, lent mutably or changed.
  /** @throws {CompileError} */
  readOnlySubarray(this: Mut<this>, e: Ref<Expr>): void {
    const now = this.ctx.tables().rewrites.rewritten(e);
    const from =
      now !== undefined
        ? this.ctx.exprsState.subarrays.get(now)
        : this.ctx.exprsState.subarrays.get(e);
    if (from === undefined) return;
    const named = from === "(...)" ? "the array it came from" : `'${from}'`;
    throw catalogued("E0212", "expr.subarrayCopies", [named], e.start, e.end);
  }

  // Whether a value passes where a package declares a type: as it fits it, or as a value JS takes
  // for it, inside unions and arrays too.
  passesJs(this: Mut<this>, from: Type, to: Type): boolean {
    // A pair met again while it is compared: a handle referring to itself fits, as in
    // `with(o: R): R`; a Fish value referring to itself has no value JS could take yet.
    const key = `${this.typing().keyId(from)} ${this.typing().keyId(to)}`;
    if (this.ctx.exprsState.passing.has(key)) {
      return this.interop().handleHeld(from);
    }
    this.ctx.exprsState.passing.add(key);
    try {
      return this.interop().passesJsOnce(from, to);
    } finally {
      this.ctx.exprsState.passing.delete(key);
    }
  }

  // `source[Symbol.iterator]()`, when `held` is a class with that method: what iterating it runs.
  /** @throws {CompileError} */
  iteratorCall(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined {
    return this.keyedCall(source, held, ITERATOR);
  }

  // `source[Symbol.asyncIterator]()`, when `held` is a class with that method: what `for await`
  // over it runs.
  /** @throws {CompileError} */
  asyncIteratorCall(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined {
    return this.keyedCall(source, held, ASYNC_ITERATOR);
  }

  // A call of the method `name` on `source`, when `held` is a class with it or a parameter of an
  // interface declaring it.
  /** @throws {CompileError} */
  private keyedCall(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
    name: string,
  ): Expr | undefined {
    const t = this.ctx.tables().typing.lower(held);
    const r = recOf(this.typing(), t);
    // A parameter of an interface declaring the method has it in every instance.
    const bound =
      r !== undefined &&
      r.kind === "param" &&
      this.typing().iterableElement(t) === undefined
        ? recOf(this.typing(), r.bound)
        : undefined;
    let gives: Type | undefined = undefined;
    if (isClassType(this.typing(), t)) {
      const method = this.expecting().inheritedOf(t, "methods", name)?.bodyId;
      if (method !== undefined)
        gives = this.ctx
          .members()
          .returnOf(method, { start: source.start, end: source.end });
    } else if (bound !== undefined && bound.kind === "interface")
      for (const m of bound.methods) if (m.name === name) gives = m.returns;
    if (gives === undefined) return undefined;
    // JavaScript would call `next` on what the method gives. Looping over that instead would call
    // the method again, without end when it gives its own class.
    if (this.iterates(gives, name) || this.iterates(gives, "next"))
      throw catalogued(
        "E0119",
        name === ITERATOR ? "expr.iteratorGives" : "expr.asyncIteratorGives",
        [this.typing().show(t), this.typing().show(gives)],
        source.start,
        source.end,
      );
    const id = nextId(this.ctx.tables().ids);
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(source),
      name,
      optional: false,
      start: source.start,
      end: source.end,
    };
    return {
      id,
      kind: "call",
      callee,
      args: [],
      typeArgs: [],
      optional: false,
      start: source.start,
      end: source.end,
    };
  }

  // Whether `given`, or what it refers to, is a class or an interface with the method `name`, other
  // than a generator's.
  /** @throws {CompileError} */
  private iterates(this: Mut<this>, given: Type, name: string): boolean {
    const t = this.ctx.tables().typing.lower(given);
    if (
      this.typing().yieldsOf(t) !== undefined ||
      this.typing().yieldsOf(t, true) !== undefined
    )
      return false;
    if (isClassType(this.typing(), t))
      return this.expecting().inheritedOf(t, "methods", name) !== undefined;
    let r = recOf(this.typing(), t);
    if (r?.kind === "ref") return this.iterates(r.to, name);
    if (r?.kind === "param") r = recOf(this.typing(), r.bound);
    if (r?.kind === "dyn") r = recOf(this.typing(), r.of);
    if (r?.kind !== "interface") return false;
    return r.methods.some((m) => m.name === name);
  }

  // The Map or Set a class extending one embeds, which iterating the class iterates unless the
  // class declares its own `[Symbol.iterator]`.
  /** @throws {CompileError} */
  embeddedIterated(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined {
    const t = this.ctx.tables().typing.lower(held);
    if (
      this.receivers().embeddedId(t) === undefined ||
      !isClassType(this.typing(), t) ||
      this.expecting().inheritedOf(t, "methods", ITERATOR) !== undefined
    )
      return undefined;
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(source),
      name: EMBEDDED,
      optional: false,
      start: source.start,
      end: source.end,
    };
  }

  /** @throws {CompileError} */
  args(
    this: Mut<this>,
    list: Ref<Expr[]>,
    argTypes: Ref<Type[]>,
    target: InstanceId,
    at: Ref<Span>,
  ): void {
    // A package's function takes a callback or a Promise as its signature made it for JS, a
    // stored one JS keeps.
    const targetBody = this.ctx.view().arenas.instanceOf(target).body;
    const js =
      this.ctx.view().arenas.bodyOf(targetBody).js !== undefined &&
      this.ctx.view().arenas.instanceOf(target).concrete;
    if (js) this.ctx.returnOf(target, at);
    const signature = js
      ? this.ctx.view().arenas.instanceOf(target).signature
      : undefined;
    const params =
      signature !== undefined && signature.length > 0
        ? signature.slice()
        : this.ctx.paramTypes(target);
    const written = this.ctx
      .view()
      .arenas.bodyOf(targetBody)
      .params.map((p) => cloneParam(p));
    arity(list.length, written, at);
    for (let i: usize = 0; i < list.length; i++) {
      const given = argTypes[i]!;
      const expected = params[i]!;
      if (
        isRefType(this.typing(), expected) &&
        this.typing().rec(expected).mutable
      )
        this.readOnlySubarray(list[i]!);
      const declared = cloneParam(written[i]!);
      this.lendsLocal(list[i]!, given, targetBody, declared);
      const type = this.handedOn(list[i]!, given, declared, expected);
      // An inferred reference takes what the owned parameter it stands for took, and is named as
      // that was written.
      if (inferredRef(declared) && isRefType(this.typing(), expected)) {
        this.operations().lendInferred(
          list[i]!,
          type,
          expected,
          this.typing().rec(expected).to,
        );
        continue;
      }
      const shown =
        this.calls().defaultedArg(list[i]!, type, declared) ?? expected;
      this.calls().coerceArg(list[i]!, type, expected, shown);
    }
  }

  // A lifted function calling itself, or another beside it, hands on the reference it took a local
  // through, whatever a check found there.
  private handedOn(
    this: Mut<this>,
    a: Ref<Expr>,
    given: Type,
    p: Ref<Param>,
    to: Type,
  ): Type {
    if (a.kind !== "ident" || !takesLocal(p)) return given;
    const id = this.ctx.held().locals.getById(a.id);
    if (
      id === undefined ||
      given === to ||
      this.ctx.view().arenas.localOf(id).type !== to
    )
      return given;
    this.ctx.types().set(a, to);
    return to;
  }

  // A function lifted out of a body may give a variable it takes from there another member, which
  // a check before the call would no longer say. One it only reads keeps what a check said of it.
  /** @throws {CompileError} */
  private lendsLocal(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    target: BodyId,
    p: Ref<Param>,
  ): void {
    if (a.kind !== "ident" || p.pattern.kind !== "ident") return;
    const replaces = this.ctx.view().arenas.bodyOf(target).replaces === undefined ? undefined : this.ctx.view().arenas.bodyOf(target).replaces.clone();
    if (replaces === undefined) return;
    if (!replaces.includes(p.pattern.name)) {
      if (takesLocal(p)) this.ctx.exprsState.keepsHeld.add(a.id);
      return;
    }
    const id = this.ctx.held().locals.getById(a.id);
    if (id === undefined || this.ctx.view().arenas.localOf(id).type === type)
      return;
    this.ctx.replaces(id, a);
  }

  // `coerce` with the catalog's message `key`, its arguments the two types shown then `args`, made
  // only when the value doesn't fit: showing both types on every value checked was much of
  // checking's time.
  /** @throws {CompileError} */
  coerceAs(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    key: string,
    args: string[],
  ): void {
    this.coerceShown(a, type, to, to, key, args);
  }

  // `coerceAs`, naming `shown` as the type the value meets.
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
    try {
      this.coerce(a, type, to, `${MISMATCH}\u0000`);
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
      const at = err.message.indexOf(MISMATCH);
      if (at < 0) throw err;
      const from = at + (MISMATCH.length as i64);
      const end = err.message.indexOf("\u0000", from);
      const block = err.message.slice(at, end + 1);
      let said = [this.typing().show(type), this.typing().show(shown), ...args];
      // A rename of the type a message starts with, as `coerceNow` made it, names the operand a
      // wrapper lends.
      for (const rename of err.message.slice(from, end).split("\u0001")) {
        if (rename === "") continue;
        const sides = rename.split("\u0002");
        if (
          said[0] === sides[0]! &&
          messageOf(key, said).startsWith(`type '${sides[0]!}'`)
        )
          said[0] = sides[1]!;
      }
      const text = messageOf(key, said);
      // The message is the whole error's, or one argument of the catalogued message holding it.
      if (err.key === "" && err.message === block) {
        err.key = key;
        err.args = said;
        // A plain mismatch says which part of the value's type kept it from fitting.
        if (err.notes.length === 0)
          for (const r of this.ctx.tables().typing.whyNot(type, to))
            err.notes.push(noted(r.key, [...r.args], err.start, err.end));
      } else if (err.key !== "")
        err.args = err.args.map((x) => x.split(block).join(text));
      err.message = `${err.message.slice(0, at)}${text}${err.message.slice(end + 1)}`;
      throw err;
    }
  }

  /** @throws {CompileError} */
  value(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.operations().valueKeyed(now)
      : this.operations().valueKeyed(given);
  }

  // A literal holds what it copies from here on, as what is wanted of it where something is.
  /** @throws {CompileError} */
  private literalRelends(this: Mut<this>, e: Ref<Expr>, type: Type): void {
    const met = this.ctx.exprsState.meets.get(e.id);
    this.ctx.relends(e, met !== undefined ? met : type);
  }

  // Whether a shorthand names a reference, or an Option of one, a check narrowed. A shorthand is
  // lowered from what its variable is declared as, so read as narrowed it may point at a copy or
  // at the Option's slot, which only a written value is checked, lent and kept as. In a generic's
  // instance the variable is what its type parameters stand for there.
  private narrowedShorthand(this: Mut<this>, p: Ref<ObjectProp>): boolean {
    if (p.kind !== "shorthand" || p.default !== undefined) return false;
    const local = this.ctx.lookup(p.name, undefined);
    if (local === undefined) return true;
    if (this.ctx.exprsState.lentWhole.has(p.id)) return false;
    if (this.ctx.narrowed(local) === undefined) return false;
    const declared = this.ctx.view().arenas.localOf(local).type;
    const held = this.ctx.tables().typing.lower(declared);
    return (
      isRefType(this.typing(), held) ||
      this.typing().optionRef(held) !== undefined
    );
  }

  // Whether `keyed` writes out a shorthand of an object literal.
  writesOut(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
  ): boolean {
    for (const p of e.props) if (this.narrowedShorthand(p)) return true;
    return false;
  }

  // An object literal with computed keys, as the same literal with each key's name written, and
  // each shorthand naming a narrowed reference written out as `name: name`.
  /** @throws {CompileError} */
  keyed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): Expr {
    let props: ObjectProp[] = [];
    for (let i: usize = 0; i < e.props.length; i++) {
      const p: Ref<ObjectProp> = e.props[i]!;
      const key = this.operations().computedKey(e.props[i]!);
      if (p.kind === "shorthand" && this.narrowedShorthand(p)) {
        this.ctx.exprsState.wroteOut = true;
        const at = { start: p.start, end: p.end };
        const id = nextId(this.ctx.tables().ids);
        props.push(
          this.ctx.tables().rewrites.replaceObjectProp(
            { id: p.id },
            {
              id: p.id,
              kind: "property",
              key: p.name,
              value: { id, kind: "ident", name: p.name, ...at },
              ...at,
            },
          ),
        );
      } else if (key === undefined) props.push(cloneObjectProp(e.props[i]!));
      else
        props.push(
          this.ctx
            .tables()
            .rewrites.replaceObjectProp(
              { id: idOfObjectProp(e.props[i]!) },
              withKey(e.props[i]!, key),
            ),
        );
    }
    const tables = this.ctx.tables();
    return tables.rewrites.replace(e, {
      id: e.id,
      kind: "object",
      props,
      start: e.start,
      end: e.end,
    });
  }

  // The name a computed key gives: a literal's, or one a const, an `as const` value, a
  // compile-time-known symbol const, or an enum member holds.
  /** @throws {CompileError} */
  knownKey(this: Mut<this>, key: Ref<Expr>): string {
    const parts = keyParts(key);
    let out = "";
    for (const part of parts) {
      if (typeof part === "string") out += part;
      else {
        const piece = this.operations().keyLeaf(leafOf(part));
        if (parts.length > 1 && isSymbolFieldName(piece))
          throw unknownKey(key, "keys.symbolTemplate", []);
        out += piece;
      }
    }
    return out;
  }

  // The compile-time symbol field key of a `const` initializer, if it is `Symbol(...)`,
  // `Symbol.for(<known string>)`, or an alias of another compile-time symbol `const`.
  symbolKeyOf(this: Mut<this>, e: Ref<Expr>): string | undefined {
    const unwrapped: Ref<Expr> =
      e.kind === "as" &&
      ((e.type.kind === "ref" && e.type.name === "const") ||
        (e.type.kind === "operator" &&
          e.type.op === "unique" &&
          e.type.type.kind === "ref" &&
          e.type.type.name === "symbol"))
        ? e.expr
        : e;
    if (
      unwrapped.kind === "call" &&
      unwrapped.callee.kind === "ident" &&
      unwrapped.callee.name === "Symbol" &&
      this.ctx.tables().symbolCalls.hasId(unwrapped.id)
    )
      return `[Symbol#${unwrapped.id}]`;
    if (
      unwrapped.kind === "call" &&
      unwrapped.callee.kind === "member" &&
      unwrapped.callee.object.kind === "ident" &&
      unwrapped.callee.object.name === "Symbol" &&
      unwrapped.callee.name === "for" &&
      unwrapped.args.length === 1 &&
      this.ctx.tables().symbolCalls.hasId(unwrapped.id)
    ) {
      try {
        const k = this.knownKey(unwrapped.args[0]!);
        if (!isSymbolFieldName(k)) return `[Symbol.for:${JSON.stringify(k)}]`;
      } catch (_err) {
        return undefined;
      }
      return undefined;
    }
    if (unwrapped.kind === "ident") {
      const local = this.ctx.lookup(unwrapped.name, undefined);
      if (local !== undefined) return this.ctx.view().symbolKeys.get(local);
      if (this.ctx.tables().topKeys !== undefined) {
        try {
          const k = this.ctx.tables().topKeys!.read(unwrapped);
          if (isSymbolFieldName(k)) return k;
        } catch (_err) {
          return undefined;
        }
      }
    }
    return undefined;
  }

  /** @throws {CompileError} */
  typeOf(this: Mut<this>, e: Ref<Expr>): Type {
    checkStack(this.ctx.tables().checkFloor, e.start, e.end);
    switch (e.kind) {
      // A literal is an i64 unless where it is written gives it another number type.
      case "int":
        if (e.value > I64_MAX)
          this.ctx.exprsState.oversized.push({
            id: e.id,
            kind: "int",
            value: e.value,
            start: e.start,
            end: e.end,
          });
        return "i64";
      case "float":
        return "f64";
      case "bigint":
        return "bigint";
      // `x satisfies T` checks x against T and keeps x's own type, as TypeScript does.
      case "satisfies": {
        const wanted = this.ctx.resolveType(e.type);
        this.expect(e.expr, wanted);
        let t = this.value(e.expr);
        if (!this.ctx.tables().typing.fits(t, wanted)) {
          const other = this.readOther(e.expr, t, wanted);
          if (other !== undefined) {
            this.ctx.types().set(e.expr, other);
            t = other;
          }
        }
        if (!this.ctx.tables().typing.fits(t, wanted))
          throw catalogued(
            "E0101",
            "expr.satisfies",
            [this.typing().show(t), this.typing().show(wanted)],
            e.expr.start,
            e.expr.end,
          );
        return t;
      }
      case "regex":
        return this.coercion().regexLiteral(e.pattern, e.flags, e);
      // `s matches T` becomes a call of std's matcher, which a condition narrows `s` to T through.
      case "matches": {
        const wanted = this.ctx.resolveType(e.type);
        const made = this.library().patternCall(
          e,
          e.expr,
          e.type,
          wanted,
          "__patternMatches",
        );
        this.ctx.tables().patternTests.setId(e.id, wanted);
        this.value(made);
        return "boolean";
      }
      // `s matches { kind: "a", x }` tests the pattern as a match arm would. Its names are bound
      // only as an `if`'s whole condition, for its consequent, and borrow from a place there.
      case "matchesPattern": {
        const subject = this.read(e.expr);
        if (bindings(e.pattern).length > 0) {
          if (this.ctx.exprsState.bindingTest !== e.id)
            throw catalogued(
              "E0607",
              "expr.matchesBindIf",
              [],
              e.pattern.start,
              e.pattern.end,
            );
          if (!this.place(e.expr))
            throw catalogued(
              "E0607",
              "expr.matchesBindPlace",
              [],
              e.expr.start,
              e.expr.end,
            );
        }
        const shared = this.expecting().sharedPlace(e.expr);
        this.expecting().pattern(e.pattern, subject, true, false, shared);
        this.expecting().bindingsRelend(e.pattern, e.expr, subject);
        return "boolean";
      }
      case "destructure":
        throw catalogued(
          "E0004",
          "expr.destructuringStatement",
          [],
          e.start,
          e.end,
        );
      case "null":
        return "null";
      // A throw expression never gives a value, so it fits wherever it is.
      case "throw":
        this.ctx.thrown(e, e.value);
        return "never";
      // `x!` is what an Option holds; it panics when there is nothing. On a value that can't be
      // empty, as `xs[i]!` written for TypeScript's unchecked indexes, it is that value itself.
      case "nonNull": {
        if (e.narrows !== undefined)
          return this.interop().narrowedReturn(e.expr, e.narrows);
        let given = this.value(e.expr);
        if (this.typing().isPoison(given)) return given;
        const wanted = this.ctx.exprsState.wanted.get(e);
        if (wanted !== undefined) {
          const other = this.readOther(e.expr, given, wanted);
          if (other !== undefined) {
            this.ctx.types().set(e.expr, other);
            given = other;
          }
        }
        if (this.coercion().redundant(e, given)) return given;
        const array = takenFrom(e);
        if (array !== undefined) {
          const held = this.ctx.held().types.get(array)!;
          const element = this.typing().rec(held as ArrayType).element;
          return this.ctx.tables().typing.unfolded(element);
        }
        const loaded = this.coercion().loaded(e.expr, given);
        // A value narrowed here past what its written check saw holds no Option to open.
        if (this.typing().isOption(loaded))
          return this.receivers().held(loaded as UnionType);
        // Where `T` stands for `void`, a `T | undefined` can't say it is empty, and `!` gives the
        // `T`. A parameter may be one a call left out, which is only ever empty.
        if (loaded === "null" && voidStands(this.ctx) && !this.isParam(e.expr))
          return "void";
        return given;
      }
      case "bool":
        return "boolean";
      case "ident":
        return this.operations().identType(e);
      // Its literal type, which a string takes it as.
      case "string":
        return this.ctx.tables().typing.literalType(e.value);
      // A string's one-unit string at a `usize` index.
      case "index": {
        if (e.object.kind === "ident")
          this.ctx.exprsState.objects.add(e.object.id);
        if (
          e.object.kind === "ident" &&
          this.ctx.lookup(e.object.name, undefined) === undefined &&
          this.ctx.enums().has(e.object.name)
        )
          return this.receivers().enumReverse(e, e.object.name);
        if (this.calls().untuple(e) || this.receivers().undict(e)) {
          const now = this.ctx.tables().rewrites.rewritten(e);
          if (now !== undefined) return this.typeOf(now);
          return this.typeOf(e);
        }
        // A link of an optional chain indexes what the Option holds, and gives an Option.
        const linked = this.receivers().linkedIndex(e);
        const through = linked
          ? this.receivers().unwrapped(e.object, e.optional)
          : this.value(e.object);
        const object = isRefType(this.typing(), through)
          ? this.typing().rec(through).to
          : through;
        if (this.typing().isPoison(object)) {
          this.value(e.index);
          return object;
        }
        // A fixed array's element, checked against its known length when the program runs.
        if (isFixed(this.typing(), object)) {
          if (linked)
            throw unsupported(
              "unsupported.optionalIndexExpressionsOnFixedArrays",
              e,
            );
          const index = this.value(e.index);
          this.coerceAs(e.index, index, "usize", "expr.fixedIndexUsize", []);
          this.operations().stillNarrowed(e.object, e.index);
          const arg7803_1 = this.typing().rec(object).element;
          return this.ctx.tables().typing.unfolded(arg7803_1);
        }
        const keyUnionResult = this.calls().keyUnionIndex(e, object, linked);
        if (keyUnionResult !== undefined) {
          this.operations().stillNarrowed(e.object, e.index);
          return keyUnionResult;
        }
        const array = isArray(this.typing(), object);
        if (this.typing().isPlainJs(object))
          throw catalogued(
            "E1005",
            "expr.jsValueIndex",
            [this.receivers().placeText(e.object)],
            e.start,
            e.end,
          );
        if (!stringLike(this.ctx.tables().typing, object) && !array)
          throw unsupported(EXPRESSION_FORMS.index, e);
        if (linked && object !== through)
          throw unsupported(
            "unsupported.optionalChainsIndexingThroughReference",
            e,
          );
        if (array && object !== through)
          this.ctx.coercions().set(e.object, object);
        if (!array) this.receivers().text(e.object, object, linked);
        const index = this.value(e.index);
        this.coerceAs(
          e.index,
          index,
          "usize",
          array ? "expr.arrayIndexUsize" : "expr.stringIndexUsize",
          [],
        );
        this.operations().stillNarrowed(e.object, e.index);
        const held = array
          ? this.ctx
              .tables()
              .typing.unfolded(this.typing().rec(object as ArrayType).element)
          : "string";
        const lent = this.ctx.tables().typing.readShared(held);
        const shared = lent !== held && this.expecting().sharedPlace(e.object);
        if (shared) this.ctx.exprsState.readShared.add(e.id);
        const read = shared ? lent : held;
        return linked
          ? this.receivers().optional(read, { start: e.start, end: e.end })
          : read;
      }
      // Text alone is a literal; with substitutions, a new string.
      case "template":
        if (e.exprs.length === 0)
          return this.ctx.tables().typing.literalType(e.quasis[0]!);
        {
          let types: Type[] = [];
          for (const x of e.exprs) types.push(this.operand(x));
          if (types.some((t) => this.operations().displays(t))) {
            let exprs: Expr[] = [];
            for (let i: usize = 0; i < e.exprs.length; i++)
              exprs.push(this.operations().displayed(e.exprs[i]!, types[i]!));
            const made = this.ctx
              .tables()
              .rewrites.replace(e, templateWith(e, exprs));
            return this.value(made);
          }
          for (let i: usize = 0; i < e.exprs.length; i++)
            this.operations().joined(e.exprs[i]!, types[i]!, "a template");
        }
        return "string";
      case "member":
        try {
          const type = this.operations().memberValue(e);
          this.refuseRebuiltField(e, type);
          return type;
        } catch (err) {
          if (!(err instanceof CompileError)) throw err;
          this.lostMember(e, err);
          throw missingMember(e, err);
        }
      case "object": {
        const tuple = this.ctx.exprsState.tuples.get(e);
        if (tuple !== undefined) return this.library().tupleLiteral(e, tuple);
        const isTuple = this.ctx.view().tupleLiterals.has(e);
        if (isTuple && this.ctx.view().pairs.has(e))
          return this.library().pairLiteral(e);
        if (isTuple && this.ctx.exprsState.shaped.has(e.id)) {
          const parts = this.library().partTypes(e);
          const shaped = this.library().shapedTuple(e, parts);
          return this.library().tupleLiteral(e, shaped);
        }
        if (e.props.some((p) => p.kind === "spread"))
          return this.coercion().objectSpread(e);
        let props: Field[] = [];
        let spans: Span[] = [];
        for (const p of e.props) {
          props.push(this.coercion().property(p));
          spans.push({ start: p.start, end: p.end });
        }
        const made = fields(props, spans);
        const type = this.ctx.tables().typing.objectType(made);
        this.literalRelends(e, type);
        return type;
      }
      // An array literal holds its elements' types, each widened as a `let` widens; with none, a
      // declared type has to say what it holds.
      case "array": {
        const type = this.operations().arrayValue(e);
        this.literalRelends(e, type);
        return type;
      }
      case "arrow":
        // A generic arrow, one taking a comptime parameter, or one taking an interface, is a family
        // of functions: a generic function value, named by the function it is lifted to.
        if (instantiated(e) || this.ctx.takesInterface(e.params)) {
          const lifted = this.ctx.liftArrow(e);
          return this.typeOf(lifted);
        }
        const mockExp = this.ctx.tables().mockArrows.get(e.id);
        const mockFnType = mockExp !== undefined ? mockExp.fnType : undefined;
        const mockDynType = mockExp !== undefined ? mockExp.dynType : undefined;
        const expecting =
          mockFnType !== undefined
            ? mockFnType
            : this.ctx.exprsState.expecting.get(e);
        const unsafe = this.ctx.exprsState.unsafeDepth > 0;
        const owning =
          mockFnType !== undefined || this.ctx.exprsState.owning.has(e.id);
        if (mockFnType !== undefined && mockDynType !== undefined) {
          if (this.typing().rec(mockFnType).returns === "void")
            this.expecting().ignoresResult(e);
          this.ctx.exprsState.wanted.setId(e.id, mockDynType);
        }
        return this.ctx.closure(e, expecting, unsafe, owning);
      // `as` converts between numbers as Rust's does; a boolean or an enum member converts to
      // an integer.
      case "as": {
        if (constAssertion(e)) return this.library().constAssertion(e.expr);
        const resolved = this.ctx.resolveType(e.type);
        if (
          this.typing().readsOthers &&
          (e.expr.kind === "ident" || e.expr.kind === "member")
        ) {
          const to = this.ctx.tables().typing.stored(resolved);
          const from = this.operand(e.expr);
          const other = this.readOther(e.expr, from, to);
          if (other !== undefined) {
            const read = this.ctx.held().types.get(e.expr) ?? from;
            const lowFrom =
              isRefType(this.typing(), from) || isRefType(this.typing(), read)
                ? this.ctx.tables().typing.lower(from)
                : undefined;
            const borrowsNonCopy =
              lowFrom !== undefined &&
              !this.typing().isCopy(lowFrom) &&
              !isRefType(this.typing(), to) &&
              this.typing().optionRef(to) === undefined;
            if (!borrowsNonCopy) {
              this.ctx.types().set(e.expr, other);
              this.coerce(e.expr, other, to, "");
              return to;
            }
          }
        }
        // A type parameter bounded by a union or primitive is reached as its bound is at its
        // definition, and as its argument in each instance.
        const plain = this.receivers().plainOf(resolved);
        if (plain !== resolved) {
          this.coercion().converted(e, plain);
          return resolved;
        }
        return this.coercion().converted(e, resolved);
      }
      case "this":
        if (this.ctx.st.self === undefined)
          throw catalogued(
            "E0708",
            "expr.thisOutsideClass",
            [],
            e.start,
            e.end,
          );
        if (!this.ctx.thisReady(e))
          throw catalogued(
            "E0703",
            "expr.thisBeforeFields",
            [],
            e.start,
            e.end,
          );
        this.ctx.noteThis(e);
        return this.ctx.st.self!.type;
      case "new":
        return this.coercion().newValue(e);
      case "tagged":
        if (this.expecting().isQuote(e))
          return this.calls().quote(
            e,
            e.tag.kind === "ident" && e.tag.name === "quoteType",
          );
        {
          const untagged = this.expecting().untag(e);
          return this.typeOf(untagged);
        }
      case "call": {
        const { type, what } = this.call(e);
        if (type === "void" && !voidStands(this.ctx))
          throw catalogued(
            "E0118",
            "expr.noReturnValue",
            [what],
            e.start,
            e.end,
          );
        return type;
      }
      case "match":
        return this.expecting().match(e, true);
      case "pipe":
        return this.expecting().pipe(e, true);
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
        if (this.ctx.st.generator && this.ctx.st.yieldable.has(e))
          return this.ctx.yielding(e);
        if (this.ctx.st.generator)
          throw catalogued("E0801", "expr.yieldHere", [], e.start, e.end);
        throw catalogued(
          "E0606",
          "expr.yieldOutsideGenerator",
          [],
          e.start,
          e.end,
        );
      case "unary": {
        if (e.op === "await") {
          const gives = this.expecting().awaited(e);
          if (gives === "void" && !voidStands(this.ctx))
            throw catalogued("E0305", "expr.awaitNothing", [], e.start, e.end);
          return gives;
        }
        const deleted =
          e.op === "delete" ? this.receivers().dictEntry(e.operand) : undefined;
        // JavaScript's delete gives true whether or not the key was there.
        if (deleted !== undefined) {
          const at = { start: e.start, end: e.end };
          const removed = this.expecting().dictMethod(
            deleted.object,
            "delete",
            [deleted.key],
            e,
          );
          const id = nextId(this.ctx.tables().ids);
          const right: Expr = {
            id: nextId(this.ctx.tables().ids),
            kind: "bool",
            value: true,
            ...at,
          };
          const or: Expr = {
            id,
            kind: "binary",
            op: "||",
            left: removed,
            right,
            ...at,
          };
          const made = this.expecting().become(e, or);
          return this.typeOf(made);
        }
        if (e.op === "delete") return this.deleteOptional(e);
        if (e.op === "typeof") return this.typeofValue(e);
        if (e.op === "void") return this.voidValue(e);
        if (e.op !== "-" && e.op !== "+" && e.op !== "!" && e.op !== "~")
          throw catalogued(
            "E0801",
            "expr.operatorUnsupported",
            [e.op],
            e.start,
            e.end,
          );
        const operand = this.operand(e.operand);
        // A brand's operators work on its base; a unit negated keeps its unit.
        const type = this.typing().unbranded(operand);
        // The smallest i64 is written as the negation of a literal one past the largest.
        if (
          e.op === "-" &&
          e.operand.kind === "int" &&
          e.operand.value === I64_MAX + 1n
        )
          this.ctx.exprsState.fitted.add(e.operand.id);
        // A vector negates lane by lane, wrapping as its other operators do; a mask takes '!'.
        const lanes = this.typing().simd(type);
        if (lanes !== undefined) {
          const lane = lanes.element;
          if (
            lane === "boolean"
              ? e.op === "!"
              : e.op === "-"
                ? isFloat(lane) || (isInteger(lane) && integerInfo(lane).signed)
                : e.op === "+"
                  ? isNumeric(lane)
                  : e.op === "~" && isInteger(lane)
          )
            return type;
          throw catalogued(
            "E0103",
            "expr.unaryOperand",
            [e.op, this.typing().show(type)],
            e.start,
            e.end,
          );
        }
        // As `binaryType` says of an operand of no type.
        if (this.typing().isPoison(type))
          return e.op === "!" ? "boolean" : type;
        if (type === "never") return e.op === "!" ? "boolean" : "never";
        if (
          e.op === "!"
            ? type !== "boolean"
            : e.op === "+"
              ? !isNumeric(type)
              : type !== "bigint" &&
                (e.op === "~" ? !isInteger(type) : !isNumeric(type))
        ) {
          throw catalogued(
            "E0103",
            "expr.operatorOperand",
            [e.op, this.typing().show(type)],
            e.start,
            e.end,
          );
        }
        if (e.op === "-" && isInteger(type) && !integerInfo(type).signed) {
          throw catalogued(
            "E0110",
            "expr.negateUnsigned",
            [this.typing().show(type)],
            e.start,
            e.end,
          );
        }
        const brand = recOf(this.typing(), operand);
        return (e.op === "-" || e.op === "+") &&
          brand?.kind === "brand" &&
          brand.unit !== undefined
          ? operand
          : type;
      }
      case "assign":
        return this.operations().assignValue(e);
      case "update": {
        if (this.expecting().staticWrite(e))
          throw catalogued(
            "E0705",
            "expr.staticSetterStatement",
            [],
            e.start,
            e.end,
          );
        const entry = this.receivers().dictEntry(e.operand);
        if (entry !== undefined) throw this.receivers().dictWrite(entry.place);
        const target = this.coercion().assignable(e.operand, true);
        if (this.typing().isPoison(target)) return target;
        this.coercion().setterRaises(e, e.operand);
        // A loose brand takes back the base `++` gives; a strict one or a unit only through `as`.
        const brand = recOf(this.typing(), target);
        if (brand?.kind === "brand" && isNumeric(brand.base)) {
          if (brand.loose === true) return target;
          throw this.operations().madeWithAs(e, brand.base, target);
        }
        if (!isNumeric(target) && target !== "bigint")
          throw catalogued(
            "E0103",
            "expr.operatorOperand",
            [e.op, this.typing().show(target)],
            e.start,
            e.end,
          );
        return target;
      }
      case "conditional": {
        const type = this.conditionalValue(e);
        return this.ctx.tables().typeofChains.has(e.id) &&
          !this.ctx.instance().concrete
          ? this.everyName(e)
          : type;
      }
      case "binary":
        return this.binaryValue(e);
      // A spread anywhere but in an array literal or a call filling a rest parameter.
      case "spread":
        throw catalogued("E0408", "expr.spreadHere", [], e.start, e.end);
      // Checked as the arrow it is rewritten to, which `value` reads in its place.
      case "instantiation":
        this.interop().instantiationArrow(e);
        return this.value(e);
      case "meta":
        if (e.name === "import.meta")
          throw catalogued(
            "E0801",
            "expr.importMeta",
            [IMPORT_META_MEMBERS.join(", ")],
            e.start,
            e.end,
          );
        if (e.name === "new.target") {
          if (this.operations().newTargetClass() === undefined)
            throw catalogued(
              "E0407",
              "expr.newTargetOutside",
              [],
              e.start,
              e.end,
            );
          throw catalogued("E0801", "expr.newTargetUse", [], e.start, e.end);
        }
        throw unsupported(EXPRESSION_FORMS.meta, e);
      default:
        throw unsupported(expressionForm(e.kind), e);
    }
  }

  // `typeof x` as a value: the name its type gives, known while compiling, or for a union, a
  // JsValue or a type parameter, the name of what it holds, tested as `typeof x === "name"` is.
  /** @throws {CompileError} */
  private typeofValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): Type {
    if (!repeatable(e.operand))
      throw catalogued(
        "E0801",
        "expr.typeofValue",
        [],
        e.operand.start,
        e.operand.end,
      );
    const held = this.read(e.operand);
    this.ctx.numberUnread(e.operand.id);
    // What a check leaves of a generic body's own operand is known only for each type argument.
    const before = this.ctx.instance().concrete
      ? undefined
      : this.operations().beforeChecks(e.operand);
    const declared = before ?? held;
    const names = this.typeofNames(declared);
    const at = { start: e.start, end: e.end };
    let chain: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "string",
      value: names.at(-1)!,
      ...at,
    };
    let earlier = names.slice(0, -1);
    earlier.reverse();
    for (const name of earlier) {
      // Each test reads the operand afresh, with ids of its own, as each is narrowed apart.
      const tested: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "unary",
        op: "typeof",
        operand: renumberExpr(cloneExpr(e.operand), () =>
          nextId(this.ctx.tables().ids),
        ),
        ...at,
      };
      const right: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: name,
        ...at,
      };
      const cond: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "binary",
        op: "===",
        left: tested,
        right,
        ...at,
      };
      const then: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: name,
        ...at,
      };
      chain = {
        id: nextId(this.ctx.tables().ids),
        kind: "conditional",
        cond,
        then,
        else: chain,
        ...at,
      };
    }
    // The chain takes the id of the `typeof` it replaces.
    if (earlier.length > 0) this.ctx.tables().typeofChains.add(e.id);
    const made = this.expecting().become(e, chain);
    return this.typeOf(made);
  }

  // The names the chain standing in for a `typeof` can give, which a generic body's own check gives
  // it, as it knows less of the operand than a type argument tells.
  private everyName(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "string")
      return this.ctx.tables().typing.literalType(e.value);
    if (e.kind !== "conditional") return "string";
    const first = this.everyName(e.then);
    const others = this.everyName(e.else);
    return this.ctx.tables().typing.unionType([first, others]);
  }

  // The names `typeof` can give for a value of type `t`, one when its type settles it.
  private typeofNames(this: Mut<this>, t: Type): string[] {
    const typing = this.typing();
    const ref = recOf(typing, t);
    const held = typing.unfold(ref?.kind === "ref" ? ref.to : t);
    if (typing.isPlainJs(held)) return [...JS_TYPEOF];
    // An object is the last, as any value none of the others is.
    if (typing.isUnknown(held))
      return [
        "number",
        "string",
        "boolean",
        "bigint",
        "symbol",
        "undefined",
        "function",
        "object",
      ];
    const r = recOf(typing, held);
    if (r?.kind === "param")
      return [
        "number",
        "string",
        "boolean",
        "bigint",
        "symbol",
        "undefined",
        "object",
        "function",
      ];
    if (r?.kind === "closure" || r?.kind === "function") return ["function"];
    if (r?.kind !== "union") return [category(typing, held)];
    let out: string[] = [];
    for (const m of r.members)
      for (const name of this.typeofNames(m))
        if (!out.includes(name)) out.push(name);
    return out;
  }

  // `delete t.a` or `delete t["a"]` on an optional field makes it absent and gives `true`.
  /** @throws {CompileError} */
  private deleteOptional(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): Type {
    const raw = this.expecting().bare(e.operand);
    if ((raw.kind !== "member" && raw.kind !== "index") || raw.optional)
      throw catalogued("E0801", "expr.deleteTarget", [], e.start, e.end);
    if (raw.kind === "index") {
      this.calls().untuple(raw);
      const rewritten = this.ctx.tables().rewrites.rewritten(raw);
      if (rewritten === undefined || rewritten.kind !== "member")
        throw catalogued("E0801", "expr.deleteTarget", [], e.start, e.end);
    }
    this.coercion().assignable(e.operand, false);
    const place = this.ctx.tables().rewrites.rewritten(raw) ?? raw;
    if (place.kind !== "member")
      throw catalogued("E0801", "expr.deleteTarget", [], e.start, e.end);
    const holder = this.ctx.held().types.get(place.object);
    const through =
      holder !== undefined && isRefType(this.typing(), holder)
        ? this.typing().rec(holder).to
        : holder;
    const owner =
      through !== undefined
        ? this.ctx.tables().typing.unfolded(through)
        : undefined;
    if (owner !== undefined && this.typing().isTuple(owner))
      throw catalogued("E0801", "expr.deleteTarget", [], e.start, e.end);
    let field: Field | undefined = undefined;
    if (owner !== undefined && typeof owner !== "string") {
      const r = this.typing().rec(owner);
      if (r.kind === "dyn") {
        const iface = this.typing().recOf(r.of);
        if (iface?.kind === "interface")
          field = iface.fields.find((f) => f.name === place.name);
      } else if (r.kind === "param" && r.concrete !== undefined) {
        const concrete = this.ctx.tables().typing.unfolded(r.concrete);
        if (typeof concrete !== "string")
          field = this.typing().field(concrete, place.name);
      } else {
        field = this.typing().field(owner, place.name);
      }
    }
    if (field === undefined)
      throw catalogued("E0801", "expr.deleteTarget", [], e.start, e.end);
    if (field.optional === undefined || field.optional === "undefined")
      throw catalogued(
        "E0101",
        "expr.deleteRequired",
        [place.name],
        e.start,
        e.end,
      );
    return "boolean";
  }

  // `void x` as a value gives `undefined`; one whose operand does something runs as a statement.
  /** @throws {CompileError} */
  private voidValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): Type {
    const kind = e.operand.kind;
    const inert =
      kind === "int" ||
      kind === "float" ||
      kind === "string" ||
      kind === "bool" ||
      kind === "null" ||
      kind === "ident";
    if (!inert) throw catalogued("E0801", "expr.voidValue", [], e.start, e.end);
    const undef: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "undefined",
      start: e.start,
      end: e.end,
    };
    const made = this.expecting().become(e, undef);
    return this.typeOf(made);
  }

  /** @throws {CompileError} */
  conditionalValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
  ): Type {
    const wanted = this.ctx.exprsState.wanted.get(e);
    this.condition(e.cond);
    const proven = this.ctx.proves(e.cond);
    if (ruledOut(proven.yes)) {
      const otherwise = this.expecting().valueAssuming(
        proven.no.clone(),
        e.else,
        false,
      );
      return this.assumedOther(proven.no, e.else, otherwise, wanted);
    }
    if (ruledOut(proven.no)) {
      const then = this.expecting().valueAssuming(
        proven.yes.clone(),
        e.then,
        false,
      );
      return this.assumedOther(proven.yes, e.then, then, wanted);
    }
    // An arrow chosen against nothing is stored as an optional callback, so it owns what it captures.
    const absent = (x: Ref<Expr>) =>
      (x.kind === "ident" && x.name === "undefined") || x.kind === "null";
    if (e.then.kind === "arrow" && absent(e.else))
      this.ctx.exprsState.owning.add(e.then.id);
    if (e.else.kind === "arrow" && absent(e.then))
      this.ctx.exprsState.owning.add(e.else.id);
    let thenErr: CompileError | undefined = undefined;
    let then: Type = "never";
    try {
      const thenVal = this.expecting().valueAssuming(
        proven.yes.clone(),
        e.then,
        false,
      );
      then = this.assumedOther(proven.yes, e.then, thenVal, wanted);
    } catch (err) {
      if (
        err instanceof CompileError &&
        err.code === "E0104" &&
        this.ctx.isSelfRecursed()
      ) {
        thenErr = err;
      } else {
        throw err;
      }
    }
    let otherwiseErr: CompileError | undefined = undefined;
    let otherwise: Type = "never";
    try {
      const otherwiseVal = this.expecting().valueAssuming(
        proven.no.clone(),
        e.else,
        false,
      );
      otherwise = this.assumedOther(proven.no, e.else, otherwiseVal, wanted);
    } catch (err) {
      if (
        err instanceof CompileError &&
        err.code === "E0104" &&
        this.ctx.isSelfRecursed()
      ) {
        otherwiseErr = err;
      } else {
        throw err;
      }
    }
    if (thenErr !== undefined && otherwiseErr !== undefined) throw thenErr;
    if (thenErr !== undefined) return otherwise;
    if (otherwiseErr !== undefined) return then;
    [then, otherwise] = this.operations().sameNumbers(
      e.then,
      then,
      e.else,
      otherwise,
    );
    if (then === otherwise) return then;
    then = this.expecting().asCast(e.then, then, [otherwise]);
    otherwise = this.expecting().asCast(e.else, otherwise, [then]);
    if (then === otherwise) return then;
    if (e.then.kind === "array" && e.then.elements.length === 0) {
      const target = this.operations().pointee(otherwise);
      const r = recOf(this.typing(), this.typing().unfold(target));
      if (
        r !== undefined &&
        r.kind === "array" &&
        r.typed === undefined &&
        r.element !== "never"
      ) {
        this.coerceAs(e.then, then, target, "expr.typeNotAssignable", []);
        then = target;
      }
    } else if (e.else.kind === "array" && e.else.elements.length === 0) {
      const target = this.operations().pointee(then);
      const r = recOf(this.typing(), this.typing().unfold(target));
      if (
        r !== undefined &&
        r.kind === "array" &&
        r.typed === undefined &&
        r.element !== "never"
      ) {
        this.coerceAs(e.else, otherwise, target, "expr.typeNotAssignable", []);
        otherwise = target;
      }
    }
    if (then === otherwise) return then;
    // Two references lend shared what both point to, or a type both fit; otherwise a side
    // that borrows gives its value.
    if (isRefType(this.typing(), then) && isRefType(this.typing(), otherwise)) {
      const a = this.typing().rec(then as RefType).to;
      const b = this.typing().rec(otherwise as RefType).to;
      if (
        this.typing().rec(then as RefType).mutable &&
        this.typing().rec(otherwise as RefType).mutable
      ) {
        if (
          this.ctx.tables().typing.lower(a) ===
          this.ctx.tables().typing.lower(b)
        )
          return then;
        if (!this.ctx.instance().concrete) {
          const ab = paramBound(this.typing(), a);
          const bb = paramBound(this.typing(), b);
          if (
            ab !== undefined &&
            bb !== undefined &&
            this.ctx.tables().typing.lower(ab) ===
              this.ctx.tables().typing.lower(bb)
          ) {
            const life =
              this.typing().rec(then as RefType).life ===
              this.typing().rec(otherwise as RefType).life
                ? this.typing().rec(then as RefType).life
                : undefined;
            return this.ctx.tables().typing.refType(ab, true, life);
          }
        }
      }
      const candidates = [
        a,
        b,
        paramBound(this.typing(), a),
        paramBound(this.typing(), b),
      ];
      // One that holds all the other does is lent as it is.
      let common: Type | undefined = !this.operations().meetsApart(e, a, b)
        ? undefined
        : this.operations().meetsApart(e, b, a)
          ? this.ctx.tables().typing.unionType([a, b])
          : b;
      let narrower = false;
      for (const t of candidates)
        if (
          common === undefined &&
          t !== undefined &&
          this.ctx.tables().typing.fits(a, t) &&
          this.ctx.tables().typing.fits(b, t)
        ) {
          if (
            this.operations().shedsUnasked(e, a, t) ||
            this.operations().shedsUnasked(e, b, t)
          )
            narrower = true;
          else common = t;
        }
      // Copies give an owned union below; other values can only be lent as one.
      if (
        common === undefined &&
        narrower &&
        !(
          this.ctx.tables().typing.isCopy(a) &&
          this.ctx.tables().typing.isCopy(b)
        )
      )
        common = this.ctx.tables().typing.unionType([a, b]);
      if (common !== undefined) {
        const shared = this.ctx.tables().typing.refType(common, false);
        this.coerce(e.then, then, shared, "");
        this.coerce(e.else, otherwise, shared, "");
        return shared;
      }
    }
    // A reference against nothing is a reference or nothing.
    const option =
      isRefType(this.typing(), then) && otherwise === "null"
        ? this.ctx.tables().typing.unionType([then, "null"])
        : isRefType(this.typing(), otherwise) && then === "null"
          ? this.ctx.tables().typing.unionType([otherwise, "null"])
          : undefined;
    if (option !== undefined) {
      this.coerce(e.then, then, option, "");
      this.coerce(e.else, otherwise, option, "");
      return option;
    }
    // A side that borrows can't give a copy of a value that is only moved, so the other is lent too.
    const lent = this.lentBeside(e, then, otherwise);
    if (lent !== undefined) {
      this.coerce(e.then, then, lent, "");
      this.coerce(e.else, otherwise, lent, "");
      return lent;
    }
    if (isRefType(this.typing(), then) || isRefType(this.typing(), otherwise)) {
      then = this.coercion().copiedOut(e.then, then);
      otherwise = this.coercion().copiedOut(e.else, otherwise);
    }
    if (then === otherwise) return then;
    if (
      wanted !== undefined &&
      isDyn(this.typing(), wanted) &&
      this.typing().callableOf.has(this.typing().rec(wanted).of)
    ) {
      const fitsBranch = (b: Type): boolean =>
        b === wanted ||
        kindOf(this.typing(), b) === "closure" ||
        this.coercion().relaying(b, wanted);
      if (fitsBranch(then) && fitsBranch(otherwise)) {
        this.coerceAs(e.then, then, wanted, "expr.typeNotAssignable", []);
        this.coerceAs(e.else, otherwise, wanted, "expr.typeNotAssignable", []);
        return wanted;
      }
    }
    if (
      isDyn(this.typing(), otherwise) &&
      this.typing().callableOf.has(this.typing().rec(otherwise).of) &&
      (this.coercion().relaying(then, otherwise) ||
        (kindOf(this.typing(), then) === "closure" &&
          this.ctx
            .tables()
            .typing.fits(
              then,
              this.typing().callableOf.get(this.typing().rec(otherwise).of)!,
            )))
    ) {
      this.coerceAs(e.then, then, otherwise, "expr.typeNotAssignable", []);
      return otherwise;
    }
    if (
      isDyn(this.typing(), then) &&
      this.typing().callableOf.has(this.typing().rec(then).of) &&
      (this.coercion().relaying(otherwise, then) ||
        (kindOf(this.typing(), otherwise) === "closure" &&
          this.ctx
            .tables()
            .typing.fits(
              otherwise,
              this.typing().callableOf.get(this.typing().rec(then).of)!,
            )))
    ) {
      this.coerceAs(e.else, otherwise, then, "expr.typeNotAssignable", []);
      return then;
    }
    if (this.operations().meetsApart(e, then, otherwise))
      return bothSides<C, Expressions<C>>(this, e, then, otherwise);
    // A tuple of literals, as `as const` writes one, beside a tuple it fits is that tuple, since a
    // union of tuples can't be destructured.
    if (this.typing().isTuple(then) && this.typing().isTuple(otherwise)) {
      const wider =
        this.ctx.tables().typing.fits(otherwise, then) &&
        !this.operations().shedsUnasked(e, otherwise, then)
          ? then
          : this.ctx.tables().typing.fits(then, otherwise) &&
              !this.operations().shedsUnasked(e, then, otherwise)
            ? otherwise
            : undefined;
      if (wider !== undefined) {
        this.coerce(e.then, then, wider, "");
        this.coerce(e.else, otherwise, wider, "");
        return wider;
      }
    }
    // An object beside one it fits with no field left behind, as `{}` beside a type of optional
    // fields, is that type, since the union of the two would be read as either.
    const holding =
      this.operations().holdingAll(then, otherwise) &&
      !this.operations().shedsUnasked(e, otherwise, then)
        ? then
        : this.operations().holdingAll(otherwise, then) &&
            !this.operations().shedsUnasked(e, then, otherwise)
          ? otherwise
          : this.operations().standsFor(then, otherwise)
            ? then
            : this.operations().standsFor(otherwise, then)
              ? otherwise
              : this.leftNothing(e.then, then)
                ? otherwise
                : this.leftNothing(e.else, otherwise)
                  ? then
                  : undefined;
    if (holding !== undefined) {
      const key = "expr.typeNotAssignable";
      this.coerceAs(e.then, then, holding, key, []);
      this.coerceAs(e.else, otherwise, holding, key, []);
      return holding;
    }
    return bothSides<C, Expressions<C>>(this, e, then, otherwise);
  }

  // The shared reference both sides of a `?:` are lent as, when one is a reference to a value that
  // can't be copied and the other such a value. A loop reads one holding a `Cell` where it lives,
  // keeping what a side makes, so that is lent only beside a place.
  private lentBeside(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
    a: Type,
    b: Type,
  ): Type | undefined {
    if (isRefType(this.typing(), a) === isRefType(this.typing(), b))
      return undefined;
    const [ref, other] = isRefType(this.typing(), a) ? [a, b] : [b, a];
    const to = this.typing().rec(ref as RefType).to;
    if (!this.ctx.tables().typing.holdsMoveOnly(to)) return undefined;
    const beside: Ref<Expr> = isRefType(this.typing(), a) ? e.else : e.then;
    if (
      this.ctx.tables().typing.changesApart(to) &&
      !this.builtins().rooted(beside)
    )
      return undefined;
    const common = this.ctx.tables().typing.fits(other, to)
      ? to
      : this.ctx.tables().typing.fits(to, other)
        ? other
        : undefined;
    return common !== undefined
      ? this.ctx.tables().typing.refType(common, false)
      : undefined;
  }

  // Whether a check left nothing of a value of a type parameter's, which reads as `never`.
  private leftNothing(this: Mut<this>, e: Ref<Expr>, type: Type): boolean {
    return type === "never" && this.operations().beforeChecks(e) !== undefined;
  }

  // `fn !== null` or `fn === null` (either order) for a `@weak declare function`: tests whether
  // the weak external symbol resolved at link time.
  /** @throws {CompileError} */
  private weakPresence(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): boolean {
    if (e.op !== "===" && e.op !== "!==") return false;
    const ident: Ref<Expr> | undefined =
      e.left.kind === "ident" && e.right.kind === "null"
        ? e.left
        : e.right.kind === "ident" && e.left.kind === "null"
          ? e.right
          : undefined;
    if (ident === undefined || ident.kind !== "ident") return false;
    if (this.ctx.lookup(ident.name, undefined) !== undefined) return false;
    const fId = this.ctx.byName().get(ident.name);
    if (fId === undefined) return false;
    const b = this.ctx.view().arenas.bodyOf(fId);
    if (b.foreign !== true || b.weak !== true) return false;
    const instance = this.ctx.instanceOf(fId, undefined);
    this.ctx.tables().weakTests.set(e.id, {
      instance,
      when: e.op === "!==",
    });
    return true;
  }

  /** @throws {CompileError} */
  binaryValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Type {
    if (this.receivers().presence(e)) return "boolean";
    if (this.weakPresence(e)) return "boolean";
    // The migration lint rewrites loose equality to strict, so native code never uses it.
    if (e.op === "==" || e.op === "!=")
      throw catalogued("E0802", "expr.looseEquality", [e.op], e.start, e.end);
    if (e.op === "&&" || e.op === "||") {
      // The right side runs only when the left is true, for `&&`, or false, for `||`.
      const left = this.operand(e.left);
      const proven = this.ctx.proves(e.left);
      const facts = e.op === "&&" ? proven.yes : proven.no;
      if (ruledOut(facts)) {
        if (this.ctx.instance().unrun === undefined)
          this.ctx.instance().unrun = new NodeSet<Expr>();
        this.ctx.instance().unrun?.addId(e.right.id);
      }
      const right = this.expecting().valueAssuming(facts, e.right, true);
      return binaryType(this.ctx.tables().typing, e.op, left, right, {
        start: e.start,
        end: e.end,
      });
    }
    if (e.op === "===" || e.op === "!==") {
      try {
        const t = this.compared(e);
        this.asksKind(e.left, e.right);
        this.asksKind(e.right, e.left);
        return t;
      } catch (err) {
        // A check against `null` or a literal that a narrowed variable can't be is redundant, as
        // TypeScript allows, so the variable is compared as declared.
        const redundant =
          err instanceof CompileError &&
          (err.code === "E0112" ||
            (err.code === "E0801" &&
              (writtenEmpty(e.left, this.ctx.locals()) ||
                writtenEmpty(e.right, this.ctx.locals()))));
        if (!redundant || !this.coercion().asDeclared(e)) throw err;
        return this.compared(e);
      }
    }
    if (e.op === "instanceof")
      return instanceofCheck<C, Expressions<C>>(e, this);
    if (e.op === "**") {
      const left = this.operand(e.left);
      const right = this.operand(e.right);
      return this.operations().power(e.left, left, e.right, right, e);
    }
    if (e.op === "??") return this.operations().orElse(e);
    if (e.op === "in" && e.left.kind === "privateName")
      return this.brandCheck(e, e.left.name);
    if (e.op === "in") {
      if (e.right.kind === "ident") this.ctx.exprsState.objects.add(e.right.id);
      const tested = this.value(e.right);
      if (this.typing().isPoison(tested)) return "boolean";
      this.ctx.exprsState.once.add(e.right.id);
      if (this.expecting().dictOf(tested) !== undefined) {
        const key = this.expecting().dictKey(e.left);
        const made = this.receivers().dictCall(e, e.right, "has", [key]);
        return this.typeOf(made);
      }
      return keyCheck<C, Expressions<C>>(e, this);
    }
    if (!SUPPORTED_OPERATORS.has(e.op))
      throw catalogued(
        "E0801",
        "expr.operatorUnsupported",
        [e.op],
        e.start,
        e.end,
      );
    if (e.op === "<" || e.op === "<=" || e.op === ">" || e.op === ">=") {
      const ordered = this.ordering(e);
      if (ordered !== undefined) return ordered;
    }
    const left = this.operand(e.left);
    const right = this.operand(e.right);
    if (e.op === "-" && this.isStdDate(left) && this.isStdDate(right)) {
      this.ctx.exprsState.once.add(e.left.id);
      this.ctx.exprsState.once.add(e.right.id);
      return this.dateBinary(e);
    }
    if (
      e.op === "+" &&
      (this.operations().displays(left) || this.operations().displays(right)) &&
      (stringLike(this.ctx.tables().typing, left) ||
        stringLike(this.ctx.tables().typing, right))
    ) {
      const shown = binaryWith(
        e,
        this.operations().displayed(e.left, left),
        this.operations().displayed(e.right, right),
      );
      const made = this.ctx.tables().rewrites.replace(e, shown);
      return this.value(made);
    }
    if (
      e.op === "+" &&
      (stringLike(this.ctx.tables().typing, left) ||
        stringLike(this.ctx.tables().typing, right) ||
        enumText(this.ctx.tables().typing, left) ||
        enumText(this.ctx.tables().typing, right))
    )
      return this.operations().join(e.left, left, e.right, right);
    const [a, b] = this.operations().sameNumbers(
      e.left,
      left,
      e.right,
      right,
      false,
    );
    const compares =
      e.op === "<" || e.op === "<=" || e.op === ">" || e.op === ">=";
    const sides: [Type, Type] = compares ? this.besideNumber(e, a, b) : [a, b];
    return binaryType(
      this.ctx.tables().typing,
      e.op,
      sides[0],
      sides[1],
      {
        start: e.start,
        end: e.end,
      },
      operandSpan(e.left),
      operandSpan(e.right),
    );
  }

  // `<`, `<=`, `>` and `>=` between instances of a class with `compare`, as `@derive(Ord)` writes,
  // compare what it gives with 0; between tuples, element by element in order. Nothing for other
  // operands, whose check is kept for the next read of them.
  /** @throws {CompileError} */
  ordering(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Type | undefined {
    const left = this.value(e.left);
    const right = this.value(e.right);
    const l = this.operations().unfoldedThrough(left);
    const r = this.operations().unfoldedThrough(right);
    this.ctx.exprsState.once.add(e.left.id);
    this.ctx.exprsState.once.add(e.right.id);
    if (this.isStdDate(l) && this.isStdDate(r)) return this.dateBinary(e);
    const same =
      this.ctx.tables().typing.fits(l, r) ||
      this.ctx.tables().typing.fits(r, l);
    const classes =
      isClassType(this.typing(), l) && isClassType(this.typing(), r);
    const tuples =
      this.typing().isTuple(l) &&
      this.typing().isTuple(r) &&
      this.ctx.tables().typing.lower(l) === this.ctx.tables().typing.lower(r);
    if (!classes && !tuples) return undefined;
    if (classes && (!same || !this.expecting().orders(l))) {
      throw new CompileError(
        "E0103",
        `operator '${e.op}' orders instances through 'compare(other: Ref<this>): i64', which '${this.typing().show(l)}' doesn't have; add one, or '@derive(Ord)'`,
        e.start,
        e.end,
      );
    }
    if (tuples && this.typing().tailOf(l as ObjectType).length > 0)
      return undefined;
    this.ctx.exprsState.once.delete(e.left.id);
    this.ctx.exprsState.once.delete(e.right.id);
    const at = { start: e.start, end: e.end };
    // `a > b` is `b < a`, so only `<` and `<=` are built.
    const swap = e.op === ">" || e.op === ">=";
    const strict = e.op === "<" || e.op === ">";
    const a: Ref<Expr> = swap ? e.right : e.left;
    const b: Ref<Expr> = swap ? e.left : e.right;
    let made: Expr;
    if (classes) {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: renumbered(cloneExpr(a), this.ctx.tables().ids),
        name: "compare",
        optional: false,
        ...at,
      };
      const call: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee,
        typeArgs: [],
        args: [renumbered(cloneExpr(b), this.ctx.tables().ids)],
        optional: false,
        ...at,
      };
      const zero: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "int",
        value: 0n,
        ...at,
      };
      const op: BinaryOp = strict ? "<" : "<=";
      made = { id: e.id, kind: "binary", op, left: call, right: zero, ...at };
    } else {
      // Each side is read once per element, so it has to be a place, whose reads repeat nothing.
      if (!this.place(a) || !this.place(b))
        throw new CompileError(
          "E0103",
          `operator '${e.op}' compares tuples element by element, reading each side more than once, so each has to be a variable or a field; declare a 'const' for the other`,
          e.start,
          e.end,
        );
      made = this.tupleOrder(
        a,
        b,
        this.typing().elementsOf(l as ObjectType).length,
        strict,
        e.start,
        e.end,
      );
    }
    const replaced = this.ctx.tables().rewrites.replace(e, made);
    return this.value(replaced);
  }

  // Whether `t` is the standard library's `Date` (or a subclass of it), through references,
  // aliases, or concrete type parameters, excluding any user-declared `class Date`.
  /** @throws {CompileError} */
  private isStdDate(this: Mut<this>, t: Type): boolean {
    const unwrapped = this.operations().unfoldedThrough(t);
    const compared = this.operations().comparedAs(unwrapped);
    const inner = this.operations().unfoldedThrough(compared);
    if (!isClassType(this.typing(), inner)) return false;
    let cur: ClassType | undefined = inner as ClassType;
    while (cur !== undefined) {
      const rec = this.typing().rec(cur);
      const name = rec.name;
      const hasGeneric = rec.generic !== undefined;
      const base = rec.base;
      if (
        (name === "Date" || name === "std Date") &&
        !hasGeneric &&
        this.expecting().clsNode(cur).start >= STD_BASE
      )
        return true;
      cur = base;
    }
    return false;
  }

  // Rewrites a relational comparison or subtraction between two `Date`s to operate on their
  // millisecond timestamps (`a.getTime() <op> b.getTime()`).
  /** @throws {CompileError} */
  private dateBinary(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Type {
    const leftCall = this.dateTimeCall(e.left);
    const rightCall = this.dateTimeCall(e.right);
    const made = binaryWith(e, leftCall, rightCall);
    const replaced = this.ctx.tables().rewrites.replace(e, made);
    return this.value(replaced);
  }

  private dateTimeCall(this: Mut<this>, x: Ref<Expr>): Expr {
    const at = { start: x.start, end: x.end };
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(x),
      name: "getTime",
      optional: false,
      ...at,
    };
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee,
      typeArgs: [],
      args: [],
      optional: false,
      ...at,
    };
  }

  // Whether tuple `a` comes before `b`: by their first element, or, when neither comes first, by
  // the rest in turn. The last element decides with `<=` unless `strict`.
  private tupleOrder(
    this: Mut<this>,
    a: Ref<Expr>,
    b: Ref<Expr>,
    count: usize,
    strict: boolean,
    start: usize,
    end: usize,
  ): Expr {
    if (count === 0)
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "bool",
        value: !strict,
        start,
        end,
      };
    const lastOp: BinaryOp = strict ? "<" : "<=";
    let out: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "binary",
      op: lastOp,
      left: this.tupleElement(a, count - 1, start, end),
      right: this.tupleElement(b, count - 1, start, end),
      start,
      end,
    };
    for (let i = count - 1; i > 0; i--) {
      const before: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "binary",
        op: "<",
        left: this.tupleElement(a, i - 1, start, end),
        right: this.tupleElement(b, i - 1, start, end),
        start,
        end,
      };
      const after: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "binary",
        op: "<",
        left: this.tupleElement(b, i - 1, start, end),
        right: this.tupleElement(a, i - 1, start, end),
        start,
        end,
      };
      const notAfter: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "unary",
        op: "!",
        operand: after,
        start,
        end,
      };
      const tie: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "binary",
        op: "&&",
        left: notAfter,
        right: out,
        start,
        end,
      };
      out = {
        id: nextId(this.ctx.tables().ids),
        kind: "binary",
        op: "||",
        left: before,
        right: tie,
        start,
        end,
      };
    }
    return out;
  }

  // Element `i` of tuple `x`, read from a fresh copy of it.
  private tupleElement(
    this: Mut<this>,
    x: Ref<Expr>,
    i: usize,
    start: usize,
    end: usize,
  ): Expr {
    const index: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "int",
      value: BigInt(i),
      start,
      end,
    };
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "index",
      object: renumbered(cloneExpr(x), this.ctx.tables().ids),
      index,
      optional: false,
      start,
      end,
    };
  }

  // `===` between values holding objects, arrays or instances compares them by value, as Fish's
  // Eq does, where TypeScript compares objects by identity: every part has to compare, and the
  // wider value is compared as the narrower.
  /** @throws {CompileError} */
  equality(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Type | undefined {
    const left = this.value(e.left);
    const right = this.value(e.right);
    this.ctx.exprsState.once.add(e.left.id);
    this.ctx.exprsState.once.add(e.right.id);
    const l = this.operations().unfoldedThrough(left);
    const r = this.operations().unfoldedThrough(right);
    if (!objectsMeet(this.ctx.tables().typing, l, r)) return undefined;
    this.ctx.exprsState.once.delete(e.left.id);
    this.ctx.exprsState.once.delete(e.right.id);
    for (const t of [l, r]) {
      const part = this.receivers().unequalPart(t);
      if (part !== undefined)
        throw catalogued(
          "E0112",
          "expr.uncomparable",
          [
            this.typing().show(part),
            e.op,
            this.operations().uncomparable(part),
          ],
          e.start,
          e.end,
        );
    }
    // A comparison over type parameters is checked again in each instance, once they're concrete.
    if (
      openParam(this.ctx.tables().typing, l, true) !== undefined ||
      openParam(this.ctx.tables().typing, r, true) !== undefined
    )
      return "boolean";
    // A type parameter is compared as the type it stands for in this instance, and a union
    // holding one as the union that flattens into.
    const cl = this.operations().comparedAs(l);
    const cr = this.operations().comparedAs(r);
    const common = this.ctx.tables().typing.fits(cl, cr)
      ? cr
      : this.ctx.tables().typing.fits(cr, cl)
        ? cl
        : undefined;
    // Two unions that share a member compare as unions do, member by member.
    const overlap = this.operations().membersOverlap(cl, cr);
    if (common === undefined && !overlap)
      throw catalogued(
        "E0112",
        "expr.noOverlap",
        [this.typing().show(l), this.typing().show(r)],
        e.start,
        e.end,
      );
    // A reference is compared through, reading the value it borrows.
    const a = this.coercion().loaded(e.left, left);
    const b = this.coercion().loaded(e.right, right);
    if (common !== undefined && a !== common)
      this.coerce(e.left, a, common, "");
    if (common !== undefined && b !== common)
      this.coerce(e.right, b, common, "");
    return "boolean";
  }

  // The reference a field declared as `held` holds, itself or in an Option, when the shared
  // reference `to` wants, itself or in an Option, points at exactly what that one does, whichever
  // lifetimes the two are written with.
  private heldReference(
    this: Mut<this>,
    held: Type,
    to: Type,
  ): Type | undefined {
    const from = this.typing().optionRef(held) ?? held;
    const a = recOf(this.typing(), from);
    const b = recOf(this.typing(), this.typing().optionRef(to) ?? to);
    if (a?.kind !== "ref" || b?.kind !== "ref" || b.mutable) return undefined;
    const [pointed, wanted] = [a.to, b.to];
    return this.ctx.tables().typing.sameLowered(pointed, wanted) &&
      this.ctx.tables().typing.sameLowered(wanted, pointed)
      ? from
      : undefined;
  }

  // What the variable `e`, narrowed to `type`, reads as where `to` wants what its reference was
  // declared to point at, and it, `to` or what it points at is an Option: the reference, still in
  // the Option it is declared as unless a check found one there.
  private declaredReference(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
  ): Type | undefined {
    if (e.kind !== "ident") return undefined;
    const typing = this.typing();
    const option = typing.optionRef(type);
    if (option === undefined && !isRefType(typing, type)) return undefined;
    const local = this.ctx.held().locals.getById(e.id);
    if (local === undefined) return undefined;
    const declared = this.ctx.view().arenas.localOf(local).type;
    const r = typing.recOf(declared);
    const inOption =
      typing.optionRef(declared) !== undefined ||
      (r?.kind === "ref" && typing.optionRef(r.to) !== undefined);
    if (!inOption && typing.optionRef(to) === undefined) return undefined;
    const held = this.heldReference(declared, to);
    const read = held !== undefined && option !== undefined ? declared : held;
    return read === type ? undefined : read;
  }

  // What the variable `e` names is declared as, when the reference `to` points at all of it: for a
  // shared one, when that is an Option of a reference in this instance, and in an async function
  // whatever it is, unless it holds a reference and `to` is mutable.
  private wholeOption(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Type,
  ): Type | undefined {
    if (e.kind !== "ident") return undefined;
    const r = recOf(this.typing(), to);
    if (r?.kind !== "ref") return undefined;
    const target = this.ctx.tables().typing.lower(r.to);
    if (
      this.ctx.st.async
        ? r.mutable && this.typing().holdsRef(target)
        : r.mutable || this.typing().optionRef(target) === undefined
    )
      return undefined;
    const local = this.ctx.held().locals.getById(e.id);
    if (local === undefined) return undefined;
    const declared = this.ctx.view().arenas.localOf(local).type;
    return this.ctx.tables().typing.lower(declared) === target
      ? declared
      : undefined;
  }

  // What a narrowed `unknown` is read as instead where `to` doesn't take the type it is narrowed
  // to: the type its predicate named, or what it was before, as TypeScript takes it for both.
  private readOther(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
  ): Type | undefined {
    if (!this.typing().readsOthers) return undefined;
    if (e.kind !== "ident" && e.kind !== "member") return undefined;
    if (isRefType(this.typing(), to) && this.typing().rec(to).mutable)
      return undefined;
    const wanted = this.pointee(to);
    const now = this.pointee(type);
    if (this.ctx.tables().typing.fits(now, wanted)) return undefined;
    return this.ctx.alsoRead(e).find((t) => {
      const read = this.pointee(t);
      return this.ctx.tables().typing.fits(read, wanted);
    });
  }

  private assumedOther(
    this: Mut<this>,
    proven: Facts,
    e: Ref<Expr>,
    type: Type,
    wanted: Type | undefined,
  ): Type {
    if (
      wanted === undefined ||
      !this.typing().readsOthers ||
      this.ctx.tables().typing.fits(type, wanted)
    )
      return type;
    this.ctx.assumeFacts(proven);
    try {
      const other = this.readOther(e, type, wanted);
      if (other !== undefined) {
        this.ctx.types().set(e, other);
        return other;
      }
      return type;
    } finally {
      this.ctx.forgetFacts();
    }
  }

  // A brand a guard found equal to one of some literals is one of them beside a literal.
  readBeside(this: Mut<this>, e: Ref<Expr>, type: Type, beside: Type): Type {
    if (
      kindOf(this.typing(), type) !== "brand" ||
      (e.kind !== "ident" && e.kind !== "member")
    )
      return type;
    const bk = kindOf(this.typing(), beside);
    if (bk !== "literal" && bk !== "union") return type;
    const other = this.ctx.alsoRead(e).find((t) => {
      const read = this.pointee(t);
      return this.ctx.tables().typing.fits(beside, read);
    });
    if (other === undefined) return type;
    this.ctx.types().set(e, other);
    return this.coercion().loaded(e, other);
  }

  // The two sides of a comparison, a number a guard turned into another kind read as it is held
  // beside a number of that kind.
  private besideNumber(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    left: Type,
    right: Type,
  ): [Type, Type] {
    if (left === right || !isNumeric(left) || !isNumeric(right))
      return [left, right];
    const l = this.numberBeside(e.left, right);
    if (l !== undefined) return [l, right];
    return [left, this.numberBeside(e.right, left) ?? right];
  }

  private numberBeside(
    this: Mut<this>,
    e: Ref<Expr>,
    beside: Type,
  ): Type | undefined {
    if (!this.typing().readsOthers) return undefined;
    if (e.kind !== "ident" && e.kind !== "member") return undefined;
    const held = this.ctx.alsoRead(e).find((t) => this.pointee(t) === beside);
    if (held === undefined) return undefined;
    this.ctx.types().set(e, held);
    return this.coercion().loaded(e, held);
  }

  private pointee(t: Type): Type {
    return isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
  }

  // A value meeting a declared type must fit it. A wider one is copied down to it, except
  // that a fresh object literal may not name extra properties, as in TypeScript.
  /** @throws {CompileError} */
  coerce(
    this: Mut<this>,
    given: Ref<Expr>,
    type: Type,
    to: Type,
    message: string,
  ): void {
    if (this.typing().isPoison(type) || this.typing().isPoison(to)) return;
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.coerceNow(now, type, to, message);
    else this.coerceNow(given, type, to, message);
    // Converted, a value of two recursive types is copied into new blocks, which one never copied
    // can't be.
    if (type === to || typeof to === "string") return;
    const lent = this.typing().recRef(to);
    const into = lent.kind === "ref" ? lent.to : to;
    const from = this.pointee(type);
    if (from === into || typeof from === "string" || typeof into === "string")
      return;
    if (this.typing().takesWhole(from, into)) return;
    if (this.typing().holdsMoveOnly(into))
      this.refuseRebuilt(from, into, given);
  }

  /** @throws {CompileError} */
  private refuseRebuilt(
    this: Mut<this>,
    from: Type,
    to: Type,
    at: Ref<Expr>,
  ): void {
    if (this.ctx.tables().typing.rebuilds(from, to))
      throw catalogued(
        "E0101",
        "expr.neverRebuilt",
        [this.typing().show(from), this.typing().show(to)],
        at.start,
        at.end,
      );
  }

  // Whether a member is read out of a value whose type is a type parameter, or a union that may
  // hold one, however many fields out.
  private belowBound(e: Ref<Expr>): boolean {
    if (e.kind !== "member") return false;
    const held = this.ctx.held().types.get(e.object);
    const t = held !== undefined ? this.pointee(held) : undefined;
    const kind = kindOf(this.typing(), t);
    return kind === "param" || kind === "union" || this.belowBound(e.object);
  }

  // Read through a parameter's bound, a field is converted from the type its argument holds.
  /** @throws {CompileError} */
  private refuseRebuiltField(this: Mut<this>, e: Ref<Expr>, type: Type): void {
    if (typeof type === "string" || !this.belowBound(e)) return;
    if (!this.typing().holdsMoveOnly(type)) return;
    const own = this.coercion().concreteType(e);
    if (own !== undefined) this.refuseRebuilt(own, this.pointee(type), e);
  }

  /** @throws {CompileError} */
  coerceNow(
    this: Mut<this>,
    e: Ref<Expr>,
    given: Type,
    to: Type,
    message: string,
  ): void {
    if (this.typing().isPoison(given) || this.typing().isPoison(to)) return;
    let type = given;
    const other = this.readOther(e, type, to);
    if (other !== undefined) {
      this.ctx.types().set(e, other);
      type = other;
    }
    const tk = kindOf(this.typing(), to);
    const wants = tk === "ref" ? (to as RefType) : this.typing().optionRef(to);
    if (wants !== undefined && this.typing().refMutable(wants))
      this.expecting().lendsShared(e);
    if (
      (e.kind === "ident" || e.kind === "member") &&
      (this.typing().isUnknown(to) ||
        (wants !== undefined &&
          this.typing().isUnknown(this.typing().refTo(wants))))
    ) {
      const held = this.ctx.lentUnknown(e, wants !== undefined);
      const low = this.ctx.tables().typing.lower(type);
      if (
        held !== undefined &&
        held !== type &&
        (wants === undefined || low === "f64" || low === "f32")
      ) {
        if (e.kind === "member") this.ctx.instance().narrowedFields?.delete(e);
        this.ctx.types().set(e, held);
        type = held;
      }
    }
    // Lent as a whole, an Option of a `Mut` is the slot it is in, as declared.
    if (wants !== undefined && this.ctx.exprsState.readShared.has(e.id)) {
      const slot = this.typing().refTo(wants);
      if (
        slot !== type &&
        this.ctx.tables().typing.optionRef(slot) !== undefined &&
        this.ctx.tables().typing.readShared(slot) === type
      ) {
        this.ctx.types().set(e, slot);
        type = slot;
      }
    }
    // A tuple's length is a 'usize', and also the literal of its count where that is known, as
    // in 'const n: 2 = t.length'.
    if (tk === "literal" && this.coercion().tupleLength(e) === to) {
      this.ctx.types().set(e, to);
      return;
    }
    // A reference field a check narrowed hands on the reference it holds where what that one
    // points at is wanted: narrowed and widened back, it would point at a copy made here.
    const declared =
      e.kind === "member" && isRefType(this.typing(), type)
        ? this.ctx.instance().narrowedFields?.get(e)
        : undefined;
    const handed =
      declared !== undefined ? this.heldReference(declared, to) : undefined;
    if (handed !== undefined && handed !== type) {
      if (handed === declared) this.ctx.instance().narrowedFields?.delete(e);
      this.ctx.types().set(e, handed);
      type = handed;
    }
    // So does a variable, where it holds its reference in an Option or goes into one.
    const known = this.declaredReference(e, type, to);
    if (known !== undefined) {
      this.ctx.types().set(e, known);
      type = known;
    }
    // So does a variable holding an Option of a reference, where a reference to that whole Option
    // is wanted: the reference a check found in it has no such Option to point at. An async
    // function lends any variable so, since it can't keep the copy.
    const whole = this.wholeOption(e, to);
    if (whole !== undefined && whole !== type) {
      this.ctx.types().set(e, whole);
      type = whole;
    }
    // A reference that changes its value's form points at a copy in a slot of the function,
    // which an async function loses each time it stops.
    if (
      this.ctx.st.async &&
      isRefType(this.typing(), to) &&
      !isRefType(this.typing(), type)
    ) {
      const target = this.typing().refTo(to as RefType);
      if (
        this.ctx.tables().typing.lower(type) !==
          this.ctx.tables().typing.lower(target) &&
        this.ctx.tables().typing.fits(type, target)
      )
        throw unsupported(
          "unsupported.referencesConvertValueInsideAsyncFunctions",
          e,
        );
    }
    // `unsafe { expr }` is `expr`, which meets the type itself.
    if (e.kind === "unsafe") {
      this.coerce(e.expr, type, to, message);
      if (type !== to) {
        const coerced = this.ctx.held().coercions.get(e.expr);
        const arg8913_1 =
          coerced !== undefined ? coerced : this.ctx.held().types.get(e.expr)!;
        this.ctx.types().set(e, arg8913_1);
      }
      return;
    }
    // A widening `as`, a `satisfies` or a needless `!` around a `?:` lends the place either side
    // chooses, as the `?:` alone does; lent as a whole, it would lend a copy no borrow keeps track of.
    if (
      (tk === "ref" || this.typing().optionRef(to) !== undefined) &&
      this.coercion().handsOnChoice(e) &&
      (e.kind === "as" || e.kind === "satisfies" || e.kind === "nonNull")
    ) {
      const inner = this.ctx.tables().rewrites.current(cloneExpr(e.expr));
      this.ctx.coercions().delete(e);
      this.ctx.coercions().delete(inner);
      // What is lent is the operand, so a message naming the wrapper's type names the operand's.
      const named = this.typing().show(type);
      const lent = this.typing().show(this.ctx.held().types.get(inner)!);
      const said = message.startsWith(MISMATCH)
        ? `${message.slice(0, (message.length as i64) - 1)}\u0001${named}\u0002${lent}\u0000`
        : message;
      this.coerce(inner, this.ctx.held().types.get(inner)!, to, said);
      const coerced = this.ctx.held().coercions.get(inner);
      this.ctx
        .types()
        .set(
          e,
          coerced !== undefined ? coerced : this.ctx.held().types.get(inner)!,
        );
      return;
    }
    // A recursive type's value meeting another type is the type it stands for, read out of
    // its block.
    const held = recOf(this.typing(), type);
    const heldKind = held?.kind;
    const heldOf =
      held !== undefined && held.kind === "recursive" ? held.of : undefined;
    const within =
      held !== undefined && held.kind === "param" && held.within === true
        ? held.concrete
        : undefined;
    if (
      heldOf !== undefined &&
      type !== to &&
      !(tk === "union" && unionHolds(this.typing(), to, type))
    ) {
      this.ctx.coercions().delete(e);
      this.coerce(e, heldOf, to, message);
      if (!this.ctx.held().coercions.has(e))
        this.ctx.coercions().set(e, heldOf);
      return;
    }
    // At a definition, a type parameter bounded by a union or primitive meets types as its bound.
    if (heldKind === "param" && within !== undefined && type !== to) {
      this.coerce(e, within, to, message);
      return;
    }
    // A value meeting a recursive type meets the type it stands for, then moves into a block.
    const recursive = recOf(this.typing(), to);
    const toOf =
      recursive !== undefined && recursive.kind === "recursive"
        ? recursive.of
        : undefined;
    if (toOf !== undefined && type !== to) {
      this.coerce(e, type, toOf, message);
      this.ctx.coercions().set(e, to);
      return;
    }
    // A derived `equals` lends its argument to the base's, which reads the embedded base.
    const from = isRefType(this.typing(), type)
      ? this.typing().rec(type).to
      : undefined;
    const into = isRefType(this.typing(), to)
      ? this.typing().rec(to).to
      : undefined;
    const toMutable =
      isRefType(this.typing(), to) && this.typing().rec(to).mutable;
    const at = writtenSpan(this.ctx.view().files, {
      start: e.start,
      end: e.end,
    });
    if (
      this.ctx.view().upcasts.has(`${at.start}:${at.end}`) &&
      into !== undefined &&
      !toMutable &&
      from !== undefined &&
      isClassType(this.typing(), from) &&
      isClassType(this.typing(), into) &&
      this.typing().derives(from, into)
    )
      return;
    if (toMutable && this.coercion().heldApart(e, from))
      throw catalogued(
        "E0101",
        "expr.lendHeldApart",
        [this.typing().show(from!)],
        e.start,
        e.end,
      );
    // A mutable reference lent on must be reachable only through mutable references.
    if (
      toMutable &&
      isRefType(this.typing(), type) &&
      this.typing().rec(type).mutable &&
      this.builtins().rooted(e) &&
      this.place(e)
    )
      this.changeable(e, "mutably borrow");
    this.ctx.relends(e, to);
    if (
      type === to ||
      this.ctx.tables().typing.sameLowered(type, to) ||
      this.ctx.tables().typing.sameCallable(type, to) ||
      (from !== undefined &&
        isRefType(this.typing(), to) &&
        this.coercion().lendsWider(e, from, to))
    )
      return;
    // An array literal takes the array of JS values it meets element by element, as any does.
    if (
      e.kind === "array" &&
      tk === "array" &&
      this.interop().holdsJs(to) &&
      this.builtins().literalArray(e, type, to)
    )
      return;
    // An Option or array of JS values takes what each of its members would.
    if (
      tk !== "block" &&
      this.interop().holdsJs(to) &&
      !this.ctx.tables().typing.fits(type, to) &&
      this.passesJs(type, to)
    ) {
      this.ctx.coercions().set(e, to);
      return;
    }
    // Any value that crosses to JS is a JsValue there, as TypeScript's 'any' takes anything, and
    // a Fish value of a shape's fields becomes a new JS object of that shape.
    if (isJsValueType(this.typing(), to)) {
      // A borrowed handle passes as the handle, counted again.
      if (from !== undefined && isJsValueType(this.typing(), from)) type = from;
      const shape = this.typing().jsShape(to);
      if (
        shape !== undefined
          ? this.interop().takesShape(type, shape)
          : this.typing().uncrossable(type, true) === undefined
      ) {
        this.ctx.coercions().set(e, to);
        return;
      }
      const field =
        shape !== undefined
          ? this.interop().missingField(type, shape)
          : undefined;
      throw field !== undefined && field !== ""
        ? catalogued("E0101", "expr.because", [message, field!], e.start, e.end)
        : new CompileError("E0101", message, e.start, e.end);
    }
    // A literal meets a refinement as its base, once its value is checked.
    const refining = recOf(this.typing(), to);
    if (
      refining?.kind === "brand" &&
      refining.refine !== undefined &&
      this.coercion().refinedLiteral(e, to)
    ) {
      this.coerce(e, type, refining.base, message);
      return;
    }
    if (this.typing().isOption(to)) {
      const innerOpt = this.receivers().held(to as UnionType);
      const optRefining = recOf(this.typing(), innerOpt);
      if (
        optRefining?.kind === "brand" &&
        optRefining.refine !== undefined &&
        this.coercion().refinedLiteral(e, innerOpt)
      ) {
        this.coerce(e, type, optRefining.base, message);
        this.ctx.coercions().set(e, to);
        return;
      }
    }
    if (this.adapt(e, to)) return;
    type = this.operations().adaptFields(e, type, to);
    if (type === to) return;
    if (this.builtins().literalArray(e, type, to)) return;
    // A `?:` that doesn't fit as a whole, as two string literals don't fit a union of literals
    // once joined as a 'string', fits when each side does. A literal side names its own member of
    // a union, which one joined with the other side may not.
    if (
      e.kind === "conditional" &&
      (!this.ctx.tables().typing.fits(type, to) ||
        (kindOf(this.typing(), to) === "union" &&
          (writesObject(e.then) || writesObject(e.else))))
    ) {
      this.coercion().coerceSides(e, to, message);
      this.ctx.types().set(e, to);
      return;
    }
    // So does each arm of a `match`.
    if (
      e.kind === "match" &&
      kindOf(this.typing(), to) === "union" &&
      writesObject(e) &&
      this.ctx.tables().typing.fits(type, to)
    ) {
      this.coercion().coerceArms(e, to, message);
      this.ctx.types().set(e, to);
      return;
    }
    if (isNumeric(type) && isNumeric(to)) {
      const fixes = numericConversionFix(e, type, to);
      const err = catalogued(
        "E0101",
        "expr.convertWithAs",
        [message, this.typing().show(to)],
        e.start,
        e.end,
      );
      throw fixes.length > 0 ? withFixes(err, fixes) : err;
    }
    // A brand is made from its base only by saying so.
    const brand = recOf(this.typing(), to);
    if (
      brand !== undefined &&
      brand.kind === "brand" &&
      brand.loose !== true &&
      message !== "" &&
      (type === brand.base || (isNumeric(type) && isNumeric(brand.base)))
    )
      throw catalogued(
        "E0101",
        "expr.makeWithAs",
        [message, this.typing().show(to)],
        e.start,
        e.end,
      );
    if (isRefType(this.typing(), to) && !isRefType(this.typing(), type)) {
      this.coercion().borrow(e, type, to, message);
      return;
    }
    // A place meeting a reference or nothing is lent, as one meeting the reference is.
    const lent = this.typing().optionRef(to);
    // A `?:` lends a place either side chooses into it, as it does into a reference.
    if (
      lent !== undefined &&
      e.kind === "conditional" &&
      this.typing().optionRef(type) === undefined &&
      ((this.ctx.held().types.has(e.then) && this.builtins().rooted(e.then)) ||
        (this.ctx.held().types.has(e.else) && this.builtins().rooted(e.else)))
    ) {
      this.coercion().coerceSides(e, to, message);
      this.ctx.types().set(e, to);
      return;
    }
    if (
      lent !== undefined &&
      type !== "null" &&
      this.typing().optionRef(type) === undefined &&
      !isRefType(this.typing(), type)
    ) {
      this.coercion().borrow(e, type, lent, message);
      this.ctx.coercions().set(e, to);
      return;
    }
    if (
      lent !== undefined &&
      isRefType(this.typing(), type) &&
      !this.typing().rec(lent).mutable &&
      !this.ctx.tables().typing.fits(type, lent) &&
      this.ctx
        .tables()
        .typing.fits(this.typing().rec(type).to, this.typing().rec(lent).to)
    ) {
      this.ctx.coercions().set(e, to);
      return;
    }
    // A reference gives its value where one is wanted only by copying it: nothing moves out of
    // a borrow. When the target union already accepts the reference as a member, keep it as one.
    if (
      isRefType(this.typing(), type) &&
      tk !== "ref" &&
      lent === undefined &&
      !(tk === "union" && this.ctx.tables().typing.fits(type, to))
    ) {
      const target = this.typing().rec(type).to;
      if (
        !this.typing().isCopy(target) &&
        this.ctx.tables().typing.fits(target, to)
      ) {
        throw withFixes(
          catalogued("E0202", "expr.moveOutOfReference", [], e.start, e.end),
          this.coercion().cloneExprFix(e, target),
        );
      }
      this.ctx.coercions().set(e, target);
      this.coerce(e, target, to, message);
      return;
    }
    // In an instance, a member of the union a type parameter stands for goes into that union, as
    // a value awaited from a promise of `T | null` does once narrowed.
    const param = recOf(this.typing(), to);
    const concrete =
      param !== undefined &&
      param.kind === "param" &&
      param.concrete !== undefined;
    if (concrete && !this.ctx.tables().typing.fits(type, to)) {
      const lowered = this.ctx.tables().typing.lower(to);
      if (isUnionType(this.typing(), lowered)) {
        intoUnion<C, Expressions<C>>(e, type, lowered, message, this);
        return;
      }
    }
    if (isUnionType(this.typing(), to)) {
      this.coerceUnion(e, type, to, message);
      return;
    }
    // A literal type takes exactly its value, so only a literal expression of that value fits; an
    // enum's member is given only by name.
    const literal = recOf(this.typing(), to);
    if (
      literal !== undefined &&
      literal.kind === "literal" &&
      type !== "never"
    ) {
      if (literal.owner !== undefined || literalValue(e) !== literal.value)
        throw new CompileError("E0101", message, e.start, e.end);
      this.ctx.coercions().set(e, to);
      return;
    }
    if (
      e.kind === "object" &&
      isObjectType(this.typing(), to) &&
      (this.typing().holdsRef(to) ||
        (this.typing().readsOthers &&
          !this.ctx.tables().typing.fits(type, to)) ||
        (isObjectType(this.typing(), type) &&
          !this.ctx.tables().typing.fits(type, to) &&
          this.coercion().hasRelayingField(type, to)))
    )
      type = this.coercion().lendFields(e, to, message);
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    const shape = !tb.typing.fits(type, to)
      ? literalShape(tb.typing, e, to, tb.arenas.instanceOf(checking).types)
      : undefined;
    if (shape !== undefined) {
      const shaped = this.ctx.tables().arenas.instanceMut(checking);
      applyShape(shape, shaped.coercions, shaped.types);
      type = shape.type;
    }
    if (tk === "function") {
      if (!this.ctx.tables().typing.fits(type, to))
        throw new CompileError("E0101", message, e.start, e.end);
      return;
    }
    if (isDyn(this.typing(), to)) {
      this.coercion().boxing(e, type, to, message);
      return;
    }
    if (isInterface(this.typing(), to)) {
      const reason = unsatisfied(type, to, this.ctx.members(), {
        start: e.start,
        end: e.end,
      });
      if (reason !== undefined && reason !== "") {
        const mismatch = this.coercion().objectLiteralMismatch(
          e,
          type,
          to,
          message,
        );
        if (mismatch !== undefined) throw mismatch;
        throw catalogued(
          "E0101",
          "expr.because",
          [message, reason],
          e.start,
          e.end,
        );
      }
      this.excess(e, to);
      return;
    }
    const sub = recOf(this.typing(), type);
    const subName =
      sub !== undefined && sub.kind === "class" ? sub.name : undefined;
    if (
      subName !== undefined &&
      tk === "map" &&
      this.receivers().embeddedId(type) !== undefined
    ) {
      throw catalogued(
        "E0704",
        "expr.embeddedBaseCollection",
        [subName, this.typing().show(to)],
        e.start,
        e.end,
      );
    }
    if (
      isClassType(this.typing(), type) &&
      isClassType(this.typing(), to) &&
      this.typing().derives(type, to)
    ) {
      const toName = this.typing().rec(to).name;
      throw catalogued(
        "E0704",
        "expr.embeddedBase",
        [subName!, toName],
        e.start,
        e.end,
      );
    }
    if (
      from !== undefined &&
      into !== undefined &&
      !this.ctx.tables().typing.fits(type, to)
    ) {
      const fromMutable =
        isRefType(this.typing(), type) && this.typing().rec(type).mutable;
      // A shared reference to something narrower lends a copy of what this one points to.
      if (!toMutable && this.ctx.tables().typing.fits(from, into)) {
        this.ctx.coercions().set(e, to);
        return;
      }
      if (!toMutable) throw new CompileError("E0101", message, e.start, e.end);
      const reason = !fromMutable
        ? "a shared reference can't lend itself as mutable"
        : `only a reference to exactly '${this.typing().show(into)}' can be lent mutably`;
      throw catalogued(
        "E0101",
        "expr.because",
        [message, reason],
        e.start,
        e.end,
      );
    }
    if (
      !this.ctx.tables().typing.fits(type, to) &&
      !this.coercion().builds(e, type, to)
    ) {
      const mismatch = this.coercion().objectLiteralMismatch(
        e,
        type,
        to,
        message,
      );
      if (mismatch !== undefined) throw mismatch;
      throw new CompileError("E0101", message, e.start, e.end);
    }
    // An instance's concrete class may give a field its bound declares with a getter, which
    // copying field by field can't read, so that copy is rejected in the instance.
    // A generic body's own type parameter is laid out by no type yet.
    const lowered = this.ctx.tables().typing.lowerKeepingBrands(type, true);
    if (
      lowered !== type &&
      !(param?.kind === "param" && param.within === true)
    ) {
      const loweredTo = this.ctx.tables().typing.lowerKeepingBrands(to, true);
      if (!this.ctx.tables().typing.fits(lowered, loweredTo))
        throw new CompileError("E0101", message, e.start, e.end);
    }
    this.excess(e, to);
    this.ctx.coercions().set(e, to);
  }

  // Notes the Dyn a value becomes on its way into a union.
  private boxesInto(this: Mut<this>, e: Ref<Expr>, dyn: DynType): void {
    let instance = this.ctx.instance();
    if (instance.boxedMembers === undefined)
      instance.boxedMembers = new NodeMap<Expr, DynType>();
    instance.boxedMembers?.setId(e.id, dyn);
  }

  // A value meeting a union: boxed into its one Dyn when no member takes it as it is, or put
  // into the member it fits.
  /** @throws {CompileError} */
  coerceUnion(
    this: Mut<this>,
    e: Ref<Expr>,
    given: Type,
    to: UnionType,
    message: string,
  ): void {
    let type = given;
    const members = this.typing().rec(to).members.slice();
    // A value no member takes as it is goes into the union's one Dyn, boxed.
    let dyns: DynType[] = [];
    for (const m of members) if (isDyn(this.typing(), m)) dyns.push(m);
    const kind = kindOf(this.typing(), type);
    const boxable = kind === "class" || kind === "generator";
    if (
      boxable &&
      dyns.length === 1 &&
      this.ctx.tables().typing.membersFor(type, to).length === 0 &&
      !this.typing().callableOf.has(this.typing().rec(dyns[0]!).of)
    ) {
      this.coercion().boxing(e, type, dyns[0]!, message);
      this.boxesInto(e, dyns[0]!);
      this.ctx.coercions().set(e, to);
      return;
    }
    // A closure, or a function named as a value, goes into the union's one stored callable, as an
    // optional callback holds it.
    let callables: DynType[] = [];
    for (const d of dyns)
      if (this.typing().callableOf.has(this.typing().rec(d).of))
        callables.push(d);
    const closure = recOf(this.typing(), type);
    if (
      callables.length === 1 &&
      ((closure?.kind === "closure" && closure.generic === undefined) ||
        this.coercion().relaying(type, callables[0]!))
    ) {
      this.coercion().boxing(e, type, callables[0]!, message);
      this.boxesInto(e, callables[0]!);
      this.ctx.coercions().set(e, to);
      return;
    }
    // An async function's call goes into the union's one Promise, boxed and still unpolled.
    let promises: DynType[] = [];
    for (const d of dyns)
      if (this.typing().promiseElement(this.typing().rec(d).of) !== undefined)
        promises.push(d);
    if (kind === "future" && promises.length === 1) {
      this.coercion().boxing(e, type, promises[0]!, message);
      this.boxesInto(e, promises[0]!);
      this.ctx.coercions().set(e, to);
      return;
    }
    const member =
      e.kind === "object" ? this.coercion().lentMember(e, to) : undefined;
    if (member !== undefined && e.kind === "object")
      type = this.coercion().lendFields(e, member, message);
    let lending = false;
    if (e.kind === "object" && member === undefined)
      for (const m of members)
        if (kindOf(this.typing(), m) === "object" && this.typing().holdsRef(m))
          lending = true;
    try {
      intoUnion<C, Expressions<C>>(e, type, to, message, this);
    } catch (err) {
      if (!(err instanceof CompileError) || err.code !== "E0101") throw err;
      // A literal that could have lent to a member holding references fails for want of a tag.
      if (lending)
        throw catalogued(
          "E0101",
          "expr.unionMemberChoice",
          [this.typing().show(to)],
          e.start,
          e.end,
        );
      const mismatch = this.coercion().objectLiteralMismatch(
        e,
        type,
        to,
        message,
      );
      if (mismatch !== undefined) throw mismatch;
      throw err;
    }
  }

  // `side`, compared with `other`, isn't read as a number where `other` is never one.
  private asksKind(this: Mut<this>, side: Ref<Expr>, other: Ref<Expr>): void {
    const t = this.ctx.held().types.get(other);
    if (t !== undefined && noNumber(this.ctx.tables().typing, t))
      this.ctx.numberUnread(side.id);
  }

  /** @throws {CompileError} */
  compared(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type {
    const special =
      this.operations().newTargetComparison(e) ??
      this.operations().jsEmpty(e) ??
      typeofComparison<C, Expressions<C>>(e, this) ??
      this.equality(e) ??
      unionComparison<C, Expressions<C>>(e, this);
    if (special !== undefined) return special;
    const left = this.operand(e.left);
    const right = this.operand(e.right);
    const [a, b] = this.operations().sameNumbers(
      e.left,
      left,
      e.right,
      right,
      true,
    );
    const [c, d] = this.besideNumber(e, a, b);
    return binaryType(this.ctx.tables().typing, e.op, c, d, {
      start: e.start,
      end: e.end,
    });
  }

  /** @throws {CompileError} */
  excess(this: Mut<this>, given: Ref<Expr>, to: Type): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.coercion().excessNow(now, to);
    else this.coercion().excessNow(given, to);
  }

  // A variable, `this`, or a field inside one: somewhere a value lives, rather than a
  // temporary.
  // A getter's result is a temporary, so a path through one isn't a place.
  place(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.coercion().placeNow(now)
      : this.coercion().placeNow(given);
  }

  // `console.time`, `timeEnd` and `count`, each taking a label, "default" when none is given, and
  // `console.groupEnd`, taking nothing.
  /** @throws {CompileError} */
  private consoleCall(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    if (e.optional || e.typeArgs.length > 0)
      throw catalogued(
        "E0504",
        name === "groupEnd"
          ? "expr.consoleGroupEndPlain"
          : "expr.consoleLabelPlain",
        [name],
        e.start,
        e.end,
      );
    const most: usize = name === "groupEnd" ? 0 : 1;
    if (e.args.length > most || e.args.some((a) => a.kind === "spread"))
      throw catalogued(
        "E0504",
        name === "groupEnd"
          ? "expr.consoleGroupEndArgs"
          : "expr.consoleLabelArgs",
        [name],
        e.start,
        e.end,
      );
    if (e.args.length > 0) {
      this.expect(e.args[0]!, "string");
      const given = this.value(e.args[0]!);
      this.coerceAs(e.args[0]!, given, "string", "expr.consoleLabelString", [
        name,
      ]);
    }
    this.ctx.tables().consoleCalls.setId(e.id, name);
    return { type: "void", what: `'console.${name}'` };
  }

  // Checks that a `for...of mut` loop may lend its array's elements mutably: the array is a place,
  // and one that may change.
  /** @throws {CompileError} */
  lendsElements(this: Mut<this>, e: Ref<Expr>): void {
    if (!this.place(e))
      throw catalogued("E0101", "expr.forOfMutPlace", [], e.start, e.end);
    this.changeable(e, "mutably borrow the elements of");
  }

  // Checks that a place, already typed, may change. `const` is deeply immutable, so no field
  // of a constant can change, and `this` changes only in a constructor or a method declared
  // `this: Mut<this>`.
  // A setter changes its whole object, whatever field it is named for: `setter` says one runs.
  /** @throws {CompileError} */
  changeable(
    this: Mut<this>,
    given: Ref<Expr>,
    action: string,
    setter = false,
  ): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.coercion().changeableNow(now, action, setter);
    else this.coercion().changeableNow(given, action, setter);
  }

  keptOrRead(this: Mut<this>, given: Ref<Expr>): Type {
    return this.coercion().keptOrRead(given);
  }

  // Whether `this` may change here. A closure changing it changes it where it was made.
  /** @throws {CompileError} */
  changesThis(
    this: Mut<this>,
    path: string,
    action: string,
    target: Ref<Expr>,
  ): void {
    this.ctx.changesPath("this", path, action, target);
    if (this.ctx.st.closing) {
      this.ctx.changesCapture(undefined, path, action, target, false);
      return;
    }
    if (this.ctx.st.self?.mutable === true) return;
    throw withFixes(
      catalogued(
        "E0206",
        "expr.thisReadOnly",
        [action, shownPath(path)],
        target.start,
        target.end,
      ),
      this.receivers().thisMutFix(),
    );
  }

  // Whether a variable may change here, at `path` inside it, possibly through a mutable
  // reference. A closure changing what it captures changes the variable where it was made.
  /** @throws {CompileError} */
  changesLocal(
    this: Mut<this>,
    id: LocalId,
    path: string,
    action: string,
    target: Ref<Expr>,
    throughMut: boolean,
  ): void {
    // A `using` binding changes through its fields and methods, and never holds another value.
    if (
      path === "" &&
      action === "assign to" &&
      this.ctx.view().arenas.localOf(id).using === true
    ) {
      throw catalogued(
        "E0215",
        "expr.assignUsing",
        [this.ctx.view().arenas.localOf(id).name],
        target.start,
        target.end,
      );
    }
    this.ctx.changesPath(id, path, action, target);
    // A nested function's changes, each a "change", are noted by kind where it is used.
    if (action !== "change")
      this.ctx.notesChange(id, path === "" && action === "assign to", target);
    const tables = this.ctx.tables();
    tables.changed.add(id);
    if (tables.session.ownership !== undefined)
      tables.session.ownership.changed.add(id);
    if (this.ctx.captured(id)) {
      this.ctx.changesCapture(id, path, action, target, throughMut);
      return;
    }
    if (throughMut) return;
    const read = this.ctx.view().arenas.localOf(id);
    const local = { name: read.name, param: read.param, mutable: read.mutable };
    // A shared reference never changes what it points to; a mutable one may, whatever holds
    // it, and a method may change through it.
    const declaredType = this.ctx.view().arenas.localOf(id).type;
    const lr = recOf(this.typing(), declaredType);
    if ((path !== "" || action !== "assign to") && lr?.kind === "ref") {
      if (lr.mutable) return;
      throw withFixes(
        catalogued(
          "E0206",
          "expr.sharedReference",
          [action, local.name, shownPath(path)],
          target.start,
          target.end,
        ),
        this.receivers().paramRefToMutFix(id),
      );
    }
    if (local.param && local.mutable) this.ctx.st.changedParams.add(id);
    if (local.param && !local.mutable) {
      if (lr?.kind === "ref" && lr.mutable && this.typing().isUnknown(lr.to))
        throw catalogued(
          "E0206",
          "expr.changeInUnknown",
          [local.name],
          target.start,
          target.end,
        );
      if (lr?.kind === "ref")
        throw catalogued(
          "E0206",
          "expr.repointReference",
          [local.name],
          target.start,
          target.end,
        );
      // A group closure's group, which its tasks' errors go to.
      if (lr?.kind === "block" && lr.which === "TaskGroup")
        throw catalogued(
          "E0207",
          "expr.taskGroupClosure",
          [action, local.name],
          target.start,
          target.end,
        );
      const what =
        action === "assign to"
          ? "assigning to"
          : action === "mutably borrow"
            ? "mutably borrowing"
            : "calling a mutating method on";
      throw catalogued(
        "E0801",
        "expr.referenceParameter",
        [what],
        target.start,
        target.end,
      );
    }
    if (!local.mutable) {
      if (local.name.startsWith("copied "))
        throw catalogued(
          "E0207",
          "expr.changesPauseCopy",
          [action, local.name],
          target.start,
          target.end,
        );
      const what =
        path !== ""
          ? `'${local.name}${shownPath(path)}' because '${local.name}'`
          : `'${local.name}' because it`;
      throw withFixes(
        catalogued(
          "E0207",
          "expr.constant",
          [action, what],
          target.start,
          target.end,
        ),
        this.coercion().constToLetFix(id),
      );
    }
  }

  // An operator works on a literal's base type, so `1` adds like any i64. A type parameter
  // bounded by a union or primitive is used as its bound at its definition, and in an instance as
  // its argument.
  /** @throws {CompileError} */
  operand(this: Mut<this>, e: Ref<Expr>): Type {
    const read = this.read(e);
    const plain = this.receivers().plainOf(read);
    return this.coercion().widen(e, plain);
  }

  /** @throws {CompileError} */
  declares(this: Mut<this>, c: ClassType, name: string): boolean {
    const id = this.ctx.classOf(c);
    const info = this.ctx.view().arenas.classOf(id);
    return (["methods", "getters", "setters"] as const).some(
      (table) =>
        inherited(this.ctx.view().arenas, info, table, name) !== undefined,
    );
  }

  // The class a name declares, unless a variable shadows it.
  // `#x in o` is TypeScript's brand check: whether `o` is an instance of the class declaring `#x`,
  // a subclass's included, so it is `o instanceof` that class.
  /** @throws {CompileError} */
  brandCheck(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    name: string,
  ): Type {
    const owner = this.ctx.st.owner;
    let at: ClassId | undefined =
      owner !== undefined ? this.ctx.classOf(owner) : undefined;
    const arenas: Ref<Arenas> = this.ctx.view().arenas;
    while (at !== undefined) {
      const c = arenas.classOf(at);
      if (
        c.fields.some((f) => f.name === name) ||
        c.methods.has(name) ||
        c.getters.has(name) ||
        c.setters.has(name)
      )
        break;
      at = c.base;
    }
    if (at === undefined)
      throw catalogued(
        "E0709",
        "expr.brandCheckOutside",
        [shownName(name)],
        e.left.start,
        e.left.end,
      );
    const atType = arenas.classOf(at).type;
    const r = this.ctx.tables().typing.rec(atType);
    const declaring = r.generic !== undefined ? r.generic.name : r.name;
    const right: Expr = {
      id: e.left.id,
      kind: "ident",
      name: declaring,
      start: e.left.start,
      end: e.left.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, {
      ...e,
      op: "instanceof",
      left: cloneExpr(e.right),
      right,
    });
    return this.value(made);
  }

  classNamed(this: Mut<this>, name: string): ClassType | undefined {
    return this.ctx.lookup(name, undefined) !== undefined
      ? undefined
      : this.ctx.view().arenas.classOf(this.ctx.classes().get(name))?.type;
  }

  // A value that is only read, seen through a reference to it.
  /** @throws {CompileError} */
  read(this: Mut<this>, e: Ref<Expr>): Type {
    const type = this.value(e);
    return this.coercion().loaded(e, type);
  }

  // Fish has no truthiness: a condition is a boolean, never a number tested against zero.
  /** @throws {CompileError} */
  condition(this: Mut<this>, e: Ref<Expr>): void {
    const type = this.operand(e);
    // A value of no type is in code an instance never reaches, where anything goes.
    if (type === "never" || this.typing().isPoison(type)) return;
    if (this.typing().isOption(type))
      throw catalogued(
        "E0102",
        "expr.conditionOption",
        [this.typing().show(type)],
        e.start,
        e.end,
      );
    if (this.typing().unbranded(type) !== "boolean") {
      throw catalogued(
        "E0102",
        "expr.conditionBoolean",
        [this.typing().show(type)],
        e.start,
        e.end,
      );
    }
  }
}

// Whether reading `e` twice reads the same value and does nothing else.
function repeatable(e: Ref<Expr>): boolean {
  if (
    e.kind === "ident" ||
    e.kind === "this" ||
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "string" ||
    e.kind === "bool" ||
    e.kind === "null"
  )
    return true;
  return e.kind === "member" && !e.optional && repeatable(e.object);
}
