import { stdModuleAt } from "./program.fsh";
import { KEPT_LOCAL, localRustIn, rustClassOf } from "./rust.fsh";
import { cloneSignature, shownName, isLifetime } from "./classes.fsh";
import { unsatisfied } from "./interfaces.fsh";
import { catalogued, CompileError, noted } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type {
  Expr,
  Interface,
  ObjectProp,
  Param,
  Pattern,
  Span,
  Stmt,
  TypeMember,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import { made } from "./match.fsh";
import { fields, counted, shareable, unsentPart } from "./resolve.fsh";
import { substituted } from "./generics.fsh";
import {
  TypeMap,
  type FutureType,
  TypeSet,
  SLEEP,
  YIELD_NOW,
  isFloat,
  isInteger,
  isNumeric,
  leastArgs,
  range,
  type DynType,
  type HandleType,
  type BlockType,
  type SharedType,
  type InteriorType,
  type InterfaceType,
  type Method,
  type RustClass,
  type Typing,
} from "./typing.fsh";
import type {
  ArrayType,
  VariantType,
  ClassType,
  ClosureType,
  Field,
  FunctionType,
  ObjectType,
  Type,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { takesThis } from "./thisparams.fsh";
import { quietPlace } from "./bodies.fsh";
import { STD_BASE } from "./std.fsh";
import { parseExpression } from "./parser.fsh";
import type { BodyId, Body, ClassId } from "./arenas.fsh";
import type { Route, RouterAuth, RouterAuthSpec } from "./compilation.fsh";
import { formShape } from "./openapi.fsh";
import type { LocalId } from "./ids.fsh";
import { nextId, respanExpr, Rewrites, walk, walkWhile } from "./nodes.fsh";
import {
  cloneExpr,
  cloneJsName,
  cloneParam,
  clonePattern,
  cloneStmt,
  cloneTypeMember,
  cloneTypeNode,
  cloneTypeParam,
  idOfExpr,
  rebuiltExpr,
} from "./rebuild.fsh";
import {
  COMBINERS,
  type Call,
  type Combiner,
  type Context,
  GENERATOR_HELPERS,
  PREDICATES,
  ROUTE_METHODS,
  type HandlerRole,
  type RouteHandler,
  TIMER_KINDS,
  argCount,
  article,
  boundFunction,
  callNode,
  cloneTypeNodes,
  genericIn,
  isArray,
  isClassType,
  isDyn,
  isFutureOrHandle,
  isInterface,
  isRefType,
  joinedScope,
  kindOf,
  memberName,
  numberLiteral,
  patternName,
  placeholder,
  plainArg,
  recOf,
  refName,
  renumbered,
  routerState,
  voidStands,
  writtenAs,
  basePart,
  isNamed,
} from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";

// The Router methods serving a path with no route of their own.
const SERVES = ["static", "__staticEmbedded", "docs", "openapi", "ws"];

// An async arrow taking nothing is what a timer keeps, so its captures are made once.
function keptAsWritten(callback: Ref<Expr>): boolean {
  return (
    callback.kind === "arrow" &&
    callback.async &&
    callback.params.length === 0 &&
    Array.isArray(callback.body)
  );
}

// Async code and the outside world: tasks and task groups, promises and timers, routes and their
// handlers, values crossing to and from JavaScript packages, overloads, and shared, reference
// counted and locked values.
export class Interop<C extends Context> {
  ctx: Mut<C>;

  constructor(ctx: Mut<C>) {
    this.ctx = ctx;
  }

  // Whether an offset is in std: its prelude, or one of its modules a program imported.
  fromStd(this: Mut<this>, offset: usize): boolean {
    return (
      offset >= STD_BASE ||
      stdModuleAt(this.ctx.tables().files, offset) !== undefined
    );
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

  // A callback given as a declared or nested function's name becomes the closure calling it. A
  // variable holding a function, given by name, isn't converted yet.
  /** @throws {CompileError} */
  namedFunction(this: Mut<this>, callback: Ref<Expr>): Expr | undefined {
    if (callback.kind === "instantiation")
      return this.instantiationArrow(callback);
    if (callback.kind === "member") {
      const object: Ref<Expr> = callback.object;
      const onThis = object.kind === "this";
      const held = object.kind === "ident" ? `${object.name}` : "";
      const name = `${callback.name}`;
      const method =
        onThis || held !== ""
          ? this.methodNamed(onThis, held, name)
          : undefined;
      if (method === undefined) return undefined;
      return this.methodValue(
        callback.id,
        { start: callback.start, end: callback.end },
        { start: object.start, end: object.end },
        onThis,
        held,
        name,
        method,
      );
    }
    if (callback.kind !== "ident") return undefined;
    const nested = this.ctx.st.owning
      ? undefined
      : this.ctx.peek(callback.name);
    if (nested !== undefined && this.ctx.nestedLocal(nested))
      return this.nestedValue(callback, nested);
    const local = this.ctx.lookup(callback.name, undefined);
    if (local !== undefined) {
      const written = this.ctx.view().arenas.localOf(local).type;
      const held = this.ctx.tables().typing.lower(written);
      const kind = kindOf(this.typing(), held);
      if (
        kind === "closure" ||
        kind === "function" ||
        this.expecting().isCallable(held) ||
        boundFunction(this.typing(), held) !== undefined
      ) {
        throw catalogued(
          "E0801",
          "expr.localFunctionByName",
          [callback.name],
          callback.start,
          callback.end,
        );
      }
      return undefined;
    }
    const converted = this.conversionArrow(callback);
    if (converted !== undefined) return converted;
    const declared = this.ctx
      .view()
      .arenas.bodyOf(this.ctx.byName().get(callback.name));
    return declared !== undefined && declared.comptime === undefined
      ? this.functionValue(callback, declared.bodyId)
      : undefined;
  }

  // The global `String`, `Number` or `parseFloat` given as a callback is the arrow calling it with
  // the element alone, as `xs.map(String)` converts each element in JavaScript. `parseInt` would
  // take the index as its radix there, and `Boolean` tests truthiness, so both are refused.
  /** @throws {CompileError} */
  private conversionArrow(
    this: Mut<this>,
    callback: Ref<Extract<Expr, { kind: "ident" }>>,
  ): Expr | undefined {
    const name = callback.name;
    if (
      name !== "String" &&
      name !== "Number" &&
      name !== "parseFloat" &&
      name !== "parseInt" &&
      name !== "Boolean"
    )
      return undefined;
    if (
      this.ctx.classes().has(name) ||
      this.ctx.byName().has(name) ||
      this.ctx.byName().has(`const ${name}`) ||
      this.ctx.enums().has(name)
    )
      return undefined;
    if (name === "Boolean")
      throw new CompileError(
        "E0506",
        "'Boolean' as a callback tests truthiness, which Fish doesn't have; write the test, as in 'x => x !== null' or 's => s !== \"\"'",
        callback.start,
        callback.end,
      );
    if (name === "parseInt")
      throw new CompileError(
        "E0506",
        "'parseInt' as a callback is passed the index as its radix, as in JavaScript; write '(s) => parseInt(s)'",
        callback.start,
        callback.end,
      );
    const made = respanExpr(
      parseExpression(`(x) => ${name}(x)`, this.ctx.tables().ids),
      callback,
    );
    const arrow = this.ctx.tables().rewrites.replace(callback, made);
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // `f<T>` as a value: an arrow taking f's parameters with its type arguments put in, calling
  // `f<T>` with them, so it is the one instance of f those arguments make.
  /** @throws {CompileError} */
  instantiationArrow(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "instantiation" }>>,
  ): Expr {
    const base: Ref<Expr> = e.expr;
    const name =
      base.kind === "ident" ? this.expecting().genericNamed(base) : undefined;
    const named =
      name === undefined
        ? undefined
        : this.ctx.view().arenas.bodyOf(this.ctx.byName().get(name));
    if (named === undefined)
      throw unsupported(
        "unsupported.instantiationExpressionsAnythingButGenericFunction",
        e,
      );
    if (named!.env !== undefined)
      throw unsupported(
        "unsupported.instantiationExpressionsOfNestedFunctions",
        e,
      );
    const f = cloneSignature(named!);
    this.expecting().plainParams(f, e);
    let typeParams: TypeParam[] = [];
    if (f.typeParams !== undefined)
      for (const p of f.typeParams!)
        if (!isLifetime(p)) typeParams.push(cloneTypeParam(p));
    const counted =
      typeParams.length === 1
        ? "expr.expectedOneTypeArg"
        : "expr.expectedTypeArgs";
    if (e.typeArgs.length > typeParams.length)
      throw catalogued(
        "E0106",
        counted,
        [`${typeParams.length}`, `${e.typeArgs.length}`],
        e.start,
        e.end,
      );
    let given = new Map<string, TypeNode>();
    for (let k: usize = 0; k < typeParams.length; k++) {
      const p: Ref<TypeParam> = typeParams[k]!;
      if (k < e.typeArgs.length)
        given.set(p.name, cloneTypeNode(e.typeArgs[k]!));
      else if (p.default !== undefined)
        given.set(p.name, cloneTypeNode(p.default!));
      else
        throw catalogued(
          "E0106",
          counted,
          [`${typeParams.length}`, `${e.typeArgs.length}`],
          e.start,
          e.end,
        );
    }
    const at = { start: e.start, end: e.end };
    const names = f.params.map((p, i) =>
      p.pattern.kind === "ident" && p.pattern.name !== name
        ? p.pattern.name
        : `arg${i}`,
    );
    let params: Param[] = [];
    for (let k: usize = 0; k < f.params.length; k++) {
      const written: Ref<Param> = f.params[k]!;
      const type =
        written.type === undefined
          ? undefined
          : substituted(this.ctx.tables().ids, written.type!, given);
      params.push({
        ...at,
        id: nextId(this.ctx.tables().ids),
        pattern: {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: names[k]!,
          ...at,
        },
        type,
        optional: written.optional,
        rest: false,
        default: undefined,
        modifiers: [],
        decorators: [],
        comptime: false,
      });
    }
    let typeArgs: TypeNode[] = [];
    for (const t of e.typeArgs) typeArgs.push(cloneTypeNode(t));
    const call: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: name!,
        ...at,
      },
      typeArgs,
      args: names.map((n): Expr => ({
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: n,
        ...at,
      })),
      optional: false,
      ...at,
    };
    const returnType =
      f.returnType === undefined
        ? undefined
        : substituted(this.ctx.tables().ids, f.returnType!, given);
    const throws =
      f.throws === undefined
        ? undefined
        : substituted(this.ctx.tables().ids, f.throws!, given);
    let made: Extract<Expr, { kind: "arrow" }> = {
      id: 0,
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params,
      returnType,
      throws,
      body: call,
      ...at,
    };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replace(e, made);
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // `double` named where a value is wanted becomes `(x) => double(x)`, its parameters and their
  // types its declaration's, capturing nothing, so it passes, stores and boxes as any closure.
  /** @throws {CompileError} */
  functionValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    fId: BodyId,
  ): Expr | undefined {
    const written = e.name;
    // A generic one given as a callback is the instance the callback's types make.
    if (genericIn(this.ctx.view().arenas.bodyOf(fId)))
      return this.expecting().instanceArrow(e);
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: written,
      start: e.start,
      end: e.end,
    };
    const made = this.callingArrow(
      e.id,
      { start: e.start, end: e.end },
      written,
      [written],
      fId,
      callee,
      false,
      undefined,
    );
    if (made !== undefined) this.ctx.tables().fnValueBodies.set(made.id, fId);
    return made;
  }

  // A class named as a value, `Dog`, becomes `(name) => new Dog(name)`, its parameters and their
  // types its constructor's, capturing nothing: a closure of its own type, so a function taking
  // a constructor type is instantiated per class passed.
  /** @throws {CompileError} */
  classValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    classId: ClassId,
  ): Expr | undefined {
    const abstract =
      this.ctx.view().arenas.classNodeOf(classId).abstract === true;
    const ctor = this.ctx.view().arenas.classOf(classId).constructor;
    if (abstract)
      throw new CompileError(
        "E0701",
        `'${e.name}' is an abstract class, which can't be constructed, so it can't be used as a value`,
        e.start,
        e.end,
      );
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: e.name,
      start: e.start,
      end: e.end,
    };
    return this.callingArrow(
      e.id,
      { start: e.start, end: e.end },
      e.name,
      [e.name],
      ctor,
      callee,
      true,
      undefined,
    );
  }

  // A method named as a value, `c.get` or `this.handle`, is the closure calling it on that
  // receiver, which it borrows as any closure does. The receiver is `this` or a variable, so the
  // closure reads the same one each time.
  /** @throws {CompileError} */
  methodValue(
    this: Mut<this>,
    id: usize,
    at: Span,
    from: Span,
    onThis: boolean,
    held: string,
    name: string,
    mId: BodyId,
  ): Expr {
    if (genericIn(this.ctx.view().arenas.bodyOf(mId)))
      throw unsupported("unsupported.genericMethodsUsedValues", at);
    const receiver: Expr = onThis
      ? {
          id: nextId(this.ctx.tables().ids),
          kind: "this",
          start: from.start,
          end: from.end,
        }
      : {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: held,
          start: from.start,
          end: from.end,
        };
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: receiver,
      name,
      optional: false,
      start: at.start,
      end: at.end,
    };
    const avoid = onThis ? [name] : [name, held];
    return this.callingArrow(
      id,
      at,
      onThis ? `this.${name}` : `${held}.${name}`,
      avoid,
      mId,
      callee,
      false,
      undefined,
    )!;
  }

  // The method `name` read on `this`, or on the variable `held`, names: one of the class of its
  // instance, which has no field of that name.
  /** @throws {CompileError} */
  methodNamed(
    this: Mut<this>,
    onThis: boolean,
    held: string,
    name: string,
  ): BodyId | undefined {
    let t: Type | undefined = undefined;
    if (onThis) t = this.ctx.st.self?.type;
    else {
      const local = this.ctx.lookup(held, undefined);
      if (local !== undefined) {
        const written = this.ctx.view().arenas.localOf(local).type;
        t = this.ctx.tables().typing.lower(written);
      }
    }
    if (t === undefined || typeof t === "string") return undefined;
    const r = recOf(this.typing(), t);
    const plain = r?.kind === "ref" ? r.to : t;
    if (
      typeof plain === "string" ||
      recOf(this.typing(), plain)?.kind !== "class"
    )
      return undefined;
    if (this.typing().field(plain, name) !== undefined) return undefined;
    const classId = this.ctx.classOf(plain as ClassType);
    return this.expecting().inheritedIn(classId, "methods", name)?.bodyId;
  }

  // A function with a `this` parameter takes it only from `f.call`, `f.apply` and `f.bind`.
  /** @throws {CompileError} */
  refuseThisless(this: Mut<this>, e: Ref<Call>, name: string): void {
    if (this.ctx.view().thisCalls.has(e)) return;
    const f = this.ctx.view().arenas.bodyOf(this.ctx.byName().get(name));
    if (f !== undefined && takesThis(f.params))
      throw catalogued(
        "E0708",
        "expr.thisFunctionCalled",
        [name],
        e.start,
        e.end,
      );
  }

  // `f.call(o, a)`, `f.apply(o, [a])` and `f.bind(o)`, for a declared function `f` or a closure,
  // its `this` parameter given `o`, and the same on a method named as a value, where `c.m.call(o, a)`
  // runs `o.m(a)`. Undefined for anything else, as a class's own `call` method.
  /** @throws {CompileError} */
  receiverCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } | undefined {
    const how = `${callee.name}`;
    if (
      callee.optional ||
      e.optional ||
      (how !== "call" && how !== "apply" && how !== "bind")
    )
      return undefined;
    const target: Ref<Expr> = callee.object;
    if (target.kind === "ident") {
      const name = `${target.name}`;
      const local = this.ctx.peek(name);
      let fId: BodyId | undefined = undefined;
      if (local !== undefined) {
        const written = this.ctx.view().arenas.localOf(local).type;
        const held = this.ctx.tables().typing.lower(written);
        const kind = kindOf(this.typing(), held);
        if (
          how === "bind" ||
          !(
            kind === "closure" ||
            kind === "function" ||
            this.expecting().isCallable(held) ||
            boundFunction(this.typing(), held) !== undefined
          )
        )
          return undefined;
      } else {
        fId = this.ctx.byName().get(name);
        const f = this.ctx.view().arenas.bodyOf(fId);
        // A package's const is a value read from JS, a JsValue's own `call` included.
        if (f === undefined || f.comptime !== undefined || f.js?.const === true)
          return undefined;
      }
      if (e.args.length === 0 || e.args[0]!.kind === "spread")
        throw catalogued("E0504", "expr.receiverFirst", [how], e.start, e.end);
      const takes =
        fId !== undefined &&
        takesThis(this.ctx.view().arenas.bodyOf(fId!).params);
      const receiver: Ref<Expr> = e.args[0]!;
      const none =
        receiver.kind === "null" ||
        (receiver.kind === "ident" && receiver.name === "undefined");
      if (!takes && !none)
        throw catalogued(
          "E0708",
          "expr.noThisToGive",
          [name, how],
          receiver.start,
          receiver.end,
        );
      const at = { start: e.start, end: e.end };
      if (how === "bind") {
        if (e.args.length > 1)
          throw unsupported("unsupported.bindArguments", e.args[1]!);
        if (!takes) {
          const made = this.ctx
            .tables()
            .rewrites.replace(e, { id: 0, kind: "ident", name, ...at });
          return { type: this.ctx.typeOf(made), what: `'${name}.bind'` };
        }
        if (genericIn(this.ctx.view().arenas.bodyOf(fId!)))
          throw unsupported("unsupported.bindingGenericFunctions", e);
        if (!quietPlace(receiver))
          throw catalogued(
            "E0801",
            "expr.bindPlace",
            [name],
            receiver.start,
            receiver.end,
          );
        const bound = renumbered(cloneExpr(receiver), this.ctx.tables().ids);
        const fn: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name,
          start: target.start,
          end: target.end,
        };
        const made = this.callingArrow(
          e.id,
          at,
          `${name}.bind`,
          [name],
          fId!,
          fn,
          false,
          bound,
        )!;
        return { type: this.ctx.typeOf(made), what: `'${name}.bind'` };
      }
      let args: Expr[] = takes ? [cloneExpr(receiver)] : [];
      this.passed(e, how, args);
      const fn: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name,
        start: target.start,
        end: target.end,
      };
      const made = this.ctx.tables().rewrites.replace(e, {
        id: 0,
        kind: "call",
        callee: fn,
        typeArgs: [],
        args,
        optional: false,
        ...at,
      });
      if (takes) this.ctx.tables().thisCalls.addId(made.id);
      if (made.kind !== "call") return undefined;
      return this.ctx.call(made);
    }
    if (target.kind !== "member") return undefined;
    const holder: Ref<Expr> = target.object;
    const onThis = holder.kind === "this";
    const held = holder.kind === "ident" ? `${holder.name}` : "";
    const name = `${target.name}`;
    const method =
      onThis || held !== "" ? this.methodNamed(onThis, held, name) : undefined;
    if (method === undefined) return undefined;
    if (e.args.length === 0 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.receiverFirst", [how], e.start, e.end);
    const receiver: Ref<Expr> = e.args[0]!;
    const at = { start: e.start, end: e.end };
    if (how === "bind") {
      if (e.args.length > 1)
        throw unsupported("unsupported.bindArguments", e.args[1]!);
      const made = this.ctx.tables().rewrites.replace(e, {
        id: 0,
        kind: "member",
        object: cloneExpr(receiver),
        name,
        optional: false,
        ...at,
      });
      return { type: this.ctx.typeOf(made), what: `'${name}.bind'` };
    }
    let args: Expr[] = [];
    this.passed(e, how, args);
    const on: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(receiver),
      name,
      optional: false,
      start: target.start,
      end: target.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: on,
      typeArgs: [],
      args,
      optional: false,
      ...at,
    });
    if (made.kind !== "call") return undefined;
    const result = this.ctx.call(made);
    // Another class's method of the same name isn't the one named.
    const ran = this.ctx.calls().get(made);
    const run = this.ctx.view().arenas.instanceOf(ran);
    if (run !== undefined && run.body !== method) {
      const owner = this.ctx.view().arenas.bodyOf(method).owner;
      throw catalogued(
        "E0101",
        "expr.callOtherMethod",
        [how, name, owner !== undefined ? this.typing().show(owner!) : held],
        receiver.start,
        receiver.end,
      );
    }
    return result;
  }

  // The arguments after the `this` that `.call` passes, or the elements of the one `.apply` does.
  /** @throws {CompileError} */
  private passed(
    this: Mut<this>,
    e: Ref<Call>,
    how: string,
    args: Mut<Expr[]>,
  ): void {
    if (how === "call") {
      for (let i: usize = 1; i < e.args.length; i++)
        args.push(cloneExpr(e.args[i]!));
      return;
    }
    if (e.args.length > 2)
      throw catalogued(
        "E0504",
        "expr.applyArgs",
        [],
        e.args[2]!.start,
        e.args[2]!.end,
      );
    if (e.args.length < 2) return;
    const given: Ref<Expr> = e.args[1]!;
    if (given.kind === "spread")
      throw catalogued("E0504", "expr.applyArgs", [], given.start, given.end);
    if (given.kind === "array" && given.elements.every((x) => x !== null)) {
      for (const x of given.elements) args.push(cloneExpr(x!));
      return;
    }
    args.push({
      id: nextId(this.ctx.tables().ids),
      kind: "spread",
      value: cloneExpr(given),
      start: given.start,
      end: given.end,
    });
  }

  // The closure calling the declared function `fId`, refused where it can't be one. A `given`
  // receiver is passed for the function's `this` parameter, which the closure doesn't take.
  /** @throws {CompileError} */
  private callingArrow(
    this: Mut<this>,
    id: usize,
    e: Span,
    written: string,
    avoid: string[],
    fId: BodyId,
    callee: Expr,
    construct = false,
    given: Expr | undefined = undefined,
  ): Expr | undefined {
    const f = this.ctx.view().arenas.bodyOf(fId);
    if (f.foreign === true)
      throw unsupported(
        f.rust !== undefined
          ? "unsupported.rustFunctionsAsValues"
          : "unsupported.cFunctionsAsValues",
        e,
      );
    // A package's function Fish couldn't type is refused where it is used as a value too.
    let refused =
      f.js !== undefined ? this.ctx.view().typing.jsUncalled.get(f) : undefined;
    if (refused !== undefined) {
      if (refused.notes.length === 0)
        refused.notes.push(
          noted("expr.usedHere", [f.js!.name], e.start, e.end),
        );
      throw refused;
    }
    if (construct && f.throws !== undefined)
      throw unsupported("unsupported.classesThrowUsedValues", e);
    // Typed where it is declared, so a type name means what it means there.
    const fnInstance = this.ctx.instanceOf(fId, undefined);
    const types = this.ctx.paramTypes(fnInstance);
    return this.arrowCalling(
      id,
      e,
      written,
      avoid,
      fId,
      types,
      callee,
      construct,
      given,
    );
  }

  // `add` named as a callback, a nested function, is the closure calling it with its parameters,
  // so each call borrows what `add` uses, as a call of it written in the body does.
  /** @throws {CompileError} */
  private nestedValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    local: LocalId,
  ): Expr | undefined {
    this.ctx.tables().nestedUsed.add(local);
    const written = this.ctx.view().arenas.localOf(local).type;
    const lowered = this.ctx.tables().typing.lower(written);
    const called = this.ctx.closureBody(lowered as ClosureType);
    const fId = this.ctx.view().arenas.instanceOf(called).body;
    const types = this.typing()
      .rec(lowered as ClosureType)
      .params.slice();
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: e.name,
      start: e.start,
      end: e.end,
    };
    return this.arrowCalling(
      e.id,
      { start: e.start, end: e.end },
      e.name,
      [e.name],
      fId,
      types,
      callee,
    );
  }

  // The closure calling `callee` with the parameters of the function `fId`, typed `given`, in
  // place of the node `id` at `e`; `written` is how the function is named in messages, and
  // `avoid` the names its parameters can't take. A `receiver` is passed for the function's `this`
  // parameter, the first of `given`, which the closure doesn't take.
  /** @throws {CompileError} */
  private arrowCalling(
    this: Mut<this>,
    id: usize,
    e: Span,
    written: string,
    avoid: string[],
    fId: BodyId,
    given: Type[],
    callee: Expr,
    construct = false,
    receiver: Expr | undefined = undefined,
  ): Expr | undefined {
    const skip: usize = receiver !== undefined ? 1 : 0;
    const noun = construct ? "classes" : "functions";
    // A trailing tuple-typed rest parameter with fixed/optional elements expands to positional
    // parameters on the wrapper arrow, which calls `callee` with them so `packRest` builds the tuple.
    let expandedTuple: ObjectType | undefined = undefined;
    const paramCount = this.ctx.view().arenas.bodyOf(fId).params.length;
    const lastIsRest =
      paramCount > skip &&
      this.ctx.view().arenas.bodyOf(fId).params[paramCount - 1]!.rest;
    if (lastIsRest && given.length === paramCount) {
      const lastLowered = this.ctx
        .tables()
        .typing.lower(given[given.length - 1]!);
      if (this.typing().isTuple(lastLowered)) {
        const tuple = lastLowered as ObjectType;
        if (
          this.typing().tailOf(tuple).length === 0 &&
          this.typing().rec(tuple).rest === undefined
        )
          expandedTuple = tuple;
      }
    }
    const f = this.ctx.view().arenas.bodyOf(fId);
    for (let pi: usize = 0; pi < f.params.length; pi++) {
      const p: Ref<Param> = f.params[pi]!;
      const tupleRest =
        expandedTuple !== undefined && pi + 1 === f.params.length;
      if (
        this.ctx.view().defaulted.has(p) ||
        p.comptime ||
        (p.rest && !tupleRest)
      )
        throw unsupported(
          p.comptime
            ? `unsupported.${noun}WithComptimeParametersAsValues`
            : p.rest
              ? `unsupported.${noun}WithRestParametersAsValues`
              : `unsupported.${noun}WithDefaultsAsValues`,
          e,
        );
    }
    const fixedEnd: usize =
      expandedTuple !== undefined ? paramCount - 1 : given.length;
    let rawTypes: Type[] = [];
    for (let gi: usize = skip; gi < fixedEnd; gi++) rawTypes.push(given[gi]!);
    if (expandedTuple !== undefined) {
      for (const el of this.typing().elementsOf(expandedTuple))
        rawTypes.push(el);
    }
    // A function it takes is a stored callable, as a function type's parameters are.
    let types: Type[] = [];
    for (const t of rawTypes) {
      const bound = boundFunction(this.typing(), t);
      const fn = bound !== undefined ? bound : t;
      const r = recOf(this.typing(), fn);
      const stored =
        r?.kind === "function" && r.generic === undefined
          ? this.ctx.tables().typing.stored(fn as FunctionType)
          : t;
      if (
        kindOf(this.typing(), stored) === "function" ||
        kindOf(this.typing(), stored) === "closure" ||
        boundFunction(this.typing(), stored) !== undefined
      )
        throw unsupported(`unsupported.${noun}TakingFunctionsUsedValues`, e);
      types.push(stored);
    }
    const at = { start: e.start, end: e.end };
    // A parameter keeps its name unless it would hide the function, or has none of its own.
    const declared = this.ctx.view().arenas.bodyOf(fId);
    let names: string[] = [];
    let optional: boolean[] = [];
    let i: usize = 0;
    for (let k: usize = skip; k < fixedEnd; k++) {
      const p: Ref<Param> = declared.params[k]!;
      names.push(
        p.pattern.kind === "ident" &&
          !avoid.includes(p.pattern.name) &&
          p.pattern.name !== declared.name
          ? p.pattern.name
          : `${avoid[0]!}-arg${i}`,
      );
      optional.push(p.optional);
      i++;
    }
    if (expandedTuple !== undefined) {
      const elems = this.typing().elementsOf(expandedTuple);
      const req = this.typing().rec(expandedTuple).required ?? elems.length;
      for (let j: usize = 0; j < elems.length; j++) {
        names.push(`${avoid[0]!}-arg${i}`);
        optional.push(j >= req);
        i++;
      }
    }
    let clones: boolean[] = [];
    for (const t of types) clones.push(!this.typing().isCopy(t));
    let params: Param[] = [];
    for (let i: usize = 0; i < names.length; i++) {
      const id = nextId(this.ctx.tables().ids);
      const p: Param = {
        start: at.start,
        end: at.end,
        id,
        pattern: {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: names[i]!,
          start: at.start,
          end: at.end,
        },
        type: undefined,
        optional: optional[i]!,
        rest: false,
        default: undefined,
        modifiers: [],
        decorators: [],
        comptime: false,
      };
      this.ctx.tables().presetParams.set(cloneParam(p), types[i]!);
      const tables = this.ctx.tables();
      tables.namedParams.set(cloneParam(p), {
        fn: written,
        names: names.slice(),
        clones: clones.slice(),
      });
      params.push(p);
    }
    let args: Expr[] = [];
    if (receiver !== undefined) args.push(receiver!);
    for (const n of names)
      args.push({
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: n,
        start: at.start,
        end: at.end,
      });
    const callId = nextId(this.ctx.tables().ids);
    if (skip > 0) this.ctx.tables().thisCalls.addId(callId);
    const call: Expr = construct
      ? {
          id: callId,
          kind: "new",
          callee,
          typeArgs: [],
          args,
          start: at.start,
          end: at.end,
        }
      : {
          id: callId,
          kind: "call",
          callee,
          typeArgs: [],
          args,
          optional: false,
          start: at.start,
          end: at.end,
        };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replaceAt(id, {
      id: 0,
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params,
      returnType: undefined,
      body: call,
      start: at.start,
      end: at.end,
    });
    this.ctx.tables().madeArrows.addId(arrow.id);
    // Printed, it is the function it calls, under that function's own name.
    this.ctx
      .tables()
      .arrowNames.setId(arrow.id, written.slice(written.lastIndexOf(".") + 1));
    if (construct) this.ctx.tables().constructArrows.addId(arrow.id);
    return arrow;
  }

  // Refuses a type with a part JSON can't hold, saying why.
  /** @throws {CompileError} */
  jsonable(this: Mut<this>, t: Type, at: Ref<Span>, verb: string) {
    // What an unknown holds is known once the whole program is checked, and checked then.
    if (this.typing().holdsPart(t, (u) => this.typing().isUnknown(u), true)) {
      if (verb !== "written as")
        throw catalogued(
          "E0509",
          "expr.jsonParseUnknown",
          [],
          at.start,
          at.end,
        );
      this.ctx.told().writes.push({ start: at.start, end: at.end });
    }
    const part = this.unjsonPart(t, verb === "written as");
    // A 'never' holds no value, so there is nothing to write: an optional parameter of an
    // implicit type parameter is 'never' in a call leaving it out.
    if (part === undefined || (part === "never" && verb === "written as"))
      return;
    const r = recOf(this.typing(), part);
    const declared =
      r !== undefined && r.kind === "class"
        ? this.expecting().clsNode(part as ClassType).start
        : 0;
    const secret =
      r !== undefined &&
      r.kind === "class" &&
      this.fromStd(declared) &&
      this.ctx.declares(part as ClassType, "expose");
    const key =
      r === undefined
        ? "expr.jsonNoForm"
        : secret
          ? "expr.jsonSecret"
          : r.kind === "class"
            ? "expr.jsonClass"
            : r.kind === "variant"
              ? "expr.jsonEnum"
              : r.kind === "map"
                ? r.set
                  ? "expr.jsonSet"
                  : "expr.jsonMapKeys"
                : "expr.jsonNoForm";
    const named =
      r === undefined
        ? ""
        : r.kind === "class"
          ? r.name
          : r.kind === "variant"
            ? r.enum
            : "";
    throw catalogued(
      "E0509",
      key,
      [this.typing().show(part), verb, named],
      at.start,
      at.end,
    );
  }

  // Whether JSON can write t, with nothing left to ask once the program is checked.
  /** @throws {CompileError} */
  writable(this: Mut<this>, t: Type): boolean {
    return (
      !this.typing().holdsPart(t, (u) => this.typing().isUnknown(u), true) &&
      this.unjsonPart(t, true) === undefined
    );
  }

  // The first part of t JSON can't hold. Whether a class or a data enum derives Json (or, when
  // writing, defines a usable `toJSON()` method) is asked outside the walk, which can't lend the
  // checker: the walk stops at the first not yet known, which is asked and the walk run again, so
  // they are asked in the order the walk reaches them.
  /** @throws {CompileError} */
  private unjsonPart(
    this: Mut<this>,
    t: Type,
    write: boolean,
  ): Type | undefined {
    let known = new TypeMap<ClassType | VariantType, boolean>();
    let toJsons = new TypeMap<ClassType, Type>();
    let checked = new TypeSet<ClassType | VariantType>();
    for (;;) {
      const part = this.ctx
        .tables()
        .typing.unjson(t, (c) => known.get(c) === true, toJsons);
      const kind = kindOf(this.typing(), part);
      if (
        part === undefined ||
        (kind !== "class" && kind !== "variant") ||
        checked.has(part as ClassType)
      )
        return part;
      checked.add(part as ClassType);
      if (write && kind === "class") {
        const ret = this.classToJson(part as ClassType);
        if (ret !== undefined) {
          toJsons.set(part as ClassType, ret);
          continue;
        }
      }
      known.set(part as ClassType, this.derivesJson(part as ClassType));
    }
  }

  // Resolves a class's usable `toJSON()` method for `JSON.stringify`, recording it in
  // `tables.toJsons` and returning its spelled return type, or undefined if none applies.
  /** @throws {CompileError} */
  private classToJson(this: Mut<this>, c: ClassType): Type | undefined {
    const lowered = this.ctx.tables().typing.lower(c) as ClassType;
    const cached = this.ctx.view().toJsons.get(lowered);
    if (cached !== undefined) return cached.returns;
    const r = this.typing().rec(lowered);
    if (r.raw === true || r.date === true) return undefined;
    const methodId = this.expecting().inheritedOf(
      lowered,
      "methods",
      "toJSON",
    )?.bodyId;
    if (methodId === undefined) return undefined;
    const view = this.ctx.view();
    const method = view.arenas.bodyOf(methodId);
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
        (!p.optional && !view.defaulted.has(p) && p.rest !== true)
      )
        return undefined;
    }
    const at = { start: method.start, end: method.end };
    const instance = this.ctx.instanceOf(methodId, undefined);
    const returns = this.ctx.returnOf(instance, at);
    if (this.ctx.view().arenas.instanceOf(instance).throws !== undefined)
      return undefined;
    if (this.ctx.view().arenas.instanceOf(instance).concrete)
      this.ctx.tables().toJsons.set(lowered, { id: instance, returns });
    return returns;
  }

  /** @throws {CompileError} */
  private derivesJson(this: Mut<this>, t: ClassType | VariantType): boolean {
    const r = this.typing().rec(t);
    if (r.kind === "variant") {
      const name = r.enum;
      for (const info of this.ctx.enums().values())
        if (
          info.data !== undefined &&
          info.data.name === name &&
          info.data.json
        )
          return true;
      return false;
    }
    const derives = this.expecting().clsNode(t as ClassType).derives === undefined ? undefined : this.expecting().clsNode(t as ClassType).derives.clone();
    return derives !== undefined && derives.includes("Json");
  }

  // A method calling a callback converts each value it passes to the parameter's type, so a
  // literal may widen, except a reference or, with `converted` false, an index, which it passes
  // as it is. The argument always comes, so the parameter can't be optional.
  /** @throws {CompileError} */
  passedExactly(
    this: Mut<this>,
    name: string,
    given: Type,
    written: Type,
    p: Ref<Param> | undefined,
    at: Ref<Span>,
    converted = true,
  ) {
    const optional =
      p !== undefined && (p.optional || this.ctx.view().defaulted.has(p));
    if (optional && !this.ctx.tables().typing.sameLowered(given, written))
      throw catalogued(
        "E0506",
        "expr.callbackArgRequired",
        [name],
        at.start,
        at.end,
      );
    if (
      this.ctx.tables().typing.sameLowered(given, written) ||
      (converted &&
        !isRefType(this.typing(), given) &&
        this.ctx.tables().typing.fits(given, written))
    )
      return;
    if (optional)
      throw catalogued(
        "E0506",
        "expr.callbackArgRequired",
        [name],
        at.start,
        at.end,
      );
    // A declared function given by name takes its own value, which a lent element isn't.
    const named =
      p !== undefined ? this.ctx.view().namedParams.get(p) : undefined;
    if (named !== undefined && isRefType(this.typing(), given)) {
      const to = this.typing().rec(given).to;
      if (this.ctx.tables().typing.sameLowered(to, written)) {
        let passed: string[] = [];
        for (let i: usize = 0; i < named.names.length; i++)
          passed.push(
            named.clones[i] === true
              ? `${named.names[i]!}.clone()`
              : named.names[i]!,
          );
        const arrow = `(${named.names.join(", ")}) => ${named.fn}(${passed.join(", ")})`;
        throw catalogued(
          "E0506",
          "expr.callbackLendsNamed",
          [
            name,
            article(this.typing().show(given)),
            named.fn,
            this.typing().show(written),
            arrow,
            this.typing().show(given),
          ],
          at.start,
          at.end,
        );
      }
    }
    throw catalogued(
      "E0506",
      "expr.callbackPassesType",
      [
        name,
        article(this.typing().show(given)),
        article(this.typing().show(written)),
      ],
      at.start,
      at.end,
    );
  }

  // A closure that moves a capture out of itself can run only once, which a method calling it
  // again and again can't allow.
  /** @throws {CompileError} */
  runsOften(
    this: Mut<this>,
    c: ClosureType,
    name: string,
    calls: string,
    at: Ref<Span>,
  ) {
    const once = this.typing().rec(c).once;
    if (once !== undefined)
      throw catalogued(
        "E0210",
        "expr.callbackRunsOnce",
        [name, calls, once],
        at.start,
        at.end,
      );
  }

  // An argument checked against the parameter type it is passed as.
  /** @throws {CompileError} */
  argumentTo(this: Mut<this>, x: Ref<Expr>, to: Type): void {
    this.ctx.expect(x, to);
    const got = this.ctx.value(x);
    this.ctx.coerceAs(x, got, to, "expr.argumentNotAssignable", []);
  }

  // A `spawn` of a Promise: the task runs on any thread, so it must own all it uses.
  /** @throws {CompileError} */
  spawnOf(
    this: Mut<this>,
    e: Ref<Call>,
    spawning: string,
  ): { type: Type; what: string } {
    const t = this.ctx.value(e.args[0]!);
    const r = recOf(this.typing(), t);
    if (
      r?.kind !== "future" ||
      t === YIELD_NOW ||
      t === SLEEP ||
      this.ctx.tables().typing.leafOf.has(t as FutureType)
    )
      throw catalogued(
        "E0305",
        "expr.spawnPromise",
        [this.typing().show(t)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    const blocker = this.unsent(t);
    if (blocker !== undefined) {
      const promise = spawning === "spawn";
      const kind =
        typeof blocker !== "string" ? this.typing().kindOf(blocker) : undefined;
      const key =
        rustClassOf(this.ctx.tables().typing, blocker)?.local === true
          ? promise
            ? "expr.spawnPromiseLocal"
            : "expr.spawnFunctionLocal"
          : kind === "pointer"
            ? promise
              ? "expr.spawnPromisePointer"
              : "expr.spawnFunctionPointer"
            : kind === "interior"
              ? promise
                ? "expr.spawnPromiseInterior"
                : "expr.spawnFunctionInterior"
              : kind === "shared"
                ? promise
                  ? "expr.spawnPromiseShared"
                  : "expr.spawnFunctionShared"
                : promise
                  ? "expr.spawnPromiseBorrowed"
                  : "expr.spawnFunctionBorrowed";
      throw catalogued(
        "E0303",
        key,
        [spawning, this.typing().show(blocker)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    }
    const given = localRustIn(this.ctx.tables().typing, r.gives);
    if (given !== undefined)
      throw new CompileError(
        "E0303",
        `'${spawning}' gives its result to whoever awaits it, on any thread, so it can't give a '${this.typing().show(given)}', which ${KEPT_LOCAL}`,
        e.args[0]!.start,
        e.args[0]!.end,
      );
    return {
      type: this.ctx.tables().typing.handleType(r.gives, r.throws),
      what: "'spawn'",
    };
  }

  // `taskGroup(async (group) => ...)`: the closure's call with a new group, whose future is done
  // once the closure and every task spawned into the group are. It is awaited where it is made,
  // as a combined future is.
  /** @throws {CompileError} */
  taskGroup(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (!this.ctx.st.async)
      throw catalogued(
        "E0301",
        "expr.taskGroupAsync",
        [],
        e.callee.start,
        e.callee.end,
      );
    if (!this.ctx.view().awaitedNow.has(e))
      throw catalogued("E0305", "expr.taskGroupAwaited", [], e.start, e.end);
    if (e.args.length !== 1 && e.args.length !== 2)
      throw catalogued("E0305", "expr.taskGroupArgs", [], e.start, e.end);
    const given: Ref<Expr> = e.args[e.args.length - 1]!;
    const limit = e.args.length === 2 ? this.groupLimit(e.args[0]!) : undefined;
    if (given.kind !== "arrow" || !given.async || given.params.length !== 1)
      throw catalogued(
        "E0305",
        "expr.taskGroupArrow",
        [],
        given.start,
        given.end,
      );
    const group = this.ctx.tables().typing.blockType("TaskGroup");
    const signature = this.ctx
      .tables()
      .typing.functionType(["group"], [group], "void");
    this.ctx.tables().typing.groupCallbacks.add(signature);
    this.ctx.tables().typing.openThrows.add(signature);
    const made: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "task group",
      start: given.start,
      end: given.start,
    };
    const limited: Expr[] = limit === undefined ? [] : [limit];
    const fresh: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: made,
      typeArgs: [],
      args: limited,
      optional: false,
      start: given.start,
      end: given.start,
    };
    const run: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: cloneExpr(given),
      typeArgs: [],
      args: [fresh],
      optional: false,
      start: given.start,
      end: given.end,
    };
    this.ctx.expect(given, signature);
    const later = this.ctx.tables();
    const replaced = later.rewrites.replace(e, { ...e, args: [run] });
    const t =
      replaced.kind === "call" ? this.ctx.value(replaced.args[0]!) : "void";
    const r = recOf(this.typing(), t);
    if (r?.kind !== "future")
      throw catalogued(
        "E0305",
        "expr.taskGroupArrow",
        [],
        given.start,
        given.end,
      );
    this.ctx.tables().groupCalls.addId(replaced.id);
    return {
      type: this.ctx
        .tables()
        .typing.groupFuture(t as FutureType, { start: e.start, end: e.end }),
      what: "'taskGroup'",
    };
  }

  // The `n` of `taskGroup({ maxConcurrent: n }, ...)`, the argument the group is made with.
  /** @throws {CompileError} */
  private groupLimit(this: Mut<this>, options: Ref<Expr>): Expr {
    if (options.kind !== "object" || options.props.length !== 1)
      throw catalogued(
        "E0305",
        "expr.taskGroupOptions",
        [],
        options.start,
        options.end,
      );
    const p: Ref<ObjectProp> = options.props[0]!;
    if (p.kind === "property" && p.key === "maxConcurrent")
      return cloneExpr(p.value);
    if (
      p.kind === "shorthand" &&
      p.name === "maxConcurrent" &&
      p.default === undefined
    )
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: p.name,
        start: p.start,
        end: p.end,
      };
    throw catalogued("E0305", "expr.taskGroupOptions", [], p.start, p.end);
  }

  // `group.spawn(p)`: the Promise runs as a task the group waits for. What it throws surfaces
  // where the group is awaited, so it joins what the group's closure throws; only that closure's
  // own body, spawning into its own group, can say so.
  /** @throws {CompileError} */
  groupSpawn(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingTaskGroupMethods",
        callee,
      );
    if (e.args.length !== 1)
      throw catalogued("E0305", "expr.groupSpawnArgs", [], e.start, e.end);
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
      if (made.kind === "call") return this.groupSpawned(made, callee);
    }
    return this.groupSpawned(e, callee);
  }

  /** @throws {CompileError} */
  private groupSpawned(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const handle = this.spawnOf(e, "spawn").type as HandleType;
    const throws = this.typing().rec(handle).throws;
    if (throws !== undefined) {
      const local =
        callee.object.kind === "ident"
          ? this.ctx.held().locals.getById(callee.object.id)
          : undefined;
      const own =
        this.ctx.st.grouping &&
        local !== undefined &&
        this.ctx.view().arenas.localOf(local).param;
      if (!own)
        throw catalogued(
          "E0306",
          "expr.groupSpawnThrows",
          [this.typing().show(throws)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      this.ctx.raisePast(e, throws);
    }
    return { type: "void", what: "'spawn'" };
  }

  /** @throws {CompileError} */
  socketStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    which:
      "TcpListener" | "TcpStream" | "UnixListener" | "UnixStream" | "UdpSocket",
  ): { type: Type; what: string } {
    const listens =
      which === "TcpListener" ||
      which === "UnixListener" ||
      which === "UdpSocket";
    const internal =
      e.start >= STD_BASE &&
      (which === "TcpListener" || which === "TcpStream") &&
      callee.name === "unix";
    const unix = internal || which === "UnixListener" || which === "UnixStream";
    const method: "bind" | "connect" = listens ? "bind" : "connect";
    if (callee.name !== method && !internal)
      throw catalogued(
        "E0502",
        "expr.socketStaticMethod",
        [which, callee.name, method],
        callee.start,
        callee.end,
      );
    const name = `'${which}.${callee.name}'`;
    if (
      !this.ctx.st.runtime &&
      e.start < STD_BASE &&
      stdModuleAt(this.ctx.tables().files, e.start) === undefined
    )
      throw catalogued(
        "E0301",
        "expr.socketRuntime",
        [`${which}.${callee.name}`],
        e.start,
        e.end,
      );
    // Connecting waits, so it may take an AbortSignal; binding doesn't.
    const most: usize = unix ? 1 : 2;
    const signalled = method === "connect" && e.args.length === most + 1;
    if (e.args.length !== most && !signalled) {
      const key = unix
        ? method === "connect"
          ? "expr.socketPathConnectArgs"
          : "expr.socketPathArgs"
        : method === "connect"
          ? "expr.socketHostConnectArgs"
          : "expr.socketHostArgs";
      throw catalogued(
        "E0504",
        key,
        [`${which}.${callee.name}`, which, method],
        e.start,
        e.end,
      );
    }
    if (signalled) this.signalArgument(e.args[most]!, name);
    this.ctx.expect(e.args[0]!, "string");
    const h = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(
      e.args[0]!,
      h,
      "string",
      unix ? "expr.socketPathString" : "expr.hostString",
      [],
    );
    if (!unix) {
      this.ctx.expect(e.args[1]!, "i64");
      const p = this.ctx.value(e.args[1]!);
      this.ctx.coerceAs(e.args[1]!, p, "i64", "expr.portI64", []);
    }
    const gives: Type =
      unix || which === "UdpSocket"
        ? this.ctx.tables().typing.blockType(which)
        : "void";
    const error = this.socketError(signalled);
    return {
      type: this.ctx
        .tables()
        .typing.leafFuture(method, gives, error, signalled),
      what: name,
    };
  }

  // The std `IoError` class, which failed socket calls throw.
  ioError(this: Mut<this>): Type {
    return this.ctx.view().arenas.classOf(this.ctx.classes().get("IoError")!)
      .type;
  }

  // What a socket's wait throws: an IoError, or an AbortError too when it was given a signal.
  socketError(this: Mut<this>, signalled: boolean): Type {
    if (!signalled) return this.ioError();
    const io = this.ioError();
    const abort = this.abortError();
    return this.ctx.tables().typing.unionType([io, abort]);
  }

  // A wait's AbortSignal, lent to it: the wait keeps a count on it of its own.
  /** @throws {CompileError} */
  signalArgument(this: Mut<this>, a: Ref<Expr>, what: string) {
    const signal = this.ctx.tables().typing.blockType("AbortSignal");
    const given = this.ctx.value(a);
    const lent = this.ctx.tables().typing.refType(signal, false);
    this.ctx.coerceAs(a, given, lent, "expr.signalArgument", [what]);
  }

  // `new Promise<T>(executor)`, rewritten as the prelude's cell its executor settles, awaited.
  // T is written or the `Promise<T>` it meets; reject's error is its annotation's, or what the
  // function declares it throws, or `Error`.
  /** @throws {CompileError} */
  promiseNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    list: Ref<Expr[]>,
  ): Expr {
    if (list.length !== 1 || list[0]!.kind === "spread")
      throw catalogued("E0305", "expr.promiseNewExecutor", [], e.start, e.end);
    if (e.typeArgs.length > 1)
      throw catalogued("E0305", "expr.promiseTypeArg", [], e.start, e.end);
    return this.promiseFrom(e, list[0]!);
  }

  /** @throws {CompileError} */
  private promiseFrom(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    executor: Ref<Expr>,
  ): Expr {
    const expected = this.ctx.exprsState.wanted.get(e);
    // A stored `Promise<T>`, or one a parameter takes, gives its T and can't throw; one awaited
    // where a T is wanted gives that T and may.
    const stored =
      expected === undefined
        ? undefined
        : this.expecting().promiseMet(expected);
    let gives: Type | undefined;
    if (e.typeArgs.length > 0) gives = this.ctx.resolveType(e.typeArgs[0]!);
    else
      gives =
        stored !== undefined ? stored : this.ctx.exprsState.awaitedAs.get(e);
    if (gives === undefined)
      throw catalogued("E0305", "expr.promiseGivesUnknown", [], e.start, e.end);
    // The executor as declared, an arrow or a function: whether it is async, how many parameters
    // it takes and how reject's is annotated.
    let declared = false;
    let declaredAsync = false;
    let declaredTakes: usize = 0;
    let annotated: TypeNode | undefined = undefined;
    if (executor.kind === "arrow") {
      declared = true;
      declaredAsync = executor.async;
      declaredTakes = executor.params.length;
      if (executor.params.length > 1 && executor.params[1]!.type !== undefined)
        annotated = cloneTypeNode(executor.params[1]!.type!);
    } else if (
      executor.kind === "ident" &&
      this.ctx.lookup(executor.name, undefined) === undefined
    ) {
      const body = this.ctx
        .view()
        .arenas.bodyOf(this.ctx.byName().get(executor.name));
      if (body !== undefined) {
        declared = true;
        declaredAsync = body.async === true;
        declaredTakes = body.params.length;
        if (body.params.length > 1 && body.params[1]!.type !== undefined)
          annotated = cloneTypeNode(body.params[1]!.type!);
      }
    }
    let raw: Type | undefined = undefined;
    if (!declared) {
      const t = this.ctx.value(executor);
      raw = this.ctx.tables().typing.lower(t);
    }
    const bound =
      raw !== undefined ? boundFunction(this.typing(), raw) : undefined;
    const held = bound !== undefined ? bound : raw;
    const r = recOf(this.typing(), held);
    // Its signature, when it is a value of a function type.
    let typed = false;
    let fnReturns: Type = "void";
    let fnParams: Type[] = [];
    if (r?.kind === "closure" || r?.kind === "function") {
      typed = true;
      fnReturns = r.returns;
      fnParams = r.params.slice();
    } else if (held !== undefined && this.expecting().isCallable(held)) {
      const arg5156_1 = this.typing().rec(held as DynType).of;
      const callable = this.typing().callableOf.get(arg5156_1);
      const cr = recOf(this.typing(), callable);
      if (cr?.kind === "function") {
        typed = true;
        fnReturns = cr.returns;
        fnParams = cr.params.slice();
      }
    }
    if (!declared && !typed)
      throw catalogued(
        "E0305",
        "expr.promiseExecutorType",
        [this.typing().show(held!)],
        executor.start,
        executor.end,
      );
    const returned = typed ? recOf(this.typing(), fnReturns) : undefined;
    let async = declaredAsync;
    if (!async && returned !== undefined) {
      const inner = returned.kind === "dyn" ? returned.of : fnReturns;
      async =
        returned.kind === "future" ||
        this.typing().promiseElement(inner) !== undefined;
    }
    if (async)
      throw catalogued(
        "E0305",
        "expr.executorAsync",
        [],
        executor.start,
        executor.end,
      );
    const takes = declared ? declaredTakes : fnParams.length;
    const rejects = takes >= 2;
    if (rejects && stored !== undefined)
      throw catalogued(
        "E0305",
        "expr.promiseStoredReject",
        [this.typing().show(expected!)],
        executor.start,
        executor.end,
      );
    // Reject's own type, written on the executor's parameter or in its signature.
    const reason =
      annotated !== undefined
        ? this.ctx.resolveType(annotated)
        : fnParams.length > 1
          ? fnParams[1]!
          : undefined;
    const rejecting = recOf(this.typing(), reason);
    let signature: Type[] | undefined = undefined;
    if (rejecting?.kind === "function") signature = rejecting.params.slice();
    else if (reason !== undefined && this.expecting().isCallable(reason)) {
      const arg5194_1 = this.typing().rec(reason as DynType).of;
      const callable = this.typing().callableOf.get(arg5194_1);
      const cr = recOf(this.typing(), callable);
      if (cr?.kind === "function") signature = cr.params.slice();
    }
    if (
      reason !== undefined &&
      (signature === undefined || signature.length !== 1)
    )
      throw catalogued(
        "E0305",
        "expr.rejectType",
        [this.typing().show(reason)],
        annotated !== undefined ? annotated.start : executor.start,
        annotated !== undefined ? annotated.end : executor.end,
      );
    let error: Type;
    if (signature !== undefined && signature.length > 0) error = signature[0]!;
    else {
      const thrown = this.ctx.throwsDeclared();
      error =
        thrown !== undefined
          ? thrown
          : this.ctx.view().arenas.classOf(this.ctx.classes().get("Error")!)
              .type;
    }
    const variant = `${rejects ? "" : " resolve"}${gives === "void" ? " void" : ""}`;
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    if (rejects) typeArgs.push(this.presetNode(error, e));
    const at = { start: e.start, end: e.end };
    const cell: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: `promise cell${variant}`,
        ...at,
      },
      typeArgs: cloneTypeNodes(typeArgs),
      args: [cloneExpr(executor)],
      optional: false,
      ...at,
    };
    const awaitId = nextId(this.ctx.tables().ids);
    const tables = this.ctx.tables();
    const awaited = tables.rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: {
        id: awaitId,
        kind: "ident",
        name: `promise await${variant}`,
        ...at,
      },
      typeArgs: cloneTypeNodes(typeArgs),
      args: [cloneExpr(cell)],
      optional: false,
      ...at,
    });
    if (gives !== "void") {
      const resolves = rejects ? "" : " resolve";
      const tables = this.ctx.tables();
      tables.promiseVariants.set(cell, {
        name: `promise cell${resolves}`,
        typeArgs: cloneTypeNodes(typeArgs),
      });
      const later = this.ctx.tables();
      later.promiseVariants.setId(awaited.id, {
        name: `promise await${resolves}`,
        typeArgs,
      });
    }
    return awaited;
  }

  // A type argument for a rewritten call, standing for a type already known.
  presetNode(this: Mut<this>, t: Type, at: Ref<Span>): TypeNode {
    const made: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: this.typing().show(t),
      args: [],
      start: at.start,
      end: at.end,
    };
    this.ctx.tables().presetTypes.set(cloneTypeNode(made), t);
    return made;
  }

  // `setTimeout(callback, ms)`, `setInterval`, `setImmediate(callback)`, `queueMicrotask` and
  // std's `__nextTick` behind `process.nextTick`, and the clears, rewritten as the std's timers.
  /** @throws {CompileError} */
  timerCall(this: Mut<this>, e: Ref<Call>, called: string): Call {
    const name = called === "__nextTick" ? "process.nextTick" : called;
    const at = { start: e.start, end: e.end };
    if (e.typeArgs.length > 0)
      throw new CompileError(
        "E0106",
        `'${name}' takes no type arguments`,
        e.start,
        e.end,
      );
    if (e.args.some((a) => a.kind === "spread"))
      throw new CompileError(
        "E0504",
        `'${name}' takes its arguments written out, not spread`,
        e.start,
        e.end,
      );
    if (
      name === "clearTimeout" ||
      name === "clearInterval" ||
      name === "clearImmediate"
    ) {
      if (e.args.length > 1)
        throw new CompileError(
          "E0504",
          `'${name}' takes the timer to clear`,
          e.start,
          e.end,
        );
      const cleared: Expr =
        e.args.length > 0
          ? cloneExpr(e.args[0]!)
          : {
              id: nextId(this.ctx.tables().ids),
              kind: "null",
              start: at.start,
              end: at.end,
            };
      return this.timerHelper(e, "timeout clear", [cleared]);
    }
    // The runtime's kind of timer: a timeout, an interval, a tick, a microtask or an immediate.
    const kind = TIMER_KINDS.indexOf(called);
    const due = kind < 2;
    if (e.args.length === 0)
      throw new CompileError(
        "E0504",
        due
          ? `'${name}' takes the function to run, then the milliseconds to wait`
          : `'${name}' takes the function to run`,
        e.start,
        e.end,
      );
    if (
      !this.ctx.st.runtime &&
      !this.ctx.st.async &&
      e.start < STD_BASE &&
      stdModuleAt(this.ctx.tables().files, e.start) === undefined
    )
      throw new CompileError(
        "E0301",
        `'${name}' can only be used inside an 'async' function here, where the runtime is running`,
        e.callee.start,
        e.callee.end,
      );
    this.ctx.tables().timerNames.setId(e.id, name);
    const first: usize = due ? 2 : 1;
    if (kind === 2 || kind === 3) {
      if (e.args.length > 1)
        throw new CompileError(
          "E0504",
          `'${name}' takes only the function to run; pass values through an arrow, as in '${name}(() => f(a))'`,
          e.args[1]!.start,
          e.args[e.args.length - 1]!.end,
        );
    } else if (e.args.length > first + 2)
      throw new CompileError(
        "E0504",
        `'${name}' passes at most two arguments on to its function so far; pass the rest through an arrow, as in '${name}(() => f(a, b, c)${due ? ", ms" : ""})'`,
        e.args[first + 2]!.start,
        e.args[e.args.length - 1]!.end,
      );
    // What it passes on is captured when the timer is set, so each is a name or a literal, which
    // capturing then and reading later can't tell apart.
    let passed: Expr[] = [];
    for (let i: usize = first; i < e.args.length; i++)
      passed.push(cloneExpr(e.args[i]!));
    for (const x of passed)
      if (!plainArg(x))
        throw new CompileError(
          "E0504",
          `'${name}' passes on a name or a literal; give this value a name first, as in 'const v = ...; ${name}(f, ${due ? "ms, " : ""}v)'`,
          x.start,
          x.end,
        );
    // The callback runs inside an async arrow the timer keeps, which owns what it captures. It is
    // named or written in place, so making that arrow evaluates nothing early or late.
    const written: Ref<Expr> = e.args[0]!;
    const callback = this.timerCallback(written, passed, name);
    const span = { start: callback.start, end: callback.end };
    // Each run passes its own copy of a value that doesn't copy, as each of node's runs passes it.
    let given: Expr[] = [];
    for (let i: usize = 0; i < passed.length; i++)
      given.push(this.timerPassed(passed[i]!));
    const run: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: cloneExpr(callback),
      args: given,
      typeArgs: [],
      optional: false,
      start: span.start,
      end: span.end,
    };
    const body: Expr = this.givesPromise(callback)
      ? {
          id: nextId(this.ctx.tables().ids),
          kind: "unary",
          op: "await",
          operand: run,
          start: span.start,
          end: span.end,
        }
      : run;
    const own = keptAsWritten(callback);
    const promised = this.givesPromise(callback);
    const kept: Expr = own
      ? callback
      : {
          id: nextId(this.ctx.tables().ids),
          kind: "arrow",
          move: written.kind === "arrow" && written.move,
          async: true,
          typeParams: [],
          params: [],
          returnType: undefined,
          body: [
            {
              id: nextId(this.ctx.tables().ids),
              kind: "expr",
              expr: body,
              start: span.start,
              end: span.end,
            },
          ],
          start: span.start,
          end: span.end,
        };
    this.ctx.tables().timerWrappers.addId(kept.id);
    if (!own) this.ctx.tables().madeArrows.addId(kept.id);
    const wrapper: Expr = promised
      ? {
          id: nextId(this.ctx.tables().ids),
          kind: "call",
          callee: {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: "timer detached",
            start: span.start,
            end: span.end,
          },
          args: [kept],
          typeArgs: [],
          optional: false,
          start: span.start,
          end: span.end,
        }
      : kept;
    const loop: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "timer loop",
        start: at.start,
        end: at.end,
      },
      args: [],
      typeArgs: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
    const ms: Expr =
      due && e.args.length > 1
        ? cloneExpr(e.args[1]!)
        : {
            id: nextId(this.ctx.tables().ids),
            kind: "int",
            value: 0n,
            start: at.start,
            end: at.end,
          };
    this.ctx.tables().timerSets.addId(e.id);
    const kindArg: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "int",
      value: BigInt(kind),
      start: at.start,
      end: at.end,
    };
    return this.timerHelper(e, "timerSet", [wrapper, ms, kindArg, loop]);
  }

  // `t.unref()`, `t.ref()` and `t.hasRef()` on a timer's id, calls of the prelude's helpers.
  timerMethod(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): Call {
    const helper =
      callee.name === "unref"
        ? "timeout unref"
        : callee.name === "ref"
          ? "timeout ref"
          : "timeout has ref";
    const named: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: helper,
      start: callee.start,
      end: callee.end,
    };
    const made = this.replacedCall(e, {
      ...callNode(e),
      callee: named,
      args: [cloneExpr(callee.object)],
      typeArgs: [],
    });
    // The receiver was checked already; its check as the argument reads the type it gave.
    this.ctx.exprsState.once.add(callee.object.id);
    return made;
  }

  // A call of the std's timer helper `named` in place of `e`.
  private timerHelper(
    this: Mut<this>,
    e: Ref<Call>,
    named: string,
    args: Expr[],
  ): Call {
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: named,
      start: e.callee.start,
      end: e.callee.end,
    };
    return this.replacedCall(e, { ...callNode(e), callee, args, typeArgs: [] });
  }

  // A timer's callback, named or written in place; an arrow's unwritten parameters take the types
  // of what is passed, as TypeScript infers.
  /** @throws {CompileError} */
  private timerCallback(
    this: Mut<this>,
    callback: Ref<Expr>,
    passed: Ref<Expr[]>,
    name: string,
  ): Expr {
    if (callback.kind === "ident") return cloneExpr(callback);
    if (callback.kind !== "arrow")
      throw catalogued(
        "E0504",
        "expr.timerCallback",
        [name],
        callback.start,
        callback.end,
      );
    let params: Param[] = [];
    for (let i: usize = 0; i < callback.params.length; i++) {
      if (callback.params[i]!.type === undefined && i < passed.length) {
        const v = this.ctx.value(passed[i]!);
        const widened = this.typing().widenLet(v);
        const type = this.presetNode(widened, callback.params[i]!);
        const tables = this.ctx.tables();
        params.push(
          tables.rewrites.replaceParam(callback.params[i]!, {
            ...cloneParam(callback.params[i]!),
            type,
          }),
        );
      } else params.push(cloneParam(callback.params[i]!));
    }
    const arrow = cloneExpr(callback);
    if (arrow.kind !== "arrow") return arrow;
    // Inside the arrow the timer keeps, which takes what `move` says to, it only borrows, so it can
    // run any number of times.
    const move = arrow.move && keptAsWritten(arrow);
    return this.ctx
      .tables()
      .rewrites.replace(callback, { ...arrow, params, move });
  }

  // What a timer passes its callback on each run: a name of a value that doesn't copy is cloned.
  /** @throws {CompileError} */
  private timerPassed(this: Mut<this>, x: Ref<Expr>): Expr {
    if (x.kind !== "ident") return cloneExpr(x);
    const t = this.ctx.value(x);
    if (this.typing().isCopy(t)) return cloneExpr(x);
    const id = nextId(this.ctx.tables().ids);
    return {
      id,
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(x),
        name: "clone",
        optional: false,
        start: x.start,
        end: x.end,
      },
      args: [],
      typeArgs: [],
      optional: false,
      start: x.start,
      end: x.end,
    };
  }

  // Whether a timer's callback gives a Promise to await: an async arrow or one whose body calls a
  // function that does, or a function or value that does.
  private givesPromise(this: Mut<this>, callback: Ref<Expr>): boolean {
    if (callback.kind === "arrow") {
      if (callback.async) return true;
      // A block body gives what its last statement returns.
      if (!Array.isArray(callback.body))
        return (
          callback.body.kind === "call" &&
          this.givesPromise(callback.body.callee)
        );
      const n = callback.body.length;
      return n > 0 && this.returnsPromise(callback.body[n - 1]!);
    }
    if (callback.kind !== "ident") return false;
    const localId = this.ctx.lookup(callback.name, undefined);
    if (localId === undefined) {
      const f = this.ctx
        .view()
        .arenas.bodyOf(this.ctx.byName().get(callback.name));
      if (f === undefined) return false;
      if (f.async === true) return true;
      return (
        f.returnType !== undefined &&
        f.returnType.kind === "ref" &&
        f.returnType.name === "Promise"
      );
    }
    const declared = this.ctx.view().arenas.localOf(localId).type;
    const held = this.ctx.tables().typing.lower(declared);
    const r = recOf(this.typing(), held);
    const fn =
      r?.kind === "closure" || r?.kind === "function"
        ? r
        : this.expecting().isCallable(held)
          ? recOf(
              this.typing(),
              this.typing().callableOf.get(
                this.typing().rec(held as DynType).of,
              ),
            )
          : undefined;
    const returns = fn?.returns;
    return (
      returns !== undefined &&
      (kindOf(this.typing(), returns) === "future" ||
        this.expecting().promiseMet(returns) !== undefined)
    );
  }

  // Whether a block's last statement returns a call giving a Promise.
  private returnsPromise(this: Mut<this>, s: Ref<Stmt>): boolean {
    return (
      s.kind === "return" &&
      s.value !== undefined &&
      s.value.kind === "call" &&
      this.givesPromise(s.value.callee)
    );
  }

  // `Promise.withResolvers<T>()`, rewritten as the prelude's cell with its promise and the
  // closures settling it; reject's error is what the function declares it throws, or `Error`.
  /** @throws {CompileError} */
  promiseResolvers(this: Mut<this>, e: Ref<Call>): Call {
    if (e.args.length > 0)
      throw catalogued(
        "E0305",
        "expr.noArgs",
        ["Promise.withResolvers"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 1)
      throw catalogued(
        "E0305",
        "expr.withResolversTypeArg",
        [],
        e.start,
        e.end,
      );
    if (e.typeArgs.length === 0)
      throw catalogued("E0305", "expr.withResolversGives", [], e.start, e.end);
    const gives = this.ctx.resolveType(e.typeArgs[0]!);
    const declared = this.ctx.throwsDeclared();
    const error =
      declared !== undefined
        ? declared
        : this.ctx.view().arenas.classOf(this.ctx.classes().get("Error")!).type;
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name:
        gives === "void"
          ? "promise with resolvers void"
          : "promise with resolvers",
      start: e.start,
      end: e.end,
    };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    typeArgs.push(this.presetNode(error, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void")
      tables.promiseVariants.setId(made.id, {
        name: "promise with resolvers",
        typeArgs: cloneTypeNodes(made.typeArgs),
      });
    return made;
  }

  // `e` replaced by `call`, a call made from it.
  private replacedCall(this: Mut<this>, e: Ref<Call>, call: Call): Call {
    const made = this.ctx.tables().rewrites.replace(e, cloneExpr(call));
    if (made.kind === "call") return made;
    return call;
  }

  // Records a std Router's `channel<In, Out>(path, version, handler)`, for `fishc client`; one
  // whose types are inferred, or whose version isn't a number as written, isn't recorded.
  /** @throws {CompileError} */
  private channelRoute(this: Mut<this>, e: Ref<Call>, found: BodyId): void {
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind !== "member" ||
      e.typeArgs.length !== 2 ||
      e.args.length < 3 ||
      this.ctx.view().routes.has(e)
    )
      return;
    const method = this.ctx.view().arenas.bodyOf(found);
    if (
      method.start < STD_BASE ||
      method.owner === undefined ||
      this.typing().rec(method.owner!).name !== "Router"
    )
      return;
    const router =
      callee.object.kind === "ident"
        ? this.ctx.lookup(callee.object.name, undefined)
        : undefined;
    const first: Ref<Expr> = e.args[0]!;
    const version: Ref<Expr> = e.args[1]!;
    if (version.kind !== "int") return;
    const sent = this.ctx.resolveType(e.typeArgs[0]!);
    const answered = this.ctx.resolveType(e.typeArgs[1]!);
    this.ctx.tables().routes.set(cloneExpr(e), {
      mount: false,
      method: "GET",
      path: first.kind === "string" ? first.value : undefined,
      router,
      body: sent,
      response: answered,
      channel: true,
      version: `${version.value}`,
    });
  }

  // Inspects a middleware argument passed to `router.use(mw)` or assigned to a local variable
  // and classifies it as a built-in auth scheme, authorization guard, or known non-auth std
  // middleware. Returns undefined for custom/opaque middleware the compiler can't inspect.
  classifyMiddleware(
    this: Mut<this>,
    arg: Ref<Expr>,
  ): RouterAuthSpec[] | undefined {
    if (arg.kind === "ident") {
      const localId = this.ctx.lookup(arg.name, undefined);
      if (localId === undefined) return undefined;
      const bound = this.ctx.view().middlewareBindings.get(localId!);
      if (bound === undefined) return undefined;
      let copy: RouterAuthSpec[] = [];
      for (const s of bound!) copy.push({ ...s });
      return copy;
    }
    if (arg.kind !== "call") return undefined;
    const callee: Ref<Expr> = arg.callee;
    if (callee.kind === "ident") {
      const body = this.ctx
        .view()
        .arenas.bodyOf(this.ctx.byName().get(callee.name));
      if (body === undefined) return undefined;
      const mod = stdModuleAt(this.ctx.view().files, body!.start);
      if (mod === undefined) return undefined;
      if (mod === "std:auth") {
        if (body!.name === "bearerAuth") return [{ kind: "bearer" }];
        if (body!.name === "basicAuth") return [{ kind: "basic" }];
        if (body!.name === "apiKeyAuth") {
          const hdr =
            arg.args.length >= 2
              ? objectStringProp(arg.args[1]!, "header")
              : undefined;
          const qry =
            arg.args.length >= 2
              ? objectStringProp(arg.args[1]!, "query")
              : undefined;
          if (hdr !== undefined && qry !== undefined)
            return [
              { kind: "apiKeyHeader", name: hdr! },
              { kind: "apiKeyQuery", name: qry! },
            ];
          if (qry !== undefined) return [{ kind: "apiKeyQuery", name: qry! }];
          return [{ kind: "apiKeyHeader", name: hdr ?? "X-API-Key" }];
        }
        if (body!.name === "requireRole") return [{ kind: "authz" }];
      }
      if (mod === "std:session" && body!.name === "session") {
        const cookieName =
          arg.args.length >= 1
            ? objectStringProp(arg.args[0]!, "name")
            : undefined;
        return [{ kind: "session", name: cookieName ?? "sid" }];
      }
      if (
        mod === "std:cors" ||
        mod === "std:ratelimit" ||
        mod === "std:logger" ||
        mod === "std:compress" ||
        mod === "std:security" ||
        mod === "std:csrf" ||
        mod === "std:etag" ||
        mod === "std:timeout" ||
        mod === "std:httpcache" ||
        mod === "std:sentry" ||
        mod === "std:idempotency" ||
        mod === "std:faults"
      )
        return [{ kind: "none" }];
      return undefined;
    }
    if (
      callee.kind === "member" &&
      callee.name === "require" &&
      callee.object.kind === "ident"
    ) {
      const localId = this.ctx.lookup(callee.object.name, undefined);
      if (localId !== undefined) {
        const localType = this.ctx.view().arenas.localOf(localId!).type;
        if (
          typeof localType !== "string" &&
          this.typing().kindOf(localType) === "class"
        ) {
          const rec = this.typing().rec(localType as ClassType);
          if (
            rec.name === "Permissions" ||
            (rec.generic !== undefined && rec.generic!.name === "Permissions")
          ) {
            try {
              const classId = this.ctx.classOf(localType as ClassType);
              const methodId = this.ctx
                .view()
                .arenas.classOf(classId)
                .methods.get("require");
              if (methodId !== undefined) {
                const b = this.ctx.view().arenas.bodyOf(methodId!);
                if (stdModuleAt(this.ctx.view().files, b.start) === "std:auth")
                  return [{ kind: "authz" }];
              }
            } catch (_e) {}
          }
        }
      }
    }
    return undefined;
  }

  // Parses explicit `{ security: ... }` passed as the second argument of `router.use(mw, options)`.
  private parseManualSecurity(arg: Ref<Expr>): RouterAuthSpec[] | undefined {
    if (arg.kind !== "object") return undefined;
    let sec: Ref<Expr> | undefined = undefined;
    for (const p of arg.props) {
      if (
        p.kind === "property" &&
        typeof p.key === "string" &&
        p.key === "security"
      ) {
        sec = p.value;
        break;
      }
    }
    if (sec === undefined) return undefined;
    const s: Ref<Expr> = sec!;
    if (s.kind === "string") {
      if (s.value === "bearer") return [{ kind: "bearer" }];
      if (s.value === "basic") return [{ kind: "basic" }];
      if (s.value === "session") return [{ kind: "session", name: "sid" }];
      if (s.value === "none") return [{ kind: "none" }];
      return undefined;
    }
    if (s.kind === "object") {
      const kind = objectStringProp(s, "type");
      if (kind === "http") {
        const scheme = objectStringProp(s, "scheme");
        const customName = objectStringProp(s, "name");
        if (scheme === "bearer")
          return [{ kind: "bearer", scheme: customName }];
        if (scheme === "basic") return [{ kind: "basic", scheme: customName }];
      } else if (kind === "apiKey") {
        const where = objectStringProp(s, "in");
        const keyName = objectStringProp(s, "name");
        const customScheme = objectStringProp(s, "scheme");
        if (keyName === undefined) return undefined;
        if (where === "header")
          return [
            { kind: "apiKeyHeader", name: keyName!, scheme: customScheme },
          ];
        if (where === "query")
          return [
            { kind: "apiKeyQuery", name: keyName!, scheme: customScheme },
          ];
        if (where === "cookie")
          return [{ kind: "session", name: keyName!, scheme: customScheme }];
      }
    }
    return undefined;
  }

  // Records auth or opaque middleware attached via `router.use(...)` for OpenAPI generation.
  private recordRouterUse(
    this: Mut<this>,
    e: Ref<Call>,
    router: LocalId | undefined,
  ): void {
    if (router === undefined || this.ctx.view().routerAuth.has(e.id)) return;
    let specs: RouterAuthSpec[] | undefined =
      e.args.length >= 2 ? this.parseManualSecurity(e.args[1]!) : undefined;
    if (specs === undefined && e.args.length >= 1)
      specs = this.classifyMiddleware(e.args[0]!);
    if (specs === undefined) specs = [{ kind: "opaque" }];
    let entries: RouterAuth[] = [];
    for (const s of specs!) {
      entries.push({
        router: router!,
        kind: s.kind,
        name: s.name,
        scheme: s.scheme,
        start: e.start,
        end: e.end,
      });
    }
    this.ctx.tables().routerAuth.set(e.id, entries);
  }

  // The arguments of a route added to std's Router or StateRouter whose handler says its body's
  // type or what it answers with, can throw, or is async: the handler becomes a plain one,
  // `handler |> (async (req) => ...)`, whose arrow reads the body as JSON or a form, answers 400
  // with why when it isn't that, calls the handler, answers with what it gives as JSON or as its own
  // response, and answers what it throws by the error's type. As the pipe's value the handler
  // keeps what it captures, so the arrow captures nothing of its own. Its helpers are std's, under
  // names no program can write. A StateRouter's handler takes its state second, before the body.
  // Past those, each parameter is given by its type, as axum's extractors are: the request, the
  // state, what a class implementing std's FromRequest makes of the request, once per request, or
  // a clone of the one field of the state of that type; the one parameter left is the body.
  /** @throws {CompileError} */
  routeArgs(this: Mut<this>, e: Ref<Call>, found: BodyId): Expr[] | undefined {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || e.start >= STD_BASE) return undefined;
    const added = ROUTE_METHODS.includes(callee.name) && e.args.length === 2;
    const used =
      callee.name === "use" && (e.args.length === 1 || e.args.length === 2);
    const mounted =
      (callee.name === "route" || callee.name === "mount") &&
      e.args.length === 2;
    if (callee.name === "channel") {
      this.channelRoute(e, found);
      return undefined;
    }
    const versioned =
      callee.name === "version" && (e.args.length === 2 || e.args.length === 3);
    const serves = SERVES.includes(callee.name) && e.args.length > 0;
    // `ws(path, options, handler)`, written with the options before the handler, as Hono and the
    // ws package write them, is std's `ws(path, handler, options)`.
    const swapped =
      callee.name === "ws" &&
      e.args.length === 3 &&
      (e.args[1]!.kind === "object" ||
        e.args[2]!.kind === "arrow" ||
        e.args[2]!.kind === "function");
    if (
      !added &&
      !used &&
      !mounted &&
      !versioned &&
      !swapped &&
      !serves &&
      (callee.name !== "route" || e.args.length !== 3)
    )
      return undefined;
    const method = this.ctx.view().arenas.bodyOf(found);
    const owner = method.start >= STD_BASE ? method.owner : undefined;
    if (owner === undefined) return undefined;
    const named = this.typing().rec(owner).name;
    const state = routerState(this.typing(), owner);
    if (named !== "Router" && state === undefined) return undefined;
    if (used) {
      const router =
        callee.object.kind === "ident"
          ? this.ctx.lookup(callee.object.name, undefined)
          : undefined;
      this.recordRouterUse(e, router);
      return undefined;
    }
    if (callee.name === "mount" && state === undefined) return undefined;
    if (versioned) return named === "Router" ? this.versionArgs(e) : undefined;
    if (serves) {
      const at: Ref<Expr> = e.args[0]!;
      const router =
        callee.object.kind === "ident"
          ? this.ctx.lookup(callee.object.name, undefined)
          : undefined;
      if (!this.ctx.view().served.has(e.id))
        this.ctx.tables().served.set(e.id, {
          router,
          path: at.kind === "string" ? at.value : undefined,
          prefix:
            callee.name === "static" || callee.name === "__staticEmbedded",
        });
    }
    if (swapped)
      return named === "Router"
        ? [cloneExpr(e.args[0]!), cloneExpr(e.args[2]!), cloneExpr(e.args[1]!)]
        : undefined;
    if (serves) return undefined;
    const skip: usize = state === undefined ? 1 : 2;
    // Each call is recorded once, as written: checked again, its handler is the one made here.
    const record = !this.ctx.view().routes.has(e);
    const router =
      callee.object.kind === "ident"
        ? this.ctx.lookup(callee.object.name, undefined)
        : undefined;
    const first: Ref<Expr> = e.args[0]!;
    const given: Ref<Expr> = e.args[e.args.length - 1]!;
    if (mounted) {
      const child =
        given.kind === "ident"
          ? this.ctx.lookup(given.name, undefined)
          : undefined;
      if (record)
        this.ctx.tables().routes.set(cloneExpr(e), {
          mount: true,
          path: first.kind === "string" ? first.value : undefined,
          router,
          child,
        });
      return undefined;
    }
    const where: Ref<Expr> = e.args[e.args.length - 2]!;
    const patterns =
      where.kind === "string"
        ? this.routePatterns(where.value, where, added)
        : undefined;
    const reading =
      where.kind === "string" ? this.paramsRead(given, where.value) : undefined;
    const rewrote = reading !== undefined;
    const handler: Expr = reading ?? cloneExpr(given);
    const at: Span = { start: handler.start, end: handler.end };
    const typed = this.typedHandler(handler, skip, state);
    const into =
      typed !== undefined &&
      typed.gives !== undefined &&
      typed.gives !== "void" &&
      this.intoResponse(typed.gives!, at.start, at.end);
    const verb = added
      ? callee.name
      : first.kind === "string"
        ? first.value.toLowerCase()
        : undefined;
    if (record) {
      const handlerBody =
        handler.kind === "ident"
          ? this.ctx.byName().get(handler.name)
          : undefined;
      const handlerLocal =
        handler.kind === "ident" && handlerBody === undefined
          ? this.ctx.lookup(handler.name, undefined)
          : undefined;
      const handlerId = handler.kind === "arrow" ? handler.id : undefined;
      this.ctx.tables().routes.set(cloneExpr(e), {
        mount: false,
        method: verb === undefined ? undefined : verb.toUpperCase(),
        path: where.kind === "string" ? where.value : undefined,
        router,
        body: typed?.reads,
        response: into ? undefined : typed?.gives,
        handlerBody,
        handlerLocal,
        handlerId,
        handlerStart: handler.kind === "arrow" ? handler.start : undefined,
        handlerEnd: handler.kind === "arrow" ? handler.end : undefined,
      });
    }
    if (typed === undefined) {
      if (!rewrote && patterns === undefined) return undefined;
      let plain: Expr[] = [];
      for (let i: usize = 0; i + 1 < e.args.length; i++)
        plain.push(cloneExpr(e.args[i]!));
      plain.push(handler);
      if (patterns !== undefined) plain.push(patterns!);
      return plain;
    }
    const stated = state !== undefined;
    if (typed.reads !== undefined && verb === "get")
      throw catalogued(
        "E0511",
        stated ? "expr.handlerStateGetBody" : "expr.handlerGetBody",
        [],
        at.start,
        at.end,
      );
    if (typed.reads !== undefined) this.jsonable(typed.reads, at, "read from");
    if (typed.gives !== undefined && typed.gives !== "void" && !into)
      this.jsonable(typed.gives, at, "written as");
    const request = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("Request")!).type;
    // As a pipe's value the handler meets no function type to take its parameters' types from.
    if (
      handler.kind === "arrow" &&
      handler.params.length > 0 &&
      handler.params[0]!.type === undefined
    )
      this.ctx
        .tables()
        .presetParams.set(cloneParam(handler.params[0]!), request);
    if (
      state !== undefined &&
      handler.kind === "arrow" &&
      handler.params.length > 1 &&
      handler.params[1]!.type === undefined
    )
      this.ctx
        .tables()
        .presetParams.set(cloneParam(handler.params[1]!), state!);
    // What a parameter is given is made first, inside the try so what making it throws is answered
    // too, and before the state may be moved into the call.
    let passed: string[] = [];
    let made = "";
    let froms: { slot: string; name: string }[] = [];
    for (let i: usize = 0; i < typed.roles.length; i++) {
      const role: Ref<HandlerRole> = typed.roles[i]!;
      if (role.kind === "from") {
        made += `const fsh_dep${i} = ${role.awaits ? "await " : ""}fsh_from${i}.fromRequest(req.clone()); `;
        froms.push({ slot: `fsh_from${i}`, name: role.name });
      } else if (role.kind === "field")
        made += `const fsh_dep${i} = state.${role.name}${role.copies ? "" : ".clone()"}; `;
      passed.push(
        role.kind === "from" || role.kind === "field"
          ? `fsh_dep${i}`
          : role.kind,
      );
    }
    // A named function is called by its name, since one that throws can't be a pipe's value.
    const byName = handler.kind === "ident";
    const run = `${typed.awaits ? "await " : ""}${byName ? "fsh_handler" : "%"}(${passed.join(", ")})`;
    const usesReq = typed.roles.some(
      (r) => r.kind === "req" || r.kind === "body" || r.kind === "from",
    );
    const usesState = typed.roles.some(
      (r) => r.kind === "state" || r.kind === "field",
    );
    const head = `${usesReq ? "req" : "_req"}${state === undefined ? "" : usesState ? ", state" : ", _state"}`;
    // The body is read as its Content-Type says: JSON when that is JSON or absent, a form's fields
    // when the body's type is fields a form gives, and any other is answered 415.
    const shape =
      typed.reads === undefined
        ? undefined
        : formShape(this.typing(), typed.reads!);
    const read =
      typed.reads === undefined
        ? ""
        : `let body: fsh_body; const fsh_kind = fsh_media(req, ${shape !== undefined}); if (fsh_kind === 415) return fsh_unsupported(req, ${shape !== undefined}); try { if (fsh_kind === 0) body = await fsh_read<fsh_body>(req); else body = await fsh_form<fsh_body>(req, ${JSON.stringify(shape ?? "")}); } catch (e) { return fsh_refused(req, e); } `;
    const answer =
      made +
      (typed.gives === undefined
        ? `return ${run};`
        : typed.gives === "void"
          ? `${run}; return fsh_empty();`
          : `const out: fsh_out = ${run}; return ${into ? "fsh_into" : "fsh_json"}(out);`);
    const wrapper = `(async (${head}) => { ${read}try { ${answer} } catch (fsh_error) { return fsh_caught(fsh_error); } })`;
    const text = byName ? wrapper : `fsh_handler |> ${wrapper}`;
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let slots: TypeNode[] = [];
    let names: Expr[] = [];
    let caught: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (
        n.of === "typeNode" &&
        n.node.kind === "ref" &&
        n.node.name.startsWith("fsh_")
      )
        slots.push(cloneTypeNode(n.node));
      else if (
        n.of === "expr" &&
        n.node.kind === "ident" &&
        n.node.name.startsWith("fsh_")
      )
        names.push(cloneExpr(n.node));
      else if (
        n.of === "pattern" &&
        n.node.kind === "ident" &&
        n.node.name.startsWith("fsh_")
      )
        caught.push(clonePattern(n.node));
    });
    // An arrow's types are read as it wrote them; a named function's are its declaration's. What
    // the handler gives is held as that type, so a field written `name?: T` is left out while empty.
    let rewrites = new Rewrites();
    for (const slot of slots) {
      if (slot.kind !== "ref") continue;
      if (slot.name === "fsh_body") {
        if (typed.body !== undefined)
          rewrites.replaceTypeNode(slot, cloneTypeNode(typed.body!));
        else
          this.ctx.tables().presetTypes.set(cloneTypeNode(slot), typed.reads!);
      } else if (typed.answer !== undefined)
        rewrites.replaceTypeNode(slot, cloneTypeNode(typed.answer!));
      else this.ctx.tables().presetTypes.set(cloneTypeNode(slot), typed.gives!);
    }
    for (const name of names) {
      if (name.kind !== "ident") continue;
      if (name.name === "fsh_handler")
        rewrites.replace(
          name,
          typed.gives === undefined
            ? this.answering(cloneExpr(handler), at.start, at.end)
            : cloneExpr(handler),
        );
      else if (name.name.startsWith("fsh_from")) {
        const slot = name.name;
        rewrites.replace(name, {
          ...name,
          name: froms.find((f) => f.slot === slot)!.name,
        });
      } else
        rewrites.replace(name, {
          ...name,
          name: `router ${name.name.slice(4)}`,
        });
    }
    // The check makes this try a plain block when the handler throws nothing.
    for (const p of caught)
      if (p.kind === "ident")
        rewrites.replacePattern(p, { ...p, name: `router ${p.name.slice(4)}` });
    const wrapped = rebuiltExpr(parsed, rewrites);
    const arrow =
      wrapped.kind === "pipe" ? cloneExpr(wrapped.body) : cloneExpr(wrapped);
    if (arrow.kind === "arrow") {
      this.ctx.tables().presetParams.set(cloneParam(arrow.params[0]!), request);
      if (state !== undefined)
        this.ctx
          .tables()
          .presetParams.set(cloneParam(arrow.params[1]!), state!);
      this.ctx.tables().madeArrows.addId(arrow.id);
    }
    let args: Expr[] = [];
    for (let i: usize = 0; i + 1 < e.args.length; i++)
      args.push(cloneExpr(e.args[i]!));
    args.push(wrapped);
    if (patterns !== undefined) args.push(patterns!);
    return args;
  }

  // The ':name{pattern}' segments of a route's literal path as the array of regexes std's Router
  // takes after the handler, each matching a whole segment, in the order they are written. Each is
  // a `new RegExp` of a string literal at the path, so it is compiled, and refused, while
  // compiling. Undefined when the path has none.
  /** @throws {CompileError} */
  private routePatterns(
    this: Mut<this>,
    path: string,
    at: Ref<Expr>,
    added: boolean,
  ): Expr | undefined throws CompileError {
    let made: string[] = [];
    for (const s of path.split("/")) {
      const brace = s.indexOf("{");
      if (!s.startsWith(":") || brace < 0) continue;
      if (!s.endsWith("}"))
        throw catalogued(
          "E0508",
          "expr.routePatternSlash",
          [s.slice(1, brace)],
          at.start,
          at.end,
        );
      made.push(
        `new RegExp(${JSON.stringify(`^(?:${s.slice(brace + 1, -1)})$`)})`,
      );
    }
    if (made.length === 0) return undefined;
    if (!added)
      throw catalogued(
        "E0508",
        "expr.routePatternMethod",
        [],
        at.start,
        at.end,
      );
    return respanExpr(
      parseExpression(`[${made.join(", ")}]`, this.ctx.tables().ids),
      { start: at.start, end: at.end },
    );
  }

  // `api.version(name, router, converters?)`, recorded as a mount under `/<name>` and checked
  // against the version added to `api` before it: each route both define for a method and path
  // must answer a type fitting the older one's, or one of `converters`, top-level functions named
  // in an array, must take the newer type and give the older. The converters become std's
  // converted routes, each an async closure reading the newer handler's JSON, converting it and
  // writing it back; a non-2xx response passes as it is.
  /** @throws {CompileError} */
  private versionArgs(this: Mut<this>, e: Ref<Call>): Expr[] | undefined {
    if (this.ctx.view().routes.has(e) || e.callee.kind !== "member")
      return undefined;
    const api =
      e.callee.object.kind === "ident"
        ? this.ctx.lookup(e.callee.object.name, undefined)
        : undefined;
    const first: Ref<Expr> = e.args[0]!;
    const given: Ref<Expr> = e.args[1]!;
    const child =
      given.kind === "ident"
        ? this.ctx.lookup(given.name, undefined)
        : undefined;
    const name = first.kind === "string" ? first.value : undefined;
    let versions: Route[] = [];
    for (const [_node, r] of [...this.ctx.view().routes])
      if (r.versioned === true && api !== undefined && r.router === api)
        versions.push({ ...r });
    this.ctx.tables().routes.set(cloneExpr(e), {
      mount: true,
      path: name,
      router: api,
      child,
      versioned: true,
    });
    let converters: { name: string; from: Type; to: Type }[] = [];
    if (e.args.length === 3) converters = this.converters(e.args[2]!);
    if (api === undefined || child === undefined) {
      if (e.args.length === 3)
        throw catalogued("E0515", "expr.versionUnchecked", [], e.start, e.end);
      return undefined;
    }
    let converted: string[] = [];
    let slots: Map<string, Type> = new Map<string, Type>();
    let used: Map<string, string> = new Map<string, string>();
    if (versions.length > 0) {
      const older = this.versionRoutes(versions, versions.length - 1);
      const newer = this.routesOf(child!);
      for (const r of newer) {
        if (r.route.response === undefined) continue;
        const o = older.find(
          (x) =>
            x.route.method === r.route.method && x.route.path === r.route.path,
        );
        if (o === undefined || o.route.response === undefined) continue;
        const now = r.route.response!;
        const was = o.route.response!;
        if (this.ctx.tables().typing.fits(now, was)) continue;
        let c: { name: string; from: Type; to: Type } | undefined = undefined;
        for (const x of converters)
          if (
            c === undefined &&
            x.from === now &&
            this.ctx.tables().typing.fits(x.to, was)
          )
            c = { name: x.name, from: x.from, to: x.to };
        if (c === undefined) {
          const prior =
            versions[versions.length - 1]!.path ?? "the older version";
          throw catalogued(
            "E0515",
            "expr.versionChanged",
            [
              `${r.route.method!} ${r.route.path!}`,
              prior,
              this.changed(now, was),
              this.typing().show(now),
              this.typing().show(was),
            ],
            r.start,
            r.end,
          );
        }
        const i = converted.length;
        slots.set(`fsh_from${i}`, now);
        slots.set(`fsh_to${i}`, c!.to);
        used.set(`fsh_conv${i}`, c!.name);
        converted.push(
          `{ method: ${JSON.stringify(r.route.method!)}, path: ${JSON.stringify(r.route.path!)}, convert: async (fsh_res: fsh_response) => { if (fsh_res.status < 200 || fsh_res.status > 299) return fsh_res; let fsh_newer: fsh_from${i}; try { fsh_newer = await fsh_res.json<fsh_from${i}>(); } catch (fsh_e) { return fsh_text(fsh_e.message); } const fsh_older: fsh_to${i} = fsh_conv${i}(fsh_newer); return fsh_json(fsh_older); } }`,
        );
      }
    }
    let args: Expr[] = [cloneExpr(first), cloneExpr(given)];
    if (converted.length === 0) return e.args.length === 3 ? args : undefined;
    const third: Ref<Expr> = e.args[2]!;
    const at: Span = { start: third.start, end: third.end };
    const tb = this.ctx.tables();
    const parsed = respanExpr(
      parseExpression(`[${converted.join(", ")}]`, tb.ids),
      at,
    );
    const response = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("Response")!).type;
    let types: TypeNode[] = [];
    let names: Expr[] = [];
    let patterns: Pattern[] = [];
    let arrows: usize[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (
        n.of === "typeNode" &&
        n.node.kind === "ref" &&
        n.node.name.startsWith("fsh_")
      )
        types.push(cloneTypeNode(n.node));
      else if (
        n.of === "expr" &&
        n.node.kind === "ident" &&
        n.node.name.startsWith("fsh_")
      )
        names.push(cloneExpr(n.node));
      else if (
        n.of === "pattern" &&
        n.node.kind === "ident" &&
        n.node.name.startsWith("fsh_")
      )
        patterns.push(clonePattern(n.node));
      else if (n.of === "expr" && n.node.kind === "arrow")
        arrows.push(n.node.id);
    });
    let rewrites = new Rewrites();
    for (const t of types)
      if (t.kind === "ref")
        this.ctx
          .tables()
          .presetTypes.set(
            cloneTypeNode(t),
            t.name === "fsh_response" ? response : slots.get(t.name)!,
          );
    for (const x of names)
      if (x.kind === "ident")
        rewrites.replace(x, {
          ...x,
          name: used.get(x.name) ?? `router ${x.name.slice(4)}`,
        });
    for (const p of patterns)
      if (p.kind === "ident")
        rewrites.replacePattern(p, { ...p, name: `router ${p.name.slice(4)}` });
    for (const id of arrows) this.ctx.tables().madeArrows.addId(id);
    args.push(rebuiltExpr(parsed, rewrites));
    return args;
  }

  // The converter functions an API version names, in an array: each a top-level function of one
  // parameter, both types written.
  /** @throws {CompileError} */
  private converters(
    this: Mut<this>,
    given: Ref<Expr>,
  ): { name: string; from: Type; to: Type }[] {
    if (given.kind !== "array")
      throw catalogued(
        "E0515",
        "expr.versionConverters",
        [],
        given.start,
        given.end,
      );
    let out: { name: string; from: Type; to: Type }[] = [];
    for (const x of given.elements) {
      if (x === null)
        throw catalogued(
          "E0515",
          "expr.versionConverter",
          [],
          given.start,
          given.end,
        );
      const id =
        x.kind === "ident" && this.ctx.lookup(x.name, undefined) === undefined
          ? this.ctx.byName().get(x.name)
          : undefined;
      const f =
        id === undefined ? undefined : this.ctx.view().arenas.bodyOf(id);
      if (
        x.kind !== "ident" ||
        f === undefined ||
        genericIn(f!) ||
        f!.params.length !== 1 ||
        f!.params[0]!.type === undefined ||
        f!.returnType === undefined
      )
        throw catalogued("E0515", "expr.versionConverter", [], x.start, x.end);
      const fromNode = cloneTypeNode(f!.params[0]!.type!);
      const toNode = cloneTypeNode(f!.returnType!);
      const from = this.ctx.resolveType(fromNode);
      const to = this.ctx.resolveType(toNode);
      out.push({ name: x.name, from, to });
    }
    return out;
  }

  // The routes added to the router held in `router`, the first for each method and path, with
  // the spans of their handlers; routes for every method are left out.
  private routesOf(
    this: Mut<this>,
    router: LocalId,
  ): { route: Route; start: usize; end: usize }[] {
    let out: { route: Route; start: usize; end: usize }[] = [];
    for (const [node, r] of [...this.ctx.view().routes]) {
      if (
        r.mount ||
        r.router !== router ||
        r.method === undefined ||
        r.method === "ALL" ||
        r.path === undefined
      )
        continue;
      if (
        out.some((x) => x.route.method === r.method && x.route.path === r.path)
      )
        continue;
      const handler: Ref<Expr> =
        node.kind === "call" && node.args.length > 0
          ? node.args[node.args.length - 1]!
          : node;
      out.push({ route: { ...r }, start: handler.start, end: handler.end });
    }
    return out;
  }

  // The routes the k-th version's prefix serves: its own, then the version before it's that it
  // doesn't redefine.
  private versionRoutes(
    this: Mut<this>,
    versions: Ref<Route[]>,
    k: usize,
  ): { route: Route; start: usize; end: usize }[] {
    const v: Ref<Route> = versions[k]!;
    let out: { route: Route; start: usize; end: usize }[] = [];
    if (v.child !== undefined) out = this.routesOf(v.child!);
    if (k === 0) return out;
    for (const r of this.versionRoutes(versions, k - 1))
      if (
        !out.some(
          (x) =>
            x.route.method === r.route.method && x.route.path === r.route.path,
        )
      )
        out.push({ route: { ...r.route }, start: r.start, end: r.end });
    return out;
  }

  // What changed between an older response type and a newer one that doesn't fit it: the first
  // field of the older one the newer drops or retypes.
  private changed(this: Mut<this>, now: Type, was: Type): string {
    const shape = kindOf(this.typing(), was);
    if (
      typeof now === "string" ||
      typeof was === "string" ||
      (shape !== "object" && shape !== "class")
    )
      return "its type changed";
    const fresh = this.typing().fieldsOf(now);
    for (const f of this.typing().fieldsOf(was)) {
      const g = fresh.find((x) => x.name === f.name);
      if (g === undefined) return `the field '${f.name}' is removed`;
      if (!this.ctx.tables().typing.fits(g!.type, f.type))
        return `the field '${f.name}' is now '${this.typing().show(g!.type)}', not '${this.typing().show(f.type)}'`;
    }
    return "its type changed";
  }

  // A handler arrow reading `.params` of its request, added at a path written as a literal, made
  // to read the path's :params instead: its body first binds them, typed by std's RouteParams of
  // the path, under a name no program can write, and each `req.params` reads that binding. A
  // function inside that takes a parameter of the request's name is left as it is.
  /** @throws {CompileError} */
  private paramsRead(
    this: Mut<this>,
    handler: Ref<Expr>,
    path: string,
  ): Expr | undefined throws CompileError {
    if (handler.kind !== "arrow" || handler.params.length === 0)
      return undefined;
    const first: Ref<Pattern> = handler.params[0]!.pattern;
    if (first.kind !== "ident") return undefined;
    // A first parameter typed as anything but the request is given by its type.
    if (
      handler.params[0]!.type !== undefined &&
      refName(handler.params[0]!.type!) !== "Request"
    )
      return undefined;
    const req = first.name;
    const root = handler.id;
    let reads: Expr[] = [];
    walkWhile({ of: "expr", node: handler }, (n) => {
      if (n.of !== "expr") return true;
      const x = n.node;
      if ((x.kind === "arrow" || x.kind === "function") && x.id !== root)
        return !x.params.some(
          (q) => q.pattern.kind === "ident" && q.pattern.name === req,
        );
      if (
        x.kind === "member" &&
        x.name === "params" &&
        !x.optional &&
        x.object.kind === "ident" &&
        x.object.name === req
      )
        reads.push(cloneExpr(x));
      return true;
    });
    if (reads.length === 0) return undefined;
    let names: string[] = [];
    for (const s of path.split("/")) {
      const name = s.includes("{") ? s.slice(1, s.indexOf("{")) : s.slice(1);
      if (s.startsWith(":") && !names.includes(name)) names.push(name);
    }
    const props = names
      .map((n) => `${JSON.stringify(n)}: ${req}.param(${JSON.stringify(n)})`)
      .join(", ");
    const text = `(() => { const fsh_params: RouteParams<${JSON.stringify(path)}> = { ${props} }; return fsh_value; })`;
    const at: Span = { start: handler.start, end: handler.end };
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let named: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (
        n.of === "pattern" &&
        n.node.kind === "ident" &&
        n.node.name === "fsh_params"
      )
        named.push(clonePattern(n.node));
    });
    let hidden = new Rewrites();
    for (const p of named)
      if (p.kind === "ident")
        hidden.replacePattern(p, { ...p, name: "route params" });
    const made = rebuiltExpr(parsed, hidden);
    let rewrites = new Rewrites();
    for (const r of reads)
      rewrites.replace(
        { id: idOfExpr(r) },
        {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: "route params",
          start: r.start,
          end: r.end,
        },
      );
    const rewritten = rebuiltExpr(cloneExpr(handler), rewrites);
    if (
      made.kind !== "arrow" ||
      rewritten.kind !== "arrow" ||
      !Array.isArray(made.body)
    )
      return undefined;
    const bind = cloneStmt(made.body[0]!);
    const ret = cloneStmt(made.body[1]!);
    let body: Stmt[] = [bind];
    if (Array.isArray(rewritten.body))
      for (const s of rewritten.body) body.push(cloneStmt(s));
    else if (ret.kind === "return")
      body.push({ ...ret, value: cloneExpr(rewritten.body) });
    return { ...rewritten, body };
  }

  // A handler arrow written with no return type gives a Response, as the router's own handler
  // type says: as a pipe's value it meets no type to take that from, and one that only throws
  // would otherwise give nothing.
  private answering(
    this: Mut<this>,
    handler: Expr,
    start: usize,
    end: usize,
  ): Expr {
    if (handler.kind !== "arrow" || handler.returnType !== undefined)
      return handler;
    const response: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: "Response",
      args: [],
      start,
      end,
    };
    const returnType: TypeNode = handler.async
      ? {
          id: nextId(this.ctx.tables().ids),
          kind: "ref",
          name: "Promise",
          args: [response],
          start,
          end,
        }
      : response;
    return { ...handler, returnType };
  }

  // Whether a type makes its own response, satisfying std's IntoResponse.
  /** @throws {CompileError} */
  private intoResponse(
    this: Mut<this>,
    t: Type,
    start: usize,
    end: usize,
  ): boolean {
    return this.satisfies(t, "IntoResponse", start, end);
  }

  // Whether a type satisfies the std interface `name`.
  /** @throws {CompileError} */
  private satisfies(
    this: Mut<this>,
    t: Type,
    name: string,
    start: usize,
    end: usize,
  ): boolean {
    if (typeof t === "string") return false;
    const refId = nextId(this.ctx.tables().ids);
    const trait = this.ctx.resolveType({
      id: refId,
      kind: "ref",
      name,
      args: [],
      start,
      end,
    });
    return (
      isInterface(this.typing(), trait) &&
      unsatisfied(t, trait, this.ctx.members(), { start, end }) === undefined
    );
  }

  // The std helper a route's made catch answers its error with, by the error's type: its own
  // response, a thrown Response as it is, a string as a 500's text, and anything else, unions of
  // errors included, as a 500 that says nothing of it.
  // ponytail: a union is never asked for each member's own response; match on its members when
  // a handler throwing several kinds of IntoResponse error needs that.
  /** @throws {CompileError} */
  caughtBy(this: Mut<this>, error: Ref<Expr>): string {
    const id = error.kind === "ident" ? this.ctx.peek(error.name) : undefined;
    if (id === undefined) return "router failed";
    const t = this.ctx.view().arenas.localOf(id).type;
    if (t === "string") return "router text";
    if (
      t ===
      this.ctx.view().arenas.classOf(this.ctx.classes().get("Response")!).type
    )
      return "router given";
    return this.intoResponse(t, error.start, error.end)
      ? "router into"
      : "router failed";
  }

  // Whether an expression is manifestly a string value (string literal, template literal, or `+`
  // with one).
  private isStringExpr(e: Ref<Expr>): boolean {
    if (e.kind === "string" || e.kind === "template") return true;
    if (e.kind === "binary" && e.op === "+")
      return this.isStringExpr(e.left) || this.isStringExpr(e.right);
    return false;
  }

  // Synthesizes a return type node when an unannotated route handler arrow returns a string
  // expression, so it is wrapped as a string response instead of being stamped as Response.
  private inferredStringReturn(
    this: Mut<this>,
    handler: Ref<Extract<Expr, { kind: "arrow" }>>,
  ): TypeNode | undefined {
    let returnsString: boolean;
    if (!Array.isArray(handler.body)) {
      returnsString = this.isStringExpr(handler.body);
    } else {
      const root = handler.id;
      let sawReturn = false;
      let allString = true;
      walkWhile({ of: "expr", node: handler }, (n) => {
        if (
          n.of === "expr" &&
          (n.node.kind === "arrow" ||
            n.node.kind === "function" ||
            n.node.kind === "class") &&
          n.node.id !== root
        )
          return false;
        if (
          n.of === "stmt" &&
          (n.node.kind === "function" || n.node.kind === "class")
        )
          return false;
        if (n.of === "stmt" && n.node.kind === "return") {
          sawReturn = true;
          if (n.node.value === undefined || !this.isStringExpr(n.node.value!))
            allString = false;
        }
        return true;
      });
      returnsString = sawReturn && allString;
    }
    if (!returnsString) return undefined;
    const strNode: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: "string",
      args: [],
      start: handler.start,
      end: handler.end,
    };
    if (!handler.async) return strNode;
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: "Promise",
      args: [strNode],
      start: handler.start,
      end: handler.end,
    };
  }

  // Wraps an already-checked synchronous route handler that can throw in an async pipe arrow
  // with try/catch forwarding thrown values to `router caught`, matching `routeArgs`.
  /** @throws {CompileError} */
  wrapThrowingSyncRoute(
    this: Mut<this>,
    handler: Ref<Expr>,
    paramCount: usize,
    state: Type | undefined,
    awaits: boolean,
    returnsVoid: boolean,
    at: Ref<Span>,
  ): Expr {
    const usesReq = paramCount >= 1;
    const usesState = state !== undefined && paramCount >= 2;
    const head = `${usesReq ? "req" : "_req"}${state === undefined ? "" : usesState ? ", state" : ", _state"}`;
    let passed: string[] = [];
    if (usesReq) passed.push("req");
    if (usesState) passed.push("state");
    const call = `${awaits ? "await " : ""}%(${passed.join(", ")})`;
    const body = returnsVoid
      ? `${call}; return fsh_empty();`
      : `return ${call};`;
    const text = `fsh_handler |> (async (${head}) => { try { ${body} } catch (fsh_error) { return fsh_caught(fsh_error); } })`;
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let names: Expr[] = [];
    let caught: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (
        n.of === "expr" &&
        n.node.kind === "ident" &&
        n.node.name.startsWith("fsh_")
      )
        names.push(cloneExpr(n.node));
      else if (
        n.of === "pattern" &&
        n.node.kind === "ident" &&
        n.node.name.startsWith("fsh_")
      )
        caught.push(clonePattern(n.node));
    });
    let rewrites = new Rewrites();
    for (const name of names) {
      if (name.kind !== "ident") continue;
      if (name.name === "fsh_handler")
        rewrites.replace(name, cloneExpr(handler));
      else
        rewrites.replace(name, {
          ...name,
          name: `router ${name.name.slice(4)}`,
        });
    }
    for (const p of caught)
      if (p.kind === "ident")
        rewrites.replacePattern(p, { ...p, name: `router ${p.name.slice(4)}` });
    const wrapped = rebuiltExpr(parsed, rewrites);
    const request = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("Request")!).type;
    if (wrapped.kind === "pipe" && wrapped.body.kind === "arrow") {
      this.ctx
        .tables()
        .presetParams.set(cloneParam(wrapped.body.params[0]!), request);
      if (state !== undefined)
        this.ctx
          .tables()
          .presetParams.set(cloneParam(wrapped.body.params[1]!), state!);
      this.ctx.tables().madeArrows.addId(wrapped.body.id);
      return { ...wrapped, value: cloneExpr(handler) };
    }
    return wrapped;
  }

  // What a route's handler says, for an arrow written in place or a function named there, or
  // undefined for one that says nothing a wrapper is needed for. `skip` is how many parameters
  // come before the body's when they are written with no type: the request, then the state.
  /** @throws {CompileError} */
  private typedHandler(
    this: Mut<this>,
    handler: Ref<Expr>,
    skip: usize,
    state: Type | undefined,
  ): RouteHandler | undefined {
    if (handler.kind === "arrow") {
      if (handler.typeParams.length > 0) return undefined;
      const returns =
        handler.returnType === undefined
          ? this.inferredStringReturn(handler)
          : cloneTypeNode(handler.returnType);
      return this.handlerTypes(
        handler.params,
        returns,
        handler.async,
        handler.throws !== undefined,
        undefined,
        skip,
        state,
      );
    }
    if (
      handler.kind !== "ident" ||
      this.ctx.lookup(handler.name, undefined) !== undefined
    )
      return undefined;
    const id = this.ctx.byName().get(handler.name);
    if (id === undefined || genericIn(this.ctx.view().arenas.bodyOf(id)))
      return undefined;
    const f = cloneSignature(this.ctx.view().arenas.bodyOf(id));
    if (f.foreign === true || f.js !== undefined) return undefined;
    const returns =
      f.returnType === undefined ? undefined : cloneTypeNode(f.returnType);
    return this.handlerTypes(
      f.params,
      returns,
      f.async === true,
      f.throws !== undefined,
      id,
      skip,
      state,
    );
  }

  // A written return type that isn't a Response is what the handler answers with, and each
  // parameter is given what its type says; one written with no type is the request or the state by
  // its place. A function `named` is typed where it is declared. An async handler is wrapped
  // whatever it says, since only its check finds whether it throws.
  /** @throws {CompileError} */
  private handlerTypes(
    this: Mut<this>,
    params: Ref<Param[]>,
    returns: TypeNode | undefined,
    async: boolean,
    throws: boolean,
    named: BodyId | undefined,
    skip: usize,
    state: Type | undefined,
  ): RouteHandler | undefined {
    let awaits = async;
    let given: TypeNode | undefined = undefined;
    if (
      returns !== undefined &&
      returns.kind === "ref" &&
      returns.name === "Promise" &&
      returns.args.length === 1
    ) {
      given = cloneTypeNode(returns.args[0]!);
      awaits = true;
    } else if (returns !== undefined && !async) given = cloneTypeNode(returns);
    const gives =
      given === undefined
        ? undefined
        : this.ctx.resolveType(cloneTypeNode(given!));
    const response = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("Response")!).type;
    const request = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("Request")!).type;
    const answers = gives !== response ? gives : undefined;
    const answer =
      named === undefined && answers !== undefined ? given : undefined;
    let declared: Type[] | undefined = undefined;
    if (named !== undefined) {
      const instance = this.ctx.instanceOf(named, undefined);
      declared = this.ctx.paramTypes(instance);
    }
    let roles: HandlerRole[] = [];
    let body: TypeNode | undefined = undefined;
    let reads: Type | undefined = undefined;
    let plain = true;
    for (let i: usize = 0; i < params.length; i++) {
      const start = params[i]!.start;
      const end = params[i]!.end;
      const written =
        params[i]!.type !== undefined
          ? cloneTypeNode(params[i]!.type!)
          : undefined;
      const t =
        declared !== undefined
          ? declared[i]!
          : written !== undefined
            ? this.ctx.resolveType(cloneTypeNode(written!))
            : undefined;
      let role: HandlerRole;
      if (t === undefined && i < skip)
        role = i === 0 ? { kind: "req" } : { kind: "state" };
      else if (t === undefined)
        throw catalogued(
          "E0511",
          state !== undefined
            ? "expr.handlerStateBodyType"
            : "expr.handlerBodyType",
          [],
          start,
          end,
        );
      else role = this.handlerRole(t, request, state, start, end);
      if (role.kind === "body") {
        if (reads !== undefined)
          throw catalogued(
            "E0511",
            "expr.handlerUnresolved",
            [this.typing().show(t!), this.typing().show(reads!)],
            start,
            end,
          );
        reads = t;
        if (declared === undefined) body = written;
      }
      if (role.kind !== (i === 0 ? "req" : i < skip ? "state" : "body"))
        plain = false;
      roles.push(role);
    }
    if (
      plain &&
      reads === undefined &&
      answers === undefined &&
      gives === undefined &&
      !throws &&
      !awaits
    )
      return undefined;
    return { roles, body, reads, answer, gives: answers, awaits, throws };
  }

  // What a handler's parameter of type `t` is given: the request, the router's state, what a class
  // implementing FromRequest makes, the one field of the state of that type, or else the body.
  /** @throws {CompileError} */
  private handlerRole(
    this: Mut<this>,
    t: Type,
    request: Type,
    state: Type | undefined,
    start: usize,
    end: usize,
  ): HandlerRole {
    if (t === request) return { kind: "req" };
    if (state !== undefined && t === state) return { kind: "state" };
    if (
      isClassType(this.typing(), t) &&
      this.typing().rec(t).generic === undefined &&
      this.satisfies(t, "FromRequest", start, end)
    ) {
      const name = this.typing().rec(t).name;
      const made = this.expecting().inheritedOf(t, "statics", "fromRequest")!;
      const awaits =
        made.async === true ||
        (made.returnType !== undefined &&
          refName(made.returnType!) === "Promise");
      return { kind: "from", name, awaits };
    }
    if (state === undefined || typeof state === "string")
      return { kind: "body" };
    let found: string[] = [];
    for (const f of this.typing().fieldsOf(state)) {
      if (
        f.type === t &&
        (f.access === undefined || f.access === "public") &&
        /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(f.name)
      )
        found.push(f.name);
    }
    if (found.length > 1)
      throw catalogued(
        "E0511",
        "expr.handlerStateFields",
        [this.typing().show(t), found[0]!, found[1]!],
        start,
        end,
      );
    return found.length === 1
      ? { kind: "field", name: found[0]!, copies: this.typing().isCopy(t) }
      : { kind: "body" };
  }

  // `Promise.resolve(v)` and `Promise.reject(e)`, rewritten as the prelude's async functions
  // giving v or throwing e. Each gives the T it is written with or meets; a rejected one with
  // neither gives nothing.
  /** @throws {CompileError} */
  promiseSettled(
    this: Mut<this>,
    e: Ref<Call>,
    name: "resolve" | "reject",
  ): Call {
    if (
      e.args.length > 1 ||
      (e.args.length > 0 && e.args[0]!.kind === "spread")
    )
      throw catalogued(
        "E0305",
        name === "resolve"
          ? "expr.promiseResolveArgs"
          : "expr.promiseRejectArgs",
        [],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 1)
      throw catalogued(
        "E0305",
        "expr.promiseSettledTypeArg",
        [name],
        e.start,
        e.end,
      );
    const expected = this.ctx.exprsState.wanted.get(e);
    const promised =
      expected === undefined
        ? undefined
        : this.expecting().promiseMet(expected);
    const met =
      promised !== undefined ? promised : this.ctx.exprsState.awaitedAs.get(e);
    const written =
      e.typeArgs.length > 0 ? this.ctx.resolveType(e.typeArgs[0]!) : undefined;
    if (name === "resolve") {
      const gives =
        written !== undefined ? written : e.args.length === 0 ? "void" : met;
      if (gives === "void" && e.args.length > 0)
        throw catalogued(
          "E0305",
          "expr.resolveVoid",
          [],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      if (gives !== "void" && e.args.length === 0)
        throw catalogued(
          "E0305",
          "expr.resolveValue",
          [this.typing().show(gives!)],
          e.start,
          e.end,
        );
      const given = e.args.length > 0 ? this.ctx.value(e.args[0]!) : undefined;
      const r = recOf(this.typing(), given);
      if (
        r !== undefined &&
        (r.kind === "future" ||
          r.kind === "handle" ||
          (r.kind === "dyn" &&
            this.typing().promiseElement(r.of) !== undefined))
      ) {
        throw catalogued(
          "E0305",
          "expr.resolvePromise",
          [],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      }
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: gives === "void" ? "promise resolve void" : "promise resolve",
        start: e.start,
        end: e.end,
      };
      let typeArgs: TypeNode[] = [];
      if (gives !== "void" && gives !== undefined)
        typeArgs.push(this.presetNode(gives, e));
      return this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    }
    if (e.args.length === 0)
      throw catalogued("E0305", "expr.rejectArgs", [], e.start, e.end);
    const gives =
      written !== undefined ? written : met !== undefined ? met : "void";
    const reason = this.ctx.value(e.args[0]!);
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: gives === "void" ? "promise reject void" : "promise reject",
      start: e.start,
      end: e.end,
    };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    const widened = this.typing().widenLet(reason);
    typeArgs.push(this.presetNode(widened, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void")
      tables.promiseVariants.setId(made.id, {
        name: "promise reject",
        typeArgs: cloneTypeNodes(made.typeArgs),
      });
    return made;
  }

  // `Promise.try(f)`, rewritten as the prelude's function running f now and settling a promise
  // with its outcome, typed by what f gives and throws; one that can't throw gives a plain Promise.
  /** @throws {CompileError} */
  promiseTry(this: Mut<this>, e: Ref<Call>): Call {
    if (e.typeArgs.length > 0)
      throw new CompileError(
        "E0305",
        "'Promise.try' takes no type arguments; it gives what its function gives",
        e.start,
        e.end,
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw new CompileError(
        "E0305",
        "'Promise.try' takes the function it runs, as in 'Promise.try(() => parse(text))', with any arguments given inside it",
        e.start,
        e.end,
      );
    const named = this.throwingByName(e.args[0]!);
    if (named !== undefined) return this.promiseTryOf(e, named);
    return this.promiseTryOf(e, e.args[0]!);
  }

  /** @throws {CompileError} */
  private promiseTryOf(this: Mut<this>, e: Ref<Call>, f: Ref<Expr>): Call {
    const t = this.ctx.value(f);
    const held = this.expecting().heldBy(t);
    const r = recOf(this.typing(), held);
    const fn =
      r?.kind === "dyn" && this.typing().callableOf.has(r.of)
        ? this.typing().rec(this.typing().callableOf.get(r.of)!)
        : r;
    if (fn?.kind !== "closure" && fn?.kind !== "function")
      throw new CompileError(
        "E0305",
        `'Promise.try' needs a function taking no arguments, like 'Promise.try(() => work())', not '${this.typing().show(t)}'`,
        f.start,
        f.end,
      );
    if (fn.params.length > 0)
      throw new CompileError(
        "E0305",
        `'Promise.try' calls its function with no arguments, but this one takes ${fn.params.length}; wrap it, as in 'Promise.try(() => f(x))'`,
        f.start,
        f.end,
      );
    const given = recOf(this.typing(), fn.returns);
    if (
      given !== undefined &&
      (given.kind === "future" ||
        given.kind === "handle" ||
        (given.kind === "dyn" &&
          this.typing().promiseElement(given.of) !== undefined))
    ) {
      throw new CompileError(
        "E0305",
        "'Promise.try' of a function giving a Promise would hold one Promise inside another, which Fish doesn't flatten; call the function instead, as its Promise is already one",
        f.start,
        f.end,
      );
    }
    const gives =
      fn.returns === "void" ? "void" : this.typing().widenLet(fn.returns);
    const name = fn.throws === undefined ? "promise try safe" : "promise try";
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: gives === "void" ? `${name} void` : name,
      start: e.start,
      end: e.end,
    };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    if (fn.throws !== undefined) typeArgs.push(this.presetNode(fn.throws!, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void")
      tables.promiseVariants.setId(made.id, {
        name,
        typeArgs: cloneTypeNodes(made.typeArgs),
      });
    return made;
  }

  // A declared function that can throw, named for 'Promise.try', is the arrow calling it, which
  // throws what it throws; a function value that can throw isn't supported elsewhere yet.
  private throwingByName(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    if (
      given.kind !== "ident" ||
      this.ctx.lookup(given.name, undefined) !== undefined ||
      this.ctx.peek(given.name) !== undefined
    )
      return undefined;
    const declared = this.ctx
      .view()
      .arenas.bodyOf(this.ctx.byName().get(given.name));
    if (
      declared === undefined ||
      declared.throws === undefined ||
      declared.params.length > 0 ||
      declared.foreign === true ||
      declared.comptime !== undefined ||
      genericIn(declared)
    )
      return undefined;
    const at = { start: given.start, end: given.end };
    const call: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: given.name,
        ...at,
      },
      typeArgs: [],
      args: [],
      optional: false,
      ...at,
    };
    const made: Extract<Expr, { kind: "arrow" }> = {
      id: 0,
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params: [],
      returnType: undefined,
      throws: undefined,
      body: call,
      ...at,
    };
    const arrow = this.ctx.tables().rewrites.replace(given, made);
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // `p.then(onFulfilled, onRejected?)`, `p.catch(onRejected)`, and `p.finally(onFinally)` lowered
  // to an immediately called async arrow that awaits `p` and settles each callback's result.
  /** @throws {CompileError} */
  promiseChain(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: Type,
    name: "then" | "catch" | "finally",
  ): { type: Type; what: string } {
    if (this.receivers().linked(callee))
      throw new CompileError(
        "E0505",
        `'${name}' can't be called through '?.' on a Promise`,
        callee.start,
        callee.end,
      );
    if (e.typeArgs.length > 0)
      throw new CompileError(
        "E0106",
        `'${name}' takes no type arguments`,
        e.start,
        e.end,
      );
    const objectType = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), objectType))
      throw new CompileError(
        "E0202",
        `'${name}' awaits this Promise, so it can't be called on a reference to one`,
        callee.object.start,
        callee.object.end,
      );
    if (e.args.some((a) => a.kind === "spread"))
      throw new CompileError(
        "E0504",
        `'${name}' doesn't take spread arguments`,
        e.start,
        e.end,
      );
    if (name === "then") {
      if (e.args.length < 1 || e.args.length > 2)
        throw new CompileError(
          "E0504",
          `'then' takes 1 or 2 callbacks, not ${e.args.length}`,
          e.start,
          e.end,
        );
    } else if (e.args.length !== 1) {
      throw new CompileError(
        "E0504",
        `'${name}' takes 1 callback, not ${e.args.length}`,
        e.start,
        e.end,
      );
    }
    const r = recOf(this.typing(), receiver)!;
    const gives: Type =
      r.kind === "future"
        ? r.gives
        : r.kind === "dyn"
          ? this.typing().promiseElement(r.of)!
          : "void";
    const throws: Type | undefined =
      r.kind === "future"
        ? r.throws
        : r.kind === "dyn"
          ? this.typing().promiseThrows(receiver)
          : undefined;
    if (name === "catch" && throws === undefined)
      throw new CompileError(
        "E0603",
        "this Promise can't throw, so 'catch' can never run",
        e.start,
        e.end,
      );
    if (name === "then" && e.args.length === 2 && throws === undefined)
      throw new CompileError(
        "E0603",
        "this Promise can't throw, so the second callback to 'then' can never run",
        e.args[1]!.start,
        e.args[1]!.end,
      );
    const at: Span = { start: e.start, end: e.end };
    const objAt: Span = { start: callee.object.start, end: callee.object.end };
    const awaitPromise: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "unary",
      op: "await",
      operand: this.promiseIdent("% promise", objAt),
      start: objAt.start,
      end: objAt.end,
    };
    let stmts: Stmt[] = [];
    if (name === "then" && e.args.length === 1) {
      const onFulfilled: Ref<Expr> = e.args[0]!;
      const needsValue =
        gives !== "void" && !this.callbackTakesZero(onFulfilled);
      const callFulfilled = this.promiseCallbackCall(
        onFulfilled,
        needsValue ? "% value" : undefined,
        gives === "void" ? undefined : gives,
        "then",
      );
      if (needsValue) {
        stmts.push({
          id: nextId(this.ctx.tables().ids),
          kind: "let",
          keyword: "const",
          declarations: [
            {
              id: nextId(this.ctx.tables().ids),
              target: {
                id: nextId(this.ctx.tables().ids),
                kind: "ident",
                name: "% value",
                start: callee.object.start,
                end: callee.object.end,
              },
              type: undefined,
              init: awaitPromise,
              start: callee.object.start,
              end: callee.object.end,
            },
          ],
          start: callee.object.start,
          end: callee.object.end,
        });
      } else {
        stmts.push({
          id: nextId(this.ctx.tables().ids),
          kind: "expr",
          expr: awaitPromise,
          start: callee.object.start,
          end: callee.object.end,
        });
      }
      stmts.push({
        id: nextId(this.ctx.tables().ids),
        kind: "return",
        value: this.promiseSettleCall(callFulfilled, {
          start: onFulfilled.start,
          end: onFulfilled.end,
        }),
        start: onFulfilled.start,
        end: onFulfilled.end,
      });
    } else if (name === "then" && e.args.length === 2) {
      const onFulfilled: Ref<Expr> = e.args[0]!;
      const onRejected: Ref<Expr> = e.args[1]!;
      const needsValue =
        gives !== "void" && !this.callbackTakesZero(onFulfilled);
      const needsError = !this.callbackTakesZero(onRejected);
      const callFulfilled = this.promiseCallbackCall(
        onFulfilled,
        needsValue ? "% value" : undefined,
        gives === "void" ? undefined : gives,
        "then",
      );
      const callRejected = this.promiseCallbackCall(
        onRejected,
        needsError ? "% error" : undefined,
        throws,
        "then",
      );
      if (needsValue) {
        stmts.push({
          id: nextId(this.ctx.tables().ids),
          kind: "let",
          keyword: "let",
          declarations: [
            {
              id: nextId(this.ctx.tables().ids),
              target: {
                id: nextId(this.ctx.tables().ids),
                kind: "ident",
                name: "% value",
                start: callee.object.start,
                end: callee.object.end,
              },
              type: this.presetNode(gives, objAt),
              init: undefined,
              start: callee.object.start,
              end: callee.object.end,
            },
          ],
          start: callee.object.start,
          end: callee.object.end,
        });
      }
      const tryBody: Stmt = needsValue
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: {
              id: nextId(this.ctx.tables().ids),
              kind: "assign",
              op: "=",
              target: this.promiseIdent("% value", objAt),
              value: awaitPromise,
              start: callee.object.start,
              end: callee.object.end,
            },
            start: callee.object.start,
            end: callee.object.end,
          }
        : {
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: awaitPromise,
            start: callee.object.start,
            end: callee.object.end,
          };
      const errParam: Pattern | undefined = needsError
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: "% error",
            start: onRejected.start,
            end: onRejected.end,
          }
        : undefined;
      const handler: Stmt[] = [
        {
          id: nextId(this.ctx.tables().ids),
          kind: "return",
          value: this.promiseSettleCall(callRejected, {
            start: onRejected.start,
            end: onRejected.end,
          }),
          start: onRejected.start,
          end: onRejected.end,
        },
      ];
      stmts.push({
        id: nextId(this.ctx.tables().ids),
        kind: "try",
        block: [tryBody],
        param: errParam,
        paramType: undefined,
        handler,
        finalizer: undefined,
        ...at,
      });
      stmts.push({
        id: nextId(this.ctx.tables().ids),
        kind: "return",
        value: this.promiseSettleCall(callFulfilled, {
          start: onFulfilled.start,
          end: onFulfilled.end,
        }),
        start: onFulfilled.start,
        end: onFulfilled.end,
      });
    } else if (name === "catch") {
      const onRejected: Ref<Expr> = e.args[0]!;
      const needsError = !this.callbackTakesZero(onRejected);
      const callRejected = this.promiseCallbackCall(
        onRejected,
        needsError ? "% error" : undefined,
        throws,
        "catch",
      );
      const tryBlock: Stmt[] =
        gives === "void"
          ? [
              {
                id: nextId(this.ctx.tables().ids),
                kind: "expr",
                expr: awaitPromise,
                start: callee.object.start,
                end: callee.object.end,
              },
              {
                id: nextId(this.ctx.tables().ids),
                kind: "return",
                value: undefined,
                start: callee.object.start,
                end: callee.object.end,
              },
            ]
          : [
              {
                id: nextId(this.ctx.tables().ids),
                kind: "return",
                value: awaitPromise,
                start: callee.object.start,
                end: callee.object.end,
              },
            ];
      const errParam: Pattern | undefined = needsError
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: "% error",
            start: onRejected.start,
            end: onRejected.end,
          }
        : undefined;
      const handler: Stmt[] = [
        {
          id: nextId(this.ctx.tables().ids),
          kind: "return",
          value: this.promiseSettleCall(callRejected, {
            start: onRejected.start,
            end: onRejected.end,
          }),
          start: onRejected.start,
          end: onRejected.end,
        },
      ];
      stmts.push({
        id: nextId(this.ctx.tables().ids),
        kind: "try",
        block: tryBlock,
        param: errParam,
        paramType: undefined,
        handler,
        finalizer: undefined,
        ...at,
      });
    } else {
      const onFinally: Ref<Expr> = e.args[0]!;
      this.checkZeroParamCallback(onFinally, "finally");
      if (throws === undefined) {
        const callFinally: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "call",
          callee: cloneExpr(onFinally),
          typeArgs: [],
          args: [],
          optional: false,
          start: onFinally.start,
          end: onFinally.end,
        };
        if (gives === "void") {
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: awaitPromise,
            start: callee.object.start,
            end: callee.object.end,
          });
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: this.promiseSettleCall(callFinally, {
              start: onFinally.start,
              end: onFinally.end,
            }),
            start: onFinally.start,
            end: onFinally.end,
          });
        } else {
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "let",
            keyword: "const",
            declarations: [
              {
                id: nextId(this.ctx.tables().ids),
                target: {
                  id: nextId(this.ctx.tables().ids),
                  kind: "ident",
                  name: "% value",
                  start: callee.object.start,
                  end: callee.object.end,
                },
                type: undefined,
                init: awaitPromise,
                start: callee.object.start,
                end: callee.object.end,
              },
            ],
            start: callee.object.start,
            end: callee.object.end,
          });
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: this.promiseSettleCall(callFinally, {
              start: onFinally.start,
              end: onFinally.end,
            }),
            start: onFinally.start,
            end: onFinally.end,
          });
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "return",
            value: this.promiseIdent("% value", objAt),
            ...at,
          });
        }
      } else {
        // Bind `onFinally` once so both the error and success paths invoke the same callback.
        stmts.push({
          id: nextId(this.ctx.tables().ids),
          kind: "let",
          keyword: "const",
          declarations: [
            {
              id: nextId(this.ctx.tables().ids),
              target: {
                id: nextId(this.ctx.tables().ids),
                kind: "ident",
                name: "% finally",
                start: onFinally.start,
                end: onFinally.end,
              },
              type: undefined,
              init: cloneExpr(onFinally),
              start: onFinally.start,
              end: onFinally.end,
            },
          ],
          start: onFinally.start,
          end: onFinally.end,
        });
        const finAt: Span = { start: onFinally.start, end: onFinally.end };
        if (gives !== "void") {
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "let",
            keyword: "let",
            declarations: [
              {
                id: nextId(this.ctx.tables().ids),
                target: {
                  id: nextId(this.ctx.tables().ids),
                  kind: "ident",
                  name: "% value",
                  start: callee.object.start,
                  end: callee.object.end,
                },
                type: this.presetNode(gives, objAt),
                init: undefined,
                start: callee.object.start,
                end: callee.object.end,
              },
            ],
            start: callee.object.start,
            end: callee.object.end,
          });
        }
        const tryBody: Stmt =
          gives !== "void"
            ? {
                id: nextId(this.ctx.tables().ids),
                kind: "expr",
                expr: {
                  id: nextId(this.ctx.tables().ids),
                  kind: "assign",
                  op: "=",
                  target: this.promiseIdent("% value", objAt),
                  value: awaitPromise,
                  start: callee.object.start,
                  end: callee.object.end,
                },
                start: callee.object.start,
                end: callee.object.end,
              }
            : {
                id: nextId(this.ctx.tables().ids),
                kind: "expr",
                expr: awaitPromise,
                start: callee.object.start,
                end: callee.object.end,
              };
        const errParam: Pattern = {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: "% error",
          start: onFinally.start,
          end: onFinally.end,
        };
        const errCall = this.promiseCallZero("% finally", finAt);
        const errSettle = this.promiseSettleCall(errCall, finAt);
        const errThrow = this.promiseIdent("% error", finAt);
        const handler: Stmt[] = [
          {
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: errSettle,
            start: onFinally.start,
            end: onFinally.end,
          },
          {
            id: nextId(this.ctx.tables().ids),
            kind: "throw",
            value: errThrow,
            start: onFinally.start,
            end: onFinally.end,
          },
        ];
        stmts.push({
          id: nextId(this.ctx.tables().ids),
          kind: "try",
          block: [tryBody],
          param: errParam,
          paramType: undefined,
          handler,
          finalizer: undefined,
          ...at,
        });
        const okCall = this.promiseCallZero("% finally", finAt);
        const okSettle = this.promiseSettleCall(okCall, finAt);
        stmts.push({
          id: nextId(this.ctx.tables().ids),
          kind: "expr",
          expr: okSettle,
          start: onFinally.start,
          end: onFinally.end,
        });
        if (gives !== "void") {
          stmts.push({
            id: nextId(this.ctx.tables().ids),
            kind: "return",
            value: this.promiseIdent("% value", objAt),
            ...at,
          });
        }
      }
    }
    const expected = this.ctx.exprsState.wanted.get(e);
    const promised =
      expected === undefined
        ? undefined
        : this.expecting().promiseMet(expected);
    const met =
      promised !== undefined ? promised : this.ctx.exprsState.awaitedAs.get(e);
    const returnType: TypeNode | undefined =
      name !== "finally" && met !== undefined
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "ref",
            name: "Promise",
            args: [this.presetNode(met, at)],
            ...at,
          }
        : undefined;
    const promiseParam: Param = {
      id: nextId(this.ctx.tables().ids),
      pattern: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "% promise",
        start: objAt.start,
        end: objAt.end,
      },
      type: this.presetNode(objectType, objAt),
      optional: false,
      rest: false,
      default: undefined,
      modifiers: [],
      decorators: [],
      comptime: false,
      start: callee.object.start,
      end: callee.object.end,
    };
    const arrowId = nextId(this.ctx.tables().ids);
    const arrow: Expr = {
      id: arrowId,
      kind: "arrow",
      move: false,
      async: true,
      typeParams: [],
      params: [promiseParam],
      returnType,
      throws: undefined,
      body: stmts,
      ...at,
    };
    this.ctx.tables().madeArrows.addId(arrowId);
    this.ctx.exprsState.once.add(callee.object.id);
    const call: Call = {
      id: 0,
      kind: "call",
      callee: arrow,
      typeArgs: [],
      args: [cloneExpr(callee.object)],
      optional: false,
      ...at,
    };
    const made = this.ctx.tables().rewrites.replace(e, call);
    return this.receivers().callMade(made);
  }

  private promiseIdent(this: Mut<this>, name: string, span: Ref<Span>): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name,
      start: span.start,
      end: span.end,
    };
  }

  private promiseSettleCall(
    this: Mut<this>,
    callExpr: Expr,
    span: Ref<Span>,
  ): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: this.promiseIdent("promise settle", span),
      typeArgs: [],
      args: [callExpr],
      optional: false,
      start: span.start,
      end: span.end,
    };
  }

  private promiseCallZero(
    this: Mut<this>,
    name: string,
    span: Ref<Span>,
  ): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: this.promiseIdent(name, span),
      typeArgs: [],
      args: [],
      optional: false,
      start: span.start,
      end: span.end,
    };
  }

  private callbackTakesZero(this: Mut<this>, cb: Ref<Expr>): boolean {
    if (cb.kind === "arrow") return cb.params.length === 0;
    if (cb.kind !== "ident") return false;
    const localId = this.ctx.lookup(cb.name, undefined);
    if (localId !== undefined) {
      const declared = this.ctx.view().arenas.localOf(localId).type;
      const held = this.ctx.tables().typing.lower(declared);
      const r = recOf(this.typing(), held);
      const fn =
        r?.kind === "closure" || r?.kind === "function"
          ? r
          : this.expecting().isCallable(held)
            ? recOf(
                this.typing(),
                this.typing().callableOf.get(
                  this.typing().rec(held as DynType).of,
                ),
              )
            : undefined;
      return fn !== undefined && fn.params.length === 0;
    }
    const f = this.ctx.view().arenas.bodyOf(this.ctx.byName().get(cb.name));
    return f !== undefined && f.params.length === 0;
  }

  /** @throws {CompileError} */
  private checkZeroParamCallback(
    this: Ref<this>,
    cb: Ref<Expr>,
    method: "then" | "finally",
  ): void {
    if (
      cb.kind === "arrow" &&
      cb.params.length > 0 &&
      !cb.params[0]!.optional &&
      cb.params[0]!.default === undefined
    ) {
      throw new CompileError(
        "E0504",
        method === "finally"
          ? "'finally' passes no arguments to its callback"
          : "'then' on a 'Promise<void>' passes no value to its callback",
        cb.params[0]!.start,
        cb.params[0]!.end,
      );
    }
  }

  /** @throws {CompileError} */
  private promiseCallbackCall(
    this: Mut<this>,
    cb: Ref<Expr>,
    argName: string | undefined,
    argType: Type | undefined,
    method: "then" | "catch",
  ): Expr {
    if (argType === undefined) {
      if (method === "then") this.checkZeroParamCallback(cb, "then");
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: cloneExpr(cb),
        typeArgs: [],
        args: [],
        optional: false,
        start: cb.start,
        end: cb.end,
      };
    }
    let calleeExpr: Expr = cloneExpr(cb);
    if (
      calleeExpr.kind === "arrow" &&
      calleeExpr.params.length > 0 &&
      calleeExpr.params[0]!.type === undefined
    ) {
      let params: Param[] = [];
      for (let i: usize = 0; i < calleeExpr.params.length; i++) {
        const p = cloneParam(calleeExpr.params[i]!);
        params.push(
          i === 0
            ? { ...p, type: this.presetNode(argType, calleeExpr.params[0]!) }
            : p,
        );
      }
      calleeExpr = { ...calleeExpr, params };
    }
    const args: Expr[] =
      argName !== undefined
        ? [
            {
              id: nextId(this.ctx.tables().ids),
              kind: "ident",
              name: argName,
              start: cb.start,
              end: cb.end,
            },
          ]
        : [];
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: calleeExpr,
      typeArgs: [],
      args,
      optional: false,
      start: cb.start,
      end: cb.end,
    };
  }

  // The std `AbortError` class, which aborted work throws.
  abortError(this: Mut<this>): Type {
    return this.ctx.view().arenas.classOf(this.ctx.classes().get("AbortError")!)
      .type;
  }

  // Whether a value passes where a JS shape is wanted: a handle of a shape with its fields, or a
  // Fish value with them, converted; methods only a handle has.
  takesShape(
    this: Mut<this>,
    from: Type,
    shape: InterfaceType | ObjectType,
  ): boolean {
    return this.missingField(from, shape) === undefined;
  }

  // Why a value doesn't pass where a JS shape is wanted, said of the first field that fails.
  missingField(
    this: Mut<this>,
    from: Type,
    shape: InterfaceType | ObjectType,
  ): string | undefined {
    // A borrowed handle is the handle, counted again where it goes.
    if (
      isRefType(this.typing(), from) &&
      this.typing().jsShape(this.typing().rec(from).to) !== undefined
    )
      from = this.typing().rec(from).to;
    // A package's interface met inside a handle's shape is that handle's, as a JsValue of it is.
    const own: InterfaceType | ObjectType | undefined =
      this.typing().jsShape(from) ??
      (isInterface(this.typing(), from) ? from : undefined);
    if (own === shape) return undefined;
    // A pair of types met again while it is compared: handles' shapes referring to themselves
    // fit; a Fish type referring to itself has no value JS could take yet. Object types are
    // interned, so a nested value of another type is a pair of its own.
    const source: Type = own !== undefined ? own : from;
    const pairs = this.ctx.exprsState.comparing.get(source);
    if (pairs !== undefined && pairs.has(shape))
      return own !== undefined
        ? undefined
        : `'${this.typing().show(from)}' refers to itself, which can't cross between Fish and JS yet`;
    if (!this.ctx.exprsState.comparing.has(source))
      this.ctx.exprsState.comparing.set(source, new TypeSet<Type>());
    this.ctx.exprsState.comparing.get(source)!.add(shape);
    try {
      return this.shapeMisses(from, own, shape);
    } finally {
      this.ctx.exprsState.comparing.get(source)!.delete(shape);
    }
  }

  private shapeMisses(
    this: Mut<this>,
    from: Type,
    own: InterfaceType | ObjectType | undefined,
    shape: InterfaceType | ObjectType,
  ): string | undefined {
    const kind = kindOf(this.typing(), from);
    const source: Type | undefined =
      own !== undefined
        ? own
        : (kind === "object" || kind === "class") &&
            !this.typing().isTuple(from)
          ? from
          : undefined;
    if (source === undefined)
      return `a '${this.typing().show(from)}' isn't an object`;
    if (
      own === undefined &&
      isInterface(this.typing(), shape) &&
      this.typing().rec(shape).methods.length > 0
    )
      return `its methods come only with a value JS made`;
    // A handle of another shape has the methods this one declares, by name and types.
    if (own !== undefined && isInterface(this.typing(), shape)) {
      const wanted = this.typing().rec(shape).methods.slice();
      const methods: Method[] = isInterface(this.typing(), own)
        ? this.typing().rec(own).methods.slice()
        : [];
      for (const m of wanted) {
        let fits = false;
        for (const n of methods)
          if (!fits && n.name === m.name && this.jsMethodFits(n, m))
            fits = true;
        if (fits) continue;
        let named = false;
        for (const n of methods) if (n.name === m.name) named = true;
        return named
          ? `method '${m.name}' takes or gives other types`
          : `property '${m.name}' is missing`;
      }
    }
    // A member Fish couldn't type that the shape declares is one only a handle of it has.
    let aside: string[] = [];
    if (isInterface(this.typing(), shape)) {
      const held = this.ctx.tables().typing.jsUntyped.get(shape);
      const optional = this.ctx.tables().typing.jsOptional.get(shape);
      if (held !== undefined)
        for (const n of held.keys())
          if (optional === undefined || !optional.has(n)) aside.push(n);
    }
    let unseen: string | undefined = undefined;
    if (own !== undefined && isInterface(this.typing(), own)) {
      const kept = this.ctx.tables().typing.jsUntyped.get(own);
      for (const n of aside)
        if (unseen === undefined && (kept === undefined || !kept.has(n)))
          unseen = n;
    } else if (aside.length > 0) unseen = aside[0]!;
    if (unseen !== undefined)
      return unseen.startsWith("[")
        ? `its ${unseen === "[index]" ? "index" : "call"} signature comes only with a value JS made`
        : `property '${unseen}' is missing`;
    // A Fish class's private fields stay its own.
    let fields: Field[] = [];
    if (typeof source !== "string") {
      const r = this.typing().rec(source);
      for (const g of r.fields)
        if (
          r.kind !== "class" ||
          g.access === undefined ||
          g.access === "public"
        )
          fields.push({ ...g });
    }
    const wantedFields = this.typing().rec(shape).fields.slice();
    for (const f of wantedFields) {
      let found: Field | undefined = undefined;
      for (const g of fields)
        if (found === undefined && g.name === f.name) found = { ...g };
      if (found === undefined) {
        if (
          this.typing().isOption(f.type) ||
          (f.optional !== undefined &&
            f.optional !== "undefined" &&
            (this.typing().isUnknown(f.type) ||
              this.ctx.tables().typing.lower(f.type) === "null"))
        )
          continue;
        return `property '${f.name}' is missing`;
      }
      if (!this.ctx.passesJs(found.type, f.type))
        return `property '${f.name}' is a '${this.typing().show(found.type)}', not a '${this.typing().show(f.type)}'`;
      const why =
        own !== undefined
          ? undefined
          : this.typing().uncrossable(found.type, true);
      if (why !== undefined && why !== "")
        return `property '${f.name}' is a '${this.typing().show(found.type)}', which can't cross between Fish and JS yet: ${why}`;
    }
    return undefined;
  }

  // Whether a handle's method `a` fits a wanted one `b` as TypeScript's do: it may take fewer
  // parameters, an extra one of its own is optional, the wanted one's arguments pass for those it
  // has, and what it gives passes for what is wanted; a generic one is matched by its parameters'
  // count.
  private jsMethodFits(
    this: Mut<this>,
    a: Ref<Method>,
    b: Ref<Method>,
  ): boolean {
    for (let i: usize = b.params.length; i < a.params.length; i++)
      if (!this.typing().isOption(a.params[i]!)) return false;
    if (a.generic !== undefined || b.generic !== undefined)
      return a.params.length === b.params.length;
    for (let i: usize = 0; i < a.params.length && i < b.params.length; i++)
      if (!this.ctx.passesJs(b.params[i]!, a.params[i]!)) return false;
    return b.returns === "void" || this.ctx.passesJs(a.returns, b.returns);
  }

  // Whether a value is a package's handle, or arrays and unions of them: inside a handle's shape
  // its fields are the package's interfaces themselves, which no Fish value is typed as.
  handleHeld(this: Mut<this>, t: Type): boolean {
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (held === "null") return true;
    if (
      this.typing().jsShape(held) !== undefined ||
      isInterface(this.typing(), held)
    )
      return true;
    const r = recOf(this.typing(), held);
    if (r?.kind === "array") return this.handleHeld(r.element);
    if (r?.kind === "map")
      return r.fields.length === 0 && this.handleHeld(r.value);
    if (r?.kind === "union") return r.members.every((m) => this.handleHeld(m));
    return false;
  }

  passesJsOnce(this: Mut<this>, from: Type, to: Type): boolean {
    const referred = isRefType(this.typing(), from)
      ? recOf(this.typing(), this.typing().rec(from).to)
      : undefined;
    if (
      isRefType(this.typing(), from) &&
      referred?.kind === "block" &&
      referred.which === "JsValue"
    )
      from = this.typing().rec(from).to;
    if (this.ctx.tables().typing.fits(from, to)) return true;
    // An integer is a number in JS, as a literal in an object for one is written.
    // ponytail: past 2^53 an integer loses precision, as it would in JS; refuse if that matters
    if (isInteger(from) && to === "f64") return true;
    const source = recOf(this.typing(), from);
    if (source?.kind === "union")
      return source.members.every((m) => this.ctx.passesJs(m, to));
    if (typeof to === "string") return false;
    const r = this.typing().rec(to);
    if (r.kind === "union")
      return r.members.some((m) => this.ctx.passesJs(from, m));
    if (r.kind === "array")
      return (
        source?.kind === "array" && this.ctx.passesJs(source.element, r.element)
      );
    if (r.kind === "map")
      return (
        source?.kind === "map" &&
        source.set === r.set &&
        source.dict === r.dict &&
        source.fields.length === 0 &&
        r.fields.length === 0 &&
        this.ctx.passesJs(source.key, r.key) &&
        this.ctx.passesJs(source.value, r.value)
      );
    // A nested object becomes a new JS object as the one holding it does, so it takes a Fish value
    // of its shape the same way.
    const shape =
      this.typing().jsShape(to) ??
      (r.kind === "interface"
        ? (to as InterfaceType)
        : r.kind === "object" && r.tuple === undefined
          ? (to as ObjectType)
          : undefined);
    if (shape !== undefined) return this.takesShape(from, shape);
    return (
      r.kind === "block" &&
      r.which === "JsValue" &&
      this.typing().uncrossable(from, true) === undefined
    );
  }

  // Whether a type holds a JS handle or an any, where Fish values of other types pass.
  holdsJs(this: Mut<this>, t: Type): boolean {
    return this.typing().holdsPart(t, (u) => {
      const r = recOf(this.typing(), u);
      return r?.kind === "block" && r.which === "JsValue";
    });
  }

  // A shape's member Fish couldn't type, as the refusal of its declaration, noting this use.
  private untyped(
    this: Mut<this>,
    shape: InterfaceType | ObjectType | undefined,
    name: string,
    at: Ref<Span>,
  ): CompileError | undefined {
    if (shape === undefined || !isInterface(this.typing(), shape))
      return undefined;
    const errors = this.ctx.tables().typing.jsUntyped.get(shape);
    const why = errors === undefined ? undefined : errors.get(name);
    if (why === undefined) return undefined;
    let out = why.clone();
    if (out.notes.length > 0) return out;
    // The first use found is the one noted, each time the refusal is given.
    out.notes.push(noted("expr.usedHere", [name], at.start, at.end));
    let noted = new Map<string, CompileError>();
    for (const [k, v] of errors!)
      noted.set(k, k === name ? out.clone() : v.clone());
    this.ctx.tables().typing.jsUntyped.set(shape, noted);
    return out;
  }

  // A type a handle's member gives or takes, refused when it can't cross between Fish and JS.
  /** @throws {CompileError} */
  // `key` is the message refusing it, given `args` and then the type and why it can't cross.
  crossing(
    this: Mut<this>,
    t: Type,
    key: string,
    args: Ref<string[]>,
    at: Ref<Span>,
    given = false,
  ): Type {
    // A generic body's definition holds placeholders, which each instance checks as what they are.
    if (this.typing().holdsPart(t, (p) => placeholder(this.typing(), p)))
      return t;
    const why = t === "void" ? undefined : this.typing().uncrossable(t, given);
    if (why !== undefined)
      throw catalogued(
        "E1005",
        key,
        [...args, this.typing().show(t), why!],
        at.start,
        at.end,
      );
    return t;
  }

  // A JS handle's property, as its shape declares it, read from JS.
  /** @throws {CompileError} */
  private jsProperty(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    t: BlockType,
  ): Type {
    if (this.typing().rec(t).of === "void") {
      if (this.ctx.exprsState.writing === e.id)
        throw catalogued(
          "E1005",
          "expr.jsValueWrite",
          [e.name, this.receivers().placeText(e.object)],
          e.start,
          e.end,
        );
      if (
        ["get", "at", "has", "set", "setAt", "call", "invoke"].includes(e.name)
      )
        throw catalogued(
          "E1005",
          "expr.jsValueMethod",
          [e.name, this.receivers().placeText(e)],
          e.start,
          e.end,
        );
      throw catalogued(
        "E1005",
        "expr.jsValueProperty",
        [e.name, this.receivers().placeText(e.object)],
        e.start,
        e.end,
      );
    }
    const shape = this.typing().jsShape(t);
    let found: Field | undefined = undefined;
    if (shape !== undefined) {
      const fields = this.typing().rec(shape).fields;
      for (const f of fields)
        if (found === undefined && f.name === e.name) found = { ...f };
    }
    if (found !== undefined) {
      this.ctx.tables().jsMembers.addId(e.id);
      // A callback or a Promise goes to JS when written, but Fish has no reading of one back.
      if (
        this.ctx.exprsState.writing !== e.id &&
        this.keptByJsIn(found.type, false)
      ) {
        const promise = this.keptByJsIn(found.type, true);
        throw catalogued(
          "E0801",
          promise ? "expr.jsReadPromise" : "expr.jsReadFunction",
          [e.name, this.typing().show(t)],
          e.start,
          e.end,
        );
      }
      const view = this.ctx.tables().typing.jsView(found.type);
      return this.crossing(
        view,
        "expr.jsPropertyIs",
        [e.name, this.typing().show(t)],
        e,
      );
    }
    const r = recOf(this.typing(), shape);
    let method = false;
    if (r !== undefined && r.kind === "interface")
      for (const m of r.methods) if (m.name === e.name) method = true;
    if (method)
      throw catalogued(
        "E0503",
        "expr.jsMethodValue",
        [e.name, this.typing().show(t), this.receivers().placeText(e)],
        e.start,
        e.end,
      );
    const why = this.untyped(shape, e.name, e);
    throw why !== undefined
      ? why
      : catalogued(
          "E0502",
          "expr.noProperty",
          [shownName(e.name), this.typing().show(t), ""],
          e.start,
          e.end,
        );
  }

  // Whether a type holds a callback or a Promise JS keeps, or with `promised` a Promise only.
  private keptByJsIn(this: Mut<this>, t: Type, promised: boolean): boolean {
    for (const u of this.typing().partsOf(t)) {
      if (typeof u === "string") continue;
      const r = this.typing().rec(u);
      if (r.kind !== "dyn" || !this.typing().keptByJs(u)) continue;
      if (!promised || this.typing().promiseElement(r.of) !== undefined)
        return true;
    }
    return false;
  }

  // `v.get(key)` and `v.at(i)` read a property or an element of a JsValue, and `v.has(key)` tests
  // for one.
  /** @throws {CompileError} */
  private jsAccessor(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const name = callee.name;
    if (name === "set" || name === "setAt") return this.jsWrite(e, name);
    if (name === "call" || name === "invoke") return this.jsInvoke(e, name);
    const takes: Type | undefined =
      name === "get" || name === "has"
        ? "string"
        : name === "at"
          ? "i64"
          : undefined;
    if (takes === undefined)
      throw catalogued(
        "E1005",
        "expr.jsValueNoMethod",
        [name],
        callee.start,
        callee.end,
      );
    if (e.args.length !== 1)
      throw catalogued(
        "E0504",
        takes === "i64" ? "expr.jsValueIndexArg" : "expr.jsValueKeyArg",
        [name],
        e.start,
        e.end,
      );
    this.ctx.expect(e.args[0]!, takes);
    const given = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(
      e.args[0]!,
      given,
      takes,
      takes === "i64" ? "expr.jsValueIndexType" : "expr.jsValueKeyType",
      [name],
    );
    this.ctx.tables().jsAccessors.addId(e.id);
    return {
      type:
        name === "has"
          ? "boolean"
          : this.ctx.tables().typing.blockType("JsValue"),
      what: `'${name}'`,
    };
  }

  // `v.set(key, value)` and `v.setAt(i, value)` write a property or an element of a JsValue, the
  // value going to JS as a package's `any` parameter takes it.
  /** @throws {CompileError} */
  private jsWrite(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    const takes: Type = name === "set" ? "string" : "i64";
    if (e.args.length !== 2 || e.args[0]!.kind === "spread")
      throw catalogued(
        "E0504",
        name === "set" ? "expr.jsValueSetArgs" : "expr.jsValueSetAtArgs",
        [],
        e.start,
        e.end,
      );
    this.ctx.expect(e.args[0]!, takes);
    const given = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(
      e.args[0]!,
      given,
      takes,
      takes === "i64" ? "expr.jsValueIndexType" : "expr.jsValueKeyType",
      [name],
    );
    const js = this.ctx.tables().typing.blockType("JsValue");
    this.jsArg(e.args[1]!, js, false);
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsAccessors.addId(e.id);
    return { type: "void", what: `'${name}'` };
  }

  // `JsValue.from(value)`: a Fish value turned into a new JS value, as a package's `any`
  // parameter takes it.
  /** @throws {CompileError} */
  jsFrom(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.name !== "from")
      throw catalogued(
        "E0502",
        "expr.jsValueNoStatic",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (e.args.length !== 1)
      throw catalogued("E0504", "expr.jsValueFromArgs", [], e.start, e.end);
    const js = this.ctx.tables().typing.blockType("JsValue");
    this.jsArg(e.args[0]!, js, false);
    this.ctx.tables().jsCrossings.addId(e.id);
    return { type: js, what: "'JsValue.from'" };
  }

  // `v.call(...args)` calls a JsValue, and `v.invoke("m", ...args)` its method `m` with it as
  // `this`: each argument goes to JS as a package's `any` parameter takes it, the call gives a
  // JsValue, and what JS throws is a JsError.
  /** @throws {CompileError} */
  private jsInvoke(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    const js = this.ctx.tables().typing.blockType("JsValue");
    let first: usize = 0;
    if (name === "invoke") {
      const usage =
        "'invoke' takes the method's name, as a 'string', then its arguments, as in 'v.invoke(\"push\", 1)'";
      if (e.args.length === 0 || e.args[0]!.kind === "spread")
        throw new CompileError("E0504", usage, e.start, e.end);
      this.ctx.expect(e.args[0]!, "string");
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerce(
        e.args[0]!,
        given,
        "string",
        `'invoke' takes the method's name, as a 'string', not '${this.typing().show(given)}'`,
      );
      first = 1;
    }
    for (let i = first; i < e.args.length; i++)
      this.jsArg(e.args[i]!, js, true);
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsAccessors.addId(e.id);
    const error = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("JsError")!).type;
    this.ctx.raise(e, error, `'${name}'`);
    return { type: js, what: `'${name}'` };
  }

  // A JS handle's method, called with its declared parameters.
  /** @throws {CompileError} */
  jsMethodCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: BlockType,
  ): { type: Type; what: string } {
    if (this.typing().rec(t).of === "void") return this.jsAccessor(e, callee);
    const shape = this.typing().jsShape(t);
    const r = recOf(this.typing(), shape);
    let candidates: Method[] = [];
    let field = false;
    if (r !== undefined && r.kind === "interface")
      for (const m of r.methods)
        if (m.name === callee.name) candidates.push({ ...m });
    if (r !== undefined)
      for (const f of r.fields) if (f.name === callee.name) field = true;
    let method: Method | undefined = undefined;
    if (candidates.length > 1) {
      let signatures: Type[][] = [];
      let generic: boolean[] = [];
      for (const m of candidates) {
        let params: Type[] = [];
        for (const p of m.params)
          params.push(this.ctx.tables().typing.jsTakes(p));
        signatures.push(params);
        generic.push(m.generic !== undefined);
      }
      const k = this.jsSignature(
        e,
        signatures,
        generic,
        "expr.jsNoSignatureOf",
        [callee.name, this.ctx.typing().show(t)],
      );
      method = { ...candidates[k]! };
    } else if (candidates.length === 1) method = candidates.pop();
    if (method === undefined) {
      const why = this.untyped(shape, callee.name, callee);
      throw why !== undefined
        ? why
        : field
          ? catalogued(
              "E0503",
              "expr.jsPropertyNotMethod",
              [callee.name, this.typing().show(t)],
              callee.start,
              callee.end,
            )
          : catalogued(
              "E0502",
              "expr.noProperty",
              [shownName(callee.name), this.typing().show(t), ""],
              callee.start,
              callee.end,
            );
    }
    this.ctx.tables().jsMethods.addId(e.id);
    // A generic one is typed for the call's type arguments, written or inferred.
    if (method.generic !== undefined) {
      // An optional parameter left out is undefined, as JS gives it.
      let nulls: Expr[] = [];
      for (
        let i: usize = e.args.length;
        i < method.params.length && this.typing().isOption(method.params[i]!);
        i++
      )
        nulls.push({
          id: nextId(this.ctx.tables().ids),
          kind: "null",
          start: e.end,
          end: e.end,
        });
      if (nulls.length === 0)
        return this.jsGenericCall(e, callee.name, t, method);
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      while (nulls.length > 0) args.push(nulls.shift()!);
      const made = this.replacedCall(e, { ...callNode(e), args });
      return this.jsGenericCall(made, callee.name, t, method);
    }
    // A callback or a Promise it takes is one JS keeps, and an object type a JS object's shape.
    let params: Type[] = [];
    for (const p of method.params)
      params.push(this.ctx.tables().typing.jsTakes(p));
    const takes = [callee.name, this.typing().show(t)];
    for (const p of params) this.crossing(p, "expr.jsTakes", takes, e, true);
    this.jsArgs(
      e,
      params,
      method.optional !== undefined ? method.optional : [],
    );
    const returns =
      method.returns === "void"
        ? "void"
        : this.ctx.tables().typing.jsView(method.returns);
    return {
      type: this.crossing(
        returns,
        "expr.jsGives",
        [callee.name, this.typing().show(t)],
        e,
      ),
      what: `'${callee.name}'`,
    };
  }

  // A JS handle's generic method, typed for the call's type arguments, written or inferred.
  /** @throws {CompileError} */
  private jsGenericCall(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    t: BlockType,
    method: Method,
  ): { type: Type; what: string } {
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx
      .tables()
      .jsOptionalOf.setId(
        e.id,
        method.optional !== undefined ? method.optional : [],
      );
    const typed = this.receivers().familyCall(
      e,
      { generic: method.generic },
      `'${name}'`,
    );
    const given = [name, this.typing().show(t)];
    for (const a of e.args) {
      const at = this.ctx.held().types.get(a);
      this.crossing(
        at !== undefined ? at : "void",
        "expr.jsGiven",
        given,
        { start: a.start, end: a.end },
        true,
      );
    }
    const returns =
      typed.type === "void"
        ? "void"
        : this.ctx.tables().typing.jsView(typed.type);
    return {
      type: this.crossing(
        returns,
        "expr.jsGives",
        [name, this.typing().show(t)],
        e,
      ),
      what: typed.what,
    };
  }

  // Which of a package's method's signatures a call takes: the first, in the order declared, whose
  // parameters its arguments pass for, as TypeScript picks an overload. One with an arrow or a
  // spread takes the first, and a generic one is taken on the count of its arguments.
  /** @throws {CompileError} */
  jsSignature(
    this: Mut<this>,
    e: Ref<Call>,
    signatures: Ref<Type[][]>,
    generic: Ref<boolean[]>,
    key: string,
    named: string[],
  ): usize {
    for (const a of e.args)
      if (a.kind === "arrow" || a.kind === "spread") return 0;
    let given: Type[] = [];
    for (const a of e.args) given.push(this.ctx.value(a));
    let open = false;
    for (const t of given) {
      const parts = this.ctx.typing().partsOf(t);
      for (const p of parts) if (placeholder(this.ctx.typing(), p)) open = true;
    }
    for (let k: usize = 0; k < signatures.length; k++) {
      const params: Ref<Type[]> = signatures[k]!;
      let required = params.length;
      while (required > 0 && this.ctx.typing().isOption(params[required - 1]!))
        required--;
      if (given.length < required || given.length > params.length) continue;
      let fits = true;
      if (!generic[k]! && !open)
        for (let i: usize = 0; i < given.length; i++)
          if (fits && !this.ctx.passesJs(given[i]!, params[i]!)) fits = false;
      if (fits) return k;
    }
    let shown: string[] = [];
    for (const params of signatures) {
      let parts: string[] = [];
      for (const p of params) parts.push(this.ctx.typing().show(p));
      shown.push(`(${parts.join(", ")})`);
    }
    let args: string[] = [];
    for (const t of given) args.push(this.ctx.typing().show(t));
    throw catalogued(
      "E0507",
      key,
      [...named, args.join(", "), shown.join(", ")],
      e.start,
      e.end,
    );
  }

  // The signature of a package's function a call takes: the first, in the order declared, whose
  // parameters the arguments pass for; a generic one is taken on the count of its arguments.
  /** @throws {CompileError} */
  jsOverload(this: Mut<this>, e: Ref<Call>, first: Ref<Body>): Body {
    let ids: BodyId[] = [first.bodyId];
    if (first.js !== undefined && first.js.overloads !== undefined)
      for (const f of first.js.overloads)
        ids.push(this.ctx.view().jsBodies.get(f)!);
    for (const a of e.args)
      if (a.kind === "arrow" || a.kind === "spread") return { ...first };
    let given: Type[] = [];
    for (const a of e.args) given.push(this.ctx.value(a));
    // In a generic body's definition an argument may be a placeholder: each instance picks again.
    let open = false;
    for (const t of given) {
      const parts = this.typing().partsOf(t);
      for (const p of parts) if (placeholder(this.typing(), p)) open = true;
    }
    for (const id of ids)
      if (this.jsFits(id, given, open))
        return { ...this.ctx.view().arenas.bodyOf(id) };
    let shown: string[] = [];
    for (const id of ids) {
      const params = this.bodyParams(id);
      let parts: string[] = [];
      for (const p of params) {
        let type = "any";
        if (p.type !== undefined) {
          const t = this.ctx.resolveType(p.type);
          type = this.typing().show(t);
        }
        parts.push(
          `${patternName(p.pattern)}${p.optional ? "?" : ""}: ${type}`,
        );
      }
      shown.push(`(${parts.join(", ")})`);
    }
    let args: string[] = [];
    for (const t of given) args.push(this.typing().show(t));
    throw catalogued(
      "E0507",
      "expr.jsNoSignature",
      [first.js!.name, args.join(", "), shown.join(", ")],
      e.start,
      e.end,
    );
  }

  // Copies of a body's parameters, for reading while the checker changes.
  private bodyParams(this: Mut<this>, id: BodyId): Param[] {
    const body = this.ctx.view().arenas.bodyOf(id);
    let out: Param[] = [];
    for (const p of body.params) out.push(cloneParam(p));
    return out;
  }

  // Whether a package's signature takes arguments of these types.
  /** @throws {CompileError} */
  private jsFits(
    this: Mut<this>,
    id: BodyId,
    given: Ref<Type[]>,
    open: boolean,
  ): boolean {
    const params = this.bodyParams(id);
    const body = this.ctx.view().arenas.bodyOf(id);
    const generic = body.typeParams !== undefined && body.typeParams.length > 0;
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (given.length < required || (given.length > params.length && !restLast))
      return false;
    if (generic || open) return true;
    for (let i: usize = 0; i < given.length; i++) {
      const j = i < params.length - 1 ? i : params.length - 1;
      const declared =
        params[j]!.type !== undefined
          ? this.ctx.resolveType(params[j]!.type!)
          : this.ctx.tables().typing.blockType("JsValue");
      const to = params[j]!.optional
        ? this.ctx.tables().typing.unionType([declared, "null"])
        : declared;
      if (!this.ctx.passesJs(given[i]!, to)) return false;
    }
    return true;
  }

  // The overload a call takes: the first, in the order declared, whose parameters its arguments
  // pass for, as TypeScript picks one. A generic one is taken on the count of its arguments. A
  // tuple spread from a variable is its elements by now; an array's spread passes for a rest
  // parameter by its element type.
  /** @throws {CompileError} */
  overload(this: Mut<this>, e: Ref<Call>, impl: Ref<Body>): Body {
    let given: (Type | undefined)[] = [];
    for (const a of e.args)
      given.push(
        a.kind === "arrow"
          ? undefined
          : a.kind === "spread"
            ? this.spreadElement(a.value)
            : this.tried(a),
      );
    const ids = impl.overloads!.slice();
    for (const id of ids)
      if (this.overloadFits(e, id, given))
        return { ...this.ctx.view().arenas.bodyOf(id) };
    let shown: string[] = [];
    for (const id of ids) {
      const types = this.signatureTypes(id);
      const params = this.bodyParams(id);
      // A destructured parameter, named only to be passed on, shows as its type alone.
      let parts: string[] = [];
      for (let i: usize = 0; i < params.length; i++) {
        const name = patternName(params[i]!.pattern);
        const type = types !== undefined ? this.typing().show(types[i]!) : "_";
        parts.push(
          name.startsWith("argument ")
            ? type
            : `${params[i]!.rest ? "..." : ""}${name}${params[i]!.optional ? "?" : ""}: ${type}`,
        );
      }
      const body = this.ctx.view().arenas.bodyOf(id);
      const node =
        body.returnType !== undefined
          ? cloneTypeNode(body.returnType)
          : undefined;
      let returns = "_";
      if (node !== undefined) {
        const t = this.ctx.resolveType(node);
        returns = this.typing().show(t);
      }
      shown.push(`(${parts.join(", ")}): ${returns}`);
    }
    let args: string[] = [];
    for (let i: usize = 0; i < given.length; i++) {
      const t = given[i];
      if (e.args[i]!.kind === "spread" && t !== undefined) {
        const array = this.ctx.tables().typing.arrayType(t);
        args.push(`...${this.typing().show(array)}`);
      } else if (e.args[i]!.kind === "spread") args.push("a spread");
      else args.push(t === undefined ? "a function" : this.typing().show(t));
    }
    throw catalogued(
      "E0507",
      "expr.noOverload",
      [writtenAs(impl.name), args.join(", "), shown.join(", ")],
      e.start,
      e.end,
    );
  }

  // A class's constructor overload signatures, its nearest base's where it declares no constructor:
  // a `new` or `super(...)` passes for the first it can in the order declared, as a call of an
  // overloaded function does, and runs the implementation whichever it is. `valued` are the
  // arguments' types where they were already checked.
  /** @throws {CompileError} */
  constructorOverload(
    this: Mut<this>,
    at: Ref<Span>,
    args: Ref<Expr[]>,
    made: ClassType,
    valued: Type[] | undefined,
  ): void {
    let t: ClassType | undefined = made;
    let signatures: Param[][] = [];
    let scope = new Map<string, Type>();
    let name = "";
    while (t !== undefined) {
      const declared = this.expecting().cls(t!).classId;
      let own = false;
      for (const m of this.ctx.view().arenas.classNodeOf(declared).members) {
        if (m.kind !== "constructor") continue;
        own = true;
        if (m.body !== undefined) continue;
        let params: Param[] = [];
        for (const p of m.params) params.push(cloneParam(p));
        signatures.push(params);
      }
      scope = joinedScope(
        this.ctx.view().arenas.classOf(declared).scope,
        new Map<string, Type>(),
      );
      name = this.typing().rec(t!).name;
      t = own ? undefined : this.typing().rec(t!).base;
    }
    if (signatures.length === 0) return;
    let given: (Type | undefined)[] = [];
    for (let i: usize = 0; i < args.length; i++) {
      const a: Ref<Expr> = args[i]!;
      given.push(
        a.kind === "arrow"
          ? undefined
          : valued !== undefined
            ? valued[i]!
            : a.kind === "spread"
              ? this.spreadElement(a.value)
              : this.tried(a),
      );
    }
    let shown: string[] = [];
    for (const params of signatures) {
      let types: Type[] = [];
      let parts: string[] = [];
      for (const p of params) {
        if (p.type === undefined)
          throw catalogued(
            "E0104",
            "resolve.paramImplicitAny",
            [patternName(p.pattern)],
            p.start,
            p.end,
          );
        const declared = this.ctx.resolveWith(
          p.type!,
          joinedScope(scope, new Map<string, Type>()),
        );
        const lowered = this.ctx.tables().typing.lower(declared);
        const r = recOf(this.typing(), lowered);
        types.push(
          p.optional
            ? this.ctx.tables().typing.unionType([declared, "null"])
            : p.rest && r !== undefined && r.kind === "array"
              ? r.element
              : declared,
        );
        parts.push(
          `${p.rest ? "..." : ""}${patternName(p.pattern)}${p.optional ? "?" : ""}: ${this.typing().show(declared)}`,
        );
      }
      if (this.constructorFits(args, given, params, types)) return;
      shown.push(`(${parts.join(", ")})`);
    }
    let shownArgs: string[] = [];
    for (let i: usize = 0; i < given.length; i++) {
      const g = given[i];
      if (args[i]!.kind === "spread" && g !== undefined) {
        const array = this.ctx.tables().typing.arrayType(g);
        shownArgs.push(`...${this.typing().show(array)}`);
      } else if (args[i]!.kind === "spread") shownArgs.push("a spread");
      else
        shownArgs.push(g === undefined ? "a function" : this.typing().show(g));
    }
    throw catalogued(
      "E0507",
      "expr.noOverload",
      [`new ${name}`, shownArgs.join(", "), shown.join(", ")],
      at.start,
      at.end,
    );
  }

  // Whether a constructor signature's parameters, of these types, take a `new`'s arguments.
  /** @throws {CompileError} */
  private constructorFits(
    this: Mut<this>,
    args: Ref<Expr[]>,
    given: Ref<(Type | undefined)[]>,
    params: Ref<Param[]>,
    types: Ref<Type[]>,
  ): boolean {
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (args.length < required || (args.length > params.length && !restLast))
      return false;
    for (let i: usize = 0; i < args.length; i++) {
      if (args[i]!.kind === "spread" && (!restLast || i + 1 < params.length))
        return false;
      const k = i < types.length - 1 ? i : types.length - 1;
      if (!this.passes(args[i]!, given[i], types[k]!)) return false;
    }
    return true;
  }

  // The overload a call of an interface's method declared with several signatures takes, named
  // `<name> overload <n>` once lowered: the first whose parameters its arguments pass for, as
  // TypeScript picks one, or nothing when the method has one signature.
  /** @throws {CompileError} */
  interfaceOverload(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: Type,
  ): string | undefined {
    const r = recOf(this.typing(), receiver);
    const t =
      r === undefined
        ? undefined
        : r.kind === "dyn"
          ? r.of
          : r.kind === "param"
            ? r.bound
            : r.kind === "interface"
              ? receiver
              : undefined;
    const trait = recOf(this.typing(), t);
    if (
      trait === undefined ||
      trait.kind !== "interface" ||
      trait.methods.some((m) => m.name === callee.name)
    )
      return undefined;
    let signatures: Method[] = [];
    let next = trait.methods.find(
      (m) => m.name === `${callee.name} overload 1`,
    );
    while (next !== undefined) {
      signatures.push({ ...next });
      const name = `${callee.name} overload ${signatures.length + 1}`;
      next = trait.methods.find((m) => m.name === name);
    }
    if (signatures.length === 0) return undefined;
    let given: (Type | undefined)[] = [];
    for (const a of e.args)
      given.push(a.kind === "arrow" ? undefined : this.tried(a));
    for (let k: usize = 0; k < signatures.length; k++) {
      const m: Ref<Method> = signatures[k]!;
      if (m.params.length !== e.args.length) continue;
      let fits = true;
      if (m.generic === undefined)
        for (let i: usize = 0; i < e.args.length; i++)
          if (
            fits &&
            (e.args[i]!.kind === "spread" ||
              !this.passes(e.args[i]!, given[i], m.params[i]!))
          )
            fits = false;
      if (fits) return `${callee.name} overload ${k + 1}`;
    }
    let shown: string[] = [];
    for (const m of signatures) {
      let parts: string[] = [];
      for (const p of m.params) parts.push(this.typing().show(p));
      shown.push(`(${parts.join(", ")}): ${this.typing().show(m.returns)}`);
    }
    let args: string[] = [];
    for (let i: usize = 0; i < given.length; i++)
      args.push(
        e.args[i]!.kind === "spread"
          ? "a spread"
          : given[i] === undefined
            ? "a function"
            : this.typing().show(given[i]!),
      );
    throw catalogued(
      "E0507",
      "expr.noOverload",
      [callee.name, args.join(", "), shown.join(", ")],
      e.start,
      e.end,
    );
  }

  // Whether an overload's parameters take a call's arguments.
  /** @throws {CompileError} */
  private overloadFits(
    this: Mut<this>,
    e: Ref<Call>,
    id: BodyId,
    given: Ref<(Type | undefined)[]>,
  ): boolean {
    const params = this.bodyParams(id);
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (
      e.args.length < required ||
      (e.args.length > params.length && !restLast)
    )
      return false;
    // A spread fills the rest parameter, so it comes no earlier than it.
    for (let i: usize = 0; i < e.args.length; i++)
      if (e.args[i]!.kind === "spread" && (!restLast || i + 1 < params.length))
        return false;
    const types = this.signatureTypes(id);
    if (types === undefined) return true;
    const body = this.ctx.view().arenas.bodyOf(id);
    const routerRoute =
      body.start >= STD_BASE &&
      body.owner !== undefined &&
      this.typing().rec(body.owner!).name === "Router" &&
      e.callee.kind === "member" &&
      e.callee.name === "route" &&
      e.args.length === 3;
    for (let i: usize = 0; i < e.args.length; i++) {
      const t = i < types.length - 1 ? i : types.length - 1;
      if (!this.passes(e.args[i]!, given[i], types[t]!)) {
        if (!(
          routerRoute &&
          i === 2 &&
          given[i] !== undefined &&
          this.syncRouterHandlerFits(given[i]!)
        ))
          return false;
      }
    }
    return true;
  }

  // Whether `given` is a synchronous handler returning Response (or never when throwing) that
  // can be wrapped for Router.route(method, path, handler).
  private syncRouterHandlerFits(this: Mut<this>, given: Type): boolean {
    const responseClass = this.ctx.classes().get("Response");
    const requestClass = this.ctx.classes().get("Request");
    if (responseClass === undefined || requestClass === undefined) return false;
    const responseType = this.ctx.view().arenas.classOf(responseClass!).type;
    const requestType = this.ctx.view().arenas.classOf(requestClass!).type;
    const gr = recOf(this.typing(), given);
    let ret: Type | undefined = undefined;
    let params: Type[] | undefined = undefined;
    if (gr?.kind === "closure" || gr?.kind === "function") {
      ret = gr.returns;
      params = gr.params.slice();
    } else if (gr?.kind === "dyn" && this.typing().callableOf.has(gr.of)) {
      const sig = this.typing().rec(this.typing().callableOf.get(gr.of)!);
      ret = sig.returns;
      params = sig.params.slice();
    }
    if (ret === undefined || params === undefined) return false;
    if (ret !== responseType && ret !== "never") return false;
    if (params.length > 1) return false;
    if (
      params.length === 1 &&
      !this.ctx.tables().typing.fits(requestType, params[0]!)
    )
      return false;
    return true;
  }

  // What an overload's body gives back: the implementation's value, as the members of its type the
  // signature's return type takes; codegen panics on any other.
  /** @throws {CompileError} */
  narrowedReturn(this: Mut<this>, call: Ref<Expr>, node: Ref<TypeNode>): Type {
    const from = this.ctx.value(call);
    const to = this.ctx.resolveType(node);
    if (this.ctx.tables().typing.fits(from, to)) return from;
    const r = recOf(this.typing(), from);
    let kept: Type[] = [];
    if (r !== undefined && r.kind === "union")
      for (const m of r.members)
        if (this.ctx.tables().typing.fits(m, to)) kept.push(m);
    if (kept.length === 0 && this.ctx.tables().typing.fits(to, from))
      throw catalogued(
        "E0410",
        "expr.overloadNarrower",
        [this.typing().show(to), this.typing().show(from)],
        node.start,
        node.end,
      );
    if (kept.length === 0)
      throw catalogued(
        "E0410",
        "expr.overloadIncompatible",
        [this.typing().show(from), this.typing().show(to)],
        node.start,
        node.end,
      );
    return kept.length === 1
      ? kept[0]!
      : this.ctx.tables().typing.unionType(kept);
  }

  // The element type of an array spread as an argument, or nothing when it isn't an array.
  /** @throws {CompileError} */
  private spreadElement(this: Mut<this>, a: Ref<Expr>): Type | undefined {
    const t = this.tried(a);
    const held = this.expecting().heldBy(t);
    return held !== undefined && isArray(this.typing(), held)
      ? this.typing().rec(held).element
      : undefined;
  }

  // An argument's type before it meets a parameter, or nothing when it needs one to be typed.
  /** @throws {CompileError} */
  private tried(this: Mut<this>, a: Ref<Expr>): Type | undefined {
    try {
      return this.ctx.value(a);
    } catch (err) {
      if (err instanceof CompileError) return undefined;
      throw err;
    }
  }

  // A signature's parameter types, unless it is generic, when each call's instance decides them.
  /** @throws {CompileError} */
  private signatureTypes(this: Mut<this>, id: BodyId): Type[] | undefined {
    const body = this.ctx.view().arenas.bodyOf(id);
    let generic = false;
    if (body.typeParams !== undefined)
      for (const p of body.typeParams) if (!isLifetime(p)) generic = true;
    let optional: boolean[] = [];
    let rest: boolean[] = [];
    for (const p of body.params) {
      if (p.comptime) generic = true;
      optional.push(p.optional);
      rest.push(p.rest);
    }
    if (generic) return undefined;
    const bounds = this.ctx.implicitOf(id);
    // With an implicit parameter, an instance would check the signature's body against bounds,
    // so the others are read as declared.
    let known: Type[];
    if (bounds.size > 0) known = this.ctx.members().paramTypesOf(id);
    else {
      const instance = this.ctx.instanceOf(id, undefined);
      known = this.ctx.paramTypes(instance);
    }
    let out: Type[] = [];
    for (let i: usize = 0; i < optional.length; i++) {
      const bound = bounds.get(i);
      const t = bound !== undefined ? bound : known[i]!;
      if (optional[i]!)
        out.push(this.ctx.tables().typing.unionType([t, "null"]));
      else if (rest[i]!) {
        const lowered = this.ctx.tables().typing.lower(t);
        const r = recOf(this.typing(), lowered);
        out.push(r !== undefined && r.kind === "array" ? r.element : t);
      } else out.push(t);
    }
    return out;
  }

  // Whether an argument passes for a parameter, as choosing an overload asks before the call
  // checks it against the one chosen.
  /** @throws {CompileError} */
  private passes(
    this: Mut<this>,
    a: Ref<Expr>,
    given: Type | undefined,
    to: Type,
  ): boolean {
    if (a.kind === "arrow") return this.arrowPasses(a, to);
    const lent = recOf(this.typing(), to);
    const owner = this.ctx.st.owner;
    const self = this.ctx.st.self?.type;
    if (
      lent?.kind === "ref" &&
      basePart(
        this.ctx.tables().typing,
        owner,
        self,
        isNamed(a),
        given,
        lent.to,
      ) !== undefined
    )
      return true;
    if (given === undefined) return true;
    if (this.ctx.tables().typing.fits(given, to)) return true;
    if (isRefType(this.typing(), to))
      return this.passes(
        a,
        isRefType(this.typing(), given) ? this.typing().rec(given).to : given,
        this.typing().rec(to).to,
      );
    if (isRefType(this.typing(), given))
      return this.passes(a, this.typing().rec(given).to, to);
    const n = numberLiteral(a);
    if (typeof to === "string") {
      if (n === undefined || !isNumeric(to)) return false;
      if (isFloat(to)) return true;
      return (
        typeof n === "bigint" &&
        isInteger(to) &&
        n >= range(to)[0] &&
        n <= range(to)[1]
      );
    }
    const r = this.typing().rec(to);
    if (r.kind === "union") {
      const members = r.members.slice();
      for (const m of members) if (this.passes(a, given, m)) return true;
      return false;
    }
    if (isInterface(this.typing(), to))
      return (
        unsatisfied(given, to, this.ctx.members(), {
          start: a.start,
          end: a.end,
        }) === undefined
      );
    if (r.kind === "object" && a.kind === "object")
      return this.objectPasses(a, given, r.fields.slice());
    if (r.kind === "literal") {
      if (a.kind === "string") return a.value === r.value;
      if (a.kind === "bool") return a.value === r.value;
      return n !== undefined && n === r.value;
    }
    return false;
  }

  // An object literal passes field by field, as TypeScript reads one, so `{ withFileTypes: true }`
  // takes the overload wanting `true` where its type alone, widened to boolean, takes none.
  /** @throws {CompileError} */
  private objectPasses(
    this: Mut<this>,
    a: Ref<Extract<Expr, { kind: "object" }>>,
    given: Type,
    fields: Ref<Field[]>,
  ): boolean {
    const r = recOf(this.typing(), given);
    if (r === undefined || r.kind !== "object") return false;
    for (const prop of a.props) if (prop.kind !== "property") return false;
    for (const f of fields) {
      const prop = a.props.find(
        (q) => q.kind === "property" && q.key === f.name,
      );
      const held = r.fields.find((g) => g.name === f.name);
      if (
        prop === undefined ||
        prop.kind !== "property" ||
        held === undefined
      ) {
        if (f.optional === undefined) return false;
        continue;
      }
      if (!this.passes(prop.value, held.type, f.type)) return false;
    }
    return true;
  }

  // Whether an arrow passes for a function type: no more parameters than it takes, each one
  // written with a type taking what it is given. Without a function type, the call decides.
  /** @throws {CompileError} */
  private arrowPasses(
    this: Mut<this>,
    a: Ref<Extract<Expr, { kind: "arrow" }>>,
    to: Type,
  ): boolean {
    const r = recOf(this.typing(), to);
    if (r !== undefined && r.kind === "union") {
      const members = r.members.slice();
      for (const m of members) if (this.arrowPasses(a, m)) return true;
      return false;
    }
    if (r === undefined || r.kind !== "function" || r.generic !== undefined)
      return true;
    const takes = r.params.slice();
    if (a.params.length > takes.length) return false;
    for (let i: usize = 0; i < a.params.length; i++) {
      if (a.params[i]!.type === undefined) continue;
      const written = this.tryType(a.params[i]!.type!);
      if (
        written !== undefined &&
        !this.ctx.tables().typing.fits(takes[i]!, written)
      )
        return false;
    }
    return true;
  }

  /** @throws {CompileError} */
  private tryType(this: Mut<this>, t: Ref<TypeNode>): Type | undefined {
    try {
      return this.ctx.resolveType(t);
    } catch (err) {
      if (err instanceof CompileError) return undefined;
      throw err;
    }
  }

  // A call's arguments against a JS declaration's parameters: a trailing Option may be left out,
  // as an optional parameter.
  /** @throws {CompileError} */
  jsArgs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
    params: Ref<Type[]>,
    optional: boolean[],
  ): void {
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsOptionalOf.setId(e.id, optional);
    const count = argCount(e);
    let required = params.length;
    while (required > 0 && this.typing().isOption(params[required - 1]!))
      required--;
    if (count < required || count > params.length) {
      const expected =
        required === params.length
          ? `${required}`
          : `${required}-${params.length}`;
      throw catalogued(
        "E0501",
        expected === "1" ? "expr.expectedOneArg" : "expr.expectedArgs",
        [expected, `${count}`],
        e.start,
        e.end,
      );
    }
    for (let i: usize = 0; i < count; i++)
      this.jsArg(
        e.kind === "call" ? e.args[i]! : e.args![i]!,
        params[i]!,
        e.kind === "call",
      );
    if (e.kind === "call")
      this.jsThrown(
        e,
        e.args,
        e.callee.kind === "member" ? `'${e.callee.name}'` : "the call",
      );
  }

  // A call given a callback that throws raises each callback's error types alongside JsError:
  // a Fish error escaping JS comes back as its original type, while any other JS exception is a
  // JsError.
  /** @throws {CompileError} */
  jsThrown(
    this: Mut<this>,
    e: Ref<Expr>,
    args: Ref<Expr[]>,
    what: string,
  ): void {
    let thrown: Type[] = [];
    for (const a of args) {
      if (!this.ctx.tables().jsThrowing.has(a)) continue;
      const r = recOf(this.typing(), this.ctx.held().types.get(a));
      if (
        (r?.kind === "closure" || r?.kind === "function") &&
        r.throws !== undefined
      )
        thrown.push(r.throws!);
    }
    if (thrown.length === 0) return;
    thrown.push(this.typing().jsErrorType()!);
    const combined = this.ctx.tables().typing.unionType(thrown);
    this.ctx.raise(e, combined, what);
  }

  // An argument given to a JS declaration's parameter.
  /** @throws {CompileError} */
  private jsArg(
    this: Mut<this>,
    a: Ref<Expr>,
    param: Type,
    call: boolean,
  ): void {
    if (a.kind === "spread")
      throw catalogued("E1005", "expr.jsSpread", [], a.start, a.end);
    // A callback a call gives may throw.
    const p = recOf(this.typing(), param);
    if (call && p?.kind === "dyn" && this.typing().callableOf.has(p.of))
      this.ctx.tables().jsThrowing.addId(a.id);
    this.ctx.expect(a, param);
    const given = this.ctx.value(a);
    this.ctx.coerceAs(a, given, param, "expr.argumentNotAssignable", []);
    this.givenToJs(a, given);
  }

  // A value given to JS, which the call or write converts: refused when it has no JS form.
  /** @throws {CompileError} */
  givenToJs(this: Mut<this>, a: Ref<Expr>, written: Type): void {
    this.ctx.tables().jsGiven.addId(a.id);
    // A type parameter is what it stands for in this instance.
    let given = written;
    while (true) {
      const r = recOf(this.typing(), given);
      if (r === undefined || r.kind !== "param" || r.concrete === undefined)
        break;
      given = r.concrete;
    }
    // A callback given to JS is kept by JS, which may call it later from whichever task calls
    // into JS next, so what it holds goes with it to any thread.
    // A future given to JS is a promise, running as a task from when it is given.
    const kind = kindOf(this.typing(), given);
    if (kind === "future" || kind === "handle") {
      if (!this.ctx.st.async)
        throw catalogued("E1005", "expr.jsPromiseAsync", [], a.start, a.end);
      const blocker = this.unsent(given);
      if (blocker !== undefined)
        throw catalogued(
          "E1005",
          "expr.jsPromiseOwn",
          [this.typing().show(blocker)],
          a.start,
          a.end,
        );
      return;
    }
    if (kind === "closure" || kind === "function" || kind === "dyn") {
      const blocker = this.unsent(given);
      if (blocker !== undefined)
        throw catalogued(
          "E1005",
          "expr.jsCallbackOwn",
          [this.typing().show(blocker)],
          a.start,
          a.end,
        );
      return;
    }
    // JS keeps a callback or a future, so one only borrowed here can't be given. One inside
    // another value is JS's too, which frees it with the JS value holding it.
    if (
      isRefType(this.typing(), given) &&
      this.typing().holdsPart(this.typing().rec(given).to, (u) =>
        this.typing().keptByJs(u),
      )
    )
      throw catalogued("E1005", "expr.jsKeptOwned", [], a.start, a.end);
    const parts = this.typing().partsOf(given);
    let open = false;
    for (const u of parts) {
      if (u !== given && this.typing().keptByJs(u)) this.keptInside(a, u);
      if (placeholder(this.typing(), u)) open = true;
    }
    if (!open && !this.typing().jsConverts(given))
      throw catalogued(
        "E1005",
        "expr.jsNoForm",
        [this.typing().show(given)],
        a.start,
        a.end,
      );
  }

  // A callback or a Promise inside a value given to JS, held as a stored one: a Promise runs as a
  // task from when it is given, and either may be used from another task, as one given alone is.
  /** @throws {CompileError} */
  private keptInside(this: Mut<this>, a: Ref<Expr>, t: Type): void {
    const r = recOf(this.typing(), t);
    const promise =
      r !== undefined &&
      (r.kind === "future" ||
        r.kind === "handle" ||
        (r.kind === "dyn" && this.typing().promiseElement(r.of) !== undefined));
    if (promise && !this.ctx.st.async)
      throw catalogued("E1005", "expr.jsPromiseAsync", [], a.start, a.end);
    const blocker = this.unsent(t);
    if (blocker !== undefined)
      throw catalogued(
        "E1005",
        promise ? "expr.jsPromiseOwn" : "expr.jsCallbackOwn",
        [this.typing().show(blocker)],
        a.start,
        a.end,
      );
  }

  // A package's declared parameters as Fish types: an optional one is an Option. A generic
  // declaration's are typed under its type arguments, `scope`.
  /** @throws {CompileError} */
  jsParams(
    this: Mut<this>,
    params: Ref<Param[]>,
    scope: Map<string, Type> | undefined = undefined,
  ): Type[] {
    let out: Type[] = [];
    for (const p of params) {
      const written =
        p.type === undefined
          ? this.ctx.tables().typing.blockType("JsValue")
          : scope !== undefined
            ? this.ctx.resolveWith(
                p.type,
                joinedScope(scope, new Map<string, Type>()),
              )
            : this.ctx.resolveType(p.type);
      const declared = this.ctx.tables().typing.jsTakes(written);
      out.push(
        p.optional
          ? this.ctx.tables().typing.unionType([declared, "null"])
          : declared,
      );
    }
    return out;
  }

  // `new C(...)` of a package's class: its constructor's parameters, giving a handle.
  /** @throws {CompileError} */
  jsNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    c: Ref<Interface>,
  ): Type {
    // A class without its own constructor takes its base's, as in JS.
    let constructor: Param[] = [];
    let found = false;
    if (c.jsClass !== undefined && c.jsClass.constructors.length > 0) {
      for (const p of c.jsClass.constructors[0]!)
        constructor.push(cloneParam(p));
      found = true;
    }
    if (!found)
      for (const name of this.jsBases(c)) {
        const k = this.ctx.view().jsClasses.get(name)!;
        if (
          found ||
          k.jsClass === undefined ||
          k.jsClass.constructors.length === 0
        )
          continue;
        for (const p of k.jsClass.constructors[0]!)
          constructor.push(cloneParam(p));
        found = true;
      }
    // A generic class is made for type arguments written, wanted or inferred, as TypeScript's are.
    let scope: Map<string, Type> | undefined = undefined;
    if (c.typeParams.length > 0) {
      let wanted = new Map<string, Type>();
      const want = this.ctx.exprsState.wanted.get(e);
      const shape =
        want !== undefined ? this.typing().jsShape(want) : undefined;
      const r = shape !== undefined ? recOf(this.typing(), shape) : undefined;
      if (
        r !== undefined &&
        r.kind === "interface" &&
        r.generic !== undefined &&
        r.generic.name === c.name &&
        r.generic.args.length === c.typeParams.length
      ) {
        for (let i: usize = 0; i < c.typeParams.length; i++)
          wanted.set(c.typeParams[i]!.name, r.generic.args[i]!);
      }
      const none: Expr[] = [];
      scope = this.jsTypeArgs(
        c.typeParams,
        constructor,
        e.typeArgs,
        e.args !== undefined ? e.args : none,
        wanted,
        `new ${c.name}`,
        e,
      );
    } else if (e.typeArgs.length > 0)
      throw new CompileError(
        "E0106",
        `'${c.name}' takes no type arguments`,
        e.start,
        e.end,
      );
    const params = this.jsParams(
      constructor,
      scope !== undefined
        ? joinedScope(scope, new Map<string, Type>())
        : undefined,
    );
    for (const p of params)
      this.crossing(p, "expr.jsConstructorTakes", [c.name], e, true);
    let optional: boolean[] = [];
    for (const p of constructor) optional.push(p.optional);
    this.jsArgs(e, params, optional);
    this.ctx.tables().jsNews.setId(e.id, cloneJsName(c.js!));
    let typeArgs: TypeNode[] = [];
    for (const p of c.typeParams)
      typeArgs.push({
        id: nextId(this.ctx.tables().ids),
        kind: "ref",
        name: p.name,
        args: [],
        start: e.start,
        end: e.end,
      });
    const refId = nextId(this.ctx.tables().ids);
    const made: TypeNode = {
      id: refId,
      kind: "ref",
      name: c.name,
      args: typeArgs,
      start: e.start,
      end: e.end,
    };
    return scope !== undefined
      ? this.ctx.resolveWith(made, scope)
      : this.ctx.resolveType(made);
  }

  // A package's generic declaration's type arguments for one `new` or call: as written, else as
  // the type it is wanted as gives them, else inferred from its arguments; then defaults, and
  // each checked against its constraint, as for a generic function.
  /** @throws {CompileError} */
  jsTypeArgs(
    this: Mut<this>,
    typeParams: Ref<TypeParam[]>,
    params: Ref<Param[]>,
    written: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    wanted: Map<string, Type>,
    named: string,
    at: Ref<Span>,
  ): Map<string, Type> {
    let names: string[] = [];
    for (const p of typeParams) names.push(p.name);
    let bindings = new Map<string, Type>();
    let least: usize = 0;
    for (const p of typeParams) if (p.default === undefined) least++;
    if (written.length > 0) {
      if (written.length < least || written.length > names.length) {
        const expected =
          least === names.length ? `${least}` : `${least}-${names.length}`;
        throw new CompileError(
          "E0106",
          `expected ${expected} type argument${expected === "1" ? "" : "s"}, but got ${written.length}`,
          at.start,
          at.end,
        );
      }
      for (let i: usize = 0; i < written.length; i++)
        bindings.set(names[i]!, this.ctx.resolveType(written[i]!));
    } else if (wanted.size > 0) bindings = wanted;
    else {
      // Only an argument whose parameter names a type parameter is read here, and once: the
      // others meet their declared type first, as a literal given to a `number` must.
      const open = new Set<string>(names.slice());
      for (let i: usize = 0; i < args.length && i < params.length; i++) {
        const a: Ref<Expr> = args[i]!;
        const p: Ref<Param> = params[i]!;
        if (
          p.type === undefined ||
          a.kind === "arrow" ||
          a.kind === "function" ||
          a.kind === "spread" ||
          !namesAny(p.type, open)
        )
          continue;
        const t = this.ctx.value(a);
        this.ctx.exprsState.once.add(a.id);
        this.ctx.inferArgs(p.type, t, open, bindings, a);
      }
    }
    for (let i: usize = 0; i < names.length; i++) {
      const d: Ref<TypeNode | undefined> = typeParams[i]!.default;
      if (!bindings.has(names[i]!) && d !== undefined)
        bindings.set(
          names[i]!,
          this.ctx.resolveWith(
            cloneTypeNode(d),
            joinedScope(bindings, new Map<string, Type>()),
          ),
        );
    }
    for (let i: usize = 0; i < names.length; i++) {
      const n = names[i]!;
      const bound = bindings.get(n);
      if (bound === undefined)
        throw new CompileError(
          "E0104",
          `can't infer a type for '${n}' in '${named}(...)'; pass it, as in '${named}<i64>(...)'`,
          at.start,
          at.end,
        );
      const constraint: Ref<TypeNode | undefined> = typeParams[i]!.constraint;
      if (constraint === undefined) continue;
      const limit = this.ctx.resolveWith(
        cloneTypeNode(constraint),
        joinedScope(bindings, new Map<string, Type>()),
      );
      const reason =
        typeof limit !== "string" && this.typing().kindOf(limit) === "interface"
          ? unsatisfied(bound, limit as InterfaceType, this.ctx.members(), {
              start: at.start,
              end: at.end,
            })
          : this.ctx.tables().typing.fits(bound, limit)
            ? undefined
            : `'${this.typing().show(bound)}' is not a '${this.typing().show(limit)}'`;
      if (reason !== undefined)
        throw new CompileError(
          "E0107",
          `type '${this.typing().show(bound)}' does not satisfy the constraint '${this.typing().show(limit)}' of '${n}' in '${named}': ${reason}`,
          at.start,
          at.end,
        );
    }
    return bindings;
  }

  // The names of the classes a package's class extends, nearest first: it inherits its bases'
  // statics, as in JS.
  private jsBases(this: Mut<this>, c: Ref<Interface>): string[] {
    let names: string[] = [];
    let at = c.extends.length > 0 ? refName(c.extends[0]!) : undefined;
    while (at !== undefined) {
      const base = this.ctx.view().jsClasses.get(at);
      if (base === undefined || base.id === c.id || names.includes(at))
        return names;
      names.push(at);
      at = base.extends.length > 0 ? refName(base.extends[0]!) : undefined;
    }
    return names;
  }

  // A package's class's static member: a property read, or a method called.
  /** @throws {CompileError} */
  jsStatic(
    this: Mut<this>,
    c: Ref<Interface>,
    name: string,
    at: Ref<Expr>,
  ): TypeMember {
    let all = this.jsStatics(c, name, at);
    return all.shift()!;
  }

  // Every signature of a package's class's static member, in the order declared, from the class
  // nearest that declares it.
  /** @throws {CompileError} */
  jsStatics(
    this: Mut<this>,
    c: Ref<Interface>,
    name: string,
    at: Ref<Expr>,
  ): TypeMember[] {
    let found: TypeMember[] = [];
    if (c.jsClass !== undefined)
      for (const m of c.jsClass.statics)
        if (memberName(m) === name) found.push(cloneTypeMember(m));
    if (found.length === 0)
      for (const base of this.jsBases(c)) {
        const k = this.ctx.view().jsClasses.get(base)!;
        if (found.length === 0 && k.jsClass !== undefined)
          for (const m of k.jsClass.statics)
            if (memberName(m) === name) found.push(cloneTypeMember(m));
      }
    if (found.length === 0)
      throw catalogued(
        "E0502",
        "expr.noStatic",
        [name, c.name],
        at.start,
        at.end,
      );
    this.ctx.tables().jsStatics.setId(at.id, cloneJsName(c.js!));
    return found;
  }

  // `c.signal` on a controller, another handle to its signal, `signal.aborted`, whether
  // its controller has aborted, and a channel's `length`, `capacity` and `isClosed`: values
  // computed by the runtime, not fields.
  /** @throws {CompileError} */
  blockProperty(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    t: BlockType,
  ): Type {
    if (this.receivers().linked(e))
      throw unsupported("unsupported.optionalChainsThroughNamedValues", e, [
        this.typing().rec(t).which,
      ]);
    this.ctx.tables().computed.addId(e.id);
    if (this.typing().rec(t).which === "JsValue") return this.jsProperty(e, t);
    if (this.typing().rec(t).which === "AbortController" && e.name === "signal")
      return this.ctx.tables().typing.blockType("AbortSignal");
    if (this.typing().rec(t).which === "AbortSignal" && e.name === "aborted")
      return "boolean";
    if (this.typing().rec(t).which === "AbortSignal" && e.name === "reason")
      return this.ctx.tables().typing.unionType(["string", "null"]);
    if (this.typing().rec(t).which === "TaskGroup" && e.name === "signal")
      return this.ctx.tables().typing.blockType("AbortSignal");
    if (
      (this.typing().rec(t).which === "TcpListener" ||
        this.typing().rec(t).which === "UdpSocket") &&
      e.name === "port"
    )
      return "i64";
    if (
      this.typing().rec(t).which === "Channel" &&
      (e.name === "length" || e.name === "capacity")
    )
      return "i64";
    if (this.typing().rec(t).which === "Channel" && e.name === "isClosed")
      return "boolean";
    throw catalogued(
      "E0502",
      "expr.noProperty",
      [shownName(e.name), this.typing().show(t), ""],
      e.start,
      e.end,
    );
  }

  // `shared(v)`: v moved into a new counted block, of its type argument, the type expected of
  // it, or else v's own type.
  /** @throws {CompileError} */
  sharedNew(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 1 || e.typeArgs.length > 1)
      throw catalogued("E0504", "expr.sharedArgs", [], e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    let given: Type | undefined = undefined;
    if (e.typeArgs.length > 0) {
      const written = this.ctx.resolveType(e.typeArgs[0]!);
      given = this.ctx.tables().typing.heldArgument(written);
    } else if (expected !== undefined && typeof expected !== "string") {
      const r = this.typing().rec(expected);
      if (r.kind === "shared") given = r.of;
    }
    if (given !== undefined) this.ctx.expect(e.args[0]!, given);
    const t = this.ctx.value(e.args[0]!);
    let of: Type;
    if (given !== undefined) of = given;
    else {
      const widened = this.typing().widenLet(t);
      of = this.ctx.tables().typing.heldArgument(widened);
    }
    this.ctx.coerceAs(e.args[0]!, t, of, "expr.argumentNotAssignable", []);
    return {
      type: shareable(this.ctx.tables().typing, of, e),
      what: "'shared'",
    };
  }

  // A shared value's `update`, a Lock's: the callback changes the value under the block's lock.
  /** @throws {CompileError} */
  sharedCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: SharedType,
  ): { type: Type; what: string } {
    const which = this.typing().rec(t).which;
    const of = this.typing().rec(t).of;
    if (which === "Weak") return this.weakCall(e, callee, t);
    if (which === "Rc" && callee.name === "downgrade") {
      if (e.args.length > 0)
        throw catalogued("E0504", "expr.noArgs", ["downgrade"], e.start, e.end);
      return {
        type: this.ctx.tables().typing.sharedType(of, "Weak"),
        what: "'downgrade'",
      };
    }
    const inner = this.ctx.tables().typing.lowerKeepingBrands(of);
    let stored: Type | undefined = undefined;
    if (typeof inner !== "string") {
      const kind = this.typing().kindOf(inner);
      const f =
        kind === "object" || kind === "class"
          ? this.typing().field(inner, callee.name)
          : undefined;
      if (f !== undefined) stored = f.type;
    }
    if (stored !== undefined) {
      const lowered = this.ctx.tables().typing.lower(stored);
      if (this.expecting().isCallable(lowered) && isDyn(this.typing(), lowered))
        return this.callableCall(e, callee, lowered);
    }
    if (which === "Rc" && callee.name === "read") {
      const lock = this.ctx.tables().typing.interiorType("RwLock", of);
      return this.lockCall(e, callee, lock, true, true);
    }
    if (which === "Rc" && isClassType(this.typing(), inner)) {
      const method = this.expecting().inheritedOf(
        inner,
        "methods",
        callee.name,
      );
      if (method !== undefined) {
        const changes =
          method.self !== undefined &&
          (method.self.mutable || method.self.owned === true);
        return this.rcMethod(e, callee, changes);
      }
    }
    if (callee.name !== "update")
      throw catalogued(
        "E0502",
        which === "Rc" ? "expr.rcNoMethod" : "expr.sharedNoMethod",
        [which, callee.name],
        callee.start,
        callee.end,
      );
    const lock = this.ctx.tables().typing.interiorType("Lock", of);
    return this.lockCall(e, callee, lock, true, which === "Rc");
  }

  // `rc.m(args)` for a method that only reads: `rc.read((v) => v.m(args))`, so its call counts as
  // a read of the value, which nested reads may share and an update may not.
  /** @throws {CompileError} */
  private rcMethod(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    changes: boolean,
  ): { type: Type; what: string } {
    if (changes) {
      const object = this.expecting().bare(callee.object);
      const shown = this.receivers().placeText(object);
      throw catalogued(
        "E0304",
        "expr.rcChangesObject",
        [callee.name, shown],
        callee.start,
        callee.end,
      );
    }
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingMethodsThroughRc",
        callee,
      );
    const name = "rc value";
    const paramId = nextId(this.ctx.tables().ids);
    const pattern: Pattern = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name,
      start: e.start,
      end: e.end,
    };
    const param: Param = {
      id: paramId,
      pattern,
      type: undefined,
      optional: false,
      rest: false,
      default: undefined,
      modifiers: [],
      decorators: [],
      comptime: false,
      start: e.start,
      end: e.end,
    };
    const innerId = nextId(this.ctx.tables().ids);
    const calleeId = nextId(this.ctx.tables().ids);
    const object: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name,
      start: callee.object.start,
      end: callee.object.end,
    };
    const member: Expr = {
      id: calleeId,
      kind: "member",
      object,
      name: callee.name,
      optional: callee.optional,
      start: callee.start,
      end: callee.end,
    };
    const inner: Expr = { ...callNode(e), id: innerId, callee: member };
    const arrow: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params: [param],
      returnType: undefined,
      body: inner,
      start: e.start,
      end: e.end,
    };
    const reading: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(callee.object),
      name: "read",
      optional: callee.optional,
      start: callee.start,
      end: callee.end,
    };
    const read = this.replacedCall(e, {
      ...callNode(e),
      callee: reading,
      args: [arrow],
      typeArgs: [],
    });
    return this.ctx.call(read);
  }

  // `Rc.ptrEq(a, b)`: whether two Rcs share one block, which `===` doesn't ask, since it
  // compares values. Each is borrowed for the test.
  /** @throws {CompileError} */
  ptrEq(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.name !== "ptrEq")
      throw catalogued(
        "E0502",
        "expr.rcNoStatic",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (callee.optional || e.optional)
      throw catalogued("E0505", "expr.ptrEqAlwaysThere", [], e.start, e.end);
    if (
      e.args.length !== 2 ||
      e.typeArgs.length > 0 ||
      e.args.some((a) => a.kind === "spread")
    )
      throw catalogued("E0504", "expr.ptrEqArgs", [], e.start, e.end);
    const first = this.rcHeld(e.args[0]!);
    const second = this.rcHeld(e.args[1]!);
    if (first !== second)
      throw catalogued(
        "E0504",
        "expr.ptrEqTypes",
        [
          this.typing().show(this.ctx.held().types.get(e.args[0]!)!),
          this.typing().show(this.ctx.held().types.get(e.args[1]!)!),
        ],
        e.start,
        e.end,
      );
    return { type: "boolean", what: "'Rc.ptrEq'" };
  }

  // What an Rc given to `Rc.ptrEq` holds, the Rc borrowed for the test.
  /** @throws {CompileError} */
  private rcHeld(this: Mut<this>, a: Ref<Expr>): Type {
    const t = this.ctx.value(a);
    const to = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const r = recOf(this.typing(), to);
    if (r === undefined || r.kind !== "shared" || r.which !== "Rc")
      throw catalogued(
        "E0504",
        "expr.ptrEqRc",
        [this.typing().show(t)],
        a.start,
        a.end,
      );
    const of = r.of;
    if (!isRefType(this.typing(), t)) {
      const lent = this.ctx.tables().typing.refType(t, false);
      this.ctx.coerce(a, t, lent, "");
    }
    return this.ctx.tables().typing.lower(of);
  }

  // `w.upgrade()`: an Rc of the value a Weak reaches while any Rc of it is left, or else null.
  /** @throws {CompileError} */
  private weakCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: SharedType,
  ): { type: Type; what: string } {
    if (callee.name !== "upgrade")
      throw catalogued(
        "E0502",
        "expr.weakNoMethod",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (this.receivers().linked(callee))
      throw unsupported("unsupported.optionalChainsCallingWeakMethods", callee);
    if (e.args.length > 0)
      throw catalogued("E0504", "expr.noArgs", ["upgrade"], e.start, e.end);
    const of = this.typing().rec(t).of;
    const rc = this.ctx.tables().typing.sharedType(of, "Rc");
    return {
      type: this.ctx.tables().typing.unionType([rc, "null"]),
      what: "'upgrade'",
    };
  }

  // `s.f` on a shared value: an interior-mutable field is borrowed where it lives, unlocked,
  // since it changes only through its own methods; any other is copied out under the lock.
  /** @throws {CompileError} */
  sharedField(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    t: SharedType,
  ): Type {
    if (this.receivers().linked(e))
      throw unsupported("unsupported.optionalChainsThroughSharedValues", e);
    const object = this.expecting().bare(e.object);
    const shown = this.receivers().placeText(object);
    if (this.typing().rec(t).which === "Weak")
      throw catalogued("E0502", "expr.weakRead", [shown], e.start, e.end);
    const of = this.typing().rec(t).of;
    const inner = this.ctx.tables().typing.lowerKeepingBrands(of);
    if (isClassType(this.typing(), inner)) this.expecting().cls(inner);
    const kind = kindOf(this.typing(), inner);
    const found =
      typeof inner === "string" || kind === "closure"
        ? undefined
        : this.typing().field(inner, e.name);
    if (found === undefined) {
      const names = this.receivers().memberNames(inner);
      throw catalogued(
        "E0502",
        "expr.noProperty",
        [shownName(e.name), this.typing().show(t), didYouMean(e.name, names)],
        e.start,
        e.end,
      );
    }
    if (isClassType(this.typing(), inner)) {
      const declaring = this.receivers().declaring(inner, e.name);
      this.expecting().visible(found.access, declaring, e.name, {
        start: e.start,
        end: e.end,
      });
    }
    // A Rust value is reached only under the lock, and a read here would copy its handle out.
    let rust: RustClass | undefined = undefined;
    const parts = this.typing().partsOf(found.type);
    for (const u of parts)
      if (rust === undefined) rust = rustClassOf(this.typing(), u);
    if (rust !== undefined) {
      throw catalogued(
        "E1004",
        "expr.sharedRust",
        [e.name, rust.name],
        e.start,
        e.end,
      );
    }
    if (
      this.typing().holdsPart(found.type, (u) => this.typing().disposable(u))
    ) {
      throw catalogued("E0214", "expr.sharedDispose", [e.name], e.start, e.end);
    }
    if (!this.typing().interiorMutable(found.type))
      this.ctx.copiesOut().addId(e.id);
    return found.type;
  }

  // `lock.update(v => ...)`: the callback changes what the lock holds while it is locked, and
  // gives what the callback gives; an RwLock's `read` lends it read-only, beside other readers.
  // A closure can't return a reference, so nothing it gives borrows from the value once the
  // lock is released.
  /** @throws {CompileError} */
  lockCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: InteriorType,
    sharing = false,
    counting = false,
  ): { type: Type; what: string } {
    const method = callee.name;
    const which = this.typing().rec(t).which;
    const trying = method === "tryLock" && !sharing;
    if (
      method !== "update" &&
      !(method === "read" && which === "RwLock") &&
      !trying
    ) {
      throw catalogued(
        "E0502",
        which === "RwLock" ? "expr.rwLockNoMethod" : "expr.lockNoMethod",
        [which, method],
        callee.start,
        callee.end,
      );
    }
    if (this.receivers().linked(callee) && (sharing || counting))
      throw unsupported(
        "unsupported.optionalChainsCallingNamedMethods",
        callee,
        [which],
      );
    if (e.args.length !== 1)
      throw catalogued(
        "E0506",
        "expr.lockCallbackArgs",
        [method],
        e.start,
        e.end,
      );
    const of = this.typing().rec(t).of;
    const kept = this.ctx.tables().typing.lowerKeepingBrands(of);
    const given: Ref<Expr> = e.args[0]!;
    // A function given by name gets the value whole, where a value with interior-mutable parts
    // lends a sharing callback only its fields.
    if (
      given.kind !== "arrow" &&
      sharing &&
      this.typing().interiorMutable(kept)
    ) {
      const shown = this.receivers().placeText(given);
      throw new CompileError(
        "E0304",
        `${counting ? "an Rc's" : "a shared value's"} '${method}' lends its callback only the fields of a value with interior-mutable parts, which '${shown}' would get whole; write the arrow in place, as in '(v) => ${shown}(v.field)'`,
        given.start,
        given.end,
      );
    }
    const made = this.namedFunction(given);
    const callback: Ref<Expr> = made !== undefined ? made : given;
    if (callback.kind !== "arrow")
      throw new CompileError(
        "E0506",
        `'${method}' takes an arrow function written in place, or a function by name`,
        callback.start,
        callback.end,
      );
    const held = this.ctx.tables().typing.refType(kept, method !== "read");
    const signature = this.ctx
      .tables()
      .typing.functionType(["value"], [held], "void");
    this.ctx.tables().typing.lockCallbacks.set(signature, method);
    if (sharing) this.ctx.tables().typing.sharedCallbacks.add(signature);
    if (counting) this.ctx.tables().typing.rcCallbacks.add(signature);
    this.ctx.expect(callback, signature);
    const ran = this.lockCallback(method, held, callback);
    return trying ? this.lockTried(ran.type, callback) : ran;
  }

  // What 'tryLock' gives: null when the lock is held, as Rust's try_lock gives WouldBlock, or else
  // what its callback gave, or for a callback giving nothing, whether it ran.
  /** @throws {CompileError} */
  private lockTried(
    this: Mut<this>,
    returns: Type,
    callback: Ref<Expr>,
  ): { type: Type; what: string } {
    if (returns === "void") return { type: "boolean", what: "'tryLock'" };
    if (returns === "null" || this.typing().isOption(returns))
      throw catalogued(
        "E0504",
        "expr.tryLockNull",
        [this.typing().show(returns)],
        callback.start,
        callback.end,
      );
    return {
      type: this.ctx.tables().typing.unionType([returns, "null"]),
      what: "'tryLock'",
    };
  }

  // A lock's callback, passed a borrow of what the lock holds.
  /** @throws {CompileError} */
  private lockCallback(
    this: Mut<this>,
    method: string,
    held: Type,
    callback: Ref<Expr>,
  ): { type: Type; what: string } {
    const got = this.ctx.value(callback);
    const c = recOf(this.typing(), got);
    if (c === undefined || c.kind !== "closure" || c.params.length > 1)
      throw catalogued(
        "E0506",
        "expr.lockCallbackPasses",
        [method, this.typing().show(held)],
        callback.start,
        callback.end,
      );
    const returns = c.returns;
    if (c.params.length > 0) {
      const written = c.params[0]!;
      if (callback.kind === "arrow" && callback.params.length > 0)
        this.passedExactly(method, held, written, callback.params[0]!, {
          start: callback.start,
          end: callback.end,
        });
      else
        this.passedExactly(method, held, written, undefined, {
          start: callback.start,
          end: callback.end,
        });
    }
    return { type: returns, what: `'${method}'` };
  }

  // `Promise.all`, `race`, `allSettled` and `any`: one future awaiting those in the list at once,
  // in this task. It is awaited where it is made, so the futures' borrows end with the await.
  /** @throws {CompileError} */
  combined(
    this: Mut<this>,
    e: Ref<Call>,
    kind: Combiner,
  ): { type: Type; what: string } {
    const name = `'Promise.${kind}'`;
    if (e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        [`Promise.${kind}`],
        e.start,
        e.end,
      );
    if (!this.ctx.view().awaitedNow.has(e))
      throw catalogued(
        "E0305",
        "expr.combinerAwaited",
        [`${kind}`],
        e.start,
        e.end,
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued(
        "E0305",
        "expr.combinerArray",
        [`${kind}`],
        e.start,
        e.end,
      );
    return this.combinedOf(e, e.args[0]!, kind, name);
  }

  /** @throws {CompileError} */
  private combinedOf(
    this: Mut<this>,
    e: Ref<Call>,
    list: Ref<Expr>,
    kind: Combiner,
    name: string,
  ): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    // An array of `Promise<T>` values gives a `T[]`, or for `race` a `T`.
    if (list.kind !== "array") {
      // Lowered, so one in a generic body keeps what its type parameters stand for.
      const read = this.ctx.value(list);
      const t = this.ctx.tables().typing.lower(read);
      const lr = recOf(this.typing(), t);
      const element =
        lr !== undefined && lr.kind === "array" ? lr.element : undefined;
      const er = recOf(this.typing(), element);
      if (
        er === undefined ||
        er.kind !== "dyn" ||
        this.typing().promiseElement(er.of) === undefined ||
        !isArray(this.typing(), t)
      )
        throw catalogued(
          "E0305",
          "expr.combinerArrayType",
          [`${kind}`, this.typing().show(t)],
          list.start,
          list.end,
        );
      if (this.typing().promiseThrows(element!) !== undefined)
        throw unsupported(
          "unsupported.combinersOverThrowingPromiseArrays",
          list,
          [`${kind}`],
        );
      this.ctx.tables().combinedCalls.addId(e.id);
      // Boxed futures throw nothing, so an `any` over them fails only when the array is empty,
      // with no errors, typed as null.
      const aggregate =
        kind === "any" ? this.aggregateOf("null", e) : undefined;
      const rr = recOf(this.typing(), read);
      const written =
        rr !== undefined && rr.kind === "array" ? rr.element : undefined;
      const given =
        kindOf(this.typing(), written) === "dyn"
          ? this.typing().givenBy(written as DynType)
          : undefined;
      const tables = this.ctx.tables();
      return {
        type: tables.typing.combinedFuture({
          kind,
          futures: [],
          array: t,
          given,
          aggregate,
          at,
        }),
        what: name,
      };
    }
    if (list.elements.length === 0)
      throw catalogued(
        "E0305",
        kind === "race" ? "expr.raceEmpty" : "expr.combinerEmpty",
        [`${kind}`],
        list.start,
        list.end,
      );
    let futures: (FutureType | HandleType | DynType)[] = [];
    for (const x of list.elements) {
      if (x === undefined)
        throw catalogued(
          "E0305",
          "expr.combinerWritten",
          [`${kind}`],
          list.start,
          list.end,
        );
      futures.push(this.combinedPart(x, kind));
    }
    // An `any` fails only when every future can, with all their errors.
    let thrown: Type[] = [];
    let every = true;
    for (const f of futures) {
      const r = this.typing().rec(f);
      const throws = r.kind !== "dyn" ? r.throws : undefined;
      if (throws !== undefined) thrown.push(throws);
      else every = false;
    }
    let aggregate: ClassType | undefined = undefined;
    if (kind === "any" && every) {
      const errors = this.ctx.tables().typing.unionType(thrown);
      aggregate = this.aggregateOf(errors, e);
    }
    const type = this.ctx
      .tables()
      .typing.combinedFuture({ kind, futures, aggregate, at });
    this.ctx.tables().combinedCalls.addId(e.id);
    return { type, what: name };
  }

  // `select([a.receive(), b.receive(), signal])`: a race whose value is `{ index, value }`, the
  // index the winner's position in the list. An AbortSignal there is waited on as a sleep with no
  // end given that signal, so its abort throws its AbortError and it never wins.
  /** @throws {CompileError} */
  select(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const name = "'select'";
    if (!this.ctx.view().awaitedNow.has(e))
      throw new CompileError(
        "E0305",
        `${name} is awaited where it is called, as in 'await select([a.receive(), b.receive()])'`,
        e.start,
        e.end,
      );
    const list: Ref<Expr> | undefined =
      e.args.length === 1 ? e.args[0]! : undefined;
    if (list === undefined || list.kind !== "array")
      throw new CompileError(
        "E0305",
        `${name} takes a list of Promises written in place, as in 'select([a.receive(), b.receive(), signal])'`,
        e.start,
        e.end,
      );
    const signal = this.ctx.tables().typing.blockType("AbortSignal");
    let futures: (FutureType | HandleType | DynType)[] = [];
    let signals: boolean[] = [];
    for (const x of list.elements) {
      if (x === undefined || x.kind === "spread")
        throw new CompileError(
          "E0305",
          `${name} takes each Promise written in the list`,
          list.start,
          list.end,
        );
      const t = this.ctx.value(x);
      const r = recOf(this.typing(), t);
      if (
        t === signal ||
        (r !== undefined && r.kind === "ref" && r.to === signal)
      ) {
        const lent = this.ctx.tables().typing.refType(signal, false);
        const wrong = `${name} takes an 'AbortSignal' to stop waiting early, not '${this.typing().show(t)}'`;
        this.ctx.coerce(x, t, lent, wrong);
        const abort = this.abortError();
        futures.push(
          this.ctx.tables().typing.leafFuture("sleep", "void", abort, true),
        );
        signals.push(true);
        continue;
      }
      futures.push(this.futureIn(x, t, name));
      signals.push(false);
    }
    if (!signals.includes(false))
      throw new CompileError(
        "E0305",
        `${name} needs a Promise to wait for besides an AbortSignal`,
        list.start,
        list.end,
      );
    const type = this.ctx.tables().typing.combinedFuture({
      kind: "select",
      futures,
      signals,
      at: { start: e.start, end: e.end },
    });
    this.ctx.tables().combinedCalls.addId(e.id);
    return { type, what: name };
  }

  // One Promise written in the list `Promise.all` and the others take.
  /** @throws {CompileError} */
  private combinedPart(
    this: Mut<this>,
    x: Ref<Expr>,
    kind: Combiner,
  ): FutureType | HandleType | DynType {
    if (x.kind === "spread")
      throw catalogued(
        "E0305",
        "expr.combinerWritten",
        [`${kind}`],
        x.start,
        x.end,
      );
    if (
      x.kind === "call" &&
      x.callee.kind === "member" &&
      x.callee.object.kind === "ident" &&
      x.callee.object.name === "Promise" &&
      COMBINERS.includes(x.callee.name) &&
      this.ctx.lookup("Promise", undefined) === undefined &&
      !this.ctx.classes().has("Promise")
    ) {
      throw catalogued(
        "E0305",
        "expr.combinerNested",
        [x.callee.name],
        x.start,
        x.end,
      );
    }
    const t = this.ctx.value(x);
    return this.futureIn(x, t, `'Promise.${kind}'`, kind);
  }

  // The future a list's Promise of type `given` is; `kind` names the combiner it is in, if any.
  /** @throws {CompileError} */
  private futureIn(
    this: Mut<this>,
    x: Ref<Expr>,
    given: Type,
    name: string,
    kind: Combiner | undefined = undefined,
  ): FutureType | HandleType | DynType {
    let t = given;
    const p = recOf(this.typing(), t);
    if (p !== undefined && p.kind === "param" && p.concrete !== undefined)
      t = p.concrete;
    const r = recOf(this.typing(), t);
    if (
      r !== undefined &&
      r.kind === "dyn" &&
      this.typing().promiseElement(r.of) !== undefined &&
      isDyn(this.typing(), t)
    )
      return t;
    if (isFutureOrHandle(this.typing(), t)) return t;
    // A `Promise<T>` parameter at its definition gives what its bound describes, as a boxed
    // future would; each instance takes its concrete future above.
    const bound =
      r !== undefined && r.kind === "param"
        ? r.bound
        : r !== undefined && r.kind === "interface"
          ? t
          : undefined;
    if (
      bound !== undefined &&
      kindOf(this.typing(), bound) === "interface" &&
      this.typing().promiseElement(bound) !== undefined
    )
      return this.ctx.tables().typing.dynType(bound as InterfaceType);
    if (kind !== undefined)
      throw catalogued(
        "E0305",
        "expr.combinerPromises",
        [`${kind}`, this.typing().show(t)],
        x.start,
        x.end,
      );
    throw new CompileError(
      "E0305",
      `${name} takes Promises, like an async function's call, not '${this.typing().show(t)}'`,
      x.start,
      x.end,
    );
  }

  // The prelude's `AggregateError<E>` for errors of type `E`.
  /** @throws {CompileError} */
  private aggregateOf(this: Mut<this>, errors: Type, at: Ref<Span>): ClassType {
    const none: TypeNode[] = [];
    const array = this.ctx.tables().typing.arrayType(errors);
    const made = this.ctx.construct("AggregateError", none, [array], at);
    return this.ctx.view().arenas.classOf(made!).type;
  }

  unsent(this: Mut<this>, t: Type): Type | undefined {
    return unsentPart(this.typing(), t);
  }

  // `g.next()` runs a generator to its next `yield`, changing it, so it needs a place. An async
  // generator's gives a future borrowing it, awaited where it is made so the borrow ends there.
  /** @throws {CompileError} */
  generatorCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    generator: Type,
    yields: Type,
    async = false,
  ): { type: Type; what: string } {
    const helpers = Object.keys(GENERATOR_HELPERS);
    if (!async && helpers.includes(callee.name))
      return this.helperCall(e, callee, yields);
    if (!async && callee.name === "return")
      return this.generatorReturn(e, callee, generator, yields);
    if (!async && callee.name === "throw")
      return this.generatorThrow(e, callee, generator, yields);
    if (callee.name !== "next")
      throw catalogued(
        "E0502",
        "expr.generatorNoMethod",
        [
          callee.name,
          didYouMean(
            callee.name,
            async ? ["next"] : ["next", "return", "throw", ...helpers],
          ),
        ],
        callee.start,
        callee.end,
      );
    if (async && !this.ctx.view().awaitedNow.has(e))
      throw catalogued("E0305", "expr.asyncNextAwaited", [], e.start, e.end);
    if (this.receivers().linked(callee) && async)
      throw unsupported(
        "unsupported.optionalChainsCallingAsyncGeneratorNext",
        callee,
      );
    if (this.receivers().linkedRef(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingGeneratorMethodsThroughRef",
        callee,
      );
    const sends = this.typing().generatorSends(generator);
    if (e.args.length > 0 && sends === undefined)
      throw catalogued(
        "E0606",
        "expr.generatorTakesNothing",
        [this.typing().show(yields)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    if (e.args.length > 1)
      throw catalogued(
        "E0606",
        "expr.nextArgs",
        [],
        e.args[1]!.start,
        e.args[1]!.end,
      );
    // Like JavaScript, `next()` with nothing sent is allowed; a `yield` whose value is used panics.
    if (e.args.length > 0 && sends !== undefined) {
      this.ctx.expect(e.args[0]!, sends);
      const t = this.ctx.value(e.args[0]!);
      if (this.typing().holdsRef(t))
        throw unsupported(
          "unsupported.referencesSentIntoGenerators",
          e.args[0]!,
        );
      this.ctx.coerceAs(e.args[0]!, t, sends, "expr.argumentNotAssignable", []);
    }
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held))
      this.ctx.coercions().set(callee.object, generator);
    if (!this.ctx.place(callee.object))
      throw catalogued("E0212", "expr.nextPlace", [], callee.start, callee.end);
    this.ctx.changeable(callee.object, "advance", false);
    const error = this.typing().generatorThrows(generator);
    if (!async && error !== undefined) this.ctx.raise(e, error, "'next'");
    if (!async && this.typing().holdsRef(yields))
      this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
    if (!async)
      return {
        type: this.ctx
          .tables()
          .typing.nextResult(
            yields,
            this.ctx.typing().generatorReturns(generator),
          ),
        what: "'next'",
      };
    const g = recOf(this.typing(), generator);
    const concrete =
      g !== undefined && g.kind === "param" && g.concrete !== undefined
        ? g.concrete
        : generator;
    if (kindOf(this.typing(), concrete) === "generator")
      return {
        type: this.ctx.tables().typing.leafFuture("next", concrete),
        what: "'next'",
      };
    const result = this.ctx.tables().typing.nextResult(yields);
    return {
      type: this.ctx.tables().typing.promiseInterface(result),
      what: "'next'",
    };
  }

  // `g.return()` ends a generator where it stopped, running its `finally` blocks, and gives
  // `{ done: true }`; one that returns a value is given it, as `return(v)`, and gives it back.
  /** @throws {CompileError} */
  private generatorReturn(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    generator: Type,
    yields: Type,
  ): { type: Type; what: string } {
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingGeneratorMethods",
        callee,
      );
    const returns = this.ctx.typing().generatorReturns(generator);
    if (returns === undefined && e.args.length > 0)
      throw catalogued(
        "E0606",
        "expr.generatorReturnNoValue",
        [],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    if (returns !== undefined)
      this.generatorArgument(e, returns, "expr.generatorReturnArg");
    this.generatorChanged(
      callee,
      generator,
      "expr.generatorReturnPlace",
      "end",
    );
    const error = this.ctx.typing().generatorThrows(generator);
    if (error !== undefined) this.ctx.raise(e, error, "'return'");
    return {
      type: this.ctx.tables().typing.nextResult(yields, returns),
      what: "'return'",
    };
  }

  // `g.throw(e)` raises `e` at the `yield` the generator stopped at, so `e` is what its `throws`
  // clause declares; what the generator doesn't catch comes back out of `throw()`.
  /** @throws {CompileError} */
  private generatorThrow(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    generator: Type,
    yields: Type,
  ): { type: Type; what: string } {
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingGeneratorMethods",
        callee,
      );
    const error = this.ctx.typing().generatorThrows(generator);
    if (error === undefined)
      throw catalogued(
        "E0606",
        "expr.generatorThrowsNone",
        [],
        callee.start,
        callee.end,
      );
    this.generatorArgument(e, error, "expr.generatorThrowArg");
    this.generatorChanged(
      callee,
      generator,
      "expr.generatorThrowPlace",
      "advance",
    );
    this.ctx.raise(e, error, "'throw'");
    return {
      type: this.ctx
        .tables()
        .typing.nextResult(
          yields,
          this.ctx.typing().generatorReturns(generator),
        ),
      what: "'throw'",
    };
  }

  // The one argument `return(v)` or `throw(e)` hands the generator, which must fit `type`.
  /** @throws {CompileError} */
  private generatorArgument(
    this: Mut<this>,
    e: Ref<Call>,
    type: Type,
    key: string,
  ): void {
    if (e.args.length !== 1) {
      const start = e.args.length > 1 ? e.args[1]!.start : e.start;
      const end = e.args.length > 1 ? e.args[1]!.end : e.end;
      throw catalogued("E0606", key, [this.typing().show(type)], start, end);
    }
    this.ctx.expect(e.args[0]!, type);
    const t = this.ctx.value(e.args[0]!);
    if (this.typing().holdsRef(t))
      throw unsupported(
        "unsupported.referencesPassedIntoGenerators",
        e.args[0]!,
      );
    this.ctx.coerceAs(e.args[0]!, t, type, "expr.argumentNotAssignable", []);
  }

  // `return()` and `throw()` run the generator, so it is a place this code may change.
  /** @throws {CompileError} */
  private generatorChanged(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    generator: Type,
    key: string,
    how: string,
  ): void {
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.ctx.typing(), held))
      this.ctx.coercions().set(callee.object, generator);
    if (!this.ctx.place(callee.object))
      throw catalogued("E0212", key, [], callee.start, callee.end);
    this.ctx.changeable(callee.object, how, false);
  }

  // The iterator helpers call std's generators and functions over the generator, which they take
  // over. `map`, `filter`, `take`, `drop`, `flatMap`, `zip`, `chunk` and `withIndex` give a
  // generator that pulls from it only when pulled; the rest run it at once. Callbacks get each value and its index, the predicates
  // a borrow of the value.
  /** @throws {CompileError} */
  private helperCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    yields: Type,
  ): { type: Type; what: string } {
    const name = callee.name;
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingGeneratorMethods",
        callee,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.noTypeArgs", [name], e.start, e.end);
    if (isRefType(this.typing(), this.ctx.held().types.get(callee.object)!))
      throw catalogued(
        "E0202",
        "expr.helperBorrowed",
        [name],
        callee.object.start,
        callee.object.end,
      );
    if (
      (name === "toArray" || name === "chunk") &&
      this.typing().holdsMut(yields)
    )
      throw catalogued("E0203", "moves.collectsMut", [], e.start, e.end);
    this.ctx.exprsState.once.add(callee.object.id);
    const counted = name === "take" || name === "drop" || name === "chunk";
    const bare = name === "toArray" || name === "withIndex";
    if (
      bare
        ? e.args.length !== 0
        : name === "reduce"
          ? e.args.length < 1 || e.args.length > 2
          : e.args.length !== 1
    ) {
      const takes = bare
        ? "no arguments"
        : name === "chunk"
          ? "1 argument, a size"
          : counted
            ? "1 argument, a count"
            : name === "zip"
              ? "1 argument, the generator to pair with"
              : name === "reduce"
                ? "a callback and an optional initial value"
                : "1 argument, a callback like 'x => ...'";
      throw new CompileError(
        "E0504",
        `'${name}' takes ${takes}`,
        e.start,
        e.end,
      );
    }
    // `zip` takes the other generator over too, as an argument of std's call.
    if (bare || name === "zip") {
      const args =
        name === "zip"
          ? [cloneExpr(callee.object), cloneExpr(e.args[0]!)]
          : [cloneExpr(callee.object)];
      const helper = this.stdHelper(name, GENERATOR_HELPERS[name]!, args, e);
      const made = this.ctx.tables().rewrites.replace(e, helper);
      return this.receivers().callMade(made);
    }
    if (counted) {
      const sized = name === "chunk";
      const counting = this.stdHelper(
        name,
        sized ? "iter size" : "iter count",
        [cloneExpr(e.args[0]!)],
        e,
      );
      const count = this.panicking(
        counting,
        sized
          ? "'chunk''s size has to be at least 1"
          : `'${name}''s count can't be negative`,
        e,
      );
      const helper = this.stdHelper(
        name,
        GENERATOR_HELPERS[name]!,
        [cloneExpr(callee.object), count],
        e,
      );
      const made = this.ctx.tables().rewrites.replace(e, helper);
      return this.receivers().callMade(made);
    }
    // A declared function given by name becomes an arrow calling it, as for array methods.
    const made = this.namedFunction(e.args[0]!);
    if (made !== undefined) return this.helperNamed(e, callee, yields, made);
    return this.helperNamed(e, callee, yields, e.args[0]!);
  }

  // A call of one of std's helpers, shown as the method `name` in messages.
  stdHelper(
    this: Mut<this>,
    name: string,
    helperName: string,
    args: Expr[],
    at: Ref<Span>,
  ): Expr {
    const id = nextId(this.ctx.tables().ids);
    return {
      id,
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: helperName,
        start: at.start,
        end: at.end,
      },
      args,
      typeArgs: [],
      optional: false,
      shown: name,
      start: at.start,
      end: at.end,
    };
  }

  // A count or a fold that can't give a value panics at the call, with JavaScript's reason.
  private panicking(
    this: Mut<this>,
    expr: Expr,
    reason: string,
    at: Ref<Span>,
  ): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "nonNull",
      expr,
      redundant: false,
      reason,
      start: at.start,
      end: at.end,
    };
  }

  /** @throws {CompileError} */
  private helperNamed(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    yields: Type,
    callback: Ref<Expr>,
  ): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce";
    const lent = PREDICATES.has(name);
    const each = lent
      ? this.ctx.tables().typing.refType(yields, false)
      : yields;
    const demandedAcc =
      reducing && e.args.length > 1
        ? this.ctx.reduceDemand(e.args[1]!)
        : undefined;
    if (demandedAcc !== undefined) this.ctx.expect(e.args[1]!, demandedAcc);
    const init = e.args.length > 1 ? this.ctx.value(e.args[1]!) : undefined;
    const reduceInitId =
      reducing &&
      e.args.length > 1 &&
      demandedAcc === undefined &&
      init === "i64" &&
      isFloat(yields) &&
      this.ctx.literalOnly(e.args[1]!, true) &&
      (callback.kind !== "arrow" ||
        callback.params.length === 0 ||
        callback.params[0]!.type === undefined)
        ? e.args[1]!.id
        : undefined;
    const acc = !reducing
      ? undefined
      : init !== undefined
        ? this.typing().widenLet(init)
        : yields;
    if (e.args.length > 1) this.ctx.exprsState.once.add(e.args[1]!.id);
    const params: Type[] =
      acc !== undefined ? [acc, each, "i64"] : [each, "i64"];
    if (callback.kind === "arrow" && callback.params.length > params.length) {
      throw catalogued(
        "E0506",
        acc !== undefined ? "expr.helperPassesAcc" : "expr.helperPasses",
        [name],
        callback.params[params.length]!.start,
        callback.params[params.length]!.end,
      );
    }
    // std calls the callback with every argument, so an arrow leaving some out takes them under
    // names no program can write.
    if (callback.kind === "arrow" && callback.params.length < params.length) {
      const names =
        acc !== undefined
          ? ["accumulator", "value", "index"]
          : ["value", "index"];
      const at = { start: callback.start, end: callback.start };
      let all: Param[] = [];
      for (const p of callback.params) all.push(cloneParam(p));
      for (let i = callback.params.length; i < params.length; i++) {
        const id = nextId(this.ctx.tables().ids);
        all.push({
          id,
          pattern: {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: `_ ${names[i]!}`,
            start: at.start,
            end: at.end,
          },
          type: undefined,
          optional: false,
          rest: false,
          default: undefined,
          modifiers: [],
          decorators: [],
          comptime: false,
          start: at.start,
          end: at.end,
        });
      }
      const widened = this.ctx
        .tables()
        .rewrites.replace(callback, { ...callback, params: all });
      return this.helperWith(
        e,
        callee,
        yields,
        widened,
        params,
        acc,
        reduceInitId,
      );
    }
    return this.helperWith(
      e,
      callee,
      yields,
      callback,
      params,
      acc,
      reduceInitId,
    );
  }

  /** @throws {CompileError} */
  private helperWith(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    yields: Type,
    callback: Ref<Expr>,
    params: Ref<Type[]>,
    acc: Type | undefined,
    reduceInitId: usize | undefined,
  ): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce";
    const lent = PREDICATES.has(name);
    const names =
      acc !== undefined
        ? ["accumulator", "value", "index"]
        : ["value", "index"];
    // std lends a predicate even a value that copies; a function taking the copy reads it there.
    if (
      callback.kind === "arrow" &&
      lent &&
      this.typing().isCopy(yields) &&
      callback.params.length > 0 &&
      this.ctx.view().presetParams.get(callback.params[0]!) === yields
    )
      this.ctx.tables().presetParams.delete(callback.params[0]!);
    const signature = this.ctx
      .tables()
      .typing.functionType(names, params.slice(), "void");
    this.ctx.expect(callback, signature);
    const prevReduce =
      reduceInitId !== undefined
        ? this.ctx.tables().typing.reduceCallbacks.get(signature)
        : undefined;
    if (reduceInitId !== undefined)
      this.ctx.tables().typing.reduceCallbacks.set(signature, reduceInitId);
    let called: Type = "void";
    try {
      called = this.ctx.value(callback);
    } finally {
      if (reduceInitId !== undefined) {
        if (prevReduce !== undefined)
          this.ctx.tables().typing.reduceCallbacks.set(signature, prevReduce);
        else this.ctx.tables().typing.reduceCallbacks.delete(signature);
      }
    }
    const c = recOf(this.typing(), called);
    this.ctx.exprsState.once.add(callback.id);
    if (c?.kind !== "closure")
      throw catalogued(
        "E0506",
        "expr.helperCallbackKind",
        [name],
        callback.start,
        callback.end,
      );
    for (let i: usize = 0; i < c.params.length; i++) {
      if (callback.kind === "arrow" && i < callback.params.length)
        this.passedExactly(
          name,
          params[i]!,
          c.params[i]!,
          callback.params[i]!,
          { start: callback.start, end: callback.end },
          i + 1 !== params.length,
        );
      else
        this.passedExactly(
          name,
          params[i]!,
          c.params[i]!,
          undefined,
          { start: callback.start, end: callback.end },
          i + 1 !== params.length,
        );
    }
    this.runsOften(called as ClosureType, name, "its callback once per value", {
      start: callback.start,
      end: callback.end,
    });
    const gives = c.returns;
    if (lent && !this.ctx.tables().typing.fits(gives, "boolean")) {
      throw catalogued(
        "E0506",
        "expr.helperPredicate",
        [name, this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    }
    if (acc !== undefined && !this.ctx.tables().typing.fits(gives, acc)) {
      if (
        reduceInitId !== undefined &&
        isFloat(gives) &&
        this.ctx.demandReduce(reduceInitId, gives)
      )
        return { type: gives, what: `'${name}'` };
      throw catalogued(
        "E0506",
        "expr.helperAccumulator",
        [name, this.typing().show(acc), this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    }
    if (
      name === "map" &&
      ((gives === "void" && !voidStands(this.ctx)) ||
        this.typing().holdsRef(gives))
    )
      throw catalogued(
        "E0506",
        "expr.mapCallbackValue",
        [this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    let target = GENERATOR_HELPERS[name]!;
    if (name === "flatMap") {
      const lowered = this.ctx.tables().typing.lower(gives);
      if (this.typing().yieldsOf(lowered) !== undefined)
        target = "iter flat map generator";
      else if (!isArray(this.typing(), lowered))
        throw catalogued(
          "E0506",
          "expr.flatMapCallback",
          [this.typing().show(gives)],
          callback.start,
          callback.end,
        );
      else
        this.receivers().clonable(
          this.typing().rec(lowered as ArrayType).element,
          { start: callback.start, end: callback.end },
          "flatMap",
        );
    }
    const at = { start: e.start, end: e.end };
    if (reducing && e.args.length < 2) {
      // std gives the fold in a one-element tuple, or nothing when the generator was empty.
      const first = this.stdHelper(
        name,
        "iter reduce first",
        [cloneExpr(callee.object), cloneExpr(callback)],
        e,
      );
      const folded = this.panicking(
        first,
        "reduce of empty generator with no initial value",
        e,
      );
      const index: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "int",
        value: 0n,
        start: at.start,
        end: at.end,
      };
      const tables = this.ctx.tables();
      const read = tables.rewrites.replace(e, {
        id: 0,
        kind: "index",
        object: folded,
        index,
        optional: false,
        start: at.start,
        end: at.end,
      });
      return { type: this.ctx.typeOf(read), what: "'reduce'" };
    }
    const args: Expr[] =
      e.args.length > 1
        ? [cloneExpr(callee.object), cloneExpr(callback), cloneExpr(e.args[1]!)]
        : [cloneExpr(callee.object), cloneExpr(callback)];
    const helper = this.stdHelper(name, target, args, e);
    const made = this.ctx.tables().rewrites.replace(e, helper);
    return this.receivers().callMade(made);
  }

  /** @throws {CompileError} */
  callableCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Expr>,
    t: DynType,
  ): { type: Type; what: string } {
    const arg10396_1 = this.typing().rec(t).of;
    const fn = this.typing().callableOf.get(arg10396_1)!;
    const actual = this.ctx.tables().rewrites.rewritten(callee) ?? callee;
    // A field holding it is read as any field is.
    if (!this.ctx.held().types.has(actual)) this.ctx.value(actual);
    // Read by a link of an optional chain, it is an Option, called only where it holds one.
    if (
      actual.kind === "member" &&
      this.receivers().linked(actual) &&
      this.ctx.held().optionalCallables?.has(e) !== true
    )
      this.ctx.coercions().set(actual, t);
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.storedFunctionTypeArgs",
        [],
        e.start,
        e.end,
      );
    if (this.typing().rec(fn).rest === true) {
      const packed = this.expecting().packRestOf(
        e,
        this.typing().rec(fn).params.length,
      );
      if (packed !== undefined && packed.kind === "call") {
        const opt = this.ctx.held().optionalCallables?.get(e);
        if (opt !== undefined)
          this.ctx.instance().optionalCallables?.setId(packed.id, opt);
        return this.callableCall(packed, packed.callee, t);
      }
    }
    const count = this.typing().rec(fn).params.length;
    const least =
      this.typing().rec(t).least ??
      leastArgs(this.typing().rec(fn).names, count);
    if (e.args.length < count && e.args.length >= least) {
      const filled = this.expecting().fillNulls(e, count);
      if (filled !== undefined && filled.kind === "call") {
        const opt = this.ctx.held().optionalCallables?.get(e);
        if (opt !== undefined)
          this.ctx.instance().optionalCallables?.setId(filled.id, opt);
        return this.callableCall(filled, filled.callee, t);
      }
    }
    if (e.args.length !== count)
      throw catalogued(
        "E0501",
        this.typing().rec(fn).params.length === 1
          ? "expr.expectedOneArg"
          : "expr.expectedArgs",
        [`${this.typing().rec(fn).params.length}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    for (let i: usize = 0; i < e.args.length; i++) {
      const want = this.typing().rec(fn).params[i]!;
      this.ctx.expect(e.args[i]!, want);
      const given = this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(
        e.args[i]!,
        given,
        want,
        "expr.argumentNotAssignable",
        [],
      );
    }
    if (this.typing().holdsRef(this.typing().rec(fn).returns))
      this.expecting().borrowsAt(e, [cloneExpr(actual)]);
    const tables = this.ctx.tables();
    tables.dynCalls.setId(e.id, {
      index: 0,
      mutable: false,
      owned: false,
      callable: cloneExpr(actual),
    });
    const thrown = this.typing().rec(fn).throws;
    if (thrown !== undefined)
      this.ctx.raise(
        e,
        thrown,
        callee.kind === "ident" || callee.kind === "member"
          ? `'${callee.name}'`
          : "this function",
      );
    // One returning a Promise gives its future boxed, owning what it holds.
    const stored = this.ctx
      .tables()
      .typing.stored(this.typing().rec(fn).returns);
    return {
      type: this.ctx.tables().typing.unfolded(stored),
      what: "this function",
    };
  }
}

// Whether a written type names any of these type parameters.
function namesAny(t: Ref<TypeNode>, names: Ref<Set<string>>): boolean {
  let hits = new Set<string>();
  walk({ of: "typeNode", node: t }, (n) => {
    if (n.of === "typeNode" && n.node.kind === "ref" && names.has(n.node.name))
      hits.add(n.node.name);
  });
  return hits.size > 0;
}

// Extracts a string literal property value from an object literal expression.
function objectStringProp(obj: Ref<Expr>, key: string): string | undefined {
  if (obj.kind !== "object") return undefined;
  for (const p of obj.props) {
    if (
      p.kind === "property" &&
      typeof p.key === "string" &&
      p.key === key &&
      p.value.kind === "string"
    )
      return p.value.value;
  }
  return undefined;
}
