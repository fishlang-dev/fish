import { armReturns } from "./flow.fsh";
import { soaElementClass } from "./soa.fsh";
import {
  abstractIn,
  cloneSignature,
  accessorId,
  inherited,
  insideClass,
  instantiated,
  shownName,
  wholeOf,
} from "./classes.fsh";
import { catalogued, CompileError, withFixes } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type {
  BinaryOp,
  ClassNode,
  Expr,
  MatchArm,
  ObjectProp,
  Param,
  PropertyName,
  Pattern,
  PatternProp,
  Span,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import { stdModuleAt, textAt, type SourceFile } from "./program.fsh";
import { JSON_VALUE_NAME, STD_BASE } from "./std.fsh";
import {
  bindings,
  literalOf,
  made,
  matchArmsFix,
  matchArmStyle,
  missing,
  missingPatterns,
  objectFields,
  uncovered,
  type PatternTest,
  type Shape,
} from "./match.fsh";
import { fields, tagStrings } from "./resolve.fsh";
import {
  EMBEDDED,
  LIVE,
  type FutureType,
  integerInfo,
  isFloat,
  isInteger,
  isNumeric,
  bare as bareOf,
  range,
  type DynType,
  type InterfaceType,
  type RegexType,
  type Typing,
} from "./typing.fsh";
import type {
  Integer,
  Access,
  ArrayType,
  Field,
  FixedType,
  MapType,
  LiteralType,
  Numeric,
  ClassType,
  FunctionType,
  ObjectType,
  Type,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import type {
  Arenas,
  BodyId,
  ClassId,
  DynField,
  LocalId,
  Local,
  Body,
  ClassInfo,
} from "./arenas.fsh";
import type { Facts } from "./narrow.fsh";
import { PlaceFaults, Places, splitsDisposer } from "./places.fsh";
import { comparable, declareAs, testsDyns } from "./unions.fsh";
import { nextId, Rewrites, someNode } from "./nodes.fsh";
import { OBJECT_CLASS } from "./locals.fsh";
import type { Pipe } from "./awaits.fsh";
import { readsPlace } from "./bodies.fsh";
import {
  cloneClassNode,
  cloneExpr,
  clonePattern,
  idOfExpr,
  rebuiltExpr,
  withIdExpr,
} from "./rebuild.fsh";
import {
  BITWISE_OPERATORS,
  ONABORT,
  type Call,
  type Context,
  type Elements,
  LITERAL_OPERATORS,
  type PlaceRoot,
  type PlaceStep,
  type Static,
  assignedWith,
  callNode,
  cloneTypeNodes,
  computesKeys,
  contradicts,
  genericIn,
  hidesIn,
  identName,
  infoOf,
  isArray,
  isClassType,
  isFixed,
  isMapType,
  isRefType,
  keyText,
  kindOf,
  literalKey,
  makesPromise,
  membersOf,
  newNode,
  propName,
  rawTemplate,
  recOf,
  renumbered,
  spanned,
  topicEvents,
  variantNamed,
  TRIES,
  ruledOut,
} from "./context.fsh";

// What an expression is expected to be where it is written, and what it gives back there: number
// literals adapted to the type they meet, closures and enum members typed from where they go, calls'
// results and effects, `match`, `|>` and patterns.
// Whether a value is a variable, `this`, or a field or an element reached from one.
function rootedAtVariable(e: Ref<Expr>): boolean {
  if (e.kind === "member") return rootedAtVariable(e.object);
  if (e.kind === "index") return rootedAtVariable(e.object);
  return e.kind === "ident" || e.kind === "this";
}

// The `__` members of std's classes that lowering writes over a place in the program's text without one.
const LOWERED = new Set([
  "__args",
  "__awaited",
  "__bind",
  "__callCount",
  "__called",
  "__calledTimes",
  "__calledWith",
  "__calls",
  "__compared",
  "__comparedDiff",
  "__comparedText",
  "__finished",
  "__formatSubset",
  "__inlineSnapshot",
  "__inspect",
  "__lines",
  "__looped",
  "__matchCall",
  "__matchObject",
  "__matched",
  "__negated",
  "__never",
  "__nextTick",
  "__packArgs",
  "__pass",
  "__runAsync",
  "__satisfied",
  "__shown",
  "__shownDiff",
  "__shownString",
  "__snapshot",
  "__sseEvents",
  "__staticEmbedded",
  "__step",
  "__thrown",
  "__values",
  "__wsMessages",
]);

function inStd(files: Ref<SourceFile[]>, offset: usize): boolean {
  return offset >= STD_BASE || stdModuleAt(files, offset) !== undefined;
}

// The kinds a wider value loses fields to when made one, which a place declared as one asks for.
const SHEDDING = new Set<string>(["object", "array"]);

// Whether an expression gives one of several values it holds, each of its own type.
export function chooses(e: Ref<Expr>): boolean {
  if (e.kind === "nonNull" || e.kind === "unsafe") return chooses(e.expr);
  return (
    e.kind === "conditional" ||
    e.kind === "match" ||
    (e.kind === "binary" && e.op === "??")
  );
}

// Whether an expression is an object literal with methods, as lowered to an instance of its class.
export function madeLiteral(e: Ref<Expr>): boolean {
  return (
    e.kind === "new" &&
    e.callee.kind === "ident" &&
    e.callee.name.startsWith(OBJECT_CLASS)
  );
}

// Whether a pattern tests the fields or elements of what it meets.
function looksInside(p: Ref<Pattern>): boolean {
  if (p.kind === "or") return p.patterns.some((q) => looksInside(q));
  if (p.kind === "at") return looksInside(p.pattern);
  return p.kind === "object" || p.kind === "array";
}

// The union of `parts`, which `written` is, with a member standing for a union of its own opened, as
// reading a place opens it: a pattern looks among all of its members, and none is held twice.
function openedUnion(
  typing: Mut<Typing>,
  written: Type,
  parts: Ref<Type[]>,
): Type {
  const r = recOf(typing, written);
  const nested =
    r?.kind === "union" &&
    r.members.some(
      (m) =>
        kindOf(typing, m) === "recursive" &&
        kindOf(typing, typing.unfold(m)) === "union",
    );
  if (!nested) return written;
  let opened: Type[] = [];
  for (const t of parts) opened.push(typing.unfolded(t));
  return typing.unionType(opened);
}

export class Expecting<C extends Context> {
  ctx: Mut<C>;
  // Above 0 while a pattern's later alternative is checked, whose names are the first's.
  aliasing: usize = 0;
  // Whether the value being matched is reached through a shared reference.
  readsShared = false;

  constructor(ctx: Mut<C>) {
    this.ctx = ctx;
  }

  typing(): Ref<Typing> {
    return this.ctx.typing();
  }

  isCallable(this: Mut<this>, t: Type) {
    const r = recOf(this.typing(), t);
    return r?.kind === "dyn" && this.typing().callableOf.has(r.of);
  }

  // Whether a value holds a future, which an array element or a sort's order can't be.
  holdsFuture(this: Mut<this>, t: Type): boolean {
    return (
      typeof t !== "string" &&
      (this.typing().kindOf(t) === "future" ||
        this.typing().promiseElement(t) !== undefined)
    );
  }

  // An expression as checking has it so far, its redundant `!`s taken off.
  bare(this: Mut<this>, e: Ref<Expr>): Expr {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return this.bareOwned(now !== undefined ? now : cloneExpr(e));
  }

  private bareOwned(this: Mut<this>, now: Expr): Expr {
    const id = now.id;
    const off = bareOf(now);
    return off.id === id ? off : this.bare(off);
  }

  // Whether a checked place is reached through a shared reference, a `this` only read included, or
  // may be, when a choice gives it.
  sharedPlace(given: Ref<Expr>): boolean {
    const now = this.ctx.view().rewrites.rewritten(given);
    return now !== undefined
      ? this.sharedPlaceNow(now)
      : this.sharedPlaceNow(given);
  }

  private sharedPlaceNow(e: Ref<Expr>): boolean {
    const held = this.ctx.held().types.get(e);
    if (held !== undefined) {
      const typing = this.ctx.typing();
      const ref = isRefType(typing, held) ? held : typing.optionRef(held);
      if (ref !== undefined) return !typing.rec(ref).mutable;
    }
    switch (e.kind) {
      case "member":
        return !this.ctx.held().calls.has(e) && this.sharedPlace(e.object);
      case "index":
        return this.sharedPlace(e.object);
      case "nonNull":
      case "as":
      case "satisfies":
      case "unsafe":
        return this.sharedPlace(e.expr);
      case "conditional":
        return this.sharedPlace(e.then) || this.sharedPlace(e.else);
      case "binary":
        return (
          (e.op === "??" || e.op === "||" || e.op === "&&") &&
          (this.sharedPlace(e.left) || this.sharedPlace(e.right))
        );
      case "match":
        return e.arms.some(
          (a) => a.body.kind !== "block" && this.sharedPlace(a.body),
        );
      case "this":
      case "super":
        return this.ctx.st.readsThis;
      default:
        return false;
    }
  }

  // What `id`, a field or an element of `object`, is read as.
  readFrom(this: Mut<this>, id: usize, object: Ref<Expr>, type: Type): Type {
    const read = this.ctx.tables().typing.readShared(type);
    if (read === type || !this.sharedPlace(object)) return type;
    this.ctx.exprsState.readShared.add(id);
    return read;
  }

  // Refuses to lend mutably a `Mut` read through a shared reference.
  /** @throws {CompileError} */
  lendsShared(this: Mut<this>, given: Ref<Expr>): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.lendsSharedNow(now);
    else this.lendsSharedNow(given);
  }

  /** @throws {CompileError} */
  private lendsSharedNow(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "nonNull" || e.kind === "as" || e.kind === "satisfies")
      this.lendsShared(e.expr);
    else if (this.ctx.exprsState.readShared.has(e.id))
      this.ctx.changeable(e, "mutably borrow", false);
  }

  // An expression's value checked under what a condition proved: its value, or as an operand.
  /** @throws {CompileError} */
  valueAssuming(
    this: Mut<this>,
    proven: Facts,
    e: Ref<Expr>,
    operand: boolean,
  ): Type {
    const unrun = ruledOut(proven);
    if (unrun) this.ctx.tables().typing.unrunning++;
    this.ctx.assumeFacts(proven);
    const standing = this.ctx.standing();
    try {
      return operand ? this.ctx.operand(e) : this.ctx.value(e);
    } catch (err) {
      if (err instanceof CompileError) {
        if (this.ctx.readsNever(standing))
          try {
            return operand ? this.ctx.operand(e) : this.ctx.value(e);
          } catch {
          } finally {
            this.ctx.tables().typing.asNever = false;
          }
        this.ctx.doubts(err, e, { of: "expr", node: e });
      }
      throw err;
    } finally {
      if (unrun) this.ctx.tables().typing.unrunning--;
      this.ctx.forgetFacts();
    }
  }

  // A call of a function value or an interface's method taking `count` parameters, the last a
  // rest parameter, packed as `packRest` packs a declared function's.
  /** @throws {CompileError} */
  packRestOf(this: Mut<this>, e: Ref<Call>, count: usize): Expr | undefined {
    const packed = this.packRestAfter(e, e.args, count - 1);
    const fixed = count - 1;
    if (
      packed === undefined &&
      !this.ctx.view().packed.has(e) &&
      e.args.length < fixed
    ) {
      throw new CompileError(
        "E0501",
        `expected at least ${fixed} argument${fixed === 1 ? "" : "s"}, but got ${e.args.length}`,
        e.start,
        e.end,
      );
    }
    return packed;
  }

  /** @throws {CompileError} */
  packRestAfter(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
    list: Ref<Expr[]>,
    fixed: usize,
  ): Expr | undefined {
    if (this.ctx.view().packed.has(e)) return undefined;
    this.refuseSpread(list.slice(0, fixed as i64));
    if (list.length < fixed) return undefined;
    let args: Expr[] = [];
    let rest: Elements = [];
    for (let i: usize = 0; i < list.length; i++) {
      if (i < fixed) args.push(cloneExpr(list[i]!));
      else rest.push(cloneExpr(list[i]!));
    }
    const at =
      fixed < list.length
        ? { start: list[fixed]!.start, end: list[list.length - 1]!.end }
        : { start: e.end - 1, end: e.end - 1 };
    args.push({
      id: nextId(this.ctx.tables().ids),
      kind: "array",
      elements: rest,
      ...at,
    });
    const made =
      e.kind === "call"
        ? this.ctx.tables().rewrites.replace(e, { ...callNode(e), args })
        : this.ctx.tables().rewrites.replace(e, { ...newNode(e), args });
    this.ctx.tables().packed.addId(made.id);
    return made;
  }

  // A stored callable's call with `null` for each optional parameter it leaves out, as the
  // callable takes every one.
  fillNulls(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    count: usize,
  ): Expr | undefined {
    let args: Expr[] = [];
    for (const a of e.args) args.push(cloneExpr(a));
    while (args.length < count)
      args.push({
        id: nextId(this.ctx.tables().ids),
        kind: "null",
        start: e.end - 1,
        end: e.end - 1,
      });
    return this.ctx.tables().rewrites.replace(e, { ...callNode(e), args });
  }

  // A spread argument fills only a rest parameter, since an array's length isn't known while compiling.
  /** @throws {CompileError} */
  refuseSpread(this: Mut<this>, list: Ref<Expr[]>) {
    const spread = list.find((a) => a.kind === "spread");
    if (spread?.kind !== "spread") return;
    // A tuple reached any other way than by a variable would be read again for each element.
    const t = this.ctx.value(spread.value);
    const held = this.heldBy(t)!;
    if (this.typing().isTuple(held))
      throw catalogued(
        "E0408",
        "expr.spreadTupleVariable",
        [],
        spread.start,
        spread.end,
      );
    throw catalogued(
      "E0408",
      "expr.spreadRestOnly",
      [],
      spread.start,
      spread.end,
    );
  }

  // Refuses a change to what is reached through a union but has no place, as where a check left some
  // of its members.
  /** @throws {CompileError} */
  throughUnion(this: Mut<this>, e: Ref<Expr>, action: string): void {
    if (
      e.kind === "nonNull" ||
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "assertion"
    )
      this.throughUnion(e.expr, action);
    if (e.kind !== "member" && e.kind !== "index") return;
    if (e.kind === "member") {
      const over = this.heldBy(this.ctx.held().types.get(e.object));
      if (over !== undefined && kindOf(this.typing(), over) === "union")
        throw this.unionWrite(e, over, action);
    }
    this.throughUnion(e.object, action);
  }

  // The union a variable or field declared a `Mut` is read as once a check left several members:
  // a shared reference to a copy, though what it was declared as may change.
  copiedMut(this: Mut<this>, given: Ref<Expr>): Type | undefined {
    const e = this.bare(given);
    const read = this.ctx.held().types.get(given);
    if (read === undefined || !isRefType(this.typing(), read)) return undefined;
    let declared: Type | undefined = undefined;
    if (e.kind === "ident") {
      const id = this.ctx.held().locals.getById(e.id);
      declared = this.ctx.view().arenas.localOf(id)?.type;
    } else if (e.kind === "member") {
      const holder = this.heldBy(this.ctx.held().types.get(e.object));
      if (holder !== undefined && typeof holder !== "string")
        declared = this.typing().field(holder, e.name)?.type;
    }
    const r = recOf(this.typing(), declared);
    if (r?.kind !== "ref" || !r.mutable) return undefined;
    const over = this.heldBy(read);
    return over !== undefined && kindOf(this.typing(), over) === "union"
      ? over
      : undefined;
  }

  // The error for changing a field of a union that has no one place.
  unionWrite(
    this: Mut<this>,
    target: Ref<Extract<Expr, { kind: "member" }>>,
    union: Type,
    action: string,
  ): CompileError {
    const shown = this.typing().show(union);
    const r = recOf(this.typing(), union);
    if (r?.kind === "union" && r.members.includes("null"))
      return catalogued(
        "E0109",
        "unions.throughNullable",
        [action, target.name, shown],
        target.start,
        target.end,
      );
    // A `Mut` is what lets the caller see the change, so it is not to be declared as anything else.
    const one =
      this.copiedMut(target.object) !== undefined
        ? ""
        : declareAs(this.ctx.tables().typing, union, target.object, true);
    return action === "assign to"
      ? catalogued(
          "E0109",
          "expr.assignThroughUnion",
          [target.name, shown, one],
          target.start,
          target.end,
        )
      : catalogued(
          "E0109",
          "unions.throughUnion",
          [action, target.name, shown, one],
          target.start,
          target.end,
        );
  }

  // What a value is, through a reference to it, lowered.
  heldBy(this: Mut<this>, t: Type | undefined): Type | undefined {
    if (t === undefined) return undefined;
    const to = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    return this.ctx.tables().typing.lower(to);
  }

  // The body a class or a base it embeds declares under `name` in one of its tables.
  inheritedIn(
    this: Mut<this>,
    id: ClassId,
    table: "methods" | "statics" | "getters" | "setters",
    name: string,
  ): Ref<Body> | undefined {
    const tb = this.ctx.tables();
    if (table === "getters" || table === "setters") {
      const found = accessorId(tb.arenas, tb.arenas.classOf(id), table, name);
      return found !== undefined ? tb.arenas.bodyOf(found) : undefined;
    }
    return inherited(tb.arenas, tb.arenas.classOf(id), table, name);
  }

  // The body a class runs for `name` in one of its tables, declared there or in a base it embeds.
  /** @throws {CompileError} */
  inheritedOf(
    this: Mut<this>,
    t: ClassType,
    table: "methods" | "statics" | "getters" | "setters",
    name: string,
  ): Ref<Body> | undefined {
    const id = this.ctx.classOf(t);
    const found = this.inheritedIn(id, table, name)?.bodyId;
    if (found === undefined) return undefined;
    const runs = wholeOf(this.ctx.tables(), id, found);
    return this.ctx.view().arenas.bodyOf(runs);
  }

  // Whether a class's values order through a `compare` method, as '@derive(Ord)' writes.
  /** @throws {CompileError} */
  orders(this: Mut<this>, t: Type): boolean {
    return (
      isClassType(this.typing(), t) &&
      this.inheritedOf(t as ClassType, "methods", "compare") !== undefined
    );
  }

  // Which of a call's arguments each lends to it.
  lent(this: Mut<this>, args: Ref<Expr[]>): boolean[] {
    let out: boolean[] = [];
    for (const a of args) out.push(this.lends(a));
    return out;
  }

  // The generic function a local stands for, when it is one lifted from a body.
  localGeneric(this: Mut<this>, name: string): Ref<Body> | undefined {
    const local = this.ctx.lookup(name, undefined);
    if (local === undefined) return undefined;
    const generic = this.lc(local).generic;
    return generic === undefined
      ? undefined
      : this.ctx.view().arenas.bodyOf(generic);
  }

  lc(this: Mut<this>, id: LocalId): Ref<Local> {
    return this.ctx.view().arenas.localOf(id);
  }

  // A class's record, made first if it hasn't been.
  /** @throws {CompileError} */
  cls(this: Mut<this>, t: ClassType): Ref<ClassInfo> {
    const id = this.ctx.classOf(t);
    return this.ctx.view().arenas.classOf(id);
  }

  // The syntax a class was declared from, its record made first if it hasn't been.
  /** @throws {CompileError} */
  clsNode(this: Mut<this>, t: ClassType): Ref<ClassNode> {
    const id = this.ctx.classOf(t);
    return this.ctx.view().arenas.classNodeOf(id);
  }

  className(this: Mut<this>, id: ClassId): string {
    const tb = this.ctx.tables();
    return tb.typing.rec(tb.arenas.classOf(id).type).name;
  }

  bodyNamed(this: Mut<this>, name: string) {
    return this.ctx.view().arenas.bodyOf(this.ctx.byName().get(name));
  }

  // Refuses an operation outside \`unsafe\`.
  /** @throws {CompileError} */
  needsUnsafe(
    what: string,
    at: Ref<Span>,
    why = "the compiler can't check what a raw pointer points to",
  ) {
    if (this.ctx.exprsState.unsafeDepth === 0)
      throw catalogued(
        "E1001",
        "expr.needsUnsafe",
        [what, why],
        at.start,
        at.end,
      );
  }

  /** @throws {CompileError} */
  adaptNow(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    // A loose brand takes its base's literals, which fit it.
    const brand = recOf(this.typing(), to);
    if (brand?.kind === "brand" && brand.loose === true) to = brand.base;
    if (!isNumeric(to)) return false;
    if (e.kind === "unsafe" || e.kind === "comptime") {
      if (!this.ctx.adapt(e.expr, to)) return false;
      this.ctx.types().set(e, to);
      return true;
    }
    // A `?:` or match whose every branch is a number literal gives the number type it meets.
    if (e.kind === "conditional") {
      const floats = isFloat(to);
      const then = this.ctx.held().types.has(e.then);
      const otherwise = this.ctx.held().types.has(e.else);
      if (
        (then && !this.ctx.literalOnly(e.then, floats)) ||
        (otherwise && !this.ctx.literalOnly(e.else, floats))
      )
        return false;
      if (then) this.retype(e.then, to, false);
      if (otherwise) this.retype(e.else, to, false);
      this.ctx.types().set(e, to);
      return true;
    }
    if (e.kind === "match") {
      const floats = isFloat(to);
      for (const a of e.arms) if (!this.literalArm(a, floats)) return false;
      for (const a of e.arms) this.retypeArm(a, to);
      this.ctx.types().set(e, to);
      return true;
    }
    if (!this.ctx.literalOnly(e, isFloat(to))) return this.ctx.infer(e, to);
    this.retype(e, to, false);
    return true;
  }

  literalOnlyNow(this: Mut<this>, e: Ref<Expr>, floats: boolean): boolean {
    if (e.kind === "unsafe" || e.kind === "comptime")
      return this.ctx.literalOnly(e.expr, floats);
    if (e.kind === "int" || (e.kind === "float" && floats)) return true;
    if (e.kind === "unary")
      return (
        (e.op === "-" || e.op === "+" || (e.op === "~" && !floats)) &&
        this.ctx.literalOnly(e.operand, floats)
      );
    return (
      e.kind === "binary" &&
      LITERAL_OPERATORS.has(e.op) &&
      (!floats || !BITWISE_OPERATORS.has(e.op)) &&
      this.ctx.literalOnly(e.left, floats) &&
      this.ctx.literalOnly(e.right, floats)
    );
  }

  // A match arm's body as `adapt` reads it: a block is never only literals.
  private literalArm(
    this: Mut<this>,
    arm: Ref<MatchArm>,
    floats: boolean,
  ): boolean {
    return arm.body.kind !== "block" && this.ctx.literalOnly(arm.body, floats);
  }

  /** @throws {CompileError} */
  private retypeArm(this: Mut<this>, arm: Ref<MatchArm>, to: Numeric): void {
    if (arm.body.kind !== "block") this.retype(arm.body, to, false);
  }

  /** @throws {CompileError} */
  retype(
    this: Mut<this>,
    given: Ref<Expr>,
    to: Numeric,
    negated: boolean,
  ): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.retypeNow(now, to, negated);
    else this.retypeNow(given, to, negated);
  }

  /** @throws {CompileError} */
  private retypeNow(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Numeric,
    negated: boolean,
  ): void {
    this.ctx.types().set(e, to);
    if (e.kind === "unary") {
      if (e.op === "-" && isInteger(to) && !integerInfo(to).signed) {
        throw catalogued(
          "E0110",
          "expr.unsignedNegative",
          [this.typing().show(to)],
          e.start,
          e.end,
        );
      }
      this.retype(e.operand, to, e.op === "-" && !negated);
      return;
    }
    if (e.kind === "binary") {
      this.retype(e.left, to, false);
      // An integer's exponent stays a `u32`.
      this.retype(e.right, e.op === "**" && isInteger(to) ? "u32" : to, false);
      return;
    }
    if (e.kind !== "int" || !isInteger(to)) return;
    const [min, max] = range(to);
    const value = negated ? -e.value : e.value;
    if (value < min || value > max) {
      throw catalogued(
        "E0110",
        "expr.literalRange",
        [
          `${negated ? "-" : ""}${e.value}`,
          this.typing().show(to),
          `${min}`,
          `${max}`,
        ],
        e.start,
        e.end,
      );
    }
    this.ctx.exprsState.fitted.add(e.id);
  }

  // Notes each shorthand of `e` going into a field that refers to exactly what its variable is
  // declared as, whatever a check narrowed it to: written out, it would lend the narrowed value.
  private noteLentWhole(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    given: Type,
  ): void {
    let t = this.ctx.tables().typing.unfolded(given);
    if (isRefType(this.typing(), t)) {
      const to = this.typing().rec(t).to;
      t = this.ctx.tables().typing.unfolded(to);
    }
    t = this.memberNamed(e, t) ?? t;
    const kind = kindOf(this.typing(), t);
    if (kind !== "object" && kind !== "class") return;
    for (const p of e.props) {
      if (p.kind !== "shorthand") continue;
      const field = this.typing().field(t as ObjectType, p.name);
      const want =
        field !== undefined ? recOf(this.typing(), field.type) : undefined;
      if (want?.kind !== "ref") continue;
      const local = this.ctx.lookup(p.name, undefined);
      if (local === undefined) continue;
      const declared = this.ctx.view().arenas.localOf(local).type;
      if (this.ctx.tables().typing.sameLowered(declared, want.to))
        this.ctx.exprsState.lentWhole.add(p.id);
    }
  }

  // An object literal lowered to an instance of its own class, where one of its methods meets a
  // field: the literal again with each method an arrow, which a field can hold. One using `this`,
  // a generator or an accessor can't be an arrow, and fitting the type then refuses it.
  withArrows(this: Mut<this>, e: Ref<Expr>, t: Type): Expr | undefined {
    if (!madeLiteral(e) || e.kind !== "new" || e.callee.kind !== "ident")
      return undefined;
    const met = this.ctx.tables().typing.unfolded(t);
    let shapes: ObjectType[] = [];
    const r = recOf(this.typing(), met);
    const members = r?.kind === "union" ? r.members : [met];
    for (const m of members) {
      const shape = this.ctx.tables().typing.unfolded(m);
      if (this.typing().kindOf(shape) === "object")
        shapes.push(shape as ObjectType);
    }
    if (shapes.length !== 1) return undefined;
    const name = e.callee.name;
    const id = this.ctx.classes().get(name) ?? this.ctx.definedClass(name);
    if (id === undefined) return undefined;
    let props: ObjectProp[] = [];
    let given: usize = 0;
    let stored = false;
    let node = cloneClassNode(this.ctx.view().arenas.classNodeOf(id));
    while (node.members.length > 0) {
      const m = node.members.shift()!;
      if (m.kind === "constructor") continue;
      const at = { start: m.start, end: m.end };
      if (m.kind === "field") {
        if (e.args === undefined || given >= e.args.length) return undefined;
        props.push({
          id: nextId(this.ctx.tables().ids),
          kind: "property",
          key: m.name.clone(),
          value: cloneExpr(e.args[given]!),
          ...at,
        });
        given++;
        continue;
      }
      if (m.kind !== "method" || m.body === undefined || m.generator)
        return undefined;
      if (typeof m.name !== "string") return undefined;
      const key = m.name.clone();
      const body = m.body!;
      if (
        someNode(
          { of: "stmts", node: body },
          (n) => n.of === "expr" && n.node.kind === "this",
        )
      )
        return undefined;
      if (this.typing().field(shapes[0]!, key) !== undefined) stored = true;
      // Its class keeps the method, checked on its own, so the arrow's nodes are new ones.
      const arrow = renumbered(
        {
          id: m.id,
          kind: "arrow",
          move: false,
          async: m.modifiers.includes("async"),
          typeParams: m.typeParams,
          params: m.params,
          returnType: m.returnType,
          body,
          ...at,
        },
        this.ctx.tables().ids,
      );
      props.push({
        id: nextId(this.ctx.tables().ids),
        kind: "property",
        key,
        value: arrow,
        ...at,
      });
    }
    if (!stored) return undefined;
    return this.ctx.tables().rewrites.replace(e, {
      id: e.id,
      kind: "object",
      props,
      start: e.start,
      end: e.end,
    });
  }

  // An object literal's computed keys are known first, but a dictionary's are read as it runs.
  /** @throws {CompileError} */
  expectKeyed(this: Mut<this>, e: Ref<Expr>, t: Type): void {
    const stored = this.withArrows(e, t);
    if (stored !== undefined) {
      this.expectNow(stored, t);
      return;
    }
    if (e.kind === "object" && this.ctx.writesOut(e)) this.noteLentWhole(e, t);
    if (
      e.kind === "object" &&
      ((computesKeys(e) && this.literalDict(t) === undefined) ||
        this.ctx.writesOut(e))
    ) {
      const keyed = this.ctx.keyed(e);
      this.expectNow(keyed, t);
    } else this.expectNow(e, t);
  }

  /** @throws {CompileError} */
  private expectNow(this: Mut<this>, e: Ref<Expr>, given: Type): void {
    let t = this.ctx.tables().typing.unfolded(given);
    // A literal lent to a reference is a temporary of the type it refers to.
    if (
      (e.kind === "object" || e.kind === "array") &&
      isRefType(this.typing(), t)
    ) {
      const to = this.typing().rec(t).to;
      t = this.ctx.tables().typing.unfolded(to);
    }
    if (e.kind === "object") {
      const dict = this.literalDict(t);
      if (dict !== undefined) {
        this.dictLiteral(e, dict);
        return;
      }
    }
    // A generic function value meeting a function type that isn't generic is the one instance
    // that type gives it: an arrow calling it, its parameters typed from there.
    const kind = this.typing().kindOf(t);
    const r =
      kind === "function" || kind === "dyn"
        ? recOf(this.typing(), t)
        : undefined;
    let instance = r?.kind === "function" && r.generic === undefined;
    if (r?.kind === "dyn" && this.isCallable(t)) {
      const callable = recOf(this.typing(), this.typing().callableOf.get(r.of));
      instance = callable === undefined || callable.generic === undefined;
    }
    const made = instance ? this.instanceArrow(e) : undefined;
    if (made !== undefined) this.expectMade(made, t);
    else {
      const mocked = this.mockArrow(e, t);
      if (mocked !== undefined) this.expectMade(mocked, t);
      else this.expectMade(e, t);
    }
  }

  /** @throws {CompileError} */
  private expectMade(this: Mut<this>, e: Ref<Expr>, given: Type): void {
    let t = given;
    if (
      (e.kind === "object" || e.kind === "array") &&
      this.typing().holdsRef(t)
    )
      this.ctx.exprsState.meets.set(e.id, t);
    const r = recOf(this.typing(), t);
    if (e.kind === "arrow" && r?.kind === "function")
      this.ctx.exprsState.expecting.setId(e.id, t as FunctionType);
    // An object literal meeting a JS shape, or an Option of one, takes the types of its fields.
    if (e.kind === "object") {
      let shapes: (InterfaceType | ObjectType)[] = [];
      if (r?.kind === "union") {
        for (const m of r.members) {
          const shape = this.typing().jsShape(m);
          if (shape !== undefined) shapes.push(shape);
        }
      } else {
        const shape = this.typing().jsShape(t);
        if (shape !== undefined) shapes.push(shape);
      }
      if (shapes.length === 1) {
        for (const p of e.props) {
          if (p.kind !== "property") continue;
          const declared = this.typing()
            .rec(shapes[0]!)
            .fields.find((f) => f.name === keyText(p.key));
          if (declared === undefined) continue;
          this.ctx.expect(p.value, declared.type);
          // A future given for a Promise JS takes is boxed into the stored Promise there.
          const stored = recOf(this.typing(), declared.type);
          if (
            p.value.kind !== "arrow" &&
            stored?.kind === "dyn" &&
            this.typing().promiseElement(stored.of) !== undefined
          )
            this.ctx.exprsState.wanted.setId(p.value.id, declared.type);
        }
      }
    }
    // A `new Promise`, `Promise.resolve`, `Promise.reject`, or Promise chain method meeting a
    // `Promise<T>`, or awaited where a T is wanted, takes its T from there.
    const chainOf = (x: Ref<Expr>): boolean =>
      x.kind === "call" &&
      x.callee.kind === "member" &&
      (x.callee.name === "then" ||
        x.callee.name === "catch" ||
        x.callee.name === "finally");
    if ((makesPromise(e) || chainOf(e)) && this.promiseMet(t) !== undefined)
      this.ctx.exprsState.wanted.setId(e.id, t);
    if (
      e.kind === "unary" &&
      e.op === "await" &&
      (makesPromise(e.operand) || chainOf(e.operand))
    )
      this.ctx.exprsState.awaitedAs.setId(e.operand.id, t);
    // An arrow for a union holding one callable, like an optional callback, is stored as that
    // callable.
    if (e.kind === "arrow" && r?.kind === "union") {
      let callables: Type[] = [];
      for (const m of r.members) if (this.isCallable(m)) callables.push(m);
      if (callables.length === 1) t = callables[0]!;
    }
    // A value written where a Dyn is wanted, as an object literal's field, is boxed into it there.
    const box = this.boxedIn(t);
    if (e.kind !== "arrow" && box !== undefined)
      this.ctx.exprsState.wanted.setId(e.id, box);
    // An arrow written where a callable is stored captures by move: the callable owns it all.
    const stored = recOf(this.typing(), t);
    if (
      e.kind === "arrow" &&
      stored?.kind === "dyn" &&
      this.typing().callableOf.has(stored.of)
    ) {
      const arg826_1 = this.typing().callableOf.get(stored.of)!;
      this.ctx.exprsState.expecting.setId(e.id, arg826_1);
      if (this.typing().rec(arg826_1).returns === "void") this.ignoresResult(e);
      this.ctx.exprsState.owning.add(e.id);
      this.ctx.exprsState.wanted.setId(e.id, t);
    }
    // An array literal where a union is expected is expected to be its one array, tuple or fixed
    // array member of a length the literal could have.
    const union = recOf(this.typing(), t);
    if (e.kind === "array" && union?.kind === "union") {
      let fitting: Type[] = [];
      for (const m of union.members) if (this.couldHold(m, e)) fitting.push(m);
      if (fitting.length === 1) t = fitting[0]!;
    }
    // An array literal's elements are expected to be its element type, and an object literal's
    // properties their fields'.
    if (e.kind === "array" && isArray(this.typing(), t)) {
      const element = this.typing().rec(t as ArrayType).element;
      this.ctx.exprsState.wanted.setId(e.id, element);
      for (const x of e.elements) {
        if (x === undefined) continue;
        if (x.kind === "spread") this.ctx.expect(x.value, t);
        else this.ctx.expect(x, element);
      }
    } else if (e.kind === "array") {
      const iterable = this.ctx.tables().typing.iterableElement(t);
      if (iterable !== undefined) {
        this.ctx.exprsState.wanted.setId(e.id, iterable);
        const arr = this.ctx.tables().typing.arrayType(iterable);
        for (const x of e.elements) {
          if (x === undefined) continue;
          if (x.kind === "spread") this.ctx.expect(x.value, arr);
          else this.ctx.expect(x, iterable);
        }
      }
    }
    // A literal where a fixed array is expected is that fixed array; an Option or union holding
    // one fixed array expects that one.
    const holdingFixed = recOf(this.typing(), t);
    if (
      (e.kind === "array" || e.kind === "call") &&
      holdingFixed?.kind === "union"
    ) {
      let fixed: Type[] = [];
      for (const m of holdingFixed.members)
        if (isFixed(this.typing(), m)) fixed.push(m);
      if (fixed.length === 1) t = fixed[0]!;
    }
    if (e.kind === "array" && isFixed(this.typing(), t)) {
      const expanded = this.fixedSpreads(e);
      if (expanded !== undefined) {
        this.ctx.expect(expanded, t);
        return;
      }
      this.ctx.exprsState.fixedLiterals.setId(e.id, t as FixedType);
      const element = this.typing().rec(t as FixedType).element;
      for (const x of e.elements)
        if (x !== undefined) this.ctx.expect(x, element);
    }
    if (e.kind === "call" && isFixed(this.typing(), t))
      this.ctx.exprsState.wanted.setId(e.id, t);
    // What a `filter`, `find` or `findLast` meets decides whether a callback's type predicate narrows it.
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      (e.callee.name === "filter" ||
        e.callee.name === "find" ||
        e.callee.name === "findLast" ||
        e.callee.name === "map" ||
        e.callee.name === "flatMap" ||
        e.callee.name === "concat" ||
        e.callee.name === "from")
    )
      this.ctx.exprsState.wanted.setId(e.id, t);
    // `Object.fromEntries(...)` where a dictionary is expected makes that dictionary.
    const dict =
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "fromEntries" &&
      identName(e.callee.object) === "Object"
        ? this.literalDict(t)
        : undefined;
    if (dict !== undefined) this.ctx.exprsState.wanted.setId(e.id, dict);
    // A literal where a tuple is expected is that tuple, each element expected to be its own; an
    // Option or union holding one tuple expects that tuple.
    const tupled = e.kind === "array" || this.ctx.view().tupleLiterals.has(e);
    const holdingTuple = recOf(this.typing(), t);
    if (tupled && holdingTuple?.kind === "union") {
      let tuples: Type[] = [];
      for (const m of holdingTuple.members)
        if (this.typing().isTuple(m)) tuples.push(m);
      if (tuples.length === 1) t = tuples[0]!;
    }
    if (tupled && this.typing().isTuple(t)) {
      this.ctx.exprsState.tuples.setId(e.id, t as ObjectType);
      const elements = this.typing().elementsOf(t as ObjectType);
      this.expectParts(e, elements);
    }
    if (
      box === undefined &&
      (e.kind === "conditional" || (e.kind === "binary" && e.op === "??"))
    ) {
      const whole = this.typing().unfold(t);
      const lent = isRefType(this.typing(), whole)
        ? this.typing().unfold(this.typing().rec(whole).to)
        : whole;
      if (kindOf(this.typing(), lent) === "union") {
        this.ctx.exprsState.wanted.setId(e.id, t);
        // A side that chooses in turn meets the union too, so that no choice loses a member.
        if (e.kind === "binary") {
          if (chooses(e.left)) this.ctx.expect(e.left, t);
          if (chooses(e.right)) this.ctx.expect(e.right, t);
        }
      } else if (
        SHEDDING.has(kindOf(this.typing(), lent) ?? "") ||
        (e.kind === "conditional" &&
          typeof lent !== "string" &&
          this.typing().kindOf(lent) === "dyn" &&
          this.typing().callableOf.has(this.typing().rec(lent as DynType).of))
      )
        this.ctx.exprsState.wanted.setId(e.id, t);
    }
    if (box === undefined && chooses(e)) {
      const whole = this.typing().unfold(t);
      const lent = isRefType(this.typing(), whole)
        ? this.typing().unfold(this.typing().rec(whole).to)
        : whole;
      if (kindOf(this.typing(), lent) === "union") {
        const numbers = membersOf(this.typing(), lent).filter((m) =>
          isNumeric(m),
        );
        if (numbers.length === 1) this.choicesCast(e, numbers[0]! as Numeric);
      }
    }
    if (e.kind === "conditional") {
      this.ctx.expect(e.then, t);
      this.ctx.expect(e.else, t);
    }
    if (e.kind === "unsafe") this.ctx.expect(e.expr, t);
    if (e.kind === "nonNull" && chooses(e.expr)) this.ctx.expect(e.expr, t);
    if (e.kind === "match") for (const arm of e.arms) this.expectArm(arm, t);
    if (e.kind === "pipe") this.ctx.expect(e.body, t);
    // An object literal where a union is expected is expected to be the member it names: the one
    // with all its names whose literal fields its literals match.
    if (e.kind === "object") {
      const named = this.memberNamed(e, t);
      if (named !== undefined) t = named;
      if (
        typeof t !== "string" &&
        (this.typing().kindOf(t) === "object" ||
          this.typing().kindOf(t) === "class" ||
          this.typing().kindOf(t) === "interface")
      ) {
        for (const p of e.props) {
          if (p.kind !== "property" || typeof p.key !== "string") continue;
          const f = this.typing().field(t, p.key);
          if (f !== undefined) this.ctx.expect(p.value, f.type);
        }
      }
    }
    const held = kindOf(this.typing(), t);
    if (
      e.kind === "new" &&
      (held === "interior" ||
        held === "block" ||
        held === "map" ||
        held === "shared")
    )
      this.ctx.exprsState.wanted.setId(e.id, t);
    if (
      e.kind === "call" &&
      e.callee.kind === "ident" &&
      e.callee.name === "shared" &&
      held === "shared"
    )
      this.ctx.exprsState.wanted.setId(e.id, t);
    if (e.kind === "call") this.expectEnumBuilt(e.callee, t);
    else this.expectEnumBuilt(e, t);
  }

  // Whether a value is or holds one that what it is written in types: a `new Map` or `new Set`
  // with no type arguments, or a data-carrying enum's member.
  untold(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "new")
      return (
        e.typeArgs.length === 0 &&
        e.callee.kind === "ident" &&
        (e.callee.name === "Map" || e.callee.name === "Set")
      );
    if (e.kind === "object")
      return e.props.some((p) => p.kind === "property" && this.untold(p.value));
    if (e.kind === "array")
      return e.elements.some((x) => x !== undefined && this.untold(x));
    if (e.kind === "conditional")
      return this.untold(e.then) || this.untold(e.else);
    return this.enumBuilt(e.kind === "call" ? e.callee : e);
  }

  // Whether an expression names a data-carrying enum's member.
  private enumBuilt(this: Mut<this>, built: Ref<Expr>): boolean {
    return (
      built.kind === "member" &&
      built.object.kind === "ident" &&
      this.ctx.lookup(built.object.name, undefined) === undefined &&
      this.ctx.enums().get(built.object.name)?.data !== undefined
    );
  }

  // A data-carrying enum's member, written or called, takes its type arguments from `t`.
  private expectEnumBuilt(this: Mut<this>, built: Ref<Expr>, t: Type): void {
    if (this.enumBuilt(built)) this.ctx.exprsState.wanted.setId(built.id, t);
  }

  // The elements of a tuple literal, written as an array or an object, each expected to be its own.
  /** @throws {CompileError} */
  private expectParts(
    this: Mut<this>,
    given: Ref<Expr>,
    elements: Ref<Type[]>,
  ): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.expectPartsNow(now, elements);
    else this.expectPartsNow(given, elements);
  }

  /** @throws {CompileError} */
  private expectPartsNow(
    this: Mut<this>,
    e: Ref<Expr>,
    elements: Ref<Type[]>,
  ): void {
    if (e.kind === "array") {
      let i: usize = 0;
      for (const x of e.elements) {
        if (x !== undefined && i < elements.length)
          this.ctx.expect(x, elements[i]!);
        i++;
      }
    } else if (e.kind === "object") {
      let i: usize = 0;
      for (const p of e.props) {
        if (p.kind === "property" && i < elements.length)
          this.ctx.expect(p.value, elements[i]!);
        i++;
      }
    }
  }

  // Notes that a cast makes each value `e` chooses from a `to`, for `asCast`.
  choicesCast(this: Mut<this>, e: Ref<Expr>, to: Numeric): void {
    this.ctx.exprsState.castAs.set(e.id, to);
    if (e.kind === "conditional") {
      this.choicesCast(e.then, to);
      this.choicesCast(e.else, to);
    }
    if (e.kind === "binary" && e.op === "??") {
      this.choicesCast(e.left, to);
      this.choicesCast(e.right, to);
    }
    if (e.kind === "nonNull" || e.kind === "unsafe")
      this.choicesCast(e.expr, to);
    if (e.kind === "match")
      for (const arm of e.arms) {
        if (arm.body.kind !== "block") this.choicesCast(arm.body, to);
        else for (const x of armReturns(arm.body)) this.choicesCast(x, to);
      }
  }

  // The type of `e`, one of several values a cast chooses from: a number literal takes the type it is
  // cast to, since as an i64 or an f64 it would be another member of their union, which the cast
  // refuses as the program runs. Not beside numbers of other types only, which the cast converts.
  /** @throws {CompileError} */
  asCast(this: Mut<this>, e: Ref<Expr>, type: Type, beside: Ref<Type[]>): Type {
    const to = this.ctx.exprsState.castAs.get(e.id);
    if (to === undefined || to === type) return type;
    let held: Type[] = [];
    for (const t of beside) {
      const read = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const lowered = this.ctx.tables().typing.lower(read);
      for (const m of membersOf(this.typing(), lowered))
        if (m !== "null") held.push(m);
    }
    if (!held.includes(to) && held.some((m) => this.typing().castsTo(m, to)))
      return type;
    const whole = e.kind === "conditional" || e.kind === "match";
    return (whole || this.ctx.literalOnly(e, isFloat(to))) &&
      this.ctx.adapt(e, to)
      ? to
      : type;
  }

  // Notes that each choice `e` makes goes to a parameter written as `t`, which its sides are lent or
  // made without being expected to be one: the parameter also takes a value with more fields.
  meetsDeclared(this: Mut<this>, e: Ref<Expr>, t: Type): void {
    if (e.kind === "nonNull" || e.kind === "unsafe")
      this.meetsDeclared(e.expr, t);
    if (e.kind === "conditional") {
      this.ctx.exprsState.wanted.setId(e.id, t);
      this.meetsDeclared(e.then, t);
      this.meetsDeclared(e.else, t);
    }
    if (e.kind === "binary" && e.op === "??") {
      this.ctx.exprsState.wanted.setId(e.id, t);
      this.meetsDeclared(e.left, t);
      this.meetsDeclared(e.right, t);
    }
  }

  // Each value a match arm gives is expected to be `t`: its body, or each `return` in its block,
  // leaving out those of the functions and arrows inside it.
  /** @throws {CompileError} */
  private expectArm(this: Mut<this>, arm: Ref<MatchArm>, t: Type): void {
    if (arm.body.kind === "block") this.expectReturns(arm.body.body, t);
    else this.ctx.expect(arm.body, t);
  }

  /** @throws {CompileError} */
  private expectReturns(this: Mut<this>, list: Ref<Stmt[]>, t: Type): void {
    for (const s of list) this.expectReturn(s, t);
  }

  /** @throws {CompileError} */
  private expectReturn(this: Mut<this>, s: Ref<Stmt>, t: Type): void {
    switch (s.kind) {
      case "return":
        if (s.value !== undefined) this.ctx.expect(s.value, t);
        return;
      case "if":
        this.expectReturns(s.then, t);
        if (s.else !== undefined) this.expectReturns(s.else, t);
        return;
      case "while":
      case "doWhile":
      case "forIn":
      case "forOf":
      case "block":
      case "comptime":
      case "unsafe":
        this.expectReturns(s.body, t);
        return;
      case "for":
        this.expectReturns(s.body, t);
        return;
      case "labeled":
        this.expectReturn(s.body, t);
        return;
      case "try":
        this.expectReturns(s.block, t);
        if (s.handler !== undefined) this.expectReturns(s.handler, t);
        if (s.finalizer !== undefined) this.expectReturns(s.finalizer, t);
        return;
      case "switch":
        for (const c of s.cases) this.expectReturns(c.body, t);
        return;
      default:
        return;
    }
  }

  // The member of a union an object literal names: the one with all its names whose literal
  // fields its literals match.
  memberNamed(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    t: Type,
  ): ObjectType | undefined {
    const union = recOf(this.typing(), t);
    if (union?.kind !== "union") return undefined;
    let matching: ObjectType[] = [];
    for (const member of union.members) {
      const m = this.typing().unfold(member);
      if (
        kindOf(this.typing(), m) === "object" &&
        this.namesMember(e, m as ObjectType)
      )
        matching.push(m as ObjectType);
    }
    return matching.length === 1 ? matching[0] : undefined;
  }

  // Whether an object literal's string-keyed properties are all fields of `m`, each literal field
  // matching: a field of one literal, or of a union of literals as `kind: "as" | "satisfies"` is,
  // names the member only for a string among them.
  private namesMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    m: ObjectType,
  ): boolean {
    for (const p of e.props) {
      if (p.kind !== "property" || typeof p.key !== "string") continue;
      if (this.typing().field(m, p.key) === undefined) return false;
    }
    for (const p of e.props) {
      if (p.kind !== "property" || typeof p.key !== "string") continue;
      const f = this.typing().field(m, p.key)!.type;
      let literals: LiteralType[] = [];
      const r = recOf(this.typing(), f);
      if (r?.kind === "literal") literals.push(f as LiteralType);
      else if (r?.kind === "union") {
        let all = true;
        for (const u of r.members)
          if (kindOf(this.typing(), u) !== "literal") all = false;
        if (all) for (const u of r.members) literals.push(u as LiteralType);
      }
      if (literals.length === 0) continue;
      const value = p.value.kind === "string" ? p.value.value : undefined;
      let some = false;
      for (const l of literals)
        if (this.typing().rec(l).value === value) some = true;
      if (!some) return false;
    }
    return true;
  }

  // A fixed array literal's spreads, `[...a, x]`, as the elements each spread fixed array or
  // fixed-length tuple has, read from its variable, so the literal's length is known while
  // compiling and checked against the fixed array's.
  /** @throws {CompileError} */
  private fixedSpreads(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "array" }>>,
  ): Expr | undefined {
    if (!e.elements.some((x) => x !== undefined && x.kind === "spread"))
      return undefined;
    let elements: Elements = [];
    for (const x of e.elements) {
      if (x === undefined || x.kind !== "spread") {
        elements.push(x === undefined ? undefined : cloneExpr(x));
        continue;
      }
      if (x.value.kind !== "ident")
        throw catalogued(
          "E0408",
          "expr.fixedSpreadVariable",
          [],
          x.start,
          x.end,
        );
      const t = this.ctx.value(x.value);
      this.ctx.exprsState.once.add(x.value.id);
      const held = this.heldBy(t)!;
      const at = { start: x.start, end: x.end };
      if (isFixed(this.typing(), held)) {
        for (let i: usize = 0; i < this.typing().rec(held).size; i++) {
          const object = withIdExpr(
            cloneExpr(x.value),
            nextId(this.ctx.tables().ids),
            0,
          );
          elements.push({
            id: nextId(this.ctx.tables().ids),
            kind: "index",
            object,
            index: {
              id: nextId(this.ctx.tables().ids),
              kind: "int",
              value: BigInt(i),
              ...at,
            },
            optional: false,
            ...at,
          });
        }
        continue;
      }
      const tuple = this.typing().isTuple(held)
        ? this.typing().rec(held as ObjectType)
        : undefined;
      if (
        tuple === undefined ||
        tuple.rest !== undefined ||
        tuple.required !== undefined
      )
        throw catalogued(
          "E0117",
          "expr.fixedSpreadLength",
          [this.typing().show(t)],
          x.value.start,
          x.value.end,
        );
      const count = this.typing().elementsOf(held as ObjectType).length;
      for (let n: usize = 0; n < count; n++)
        elements.push(this.tupleElement(x.value, `${n}`, at));
    }
    return this.ctx.tables().rewrites.replace(e, {
      id: e.id,
      kind: "array",
      elements,
      start: e.start,
      end: e.end,
    });
  }

  // Whether an array literal's length suits `t`: any array's, or a tuple's or fixed array's count.
  private couldHold(
    this: Mut<this>,
    t: Type,
    e: Ref<Extract<Expr, { kind: "array" }>>,
  ): boolean {
    if (isArray(this.typing(), t)) return true;
    const n = e.elements.length;
    let spread = false;
    for (const x of e.elements)
      if (x !== undefined && x.kind === "spread") spread = true;
    if (isFixed(this.typing(), t))
      return spread || n === this.typing().rec(t).size;
    if (!this.typing().isTuple(t)) return false;
    const tuple = t as ObjectType;
    const count = this.typing().elementsOf(tuple).length;
    return (
      spread ||
      (n >= (this.typing().rec(tuple).required ?? count) &&
        (this.typing().rec(tuple).rest !== undefined || n <= count))
    );
  }

  /** @throws {CompileError} */
  resultNow(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind === "tagged" && !this.isQuote(e)) {
      const untagged = this.untag(e);
      return this.resultUntagged(untagged);
    }
    return this.resultUntagged(e);
  }

  /** @throws {CompileError} */
  private resultUntagged(this: Mut<this>, e: Ref<Expr>): Type {
    if (e.kind !== "call") return this.ctx.value(e);
    // A call returning a value records it, as reading any other value does.
    const { type } = this.ctx.call(e);
    if (type !== "void") this.ctx.types().set(e, type);
    return type;
  }

  /** @throws {CompileError} */
  effectNow(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "tagged" && !this.isQuote(e)) {
      const untagged = this.untag(e);
      this.effectUntagged(untagged);
    } else this.effectUntagged(e);
  }

  /** @throws {CompileError} */
  private effectUntagged(this: Mut<this>, e: Ref<Expr>): void {
    if (
      (e.kind === "assign" || e.kind === "update") &&
      (this.staticWrite(e) || (e.kind === "assign" && this.abortHandler(e)))
    ) {
      const written = this.ctx.tables().rewrites.rewritten(e);
      if (written !== undefined) {
        this.effectWritten(written);
        return;
      }
    }
    this.effectWritten(e);
  }

  /** @throws {CompileError} */
  private effectWritten(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "call") {
      this.ignoresResult(e.callee);
      const { type } = this.ctx.call(e);
      // A parse read only to check the text still makes its value, which is then dropped.
      if (this.ctx.view().jsonCalls.get(e) === "parse")
        this.ctx.types().set(e, type);
      // A call that never returns ends the statements it is in.
      if (type === "never") this.ctx.types().set(e, type);
      // A JsValue a call, an invoke or a read gives is a handle, released when it is dropped.
      if (type !== "boolean" && this.ctx.tables().jsAccessors.has(e))
        this.ctx.types().set(e, type);
      // A try's lowering reads the Option it gives, and a trySend's value handed back is dropped.
      if (
        type !== "void" &&
        e.callee.kind === "member" &&
        TRIES.includes(e.callee.name)
      )
        this.ctx.types().set(e, type);
      const r = recOf(this.typing(), type);
      if (
        r?.kind === "future" &&
        this.ctx.tables().typing.leafOf.has(type as FutureType)
      ) {
        throw catalogued("E0302", "expr.lazyPromise", [], e.start, e.end);
      }
    } else if (e.kind === "match") this.match(e, false);
    else if (e.kind === "pipe") this.pipe(e, false);
    else if (e.kind === "unary" && e.op === "await") {
      const gives = this.awaited(e);
      if (gives !== "void") this.ctx.types().set(e, gives);
    } else {
      if (e.kind === "assign") this.ctx.exprsState.statementAssign = e.id;
      this.ctx.value(e);
    }
  }

  // Whether a choice may give what lives elsewhere, which a match then borrows, as `Places` says.
  private choosesPlace(this: Mut<this>, e: Expr): boolean {
    const checking = this.ctx.checking();
    const tables = this.ctx.tables();
    const instance = tables.arenas.instanceOf(checking);
    const type = instance.types.get(e);
    if (type === undefined || !tables.typing.changesApart(type)) return false;
    const plain = rebuiltExpr(e, tables.rewrites);
    let faults = new PlaceFaults();
    const given = new Places(
      tables.typing,
      tables.arenas,
      instance,
      false,
      faults,
    ).given(plain);
    return given !== undefined;
  }

  // Marks the result of an arrow's body as dropped by the function it is given to.
  ignoresResult(this: Mut<this>, callback: Ref<Expr>): void {
    if (callback.kind === "arrow" && !Array.isArray(callback.body))
      this.ctx.exprsState.ignored.add((callback.body as Expr).id);
  }

  // `match`: the subject is read once, then each arm's pattern is tried in order, binding names
  // in the arm's own scope, then its guard. Every value of the subject's type must be covered.
  // Used as a statement, its arms may give nothing. Matching a value just made, the bindings own
  // its parts; matching a place, they borrow them. A block arm gives what its `return`s do.
  /** @throws {CompileError} */
  match(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "match" }>>,
    wanted: boolean,
  ): Type {
    const subject = this.ctx.read(e.subject);
    if (e.arms.every((a) => asksKind(a.pattern)))
      this.ctx.numberUnread(e.subject.id);
    const chosen = this.choosesPlace(cloneExpr(e.subject));
    const checkingNow = this.ctx.checking();
    const tbNow = this.ctx.tables();
    const instNow = tbNow.arenas.instanceOf(checkingNow);
    const owning =
      !chosen &&
      made(
        tbNow.typing,
        instNow.types,
        instNow.coercions,
        instNow.calls,
        instNow.copiesOut,
        tbNow.computed,
        tbNow.jsMembers,
        tbNow.jsStatics,
        tbNow.jsExports,
        tbNow.rewrites,
        cloneExpr(e.subject),
      );
    this.readsShared = this.sharedPlace(e.subject);
    let given: [Expr, Type][] = [];
    // Its arms may stop where nothing else is pending, and its subject stays where it was read
    // across the pause: a value it owns, or a place rooted at a variable.
    const pausing =
      this.ctx.st.pausable.has(e) && (owning || rootedAtVariable(e.subject));
    this.ctx.st.matching.push(pausing);
    try {
      for (const arm of e.arms) {
        this.ctx.enterArm();
        try {
          this.pattern(arm.pattern, subject, !owning, arm.guard !== undefined);
          this.bindingsRelend(arm.pattern, e.subject, subject);
          if (arm.guard !== undefined) this.ctx.condition(arm.guard);
          if (arm.body.kind === "block") {
            let gives = this.ctx.block(arm.body, wanted);
            while (gives.length > 0) given.push(gives.shift()!);
          } else {
            // An arm that is all an await or a match stops as such a statement would.
            if (pausing && arm.body.kind === "unary" && arm.body.op === "await")
              this.ctx.awaiting(arm.body);
            if (pausing && arm.body.kind === "match")
              this.ctx.st.pausable.addId(arm.body.id);
            const body = cloneExpr(arm.body);
            given.push([
              body,
              wanted ? this.ctx.value(arm.body) : this.ctx.result(arm.body),
            ]);
          }
        } finally {
          this.ctx.leaveArm();
        }
      }
    } finally {
      this.ctx.st.matching.pop();
    }
    let rows: Pattern[][] = [];
    for (const a of e.arms)
      if (a.guard === undefined) rows.push([clonePattern(a.pattern)]);
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    const example = uncovered(
      tb.typing,
      tb.ids,
      rows,
      [subject],
      tb.arenas.instanceOf(checking).patterns,
    );
    if (example !== undefined) {
      const err = missing(
        this.ctx.tables().typing,
        example[0]!,
        subject,
        e.start,
        e.subject.end + 1,
      );
      const style = matchArmStyle(e.arms);
      let missRows: Pattern[][] = [];
      for (const a of e.arms)
        if (a.guard === undefined) missRows.push([clonePattern(a.pattern)]);
      const inScope = this.ctx.names(e.start);
      const tbNow = this.ctx.tables();
      const file = tbNow.files.find(
        (f) =>
          f.std !== true &&
          f.made === undefined &&
          e.start >= f.base &&
          e.end <= f.base + f.src.length,
      );
      if (file !== undefined) {
        const fileSrc = file!.src.clone();
        const fileBase = file!.base;
        const pats = missingPatterns(
          tbNow.typing,
          tbNow.ids,
          missRows,
          subject,
          tbNow.arenas.instanceOf(checking).patterns,
          inScope,
          style,
        );
        const fix = matchArmsFix(fileSrc, fileBase, e, pats);
        if (fix !== undefined) throw withFixes(err, [fix]);
      }
      throw err;
    }
    if (!wanted) return "void";
    // Arms that only throw give nothing, so some other arm has to.
    if (given.length === 0)
      throw catalogued(
        "E0601",
        "expr.matchNoValue",
        [],
        e.start,
        e.subject.end + 1,
      );
    // Number literals in an arm take the number type another arm gives, as a conditional's do.
    let types: Type[] = [];
    for (const [, t] of given) types.push(t);
    let numeric: Type | undefined = undefined;
    for (const t of types) {
      if (numeric !== undefined || !isNumeric(t)) continue;
      let all = true;
      for (const [v, u] of given)
        if (u !== t && !this.ctx.literalOnly(v, isFloat(t))) all = false;
      if (all) numeric = t;
    }
    if (numeric !== undefined) {
      for (let i = 0; i < given.length; i++)
        if (given[i]![1] !== numeric && this.ctx.adapt(given[i]![0], numeric))
          types[i] = numeric;
    }
    let same = true;
    for (const t of types) if (t !== types[0]) same = false;
    if (!same) {
      for (let i = 0; i < given.length; i++) {
        const own = types[i]!;
        const beside = types.filter((t) => t !== own);
        types[i] = this.asCast(given[i]![0], own, beside);
      }
      same = types.every((t) => t === types[0]);
    }
    for (let i = 0; i < given.length; i++) given[i]![1] = types[i]!;
    const type = same
      ? types[0]!
      : this.ctx.tables().typing.unionType([...types]);
    let closures = false;
    for (const t of types)
      if (typeof t !== "string" && this.typing().kindOf(t) === "closure")
        closures = true;
    if (type !== types[0] && closures)
      throw unsupported("unsupported.unionsHoldingFunctions", e);
    if (this.typing().holdsRef(type))
      throw catalogued(
        "E0801",
        this.typing().holdsHandle(type, true)
          ? "expr.matchReferenceHandle"
          : "expr.matchReference",
        [],
        e.start,
        e.subject.end + 1,
      );
    for (const [v, t] of given)
      if (t !== type) this.ctx.coerceAs(v, t, type, "expr.armMismatch", []);
    return type;
  }

  // `x |> f(%)`. Over a place, the pipe means its right side with the place written for each
  // `%`, so it reads, borrows and moves as that would: the node becomes that expression, and
  // later stages never see a pipe. Over anything else, or a place the right side assigns, the
  // value is made once, as JavaScript reads it, and kept in a hidden read-only binding each `%`
  // names, dropped when the pipe ends unless moved out.
  /** @throws {CompileError} */
  pipe(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "pipe" }>>,
    wanted: boolean,
  ): Type {
    const type = this.ctx.value(e.value);
    const hidden = this.steady(e.value)
      ? this.hides(e.body, e.value)
      : undefined;
    if (hidden?.kind === "ident") {
      throw catalogued(
        "E0004",
        "expr.pipeTopicHidden",
        [hidden.name],
        hidden.start,
        hidden.end,
      );
    }
    // A getter run once per `%` would differ from JavaScript, which reads the value once; a field
    // of a type parameter's or an interface's value may be a getter in an instance, which shares
    // the choice made here, as it does a right side already rewritten for a held value. A Copy
    // left side that can change while the right side runs is held too, as when the right side waits.
    const count = this.topicCount(e.body);
    const held =
      this.ctx.tables().rewrites.rewritten(e.body) !== undefined ||
      (this.typing().isCopy(type) &&
        !this.typing().holdsRef(type) &&
        (count > 1 || this.mayCall(e.body))) ||
      (this.runsGetter(e.value, true) && count > 1);
    if (!this.steady(e.value) || held || this.assigns(e.body, e.value)) {
      // A place the right side writes is read once, as JavaScript reads it: a copy, or else a
      // shared borrow, so the write must wait until the topic's last use.
      const borrowed = this.steady(e.value) && !this.typing().isCopy(type);
      const topic = borrowed
        ? this.ctx.tables().typing.refType(type, false)
        : type;
      if (borrowed) this.ctx.coerce(e.value, type, topic, "");
      this.ctx.enterArm();
      try {
        this.ctx.bind("%", topic, e);
        const body = this.pipeBody(e, undefined);
        if (!wanted) {
          this.ctx.effect(body);
          return "void";
        }
        const given = this.ctx.value(body);
        if (this.typing().holdsRef(given))
          throw catalogued("E0801", "expr.pipeReference", [], e.start, e.end);
        return given;
      } finally {
        this.ctx.leaveArm();
      }
    }
    const body = this.pipeBody(e, e.value);
    const became = this.ctx.tables().rewrites.replace(e, body);
    if (wanted) return this.ctx.value(became);
    this.ctx.effect(became);
    return "void";
  }

  // A pipe whose right side pauses, as that right side and the constant holding what `%` is while it
  // runs, if any. As in `pipe`, a place is written for each `%`, and each copy given in `topics`,
  // but where reading it later could give another value: a copy of it is held, or a borrow.
  /** @throws {CompileError} */
  pipeParts(
    this: Mut<this>,
    e: Ref<Pipe>,
  ): { name: string | undefined; body: Expr; topics: Expr[] } {
    let found = new Rewrites();
    const marks = this.topicsOf(e.body);
    const place = this.freshCopy(e.value);
    let type: Type | undefined = undefined;
    if (readsPlace(place)) {
      try {
        type = this.ctx.value(place);
      } catch (err) {
        // It is given again where the constant is checked.
        if (!(err instanceof CompileError)) throw err;
      }
    }
    const steady = type !== undefined && this.steady(place);
    const copied = type !== undefined && this.typing().isCopy(type);
    if (
      !steady ||
      copied ||
      (marks.length > 1 && this.runsGetter(place, true)) ||
      this.assigns(e.body, place)
    ) {
      const name = `${steady && !copied ? "lent" : "piped"} ${e.id}`;
      for (const { id, start, end } of marks)
        found.replaceAt(id, { id, kind: "ident", name, start, end });
      const body = rebuiltExpr(cloneExpr(e.body), found);
      return { name, body, topics: [] };
    }
    const hidden = this.hides(e.body, place);
    if (hidden?.kind === "ident")
      throw catalogued(
        "E0004",
        "expr.pipeTopicHidden",
        [hidden.name],
        hidden.start,
        hidden.end,
      );
    let topics: Expr[] = [];
    for (const mark of marks) {
      const copy = spanned(this.freshCopy(place), mark);
      const placed = found.replaceAt(mark.id, copy);
      this.substitutedIn(placed);
      topics.push(placed);
    }
    const body = rebuiltExpr(cloneExpr(e.body), found);
    return { name: undefined, body, topics };
  }

  // A pipe's own `%`s, in its right side and in the left side of a pipe inside it.
  /** @throws {CompileError} */
  private topicsOf(this: Mut<this>, body: Ref<Expr>): Expr[] {
    let out: Expr[] = [];
    for (const event of topicEvents(body, new Rewrites())) {
      if (event.assigned)
        throw catalogued(
          "E0004",
          "expr.pipeTopicAssign",
          [],
          event.node.start,
          event.node.end,
        );
      if (event.walk) out.push(...this.topicsOf(event.node));
      else out.push(cloneExpr(event.node));
    }
    return out;
  }

  // A place as a path: its variable or `this`, then its fields, cut where an element is read,
  // since writing any element of an array may change any other. A redundant `!` is no step.
  private path(this: Mut<this>, e: Ref<Expr>): string[] | undefined {
    let steps: PlaceStep[] = [];
    const root = this.placeRoot(e, steps);
    if (root.kind !== "ident" && root.kind !== "this") return undefined;
    let all: string[] = [root.kind === "this" ? "this" : root.name];
    for (let i = steps.length; i > 0; i--) {
      const name = steps[i - 1]!.name;
      if (name === "[]") break;
      all.push(name);
    }
    return all;
  }

  // The steps from a place to its root, a rewrite followed and a redundant `!` read through at
  // each: `steps` gets each field or element read, outermost first. Gives the root.
  private placeRoot(
    this: Mut<this>,
    given: Ref<Expr>,
    steps: Mut<PlaceStep[]>,
  ): PlaceRoot {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.placeRootNow(now, steps)
      : this.placeRootNow(given, steps);
  }

  private placeRootNow(
    this: Mut<this>,
    e: Ref<Expr>,
    steps: Mut<PlaceStep[]>,
  ): PlaceRoot {
    if (e.kind === "nonNull" && e.redundant === true)
      return this.placeRoot(e.expr, steps);
    if (e.kind === "member") {
      steps.push({ name: e.name, index: "", indexName: "" });
      return this.placeRoot(e.object, steps);
    }
    if (e.kind === "index") {
      steps.push({
        name: "[]",
        index: e.index.kind,
        indexName: e.index.kind === "ident" ? e.index.name : "",
      });
      return this.placeRoot(e.object, steps);
    }
    return { kind: e.kind, name: e.kind === "ident" ? e.name : "" };
  }

  // The names an index in a place reads.
  private indexNames(this: Mut<this>, place: Ref<Expr>): Set<string> {
    let names = new Set<string>();
    let steps: PlaceStep[] = [];
    this.placeRoot(place, steps);
    for (const step of steps)
      if (step.indexName !== "") names.add(step.indexName);
    return names;
  }

  // Whether an expression assigns something the place is, holds or is held in, or an index name.
  private assigns(this: Mut<this>, body: Ref<Expr>, place: Ref<Expr>): boolean {
    const own = this.path(place)!;
    const names = this.indexNames(place);
    return someNode(
      { of: "expr", node: body },
      (n) =>
        n.of === "expr" &&
        ((n.node.kind === "assign" &&
          this.overlaps(n.node.target, own, names)) ||
          (n.node.kind === "update" &&
            this.overlaps(n.node.operand, own, names))),
    );
  }

  // Whether an assignment's target is the place at `own`, holds it or is held in it, or is one of
  // the index names it reads.
  private overlaps(
    this: Mut<this>,
    target: Ref<Expr>,
    own: Ref<string[]>,
    names: Ref<Set<string>>,
  ): boolean {
    const p = this.path(target);
    if (p === undefined) return false;
    if (p.length === 1 && names.has(p[0]!)) return true;
    const n = Math.min(own.length, p.length);
    for (let i = 0; i < n; i++) if (own[i] !== p[i]) return false;
    return true;
  }

  // A binding the right side declares with a name the place reads, which would capture the
  // place written in for `%`.
  private hides(
    this: Mut<this>,
    body: Ref<Expr>,
    place: Ref<Expr>,
  ): Expr | undefined {
    const root = this.path(place)![0]!;
    let names = this.indexNames(place);
    if (root !== "this") names.add(root);
    let found: Expr[] = [];
    hidesIn(
      { of: "expr", node: body },
      { of: "expr", node: body },
      names,
      found,
    );
    return found.length > 0 ? found.shift() : undefined;
  }

  // A place reading it again reads the same value: no part of it runs code.
  private steady(this: Mut<this>, e: Ref<Expr>): boolean {
    if (!this.ctx.place(e) || this.runsGetter(e, false)) return false;
    let steps: PlaceStep[] = [];
    const root = this.placeRoot(e, steps);
    if (root.kind !== "ident" && root.kind !== "this") return false;
    for (const step of steps)
      if (step.index !== "" && step.index !== "int" && step.index !== "ident")
        return false;
    return true;
  }

  // Whether reading a place runs a getter on its path, or, with `maybe`, reads a field of a type
  // parameter's or an interface's value, which an instance may give with a getter.
  private runsGetter(
    this: Mut<this>,
    given: Ref<Expr>,
    maybe: boolean,
  ): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    const e: Ref<Expr> = now !== undefined ? now : given;
    if (e.kind === "nonNull") return this.runsGetter(e.expr, maybe);
    if (e.kind === "index") return this.runsGetter(e.object, maybe);
    if (e.kind !== "member") return false;
    if (this.ctx.calls().has(e)) return true;
    const t = maybe ? this.ctx.instance().types.get(e.object) : undefined;
    const object =
      t !== undefined && isRefType(this.typing(), t)
        ? this.typing().rec(t).to
        : t;
    if (
      object !== undefined &&
      ["param", "interface"].includes(kindOf(this.typing(), object))
    )
      return true;
    return this.runsGetter(e.object, maybe);
  }

  // Whether an expression may run code that could mutate state read on the left side of a pipe.
  private mayCall(this: Mut<this>, body: Ref<Expr>): boolean {
    return someNode(
      { of: "expr", node: body },
      (n) =>
        n.of === "expr" &&
        (n.node.kind === "call" ||
          n.node.kind === "new" ||
          n.node.kind === "tagged"),
    );
  }

  // How many times a pipe's right side reads `%`, nested pipes' left sides included.
  private topicCount(this: Mut<this>, body: Ref<Expr>): usize {
    let n: usize = 0;
    for (const event of topicEvents(body, this.ctx.tables().rewrites))
      n += event.walk ? this.topicCount(event.node) : 1;
    return n;
  }

  // Replaces a pipe's every `%`, in its right side and in the left side of a pipe inside it, whose
  // own right side has a topic of its own: with a name `%` the pipe binds, or with a fresh copy of
  // `place`, whose fields are noted as substituted. As in TC39, the topic itself is never assigned.
  // Replacements are made in the order the topics are written, nested pipes where they stand.
  /** @throws {CompileError} */
  private topics(
    this: Mut<this>,
    body: Ref<Expr>,
    place: Ref<Expr> | undefined,
  ): void {
    const events = topicEvents(body, this.ctx.tables().rewrites);
    for (const event of events) {
      if (event.assigned)
        throw catalogued(
          "E0004",
          "expr.pipeTopicAssign",
          [],
          event.node.start,
          event.node.end,
        );
      if (event.walk) this.topics(event.node, place);
      else if (place === undefined) {
        const tb = this.ctx.tables();
        tb.rewrites.replace(
          { id: idOfExpr(event.node) },
          {
            id: nextId(tb.ids),
            kind: "ident",
            name: "%",
            start: event.node.start,
            end: event.node.end,
          },
        );
      } else {
        const fresh = this.freshCopy(place);
        const copy = spanned(fresh, event.node);
        const placed = this.ctx
          .tables()
          .rewrites.replace({ id: idOfExpr(event.node) }, copy);
        this.substitutedIn(placed);
      }
    }
  }

  // Notes each field read of a copy standing for `%`, down to its root.
  private substitutedIn(this: Mut<this>, m: Ref<Expr>): void {
    if (m.kind === "member") {
      this.ctx.tables().substituted.add(cloneExpr(m));
      this.substitutedIn(m.object);
    } else if (m.kind === "index") this.substitutedIn(m.object);
  }

  // A pipe's right side with each `%` replaced: a copy, made once, each node of which replaces the
  // node it copies, so the checker reads the right side whole, as it does any other node.
  /** @throws {CompileError} */
  private pipeBody(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "pipe" }>>,
    place: Ref<Expr> | undefined,
  ): Expr {
    const made = this.ctx.tables().rewrites.rewritten(e.body);
    if (made !== undefined) return made;
    this.topics(e.body, place);
    const body = rebuiltExpr(cloneExpr(e.body), this.ctx.tables().rewrites);
    const tables = this.ctx.tables();
    return tables.rewrites.replace({ id: idOfExpr(e.body) }, body);
  }

  // A copy of `e` with fresh ids, as checking has left it so far.
  private freshCopy(this: Mut<this>, e: Ref<Expr>): Expr {
    return renumbered(
      cloneExpr(rebuiltExpr(cloneExpr(e), this.ctx.tables().rewrites)),
      this.ctx.tables().ids,
    );
  }

  // Records what a match pattern tests, for codegen.
  private recordPattern(
    this: Mut<this>,
    p: Ref<Pattern>,
    type: Type,
    test: PatternTest,
  ): void {
    if (this.ctx.tables().session.plain === true)
      this.ctx.patterns().setId(p.id, infoOf(type, test));
    else this.ctx.patterns().set(clonePattern(p), infoOf(type, test));
  }

  // Records what `e`'s value borrows from. A plain build keeps no copy of `e`, which is only
  // looked up.
  borrowsAt(this: Mut<this>, e: Ref<Expr>, from: Expr[]): void {
    // A literal whose shorthand `keyed` wrote out is borrowed from as the body's tree holds it,
    // since the move check reads what a written value lends.
    if (this.ctx.exprsState.wroteOut) {
      let now: Expr[] = [];
      for (const x of from)
        now.push(rebuiltExpr(cloneExpr(x), this.ctx.tables().rewrites));
      this.ctx.borrowsFrom().setId(e.id, now);
      return;
    }
    if (this.ctx.tables().session.plain === true)
      this.ctx.borrowsFrom().setId(e.id, from);
    else this.ctx.borrowsFrom().setId(e.id, from);
  }

  // Each named group of a regex, with the type its match gives it.
  private groupTypes(this: Mut<this>, regex: RegexType): [string, Type][] {
    const match = this.ctx.tables().typing.matchType(regex);
    const groups = this.typing().field(match, "groups");
    if (groups === undefined) return [];
    return this.typing()
      .fieldsOf(groups!.type as ObjectType)
      .map((f): [string, Type] => [f.name, f.type]);
  }

  private neverMatches(
    this: Mut<this>,
    p: Ref<Pattern>,
    type: Type,
  ): CompileError {
    return catalogued(
      "E0607",
      "expr.patternNeverMatches",
      [this.typing().show(type)],
      p.start,
      p.end,
    );
  }

  // Checks a pattern against the type of the value it meets, declaring what it binds and
  // recording what it tests. A name is a unit member of the matched enum, or an Option's
  // `None`, before it is a binding. A borrowing binding of a part that isn't Copy is a shared
  // reference to it.
  /** @throws {CompileError} */
  pattern(
    this: Mut<this>,
    p: Ref<Pattern>,
    declared: Type,
    borrowing: boolean,
    noMove: boolean,
    shared = false,
  ): void {
    if (shared) this.readsShared = true;
    const type = this.readsShared
      ? this.ctx.tables().typing.readShared(declared)
      : declared;
    const whole = recOf(this.typing(), type);
    const members: Type[] =
      whole?.kind === "union" ? whole.members.slice() : [type];
    const optional = members.includes("null");
    switch (p.kind) {
      case "wildcard": {
        this.recordPattern(p, type, { kind: "any" });
        return;
      }
      case "ident": {
        const unit = variantNamed(this.typing(), members, p.name);
        if (unit !== undefined && this.typing().rec(unit).fields.length === 0) {
          this.recordPattern(p, type, {
            kind: "variant",
            variant: unit,
            args: [],
          });
          return;
        }
        if (p.name === "None" && optional) {
          this.recordPattern(p, type, { kind: "none" });
          return;
        }
        // A C-like enum's member may be named bare too, as a data enum's unit member may.
        let named: LiteralType[] = [];
        for (const m of members) {
          const r = recOf(this.typing(), m);
          if (r?.kind === "literal" && r.owner?.member === p.name)
            named.push(m as LiteralType);
        }
        if (named.length > 1) {
          throw catalogued(
            "E0607",
            "expr.memberOfSeveral",
            [
              p.name,
              named
                .map((m) => `'${this.typing().rec(m).owner!.enum}'`)
                .join(" and "),
              this.typing().rec(named[0]!).owner!.enum,
            ],
            p.start,
            p.end,
          );
        }
        if (named.length > 0) {
          const value = this.typing().rec(named[0]!).value;
          this.recordPattern(p, type, {
            kind: "literal",
            value,
            member: named[0]!,
          });
          return;
        }
        const typingNow = this.typing();
        const nonCopyable =
          typingNow.holdsMoveOnly(type) ||
          typingNow.holdsPart(
            type,
            (u) => {
              const r = typingNow.recOf(u);
              return (
                r !== undefined &&
                (r.kind === "unknown" ||
                  r.kind === "dyn" ||
                  (r.kind === "union" && r.unknown === true))
              );
            },
            false,
            true,
          );
        // A choice's value may be a copy of a holder only lent to be read, whose `Mut` a name
        // owning it could change through.
        const mustBorrow =
          borrowing ||
          (noMove && nonCopyable) ||
          (this.readsShared && typingNow.holdsMut(type));
        const bound =
          mustBorrow && !this.typing().isCopy(type)
            ? this.ctx.tables().typing.refType(type, false)
            : type;
        const node: Expr = {
          id: p.id,
          kind: "ident",
          name: p.name,
          start: p.start,
          end: p.end,
        };
        if (this.aliasing > 0) this.ctx.alias(p.name, bound, node);
        else this.ctx.bind(p.name, bound, node);
        {
          this.recordPattern(p, type, { kind: "any" });
          return;
        }
      }
      case "literal": {
        // `undefined` is the one name a literal pattern holds.
        if (p.value.kind === "null" || p.value.kind === "ident") {
          if (!optional) throw this.neverMatches(p, type);
          this.ctx.value(p.value);
          {
            this.recordPattern(p, type, { kind: "none" });
            return;
          }
        }
        let t = this.ctx.value(p.value);
        // A number takes the matched type's number type, as a literal operand does.
        const numeric = members.find(isNumeric);
        if (isNumeric(t) && members.filter(isNumeric).length > 1) {
          throw catalogued(
            "E0607",
            "expr.matchNumberUnion",
            [this.typing().show(type)],
            p.start,
            p.end,
          );
        }
        if (isNumeric(t) && numeric !== undefined && t !== numeric) {
          this.ctx.coerceAs(p.value, t, numeric, "expr.cantMatch", []);
          t = numeric;
        }
        if (!comparable(this.ctx.tables().typing, type, t))
          throw this.neverMatches(p, type);
        {
          this.recordPattern(p, type, {
            kind: "literal",
            value: literalOf(p.value),
          });
          return;
        }
      }
      // `low..=high` tests an integer, or a string of one character, between its two ends.
      case "range": {
        const text = p.low.kind === "string";
        if (!text && members.filter(isInteger).length > 1) {
          throw catalogued(
            "E0607",
            "expr.matchRangeUnion",
            [this.ctx.typing().show(type)],
            p.start,
            p.end,
          );
        }
        const member = text
          ? members.find((m) => m === "string")
          : members.find(isInteger);
        if (member === undefined) throw this.neverMatches(p, type);
        const low = this.rangeEnd(p.low, text);
        const high = this.rangeEnd(p.high, text);
        if (low > high)
          throw catalogued("E0607", "expr.rangeEmpty", [], p.start, p.end);
        if (!text) {
          const [least, most] = range(member as Integer);
          if (low < least || high > most)
            throw catalogued(
              "E0607",
              "expr.rangePast",
              [this.ctx.typing().show(member), `${least}`, `${most}`],
              p.start,
              p.end,
            );
        }
        {
          this.recordPattern(p, type, { kind: "range", member, low, high });
          return;
        }
      }
      // A template tests a string's pieces, and each hole binds the text between them as a
      // string of its own.
      case "template": {
        if (!members.includes("string")) throw this.neverMatches(p, type);
        for (let k: usize = 1; k + 1 < p.quasis.length; k++) {
          if (p.quasis[k] === "")
            throw catalogued(
              "E0607",
              "expr.templatePatternHoles",
              [],
              p.start,
              p.end,
            );
        }
        let holes: Pattern[] = [];
        for (const hole of p.holes) {
          this.pattern(hole, "string", false, false);
          holes.push(clonePattern(hole));
        }
        {
          this.recordPattern(p, type, {
            kind: "template",
            quasis: p.quasis.slice(),
            holes,
          });
          return;
        }
      }
      // A regex tests that it finds a match in a string, and each named group binds what it
      // took, typed as the match's `groups` types it.
      case "regex": {
        if (!members.includes("string")) throw this.neverMatches(p, type);
        const regex = this.ctx.value(p.value) as RegexType;
        const named = this.groupTypes(regex);
        if (named.length !== p.holes.length)
          throw catalogued(
            "E0607",
            "expr.regexPatternGroups",
            [],
            p.start,
            p.end,
          );
        let holes: Pattern[] = [];
        for (const hole of p.holes) {
          const found =
            hole.kind === "ident"
              ? named.find(([name]) => name === hole.name)
              : undefined;
          if (found === undefined)
            throw catalogued(
              "E0607",
              "expr.regexPatternGroups",
              [],
              p.start,
              p.end,
            );
          this.pattern(hole, found![1], false, false);
          holes.push(clonePattern(hole));
        }
        {
          this.recordPattern(p, type, { kind: "regex", regex, holes });
          return;
        }
      }
      // `n: i64` tests for the members of the matched union that are the written type, and binds
      // the value as the union of them.
      case "typed": {
        const preset = this.ctx.tables().unionArms.get(p.id);
        const wanted =
          preset !== undefined
            ? this.ctx.typeHere(preset)
            : this.ctx.resolveType(p.type);
        let held: Type[] = [];
        for (const m of members)
          if (this.ctx.tables().typing.fits(m, wanted)) held.push(m);
        if (held.length === 0) throw this.neverMatches(p, type);
        const inner = this.ctx.tables().typing.unionType(held.slice());
        this.pattern(p.target, inner, borrowing, noMove);
        {
          this.recordPattern(p, type, {
            kind: "typed",
            held,
            inner,
            arg: clonePattern(p.target),
          });
          return;
        }
      }
      // `code @ 400..=499` binds the whole value the pattern after `@` tests. Both binding a value
      // that isn't Copy would move it twice, so only a borrowing match may.
      case "at": {
        this.pattern(p.pattern, type, borrowing, noMove);
        if (
          bindings(p.pattern).length > 0 &&
          !borrowing &&
          !this.ctx.typing().isCopy(type)
        ) {
          throw catalogued(
            "E0607",
            "expr.atBindingNotCopy",
            [this.ctx.typing().show(type)],
            p.start,
            p.end,
          );
        }
        this.pattern(p.target, type, borrowing, noMove);
        {
          this.recordPattern(p, type, {
            kind: "at",
            target: clonePattern(p.target),
            pattern: clonePattern(p.pattern),
          });
          return;
        }
      }
      case "variant": {
        if (p.name === "Some" && optional && p.args?.length === 1) {
          const inner = this.ctx
            .tables()
            .typing.unionType(members.filter((m) => m !== "null"));
          this.pattern(p.args[0]!, inner, borrowing, noMove);
          {
            this.recordPattern(p, type, {
              kind: "some",
              inner,
              arg: clonePattern(p.args[0]!),
            });
            return;
          }
        }
        const member = this.enumMember(p);
        if (member !== undefined) {
          if (!comparable(this.ctx.tables().typing, type, member))
            throw this.neverMatches(p, type);
          {
            this.recordPattern(p, type, {
              kind: "literal",
              value: this.typing().rec(member).value,
              member,
            });
            return;
          }
        }
        const v = variantNamed(this.typing(), members, p.name);
        const among =
          v === undefined ? this.classAmong(members, p.name) : undefined;
        if (among !== undefined) {
          const { named, shapes } = among;
          testsDyns(this.ctx, type, named, "expr.classPatternDyn", {
            start: p.start,
            end: p.end,
          });
          // `Circle({ radius })` is an object pattern that tests for one class of the union.
          const count: usize = p.args !== undefined ? p.args.length : 0;
          if (count === 0 || (count === 1 && p.args![0]!.kind === "wildcard")) {
            this.recordPattern(p, type, {
              kind: "object",
              shapes,
              fields: [],
            });
            return;
          }
          if (count > 1)
            throw catalogued(
              "E0607",
              "expr.classPatternShape",
              [p.name],
              p.start,
              p.end,
            );
          const inner: Ref<Pattern> = p.args![0]!;
          if (inner.kind !== "object")
            throw catalogued(
              "E0607",
              "expr.classPatternShape",
              [p.name],
              p.start,
              p.end,
            );
          const test = this.objectTest(inner, shapes, type, borrowing, noMove);
          {
            this.recordPattern(p, type, test);
            return;
          }
        }
        if (v === undefined) throw this.neverMatches(p, type);
        const count: usize = p.args !== undefined ? p.args.length : 0;
        if (count !== this.typing().rec(v).fields.length) {
          const held = this.typing().rec(v).fields.length;
          throw catalogued(
            "E0607",
            held === 1
              ? "expr.variantPatternOneValue"
              : "expr.variantPatternValues",
            [this.typing().rec(v).name, `${held}`],
            p.start,
            p.end,
          );
        }
        let args: Pattern[] = [];
        if (p.args !== undefined) {
          for (let i: usize = 0; i < p.args.length; i++) {
            this.pattern(
              p.args[i]!,
              this.typing().rec(v).fields[i]!.type,
              borrowing,
              noMove,
            );
            args.push(clonePattern(p.args[i]!));
          }
        }
        {
          this.recordPattern(p, type, { kind: "variant", variant: v, args });
          return;
        }
      }
      // An object pattern tests the members that hold every field it names; each field's pattern
      // meets that field's type across them.
      case "object": {
        const test = this.objectTest(p, members, type, borrowing, noMove);
        {
          this.recordPattern(p, type, test);
          return;
        }
      }
      case "array": {
        if (p.rest !== undefined)
          throw unsupported("unsupported.restPatterns", p.rest);
        let tuple = false;
        for (const t of members) if (this.typing().isTuple(t)) tuple = true;
        if (tuple) {
          const test = this.tupleTest(p, members, type, borrowing, noMove);
          {
            this.recordPattern(p, type, test);
            return;
          }
        }
        for (const x of p.elements)
          if (x === undefined)
            throw unsupported("unsupported.holesInArrayPatterns", p);
        let array: ArrayType | undefined = undefined;
        for (const m of members)
          if (array === undefined && isArray(this.typing(), m))
            array = m as ArrayType;
        if (array === undefined || members.length > 1)
          throw this.neverMatches(p, type);
        if (soaElementClass(this.typing(), array) !== undefined)
          throw catalogued(
            "E0801",
            "expr.soaPatternUnsupported",
            [this.typing().show(array)],
            p.start,
            p.end,
          );
        const element = this.typing().rec(array).element;
        let items: Pattern[] = [];
        for (const item of p.elements) {
          if (item === undefined) continue;
          this.pattern(item, element, borrowing, noMove);
          items.push(clonePattern(item));
        }
        {
          this.recordPattern(p, type, { kind: "array", element, items });
          return;
        }
      }
      // Every alternative binds the names the first does, which are the same bindings.
      case "or": {
        this.pattern(p.patterns[0]!, type, borrowing, noMove);
        const names = this.boundNames(p.patterns[0]!);
        this.aliasing++;
        try {
          for (let i: usize = 1; i < p.patterns.length; i++) {
            const alt: Ref<Pattern> = p.patterns[i]!;
            this.pattern(alt, type, borrowing, noMove);
            const own = this.boundNames(alt);
            const lacking = names.find((n) => !own.includes(n));
            if (lacking !== undefined)
              throw catalogued(
                "E0607",
                "expr.alternativeLacks",
                [lacking],
                alt.start,
                alt.end,
              );
            if (own.length !== names.length)
              throw catalogued(
                "E0607",
                "expr.alternativeTwice",
                [],
                alt.start,
                alt.end,
              );
          }
        } finally {
          this.aliasing--;
        }
        let alternatives: Pattern[] = [];
        for (const alt of p.patterns) alternatives.push(clonePattern(alt));
        {
          this.recordPattern(p, type, { kind: "or", alternatives });
          return;
        }
      }
      default:
        throw unsupported("unsupported.patternsOfKind", p, [p.kind]);
    }
  }

  // A name bound to a mutable reference inside the matched value is a copy of that reference.
  /** @throws {CompileError} */
  bindingsRelend(
    this: Mut<this>,
    p: Ref<Pattern>,
    subject: Ref<Expr>,
    type: Type,
  ): void {
    for (const b of bindings(p)) {
      const id = this.ctx.held().locals.getById(b.id);
      if (id === undefined) continue;
      const bound = this.ctx.view().arenas.localOf(id).type;
      if (this.typing().holdsMut(bound)) {
        this.ctx.relends(subject, type);
        return;
      }
    }
  }

  // The names a checked pattern binds; a bare name may be an enum's member instead.
  private boundNames(this: Mut<this>, p: Ref<Pattern>): string[] {
    let names: string[] = [];
    for (const b of bindings(p))
      if (this.ctx.held().locals.getById(b.id) !== undefined)
        names.push(b.name);
    return names;
  }

  // A range's end: an integer, or a one-character string's code point.
  /** @throws {CompileError} */
  private rangeEnd(e: Ref<Expr>, text: boolean): bigint {
    if (text && e.kind === "string" && [...e.value].length === 1)
      return BigInt(e.value.codePointAt(0)!);
    if (!text && e.kind === "int") return e.value;
    if (!text && e.kind === "unary" && e.op === "-" && e.operand.kind === "int")
      return -e.operand.value;
    throw catalogued(
      "E0607",
      text ? "expr.rangeEndCharacter" : "expr.rangeEndInteger",
      [],
      e.start,
      e.end,
    );
  }

  // `[0, y]` over tuples: an object test of fields `0`, `1`, ... over the tuples of exactly that
  // many elements, since an object test alone would let a longer tuple match. A hole leaves its
  // position untested.
  /** @throws {CompileError} */
  private tupleTest(
    this: Mut<this>,
    p: Ref<Extract<Pattern, { kind: "array" }>>,
    members: Ref<Type[]>,
    type: Type,
    borrowing: boolean,
    noMove: boolean,
  ): PatternTest {
    let tuples: Type[] = [];
    for (const m of members) {
      if (!this.typing().isTuple(m)) continue;
      const r = this.typing().rec(m as ObjectType);
      const fixed =
        r.required === undefined &&
        r.rest === undefined &&
        this.typing().tailOf(m as ObjectType).length === 0;
      if (
        fixed &&
        this.typing().elementsOf(m as ObjectType).length === p.elements.length
      )
        tuples.push(m);
    }
    if (tuples.length === 0) throw this.neverMatches(p, type);
    let props: PatternProp[] = [];
    let i: usize = 0;
    for (const item of p.elements) {
      const key = String(i);
      i++;
      if (item === undefined) continue;
      props.push({
        id: nextId(this.ctx.tables().ids),
        key,
        value: clonePattern(item),
        start: item.start,
        end: item.end,
      });
    }
    const shape: Extract<Pattern, { kind: "object" }> = {
      id: nextId(this.ctx.tables().ids),
      kind: "object",
      props,
      rest: undefined,
      start: p.start,
      end: p.end,
    };
    return this.objectTest(shape, tuples, type, borrowing, noMove);
  }

  // What an object pattern tests among the members it may meet: those that hold every field it
  // names, each field's pattern meeting that field's type across them.
  /** @throws {CompileError} */
  private objectTest(
    this: Mut<this>,
    p: Ref<Extract<Pattern, { kind: "object" }>>,
    members: Ref<Type[]>,
    type: Type,
    borrowing: boolean,
    noMove: boolean,
  ): PatternTest {
    let keys: string[] = [];
    for (const prop of p.props) {
      if (typeof prop.key !== "string")
        throw unsupported("unsupported.computedKeysInPatterns", prop);
      keys.push(prop.key);
    }
    // A member is ruled out by a field it lacks, or by a literal field the pattern's literal
    // contradicts, as a discriminant does.
    let shapes: Type[] = [];
    for (const m of members) if (this.shapeMatches(m, p, keys)) shapes.push(m);
    if (shapes.length === 0) throw this.neverMatches(p, type);
    // A Dyn's fields are read by calls, which a pattern doesn't make, so one it would match is
    // refused rather than passed over.
    for (const m of members) {
      const r = recOf(this.typing(), m);
      if (r?.kind !== "dyn") continue;
      const fields = this.typing().fieldsOf(r.of);
      if (this.holdsFields(fields, p, keys))
        throw catalogued(
          "E0607",
          "expr.objectPatternDyn",
          [this.typing().show(m)],
          p.start,
          p.end,
        );
    }
    let wanted: DynField[] = [];
    for (let i: usize = 0; i < p.props.length; i++) {
      const val: Ref<Pattern> = p.props[i]!.value;
      wanted.push({
        name: keys[i]!,
        literal: val.kind === "literal" ? literalOf(val.value) : undefined,
      });
    }
    for (const m of members)
      testsDyns(
        this.ctx,
        m,
        { fields: wanted.map((w) => ({ ...w })) },
        "expr.objectPatternDynHeld",
        { start: p.start, end: p.end },
      );
    let cantMove = noMove || shapes.length > 1;
    if (!cantMove && shapes.length === 1) {
      const lowShape = this.ctx.tables().typing.lower(shapes[0]!);
      const lowKind = kindOf(this.typing(), lowShape);
      if (
        (lowKind !== "object" && lowKind !== "class") ||
        this.typing().disposable(lowShape)
      )
        cantMove = true;
    }
    let fields: [string, Pattern, Type][] = [];
    for (let i: usize = 0; i < p.props.length; i++) {
      let held: Type[] = [];
      for (const m of shapes)
        held.push(
          objectFields(this.ctx.tables().typing, m as Shape).find(
            (f) => f.name === keys[i],
          )!.type,
        );
      const written = this.ctx.tables().typing.unionType(held.slice());
      const unfolded = looksInside(p.props[i]!.value)
        ? this.ctx.tables().typing.unfold(written)
        : written;
      const ft = looksInside(p.props[i]!.value)
        ? openedUnion(this.ctx.tables().typing, unfolded, held)
        : written;
      this.refuseRebuilt(shapes, keys[i]!, ft, p.props[i]!.value);
      // Below a type parameter the field may be stored as more than its bound reads.
      let apart = cantMove || ft !== written;
      if (!apart) {
        const shape = this.ctx.tables().typing.lower(shapes[0]!);
        const stored =
          shape !== shapes[0]! && typeof shape !== "string"
            ? this.ctx.tables().typing.field(shape, keys[i]!)
            : undefined;
        if (stored !== undefined)
          apart = splitsDisposer(this.ctx.tables().typing, stored.type, ft);
      }
      this.pattern(p.props[i]!.value, ft, borrowing, apart);
      fields.push([keys[i]!, clonePattern(p.props[i]!.value), ft]);
    }
    if (p.rest === undefined) return { kind: "object", shapes, fields };
    // `...name` binds an object of the fields the pattern doesn't name, which only one shape has.
    const named: Ref<Pattern> = p.rest!;
    if (named.kind !== "ident")
      throw unsupported("unsupported.restPatternsOtherThanName", named);
    if (shapes.length > 1)
      throw catalogued(
        "E0607",
        "expr.restOneShape",
        [],
        named.start,
        named.end,
      );
    const restType = this.restOf(shapes[0]!, keys, named);
    // The object is a new one, so what is only borrowed goes into it as a copy.
    const inner =
      borrowing || cantMove ? this.typing().holdsInterior(restType) : undefined;
    if (inner !== undefined)
      throw catalogued(
        "E0212",
        "expr.restCopied",
        [named.name, this.typing().rec(inner).which],
        named.start,
        named.end,
      );
    this.pattern(named, restType, borrowing, cantMove);
    return {
      kind: "object",
      shapes,
      fields,
      rest: [clonePattern(named), restType],
    };
  }

  // Below a type parameter a field may be stored as another recursive type than its bound reads,
  // which it is copied into, as what is only moved can't be.
  /** @throws {CompileError} */
  private refuseRebuilt(
    this: Mut<this>,
    shapes: Ref<Type[]>,
    key: string,
    read: Type,
    at: Ref<Pattern>,
  ): void {
    if (typeof read === "string") return;
    if (!shapes.some((m) => kindOf(this.typing(), m) === "param")) return;
    if (!this.typing().holdsMoveOnly(read)) return;
    for (const m of shapes) {
      const low = this.ctx.tables().typing.lower(m);
      const shape = this.ctx.tables().typing.unfold(low);
      const parts =
        kindOf(this.typing(), shape) === "union"
          ? membersOf(this.typing(), shape)
          : [shape];
      for (const part of parts) {
        const u = this.ctx.tables().typing.unfold(part);
        const kind = kindOf(this.typing(), u);
        if (kind !== "object" && kind !== "class") continue;
        const stored = this.typing().field(u as ObjectType | ClassType, key);
        if (
          stored !== undefined &&
          this.ctx.tables().typing.rebuilds(stored.type, read)
        )
          throw catalogued(
            "E0101",
            "expr.neverRebuilt",
            [this.typing().show(stored.type), this.typing().show(read)],
            at.start,
            at.end,
          );
      }
    }
  }

  // The object of a shape's public fields that an object pattern's `...rest` takes.
  /** @throws {CompileError} */
  private restOf(
    this: Mut<this>,
    shape: Type,
    keys: Ref<string[]>,
    at: Ref<Pattern>,
  ): Type {
    const r = recOf(this.typing(), shape);
    if (r?.kind !== "object" && r?.kind !== "class")
      throw unsupported("unsupported.restPatternsOverParamFields", at);
    const all =
      r.kind === "class"
        ? this.typing().allFields(shape as ClassType)
        : r.fields.slice();
    let fields: Field[] = [];
    for (const f of all)
      if (!keys.includes(f.name) && (f.access ?? "public") === "public")
        fields.push({ name: f.name, type: f.type });
    return this.ctx.tables().typing.objectType(fields);
  }

  // The class a pattern names, and the members among a type's that are one, itself or through their
  // bases, as `instanceof` tells.
  private classAmong(
    members: Ref<Type[]>,
    name: string,
  ): { named: ClassType; shapes: Type[] } | undefined {
    let named: ClassType | undefined = undefined;
    let shapes: Type[] = [];
    for (const m of members) {
      let c: Type | undefined = m;
      while (c !== undefined) {
        const r = recOf(this.typing(), c);
        if (r?.kind !== "class") break;
        if (r.name === name || r.generic?.name === name) {
          named = c as ClassType;
          shapes.push(m);
          break;
        }
        c = r.base;
      }
    }
    return named !== undefined ? { named, shapes } : undefined;
  }

  // Whether a member of a matched union can meet an object pattern: it holds every field the
  // pattern names, none a literal the pattern's literal contradicts.
  private shapeMatches(
    this: Mut<this>,
    m: Type,
    p: Ref<Extract<Pattern, { kind: "object" }>>,
    keys: Ref<string[]>,
  ): boolean {
    const r = recOf(this.typing(), m);
    const bound =
      r?.kind === "param" ? recOf(this.typing(), r.bound) : undefined;
    const boxed =
      r?.kind === "recursive" ? recOf(this.typing(), r.of) : undefined;
    if (!(
      r?.kind === "object" ||
      r?.kind === "class" ||
      bound?.kind === "object" ||
      bound?.kind === "interface" ||
      boxed?.kind === "object" ||
      boxed?.kind === "class"
    ))
      return false;
    const fields = objectFields(this.ctx.tables().typing, m as Shape);
    return this.holdsFields(fields, p, keys);
  }

  // Whether `fields` are all those an object pattern names, none a literal the pattern's literal
  // contradicts.
  private holdsFields(
    this: Mut<this>,
    fields: Ref<Field[]>,
    p: Ref<Extract<Pattern, { kind: "object" }>>,
    keys: Ref<string[]>,
  ): boolean {
    for (let i: usize = 0; i < p.props.length; i++) {
      const field = fields.find((f) => f.name === keys[i]);
      if (
        field === undefined ||
        contradicts(this.typing(), p.props[i]!.value, field.type)
      )
        return false;
    }
    return true;
  }

  // A C-like enum's member named by a pattern, `Color.Red`.
  /** @throws {CompileError} */
  private enumMember(
    this: Mut<this>,
    p: Ref<Extract<Pattern, { kind: "variant" }>>,
  ): LiteralType | undefined {
    const parts = p.name.split(".");
    if (p.args !== undefined || parts.length < 2) return undefined;
    const owner = parts[0]!;
    return this.ctx.lookup(owner, undefined) === undefined &&
      this.ctx.enums().has(owner)
      ? this.ctx.enumMember(owner, parts[1]!)
      : undefined;
  }

  // Whether a tagged template is a quote rather than a call of a tag the program declares.
  isQuote(this: Mut<this>, e: Ref<Extract<Expr, { kind: "tagged" }>>): boolean {
    return (
      e.tag.kind === "ident" &&
      (e.tag.name === "quote" || e.tag.name === "quoteType") &&
      this.ctx.lookup(e.tag.name, undefined) === undefined &&
      !this.ctx.byName().has(e.tag.name)
    );
  }

  // `` tag`a ${x} b` `` calls the tag with the template's text, an array of strings known while
  // compiling, then an array of its values for the tag's rest parameter.
  /** @throws {CompileError} */
  untag(this: Mut<this>, e: Ref<Extract<Expr, { kind: "tagged" }>>): Expr {
    if (
      e.tag.kind === "member" &&
      e.tag.name === "raw" &&
      this.isString(e.tag.object)
    ) {
      if (e.typeArgs.length > 0)
        throw catalogued("E0106", "expr.stringRawTypeArgs", [], e.start, e.end);
      if (e.template.kind !== "template")
        throw catalogued(
          "E1107",
          "expr.tagTemplate",
          [],
          e.template.start,
          e.template.end,
        );
      const tables = this.ctx.tables();
      return tables.rewrites.replace(
        e,
        rawTemplate(e.template.raw, e.template.exprs, {
          start: e.start,
          end: e.end,
        }),
      );
    }
    const unbound =
      e.tag.kind === "ident" &&
      this.ctx.lookup(e.tag.name, undefined) === undefined;
    const named =
      unbound && e.tag.kind === "ident"
        ? this.bodyNamed(e.tag.name)
        : undefined;
    const target = named === undefined ? undefined : cloneSignature(named);
    if (unbound && e.tag.kind === "ident" && target === undefined)
      throw catalogued(
        "E0401",
        "expr.unknownFunction",
        [e.tag.name, didYouMean(e.tag.name, this.ctx.names(e.tag.start))],
        e.tag.start,
        e.tag.end,
      );
    if (target === undefined || e.tag.kind !== "ident")
      throw catalogued("E1107", "expr.tagFunction", [], e.tag.start, e.tag.end);
    if (!tagStrings(target.params[0])) {
      throw catalogued(
        "E1107",
        "expr.tagStrings",
        [e.tag.name],
        e.tag.start,
        e.tag.end,
      );
    }
    if (target.params.length !== 2 || !target.params[1]!.rest)
      throw catalogued(
        "E1107",
        "expr.tagShape",
        [e.tag.name],
        e.tag.start,
        e.tag.end,
      );
    if (e.template.kind !== "template")
      throw catalogued(
        "E1107",
        "expr.tagTemplate",
        [],
        e.template.start,
        e.template.end,
      );
    const at = { start: e.template.start, end: e.template.end };
    const stringsId = nextId(this.ctx.tables().ids);
    let texts: Elements = [];
    for (const value of e.template.quasis)
      texts.push({
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value,
        start: at.start,
        end: at.end,
      });
    const strings: Expr = {
      id: stringsId,
      kind: "array",
      elements: texts,
      start: at.start,
      end: at.end,
    };
    let given: Elements = [];
    for (const x of e.template.exprs) given.push(cloneExpr(x));
    const values: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "array",
      elements: given,
      start: at.start,
      end: at.end,
    };
    const tables = this.ctx.tables();
    const called = tables.rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: cloneExpr(e.tag),
      typeArgs: cloneTypeNodes(e.typeArgs),
      args: [strings, values],
      optional: false,
      start: e.start,
      end: e.end,
    });
    this.ctx.tables().tagCalls.addId(called.id);
    return called;
  }

  // Whether `e` names the global `String`, which nothing in the program shadows.
  isString(this: Mut<this>, e: Ref<Expr>): boolean {
    return (
      e.kind === "ident" &&
      e.name === "String" &&
      this.ctx.lookup("String", undefined) === undefined &&
      !this.ctx.classes().has("String") &&
      !this.ctx.byName().has("String") &&
      !this.ctx.byName().has("const String") &&
      !this.ctx.enums().has("String")
    );
  }

  // A generic function value, or a generic arrow, rewritten as an arrow calling it with its
  // arguments: given a function type, its parameters take that type's, and the call inside
  // infers the generic function's types from them.
  /** @throws {CompileError} */
  isMockFn(this: Mut<this>, t: Type): boolean {
    const held = this.heldBy(t);
    const r = recOf(this.typing(), held);
    if (r?.kind !== "class") return false;
    const node = this.clsNode(held as ClassType);
    const name = node.name;
    const start = node.start;
    return (
      name === "MockFn" &&
      stdModuleAt(this.ctx.tables().files, start) === "std:test"
    );
  }

  // Whether `e` is a MockFn value that can be forwarded into an expected function or callable Dyn.
  /** @throws {CompileError} */
  private isMockExpr(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "ident") {
      const local = this.ctx.lookup(e.name, undefined);
      if (local === undefined) return false;
      const localType = this.lc(local).type;
      return this.isMockFn(localType);
    }
    if (e.kind === "call" && e.callee.kind === "ident") {
      const body = this.bodyNamed(e.callee.name);
      if (body === undefined) return false;
      const name = body.name;
      const start = body.start;
      return (
        /^(__fnVoid|fn)(-fsh\d+)?$/.test(name) &&
        stdModuleAt(this.ctx.tables().files, start) === "std:test"
      );
    }
    return false;
  }

  private forwardMockArrow(
    this: Mut<this>,
    receiver: Expr,
    paramCount: usize,
    isRest: boolean,
    at: Ref<Span>,
  ): Expr {
    let params: Param[] = [];
    let callArgs: Expr[] = [];
    for (let i: usize = 0; i < paramCount; i++) {
      const pname = `__mock_arg${i}`;
      const rest = isRest && i + 1 === paramCount;
      params.push({
        start: at.start,
        end: at.end,
        id: nextId(this.ctx.tables().ids),
        pattern: {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: pname,
          start: at.start,
          end: at.end,
        },
        type: undefined,
        optional: false,
        rest,
        default: undefined,
        modifiers: [],
        decorators: [],
        comptime: false,
      });
      const ident: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: pname,
        start: at.start,
        end: at.end,
      };
      callArgs.push(
        rest
          ? {
              id: nextId(this.ctx.tables().ids),
              kind: "spread",
              value: ident,
              start: at.start,
              end: at.end,
            }
          : ident,
      );
    }
    const callExpr: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: receiver,
        name: "call",
        optional: false,
        start: at.start,
        end: at.end,
      },
      typeArgs: [],
      args: callArgs,
      optional: false,
      start: at.start,
      end: at.end,
    };
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params,
      returnType: undefined,
      throws: undefined,
      body: callExpr,
      start: at.start,
      end: at.end,
    };
  }

  private replaceMockExpr(this: Mut<this>, id: usize, into: Expr): Expr {
    return this.ctx.tables().rewrites.replaceAt(id, into);
  }

  // A MockFn meeting a function type or stored callable Dyn becomes a forwarding arrow calling
  // `.call(...)` (or `.__bind(...)` when stored as a Dyn so the original mock is never moved).
  /** @throws {CompileError} */
  private mockArrow(this: Mut<this>, e: Ref<Expr>, t: Type): Expr | undefined {
    let fnType: FunctionType | undefined = undefined;
    let dynType: DynType | undefined = undefined;
    const r = recOf(this.typing(), t);
    if (r?.kind === "function" && r.generic === undefined) {
      fnType = t as FunctionType;
    } else if (r?.kind === "dyn" && this.isCallable(t)) {
      dynType = t as DynType;
      fnType = this.typing().callableOf.get(r.of);
    } else if (r?.kind === "union") {
      let callables: DynType[] = [];
      for (const m of r.members)
        if (this.isCallable(m)) callables.push(m as DynType);
      if (callables.length === 1) {
        dynType = callables[0]!;
        fnType = this.typing().callableOf.get(this.typing().rec(dynType).of);
      }
    }
    if (fnType === undefined) return undefined;
    const fnRec = this.typing().rec(fnType);
    if (fnRec.generic !== undefined) return undefined;
    if (!this.isMockExpr(e)) return undefined;
    const at = { start: e.start, end: e.end };
    const id = e.id;
    const paramCount = fnRec.params.length;
    const isRest = fnRec.rest === true;
    const targetDyn: DynType =
      dynType !== undefined
        ? dynType
        : this.ctx.tables().typing.callableType(fnType);
    const mockIdent: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "__mock_fn",
      start: at.start,
      end: at.end,
    };
    const inner = this.forwardMockArrow(mockIdent, paramCount, isRest, at);
    const outer: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params: [
        {
          start: at.start,
          end: at.end,
          id: nextId(this.ctx.tables().ids),
          pattern: {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: "__mock_fn",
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
        },
      ],
      returnType: undefined,
      throws: undefined,
      body: inner,
      start: at.start,
      end: at.end,
    };
    const fresh = withIdExpr(cloneExpr(e), nextId(this.ctx.tables().ids), 0);
    const bindCall: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: fresh,
        name: "__bind",
        optional: false,
        start: at.start,
        end: at.end,
      },
      typeArgs: [],
      args: [outer],
      optional: false,
      start: at.start,
      end: at.end,
    };
    const replaced = this.replaceMockExpr(id, bindCall);
    if (replaced.kind === "call" && replaced.args.length === 1) {
      const repOuter: Ref<Expr> = replaced.args[0]!;
      if (repOuter.kind === "arrow" && !Array.isArray(repOuter.body)) {
        const repInner: Ref<Expr> = repOuter.body;
        this.ctx
          .tables()
          .mockArrows.set(repInner.id, { fnType, dynType: targetDyn });
      }
    }
    return replaced;
  }

  /** @throws {CompileError} */
  instanceArrow(this: Mut<this>, e: Ref<Expr>): Expr | undefined {
    if (
      e.kind === "arrow" &&
      (instantiated(e) || this.ctx.takesInterface(e.params))
    ) {
      const lifted = this.ctx.liftArrow(e);
      return this.identArrow(lifted) ?? lifted;
    }
    return this.identArrow(e);
  }

  /** @throws {CompileError} */
  private identArrow(this: Mut<this>, e: Ref<Expr>): Expr | undefined {
    if (e.kind !== "ident") return undefined;
    const name = this.genericNamed(e);
    const named = name === undefined ? undefined : this.bodyNamed(name);
    if (named === undefined) return undefined;
    const f = cloneSignature(named);
    const at = { start: e.start, end: e.end };
    this.plainParams(f, e);
    // Its parameters keep the names it declares, unless one would hide it.
    const names = f.params.map((p, i) =>
      p.pattern.kind === "ident" && p.pattern.name !== name
        ? p.pattern.name
        : `arg${i}`,
    );
    // The locals of the body around it a lifted function takes are the arrow's to lend it.
    const own = names.slice(
      0,
      (names.length - (f.env !== undefined ? f.env.length : 0)) as i64,
    );
    const params: Param[] = own.map((n): Param => ({
      ...at,
      id: nextId(this.ctx.tables().ids),
      pattern: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: n,
        ...at,
      },
      type: undefined,
      optional: false,
      rest: false,
      default: undefined,
      modifiers: [],
      decorators: [],
      comptime: false,
    }));
    const call: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: name!,
        ...at,
      },
      typeArgs: [],
      args: names.map((n): Expr => ({
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: n,
        ...at,
      })),
      optional: false,
      ...at,
    };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replace(e, {
      id: 0,
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params,
      returnType: undefined,
      body: call,
      ...at,
    });
    this.ctx.tables().madeArrows.addId(arrow.id);
    this.ctx.tables().arrowNames.setId(arrow.id, e.name);
    const declaredId = this.ctx.byName().get(name!);
    if (declaredId !== undefined)
      this.ctx.tables().fnValueBodies.set(arrow.id, declaredId);
    return arrow;
  }

  // The generic function a name used as a value stands for: a top-level one, or a generic
  // arrow or nested function lifted out of its body, under the name it was lifted to.
  genericNamed(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
  ): string | undefined {
    const local = this.ctx.lookup(e.name, undefined);
    const written = local === undefined ? undefined : this.lc(local).type;
    const held = this.heldBy(written);
    const r = recOf(this.typing(), held);
    const generic = local !== undefined ? this.lc(local).generic : undefined;
    let name: string | undefined =
      local !== undefined
        ? this.ctx.view().arenas.bodyOf(generic)?.name
        : undefined;
    if (name === undefined && r?.kind === "closure") name = r.generic;
    if (
      name === undefined &&
      local === undefined &&
      genericIn(this.bodyNamed(e.name))
    )
      name = e.name;
    return name;
  }

  // An arrow passes each of its arguments on, so a parameter a call may leave out or spread
  // into has nothing to take it from.
  /** @throws {CompileError} */
  plainParams(this: Mut<this>, f: Ref<Body>, e: Ref<Expr>): void {
    let oddAt: i64 = -1;
    for (let k: usize = 0; k < f.params.length; k++)
      if (
        oddAt < 0 &&
        (this.ctx.view().defaulted.has(f.params[k]!) ||
          f.params[k]!.comptime ||
          f.params[k]!.rest)
      )
        oddAt = k as i64;
    if (oddAt >= 0) {
      const odd: Ref<Param> = f.params[oddAt as usize]!;
      throw unsupported(
        odd.comptime
          ? "unsupported.genericFunctionsWithComptimeParametersAsValues"
          : odd.rest
            ? "unsupported.genericFunctionsWithRestParametersAsValues"
            : "unsupported.genericFunctionsWithDefaultsAsValues",
        e,
      );
    }
  }

  // The Dyn of an interface a value meeting `t` is boxed into: `t` itself, or the one in an
  // Option, as an optional field's.
  boxedIn(this: Mut<this>, t: Type): DynType | undefined {
    if (this.boxesInto(t)) return t as DynType;
    if (this.typing().kindOf(t) !== "union") return undefined;
    const r = recOf(this.typing(), t);
    if (
      r?.kind === "union" &&
      r.members.length === 2 &&
      r.members.includes("null")
    ) {
      const other = r.members.find((m) => m !== "null")!;
      return this.boxesInto(other) ? (other as DynType) : undefined;
    }
    return undefined;
  }

  // Whether a value meeting `u` is boxed into it: a Dyn of an interface, not of a function or a
  // promise.
  private boxesInto(this: Mut<this>, u: Type): boolean {
    if (this.typing().kindOf(u) !== "dyn") return false;
    const r = recOf(this.typing(), u);
    if (r?.kind !== "dyn") return false;
    const of = r.of;
    return (
      !this.typing().callableOf.has(of) &&
      this.typing().promiseElement(of) === undefined
    );
  }

  // An object literal meeting a dictionary: the Map it is, made from its entries in order. A
  // spread dictionary's entries go in where it is written, and a key written again keeps its first
  // place with its last value, as a JavaScript object's does.
  /** @throws {CompileError} */
  private dictLiteral(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    t: MapType,
  ) {
    const at = { start: e.start, end: e.end };
    let entries: Elements = [];
    for (const p of e.props) {
      if (p.kind === "spread") {
        entries.push({
          id: nextId(this.ctx.tables().ids),
          kind: "spread",
          value: this.dictSpread(p.value),
          start: p.start,
          end: p.end,
        });
        continue;
      }
      if (p.kind !== "property" && p.kind !== "shorthand")
        throw unsupported("unsupported.methodsAndAccessorsInDictionary", p);
      const key: Expr =
        p.kind === "property"
          ? this.dictPropKey(p.key, { start: p.start, end: p.end })
          : {
              id: nextId(this.ctx.tables().ids),
              kind: "string",
              value: propName(p),
              start: p.start,
              end: p.end,
            };
      const value: Expr =
        p.kind === "property"
          ? cloneExpr(p.value)
          : {
              id: nextId(this.ctx.tables().ids),
              kind: "ident",
              name: p.name,
              start: p.start,
              end: p.end,
            };
      entries.push({
        id: nextId(this.ctx.tables().ids),
        kind: "array",
        elements: [key, value],
        start: p.start,
        end: p.end,
      });
    }
    const args: Expr[] =
      entries.length > 0
        ? [
            {
              id: nextId(this.ctx.tables().ids),
              kind: "array",
              elements: entries,
              ...at,
            },
          ]
        : [];
    const map: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "new",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "Map",
        ...at,
      },
      args,
      typeArgs: [],
      ...at,
    };
    const made = this.become(e, map);
    this.ctx.exprsState.wanted.setId(made.id, t);
  }

  // `...d` in a dictionary literal: d's entries, read without taking d.
  /** @throws {CompileError} */
  private dictSpread(this: Mut<this>, from: Ref<Expr>): Expr {
    if (from.kind === "ident") this.ctx.exprsState.objects.add(from.id);
    const t = this.ctx.value(from);
    this.ctx.exprsState.once.add(from.id);
    if (this.dictOf(t) === undefined)
      throw catalogued(
        "E0119",
        "expr.dictionarySpread",
        [this.typing().show(t)],
        from.start,
        from.end,
      );
    return this.dictMethod(from, "entries", [], {
      start: from.start,
      end: from.end,
    });
  }

  // A dictionary literal's key: a name as the string it is, a computed one checked to be a string.
  /** @throws {CompileError} */
  private dictPropKey(
    this: Mut<this>,
    key: Ref<PropertyName>,
    at: Ref<Span>,
  ): Expr {
    const name = keyText(key);
    if (typeof key !== "string") return this.dictKey(key, true);
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "string",
      value: name,
      start: at.start,
      end: at.end,
    };
  }

  tupleElement(
    this: Mut<this>,
    source: Ref<Expr>,
    name: string,
    at: Ref<Span>,
  ): Expr {
    const id = nextId(this.ctx.tables().ids);
    const object = withIdExpr(
      cloneExpr(source),
      nextId(this.ctx.tables().ids),
      0,
    );
    return {
      id,
      kind: "member",
      object,
      name,
      optional: false,
      start: at.start,
      end: at.end,
    };
  }

  // The T of a `Promise<T>` a value meets, stored or taken by a parameter.
  promiseMet(this: Mut<this>, t: Type): Type | undefined {
    const r = recOf(this.typing(), t);
    const held = recOf(this.typing(), r?.kind === "param" ? r.bound : t);
    return held?.kind === "dyn"
      ? this.typing().promiseElement(held.of)
      : held?.kind === "interface"
        ? this.typing().promiseElement(
            (r?.kind === "param" ? r.bound! : t) as InterfaceType,
          )
        : undefined;
  }

  // `await p`: the future runs to completion, the async function stopping while it is pending,
  // and gives its value, or raises its error as a call would. It moves into the await.
  /** @throws {CompileError} */
  awaited(this: Mut<this>, e: Ref<Extract<Expr, { kind: "unary" }>>): Type {
    const locked = this.ctx.st.locked;
    if (locked !== undefined && this.ctx.st.counting)
      throw catalogued(
        "E0304",
        locked === "read" ? "expr.rcAwaitRead" : "expr.rcAwaitChanged",
        [locked],
        e.start,
        e.end,
      );
    if (locked !== undefined && locked !== "")
      throw catalogued("E0304", "expr.lockAwait", [locked], e.start, e.end);
    if (!this.ctx.st.async || this.ctx.st.syncMain)
      throw catalogued("E0301", "expr.awaitOutsideAsync", [], e.start, e.end);
    if (!this.ctx.st.awaitable.has(e))
      throw catalogued("E0801", "expr.awaitHere", [], e.start, e.end);
    this.ctx.tables().awaitedNow.addId(e.operand.id);
    let t = this.ctx.value(e.operand);
    if (this.typing().isPoison(t)) return t;
    if (isClassType(this.typing(), t) && this.cls(t).methods.has("__awaited")) {
      const through = this.awaitedThrough(e);
      if (through.kind === "unary") return this.awaited(through);
    }
    // Through a bound: in an instance, the concrete method's own future; in the definition, what
    // the bound's `Promise<T>` gives.
    const p = recOf(this.typing(), t);
    // In an instance, what the bound's `Promise<T>` gives, as the definition saw it.
    let element: Type | undefined = undefined;
    if (p !== undefined && p.kind === "param" && p.concrete !== undefined) {
      if (
        p.bound !== undefined &&
        kindOf(this.typing(), p.bound) === "interface"
      )
        element = this.typing().promiseElement(p.bound);
      t = p.concrete;
    }
    const r = recOf(this.typing(), t);
    const promise = r !== undefined && r.kind === "param" ? r.bound : t;
    const described =
      promise !== undefined && kindOf(this.typing(), promise) === "interface"
        ? this.typing().promiseElement(promise)
        : undefined;
    if (
      described !== undefined &&
      r !== undefined &&
      (r.kind === "interface" || r.kind === "param")
    ) {
      const thrown = this.typing().promiseThrows(promise!);
      if (thrown !== undefined) this.ctx.raise(e, thrown, "this Promise");
      return described;
    }
    if (r !== undefined && (r.kind === "param" || r.kind === "interface"))
      throw unsupported("unsupported.awaitsPromiseTParameters", e.operand);
    if (
      r !== undefined &&
      r.kind === "dyn" &&
      this.typing().promiseElement(r.of) !== undefined
    ) {
      const thrown = this.typing().promiseThrows(t);
      if (thrown !== undefined) this.ctx.raise(e, thrown, "this Promise");
      return this.typing().promiseElement(r.of)!;
    }
    if (r === undefined || (r.kind !== "future" && r.kind !== "handle"))
      throw catalogued(
        "E0305",
        "expr.awaitPromise",
        [this.typing().show(t)],
        e.operand.start,
        e.operand.end,
      );
    const gives = r.gives;
    const throws = r.throws;
    // A catch around it takes what the type says, whatever the closure behind it throws; the
    // closure's own error is raised last, so it is the one converted where it is raised.
    const promised = this.ctx.exprsState.promisedThrows.get(e.operand);
    if (promised !== undefined && promised !== throws)
      this.ctx.raise(e, promised, "this Promise");
    if (throws !== undefined) this.ctx.raise(e, throws, "this Promise");
    // It is that T when T stands for exactly what the future gives, so a type written over T, as
    // `T | null`, takes it as it takes T.
    if (
      element !== undefined &&
      this.ctx.tables().typing.lower(element) === gives
    )
      return element;
    return gives;
  }

  // `await x` of a class with an `__awaited` method, as std's ShellPromise, as `await
  // x.__awaited()`, as TypeScript awaits a thenable through its `then`.
  private awaitedThrough(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): Expr {
    const at = { start: e.operand.start, end: e.operand.end };
    const object = cloneExpr(
      this.ctx.tables().rewrites.rewritten(e.operand) ?? e.operand,
    );
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object,
      name: "__awaited",
      optional: false,
      start: at.start,
      end: at.end,
    };
    const operand: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee,
      typeArgs: [],
      args: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
    return this.become(e, {
      id: 0,
      kind: "unary",
      op: "await",
      operand,
      start: e.start,
      end: e.end,
    });
  }

  // The nearest class declaring `x` decides what it is, as in TypeScript: a class declaring only
  // a setter hides its base's getter.
  staticProperty(this: Mut<this>, e: Ref<Expr>): Static | undefined {
    if (e.kind !== "member" || e.optional) return undefined;
    const name = identName(e.object);
    if (name === undefined || this.ctx.lookup(name, undefined) !== undefined)
      return undefined;
    const c = this.ctx.classes().get(name) ?? this.ctx.definedClass(name);
    return c === undefined ? undefined : this.staticOf(c, e.name);
  }

  staticOf(this: Mut<this>, c: ClassId, name: string): Static | undefined {
    let at: ClassId | undefined = c;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      const field = b.staticFields.get(name);
      if (field !== undefined) return { declaring: at, field: field.access };
      const getter = b.statics.get(`get ${name}`);
      const setter = b.statics.get(`set ${name}`);
      if (getter !== undefined || setter !== undefined)
        return { declaring: at, getter, setter };
      at = b.base;
    }
    return undefined;
  }

  // Replaces `e` with `to`, keeping its own span and id.
  become(this: Mut<this>, e: Ref<Expr>, to: Expr): Expr {
    return this.ctx
      .tables()
      .rewrites.replace(
        { id: idOfExpr(e) },
        withIdExpr(to, 0, 0, [e.start, e.end]),
      );
  }

  // The dictionary an object literal written where `t` is expected makes: t's own, or an
  // optional field's.
  literalDict(this: Mut<this>, given: Type): MapType | undefined {
    let t = this.ctx.tables().typing.unfolded(given);
    if (isRefType(this.typing(), t))
      t = this.ctx.tables().typing.unfolded(this.typing().rec(t).to);
    return this.dictOf(t) ?? this.optionalDict(t);
  }

  // The one dictionary in a union whose other members no object literal can be, as an Option of
  // a dictionary or `string | [string, string][] | Record<string, string>`.
  optionalDict(this: Mut<this>, t: Type | undefined): MapType | undefined {
    const r = recOf(this.typing(), t);
    if (r === undefined || r.kind !== "union") return undefined;
    let found: MapType | undefined = undefined;
    for (const m of r.members) {
      const dict = this.dictOf(m);
      if (dict !== undefined) {
        if (found !== undefined) return undefined;
        found = dict;
        continue;
      }
      const kind = recOf(this.typing(), m)?.kind;
      if (
        kind !== undefined &&
        kind !== "array" &&
        kind !== "fixed" &&
        kind !== "class" &&
        kind !== "map"
      )
        return undefined;
    }
    return found;
  }

  // The dictionary a value is, or a reference to one is.
  dictOf(this: Mut<this>, t: Type): MapType | undefined {
    const r = recOf(this.typing(), t);
    const held = r !== undefined && r.kind === "ref" ? r.to : t;
    if (!isMapType(this.typing(), held)) return undefined;
    return this.typing().rec(held).dict !== undefined ? held : undefined;
  }

  dictMethod(
    this: Mut<this>,
    object: Ref<Expr>,
    name: string,
    args: Expr[],
    at: Ref<Span>,
  ): Call {
    const id = nextId(this.ctx.tables().ids);
    const call: Call = {
      id,
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(object),
        name,
        optional: false,
        start: at.start,
        end: at.end,
      },
      args,
      typeArgs: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
    this.ctx.tables().dictCalls.addId(call.id);
    return call;
  }

  // A dictionary's key, checked to be a string where it is written.
  /** @throws {CompileError} */
  dictKey(this: Mut<this>, key: Ref<Expr>, literal = false): Expr {
    const t = this.ctx.value(key);
    // In a literal, a key a number constant names is its name, as `{ [c.QUALITY]: 4 }` writes it.
    const r = recOf(this.typing(), t);
    if (
      literal &&
      r?.kind === "literal" &&
      typeof r.value !== "string" &&
      typeof r.value !== "boolean"
    ) {
      this.ctx.exprsState.once.add(key.id);
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: literalKey(r.value),
        start: key.start,
        end: key.end,
      };
    }
    this.ctx.coerceAs(key, t, "string", "expr.dictionaryKey", []);
    this.ctx.exprsState.once.add(key.id);
    return cloneExpr(key);
  }

  /** @throws {CompileError} */
  staticRead(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    found: Ref<Static>,
  ): Expr {
    const declaring = this.ctx.view().arenas.classOf(found.declaring).type;
    if (found.field !== undefined) {
      this.visible(found.field, declaring, e.name, {
        start: e.start,
        end: e.end,
      });
      // A generic class's instances share its one const, named by the class.
      const r = this.typing().rec(declaring);
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: `${r.generic?.name ?? r.name}.${e.name}`,
        start: e.start,
        end: e.end,
      };
    }
    if (found.getter === undefined) {
      const baseId = this.ctx.view().arenas.classOf(found.declaring).base;
      const above =
        baseId === undefined ? undefined : this.staticOf(baseId, e.name);
      const hidden = above !== undefined && above.getter !== undefined;
      const shown = this.typing().rec(declaring).name;
      throw hidden
        ? catalogued(
            "E0208",
            "expr.setterHidesGetter",
            [shown, e.name],
            e.start,
            e.end,
          )
        : catalogued("E0208", "expr.setterNoGetter", [e.name], e.start, e.end);
    }
    const access = this.ctx.view().arenas.bodyOf(found.getter).access;
    this.visible(access, declaring, e.name, e);
    return this.staticCall(e, "get", []);
  }

  private staticCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    kind: "get" | "set",
    args: Expr[],
  ): Expr {
    const id = nextId(this.ctx.tables().ids);
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(e.object),
      name: `${kind} ${e.name}`,
      optional: false,
      start: e.start,
      end: e.end,
    };
    return {
      id,
      kind: "call",
      callee,
      typeArgs: [],
      args,
      optional: false,
      start: e.start,
      end: e.end,
    };
  }

  // `signal.onabort = f`, rewritten as the call that sets the handler, which the statement then
  // checks as it does a static setter's.
  /** @throws {CompileError} */
  abortHandler(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): boolean {
    const place = this.bare(e.target);
    if (place.kind !== "member" || place.name !== "onabort" || place.optional)
      return false;
    const name = identName(place.object);
    if (name !== undefined && this.ctx.lookup(name, undefined) === undefined)
      return false;
    const t = this.ctx.value(place.object);
    this.ctx.exprsState.once.add(place.object.id);
    const r = recOf(this.typing(), t);
    if (r?.kind !== "block" || r.which !== "AbortSignal") return false;
    if (e.op !== "=")
      throw catalogued("E0801", "expr.onabortSet", [], e.start, e.end);
    const at = { start: e.start, end: e.end };
    const call: Call = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(place.object),
        name: ONABORT,
        optional: false,
        start: at.start,
        end: at.end,
      },
      args: [cloneExpr(e.value)],
      typeArgs: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
    this.become(e, call);
    return true;
  }

  // `C.x = v`, `C.x += v` and `C.x++` on a static setter call it with the value to store. Whether
  // the write was rewritten.
  /** @throws {CompileError} */
  staticWrite(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" | "update" }>>,
  ): boolean {
    if (e.kind === "assign") return this.staticWriteTo(e, e.target);
    return this.staticWriteTo(e, e.operand);
  }

  /** @throws {CompileError} */
  private staticWriteTo(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" | "update" }>>,
    target: Ref<Expr>,
  ): boolean {
    const found = this.staticProperty(target);
    if (found === undefined || target.kind !== "member") return false;
    if (found.setter === undefined)
      throw catalogued(
        "E0208",
        "expr.readOnlyProperty",
        [shownName(target.name)],
        target.start,
        target.end,
      );
    const access = this.ctx.view().arenas.bodyOf(found.setter).access;
    const declaring = this.ctx.view().arenas.classOf(found.declaring).type;
    this.visible(access, declaring, target.name, target);
    const op: BinaryOp | "=" | undefined =
      e.kind === "update" ? (e.op === "++" ? "+" : "-") : assignedWith(e.op);
    if (op === undefined)
      throw catalogued(
        "E0801",
        "expr.operatorUnsupported",
        [e.op],
        e.start,
        e.end,
      );
    const right: Expr =
      e.kind === "update"
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "int",
            value: 1n,
            start: e.start,
            end: e.end,
          }
        : cloneExpr(e.value);
    let given: Expr;
    if (op !== "=") {
      const id = nextId(this.ctx.tables().ids);
      const left = this.staticRead(target, found);
      given = {
        id,
        kind: "binary",
        op,
        left,
        right,
        start: e.start,
        end: e.end,
      };
    } else given = right;
    const set = this.staticCall(target, "set", [given]);
    this.become(e, set);
    return true;
  }

  // TypeScript's access rules: a private member is reachable only from inside its class, and
  // a protected one also from the classes that embed it.
  /** @throws {CompileError} */
  visible(
    this: Mut<this>,
    access: Access | undefined,
    declaring: ClassType,
    name: string,
    at: Ref<Span>,
  ): void {
    const kept = this.internal(declaring, name, at);
    // Only delegation reads the embedded collection, from wherever the class is used, and only an
    // 'await using' declaration's scope writes the liveness marker.
    if (
      name === EMBEDDED ||
      name === LIVE ||
      (name === "__captureStack" &&
        this.typing().rec(declaring).name === "Error") ||
      (!kept && this.accessible(access, declaring, name))
    )
      return;
    const shown = this.typing().rec(declaring).name;
    if (kept)
      throw catalogued(
        "E0709",
        "expr.stdMember",
        [name, shown],
        at.start,
        at.end,
      );
    if (name.startsWith("#"))
      throw catalogued(
        "E0709",
        "expr.privateName",
        [shownName(name), shown],
        at.start,
        at.end,
      );
    throw catalogued(
      "E0709",
      access === "protected" ? "expr.protectedMember" : "expr.privateMember",
      [name, shown],
      at.start,
      at.end,
    );
  }

  // Whether the class whose code this is extends `declaring`.
  private extending(this: Mut<this>, declaring: ClassType): boolean {
    const owner = this.ctx.st.owner;
    if (owner === undefined) return false;
    let b = this.typing().rec(owner).base;
    while (b !== undefined) {
      if (this.sameClass(b, declaring)) return true;
      b = this.typing().rec(b).base;
    }
    return false;
  }

  // As in TypeScript, only code written inside a class calls its private or protected constructor, and
  // a class extending it calls the protected one.
  /** @throws {CompileError} */
  constructible(
    this: Mut<this>,
    ctor: BodyId,
    made: ClassType,
    at: Ref<Span>,
  ): void {
    const body = this.ctx.view().arenas.bodyOf(ctor);
    const access = body.access;
    if (access === undefined || access === "public") return;
    const declaring = body.accessOf ?? made;
    if (insideClass(this.clsNode(declaring), at)) return;
    if (access === "protected" && this.extending(declaring)) return;
    throw catalogued(
      "E0709",
      access === "protected"
        ? "expr.protectedConstructor"
        : "expr.privateConstructor",
      [this.typing().rec(declaring).name],
      at.start,
      at.end,
    );
  }

  // Whether code outside std, a macro's included, wrote the name of a `__` member of a class of std's,
  // which std keeps to itself.
  /** @throws {CompileError} */
  private internal(
    this: Mut<this>,
    declaring: ClassType,
    name: string,
    at: Ref<Span>,
  ): boolean {
    if (!name.startsWith("__")) return false;
    const home = this.clsNode(declaring).start;
    const { files, keyed } = this.ctx.tables();
    return (
      inStd(files, home) &&
      !inStd(files, at.start) &&
      (!LOWERED.has(name) ||
        keyed.has(at.end) ||
        textAt(files, at).endsWith(name))
    );
  }

  // Access is by declaration, as in TypeScript, so any two instances of one generic class share it.
  private sameClass(this: Mut<this>, a: ClassType, b: ClassType): boolean {
    const g = this.typing().rec(a).generic;
    return (
      a === b ||
      (g !== undefined && g.name === this.typing().rec(b).generic?.name)
    );
  }

  /** @throws {CompileError} */
  accessible(
    this: Mut<this>,
    access: Access | undefined,
    declaring: ClassType,
    name: string,
  ): boolean {
    const owner = this.ctx.st.owner;
    if (
      access === undefined ||
      access === "public" ||
      (owner !== undefined && this.sameClass(owner, declaring))
    )
      return true;
    if (access === "protected" && this.extending(declaring)) return true;
    // A base reaches a subclass's implementation of its abstract member.
    if (
      access !== "protected" ||
      owner === undefined ||
      !this.typing().derives(declaring, owner)
    )
      return false;
    const info = this.ctx.classOf(owner);
    const arenas: Ref<Arenas> = this.ctx.tables().arenas;
    return abstractIn(arenas, arenas.classOf(info), name);
  }

  // Whether an argument lends references to what it is passed to: borrowed, a reference, or
  // a value holding references.
  lends(this: Mut<this>, a: Ref<Expr>): boolean {
    const arg9271_1 =
      this.ctx.held().coercions.get(a) ?? this.ctx.held().types.get(a)!;
    return this.typing().holdsRef(arg9271_1);
  }

  // Whether `t` is the dynamic `Json` value, or a reference to one: its union, or a union holding
  // it, as a Map's `get` gives `Json | null`.
  /** @throws {CompileError} */
  jsonValue(this: Mut<this>, t: Type): boolean {
    if (!this.ctx.decls().aliases.has(JSON_VALUE_NAME)) return false;
    const r = recOf(this.typing(), t);
    const held = r !== undefined && r.kind === "ref" ? r.to : t;
    const named: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: JSON_VALUE_NAME,
      args: [],
      start: 0,
      end: 0,
    };
    const json = this.ctx.resolveType(named);
    const want = this.unionParts(json);
    const got = this.unionParts(held);
    return got.length === want.length && got.every((m) => want.includes(m));
  }

  // A union's members, a member standing for a union taken apart too.
  private unionParts(this: Mut<this>, t: Type): Type[] {
    const r = recOf(this.typing(), this.typing().unfold(t));
    if (r === undefined || r.kind !== "union") return [t];
    let parts: Type[] = [];
    for (const m of r.members) {
      const inner = recOf(this.typing(), this.typing().unfold(m));
      const members =
        inner !== undefined && inner.kind === "union" ? inner.members : [m];
      for (const x of members) if (!parts.includes(x)) parts.push(x);
    }
    return parts;
  }
}

// Whether a pattern takes no number out of what it is tried on, asking only what kind of value it is.
function asksKind(p: Ref<Pattern>): boolean {
  if (p.kind === "wildcard") return true;
  if (p.kind === "or") return p.patterns.every((q) => asksKind(q));
  if (p.kind !== "literal") return false;
  const kind = p.value.kind;
  return kind === "string" || kind === "bool" || kind === "null";
}
