import { armReturns } from "./flow.fsh";
import { rustClassOf } from "./rust.fsh";
import { soaElementClass } from "./soa.fsh";
import { shownName } from "./classes.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import { binaryType, operandSpan } from "./operators.fsh";
import type { Expr, ObjectProp, PropertyName, TypeNode } from "./parser.fsh";
import { made } from "./match.fsh";
import { fields } from "./resolve.fsh";
import {
  MAP_METHODS,
  SET_METHODS,
  tupleElements,
  tupleTail,
  isFloat,
  isInteger,
  isNumeric,
  range,
  type DynType,
  type BlockType,
  type SharedType,
  isTypedName,
  typedSize,
  type Typing,
  type HandleType,
} from "./typing.fsh";
import type {
  ArrayType,
  UnionType,
  ClassType,
  Field,
  InterfaceType,
  ObjectType,
  Type,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { unknownKey } from "./keys.fsh";
import { holdsNull } from "./defaults.fsh";
import {
  NEW_TARGET,
  bodyOf,
  type Arenas,
  type InstanceId,
  type Local,
  type LocalId,
} from "./arenas.fsh";
import {
  declareAs,
  holdsArgument,
  literalShape,
  numberMembers,
  unionField,
} from "./unions.fsh";
import { forEachChild, nextId, NodeMap, type AnyNode } from "./nodes.fsh";
import { cloneExpr, cloneJsName, cloneTypeNode } from "./rebuild.fsh";
import { typedNamed } from "./typing.fsh";
import {
  ARRAY_METHODS,
  type Context,
  MATH_CONSTANTS,
  NUMBER_CONSTANTS,
  NUMBER_PREDICATES,
  TYPED_MEMBERS,
  assignedWith,
  actsOnPlace,
  computesKeys,
  enumText,
  genericIn,
  holdsWrapper,
  indexText,
  integerNamed,
  isArray,
  isDyn,
  isFixed,
  isObjectType,
  isRefType,
  isText,
  joinable,
  kindOf,
  literalKey,
  membersOf,
  numberConstant,
  paramBound,
  placeName,
  propertyKey,
  pathIds,
  recOf,
  stringLike,
  stringMethods,
  unnarrowed,
  voidStands,
  wrapsPlace,
  writtenEmpty,
} from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { Calls } from "./calls.fsh";
import { Coercion } from "./coercion.fsh";
import { Library } from "./library.fsh";

// What checking has recorded of an expression that converting it changes.
type Noted = {
  type: Type | undefined;
  coercion: Type | undefined;
  boxed: boolean;
  narrowed: Type | undefined;
  fitted: boolean;
};

// Notes what is recorded of each expression at or below `n`. A function's body is left out, as it is
// never converted with the function.
function noteBelow<C extends Context>(
  ctx: Ref<C>,
  n: AnyNode,
  kept: Mut<Map<usize, Noted>>,
): void {
  if (n.of !== "expr") {
    forEachChild(n, (c) => noteBelow(ctx, c, kept));
    return;
  }
  const now = ctx.view().rewrites.rewritten(n.node);
  const e: Ref<Expr> = now !== undefined ? now : n.node;
  const held = ctx.held();
  kept.set(e.id, {
    type: held.types.get(e),
    coercion: held.coercions.get(e),
    boxed: held.boxedMembers?.has(e) === true,
    narrowed: held.narrowedFields?.get(e),
    fitted: ctx.exprsState.fitted.has(e.id),
  });
  if (e.kind !== "arrow" && e.kind !== "function")
    forEachChild({ of: "expr", node: e }, (c) => noteBelow(ctx, c, kept));
}

// Records again what `noteBelow` noted of each expression at or below `n`.
function restoreBelow<C extends Context>(
  ctx: Mut<C>,
  n: AnyNode,
  kept: Ref<Map<usize, Noted>>,
): void {
  if (n.of !== "expr") {
    forEachChild(n, (c) => restoreBelow(ctx, c, kept));
    return;
  }
  const now = ctx.view().rewrites.rewritten(n.node);
  const e: Ref<Expr> = now !== undefined ? now : n.node;
  const was = kept.get(e.id);
  if (was !== undefined) {
    if (was.type !== undefined) ctx.types().set(e, was.type);
    else ctx.types().delete(e);
    if (was.coercion !== undefined) ctx.coercions().set(e, was.coercion);
    else ctx.coercions().delete(e);
    if (!was.boxed) ctx.instance().boxedMembers?.delete(e);
    if (was.narrowed !== undefined)
      ctx.instance().narrowedFields?.setId(e.id, was.narrowed);
    if (!was.fitted) ctx.exprsState.fitted.delete(e.id);
  }
  if (e.kind !== "arrow" && e.kind !== "function")
    forEachChild({ of: "expr", node: e }, (c) => restoreBelow(ctx, c, kept));
}

// Forgets the Dyns stored in since the instance had `count` of them, which a conversion that failed
// never made.
function restoreStores<C extends Context>(ctx: Mut<C>, count: usize): void {
  let told = ctx.told();
  for (const key of [...told.stores.keys()].slice(count as i64))
    told.stores.delete(key);
}

// A compound assignment's right side, as an error writes it out in full.
function operandText(e: Ref<Expr>): string {
  if (e.kind === "string") return JSON.stringify(e.value);
  return e.kind === "float" ? String(e.value) : indexText(e);
}

// Operations on values: arguments, member and element reads, assignments, `?:`, binary
// operators, equality, string joining and power.
export class Operations<C extends Context> {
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

  calls(this: Mut<this>): Calls<C> {
    return new Calls(this.ctx);
  }

  coercion(this: Mut<this>): Coercion<C> {
    return new Coercion(this.ctx);
  }

  library(this: Mut<this>): Library<C> {
    return new Library(this.ctx);
  }

  // An argument to an inferred reference: lent where it fits as it is, and otherwise judged as
  // the owned parameter judged it, which either refuses it with its own message or converts it,
  // here into the copy the reference reads.
  /** @throws {CompileError} */
  lendInferred(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    written: Type,
  ): void {
    try {
      this.calls().coerceArg(a, type, to, written);
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
      this.calls().coerceArg(a, type, written, written);
      const now = this.ctx.tables().rewrites.rewritten(a);
      this.ctx.coercions().set(now !== undefined ? now : a, to);
      return;
    }
    // A literal that fits a reference as it is still names only what the parameter has.
    this.ctx.excess(a, written);
  }

  /** @throws {CompileError} */
  valueKeyed(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "object" && (computesKeys(e) || this.ctx.writesOut(e))) {
      const keyed = this.ctx.keyed(e);
      return this.valueNow(keyed);
    }
    if (e.kind === "as" || e.kind === "satisfies") return this.wrapped(e);
    if (this.ctx.tables().unwrapped.has(e.id) && this.ctx.checksWritten()) {
      const written = cloneExpr(this.ctx.tables().unwrapped.get(e.id)!);
      const back = this.ctx.tables().rewrites.replaceAt(e.id, written);
      return this.wrapped(back);
    }
    const bare = this.unwrapped(e);
    return bare !== undefined ? this.valueNow(bare) : this.valueNow(e);
  }

  // The value of an `as` or a `satisfies`. One that gives the place it wraps as it is is taken
  // off, so every stage takes what is done through it as done to the place itself. A generic
  // body's are taken off as it is written, so every instance agrees.
  /** @throws {CompileError} */
  private wrapped(this: Mut<this>, e: Ref<Expr>): Type {
    const type = this.valueNow(e);
    if (e.kind !== "as" && e.kind !== "satisfies") return type;
    if (!wrapsPlace(e) || !this.givesPlace(e, e.expr)) return type;
    if (!this.ctx.checksWritten()) return type;
    // An instance may hold a value with a disposer there, which a field is copied out of through
    // the wrapper and can't be moved out of without it.
    if (
      !this.ctx.tables().placesActedOn.has(e.id) &&
      this.belowParam(pathIds(e.expr))
    )
      return type;
    this.ctx.tables().unwrapped.set(e.id, cloneExpr(e));
    const place = this.ctx.tables().rewrites.current(cloneExpr(e.expr));
    const now = this.ctx.tables().rewrites.replaceAt(e.id, place);
    return this.valueNow(now);
  }

  // Whether a wrapper gives its operand with nothing converted, loaded or checked. A field read
  // through a type parameter's bound has the bound's type, so this holds in every instance too.
  private givesPlace(
    this: Mut<this>,
    e: Ref<Expr>,
    operand: Ref<Expr>,
  ): boolean {
    const tables = this.ctx.tables();
    if (tables.numericAs.has(e)) return false;
    if (this.ctx.held().refinedAs?.has(e) === true) return false;
    const from = this.ctx.held().types.get(operand);
    const to = this.ctx.held().types.get(e);
    if (from === undefined || to === undefined) return false;
    const met = this.ctx.held().coercions.get(operand);
    if (met !== undefined && met !== from) return false;
    return this.typing().unfold(from) === this.typing().unfold(to);
  }

  // Whether a place is a type parameter's value or is read out of one, through no reference, which
  // nothing is moved out of.
  private belowParam(this: Mut<this>, path: usize[]): boolean {
    let below = false;
    for (const id of path) {
      const type = this.ctx.held().types.getById(id);
      const r = type !== undefined ? recOf(this.typing(), type) : undefined;
      if (r?.kind === "ref") return false;
      if (r?.kind === "param") below = true;
    }
    return below;
  }

  // A read, call or change with the wrappers on its path that give what they wrap taken off, or
  // nothing when it has none.
  /** @throws {CompileError} */
  private unwrapped(this: Mut<this>, e: Ref<Expr>): Expr | undefined {
    if (e.kind === "member") {
      const object = this.unwrappedPart(e.object);
      if (object === undefined) return undefined;
      return this.ctx.tables().rewrites.replace(e, { ...e, object });
    }
    if (e.kind === "index") {
      const object = this.unwrappedPart(e.object);
      if (object === undefined) return undefined;
      return this.ctx.tables().rewrites.replace(e, { ...e, object });
    }
    if (e.kind === "nonNull") {
      const expr = this.unwrappedPart(e.expr);
      if (expr === undefined) return undefined;
      return this.ctx.tables().rewrites.replace(e, { ...e, expr });
    }
    if (e.kind === "call") {
      actsOnPlace(this.ctx.tables(), e.callee);
      const callee = this.unwrappedPart(e.callee);
      if (callee === undefined) return undefined;
      return this.ctx.tables().rewrites.replace(e, { ...e, callee });
    }
    if (e.kind === "assign") {
      actsOnPlace(this.ctx.tables(), e.target);
      const target = this.unwrappedPart(e.target);
      if (target === undefined) return undefined;
      return this.ctx.tables().rewrites.replace(e, { ...e, target });
    }
    if (e.kind === "update") {
      actsOnPlace(this.ctx.tables(), e.operand);
      const operand = this.unwrappedPart(e.operand);
      if (operand === undefined) return undefined;
      return this.ctx.tables().rewrites.replace(e, { ...e, operand });
    }
    return undefined;
  }

  /** @throws {CompileError} */
  private unwrappedPart(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    // One an earlier check took off may convert now, as on a loop counter made `usize` since.
    const again =
      this.ctx.tables().unwrapped.size > 0 &&
      this.ctx.checksWritten() &&
      pathIds(given).some((id) => this.ctx.tables().unwrapped.has(id));
    if (!again && !holdsWrapper(given)) return undefined;
    const now = this.ctx.tables().rewrites.current(cloneExpr(given));
    if (
      now.kind !== "as" &&
      now.kind !== "satisfies" &&
      !(again && this.ctx.tables().unwrapped.has(now.id))
    )
      return this.unwrapped(now);
    this.ctx.value(now);
    const after = this.ctx.tables().rewrites.current(now);
    return after.kind === "as" || after.kind === "satisfies"
      ? undefined
      : after;
  }

  /** @throws {CompileError} */
  private valueNow(this: Mut<this>, e: Ref<Expr>): Type {
    if (this.ctx.exprsState.once.delete(e.id))
      return this.ctx.held().types.get(e)!;
    // A `?:` skips `typeOf`, whose frame is large, so a long chain of them, which recurses here
    // per arm, uses little stack.
    const type =
      e.kind === "conditional"
        ? this.ctx.conditionalValue(e)
        : this.ctx.typeOf(e);
    // An abstract class's code sees `this` as the abstract class, which exists only embedded in
    // a subclass, so a value of that type, such as `this.clone()`, can't be made there.
    const owner = this.ctx.st.owner;
    if (
      owner !== undefined &&
      type === owner &&
      recOf(this.typing(), owner)?.abstract !== undefined &&
      e.kind !== "this" &&
      e.kind !== "super"
    ) {
      throw catalogued(
        "E0701",
        "expr.abstractValue",
        [this.typing().rec(owner).name],
        e.start,
        e.end,
      );
    }
    this.ctx.types().set(e, type);
    return type;
  }

  // The name a property's computed key gives, or nothing for a key written as a name.
  /** @throws {CompileError} */
  computedKey(this: Mut<this>, p: Ref<ObjectProp>): string | undefined {
    if (p.kind === "shorthand" || p.kind === "spread") return undefined;
    return this.knownPropKey(p.key);
  }

  /** @throws {CompileError} */
  private knownPropKey(
    this: Mut<this>,
    key: Ref<PropertyName>,
  ): string | undefined {
    return typeof key === "string" ? undefined : this.ctx.knownKey(key);
  }

  /** @throws {CompileError} */
  keyLeaf(this: Mut<this>, leaf: Ref<Expr>): string {
    const given = this.ctx.value(leaf);
    // A type parameter an instance bound to a literal, as `K extends keyof T` is, names its key.
    const bound = recOf(this.typing(), given);
    const t =
      bound?.kind === "param" && bound.concrete !== undefined
        ? bound.concrete
        : given;
    const r = recOf(this.typing(), t);
    if (r?.kind === "literal") return literalKey(r.value);
    // A const holding a number is typed by its number type, so its name comes from its value.
    const local =
      leaf.kind === "ident" ? this.ctx.lookup(leaf.name, undefined) : undefined;
    const number =
      local !== undefined ? this.ctx.view().numberKeys.get(local) : undefined;
    if (number !== undefined) return number;
    const sym =
      local !== undefined ? this.ctx.view().symbolKeys.get(local) : undefined;
    if (sym !== undefined) return sym;
    if (
      leaf.kind === "ident" &&
      local === undefined &&
      isNumeric(t) &&
      this.ctx.tables().topKeys !== undefined
    )
      return this.ctx.tables().topKeys!.read(leaf);
    if (
      leaf.kind === "ident" &&
      local === undefined &&
      t === "symbol" &&
      this.ctx.tables().topKeys !== undefined
    )
      return this.ctx.tables().topKeys!.read(leaf);
    if (t === "symbol") throw unknownKey(leaf, "keys.dynamicSymbol", []);
    throw unknownKey(leaf, "keys.ofType", [this.typing().show(t)]);
  }

  /** @throws {CompileError} */
  identType(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>): Type {
    // A nested function used as a value is a closure made here, from what it uses as it is
    // here, which it borrows from here on.
    const nested = this.calls().nestedFunction(e.name);
    if (nested !== undefined) {
      this.calls().nestedEnv(e, nested, e);
      return this.ctx.view().arenas.localOf(nested).type;
    }
    const localId = this.ctx.lookup(e.name, { ...e });
    const generic =
      localId === undefined
        ? undefined
        : this.ctx.view().arenas.localOf(localId).generic;
    // A generic arrow a const holds, as a value, is the function it was lifted to.
    if (generic !== undefined) {
      const name = this.ctx.view().arenas.bodyOf(generic).name;
      const tables = this.ctx.tables();
      const lifted = tables.rewrites.replace(e, {
        id: e.id,
        kind: "ident",
        name,
        start: e.start,
        end: e.end,
      });
      return this.ctx.typeOf(lifted);
    }
    if (localId === undefined) return this.unboundType(e);
    if (!this.ctx.reachable(localId)) {
      throw catalogued(
        "E0403",
        "expr.switchCaseDeclaration",
        [e.name],
        e.start,
        e.end,
      );
    }
    if (this.ctx.tables().session.plain === true)
      this.ctx.locals().setId(e.id, localId);
    else this.ctx.locals().set(cloneExpr(e), localId);
    const writing =
      this.ctx.exprsState.writing === e.id &&
      this.ctx.exprsState.updating !== e.id;
    if (
      !writing &&
      this.ctx.view().arenas.localOf(localId).type === "never" &&
      this.ctx.untyped(e)?.waiting === true
    )
      throw new CompileError(
        "E0406",
        `'${e.name}' is read before its first assignment, which gives it its type; assign it first, or declare it with a type, like 'let ${e.name}: string'`,
        e.start,
        e.end,
      );
    const type = this.ctx.view().arenas.localOf(localId).type;
    const param = this.ctx.view().arenas.localOf(localId).param;
    const lr = recOf(this.typing(), type);
    const held = lr !== undefined && lr.kind === "ref" ? lr.to : type;
    if (
      this.ctx.st.sharing &&
      param &&
      !this.ctx.exprsState.objects.has(e.id) &&
      this.typing().interiorMutable(held)
    ) {
      throw catalogued(
        "E0304",
        this.ctx.st.counting
          ? "expr.rcUpdateFields"
          : "expr.sharedUpdateFields",
        [e.name],
        e.start,
        e.end,
      );
    }
    const read = this.ctx.exprsState.asDeclared.has(e.id)
      ? undefined
      : this.ctx.narrowed(localId);
    if (read !== undefined) {
      this.ctx.narrowRead(localId, e);
      this.ctx.numberRead(localId, e.id, read);
    }
    // A JsValue narrowed by `typeof` to one kind of value is read out of JS, as a new value
    // each time; one narrowed to several stays a JsValue.
    const js = this.typing().jsRead(type, read);
    if (js === "one") this.ctx.copiesOut().addId(e.id);
    if (js === "several") return this.coercion().stillJs(type);
    // An array narrowed by `every` to a narrower element type is materialized as a new array of
    // those elements on each read, since its stored layout keeps the wider element type.
    if (read !== undefined) {
      const heldRec = recOf(this.typing(), held);
      const readRec = recOf(this.typing(), read);
      if (heldRec?.kind === "array" && readRec?.kind === "array") {
        const heldElem = this.ctx.tables().typing.lower(heldRec.element);
        const readElem = this.ctx.tables().typing.lower(readRec.element);
        if (heldElem !== readElem) this.ctx.copiesOut().addId(e.id);
      }
    }
    return read !== undefined ? read : type;
  }

  // A C global read or written, inside `unsafe`: a number, a boolean or a raw pointer, which C
  // code may change at any time.
  /** @throws {CompileError} */
  cGlobal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type {
    const declared = this.ctx.tables().cGlobals.get(e.name)!;
    const node = cloneTypeNode(declared.type);
    const mutable = declared.mutable;
    if (writing && !mutable)
      throw catalogued("E0207", "expr.cGlobalConst", [e.name], e.start, e.end);
    this.expecting().needsUnsafe(
      `${writing ? "writing" : "reading"} the C global '${e.name}'`,
      { start: e.start, end: e.end },
      "C code may change it at any time",
    );
    const type = this.ctx.resolveType(node);
    if (
      !isNumeric(type) &&
      type !== "boolean" &&
      kindOf(this.ctx.typing(), type) !== "pointer"
    )
      throw catalogued(
        "E1002",
        "expr.cGlobalType",
        [e.name, this.ctx.typing().show(type)],
        node.start,
        node.end,
      );
    this.ctx.tables().cGlobalUses.addId(e.id);
    this.ctx.types().set(e, type);
    return type;
  }

  // A `@threadLocal let` global read, written, or addressed inside `unsafe`.
  /** @throws {CompileError} */
  threadLocal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type {
    const info = this.ctx.tables().threadLocals.get(e.name)!;
    this.expecting().needsUnsafe(
      `${writing ? "writing" : "reading"} the '@threadLocal' variable '${e.name}'`,
      { start: e.start, end: e.end },
      "a thread-local static is mutable global state per thread",
    );
    const body = info.body;
    const instance = this.ctx.instanceOf(body, undefined);
    const raw = this.ctx.returnOf(instance, e);
    const hasWrittenType =
      this.ctx.view().arenas.bodyOf(body).returnType !== undefined;
    const type = hasWrittenType ? raw : this.typing().widenLet(raw);
    let entry = this.ctx.tables().threadLocals.get(e.name)!;
    entry.instance = instance;
    entry.type = type;
    this.ctx.tables().threadLocals.set(e.name, entry);
    this.ctx.tables().threadLocalUses.addId(e.id);
    this.ctx.types().set(e, type);
    return type;
  }

  // A name no local binds: `undefined`, a package's const, a top-level const or function, or
  // nothing it can read.
  /** @throws {CompileError} */
  private unboundType(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
  ): Type {
    if (e.name === "undefined") return "null";
    if (this.ctx.tables().cGlobals.has(e.name)) return this.cGlobal(e, false);
    if (this.ctx.tables().threadLocals.has(e.name))
      return this.threadLocal(e, false);
    // A package's const, read from JS.
    const jsConst = this.ctx
      .view()
      .arenas.bodyOf(this.ctx.byName().get(e.name));
    if (
      jsConst !== undefined &&
      jsConst.js !== undefined &&
      jsConst.js.const === true
    ) {
      const node = cloneTypeNode(jsConst.returnType!);
      const js = cloneJsName(jsConst.js);
      const written = this.ctx.resolveType(node);
      const type = this.ctx.tables().typing.jsView(written);
      if (this.typing().jsConverts(type))
        this.ctx.tables().jsExports.setId(e.id, js);
      else this.ctx.tables().jsUses.push(cloneExpr(e));
      return type;
    }
    // A lazy const: its value, made by the first read while the program runs, read where it
    // lives through a reference, or copied when it is a copy type.
    const lazily = this.ctx
      .view()
      .arenas.bodyOf(this.ctx.byName().get(`lazy ${e.name}`))?.bodyId;
    if (lazily !== undefined) {
      const instance = this.ctx.instanceOf(lazily, undefined);
      this.ctx.calls().set(e, instance);
      const type = this.ctx.returnOf(instance, e);
      if (this.ctx.tables().arenas.instanceOf(instance).throws !== undefined)
        throw catalogued(
          "E0801",
          "expr.throwingInitializer",
          [e.name],
          e.start,
          e.end,
        );
      return this.ctx.typing().isCopy(type)
        ? type
        : this.ctx.tables().typing.refType(type, false);
    }
    // A top-level const: its value, computed while compiling. An aggregate is read where it
    // lives, through a reference, as a const can't change.
    const constant = this.ctx
      .view()
      .arenas.bodyOf(this.ctx.byName().get(`const ${e.name}`));
    if (constant !== undefined) {
      const instance = this.ctx.instanceOf(constant.bodyId, undefined);
      this.ctx.calls().set(e, instance);
      const type = this.ctx.returnOf(instance, e);
      return this.typing().isCopy(type) || type === "string"
        ? type
        : this.ctx.tables().typing.refType(type, false);
    }
    // A declared function named as a value is a closure calling it.
    const declared = this.ctx
      .view()
      .arenas.bodyOf(this.ctx.byName().get(e.name));
    if (declared !== undefined && declared.overloads !== undefined)
      throw catalogued(
        "E0801",
        "expr.overloadedValue",
        [e.name],
        e.start,
        e.end,
      );
    const plain = declared !== undefined && declared.comptime === undefined;
    const generic =
      declared !== undefined && plain && genericIn(declared)
        ? { ...declared }
        : undefined;
    const bodyId = declared !== undefined ? declared.bodyId : undefined;
    if (generic !== undefined) return this.calls().genericValue(generic, e);
    if (plain && bodyId !== undefined) {
      const made = this.interop().functionValue(e, bodyId);
      return made !== undefined ? this.ctx.typeOf(made) : this.ctx.typeOf(e);
    }
    // A class named as a value is the closure constructing it.
    const classId = this.ctx.classes().get(e.name);
    if (classId !== undefined) {
      const made = this.interop().classValue(e, classId);
      return made !== undefined ? this.ctx.typeOf(made) : this.ctx.typeOf(e);
    }
    if (this.ctx.byName().has(e.name))
      throw catalogued("E0401", "expr.functionValue", [], e.start, e.end);
    if (this.ctx.classNames(e.start).includes(e.name))
      throw catalogued("E0401", "expr.classValue", [], e.start, e.end);
    if (this.ctx.enums().has(e.name))
      throw catalogued("E0401", "expr.enumValue", [], e.start, e.end);
    throw catalogued(
      "E0401",
      "expr.cannotFindName",
      [e.name, didYouMean(e.name, this.ctx.names(e.start))],
      e.start,
      e.end,
    );
  }

  /** @throws {CompileError} */
  memberValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Type {
    if (e.object.kind === "meta" && e.object.name === "new.target")
      return this.newTargetMember(e);
    if (e.object.kind === "super" && this.receivers().superDelegated(e.name)) {
      const through = this.receivers().throughEmbedded(e);
      const made = this.expecting().become(e, through);
      return this.ctx.typeOf(made);
    }
    if (e.object.kind === "super") {
      const field = this.receivers().superField(e);
      if (field !== undefined) {
        const made = this.expecting().become(e, field);
        return this.ctx.typeOf(made);
      }
    }
    // A static property of a package's class.
    const jsClass =
      e.object.kind === "ident" &&
      this.ctx.lookup(e.object.name, undefined) === undefined
        ? this.ctx.view().jsClasses.get(e.object.name)
        : undefined;
    if (jsClass !== undefined) {
      const m = this.interop().jsStatic(jsClass, e.name, e);
      if (m.kind !== "property")
        throw catalogued(
          "E0503",
          "expr.methodNotProperty",
          [e.name, jsClass.name],
          e.start,
          e.end,
        );
      const declared =
        m.type !== undefined
          ? this.ctx.resolveType(m.type)
          : this.ctx.tables().typing.blockType("JsValue");
      const optional =
        m.optional === true
          ? this.ctx.tables().typing.unionType([declared, "null"])
          : declared;
      const view = this.ctx.tables().typing.jsView(optional);
      return this.interop().crossing(
        view,
        "expr.jsStaticIs",
        [`${jsClass.name}.${e.name}`],
        e,
      );
    }
    if (
      e.object.kind === "ident" &&
      isTypedName(e.object.name) &&
      this.ctx.lookup(e.object.name, undefined) === undefined &&
      !this.ctx.classes().has(e.object.name)
    ) {
      if (e.name !== "BYTES_PER_ELEMENT" || e.object.name === "ArrayBuffer")
        throw catalogued(
          "E0502",
          "expr.noStaticProperty",
          [e.object.name, shownName(e.name)],
          e.start,
          e.end,
        );
      const size: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "int",
        value: BigInt(typedSize(typedNamed(e.object.name)!)),
        start: e.start,
        end: e.end,
      };
      const made = this.expecting().become(e, size);
      return this.ctx.typeOf(made);
    }
    if (
      this.library().isNumberGlobal(e.object) &&
      NUMBER_PREDICATES[e.name] === undefined &&
      e.name !== "parseInt" &&
      e.name !== "parseFloat"
    ) {
      const constant = numberConstant(e.name, nextId(this.ctx.tables().ids), e);
      if (constant === undefined)
        throw catalogued(
          "E0503",
          "expr.numberConstant",
          [e.name, NUMBER_CONSTANTS.join(", ")],
          e.start,
          e.end,
        );
      const made = this.expecting().become(e, constant);
      return this.ctx.typeOf(made);
    }
    const type =
      e.object.kind === "ident" && (e.name === "MAX" || e.name === "MIN")
        ? integerNamed(e.object.name)
        : undefined;
    if (type !== undefined && this.library().unhidden(type)) {
      const bounds = range(type);
      const value: bigint = e.name === "MAX" ? bounds[1] : bounds[0];
      const bound: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "int",
        value,
        start: e.start,
        end: e.end,
      };
      const made = this.expecting().become(e, bound);
      this.expecting().retype(made, type, false);
      return type;
    }
    if (this.library().isMath(e.object)) {
      if (MATH_CONSTANTS[e.name] === undefined)
        throw catalogued(
          "E0503",
          "expr.mathConstant",
          [e.name, Object.keys(MATH_CONSTANTS).join(", ")],
          e.start,
          e.end,
        );
      this.ctx.tables().maths.addId(e.id);
      return "f64";
    }
    const property = this.expecting().staticProperty(e);
    if (property !== undefined) {
      const read = this.expecting().staticRead(e, property);
      const made = this.expecting().become(e, read);
      return this.ctx.typeOf(made);
    }
    // `Color.Red` names an enum member, whose value is known; the enum's name is no value.
    const named =
      e.object.kind === "ident" &&
      this.ctx.lookup(e.object.name, undefined) === undefined
        ? this.ctx.enums().get(e.object.name)
        : undefined;
    if (named !== undefined && named.data !== undefined)
      return this.receivers().variant(e, named, true);
    if (named !== undefined && e.object.kind === "ident") {
      const found = this.ctx.enumMember(e.object.name, e.name);
      if (found === undefined)
        throw catalogued(
          "E0502",
          "expr.noEnumMember",
          [
            e.name,
            e.object.name,
            didYouMean(e.name, this.ctx.enumMemberNames(e.object.name)),
          ],
          e.start,
          e.end,
        );
      return found;
    }
    if (e.object.kind === "ident") this.ctx.exprsState.objects.add(e.object.id);
    const through = this.receivers().linked(e)
      ? this.receivers().unwrapped(e.object, e.optional)
      : this.ctx.value(e.object);
    const tr = recOf(this.typing(), through);
    const object = this.typing().unfold(tr?.kind === "ref" ? tr.to : through);
    if (object === "never") return "never";
    if (this.typing().isPoison(object)) return object;
    const or = recOf(this.typing(), object);
    const orKind = or !== undefined ? or.kind : undefined;
    const dict = or !== undefined && or.kind === "map" && or.dict !== undefined;
    const isSet = or !== undefined && or.kind === "map" && or.set === true;
    // A field read through a reference loads what it points to; a getter gets the pointer.
    if (orKind === "unknown") throw unnarrowed(e);
    if (orKind === "shared")
      return this.interop().sharedField(e, object as SharedType);
    if (orKind === "block")
      return this.interop().blockProperty(e, object as BlockType);
    if (orKind === "dyn") return this.coercion().dynField(e, object as DynType);
    if (
      orKind === "handle" &&
      e.name === "isFinished" &&
      this.typing().rec(object as HandleType).joined === undefined
    ) {
      if (this.receivers().linked(e))
        throw unsupported("unsupported.optionalChainsReadingIsFinished", e);
      this.loadThrough(e, object, through);
      this.ctx.tables().finishedReads.addId(e.id);
      return "boolean";
    }
    const rx = this.library().asRegex(object);
    if (rx !== undefined) {
      if (object !== through) this.ctx.coercions().set(e.object, object);
      const lowered = this.ctx.tables().typing.lower(object);
      const prop = this.library().regexMember(e, rx, lowered !== rx);
      return this.receivers().linked(e)
        ? this.receivers().optional(prop, { start: e.start, end: e.end })
        : prop;
    }
    if (
      orKind === "union" &&
      !this.receivers().linked(e) &&
      this.expecting().jsonValue(through)
    )
      return this.library().jsonField(e);
    const shared =
      orKind === "union"
        ? unionField(this.ctx.tables().typing, object as UnionType, e.name, e)
        : undefined;
    if (shared !== undefined) {
      this.loadThrough(e, object, through);
      const unfoldedShared = this.ctx.tables().typing.unfolded(shared);
      const read = this.expecting().readFrom(e.id, e.object, unfoldedShared);
      return this.receivers().linked(e)
        ? this.receivers().optional(read, { start: e.start, end: e.end })
        : read;
    }
    if (orKind === "class") this.expecting().cls(object as ClassType);
    // A dictionary's property is the entry under that key, as `o[k]` reads it.
    if (dict) {
      if (this.receivers().linked(e))
        throw unsupported("unsupported.optionalChainsReadingDictionary", e);
      if (this.ctx.exprsState.writing === e.id)
        throw this.receivers().dictWrite(e);
      this.ctx.exprsState.once.add(e.object.id);
      const key: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: e.name,
        start: e.start,
        end: e.end,
      };
      const made = this.receivers().dictCall(e, e.object, "get", [key]);
      return this.ctx.typeOf(made);
    }
    // A symbol's one property is its read-only `description`: `string | undefined`.
    if (object === "symbol") {
      if (e.name === "toString" || e.name === "valueOf")
        throw catalogued(
          "E0503",
          "expr.symbolMethodCalled",
          [e.name],
          e.start,
          e.end,
        );
      if (e.name !== "description")
        throw catalogued(
          "E0502",
          "expr.noProperty",
          [
            shownName(e.name),
            this.typing().show(object),
            didYouMean(e.name, ["description", "toString", "valueOf"]),
          ],
          e.start,
          e.end,
        );
      if (this.ctx.exprsState.writing === e.id)
        throw catalogued(
          "E0110",
          "expr.symbolDescriptionReadOnly",
          [],
          e.start,
          e.end,
        );
      this.loadThrough(e, object, through);
      const opt = this.ctx.tables().typing.unionType(["string", "null"]);
      return this.receivers().linked(e)
        ? this.receivers().optional(opt, { start: e.start, end: e.end })
        : opt;
    }
    // A Map's or a Set's one property is its size, the number of entries it holds.
    if (orKind === "map") {
      if ((isSet ? SET_METHODS : MAP_METHODS).has(e.name))
        throw catalogued(
          "E0503",
          "expr.collectionMethodCalled",
          [isSet ? "Set" : "Map", e.name],
          e.start,
          e.end,
        );
      if (e.name !== "size")
        throw catalogued(
          "E0502",
          "expr.noProperty",
          [
            shownName(e.name),
            this.typing().show(object),
            didYouMean(e.name, [
              "size",
              ...(isSet ? SET_METHODS : MAP_METHODS),
            ]),
          ],
          e.start,
          e.end,
        );
      this.loadThrough(e, object, through);
      return this.receivers().linked(e)
        ? this.receivers().optional("usize", { start: e.start, end: e.end })
        : "usize";
    }
    // A tuple's one property is its length: the count of its elements, up to the last
    // optional one there.
    if (
      this.typing().isTuple(object) &&
      this.typing().rec(object as ObjectType).match !== true &&
      e.name === "length"
    ) {
      this.loadThrough(e, object, through);
      return this.receivers().linked(e)
        ? this.receivers().optional("usize", { start: e.start, end: e.end })
        : "usize";
    }
    // A fixed array's one property is its length, known while compiling.
    if (isFixed(this.typing(), object)) {
      if (e.name !== "length")
        throw catalogued(
          "E0502",
          "expr.noProperty",
          [
            shownName(e.name),
            this.typing().show(object),
            didYouMean(e.name, ["length"]),
          ],
          e.start,
          e.end,
        );
      this.loadThrough(e, object, through);
      return "usize";
    }
    // An array's properties are its length and its capacity, the room before a push grows it;
    // capacity isn't JavaScript's.
    if (isArray(this.typing(), object)) {
      const typed = this.ctx.tables().typing.typedName(object);
      if (typed !== undefined && TYPED_MEMBERS.has(e.name))
        return this.library().typedMember(e, typed);
      if (ARRAY_METHODS.has(e.name))
        throw catalogued(
          "E0503",
          "expr.arrayMethodCalled",
          [e.name],
          e.start,
          e.end,
        );
      // A shared value's array is read as a copy, which has only the room it needs.
      if (e.name === "capacity" && this.ctx.copiesOut().has(e.object))
        throw catalogued(
          "E0304",
          "expr.sharedCapacity",
          [this.receivers().placeText(e.object).split(".")[0]],
          e.start,
          e.end,
        );
      if (e.name !== "length" && e.name !== "capacity") {
        const soaCls = soaElementClass(this.typing(), object);
        if (soaCls !== undefined) {
          const field = this.typing().field(soaCls, e.name);
          if (field !== undefined) {
            const colArr = this.ctx.tables().typing.arrayType(field.type);
            const colRef = this.ctx.tables().typing.refType(colArr, false);
            this.expecting().borrowsAt(e, [cloneExpr(e.object)]);
            return this.receivers().linked(e)
              ? this.receivers().optional(colRef, {
                  start: e.start,
                  end: e.end,
                })
              : colRef;
          }
        }
        throw catalogued(
          "E0502",
          "expr.noProperty",
          [
            shownName(e.name),
            this.typing().show(object),
            didYouMean(e.name, ["length", "capacity", ...ARRAY_METHODS]),
          ],
          e.start,
          e.end,
        );
      }
      this.loadThrough(e, object, through);
      return this.receivers().linked(e)
        ? this.receivers().optional("usize", { start: e.start, end: e.end })
        : "usize";
    }
    // A string's one property is its length in UTF-16 code units, a type parameter's bounded
    // by strings included.
    const plain = this.receivers().plainOf(object);
    if (stringLike(this.ctx.tables().typing, plain)) {
      if (stringMethods(this.ctx.tables().typing)[e.name] !== undefined)
        throw catalogued(
          "E0503",
          "expr.stringMethodCalled",
          [e.name],
          e.start,
          e.end,
        );
      if (e.name !== "length")
        throw catalogued(
          "E0502",
          "expr.noStringProperty",
          [
            shownName(e.name),
            didYouMean(e.name, [
              "length",
              ...Object.keys(stringMethods(this.ctx.tables().typing)),
            ]),
          ],
          e.start,
          e.end,
        );
      const linked = this.receivers().linked(e);
      this.receivers().text(e.object, plain, linked);
      return this.receivers().linked(e)
        ? this.receivers().optional("usize", { start: e.start, end: e.end })
        : "usize";
    }
    if (this.receivers().delegated(object, e.name)) {
      const through = this.receivers().throughEmbedded(e);
      const made = this.expecting().become(e, through);
      return this.ctx.typeOf(made);
    }
    const own =
      typeof object !== "string" && orKind !== undefined && orKind !== "closure"
        ? this.typing().field(object, e.name)
        : undefined;
    const found: Field | undefined = own !== undefined ? { ...own } : undefined;
    const classId =
      orKind === "class" ? this.ctx.classOf(object as ClassType) : undefined;
    const getter =
      found === undefined && classId !== undefined
        ? this.expecting().inheritedIn(classId, "getters", e.name)
        : undefined;
    if (getter !== undefined) {
      const access = getter.access;
      const declaring = getter.declared ?? getter.owner!;
      const getterId = getter.bodyId;
      const soaObj = this.coercion().soaArrayIndex(e.object);
      if (soaObj !== undefined)
        throw catalogued(
          "E0206",
          "expr.soaBorrowElement",
          [this.typing().show(soaObj)],
          e.object.start,
          e.object.end,
        );
      this.expecting().visible(access, declaring, e.name, e);
      const instance = this.ctx.instanceOf(getterId, undefined);
      this.ctx.calls().set(e, instance);
      const declared = this.receivers().abstractDeclaration(e, "getters");
      const returnsFrom = declared !== undefined ? declared.bodyId : getterId;
      const run = this.ctx.instanceOf(returnsFrom, undefined);
      const returns = this.ctx.returnOf(run, e);
      // As with a method, the error is the implementation's own, or what an abstract declaration says.
      const error =
        this.ctx.errorOf(instance) ??
        (returnsFrom !== getterId ? this.ctx.errorOf(run) : undefined);
      if (error !== undefined)
        this.ctx.raise(e, error, `the getter '${e.name}'`);
      // A getter's reference borrows from its object.
      if (this.typing().holdsRef(returns))
        this.expecting().borrowsAt(e, [cloneExpr(e.object)]);
      return this.receivers().linked(e)
        ? this.receivers().optional(returns, { start: e.start, end: e.end })
        : returns;
    }
    const method =
      found === undefined && classId !== undefined
        ? this.expecting().inheritedIn(classId, "methods", e.name)?.bodyId
        : undefined;
    if (method !== undefined) {
      const object: Ref<Expr> = e.object;
      const held = object.kind === "ident" ? `${object.name}` : "";
      if (object.kind !== "this" && held === "")
        throw catalogued(
          "E0801",
          "expr.methodValuePlace",
          [e.name],
          e.start,
          e.end,
        );
      const made = this.interop().methodValue(
        e.id,
        { start: e.start, end: e.end },
        { start: object.start, end: object.end },
        object.kind === "this",
        held,
        `${e.name}`,
        method,
      );
      return this.ctx.typeOf(made);
    }
    if (
      found === undefined &&
      classId !== undefined &&
      this.expecting().inheritedIn(classId, "setters", e.name) !== undefined
    )
      throw catalogued(
        "E0208",
        "expr.setterNoGetter",
        [e.name],
        e.start,
        e.end,
      );
    if (found === undefined)
      throw catalogued(
        "E0502",
        "expr.noProperty",
        [
          shownName(e.name),
          this.typing().show(object),
          orKind === "union"
            ? declareAs(this.ctx.tables().typing, through, e.object)
            : didYouMean(e.name, this.receivers().memberNames(object)),
        ],
        e.start,
        e.end,
      );
    if (orKind === "class") {
      const declaring = this.receivers().declaring(object as ClassType, e.name);
      this.expecting().visible(found.access, declaring, e.name, e);
      const clsRec = this.typing().rec(object as ClassType);
      if (
        clsRec.cUnion === true &&
        !(
          this.ctx.exprsState.writing === e.id &&
          this.ctx.exprsState.updating !== e.id
        )
      ) {
        this.expecting().needsUnsafe(
          `reading field '${e.name}' of @c union '${clsRec.name}'`,
          e,
          "the compiler can't know which field of a C union was last written",
        );
      }
    }
    if (found.definite === true && !this.ctx.tables().definiteSlots.has(e)) {
      const read = this.definiteRead(e);
      if (read !== undefined) return read;
    }
    // Through a type parameter the field has its bound's type, and in an instance the
    // concrete class may give it with a getter.
    const stored = this.ctx.tables().typing.lower(object);
    const sr = recOf(this.typing(), stored);
    if (
      stored !== object &&
      sr?.kind === "class" &&
      this.typing().field(stored as ClassType, e.name) === undefined
    ) {
      const concrete = this.expecting().inheritedOf(
        stored as ClassType,
        "getters",
        e.name,
      )?.bodyId;
      // One with neither leaves an optional field out.
      if (concrete !== undefined) {
        const instance = this.ctx.instanceOf(concrete, undefined);
        this.ctx.returnOf(instance, e);
        this.ctx.calls().set(e, instance);
      }
    }
    if (!this.ctx.held().calls.has(e)) this.loadThrough(e, object, through);
    const field = this.ctx.tables().typing.unfolded(found.type);
    const unfolded = this.ctx.held().calls.has(e)
      ? field
      : this.expecting().readFrom(e.id, e.object, field);
    if (this.receivers().linked(e))
      return this.receivers().optional(unfolded, {
        start: e.start,
        end: e.end,
      });
    const narrowed =
      this.ctx.held().calls.has(e) || this.ctx.exprsState.asDeclared.has(e.id)
        ? undefined
        : this.ctx.narrowedField(e);
    if (narrowed === undefined) {
      this.ctx.instance().narrowedFields?.delete(e);
      return unfolded;
    }
    if (this.ctx.instance().narrowedFields === undefined)
      this.ctx.instance().narrowedFields = new NodeMap<Expr, Type>();
    this.ctx.instance().narrowedFields?.setId(e.id, unfolded);
    return narrowed;
  }

  // A `!` field's read is its slot unwrapped, panicking while it is unassigned. A plain write
  // goes to the slot itself.
  /** @throws {CompileError} */
  private definiteRead(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Type | undefined {
    const writing = this.ctx.exprsState.writing === e.id;
    if (writing && this.ctx.exprsState.updating === e.id)
      throw catalogued("E0801", "expr.definiteUpdate", [], e.start, e.end);
    if (writing) return undefined;
    if (this.receivers().linked(e))
      throw unsupported("unsupported.optionalChainsReadingDefiniteField", e);
    const id = nextId(this.ctx.tables().ids);
    this.ctx.tables().definiteSlots.addId(id);
    this.ctx.exprsState.once.add(e.object.id);
    const slot: Expr = {
      id,
      kind: "member",
      object: cloneExpr(e.object),
      name: e.name,
      optional: e.optional,
      start: e.start,
      end: e.end,
    };
    const read: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "nonNull",
      expr: slot,
      redundant: false,
      reason: `field \`${e.name}\` read before assignment`,
      start: e.start,
      end: e.end,
    };
    const made = this.expecting().become(e, read);
    return this.ctx.typeOf(made);
  }

  /** @throws {CompileError} */
  arrayValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "array" }>>): Type {
    if (e.elements.some((x) => x === undefined))
      throw unsupported("unsupported.holesInArrayLiterals", e);
    const fromObject = this.ctx.view().objectReads.get(e);
    if (fromObject !== undefined && !this.ctx.exprsState.wanted.has(e)) {
      const readInfo = this.builtins().objectRead(
        fromObject.name,
        fromObject.object,
      );
      if (
        fromObject.name === "keys" &&
        fromObject.forIn === true &&
        readInfo.fields.length > 0
      ) {
        let keyTypes: Type[] = [];
        for (const f of readInfo.fields)
          keyTypes.push(this.ctx.tables().typing.literalType(f.name));
        const keyUnion = this.ctx.tables().typing.unionType(keyTypes);
        const keyArr = this.ctx.tables().typing.arrayType(keyUnion);
        this.ctx.expect(e, keyArr);
      } else {
        this.ctx.expect(e, readInfo.type);
      }
    }
    const tuple = this.ctx.exprsState.tuples.get(e);
    if (tuple !== undefined) return this.library().tupleLiteral(e, tuple);
    // A pair in `new Map([[k, v]])` is a tuple of what it holds.
    if (this.ctx.view().pairs.has(e)) return this.library().pairLiteral(e);
    if (this.ctx.view().pairLists.has(e)) {
      let rows: Expr[] = [];
      for (const x of e.elements) if (x !== undefined) rows.push(cloneExpr(x));
      const row = this.library().pairType(rows);
      const list = this.ctx.tables().typing.arrayType(row);
      this.ctx.expect(e, list);
    }
    // `Array.of<T>(...)`: an array of T, its elements checked against it.
    const written = this.ctx.view().ofElements.get(e);
    if (written !== undefined) {
      // Resolved as an array's element is, so references and functions get the same rules.
      const node: TypeNode = {
        id: nextId(this.ctx.tables().ids),
        kind: "array",
        element: cloneTypeNode(written),
        start: written.start,
        end: written.end,
      };
      const resolved = this.ctx.resolveType(node);
      const element = this.typing().rec(resolved as ArrayType).element;
      for (const x of e.elements) {
        if (x === undefined) continue;
        this.ctx.expect(x, element);
        const t = this.ctx.value(x);
        this.ctx.coerceAs(x, t, element, "expr.typeNotAssignable", []);
      }
      return this.ctx.tables().typing.arrayType(element);
    }
    const inline = this.ctx.exprsState.fixedLiterals.get(e);
    if (inline !== undefined) {
      const count = e.elements.length;
      if (count !== this.typing().rec(inline).size)
        throw catalogued(
          "E0117",
          this.typing().rec(inline).size === 1
            ? "expr.fixedHoldsOne"
            : "expr.fixedHolds",
          [
            this.typing().show(inline),
            `${this.typing().rec(inline).size}`,
            `${count}`,
          ],
          e.start,
          e.end,
        );
      for (const x of e.elements)
        if (x !== undefined && x.kind === "spread")
          throw unsupported(
            "unsupported.spreadElementsInFixedArrayLiterals",
            x,
          );
      for (const x of e.elements) {
        if (x === undefined) continue;
        const t = this.ctx.value(x);
        this.ctx.coerceAs(
          x,
          t,
          this.typing().rec(inline).element,
          "expr.typeNotAssignable",
          [],
        );
      }
      return inline;
    }
    if (
      this.ctx.exprsState.shaped.has(e.id) &&
      e.elements.every((x) => x !== undefined && x.kind !== "spread")
    ) {
      const parts = this.library().partTypes(e);
      const shaped = this.library().shapedTuple(e, parts);
      return this.library().tupleLiteral(e, shaped);
    }
    // A spread gives an array's elements: those of an array itself, or of what a string, a
    // generator, a Map or a Set gives, as `Array.from` would. Its elements type the others
    // when nothing else does.
    let spreads = new NodeMap<Expr, Type>();
    let spreadTypes: Type[] = [];
    for (const x of e.elements) {
      if (x === undefined || x.kind !== "spread") continue;
      const t = this.builtins().spreadElements(x);
      if (t !== "never" && this.typing().holdsMut(t))
        throw unsupported(
          "unsupported.spreadsArraysMutableReferences",
          x.value,
        );
      // Owned elements spread where references are wanted would each need borrowing in place.
      const wanted = this.ctx.exprsState.wanted.get(e);
      if (
        wanted !== undefined &&
        t !== "never" &&
        this.typing().holdsRef(wanted) &&
        !this.typing().holdsRef(t)
      )
        throw unsupported(
          "unsupported.spreadsOwnedValuesIntoArraysReferences",
          x.value,
        );
      spreads.setId(x.id, t);
      spreadTypes.push(t);
    }
    const first = spreadTypes.length > 0 ? spreadTypes[0] : undefined;
    if (first !== undefined && !this.ctx.exprsState.wanted.has(e))
      for (const x of e.elements)
        if (x !== undefined && x.kind !== "spread") this.ctx.expect(x, first);
    // Closures meeting the callable an annotation expects of each element are boxed into it.
    const want = this.ctx.exprsState.wanted.get(e);
    const callable =
      typeof want !== "string" &&
      kindOf(this.typing(), want) === "dyn" &&
      this.typing().callableOf.has(this.typing().rec(want as DynType).of)
        ? want
        : undefined;
    const promise =
      typeof want !== "string" &&
      kindOf(this.typing(), want) === "dyn" &&
      this.typing().promiseElement(this.typing().rec(want as DynType).of) !==
        undefined
        ? want
        : undefined;
    let given: Type[] = [];
    for (const x of e.elements)
      if (x !== undefined)
        given.push(this.elementValue(x, spreads, callable, promise, want));
    let owners: Type[] = [];
    for (const t of given)
      for (const m of this.partsOf(t))
        if (kindOf(this.typing(), m) === "param") owners.push(m);
    let read = given.slice();
    if (owners.length > 0)
      read = e.elements.map((x, i) =>
        x === undefined || spreads.has(x)
          ? given[i as usize]!
          : this.asOwner(x, given[i as usize]!, owners),
      );
    const fromSpreads = spreads.size > 0 && !this.ctx.exprsState.wanted.has(e);
    const element =
      given.length === 0
        ? "never"
        : fromSpreads
          ? this.ctx.tables().typing.unionType(spreadTypes.slice())
          : this.ctx.tables().typing.unionType(read.slice());
    if (spreads.size > 0) {
      const madeArr = this.ctx.tables().typing.arrayType(element);
      if (soaElementClass(this.typing(), madeArr) !== undefined)
        throw catalogued(
          "E0801",
          "expr.soaSpreadUnsupported",
          [this.typing().show(madeArr)],
          e.start,
          e.end,
        );
    }
    let i: usize = 0;
    for (const x of e.elements) {
      if (x === undefined) continue;
      const at = i;
      i++;
      if (
        given[at] === element ||
        this.ctx.tables().typing.sameLowered(given[at]!, element)
      )
        continue;
      // A spread's elements are each converted to the array's type, which has to hold them.
      if (spreads.has(x)) {
        if (!this.ctx.tables().typing.fits(given[at]!, element))
          throw catalogued(
            "E0101",
            "expr.spreadElements",
            [this.typing().show(given[at]!), this.typing().show(element)],
            x.start,
            x.end,
          );
        continue;
      }
      const t = this.ctx.held().types.get(x)!;
      // One read as its type parameter isn't the wider type a `let` would make it.
      if (read[at] !== given[at]) this.ctx.coercions().delete(x);
      this.ctx.coerceAs(x, t, element, "expr.spreadElementNotAssignable", []);
    }
    return this.ctx.tables().typing.arrayType(element);
  }

  // An element a check narrowed reads as the type parameter it is declared as where another element
  // is one, as TypeScript reads both.
  private asOwner(
    this: Mut<this>,
    x: Ref<Expr>,
    given: Type,
    owners: Ref<Type[]>,
  ): Type {
    const declared = this.beforeChecks(x);
    const read = this.ctx.held().types.get(x);
    if (declared === undefined || read === undefined) return given;
    const among = this.partsOf(declared);
    let out: Type[] = [];
    for (const m of this.partsOf(read)) {
      const owner = among.includes(m)
        ? m
        : among.find((p) => owners.includes(p) && this.standsFor(p, m));
      if (owner === undefined) {
        // Code a type argument rules out reads what it leaves of the value, which may be none of `T`.
        if (this.ctx.tables().typing.unrunning > 0) continue;
        return given;
      }
      if (!out.includes(owner)) out.push(owner);
    }
    return out.length === 0 ? "never" : this.ctx.tables().typing.unionType(out);
  }

  private partsOf(this: Mut<this>, t: Type): Type[] {
    const r = recOf(this.typing(), t);
    return r?.kind === "union" ? r.members.slice() : [t];
  }

  // An array literal's element's type: a spread's elements, a closure or future boxed into the
  // callable or Promise the literal is wanted as, or the element's type widened as a `let` widens.
  /** @throws {CompileError} */
  private elementValue(
    this: Mut<this>,
    x: Ref<Expr>,
    spreads: Ref<NodeMap<Expr, Type>>,
    callable: Type | undefined,
    promise: Type | undefined,
    want: Type | undefined,
  ): Type {
    const spread = spreads.get(x);
    if (spread !== undefined) return spread;
    const t = this.ctx.value(x);
    const boxed =
      typeof t !== "string" &&
      ((this.typing().kindOf(t) === "closure" && callable !== undefined) ||
        (this.typing().kindOf(t) === "future" && promise !== undefined));
    if (boxed) {
      const into = (callable ?? promise)!;
      this.ctx.coerceAs(x, t, into, "expr.typeNotAssignable", []);
      return into;
    }
    if (typeof t !== "string" && this.typing().kindOf(t) === "closure")
      throw unsupported("unsupported.arraysFunctions", x);
    // A borrow where an owned element is wanted is read through, as one assigned to a variable is.
    if (
      want !== undefined &&
      isRefType(this.typing(), t) &&
      !this.typing().holdsRef(want)
    ) {
      this.ctx.coerceAs(x, t, want, "expr.typeNotAssignable", []);
      return want;
    }
    const widened = this.typing().widenLet(t);
    if (widened !== t) this.ctx.coerce(x, t, widened, "");
    return widened;
  }

  // Whether `e` sets a plain array's `length`, which drops the elements past it.
  private shrinking(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): boolean {
    const place = this.expecting().bare(e.target);
    if (place.kind !== "member" || place.name !== "length" || place.optional)
      return false;
    const holder = this.ctx.held().types.get(place.object);
    if (holder === undefined) return false;
    const array = isRefType(this.typing(), holder)
      ? this.typing().rec(holder).to
      : holder;
    return (
      isArray(this.typing(), array) &&
      this.ctx.tables().typing.typedName(array) === undefined
    );
  }

  /** @throws {CompileError} */
  assignValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): Type {
    if (this.expecting().staticWrite(e))
      throw catalogued(
        "E0705",
        "expr.staticSetterStatement",
        [],
        e.start,
        e.end,
      );
    if (this.expecting().abortHandler(e))
      throw catalogued("E0801", "expr.onabortStatement", [], e.start, e.end);
    const op = assignedWith(e.op);
    if (e.op === "??=") return this.nullishAssignValue(e);
    if (op === undefined)
      throw catalogued(
        "E0801",
        "expr.operatorUnsupported",
        [e.op],
        e.start,
        e.end,
      );
    const entry = this.receivers().dictEntry(e.target);
    if (entry !== undefined) {
      if (op !== "=") throw this.receivers().dictWrite(entry.place);
      if (this.ctx.exprsState.statementAssign !== e.id)
        throw catalogued(
          "E0801",
          "expr.dictionaryWriteStatement",
          [],
          e.start,
          e.end,
        );
      const made = this.receivers().dictCall(e, entry.object, "set", [
        entry.key,
        cloneExpr(e.value),
      ]);
      return this.ctx.typeOf(made);
    }
    if (op === "=" && this.shrinking(e)) {
      if (this.ctx.exprsState.statementAssign !== e.id)
        throw catalogued(
          "E0801",
          "expr.lengthWriteStatement",
          [],
          e.start,
          e.end,
        );
      const place = this.expecting().bare(e.target) as Extract<
        Expr,
        { kind: "member" }
      >;
      const call = this.builtins().typedCall(
        "array truncate",
        [cloneExpr(place.object), cloneExpr(e.value)],
        { start: e.start, end: e.end },
      );
      const made = this.expecting().become(e, call);
      return this.receivers().callMade(made).type;
    }
    let deferred: {
      root: LocalId | "this";
      path: string;
      action: string;
      at: Expr;
    }[] = [];
    const prevDeferred =
      op === "=" ? this.ctx.exprsState.deferredChanges.clone() : undefined;
    if (op === "=") this.ctx.exprsState.deferredChanges = [];
    let target: Type = "void";
    try {
      target = this.coercion().assignable(e.target, op !== "=");
    } finally {
      if (op === "=") {
        const saved = this.ctx.exprsState.deferredChanges.clone();
        if (saved !== undefined) deferred = saved;
        this.ctx.exprsState.deferredChanges = prevDeferred;
      }
    }
    const place = this.expecting().bare(e.target);
    if (this.typing().isPoison(target)) {
      this.ctx.value(e.value);
      return target;
    }
    this.coercion().setterRaises(e, e.target);
    const untyped = op === "=" ? this.ctx.untyped(place) : undefined;
    if (untyped?.waiting === true) return this.typesFirst(e, place);
    const isChoiceTemp =
      untyped !== undefined &&
      place.kind === "ident" &&
      place.name.startsWith("choice ");
    if (isChoiceTemp && target === "never") {
      if (untyped!.type !== undefined) this.ctx.expect(e.value, untyped!.type!);
      return this.typesFirst(e, place);
    }
    if (op === "=") this.ctx.expect(e.value, target);
    const assigned =
      op === "=" ? this.ctx.value(e.value) : this.ctx.read(e.value);
    if (op === "=") this.ctx.readOnlySubarray(e.value);
    if (
      isChoiceTemp &&
      assigned !== "never" &&
      !this.ctx.tables().typing.fits(assigned, target)
    ) {
      const widened = this.typing().widenLet(assigned);
      this.ctx.typedFirst(place, widened);
      return widened;
    }
    // A variable whose type is still open takes the numeric type assigned to it.
    if (
      op === "=" &&
      isNumeric(assigned) &&
      assigned !== target &&
      this.ctx.infer(place, assigned)
    )
      return assigned;
    let type: Type;
    if (op === "=") type = assigned;
    else if (op === "+" && this.typing().unbranded(target) === "string") {
      const widened = this.coercion().widen(e.value, assigned);
      type = this.join(place, target, e.value, widened);
    } else if (op === "**") {
      const widened = this.coercion().widen(e.value, assigned);
      type = this.power(place, target, e.value, widened, e);
    } else {
      const widened = this.coercion().widen(e.value, assigned);
      const [a, b] = this.sameNumbers(place, target, e.value, widened);
      type = binaryType(
        this.ctx.tables().typing,
        op,
        a,
        b,
        {
          start: e.start,
          end: e.end,
        },
        operandSpan(place),
        operandSpan(e.value),
        false,
      );
      if (a !== target) return type;
    }
    // What a compound operator stores is its result, which only a check makes a brand's value,
    // however small the literal on its right is.
    const brand = op === "=" ? undefined : recOf(this.typing(), target);
    if (
      brand?.kind === "brand" &&
      brand.loose !== true &&
      !this.ctx.tables().typing.fits(type, target)
    )
      throw this.madeWithAs(e, type, target);
    // A parameter typed by an object type or interface takes any value with its members, so
    // what it holds may have more fields than any value written here.
    const param =
      place.kind === "ident"
        ? this.ctx
            .view()
            .arenas.localOf(this.ctx.held().locals.getById(place.id))
        : undefined;
    const paramName =
      param !== undefined && param.param ? param.name : undefined;
    if (
      op === "=" &&
      paramName !== undefined &&
      kindOf(this.typing(), target) === "param" &&
      !this.ctx.tables().typing.fits(type, target)
    ) {
      throw catalogued(
        "E0101",
        "expr.implicitParameterAssign",
        [paramName, this.typing().show(target), this.typing().show(type)],
        e.start,
        e.end,
      );
    }
    try {
      this.ctx.coerceAs(e.value, type, target, "expr.typeNotAssignable", []);
    } catch (err) {
      if (
        untyped === undefined ||
        this.ctx.tables().typing.fits(type, target) ||
        !(err instanceof CompileError)
      )
        throw err;
      // Every assignment agrees with the first, which gave the type.
      const shown = this.typing().show(target);
      const given = this.typing().show(this.typing().widenLet(type));
      throw new CompileError(
        err.code,
        `type '${given}' is not assignable to type '${shown}', which '${placeName(place)}' took from its first assignment; to hold both, declare it as 'let ${placeName(place)}: ${shown} | ${given}'`,
        err.start,
        err.end,
      );
    }
    // A handle's property is written in JS, with the value converted.
    if (op === "=" && this.ctx.view().jsMembers.has(place)) {
      this.interop().givenToJs(e.value, assigned);
      // What JS is given is JS's to keep, so nothing is left to be the assignment's value.
      const kept = (t: Type) =>
        this.typing().holdsPart(t, (u) => this.typing().keptByJs(u));
      if (
        (kept(target) || kept(assigned)) &&
        this.ctx.exprsState.statementAssign !== e.id
      )
        throw catalogued(
          "E1005",
          "expr.jsCallbackStatement",
          [placeName(place)],
          e.start,
          e.end,
        );
    }
    if (op !== "=") this.stillNarrowed(place, e.value);
    if (place.kind === "member" || place.kind === "index")
      this.stillNarrowed(place.object, e.value);
    const found =
      place.kind === "ident"
        ? this.ctx
            .view()
            .arenas.localOf(this.ctx.held().locals.getById(place.id))
        : undefined;
    const local: Local | undefined =
      found !== undefined ? { ...found } : undefined;
    if (
      local !== undefined &&
      typeof local.type !== "string" &&
      this.typing().kindOf(local.type) === "ref" &&
      !this.ctx.held().coercions.has(place)
    )
      this.coercion().rebind(local, e.value);
    const narrow =
      local !== undefined ? this.ctx.narrowed(local.localId) : undefined;
    if (
      local !== undefined &&
      op === "=" &&
      this.ctx.held().coercions.has(place) &&
      narrow !== undefined &&
      isRefType(this.typing(), narrow) &&
      !this.ctx.tables().typing.fits(type, this.typing().rec(narrow).to)
    )
      this.ctx.rewritten(local.localId, e);
    if (local !== undefined && op === "=") this.ctx.forget(local.localId, e);
    for (const d of deferred)
      this.ctx.changesPath(d.root, d.path, d.action, d.at);
    return target;
  }

  // `target ??= value` as an expression: evaluates target once, evaluates and stores value only
  // when target is nullish, and gives the non-null value (by value for Copy types, or borrowed
  // mutably from the target place otherwise).
  /** @throws {CompileError} */
  private nullishAssignValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): Type {
    const entry = this.receivers().dictEntry(e.target);
    if (entry !== undefined) {
      const held = this.ctx.held().types.get(entry.object)!;
      const dict = this.expecting().dictOf(held)!;
      if (isRefType(this.typing(), held))
        this.ctx.coercions().set(entry.object, dict);
      if (this.receivers().readCopy(entry.object))
        throw catalogued(
          "E0211",
          "expr.collectionDynCopy",
          ["set", "Map"],
          entry.place.start,
          entry.place.end,
        );
      const lent =
        isRefType(this.typing(), held) && this.typing().rec(held).mutable;
      if (!this.ctx.place(entry.object) && !lent)
        throw catalogued(
          "E0212",
          "expr.collectionInPlace",
          ["set", "Map"],
          entry.place.start,
          entry.place.end,
        );
      if (!lent) this.ctx.changeable(entry.object, "add to", false);
      const valueType = this.typing().rec(dict).value;
      const nonNull = this.typing().isOption(valueType)
        ? this.receivers().held(valueType as UnionType)
        : valueType;
      this.ctx.expect(e.value, nonNull !== "never" ? nonNull : valueType);
      const assigned = this.ctx.value(e.value);
      this.ctx.readOnlySubarray(e.value);
      this.ctx.coerceAs(
        e.value,
        assigned,
        valueType,
        "expr.typeNotAssignable",
        [],
      );
      this.ctx.types().set(e.target, valueType);
      const result =
        valueType === "null"
          ? "null"
          : this.typing().isOption(valueType) &&
              (this.typing().isOption(assigned) || assigned === "null")
            ? valueType
            : nonNull;
      if (this.typing().isCopy(result)) return result;
      this.expecting().borrowsAt(e, [cloneExpr(entry.object)]);
      return this.ctx.tables().typing.refType(result, true);
    }
    let deferred: {
      root: LocalId | "this";
      path: string;
      action: string;
      at: Expr;
    }[] = [];
    const prevDeferred = this.ctx.exprsState.deferredChanges.clone();
    this.ctx.exprsState.deferredChanges = [];
    let target: Type = "void";
    try {
      target = this.coercion().assignable(e.target, true);
    } finally {
      const saved = this.ctx.exprsState.deferredChanges.clone();
      if (saved !== undefined) deferred = saved;
      this.ctx.exprsState.deferredChanges = prevDeferred;
    }
    const place = this.expecting().bare(e.target);
    // A place narrowed to `null` (for instance inside `if (x === null)` or `if (o.x === null)`)
    // still stores its declared Option type, so `??=` writes into the declared type rather than
    // `null`.
    if (target === "null") {
      if (place.kind === "ident") {
        const localId = this.ctx.held().locals.getById(place.id);
        const declared =
          localId !== undefined
            ? this.ctx.view().arenas.localOf(localId).type
            : undefined;
        if (declared !== undefined) {
          if (
            isRefType(this.typing(), declared) &&
            this.typing().rec(declared).mutable
          ) {
            const to = this.typing().rec(declared).to;
            if (this.typing().isOption(to)) {
              this.ctx.types().set(place, declared);
              this.ctx.coercions().set(place, to);
              target = to;
            }
          } else if (this.typing().isOption(declared)) {
            this.ctx.types().set(place, declared);
            this.ctx.copiesOut().delete(place);
            target = declared;
          }
        }
      } else {
        const declared = this.ctx.instance().narrowedFields?.get(place);
        if (declared !== undefined && this.typing().isOption(declared)) {
          this.ctx.types().set(place, declared);
          this.ctx.instance().narrowedFields?.delete(place);
          target = declared;
        }
      }
    }
    this.coercion().setterRaises(e, e.target);
    const nonNull = this.typing().isOption(target)
      ? this.receivers().held(target as UnionType)
      : target;
    this.ctx.expect(e.value, nonNull !== "never" ? nonNull : target);
    const assigned = this.ctx.value(e.value);
    this.ctx.readOnlySubarray(e.value);
    this.ctx.coerceAs(e.value, assigned, target, "expr.typeNotAssignable", []);
    if (this.ctx.view().jsMembers.has(place)) {
      this.interop().givenToJs(e.value, assigned);
      const kept = (t: Type) =>
        this.typing().holdsPart(t, (u) => this.typing().keptByJs(u));
      if (
        (kept(target) || kept(assigned)) &&
        this.ctx.exprsState.statementAssign !== e.id
      )
        throw catalogued(
          "E1005",
          "expr.jsCallbackStatement",
          [placeName(place)],
          e.start,
          e.end,
        );
    }
    this.stillNarrowed(place, e.value);
    if (place.kind === "member" || place.kind === "index")
      this.stillNarrowed(place.object, e.value);
    const found =
      place.kind === "ident"
        ? this.ctx
            .view()
            .arenas.localOf(this.ctx.held().locals.getById(place.id))
        : undefined;
    const local: Local | undefined =
      found !== undefined ? { ...found } : undefined;
    if (local !== undefined) this.ctx.forget(local.localId, e);
    for (const d of deferred)
      this.ctx.changesPath(d.root, d.path, d.action, d.at);
    const result =
      target === "null"
        ? "null"
        : this.typing().isOption(target) &&
            (this.typing().isOption(assigned) || assigned === "null")
          ? target
          : nonNull;
    const isSetter = this.ctx.held().setters.has(place);
    const isJs = this.ctx.view().jsMembers.has(place);
    const objPointee =
      place.kind === "member"
        ? this.pointee(this.ctx.held().types.get(place.object) ?? "void")
        : "void";
    const isDynMember =
      place.kind === "member" && isDyn(this.ctx.tables().typing, objPointee);
    if (isSetter || isJs || isDynMember) {
      if (
        !this.typing().isCopy(result) &&
        this.ctx.exprsState.statementAssign !== e.id
      )
        throw catalogued(
          "E0201",
          "moves.setterKeeps",
          [this.receivers().placeText(e.target)],
          e.start,
          e.end,
        );
      return result;
    }
    if (this.typing().isCopy(result)) return result;
    this.expecting().borrowsAt(e, [cloneExpr(e.target)]);
    return this.ctx.tables().typing.refType(result, true);
  }

  // `x += y` or `x++` on a brand, whose result `gives` is one only through `as`, with the
  // assignment to write in its place.
  madeWithAs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" | "update" }>>,
    gives: Type,
    brand: Type,
  ): CompileError {
    const to = this.receivers().placeText(
      e.kind === "update" ? e.operand : e.target,
    );
    const by = e.kind === "update" ? "1" : operandText(e.value);
    return catalogued(
      "E0103",
      "expr.updateBrand",
      [
        e.op,
        this.typing().show(gives),
        this.typing().show(brand),
        `${to} = (${to} ${e.op.slice(0, e.kind === "update" ? 1 : -1)} ${by})`,
      ],
      e.start,
      e.end,
    );
  }

  // Refuses a place found through a check of a union that `ran`, evaluated since, may have ended:
  // the union may hold another member by the time the place is used.
  /** @throws {CompileError} */
  stillNarrowed(this: Mut<this>, written: Ref<Expr>, ran: Ref<Expr>): void {
    const now = this.ctx.tables().rewrites.getExpr(written.id);
    const e: Ref<Expr> = now !== undefined ? now : written;
    if (
      e.kind === "nonNull" ||
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "unsafe"
    ) {
      this.stillNarrowed(e.expr, ran);
      return;
    }
    // A type with a name of its own, such as `string`, is laid out alike however it is narrowed.
    let lost = false;
    if (e.kind === "ident") {
      const id = this.ctx.held().locals.get(e);
      if (id !== undefined) {
        const declared = this.ctx.view().arenas.localOf(id).type;
        lost =
          typeof declared !== "string" &&
          this.ctx.held().types.get(e) !== declared &&
          this.ctx.narrowed(id) === undefined;
      }
    } else if (
      e.kind === "member" &&
      this.ctx.instance().narrowedFields?.has(e) === true &&
      this.ctx.narrowedField(e) === undefined
    ) {
      const object = this.ctx
        .tables()
        .typing.lower(this.ctx.held().types.get(e.object) ?? "void");
      const r = recOf(this.typing(), object);
      const holder =
        r?.kind === "ref" ? this.ctx.tables().typing.lower(r.to) : object;
      lost =
        typeof holder === "string" ||
        typeof this.typing().field(holder, e.name)?.type !== "string";
    }
    if (lost) {
      let out = catalogued(
        "E0109",
        "expr.narrowingEnded",
        [this.receivers().placeText(e)],
        ran.start,
        ran.end,
      );
      this.ctx.explainsLost(e, out);
      throw out;
    }
    if (e.kind === "index" || e.kind === "member")
      this.stillNarrowed(e.object, ran);
    // A call in the place runs once the value is there.
    else if (e.kind === "call") {
      if (e.callee.kind === "member") this.stillNarrowed(e.callee.object, ran);
      for (const a of e.args) this.stillNarrowed(a, ran);
    }
  }

  // The first value assigned to a `let` with neither a type nor a value gives its type, widened
  // as `let x = v` widens it; the pass ends there and the body is checked again with it.
  /** @throws {CompileError} */
  private typesFirst(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
    place: Ref<Expr>,
  ): Type {
    const assigned = this.ctx.value(e.value);
    const widened = this.typing().widenLet(assigned);
    const array = recOf(this.typing(), widened);
    if (array?.kind === "array" && array.element === "never")
      throw new CompileError(
        "E0104",
        `an empty array needs a type to say what it will hold, like 'let ${placeName(place)}: string[]'`,
        e.value.start,
        e.value.end,
      );
    this.ctx.typedFirst(place, widened);
    return widened;
  }

  // The declared type of a variable or field holding a type parameter.
  beforeChecks(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    let declared: Type | undefined = undefined;
    if (e.kind === "ident") {
      const id = this.ctx.held().locals.get(e);
      if (id !== undefined) declared = this.ctx.view().arenas.localOf(id).type;
    } else if (e.kind === "member") {
      const object = this.ctx.held().types.get(e.object);
      const r = recOf(this.typing(), object);
      const of = r?.kind === "ref" ? r.to : object;
      if (of !== undefined && typeof of !== "string")
        declared = this.typing()
          .fieldsOf(of)
          .find((f) => f.name === e.name)?.type;
    }
    if (declared === undefined) return undefined;
    const r = recOf(this.typing(), declared);
    const whole = r?.kind === "ref" ? r.to : declared;
    const u = recOf(this.typing(), whole);
    const members = u?.kind === "union" ? u.members.slice() : [whole];
    return members.some((m) => recOf(this.typing(), m)?.kind === "param")
      ? declared
      : undefined;
  }

  // Whether `whole` is a type parameter that stands, in this instance, for `part` or a union
  // `part` goes into, as a value of it narrowed to one member does.
  standsFor(this: Mut<this>, whole: Type, part: Type): boolean {
    const r = recOf(this.typing(), whole);
    if (r === undefined || r.kind !== "param" || r.concrete === undefined)
      return false;
    if (this.ctx.tables().typing.fits(part, whole)) return true;
    const held = this.ctx.tables().typing.lower(whole);
    if (kindOf(this.typing(), held) !== "union") return false;
    for (const m of this.partsOf(part))
      if (
        this.ctx.tables().typing.membersFor(m, held as UnionType).length === 0
      )
        return false;
    return true;
  }

  // Whether `e` meets a union, or a reference to one, that something the second side holds goes into
  // as a member the first never is, so that making it the first's type would lose which it was.
  meetsApart(this: Mut<this>, e: Ref<Expr>, a: Type, b: Type): boolean {
    const wanted = this.ctx.exprsState.wanted.get(e);
    if (wanted === undefined) return false;
    const met = this.ctx.tables().typing.unfold(wanted);
    const lent = this.pointee(met);
    const to = this.ctx.tables().typing.unfold(lent);
    if (kindOf(this.typing(), to) !== "union") return false;
    let held: Type[] = [];
    let second = false;
    let apart = false;
    for (const side of [a, b]) {
      const whole = this.ctx.tables().typing.unfold(side);
      const r = recOf(this.typing(), whole);
      const parts = (r?.kind === "union" ? r.members : [whole]).filter(
        (m) => m !== "null",
      );
      if (parts.length === 0) return false;
      for (const m of parts) {
        const part = this.pointee(m);
        const into = this.ctx.tables().typing.membersFor(part, to as UnionType);
        if (into.length !== 1) return false;
        if (!second) held.push(into[0]!);
        else if (!held.includes(into[0]!)) apart = true;
      }
      second = true;
    }
    return apart;
  }

  // Whether the place `e` meets is declared as one type, so fields it doesn't have aren't wanted.
  private meetsOne(this: Mut<this>, e: Ref<Expr>): boolean {
    const wanted = this.ctx.exprsState.wanted.get(e);
    if (wanted === undefined) return false;
    const met = this.ctx.tables().typing.unfold(wanted);
    const lent = this.pointee(met);
    const to = this.ctx.tables().typing.unfold(lent);
    return kindOf(this.typing(), to) !== "union";
  }

  // Whether making `part`, a side of `e`, a `whole` loses fields that nothing asked to lose.
  shedsUnasked(
    this: Mut<this>,
    e: Ref<Expr>,
    part: Type,
    whole: Type,
  ): boolean {
    if (this.meetsOne(e)) return false;
    const from = this.pointee(part);
    const into = this.pointee(whole);
    return this.ctx.tables().typing.sheds(from, into);
  }

  // Whether `given`, of type `from`, loses a field where it is made a `to`. A literal takes the
  // number and literal types of the member it names, so its fields are followed one by one.
  private sheds(
    this: Mut<this>,
    given: Ref<Expr>,
    from: Type,
    to: Type,
  ): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.shedsNow(now, from, to)
      : this.shedsNow(given, from, to);
  }

  private shedsNow(
    this: Mut<this>,
    e: Ref<Expr>,
    from: Type,
    to: Type,
  ): boolean {
    if (e.kind === "conditional")
      return this.shedsArm(e.then, to) || this.shedsArm(e.else, to);
    if (e.kind === "match" && writesObject(e))
      return e.arms.some((a) =>
        a.body.kind === "block"
          ? armReturns(a.body).some((x) => this.shedsArm(x, to))
          : this.shedsArm(a.body, to),
      );
    const element = this.literalElement(e, to);
    if (e.kind === "array" && element !== undefined)
      return e.elements.some(
        (x) =>
          x !== undefined && x.kind !== "spread" && this.shedsArm(x, element),
      );
    const into = this.literalMember(e, to);
    if (
      e.kind === "object" &&
      into !== undefined &&
      isObjectType(this.typing(), from)
    ) {
      const fields = this.typing().rec(from).fields.slice();
      for (const f of fields) {
        const want = this.typing().field(into, f.name)?.type;
        if (want === undefined) return true;
        const value = this.fieldValue(e, f.name);
        const lost =
          value !== undefined
            ? this.sheds(value, f.type, want)
            : this.ctx.tables().typing.sheds(f.type, want);
        if (lost) return true;
      }
      return false;
    }
    return this.ctx.tables().typing.sheds(this.pointee(from), to);
  }

  private shedsArm(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    const from = this.ctx.held().types.get(e);
    return from !== undefined && this.sheds(e, from, to);
  }

  // The object type a literal takes where it meets `to`: that type, or the one member it names.
  private literalMember(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Type,
  ): ObjectType | undefined {
    if (e.kind !== "object") return undefined;
    const met = this.ctx.tables().typing.unfold(to);
    if (kindOf(this.typing(), met) === "object") return met as ObjectType;
    return this.expecting().memberNamed(e, met);
  }

  // What each element of an array literal meets where the literal meets `to`: the element of that
  // array type, or of a union's only one.
  private literalElement(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Type,
  ): Type | undefined {
    if (
      e.kind !== "array" ||
      e.elements.some((x) => x === undefined || x.kind === "spread")
    )
      return undefined;
    const met = this.ctx.tables().typing.unfold(to);
    let arrays: Type[] = [];
    for (const m of membersOf(this.typing(), met))
      if (isArray(this.typing(), m)) arrays.push(m);
    return arrays.length === 1
      ? this.typing().rec(arrays[0]! as ArrayType).element
      : undefined;
  }

  // The value an object literal writes for a field, unless a spread or a shorthand gives it.
  private fieldValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    name: string,
  ): Expr | undefined {
    const i = this.coercion().winner(e, name);
    if (i === undefined) return undefined;
    const p: Ref<ObjectProp> = e.props[i]!;
    return p.kind === "property" ? cloneExpr(p.value) : undefined;
  }

  // A literal fallback made the union the `??` meets, which gives each of its fields the type
  // declared for it. Undefined when that isn't a union holding both sides whole.
  /** @throws {CompileError} */
  private asDeclared(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    inner: Type,
    fallback: Type,
  ): Type | undefined {
    const wanted = this.ctx.exprsState.wanted.get(e);
    if (wanted === undefined || !this.writesLiteral(e.right)) return undefined;
    const met = this.ctx.tables().typing.unfold(wanted);
    const lent = this.pointee(met);
    const all = this.ctx.tables().typing.unfold(lent);
    if (kindOf(this.typing(), all) !== "union") return undefined;
    const to = this.receivers().held(all as UnionType);
    const present = this.pointee(inner);
    if (
      kindOf(this.typing(), to) !== "union" ||
      !this.ctx.tables().typing.fits(present, to) ||
      this.ctx.tables().typing.sheds(present, to) ||
      this.sheds(e.right, fallback, to)
    )
      return undefined;
    let before = new Map<usize, Noted>();
    noteBelow(this.ctx, { of: "expr", node: e.right }, before);
    const stored = this.ctx.told().stores.size;
    try {
      this.ctx.coerceAs(e.right, fallback, to, "expr.typeNotAssignable", []);
      return to;
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
    }
    restoreBelow(this.ctx, { of: "expr", node: e.right }, before);
    restoreStores(this.ctx, stored);
    return undefined;
  }

  private writesLiteral(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) return now.kind === "array" || writesObject(now);
    return given.kind === "array" || writesObject(given);
  }

  // Whether `whole` is a plain object type `part` fits whose fields are all among its own.
  holdingAll(this: Mut<this>, whole: Type, part: Type): boolean {
    const w = recOf(this.typing(), whole);
    const p = recOf(this.typing(), part);
    if (
      w === undefined ||
      p === undefined ||
      w.kind !== "object" ||
      p.kind !== "object" ||
      this.typing().isTuple(whole) ||
      this.typing().isTuple(part)
    )
      return false;
    return (
      p.fields.every((f) => w.fields.some((g) => g.name === f.name)) &&
      this.ctx.tables().typing.fits(part, whole)
    );
  }

  // A field read through a reference loads what it points to.
  private loadThrough(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    object: Type,
    through: Type,
  ): void {
    if (object !== through) this.ctx.coercions().set(e.object, object);
  }

  /** @throws {CompileError} */
  adaptFields(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    given: Type,
    keeping: boolean = false,
  ): Type {
    let to = this.ctx.tables().typing.unfolded(given);
    if (e.kind !== "object") return type;
    // An object literal meeting a union adapts to the member it names, then joins the union.
    const named = this.expecting().memberNamed(e, to);
    if (named !== undefined) to = named;
    else {
      const u = recOf(this.typing(), to);
      if (u?.kind === "union") {
        let matching: InterfaceType[] = [];
        for (const member of u.members) {
          const m = this.typing().unfold(member);
          if (
            kindOf(this.typing(), m) === "interface" &&
            e.props.every(
              (p) =>
                p.kind !== "property" ||
                typeof p.key !== "string" ||
                this.typing().field(m as InterfaceType, p.key) !== undefined,
            )
          )
            matching.push(m as InterfaceType);
        }
        if (matching.length === 1) to = matching[0]!;
      }
    }
    if (
      typeof to === "string" ||
      (this.typing().kindOf(to) !== "object" &&
        this.typing().kindOf(to) !== "class" &&
        this.typing().kindOf(to) !== "interface")
    )
      return type;
    return this.adaptProps(e, type, to, keeping);
  }

  /** @throws {CompileError} */
  private adaptProps(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    type: Type,
    to: Exclude<Type, string>,
    keeping: boolean,
  ): Type {
    // Only a property no later part unconditionally replaces gives its field, so only that one adapts.
    let winners: usize[] = [];
    for (let i: usize = 0; i < e.props.length; i++) {
      const key = propertyKey(e.props[i]!);
      if (key !== undefined && !this.coercion().replacedAfter(e, key, i))
        winners.push(i);
    }
    let changed = false;
    for (const i of winners)
      if (this.adaptProp(e.props[i]!, to, keeping)) changed = true;
    if (!changed || !isObjectType(this.typing(), type)) return type;
    const original = this.typing().rec(type).fields.slice();
    let fields: Field[] = [];
    for (const f of original) {
      let found: usize | undefined = undefined;
      for (const i of winners)
        if (found === undefined && propertyKey(e.props[i]!) === f.name)
          found = i;
      if (found === undefined) {
        fields.push({ ...f });
      } else {
        const adapted = this.propInto(e.props[found]!, to, f.name);
        const extras = this.coercion().optionalSpreadTypesAfter(
          e,
          f.name,
          found,
        );
        const combined =
          extras.length === 0
            ? adapted
            : this.ctx.tables().typing.unionType([adapted, ...extras]);
        fields.push({ ...f, type: combined });
      }
    }
    // A tuple stays one, its rest taken from its adapted array.
    let rest: Type | undefined = undefined;
    let seen = false;
    for (const f of fields) {
      if (seen || f.name !== "...") continue;
      seen = true;
      const r = recOf(this.typing(), f.type);
      if (r !== undefined && r.kind === "array") rest = r.element;
    }
    const required = this.typing().rec(type).required;
    const match = this.typing().rec(type).match === true;
    let remade: ObjectType;
    if (this.typing().isTuple(type) && !match) {
      const tail = tupleTail(fields.clone());
      const elements = tupleElements(fields);
      const count = elements.length;
      remade = this.ctx
        .tables()
        .typing.tupleType(elements, required ?? count, rest, false, tail);
    } else {
      remade = this.ctx.tables().typing.objectType(fields);
      // One that isn't the type it meets keeps the order it is written in; recorded on that type,
      // it would order every value of it.
      if (keeping && remade !== to) {
        const sorted = this.typing().rec(remade).fields.slice();
        const written = this.typing().inDeclaredOrder(type, sorted);
        remade = this.ctx.tables().typing.objectType(written);
      }
    }
    this.ctx.types().set(e, remade);
    return remade;
  }

  // Adapts a winning property to the field it meets; whether its type changed. When `keeping`, a
  // value whose own type says more than its numbers' kinds or its empty arrays' elements keeps it.
  /** @throws {CompileError} */
  private adaptProp(
    this: Mut<this>,
    p: Ref<ObjectProp>,
    to: Exclude<Type, string>,
    keeping: boolean,
  ): boolean {
    if (p.kind !== "property") return false;
    const key = propertyKey(p);
    if (key === undefined) return false;
    const want = this.typing().field(to, key)?.type;
    const have = this.ctx.held().types.get(p.value)!;
    // A string literal widened for the object keeps its literal type where one is wanted.
    if (
      want !== undefined &&
      want !== "string" &&
      this.ctx.held().coercions.get(p.value) === "string" &&
      this.ctx.tables().typing.fits(have, want)
    ) {
      this.ctx.coercions().delete(p.value);
      return true;
    }
    if (want === undefined || have === want) return false;
    if (keeping && p.value.kind !== "object")
      return this.losesNothing(have, want) && this.adaptOrKeep(p.value, want);
    // A value a check narrowed goes back into the type parameter the field is declared as.
    if (this.standsFor(want, have)) {
      const key = "expr.typeNotAssignable";
      this.ctx.coerceAs(p.value, have, want, key, []);
      return this.ctx.held().coercions.has(p.value);
    }
    // A `?:` of object literals meets the field's union side by side, as it would alone.
    const value: Ref<Expr> = p.value;
    if (
      value.kind === "conditional" &&
      this.typing().kindOf(want) === "union" &&
      writesObject(value) &&
      this.ctx.tables().typing.fits(have, want)
    ) {
      this.coercion().coerceSides(value, want, "");
      this.ctx.types().set(value, want);
      return true;
    }
    if (
      value.kind === "match" &&
      this.typing().kindOf(want) === "union" &&
      writesObject(value) &&
      this.ctx.tables().typing.fits(have, want)
    ) {
      this.coercion().coerceArms(value, want, "");
      this.ctx.types().set(value, want);
      return true;
    }
    // An array literal meeting a union becomes the union's array, which then joins the union.
    const adapted = this.ctx.adapt(p.value, want)
      ? want
      : (this.adaptUnionNumber(p.value, have, want) ??
        (this.builtins().literalArray(p.value, have, want)
          ? this.ctx.held().types.get(p.value)!
          : this.adaptFields(p.value, have, want, keeping)));
    if (adapted === have) return false;
    this.ctx.types().set(p.value, adapted);
    return true;
  }

  // A number literal meeting a union with a single numeric member adopts that member's type.
  /** @throws {CompileError} */
  private adaptUnionNumber(
    this: Mut<this>,
    e: Ref<Expr>,
    have: Type,
    want: Type,
  ): Type | undefined {
    const unfolded = this.ctx.tables().typing.unfolded(want);
    const pr = recOf(this.typing(), unfolded);
    const target =
      pr !== undefined && pr.kind === "param" && pr.concrete !== undefined
        ? this.ctx.tables().typing.lower(unfolded)
        : unfolded;
    const r = recOf(this.typing(), target);
    if (r === undefined || r.kind !== "union") return undefined;
    if (r.members.includes(have)) return undefined;
    const numbers = numberMembers(this.ctx.tables().typing, target);
    if (numbers.length !== 1) return undefined;
    return this.ctx.adapt(e, numbers[0]!) ? numbers[0]! : undefined;
  }

  // Whether `have` differs from `want`, or from a member of it, only in its numbers' kinds and what
  // its empty arrays hold.
  private losesNothing(this: Mut<this>, have: Type, want: Type): boolean {
    if (have === want || have === "never") return true;
    if (isNumeric(have) && isNumeric(want)) return true;
    if (kindOf(this.typing(), have) === "union") {
      const members = this.typing()
        .rec(have as UnionType)
        .members.slice();
      for (const m of members) if (!this.losesNothing(m, want)) return false;
      return true;
    }
    if (kindOf(this.typing(), want) === "union") {
      const members = this.typing()
        .rec(want as UnionType)
        .members.slice();
      for (const m of members) if (this.losesNothing(have, m)) return true;
      return false;
    }
    if (isArray(this.typing(), have) && isArray(this.typing(), want)) {
      const element = this.typing().rec(have).element;
      const met = this.typing().rec(want).element;
      return this.losesNothing(element, met);
    }
    if (
      !isObjectType(this.typing(), have) ||
      !isObjectType(this.typing(), want)
    )
      return false;
    const fields = this.typing().rec(have).fields.slice();
    const met = this.typing().rec(want).fields.slice();
    if (fields.length !== met.length) return false;
    for (let i: usize = 0; i < fields.length; i++) {
      const f: Ref<Field> = fields[i]!;
      const m: Ref<Field> = met[i]!;
      if (f.name !== m.name || !this.losesNothing(f.type, m.type)) return false;
    }
    return true;
  }

  // Makes a literal's value a `want`, or leaves it as it was where it can't be one; whether it did.
  /** @throws {CompileError} */
  private adaptOrKeep(this: Mut<this>, e: Ref<Expr>, want: Type): boolean {
    let before = new Map<usize, Noted>();
    noteBelow(this.ctx, { of: "expr", node: e }, before);
    try {
      const have = this.ctx.held().types.get(e)!;
      if (this.ctx.adapt(e, want)) {
        this.ctx.types().set(e, want);
        return true;
      }
      const unionNumber = this.adaptUnionNumber(e, have, want);
      if (unionNumber !== undefined) {
        this.ctx.types().set(e, unionNumber);
        return true;
      }
      if (this.builtins().literalArray(e, have, want)) return true;
    } catch (err) {
      if (!(err instanceof CompileError)) throw err;
    }
    restoreBelow(this.ctx, { of: "expr", node: e }, before);
    return false;
  }

  // A property's value's type, as converted where it goes. One converted to what a type parameter
  // stands for is the parameter, whose brands that conversion doesn't name.
  private propInto(
    this: Mut<this>,
    p: Ref<ObjectProp>,
    to: Exclude<Type, string>,
    name: string,
  ): Type {
    const held = this.propType(p);
    const want = this.typing().field(to, name)?.type;
    if (want === undefined || kindOf(this.typing(), want) !== "param")
      return held;
    return this.ctx.tables().typing.lower(want) === held ? want : held;
  }

  // A property's value's type, as converted where it goes.
  private propType(this: Mut<this>, p: Ref<ObjectProp>): Type {
    if (p.kind !== "property") return "void";
    const coerced = this.ctx.held().coercions.get(p.value);
    return coerced !== undefined
      ? coerced
      : this.ctx.held().types.get(p.value)!;
  }

  // `**` raises an integer to a `u32` power, like Rust's `pow`, and a float to a float power of
  // its own type, like `powf`. A literal base takes its type from the exponent's only when that
  // is a float.
  /** @throws {CompileError} */
  power(
    this: Mut<this>,
    base: Ref<Expr>,
    left: Type,
    exponent: Ref<Expr>,
    right: Type,
    at: Ref<Expr>,
  ): Type {
    if (this.typing().isPoison(left)) return left;
    if (this.typing().isPoison(right)) return right;
    // A bigint's exponent is a bigint, as in JavaScript.
    if (left === "bigint" || right === "bigint")
      return binaryType(this.ctx.tables().typing, "*", left, right, {
        start: at.start,
        end: at.end,
      });
    if (isFloat(right) && left !== right && this.ctx.adapt(base, right))
      left = right;
    // A power of literals alone may still become a float where it is written, so an exponent
    // a u32 can't hold waits to see.
    if (
      isInteger(left) &&
      right !== "u32" &&
      this.ctx.literalOnly(base, false) &&
      this.ctx.literalOnly(exponent, false)
    ) {
      try {
        if (this.ctx.adapt(exponent, "u32")) right = "u32";
      } catch {
        this.ctx.exprsState.powers.push([cloneExpr(at), cloneExpr(exponent)]);
        return left;
      }
    }
    if (isInteger(left) && right !== "u32" && this.ctx.adapt(exponent, "u32"))
      right = "u32";
    if (isFloat(left) && left !== right && this.ctx.adapt(exponent, left))
      right = left;
    if (isInteger(left) && right !== "u32") {
      throw catalogued(
        "E0110",
        "expr.integerPowerU32",
        [this.typing().show(right)],
        exponent.start,
        exponent.end,
      );
    }
    if (!isNumeric(left) || (isFloat(left) && left !== right)) {
      throw catalogued(
        "E0103",
        "expr.powerOperands",
        [this.typing().show(left), this.typing().show(right)],
        at.start,
        at.end,
      );
    }
    return left;
  }

  // `a ?? b` is what `a` holds, or `b` when `a` is empty, which only then runs. With an Option
  // for `b`, the result may still be empty.
  /** @throws {CompileError} */
  orElse(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): Type {
    const left = this.ctx.read(e.left);
    if (this.typing().isPoison(left)) {
      this.ctx.value(e.right);
      return left;
    }
    // A destructuring default in a generic instance meets the Option, or the null, its type
    // parameter is, in a declaration too when the instance lowers a body of its own.
    const held = this.ctx.tables().typing.lowerKeepingBrands(left, true);
    const part =
      this.ctx.view().unusedDefaults.has(e) ||
      (this.typing().kindOf(left) === "param" &&
        (this.typing().isOption(held) || held === "null"));
    const rawOption = part ? held : left;
    const option = this.ctx.tables().typing.unfolded(rawOption);
    if (option !== rawOption && !part) this.ctx.coercions().set(e.left, option);
    // A default a destructuring assignment adds is only for an Option's absence.
    // Its default is still checked, as TypeScript checks it.
    const loweredOption = this.ctx.tables().typing.lower(option);
    if (!this.typing().isOption(loweredOption) && part) {
      this.ctx.value(e.right);
      return option;
    }
    // A call a chain may skip, giving what a type parameter standing for `void` does, gives nothing
    // either way.
    if (loweredOption === "void" && voidStands(this.ctx)) {
      this.ctx.value(e.right);
      return "null";
    }
    // An unknown may hold null, and is still an unknown once a default replaces it.
    const unknown = this.typing().isUnknown(option);
    if (!this.typing().isOption(option) && !unknown)
      throw catalogued(
        "E0108",
        "expr.nullishNever",
        [this.typing().show(option)],
        e.left.start,
        e.left.end,
      );
    const inner = unknown ? option : this.receivers().held(option as UnionType);
    // A parameter's default is checked as an argument for it would be; a nullable one's is null.
    const declared = this.ctx.view().fallbacks.get(e);
    if (declared !== undefined) {
      const resolved = this.ctx.resolveType(declared);
      const to = holdsNull(this.ctx.tables().typing, resolved) ? option : inner;
      this.ctx.expect(e.right, to);
      const fallback = this.ctx.value(e.right);
      this.ctx.coerceAs(e.right, fallback, to, "expr.defaultNotAssignable", []);
      return to;
    }
    if (part && !unknown) this.ctx.expect(e.right, inner);
    let fallback = this.ctx.value(e.right);
    // A `[]` or a number in a literal takes the first side's field's type.
    if (e.right.kind === "object")
      fallback = this.adaptFields(e.right, fallback, this.pointee(inner), true);
    if (
      !this.ctx.tables().typing.fits(fallback, inner) &&
      !this.adaptable(e.right, inner)
    )
      fallback = this.expecting().asCast(e.right, fallback, [inner]);
    const apart = this.meetsApart(
      e,
      this.pointee(inner),
      this.pointee(fallback),
    );
    // A fallback that would lose fields as the first side's type gives the union of the two.
    // One with no such union is the first side's type.
    if (
      apart ||
      (!unknown &&
        !part &&
        !this.meetsOne(e) &&
        this.sheds(e.right, fallback, this.pointee(inner)))
    ) {
      const widened =
        this.asDeclared(e, inner, fallback) ??
        this.orEither(e, inner, fallback);
      if (widened !== undefined) return widened;
    }
    // An Option of a reference takes a place to lend as its fallback, and an array or object
    // literal, `[]` among them, takes the shape of what the Option holds.
    if (
      !this.ctx.instance().concrete &&
      isRefType(this.typing(), inner) &&
      isRefType(this.typing(), fallback) &&
      this.typing().rec(inner).mutable &&
      this.typing().rec(fallback).mutable
    ) {
      const bound = paramBound(this.typing(), this.typing().rec(fallback).to);
      if (
        bound !== undefined &&
        this.ctx.tables().typing.lower(bound) ===
          this.ctx.tables().typing.lower(this.typing().rec(inner).to)
      )
        return inner;
    }
    const to =
      this.ctx.tables().typing.fits(fallback, inner) ||
      this.adaptable(e.right, inner) ||
      this.shapeable(e.right, inner) ||
      (isRefType(this.typing(), inner) &&
        (this.ctx.tables().typing.fits(fallback, this.typing().rec(inner).to) ||
          this.shapeable(e.right, this.typing().rec(inner).to) ||
          (!this.typing().rec(inner).mutable &&
            isRefType(this.typing(), fallback) &&
            this.ctx
              .tables()
              .typing.fits(
                this.typing().rec(fallback).to,
                this.typing().rec(inner).to,
              ))))
        ? inner
        : option;
    // A fallback of another type makes the union of the two, as TypeScript types it. A default
    // a destructuring assignment adds meets its target's type, so it must fit what the Option holds.
    // One that converts to the Option, as an empty array or a place an Option of a reference
    // lends does, stays the Option.
    if (
      to === option &&
      !unknown &&
      !part &&
      !this.ctx.tables().typing.fits(fallback, option)
    ) {
      // A side of a choice may have been converted before another one turned out not to fit.
      let before = new Map<usize, Noted>();
      noteBelow(this.ctx, { of: "expr", node: e.right }, before);
      const stored = this.ctx.told().stores.size;
      try {
        // An object literal or any non-null fallback is checked against what the Option holds.
        const into =
          e.right.kind === "object" ||
          !holdsNull(this.ctx.tables().typing, fallback)
            ? inner
            : to;
        this.ctx.coerceAs(
          e.right,
          fallback,
          into,
          "expr.optionHoldsNotAssignable",
          [this.typing().show(option)],
        );
        return into;
      } catch (err) {
        if (!(err instanceof CompileError)) throw err;
      }
      restoreBelow(this.ctx, { of: "expr", node: e.right }, before);
      restoreStores(this.ctx, stored);
      const widened = this.orEither(e, inner, fallback);
      if (widened !== undefined) return widened;
    }
    this.ctx.coerceAs(e.right, fallback, to, "expr.optionHoldsNotAssignable", [
      this.typing().show(option),
    ]);
    return to;
  }

  // What a reference points to, or the type itself.
  pointee(t: Type): Type {
    return isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
  }

  // The union of what an Option holds, read through a reference, and a fallback of another type;
  // undefined for a side no union holds, which keeps the fallback's error.
  /** @throws {CompileError} */
  private orEither(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    inner: Type,
    fallback: Type,
  ): Type | undefined {
    const present = this.pointee(inner);
    // What is only moved can't be copied out of a reference, so a side lending one has no union.
    for (const t of [inner, fallback])
      if (
        isRefType(this.typing(), t) &&
        this.ctx.tables().typing.holdsMoveOnly(this.typing().rec(t).to)
      )
        return undefined;
    const given = this.coercion().loaded(e.right, fallback);
    for (const t of [present, given]) {
      const kind = this.ctx.tables().typing.kindOf(t);
      if (
        t === "void" ||
        kind === "closure" ||
        kind === "interface" ||
        kind === "generator" ||
        // A parameter's value goes in one only to keep fields it would lose as the first type.
        (kind === "param" && !this.ctx.tables().typing.sheds(t, present))
      )
        return undefined;
    }
    const union = this.ctx.tables().typing.unionType([present, given]);
    this.ctx.coerceAs(e.right, given, union, "expr.typeNotAssignable", []);
    return union;
  }

  // Whether an expression of only literals could take this number type.
  private adaptable(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.adaptableNow(now, to)
      : this.adaptableNow(given, to);
  }

  // A `?:` or match of only literals takes it too, as `adaptNow` gives it.
  private adaptableNow(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    if (!isNumeric(to)) return false;
    const floats = isFloat(to);
    if (e.kind === "conditional")
      return (
        this.ctx.literalOnly(e.then, floats) &&
        this.ctx.literalOnly(e.else, floats)
      );
    if (e.kind === "match") {
      for (const a of e.arms)
        if (a.body.kind === "block" || !this.ctx.literalOnly(a.body, floats))
          return false;
      return true;
    }
    return this.ctx.literalOnly(e, floats);
  }

  // Whether a literal takes the shape of this type, as `[]` does any array's.
  private shapeable(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    const now = tb.rewrites.rewritten(given);
    const types = tb.arenas.instanceOf(checking).types.clone();
    return now !== undefined
      ? literalShape(tb.typing, now, to, types) !== undefined
      : literalShape(tb.typing, given, to, types) !== undefined;
  }

  // `v === null` and `v === undefined` test a JsValue for JS's two empty values, which Fish's one
  // empty value can't tell apart.
  /** @throws {CompileError} */
  jsEmpty(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Type | undefined {
    const first = this.jsEmptySide(e, e.left, e.right);
    if (first !== "next") return first;
    const second = this.jsEmptySide(e, e.right, e.left);
    return second !== "next" ? second : undefined;
  }

  // One side of the test: "next" when `other` isn't empty, so the other side is tried.
  /** @throws {CompileError} */
  private jsEmptySide(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    subject: Ref<Expr>,
    other: Ref<Expr>,
  ): Type | "next" | undefined {
    if (!writtenEmpty(other, this.ctx.locals())) return "next";
    const t = this.ctx.value(subject);
    this.ctx.exprsState.once.add(subject.id);
    if (
      !this.typing().isPlainJs(
        isRefType(this.typing(), t) ? this.typing().rec(t).to : t,
      )
    )
      return undefined;
    this.ctx.exprsState.once.delete(subject.id);
    this.ctx.value(other);
    const test: [Expr, "null" | "undefined"] = [
      cloneExpr(subject),
      other.kind === "null" ? "null" : "undefined",
    ];
    let instance = this.ctx.instance();
    if (instance.jsEmptyTests === undefined)
      instance.jsEmptyTests = new NodeMap<Expr, [Expr, "null" | "undefined"]>();
    instance.jsEmptyTests?.setId(e.id, test);
    return "boolean";
  }

  // The class `new.target` stands for in the current body, or undefined outside a constructor.
  // Arrow functions inside a constructor inherit the enclosing constructor's `new.target`.
  newTargetClass(this: Mut<this>): ClassType | undefined {
    let cur: InstanceId | undefined = this.ctx.instance().id;
    const arenas: Ref<Arenas> = this.ctx.view().arenas;
    while (cur !== undefined) {
      const inst = arenas.instanceOf(cur);
      const body = bodyOf(arenas, inst);
      if (body.self !== undefined) {
        if (!body.self.constructor) return undefined;
        return (
          (inst.bindings.get(NEW_TARGET) as ClassType | undefined) ??
          body.self.type
        );
      }
      if (body.closure !== undefined && body.closure.self === undefined) {
        cur = body.closure.parent;
        continue;
      }
      return undefined;
    }
    return undefined;
  }

  // `new.target === C`, `C === new.target`, and their `!==` forms, resolved while compiling.
  /** @throws {CompileError} */
  newTargetComparison(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): Type | undefined {
    const leftMeta = e.left.kind === "meta" && e.left.name === "new.target";
    const rightMeta = e.right.kind === "meta" && e.right.name === "new.target";
    if (!leftMeta && !rightMeta) return undefined;
    const meta: Ref<Expr> = leftMeta ? e.left : e.right;
    const other: Ref<Expr> = leftMeta ? e.right : e.left;
    const target = this.newTargetClass();
    if (target === undefined)
      throw catalogued(
        "E0407",
        "expr.newTargetOutside",
        [],
        meta.start,
        meta.end,
      );
    if (
      other.kind !== "ident" ||
      this.ctx.lookup(other.name, undefined) !== undefined
    )
      throw catalogued(
        "E0109",
        "expr.newTargetNotClass",
        [],
        other.start,
        other.end,
      );
    const concrete = this.ctx.classes().get(other.name);
    const generic =
      concrete === undefined ? this.ctx.definedClass(other.name) : undefined;
    if (concrete === undefined && generic === undefined)
      throw catalogued(
        "E0109",
        "expr.newTargetNotClass",
        [],
        other.start,
        other.end,
      );
    const same =
      concrete !== undefined
        ? target === this.ctx.view().arenas.classOf(concrete).type
        : this.typing().rec(target).generic?.name === other.name;
    const result = e.op === "===" ? same : !same;
    let instance = this.ctx.instance();
    if (instance.newTargets === undefined)
      instance.newTargets = new NodeMap<Expr, boolean | string>();
    instance.newTargets?.setId(e.id, result);
    return "boolean";
  }

  // `new.target.name`, resolved to the most-derived class's name while compiling.
  /** @throws {CompileError} */
  private newTargetMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Type {
    const target = this.newTargetClass();
    if (target === undefined)
      throw catalogued(
        "E0407",
        "expr.newTargetOutside",
        [],
        e.object.start,
        e.object.end,
      );
    if (e.optional || e.name !== "name")
      throw catalogued("E0801", "expr.newTargetUse", [], e.start, e.end);
    const rec = this.typing().rec(target);
    const name = rec.generic !== undefined ? rec.generic.name : rec.name;
    let instance = this.ctx.instance();
    if (instance.newTargets === undefined)
      instance.newTargets = new NodeMap<Expr, boolean | string>();
    instance.newTargets?.setId(e.id, name);
    return "string";
  }

  // A compared value's type, unfolded, through a reference to it.
  unfoldedThrough(this: Mut<this>, t: Type): Type {
    const arg8747_1 = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    return this.typing().unfold(arg8747_1);
  }

  // A type parameter is compared as the type it stands for in this instance, and a union
  // holding one as the union that flattens into.
  comparedAs(this: Mut<this>, t: Type): Type {
    const r = recOf(this.typing(), t);
    const concrete =
      r !== undefined && r.kind === "param" ? r.concrete : undefined;
    if (concrete !== undefined) return this.comparedAs(concrete);
    const union = r !== undefined && r.kind === "union";
    return union && holdsArgument(this.ctx.tables().typing, t as UnionType)
      ? this.ctx.tables().typing.lower(t)
      : t;
  }

  // Whether a member of one type fits a member of the other, either way.
  membersOverlap(this: Mut<this>, a: Type, b: Type): boolean {
    const xs = membersOf(this.typing(), a);
    const ys = membersOf(this.typing(), b);
    for (const x of xs)
      for (const y of ys)
        if (
          this.ctx.tables().typing.fits(x, y) ||
          this.ctx.tables().typing.fits(y, x)
        )
          return true;
    return false;
  }

  // Why values of a type can't be compared.
  uncomparable(this: Mut<this>, t: Type): string {
    const rust = rustClassOf(this.ctx.tables().typing, t);
    if (rust !== undefined)
      return `a Rust '${rust.name}' isn't compared from Fish; compare what its methods give`;
    const r = recOf(this.typing(), t);
    if (r?.kind === "class")
      return `a class compares through 'equals(other: Ref<this>): boolean', which '${r.name}' doesn't have; add one, or '@derive(Eq)'`;
    if (r?.kind === "variant")
      return "an enum holding values compares when it has '@derive(Eq)'";
    if (r?.kind === "map")
      return `a ${r.set ? "Set" : r.dict !== undefined ? "dictionary" : "Map"} isn't compared by value; compare its entries`;
    if (r?.kind === "shared" && r.which === "Rc")
      return "it has no value equality; 'Rc.ptrEq(a, b)' tells whether two Rcs share one value";
    return "it has no value equality";
  }

  // `+` with a string on either side joins the two into a new string.
  /** @throws {CompileError} */
  join(
    this: Mut<this>,
    a: Ref<Expr>,
    left: Type,
    b: Ref<Expr>,
    right: Type,
  ): Type {
    this.joined(a, left, "'+'");
    this.joined(b, right, "'+'");
    return "string";
  }

  // A class instance written into a string is what its `toString()` gives, as in JavaScript, and
  // so is an array of what `join` writes: its elements joined with commas. A Buffer writes its text.
  /** @throws {CompileError} */
  displays(this: Mut<this>, t: Type): boolean {
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (isArray(this.typing(), held)) {
      if (this.ctx.tables().typing.typedName(held) === "Buffer") return false;
      const element = this.ctx
        .tables()
        .typing.lower(this.typing().rec(held).element);
      return joinable(this.typing(), element);
    }
    return (
      kindOf(this.typing(), t) === "class" &&
      this.ctx.declares(t as ClassType, "toString")
    );
  }

  // An operand already checked, as written into a string: itself, or its `toString()` call when
  // it is an instance with one. Either way its own check is kept for the next read of it.
  /** @throws {CompileError} */
  displayed(this: Mut<this>, x: Ref<Expr>, t: Type): Expr {
    this.ctx.exprsState.once.add(x.id);
    if (!this.displays(t)) return cloneExpr(x);
    const at = { start: x.start, end: x.end };
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(x),
      name: "toString",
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

  // A value written into a string: text, or a number or boolean written as JavaScript would.
  /** @throws {CompileError} */
  joined(this: Mut<this>, given: Ref<Expr>, type: Type, into: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.joinedNow(now, type, into);
    else this.joinedNow(given, type, into);
  }

  /** @throws {CompileError} */
  private joinedNow(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    into: string,
  ): void {
    if (this.typing().unbranded(type) !== type) {
      const arg8822_1 = this.typing().unbranded(type);
      this.joined(e, arg8822_1, into);
      return;
    }
    if (
      stringLike(this.ctx.tables().typing, type) ||
      enumText(this.ctx.tables().typing, type)
    ) {
      if (type !== "string") this.ctx.coerce(e, type, "string", "");
      return;
    }
    // A value of no type is in code an instance never reaches.
    if (
      isNumeric(type) ||
      type === "boolean" ||
      type === "bigint" ||
      type === "never" ||
      this.typing().isPoison(type)
    )
      return;
    // A union of those is written as whichever it holds, but not under an answer nothing checks yet:
    // the error has it checked.
    const held = recOf(this.typing(), type);
    if (
      held?.kind === "union" &&
      held.members.every((m) => {
        const base = this.typing().unbranded(m);
        const plain = this.typing().plainOf(base);
        return (
          isNumeric(plain) ||
          plain === "string" ||
          plain === "boolean" ||
          plain === "bigint"
        );
      }) &&
      !this.ctx.unchecked()
    )
      return;
    const hint =
      kindOf(this.typing(), type) === "class"
        ? `; give '${this.typing().show(type)}' a 'toString(): string' method to write it`
        : "";
    throw catalogued(
      "E0510",
      "expr.worksWith",
      [into, this.typing().show(type), hint],
      e.start,
      e.end,
    );
  }

  // Two operands of different number types meet as one when either is only literals. String
  // literals meet as strings, unless two different ones are compared for equality.
  /** @throws {CompileError} */
  sameNumbers(
    this: Mut<this>,
    a: Ref<Expr>,
    left: Type,
    b: Ref<Expr>,
    right: Type,
    equality = false,
  ): [Type, Type] {
    if (
      isText(this.ctx.tables().typing, left) &&
      isText(this.ctx.tables().typing, right) &&
      (!equality ||
        (left !== right && (left === "string" || right === "string")))
    ) {
      if (left !== "string") this.ctx.coerce(a, left, "string", "");
      if (right !== "string") this.ctx.coerce(b, right, "string", "");
      return ["string", "string"];
    }
    if (left === right) return [left, right];
    // A literal meeting a brand takes its base, which is what operators on a brand work in.
    const [lb, rb] = [
      this.typing().unbranded(left),
      this.typing().unbranded(right),
    ];
    if (this.ctx.adapt(b, lb)) return [left, lb];
    if (this.ctx.adapt(a, rb)) return [rb, right];
    return [left, right];
  }
}

// Whether an expression, or a side of a `?:` or an arm of a `match` it is, is an object literal.
export function writesObject(e: Ref<Expr>): boolean {
  if (e.kind === "match")
    return e.arms.some((a) =>
      a.body.kind === "block"
        ? armReturns(a.body).some((x) => writesObject(x))
        : writesObject(a.body),
    );
  if (e.kind === "conditional")
    return writesObject(e.then) || writesObject(e.else);
  return e.kind === "object";
}
