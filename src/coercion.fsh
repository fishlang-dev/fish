import { armReturns } from "./flow.fsh";
import { rustClassOf } from "./rust.fsh";
import { soaElementClass } from "./soa.fsh";
import {
  accessorId,
  inheritedId,
  shownName,
  isLifetime,
  wholeOf,
} from "./classes.fsh";
import { unsatisfied } from "./interfaces.fsh";
import { catalogued, CompileError, withFixes, type Fix } from "./diag.fsh";
import { didYouMean, nearest, suggestion } from "./suggest.fsh";
import type { Expr, ObjectProp, Param, Span, TypeNode } from "./parser.fsh";
import { made } from "./match.fsh";
import {
  keptAsRead,
  heldAsSeveral,
  opensNull,
  partOf,
  PlaceFaults,
  Places,
} from "./places.fsh";
import { fields } from "./resolve.fsh";
import {
  type ParamRecord,
  type FunctionRecord,
  type FutureType,
  SLEEP,
  YIELD_NOW,
  isInteger,
  isNumeric,
  TypeSet,
  bare as bareOf,
  type DynType,
  type SharedType,
  INTERIORS,
  type Method,
  isTypedName,
  typedSize,
  type TypedName,
  copyField,
  type Typing,
  redundantBang,
} from "./typing.fsh";
import {
  ANY_REGEX,
  type ArrayType,
  type GeneratorType,
  type LiteralType,
  type Numeric,
  type UnionType,
  type ClassType,
  type ClosureType,
  type Field,
  type ObjectType,
  type RefType,
  type RegexType,
  type Type,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import {
  compile as compileRegex,
  knownText,
  parsePattern,
  RegexSyntaxError,
} from "./regex.fsh";
import { STD_BASE } from "./std.fsh";
import { stdModuleAt } from "./program.fsh";
import type {
  Arenas,
  BodyId,
  ClassId,
  InstanceId,
  LocalId,
  Local,
  DynTable,
} from "./arenas.fsh";
import { literalValue } from "./narrow.fsh";
import { declareAs, commonField, fitsSeveral, intoMember } from "./unions.fsh";
import { nextId, NodeMap, NodeSet } from "./nodes.fsh";
import {
  cloneExpr,
  cloneObjectProp,
  cloneParam,
  cloneTypeNode,
  idOfExpr,
} from "./rebuild.fsh";
import {
  typedNamed,
  refinementHolds,
  refinementWants,
  type BrandType,
} from "./typing.fsh";
import {
  type Call,
  type Context,
  TYPED_MEMBERS,
  actsOnPlace,
  bangMark,
  constAssertion,
  floatInto,
  holdsPinned,
  holdsRefArray,
  holdsWrapper,
  interiorNamed,
  isArray,
  isObjectType,
  isRefType,
  joinedScope,
  kindOf,
  lentType,
  membersOf,
  paramBound,
  nameText,
  propName,
  propertyHolds,
  propertyKey,
  readsPlace,
  recOf,
  refParamName,
  rootName,
  shownSource,
  stringLike,
  typedElement,
  writtenEmpty,
  basePart,
  isNamed,
} from "./context.fsh";
import { Expecting, chooses, madeLiteral } from "./expecting.fsh";
import { getterOf, isGetter, isLookup, Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { Calls } from "./calls.fsh";

// The changes that put no new value in what they change.
const PUTS_NOTHING = [
  "pop from",
  "shift",
  "sort",
  "reverse",
  "clear",
  "delete from",
  "copyWithin",
  "reserve",
  "shrinkToFit",
  "borrow part of",
];

// Where a value goes: coercions to the type it meets, borrows and what they lend, assignability,
// places that can be changed, boxing into `Dyn` and its tables, and the fixes offered when a write
// is refused.
export class Coercion<C extends Context> {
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

  // A regex's pattern, parsed and compiled here so its errors come while compiling.
  /** @throws {CompileError} */
  regexLiteral(
    this: Mut<this>,
    source: string,
    flags: string,
    at: Ref<Span>,
    shown: string = source,
  ): RegexType {
    try {
      const pattern = parsePattern(source, flags, this.ctx.tables().regex);
      compileRegex(pattern, this.ctx.tables().regex);
      return this.ctx
        .tables()
        .typing.regexType(source, flags, pattern.captures, shown);
    } catch (err) {
      throw new CompileError(
        "E0508",
        (err as RegexSyntaxError).message,
        at.start,
        at.end,
      );
    }
  }

  // `new RegExp(pattern, flags?)` with both known while compiling is a regex like a literal's.
  /** @throws {CompileError} */
  private regexNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    list: Ref<Expr[]>,
  ): Type {
    if (list.length < 1 || list.length > 2)
      throw catalogued("E0508", "expr.regExpArgs", [], e.start, e.end);
    const known = list.map((a) => knownText(a));
    if (known.some((k) => k === undefined)) {
      const patternArg = cloneExpr(list[0]!);
      const flagsArg: Expr =
        list.length > 1
          ? cloneExpr(list[1]!)
          : {
              id: nextId(this.ctx.tables().ids),
              kind: "string",
              value: "",
              start: e.end,
              end: e.end,
            };
      const call = this.interop().stdHelper(
        "new RegExp",
        "regexp compile",
        [patternArg, flagsArg],
        e,
      );
      const made = this.ctx.tables().rewrites.replace(e, call);
      const compiled = this.receivers().callMade(made).type as ObjectType;
      this.ctx.tables().dynamicRegexCalls.setId(made.id, compiled);
      this.ctx.types().set(made, ANY_REGEX);
      return ANY_REGEX;
    }
    // Text folded from calls, as `RegExp.escape("a.b")`'s is, stands in their place, so nothing
    // after the check sees a call it never checked.
    if (
      list.some(
        (a) =>
          a.kind !== "string" && (a.kind !== "template" || a.exprs.length > 0),
      )
    ) {
      let args: Expr[] = [];
      for (let i = 0; i < list.length; i++)
        args.push({
          id: nextId(this.ctx.tables().ids),
          kind: "string",
          value: known[i]!,
          start: list[i]!.start,
          end: list[i]!.end,
        });
      this.ctx.tables().rewrites.replace(e, {
        id: 0,
        kind: "new",
        callee: cloneExpr(e.callee),
        typeArgs: e.typeArgs.map((t) => cloneTypeNode(t)),
        args,
        start: e.start,
        end: e.end,
      });
    }
    this.ctx.tables().regexNews.addId(e.id);
    return this.regexLiteral(
      known[0]!,
      (known.length > 1 ? known[1] : undefined) ?? "",
      e,
      shownSource(known[0]!),
    );
  }

  // `new Uint8Array(...)` and its siblings: an empty one, n zeros, a copy of an array's elements,
  // or the elements an ArrayBuffer holds, which it takes, as every typed array owns its own.
  /** @throws {CompileError} */
  private typedNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    name: TypedName,
    list: Ref<Expr[]>,
  ): Type {
    const typed = this.ctx.tables().typing.typedArray(name);
    const element = this.typing().rec(typed).element;
    const at = { start: e.start, end: e.end };
    const usage =
      name === "ArrayBuffer" ? "expr.arrayBufferUsage" : "expr.typedArrayUsage";
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.noTypeArgs", [name], e.start, e.end);
    this.builtins().refuseSpread(list);
    if (list.length === 0) {
      const empty: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "array",
        elements: [],
        ...at,
      };
      return this.typedAs(e, empty, typed);
    }
    const source: Ref<Expr> = list[0]!;
    const rest: usize = list.length - 1;
    if (rest > (name === "ArrayBuffer" ? 0 : 2))
      throw catalogued("E0504", usage, [name], e.start, e.end);
    if (source.kind === "array" && rest === 0 && name !== "ArrayBuffer")
      return this.typedAs(e, cloneExpr(source), typed);
    const t = this.ctx.value(source);
    this.ctx.exprsState.once.add(source.id);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (isInteger(t) && rest === 0) {
      const length = this.builtins().arrayLength(source, false);
      if (name === "Float16Array") {
        const zeros = this.builtins().typedCall(
          "array typed zeros f16",
          [length],
          at,
        );
        return this.typedAs(e, zeros, typed);
      }
      const zero = this.typedZero(name, {
        start: source.start,
        end: source.end,
      });
      const zeros = this.builtins().typedCall(
        "array typed zeros",
        [length, zero],
        at,
      );
      return this.typedAs(e, zeros, typed);
    }
    if (
      this.ctx.tables().typing.typedName(held) === "ArrayBuffer" &&
      name !== "ArrayBuffer"
    ) {
      const size = BigInt(typedSize(name));
      const helper =
        name === "Float16Array"
          ? "array from buffer f16"
          : `array from buffer ${typedElement(this.typing(), element)}`;
      const offset =
        rest >= 1
          ? this.builtins().arrayLength(list[1]!, false)
          : this.intAt(0n, at);
      const count =
        rest >= 2
          ? this.builtins().arrayLength(list[2]!, true)
          : this.intAt(-1n, at);
      const bytes = this.intAt(size, at);
      const label: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: name,
        ...at,
      };
      const made = this.builtins().typedCall(
        helper,
        [cloneExpr(source), offset, count, bytes, label],
        at,
      );
      return this.typedAs(e, made, typed);
    }
    if (isArray(this.typing(), held) && rest === 0 && name !== "ArrayBuffer") {
      const inner = this.typing().rec(held).element;
      const got = this.ctx.tables().typing.lower(inner);
      if (got !== element)
        throw catalogued(
          "E0101",
          "expr.typedArrayCopyElements",
          [
            name,
            this.typing().show(element),
            this.typing().show(got),
            floatInto(got, element),
          ],
          source.start,
          source.end,
        );
      if (
        name === "Float16Array" &&
        this.ctx.tables().typing.typedName(held) !== "Float16Array"
      ) {
        const copied = this.builtins().typedCall(
          "array typed copy f16",
          [cloneExpr(source)],
          at,
        );
        return this.typedAs(e, copied, typed);
      }
      const callId = nextId(this.ctx.tables().ids);
      const memberId = nextId(this.ctx.tables().ids);
      const sliced: Expr = {
        id: callId,
        kind: "call",
        callee: {
          id: memberId,
          kind: "member",
          object: cloneExpr(source),
          name: "slice",
          optional: false,
          ...at,
        },
        args: [],
        typeArgs: [],
        optional: false,
        ...at,
      };
      return this.typedAs(e, sliced, typed);
    }
    throw catalogued("E0504", usage, [name], e.start, e.end);
  }

  // `e` rewritten as `to`, which makes a typed array's elements, typed as that typed array.
  /** @throws {CompileError} */
  typedAs(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Expr,
    typed: ArrayType,
    mapped = false,
  ): Type {
    const made = this.expecting().become(e, to);
    this.ctx.expect(made, typed);
    const t = this.ctx.value(made);
    const name = this.ctx.tables().typing.typedName(typed)!;
    const want = this.typing().rec(typed).element;
    let element: Type | undefined = undefined;
    if (isArray(this.typing(), t)) {
      const inner = this.typing().rec(t).element;
      element = this.ctx.tables().typing.lower(inner);
    }
    // A map function giving another number type is told how to convert what it gives.
    if (
      mapped &&
      element !== undefined &&
      isNumeric(element) &&
      !this.ctx.tables().typing.fits(t, typed)
    ) {
      throw catalogued(
        "E0101",
        "expr.typedArrayFromElements",
        [
          name,
          this.typing().show(want),
          this.typing().show(element),
          floatInto(element, want),
        ],
        e.start,
        e.end,
      );
    }
    this.ctx.coerceAs(made, t, typed, "expr.typeNotAssignable", []);
    return typed;
  }

  intAt(this: Mut<this>, value: bigint, at: Ref<Span>): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "int",
      value,
      start: at.start,
      end: at.end,
    };
  }

  // A zero of a typed array's element, which picks the helper's instance.
  private typedZero(this: Mut<this>, name: TypedName, at: Ref<Span>): Expr {
    const span = { start: at.start, end: at.end };
    const typed = this.ctx.tables().typing.typedArray(name);
    const element = this.typing().rec(typed).element;
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "as",
      expr: {
        id: nextId(this.ctx.tables().ids),
        kind: "int",
        value: 0n,
        ...span,
      },
      type: {
        id: nextId(this.ctx.tables().ids),
        kind: "ref",
        name: this.typing().show(element),
        args: [],
        ...span,
      },
      ...span,
    };
  }

  // A fresh object literal's literal properties take the number types of the fields they meet,
  // in nested literals too; the literal's type is then made again from its properties.
  // The part of an object literal that gives its field `name`: the last that has it, by its
  // place. A spread of an object-typed parameter has its bound's fields, each instance being
  // checked with its own.
  winner(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    name: string,
  ): usize | undefined {
    for (let i = e.props.length; i > 0; i--)
      if (this.givesField(e.props[i - 1]!, name)) return i - 1;
    return undefined;
  }

  private givesField(
    this: Mut<this>,
    q: Ref<ObjectProp>,
    name: string,
  ): boolean {
    if (q.kind === "property") return propertyKey(q) === name;
    if (q.kind === "shorthand") return q.name === name;
    if (q.kind !== "spread") return false;
    const t = this.ctx.held().types.get(q.value)!;
    const low = this.expecting().heldBy(t)!;
    const lr = recOf(this.typing(), low);
    const param = lr !== undefined && lr.kind === "param";
    const bound =
      lr !== undefined && lr.kind === "param" ? lr.bound : undefined;
    const bounded = kindOf(this.typing(), bound) === "object";
    const source = bounded ? bound! : low;
    if (typeof source === "string" || (!bounded && param)) return true;
    return this.typing().field(source, name) !== undefined;
  }

  // Whether a later part after index `at` unconditionally replaces `name`.
  // An optional field in a later spread preserves the earlier value when empty, so it does not
  // unconditionally replace it.
  replacedAfter(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    name: string,
    at: usize,
  ): boolean {
    for (let i: usize = at + 1; i < e.props.length; i++) {
      const q: Ref<ObjectProp> = e.props[i]!;
      if (!this.givesField(q, name)) continue;
      if (q.kind !== "spread") return true;
      const t = this.ctx.held().types.get(q.value)!;
      const raw = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const low = this.expecting().heldBy(t)!;
      const lr = recOf(this.typing(), low);
      const bound =
        lr !== undefined && lr.kind === "param" ? lr.bound : undefined;
      const isOpt =
        this.typing().isOptionalField(raw, name) ||
        (kindOf(this.typing(), bound) === "object" &&
          this.typing().isOptionalField(bound!, name));
      if (!isOpt) return true;
    }
    return false;
  }

  // The non-empty types of optional fields named `name` in spreads after index `at`.
  optionalSpreadTypesAfter(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    name: string,
    at: usize,
  ): Type[] {
    let out: Type[] = [];
    for (let i: usize = at + 1; i < e.props.length; i++) {
      const q: Ref<ObjectProp> = e.props[i]!;
      if (q.kind !== "spread") continue;
      const t = this.ctx.held().types.get(q.value)!;
      const raw = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const low = this.expecting().heldBy(t)!;
      const lr = recOf(this.typing(), low);
      const bound =
        lr !== undefined && lr.kind === "param" ? lr.bound : undefined;
      const bounded = kindOf(this.typing(), bound) === "object";
      const source = bounded ? bound! : low;
      if (typeof source === "string") continue;
      const f = this.typing().field(source, name);
      if (f === undefined) continue;
      const isOpt =
        this.typing().isOptionalField(raw, name) ||
        (bounded && this.typing().isOptionalField(bound!, name));
      if (!isOpt) continue;
      if (this.typing().isOption(f.type))
        out.push(this.ctx.tables().typing.withoutNull(f.type));
      else if (f.type !== "null") out.push(f.type);
    }
    return out;
  }

  // Each side of a `?:` that has a type meets `to` on its own.
  /** @throws {CompileError} */
  coerceSides(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
    to: Type,
    message: string,
  ): void {
    this.coerceArm(e.then, to, message);
    this.coerceArm(e.else, to, message);
  }

  // Each value an arm of a `match` gives meets `to` on its own.
  /** @throws {CompileError} */
  coerceArms(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "match" }>>,
    to: Type,
    message: string,
  ): void {
    for (const a of e.arms) {
      if (a.body.kind !== "block") this.coerceArm(a.body, to, message);
      else for (const x of armReturns(a.body)) this.coerceArm(x, to, message);
    }
  }

  /** @throws {CompileError} */
  private coerceArm(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Type,
    message: string,
  ): void {
    if (!this.ctx.held().types.has(e)) return;
    this.ctx.coercions().delete(e);
    const type = this.ctx.held().types.get(e)!;
    this.ctx.coerce(e, type, to, message);
  }

  // Marks a narrowed variable compared with `null` or a literal to be read as declared; false when
  // there is none.
  asDeclared(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): boolean {
    const left = this.asDeclaredSide(e.left, e.right);
    const right = this.asDeclaredSide(e.right, e.left);
    return left || right;
  }

  private asDeclaredSide(
    this: Mut<this>,
    side: Ref<Expr>,
    other: Ref<Expr>,
  ): boolean {
    // Where a check leaves nothing of a variable, what it is read as says nothing of its value.
    const plain =
      writtenEmpty(other, this.ctx.locals()) ||
      literalValue(other) !== undefined ||
      this.ctx.tables().typing.unrunning > 0;
    // A field read as what a check left of it is, only beside `null`.
    if (
      side.kind === "member" &&
      writtenEmpty(other, this.ctx.locals()) &&
      this.ctx.instance().narrowedFields?.has(side) === true
    ) {
      this.ctx.exprsState.asDeclared.add(side.id);
      this.ctx.numberUnread(side.id);
      return true;
    }
    const local =
      side.kind === "ident"
        ? this.ctx
            .view()
            .arenas.localOf(this.ctx.held().locals.getById(side.id))
        : undefined;
    if (
      local === undefined ||
      !plain ||
      this.ctx.held().types.get(side) === local.type ||
      this.ctx.narrowed(local.localId) === undefined
    )
      return false;
    this.ctx.exprsState.asDeclared.add(side.id);
    this.ctx.numberUnread(side.id);
    return true;
  }

  // A value meeting a reference is lent rather than handed over. A place is lent where it
  // lives, so it must be exactly the type borrowed; a temporary is converted first. Lending
  // mutably needs a place that could be assigned.
  /** @throws {CompileError} */
  borrow(
    this: Mut<this>,
    given: Ref<Expr>,
    type: Type,
    to: RefType,
    message: string,
  ): void {
    let held = type;
    if (this.wrapperKept(given)) {
      const e = this.ctx.tables().rewrites.current(cloneExpr(given));
      held = this.ctx.value(e);
    }
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.borrowNow(now, held, to, message);
    else this.borrowNow(given, held, to, message);
  }

  // Whether what is lent reads its place through a wrapper checking left on for a value read out of
  // it, recording that it is the place itself that is lent, so a check of it now takes it off.
  /** @throws {CompileError} */
  private wrapperKept(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = this.ctx.tables().rewrites.current(cloneExpr(given));
    if (
      !holdsWrapper(e) ||
      !readsPlace(e) ||
      this.ctx.tables().placesActedOn.has(e.id) ||
      !this.ctx.checksWritten()
    )
      return false;
    actsOnPlace(this.ctx.tables(), e);
    return true;
  }

  /** @throws {CompileError} */
  private borrowNow(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: RefType,
    message: string,
  ): void {
    // A `?:` choosing between places lends whichever it chooses, where it lives.
    if (
      e.kind === "conditional" &&
      ((this.ctx.held().types.has(e.then) && this.builtins().rooted(e.then)) ||
        (this.ctx.held().types.has(e.else) && this.builtins().rooted(e.else)))
    ) {
      // A side read as its value before is lent instead.
      const then = this.ctx.held().types.has(e.then);
      const otherwise = this.ctx.held().types.has(e.else);
      if (then) {
        this.ctx.coercions().delete(e.then);
        const arg9180_1 = this.ctx.held().types.get(e.then)!;
        this.ctx.coerce(e.then, arg9180_1, to, message);
      }
      if (otherwise) {
        this.ctx.coercions().delete(e.else);
        const arg9219_1 = this.ctx.held().types.get(e.else)!;
        this.ctx.coerce(e.else, arg9219_1, to, message);
      }
      this.ctx.types().set(e, to);
      return;
    }
    // A literal lent is a temporary: it meets the type referred to, as its own literals do.
    if (
      (e.kind === "object" || e.kind === "array") &&
      !this.ctx.tables().typing.fits(type, this.typing().rec(to).to)
    ) {
      this.ctx.coerce(e, type, this.typing().rec(to).to, message);
      type = this.ctx.held().coercions.get(e) ?? this.ctx.held().types.get(e)!;
    }
    // A narrowed variable lent mutably is lent whole, as declared.
    const lent =
      e.kind === "ident" && this.typing().rec(to).mutable
        ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(e.id))
        : undefined;
    const lentType = lent !== undefined ? lent.type : undefined;
    const lentId = lent !== undefined ? lent.localId : undefined;
    // Lent as the member a check narrowed it to, it keeps that member, and the check holds.
    if (
      lentType !== undefined &&
      lentId !== undefined &&
      !this.typing().holdsRef(lentType) &&
      this.ctx.tables().typing.sameLowered(lentType, this.typing().rec(to).to)
    ) {
      if (!this.ctx.exprsState.keepsHeld.has(e.id))
        this.ctx.lendsWhole(lentId, e);
      this.ctx.types().set(e, lentType);
      type = lentType;
    }
    // So is a narrowed field.
    const storedWhole =
      e.kind === "member" &&
      this.typing().rec(to).mutable &&
      this.isNarrowedField(e)
        ? this.stored(e)
        : undefined;
    const whole =
      storedWhole !== undefined
        ? this.ctx.tables().typing.unfolded(storedWhole)
        : undefined;
    if (
      whole !== undefined &&
      this.ctx.tables().typing.sameLowered(whole, this.typing().rec(to).to)
    ) {
      this.ctx.instance().narrowedFields?.delete(e);
      this.ctx.types().set(e, whole);
      type = whole;
    }
    const whom = this.typing().rec(to).to;
    const owner = this.ctx.st.owner;
    const self = this.ctx.st.self?.type;
    const base = basePart(
      this.ctx.tables().typing,
      owner,
      self,
      isNamed(e),
      type,
      whom,
    );
    if (base !== undefined) {
      this.ctx.types().set(e, base);
      type = base;
    }
    const exact =
      this.ctx.tables().typing.sameLowered(type, this.typing().rec(to).to) ||
      this.lendsWider(e, type, to);
    // A type that holds itself may lend a part of a parameter's value as the parameter's type,
    // which each instance checks against the type it is made for.
    const part = this.ctx
      .tables()
      .typing.partOfItself(type, this.typing().rec(to).to);
    if (
      !exact &&
      !part &&
      !this.ctx.tables().typing.fits(type, this.typing().rec(to).to)
    ) {
      const mismatch = this.objectLiteralMismatch(
        e,
        type,
        this.typing().rec(to).to,
        message,
      );
      if (mismatch !== undefined) throw mismatch;
      throw new CompileError("E0101", message, e.start, e.end);
    }
    // A number read as a kind its place has no room for is a value of its own, which no change of
    // the place reaches.
    if (this.typing().rec(to).mutable && isNumeric(type)) {
      const declared = lentType ?? this.ctx.instance().narrowedFields?.get(e);
      if (declared !== undefined && !this.hasRoom(declared, type))
        throw new CompileError("E0101", message, e.start, e.end);
    }
    if (this.halfArrayIndex(e))
      throw new CompileError(
        "E0206",
        "cannot borrow an element of 'Float16Array' as a reference; half-precision elements are converted on read and write",
        e.start,
        e.end,
      );
    const soaObj = this.soaArrayIndex(e);
    if (soaObj !== undefined)
      throw catalogued(
        "E0206",
        "expr.soaBorrowElement",
        [this.typing().show(soaObj)],
        e.start,
        e.end,
      );
    const unlocked = this.typing().rec(to).mutable
      ? this.ctx.tables().typing.unlocks(type, this.typing().refTo(to))
      : undefined;
    if (unlocked !== undefined)
      throw catalogued(
        "E0206",
        "expr.lendReadOnly",
        [unlocked, this.typing().show(this.typing().rec(to).to)],
        e.start,
        e.end,
      );
    if (this.typing().rec(to).mutable && this.assignedSetter(e))
      throw catalogued("E0206", "expr.lendThroughSetter", [], e.start, e.end);
    const through = this.typing().rec(to).mutable
      ? this.receivers().copied(e)
      : undefined;
    // A counted value a getter gives is the one its other holders have.
    const counted = kindOf(this.typing(), type);
    if (
      through !== undefined &&
      !(isGetter(through) && (counted === "shared" || counted === "block"))
    )
      throw catalogued(
        "E0206",
        isGetter(through)
          ? getterOf(through).settable
            ? "expr.lendThroughAccessor"
            : "expr.lendThroughGetter"
          : through === "?:" || through === "match"
            ? "expr.lendThroughChoice"
            : through === "[key]"
              ? "expr.lendThroughKey"
              : isLookup(through)
                ? "expr.lendThroughLookup"
                : "expr.lendThroughOption",
        [isGetter(through) ? getterOf(through).name : through],
        e.start,
        e.end,
      );
    if (this.typing().rec(to).mutable && this.receivers().readCopy(e))
      throw catalogued("E0211", "expr.lendDynCopy", [], e.start, e.end);
    // A shared borrow of anything but such a place lends a copy, but a mutable one of anything
    // that isn't a temporary must reach the place.
    if (
      this.typing().rec(to).mutable &&
      (this.builtins().rooted(e) || this.ctx.place(e))
    ) {
      if (!this.ctx.place(e) || !this.inPlace(e, to)) {
        throw catalogued(
          "E0101",
          "expr.lendExactPlace",
          [message, this.typing().show(this.typing().rec(to).to)],
          e.start,
          e.end,
        );
      }
      const borrowAction = this.partialObjectBorrowSafe(
        e,
        this.typing().rec(to).to,
      )
        ? "borrow part of"
        : "mutably borrow";
      this.ctx.changeable(e, borrowAction, false);
      this.changesUnknown(e, this.typing().rec(to).to);
    } else if (this.typing().rec(to).mutable) {
      // What an assignment stored, or a part of a value made here, is lent where it is too, so
      // only as the type held there.
      if (!exact && !part && this.receivers().assigned(e, true))
        throw catalogued(
          "E0101",
          "expr.lendExactPlace",
          [message, this.typing().show(this.typing().rec(to).to)],
          e.start,
          e.end,
        );
      this.receivers().changesUnder(e, "mutably borrow");
    }
    this.ctx.coercions().set(e, to);
  }

  // Whether `e` is or projects from an assignment to a setter, which has no field in memory to lend mutably.
  private assignedSetter(e: Ref<Expr>): boolean {
    if (e.kind === "assign") return this.ctx.held().setters.has(e.target);
    if (
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "nonNull" ||
      e.kind === "unsafe"
    )
      return this.assignedSetter(e.expr);
    if (e.kind === "member" || e.kind === "index")
      return this.assignedSetter(e.object);
    return false;
  }

  // Whether `e` indexes a Float16Array, through any transparent wrapper, whose 2-byte `half`
  // elements cannot be lent as `Ref<f64>` or `Mut<f64>`.
  private halfArrayIndex(this: Mut<this>, e: Ref<Expr>): boolean {
    if (
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "nonNull" ||
      e.kind === "unsafe"
    )
      return this.halfArrayIndex(e.expr);
    if (e.kind !== "index") return false;
    const obj = this.ctx.held().types.get(e.object);
    if (obj === undefined) return false;
    const held = isRefType(this.typing(), obj)
      ? this.typing().rec(obj).to
      : obj;
    return (
      this.ctx.tables().typing.typedName(this.typing().unfold(held)) ===
      "Float16Array"
    );
  }

  // Returns the `@soa` array type when `e` indexes into a `@soa` array, whose fields live in
  // separate columns and cannot be borrowed as a single contiguous `Ref<T>` or `Mut<T>`.
  soaArrayIndex(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "nonNull" ||
      e.kind === "unsafe"
    )
      return this.soaArrayIndex(e.expr);
    if (e.kind !== "index") return undefined;
    const obj = this.ctx.held().types.get(e.object);
    if (obj === undefined) return undefined;
    const held = isRefType(this.typing(), obj)
      ? this.typing().rec(obj).to
      : obj;
    return soaElementClass(this.typing(), this.typing().unfold(held)) !==
      undefined
      ? held
      : undefined;
  }

  // Whether `e` is a `Mut<unknown>` a check found to hold one of a union's members, `read`, each
  // held in the unknown its own way rather than as the union is laid out.
  heldApart(this: Mut<this>, e: Ref<Expr>, read: Type | undefined): boolean {
    if (kindOf(this.typing(), read) !== "union") return false;
    const id = e.kind === "ident" ? this.ctx.held().locals.get(e) : undefined;
    const declared =
      id !== undefined
        ? this.ctx.view().arenas.localOf(id).type
        : this.ctx.instance().narrowedFields?.get(e);
    const r = recOf(this.typing(), declared);
    return (
      r?.kind === "ref" &&
      r.mutable &&
      !this.typing().isUnknown(read) &&
      this.typing().isUnknown(r.to)
    );
  }

  // Whether a place declared `declared` can hold a number as the kind `type`, which it is read as.
  private hasRoom(this: Mut<this>, declared: Type, type: Type): boolean {
    return (
      this.typing().isUnknown(declared) ||
      membersOf(this.ctx.tables().typing, declared).some((m) =>
        this.ctx.tables().typing.sameLowered(m, type),
      )
    );
  }

  // Notes that a change to what a check read out of an `unknown` puts a `type` there, which the
  // program may store in one nowhere else. A number read as a kind the place has no room for can't
  // be changed there.
  /** @throws {CompileError} */
  private changesUnknown(this: Mut<this>, place: Ref<Expr>, type: Type): void {
    if (typeof type !== "string") return;
    const id =
      place.kind === "ident" ? this.ctx.held().locals.get(place) : undefined;
    const declared =
      id !== undefined
        ? this.ctx.view().arenas.localOf(id).type
        : this.ctx.instance().narrowedFields?.get(place);
    if (declared === undefined) return;
    if (this.typing().isUnknown(declared))
      this.ctx.tables().typing.fits(type, declared);
    else if (
      this.ctx.tables().typing.readsNumber(declared, type) &&
      !this.hasRoom(declared, type)
    )
      throw catalogued(
        "E0101",
        "expr.typeNotAssignable",
        [this.typing().show(type), this.typing().show(declared)],
        place.start,
        place.end,
      );
  }

  // Whether an `as` that only widens, a `satisfies` or a needless `!` hands on a `?:` its operand
  // chooses, through any further such wrappers or `unsafe { }`.
  handsOnChoice(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull")
      return redundantBang(e) && this.choiceUnder(e.expr);
    if (e.kind === "as" && (constAssertion(e) || !this.widening(e)))
      return false;
    if (e.kind !== "as" && e.kind !== "satisfies") return false;
    return this.choiceUnder(e.expr);
  }

  // Whether a `?:` is under any widening `as`, `satisfies`, `unsafe { }` or needless `!` wrappers.
  private choiceUnder(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.choiceUnderNow(now)
      : this.choiceUnderNow(given);
  }

  private choiceUnderNow(this: Mut<this>, inner: Ref<Expr>): boolean {
    if (inner.kind === "unsafe" || inner.kind === "satisfies")
      return this.choiceUnder(inner.expr);
    if (inner.kind === "nonNull")
      return redundantBang(inner) && this.choiceUnder(inner.expr);
    if (inner.kind === "as" && !constAssertion(inner) && this.widening(inner))
      return this.choiceUnder(inner.expr);
    return inner.kind === "conditional";
  }

  // Whether both sides of a `?:` already hold to the refinement `to`, though strings join as a
  // 'string', so an `as` gives it back with nothing to check.
  private choosesHeld(this: Mut<this>, given: Ref<Expr>, to: Type): boolean {
    const e = this.ctx.tables().rewrites.current(cloneExpr(given));
    return (
      e.kind === "conditional" &&
      this.sideHolds(e.then, to) &&
      this.sideHolds(e.else, to)
    );
  }

  private sideHolds(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    return this.ctx.held().types.get(e) === to || this.choosesHeld(e, to);
  }

  // Whether an `as` widens, rather than converting a number, a bigint or a pointer, or checking
  // a union's tag or a refinement.
  private widening(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): boolean {
    if (this.ctx.held().refinedAs?.has(e) === true) return false;
    const [from, to] = [
      this.ctx.held().coercions.get(e.expr) ??
        this.ctx.held().types.get(e.expr),
      this.ctx.held().types.get(e),
    ];
    if (
      from !== undefined &&
      to !== undefined &&
      kindOf(this.typing(), from) === "union" &&
      from !== to &&
      !this.ctx.tables().typing.fits(from, to)
    )
      return false;
    return (
      to !== undefined &&
      !isNumeric(to) &&
      to !== "bigint" &&
      kindOf(this.typing(), to) !== "pointer"
    );
  }

  // Whether a check narrowed a field read.
  private isNarrowedField(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.ctx.instance().narrowedFields?.has(e) ?? false;
  }

  // Whether lending a place to `to` points to where it lives, rather than to a copy: it holds
  // exactly that type, and isn't a variable or field narrowed to part of a union.
  /** @throws {CompileError} */
  private inPlace(this: Mut<this>, given: Ref<Expr>, to: RefType): boolean {
    // A `!` on a field a check narrowed is that field, read as narrowed.
    const e = bareOf(given);
    const type = this.ctx.held().types.get(e)!;
    const local =
      e.kind === "ident"
        ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(e.id))
        : undefined;
    const ref = recOf(this.typing(), type);
    const held = ref?.kind === "ref" ? ref.to : type;
    if (
      local !== undefined &&
      local.type !== type &&
      kindOf(this.typing(), held) === "union"
    )
      return false;
    // A field narrowed to one member lives inside its union, where it is stored as declared.
    const declared = this.ctx.instance().narrowedFields?.get(e);
    if (declared !== undefined) {
      if (kindOf(this.typing(), type) === "union") return false;
      const storedHere = this.stored(e);
      const unfolded = this.ctx.tables().typing.unfolded(storedHere);
      if (
        this.ctx.tables().typing.lower(unfolded) !==
          this.ctx.tables().typing.lower(declared) &&
        !this.neverHeld(e)
      )
        return false;
    }
    if (!this.holdersAsRead(e) && !this.neverHeld(e)) return false;
    // A field read through a type parameter may be stored as a different type by the concrete
    // type; at a definition, where nothing is concrete, each instance decides.
    if (e.kind === "member" && declared === undefined) {
      const stored = this.stored(e);
      if (
        this.ctx.tables().typing.lower(stored) !==
        this.ctx.tables().typing.lower(type)
      )
        return false;
    }
    if (typeof type !== "string" && this.typing().kindOf(type) === "ref")
      return this.ctx.tables().typing.fits(type, to);
    const target = this.typing().rec(to).to;
    if (
      (this.ctx.tables().typing.sameLowered(type, target) &&
        this.ctx.tables().typing.sameLowered(target, type)) ||
      this.ctx.tables().typing.partOfItself(type, target)
    )
      return true;
    if (declared !== undefined) return false;
    const checkType = this.keptOrRead(e);
    return (
      checkType !== type &&
      ((this.ctx.tables().typing.sameLowered(checkType, target) &&
        this.ctx.tables().typing.sameLowered(target, checkType)) ||
        this.ctx.tables().typing.partOfItself(checkType, target))
    );
  }

  // Whether each holder on the way to a place that a check narrowed is stored as the member it is
  // read as. Below a type parameter the concrete type may hold more than the bound's member, and
  // then the holder is read as a copy, which a change would not get out of.
  holdersAsRead<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): boolean {
    let at: Ref<Expr, A> = bareOf(given);
    while (at.kind === "member" || this.inlineElement(at)) {
      at = bareOf(partOf(at));
      // A copy of a reference or a `Dyn` points where it does.
      const read = this.ctx.instance().types.get(at);
      if (
        read !== undefined &&
        (isRefType(this.typing(), read) ||
          kindOf(this.typing(), read) === "dyn")
      )
        return true;
      const declared = this.ctx.instance().narrowedFields?.get(at);
      if (declared !== undefined && !this.storedAs(at, declared)) return false;
    }
    return true;
  }

  // Whether a place is reached through a field read as a reference, as few changed places are.
  private belowReferenceField(this: Mut<this>, target: Ref<Expr>): boolean {
    let at = bareOf(target);
    while (at.kind === "member" || at.kind === "index") {
      const type = this.ctx.instance().types.get(partOf(at));
      if (type !== undefined && isRefType(this.typing(), type)) return true;
      at = bareOf(partOf(at));
    }
    return false;
  }

  // Whether a place is below a reference codegen would read into a copy, as `Places` says.
  private copiesPointee(this: Mut<this>, target: Ref<Expr>): boolean {
    if (!this.belowReferenceField(target)) return false;
    const checking = this.ctx.checking();
    const tables = this.ctx.tables();
    const instance = tables.arenas.instanceOf(checking);
    let faults = new PlaceFaults();
    return new Places(
      tables.typing,
      tables.arenas,
      instance,
      false,
      faults,
    ).copiesPointee(target);
  }

  // Whether a place is read only where a check found what its storage never holds, as one that rules
  // out `i64` is where the caller stores an `i64`: the code never runs, so its changes lose nothing.
  private neverHeld(this: Mut<this>, given: Ref<Expr>): boolean {
    return this.heldWhere(given)?.length === 0 && !this.readsEndlessly(given);
  }

  // Whether reading a place converts another member of a union to a recursive type that differs
  // from its own, which has no end: codegen writes that read out even where it never runs.
  private readsEndlessly(this: Mut<this>, given: Ref<Expr>): boolean {
    const at = bareOf(given);
    const read = this.ctx.instance().types.get(at);
    const declared = this.ctx.instance().narrowedFields?.get(at);
    if (declared !== undefined && read !== undefined) {
      const to = this.standing(read);
      if (to.length === 1 && this.holdsItself(to[0]!, new TypeSet<Type>()))
        for (const m of this.standing(declared)) {
          if (m !== to[0]! && this.ctx.tables().typing.fits(m, to[0]!)) {
            let active = new TypeSet<Type>();
            if (this.convertsEndlessly(m, to[0]!, active)) return true;
          }
        }
    }
    if (at.kind !== "member" && at.kind !== "index") return false;
    return this.readsEndlessly(partOf(at));
  }

  // Whether converting `from` to `to` converts a recursive part to a different recursive type.
  private convertsEndlessly(
    this: Mut<this>,
    from: Type,
    to: Type,
    active: Mut<TypeSet<Type>>,
  ): boolean {
    const fl = this.ctx.tables().typing.lower(from);
    const tl = this.ctx.tables().typing.lower(to);
    if (fl === tl) return false;
    if (typeof fl === "string" || typeof tl === "string") return false;
    if (!this.holdsItself(fl, new TypeSet<Type>())) return false;
    if (active.has(tl)) return true;
    const trKind = this.ctx.typing().rec(tl).kind;
    if (trKind === "recursive") return true;
    const frKind = this.ctx.typing().rec(fl).kind;
    const fu =
      frKind === "recursive" ? this.ctx.tables().typing.unfold(fl) : fl;
    if (typeof fu === "string") return false;
    const fuKind = this.ctx.typing().rec(fu).kind;
    active.add(tl);
    let endless = false;
    if (trKind === "union") {
      const fr = this.ctx.typing().rec(fu);
      const fms: Type[] = fr.kind === "union" ? fr.members.slice() : [fu];
      const tms: Type[] = this.ctx
        .typing()
        .rec(tl as UnionType)
        .members.slice();
      for (const fm of fms) {
        if (endless) break;
        for (const tm of tms)
          if (
            fm !== tm &&
            this.ctx.tables().typing.fits(fm, tm) &&
            this.convertsEndlessly(fm, tm, active)
          ) {
            endless = true;
            break;
          }
      }
    } else if (trKind === "array" && fuKind === "array") {
      const fe = this.ctx.typing().rec(fu as ArrayType).element;
      const te = this.ctx.typing().rec(tl as ArrayType).element;
      endless = this.convertsEndlessly(fe, te, active);
    } else if (
      (trKind === "object" || trKind === "class") &&
      (fuKind === "object" || fuKind === "class")
    ) {
      let tfields: { name: string; type: Type }[] = [];
      const trRec = this.ctx.typing().rec(tl);
      for (const f of trRec.fields)
        tfields.push({ name: f.name, type: f.type });
      let ffields = new Map<string, Type>();
      const frRec = this.ctx.typing().rec(fu);
      for (const f of frRec.fields) ffields.set(f.name, f.type);
      for (const tf of tfields) {
        const ft = ffields.get(tf.name);
        if (ft !== undefined && this.convertsEndlessly(ft, tf.type, active)) {
          endless = true;
          break;
        }
      }
    }
    active.delete(tl);
    return endless;
  }

  // Whether a type's fields, at any depth, hold one that holds itself.
  private holdsItself(t: Type, seen: Mut<TypeSet<Type>>): boolean {
    if (typeof t === "string" || seen.has(t)) return false;
    seen.add(t);
    const r = this.ctx.typing().rec(t);
    if (r.kind === "recursive") return true;
    if (r.kind === "array") return this.holdsItself(r.element, seen);
    if (r.kind === "union")
      return r.members.some((m) => this.holdsItself(m, seen));
    if (r.kind !== "object" && r.kind !== "class") return false;
    return r.fields.some((f) => this.holdsItself(f.type, seen));
  }

  // The types a place may be stored as where the code reading it runs, or undefined where they
  // aren't known. A check on the way leaves only the members its answer is true of, and none are
  // left where no value the caller can store gets past it.
  private heldWhere(this: Mut<this>, given: Ref<Expr>): Type[] | undefined {
    const at = bareOf(given);
    const read = this.ctx.instance().types.get(at);
    const declared = this.ctx.instance().narrowedFields?.get(at);
    const seen = declared ?? read;
    let held: Type[] | undefined = seen === undefined ? undefined : [seen];
    if (at.kind === "member" || at.kind === "index") {
      const holder = bareOf(partOf(at));
      const within = this.heldWhere(holder);
      if (within !== undefined && within.length === 0) return within;
      if (
        at.kind === "member" &&
        within !== undefined &&
        !this.ctx.held().calls.has(at)
      ) {
        const holderRead = this.ctx.instance().types.get(holder);
        // Read as one of several types, a holder is made into that member first, and its field into
        // the member's field, which then may go into another member than the stored one would.
        if (holderRead !== undefined && this.present(holderRead).length === 1)
          held = this.fieldAmong(within, at.name) ?? held;
      }
    }
    if (declared === undefined || read === undefined || held === undefined)
      return held;
    let left: Type[] = [];
    for (const h of held) {
      const whole = this.ctx.tables().typing.unfolded(h);
      // An `unknown` may hold whatever a check finds in it.
      if (this.ctx.tables().typing.isUnknown(whole)) left.push(read);
      for (const m of membersOf(this.ctx.tables().typing, whole))
        if (this.mayRead(m, declared, read)) left.push(m);
    }
    return left;
  }

  // The types a holder may be, through a reference and past an empty one, each as it stands.
  private present(this: Mut<this>, t: Type): Type[] {
    const low = this.ctx.tables().typing.lower(t);
    const r = recOf(this.typing(), low);
    const to = r?.kind === "ref" ? this.ctx.tables().typing.lower(r.to) : low;
    const whole = this.ctx.tables().typing.unfolded(to);
    let out: Type[] = [];
    for (const m of membersOf(this.ctx.tables().typing, whole))
      if (m !== "null") out.push(this.ctx.tables().typing.unfold(m));
    return out;
  }

  // The types holders store a field as, or undefined if one is no object or instance.
  private fieldAmong(
    this: Mut<this>,
    holders: Ref<Type[]>,
    name: string,
  ): Type[] | undefined {
    let out: Type[] = [];
    for (const h of holders) {
      for (const m of this.present(h)) {
        const found =
          typeof m === "string" ? undefined : this.typing().field(m, name);
        // An optional field left out reads as empty.
        const kind = kindOf(this.typing(), m);
        if (found === undefined && kind !== "object" && kind !== "class")
          return undefined;
        out.push(found?.type ?? "null");
      }
    }
    return out;
  }

  // Whether a value stored as `m`, in a field declared as `declared`, may be one a check left as
  // `read`. Reading it makes it the first member it fits, as codegen does, and the checks see that
  // member: one with more fields fits a member with fewer, but isn't read as it.
  private mayRead(
    this: Mut<this>,
    m: Type,
    declared: Type,
    read: Type,
  ): boolean {
    const union = this.ctx.tables().typing.lower(declared);
    const stands = this.ctx.tables().typing.unfold(m);
    if (kindOf(this.typing(), union) === "union") {
      const low = this.ctx.tables().typing.lower(m);
      const into = this.ctx.tables().typing.membersFor(low, union as UnionType);
      const left = this.standing(read);
      const all = this.standing(union);
      if (into.length > 0 && left.every((l) => all.includes(l))) {
        const as = this.standing(into[0]!);
        // A member holding several types itself may be read as any of them.
        if (as.length === 1) return left.includes(as[0]!);
      }
    }
    for (const x of membersOf(this.ctx.tables().typing, stands))
      if (this.ctx.tables().typing.fits(x, read)) return true;
    return false;
  }

  // What each member of a type stands for, lowered, so that two spellings of one compare equal.
  private standing(this: Mut<this>, t: Type): Type[] {
    const low = this.ctx.tables().typing.lower(t);
    const whole = this.ctx.tables().typing.unfold(low);
    let out: Type[] = [];
    for (const m of membersOf(this.ctx.tables().typing, whole)) {
      const stands = this.ctx.tables().typing.unfold(m);
      out.push(this.ctx.tables().typing.lower(stands));
    }
    return out;
  }

  // Whether a place itself, where a check narrowed it, is stored as what it is read as.
  private narrowedInPlace(this: Mut<this>, target: Ref<Expr>): boolean {
    const at = bareOf(target);
    const declared = this.ctx.instance().narrowedFields?.get(at);
    return declared === undefined || this.storedAs(at, declared);
  }

  // Whether a place is an element of a `FixedArray`, which is stored where the array is.
  private inlineElement(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    const held = this.ctx.instance().types.get(e.object);
    return (
      held !== undefined &&
      kindOf(
        this.typing(),
        isRefType(this.typing(), held) ? this.typing().rec(held).to : held,
      ) === "fixed"
    );
  }

  // Whether a place is in an element of a `FixedArray`.
  private inInlineElement<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): boolean {
    let at: Ref<Expr, A> = bareOf(given);
    while (at.kind === "member" || at.kind === "index") {
      if (this.inlineElement(at)) return true;
      at = bareOf(partOf(at));
    }
    return false;
  }

  // Whether a change reaches only what a copy of the place shares with it: the elements in an
  // array's buffer, the table a Map or Set is a handle to, or what a reference or `Dyn` points at.
  private changesShared(
    this: Mut<this>,
    target: Ref<Expr>,
    action: string,
  ): boolean {
    const held = this.ctx.instance().types.get(target);
    if (held === undefined) return false;
    if (isRefType(this.typing(), held)) return action !== "assign to";
    const kind = kindOf(this.typing(), held);
    if (kind === "dyn") return action.startsWith("call ");
    if (kind === "array")
      return (
        action === "sort" ||
        action === "reverse" ||
        action === "fill" ||
        action === "copyWithin" ||
        action === "mutably borrow the elements of"
      );
    return (
      kind === "map" &&
      (action === "clear" ||
        action === "delete from" ||
        action === "update" ||
        action === "add to")
    );
  }

  // Whether a field is stored as `declared`, or keeps the member a check read it as in place. One
  // below a union is taken to be, as each member may store it as another type and `stored` gives
  // none.
  private storedAs(this: Mut<this>, e: Ref<Expr>, declared: Type): boolean {
    let kept: Type;
    try {
      kept = this.stored(e);
    } catch (_e) {
      return true;
    }
    const unfolded = this.ctx.tables().typing.unfolded(kept);
    if (
      this.ctx.tables().typing.lower(unfolded) ===
      this.ctx.tables().typing.lower(declared)
    )
      return true;
    const read = this.ctx.instance().types.get(e);
    return (
      read !== undefined && keptAsRead(this.ctx.tables().typing, unfolded, read)
    );
  }

  // Without lifetimes, a reference variable can only be pointed at something that lives as long
  // as it: a place lent where it lives, or another reference variable, declared in its own
  // scope or an enclosing one.
  /** @throws {CompileError} */
  rebind(this: Mut<this>, target: Ref<Local>, e: Ref<Expr>): void {
    const to = target.type as RefType;
    // A `?:`, or a call's result, lives as long as what it points into.
    if (e.kind === "conditional") {
      if (this.ctx.held().types.has(e.then)) this.rebind(target, e.then);
      if (this.ctx.held().types.has(e.else)) this.rebind(target, e.else);
      return;
    }
    const from = this.ctx.borrowsFrom().get(e);
    if (from !== undefined) {
      for (const s of from) this.rebind(target, s);
      return;
    }
    if (this.elementOutlives(target, e) && this.inPlace(e, to)) return;
    const root = this.rootLocal(e);
    const lives =
      root === "this" ||
      (root !== undefined &&
        this.ctx.depthOf(root) <= this.ctx.depthOf(target.localId));
    if (!lives || !this.ctx.place(e) || !this.inPlace(e, to)) {
      throw catalogued(
        "E0204",
        "expr.pointAtOuter",
        [target.name],
        e.start,
        e.end,
      );
    }
  }

  // Whether `e` reads or pops an element of an array of references declared in the target's
  // scope or an enclosing one: the element lives as long as what the array borrows.
  private elementOutlives(
    this: Mut<this>,
    target: Ref<Local>,
    e: Ref<Expr>,
  ): boolean {
    if (e.kind === "nonNull") return this.elementOutlives(target, e.expr);
    if (e.kind === "index") return this.arrayOutlives(target, e.object);
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      ["pop", "at", "find", "findLast", "shift"].includes(e.callee.name)
    )
      return this.arrayOutlives(target, e.callee.object);
    return false;
  }

  private arrayOutlives(
    this: Mut<this>,
    target: Ref<Local>,
    elements: Ref<Expr>,
  ): boolean {
    if (!holdsRefArray(this.typing(), this.ctx.held().types.get(elements)!))
      return false;
    const held = this.rootLocal(elements);
    return (
      held === "this" ||
      (held !== undefined &&
        this.ctx.depthOf(held) <= this.ctx.depthOf(target.localId))
    );
  }

  // The binding a place is a field of, through member reads that aren't getters, or `this`.
  private rootLocal(
    this: Mut<this>,
    e: Ref<Expr>,
  ): LocalId | "this" | undefined {
    if (e.kind === "member" && !this.ctx.held().calls.has(e))
      return this.rootLocal(e.object);
    if (e.kind === "this") return "this";
    return e.kind === "ident"
      ? this.ctx.held().locals.getById(e.id)
      : undefined;
  }

  // The member holding references an object literal meeting a union goes into: the one object
  // member whose literal fields its literal properties all match, as a tag picks it.
  lentMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    to: UnionType,
  ): ObjectType | undefined {
    const members = this.typing().rec(to).members.slice();
    let found: ObjectType[] = [];
    for (const m of members)
      if (
        isObjectType(this.typing(), m) &&
        this.typing().holdsRef(m) &&
        this.literalsMatch(e, m)
      )
        found.push(m);
    return found.length === 1 ? found[0]! : undefined;
  }

  // Whether an object literal's properties give each literal field of `m` its value.
  private literalsMatch(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    m: ObjectType,
  ): boolean {
    const fields = this.typing().rec(m).fields.slice();
    for (const f of fields) {
      const r = recOf(this.typing(), f.type);
      if (r === undefined || r.kind !== "literal") continue;
      const value = r.value;
      const i = this.winner(e, f.name);
      if (i === undefined || !propertyHolds(e.props[i]!, value)) return false;
    }
    return true;
  }

  // An object literal meeting a type with fields holding references lends each property to
  // its field, so the literal holds what it borrows.
  /** @throws {CompileError} */
  lendFields(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    to: ObjectType,
    message: string,
  ): Type {
    const own = this.ctx.held().types.get(e)!;
    if (!isObjectType(this.typing(), own)) return own;
    const fields = this.typing().rec(own).fields.slice();
    let lent: Field[] = [];
    for (const f of fields) lent.push(this.lentField(e, to, f, message));
    const type = this.ctx.tables().typing.objectType(lent);
    this.ctx.types().set(e, type);
    return type;
  }

  // Whether any field of `from` can relay into the corresponding throwing callable field of `to`.
  hasRelayingField(this: Mut<this>, from: ObjectType, to: ObjectType): boolean {
    const fields = this.typing().rec(from).fields.slice();
    for (const f of fields) {
      const want = this.typing().field(to, f.name)?.type;
      if (
        want !== undefined &&
        !this.ctx.tables().typing.fits(f.type, want) &&
        typeof want !== "string" &&
        kindOf(this.typing(), want) === "dyn" &&
        this.relaying(f.type, want as DynType)
      )
        return true;
    }
    return false;
  }

  /** @throws {CompileError} */
  private lentField(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    to: ObjectType,
    f: Ref<Field>,
    message: string,
  ): Field {
    const want = this.typing().field(to, f.name)?.type;
    const i = this.winner(e, f.name);
    const relays =
      want !== undefined &&
      i !== undefined &&
      e.props[i]!.kind === "property" &&
      typeof want !== "string" &&
      kindOf(this.typing(), want) === "dyn" &&
      this.relaying(f.type, want as DynType);
    if (
      want === undefined ||
      i === undefined ||
      e.props[i]!.kind === "spread" ||
      this.ctx.tables().typing.fits(f.type, want) ||
      !(
        this.typing().holdsRef(want) ||
        this.readsAs(e.props[i]!, want) ||
        relays
      )
    )
      return { ...f };
    this.lendProp(e.props[i]!, want, message);
    return { ...f, type: want };
  }

  // Whether a property gives a narrowed `unknown` that may also be read as `want`.
  private readsAs(this: Mut<this>, p: Ref<ObjectProp>, want: Type): boolean {
    if (p.kind !== "property") return false;
    const others = this.ctx.alsoRead(p.value);
    return others.some((t) => {
      const to = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      return this.ctx.tables().typing.fits(to, want);
    });
  }

  /** @throws {CompileError} */
  private lendProp(
    this: Mut<this>,
    p: Ref<ObjectProp>,
    want: Type,
    message: string,
  ): void {
    if (p.kind === "property") {
      const t = this.ctx.held().types.get(p.value)!;
      this.ctx.coercions().delete(p.value);
      this.ctx.coerce(p.value, t, want, message);
      return;
    }
    if (p.kind !== "shorthand") return;
    // A shorthand lends its variable where it lives, so only as exactly what it holds.
    const held = this.ctx
      .view()
      .arenas.localOf(this.ctx.held().locals.getById(p.id))!.type;
    const wr = recOf(this.typing(), want);
    const to =
      wr !== undefined && wr.kind === "ref" && !wr.mutable ? wr.to : undefined;
    if (
      to === undefined ||
      this.ctx.tables().typing.lower(held) !==
        this.ctx.tables().typing.lower(to) ||
      !this.ctx.tables().typing.fits(held, to)
    ) {
      throw catalogued(
        "E0101",
        "expr.lendShorthand",
        [message, p.name],
        p.start,
        p.end,
      );
    }
  }

  // An object literal builds a class it is declared as, without its constructor, when it
  // gives every field and the class has no field hidden from it. Nested literals may build
  // the classes of nested fields.
  /** @throws {CompileError} */
  builds(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.buildsNow(now, type, to)
      : this.buildsNow(given, type, to);
  }

  /** @throws {CompileError} */
  private buildsNow(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
  ): boolean {
    const c = recOf(this.typing(), to);
    if (e.kind !== "object" || typeof type === "string" || c?.kind !== "class")
      return false;
    this.expecting().cls(to as ClassType);
    for (const f of this.typing().allFields(to as ClassType)) {
      if ((f.access ?? "public") !== "public") {
        throw catalogued(
          "E0709",
          "expr.literalBuildsHidden",
          [c.name, f.name, f.access ?? "public"],
          e.start,
          e.end,
        );
      }
      const given = this.typing().field(type, f.name);
      if (given === undefined) {
        const hasUnexpected = e.props.some((p) => {
          if (p.kind === "spread") return false;
          const name = propName(p);
          return (
            name !== "" &&
            this.typing().field(to as ClassType, name) === undefined
          );
        });
        if (hasUnexpected) {
          const mismatch = this.objectLiteralMismatchNow(
            e,
            type,
            to,
            `type '${this.typing().show(type)}' is not assignable to type '${c.name}'`,
          );
          if (mismatch !== undefined) throw mismatch;
        }
        throw catalogued(
          "E0101",
          "expr.missingProperty",
          [f.name, this.typing().show(type), c.name],
          e.start,
          e.end,
        );
      }
      const prop = e.props.find(
        (p) => p.kind === "property" && p.key === f.name,
      );
      if (
        !this.ctx.tables().typing.fits(given.type, f.type) &&
        !(
          prop?.kind === "property" &&
          this.builds(prop.value, given.type, f.type)
        )
      ) {
        const start = prop !== undefined ? prop.start : e.start;
        const end = prop !== undefined ? prop.end : e.end;
        throw catalogued(
          "E0101",
          "expr.typeNotAssignable",
          [this.typing().show(given.type), this.typing().show(f.type)],
          start,
          end,
        );
      }
    }
    return true;
  }

  // The span of a property's written key in source, and the quote wrapping it when it was
  // written as a string literal like `"emial": "b"`.
  private propKeySpan(
    this: Ref<this>,
    p: Ref<ObjectProp>,
  ): { start: usize; end: usize; quote: string } {
    if (p.kind === "shorthand")
      return { start: p.start, end: p.start + p.name.length, quote: "" };
    if (p.kind === "property" && typeof p.key === "string") {
      const key = p.key;
      const tb = this.ctx.view();
      for (const f of tb.files) {
        if (
          f.std === true ||
          f.made !== undefined ||
          p.start < f.base ||
          p.end > f.base + f.src.length
        )
          continue;
        const off = p.start - f.base;
        const first = f.src.charAt(off as i64);
        if (first === '"' || first === "'") {
          const limit =
            p.value.start >= f.base
              ? Math.min(p.value.start - f.base, f.src.length)
              : f.src.length;
          let i = off + 1;
          while (i < limit) {
            const ch = f.src.charAt(i as i64);
            if (ch === "\\") {
              i += 2;
              continue;
            }
            if (ch === first)
              return {
                start: p.start,
                end: f.base + i + 1,
                quote: first,
              };
            i++;
          }
        }
        break;
      }
      const end = Math.min(p.start + key.length, p.end);
      return { start: p.start, end, quote: "" };
    }
    return { start: p.start, end: p.end, quote: "" };
  }

  private propRenameFixes(
    this: Ref<this>,
    p: Ref<ObjectProp>,
    near: string,
    keyStart: usize,
    keyEnd: usize,
    quote: string,
  ): Fix[] {
    if (p.kind === "shorthand") {
      const replacement = `${near}: ${p.name}`;
      return [
        {
          kind: "rename",
          message: `Change to '${replacement}'`,
          edits: [{ start: keyStart, end: keyEnd, text: replacement }],
        },
      ];
    }
    if (p.kind === "property" && typeof p.key === "string") {
      const replacement = quote !== "" ? `${quote}${near}${quote}` : near;
      return [
        {
          kind: "rename",
          message: `Change to '${replacement}'`,
          edits: [{ start: keyStart, end: keyEnd, text: replacement }],
        },
      ];
    }
    return [];
  }

  // The expected non-tuple object, interface, or class type that an object literal is checked
  // against; for a union with exactly one such member (such as `User | null`), that member.
  private expectedObjectTarget(
    this: Ref<this>,
    to: Type,
  ): Exclude<Type, string> | undefined {
    const unfolded = this.typing().unfold(to);
    if (typeof unfolded === "string" || this.typing().isUnknown(unfolded))
      return undefined;
    const r = this.typing().rec(unfolded);
    if (r.kind === "object")
      return this.typing().isTuple(unfolded as ObjectType)
        ? undefined
        : unfolded;
    if (r.kind === "interface" || r.kind === "class") return unfolded;
    if (r.kind === "union") {
      let found: Exclude<Type, string> | undefined = undefined;
      for (const member of r.members) {
        const m = this.typing().unfold(member);
        if (typeof m === "string") continue;
        const mr = this.typing().rec(m);
        const isTarget =
          (mr.kind === "object" && !this.typing().isTuple(m as ObjectType)) ||
          mr.kind === "interface" ||
          mr.kind === "class";
        if (!isTarget) continue;
        if (found !== undefined) return undefined;
        found = m;
      }
      return found;
    }
    return undefined;
  }

  private expectedFieldsOf(
    this: Ref<this>,
    to: Exclude<Type, string>,
  ): Field[] {
    const r = this.typing().rec(to);
    if (r.kind === "object" || r.kind === "interface") return r.fields.slice();
    if (r.kind === "class")
      return this.typing()
        .allFields(to as ClassType)
        .filter((f) => (f.access ?? "public") === "public");
    return [];
  }

  private nearFieldFrom(
    this: Ref<this>,
    name: string,
    quote: string,
    missingRequired: Ref<string[]>,
    unsetFields: Ref<string[]>,
    allExpected: Ref<string[]>,
  ): string | undefined {
    const pick = (candidates: Ref<string[]>): string | undefined =>
      quote !== ""
        ? nearest(name, candidates.clone())
        : suggestion(name, candidates.clone());
    return pick(missingRequired) ?? pick(unsetFields) ?? pick(allExpected);
  }

  // Diagnostics for an object literal that failed to match an expected object, interface, or
  // class type: points at a misspelled property with a near match and rename fix, or lists
  // missing and unexpected field names, recursing into nested object literals.
  objectLiteralMismatch(
    this: Ref<this>,
    given: Ref<Expr>,
    type: Type,
    to: Type,
    message: string,
  ): CompileError | undefined {
    const now = this.ctx.view().rewrites.rewritten(given);
    return now !== undefined
      ? this.objectLiteralMismatchNow(now, type, to, message)
      : this.objectLiteralMismatchNow(given, type, to, message);
  }

  private objectLiteralMismatchNow(
    this: Ref<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
    message: string,
  ): CompileError | undefined {
    if (e.kind !== "object") return undefined;
    const target = this.expectedObjectTarget(to);
    if (target === undefined) return undefined;
    const expected = this.expectedFieldsOf(target!);
    let written = new Set<string>();
    let unexpectedIndices: usize[] = [];
    let unexpectedNames: string[] = [];
    for (let i: usize = 0; i < e.props.length; i++) {
      const p: Ref<ObjectProp> = e.props[i]!;
      if (p.kind === "spread") continue;
      const name = propName(p);
      if (name === "") continue;
      written.add(name);
      if (this.typing().field(target!, name) === undefined) {
        unexpectedIndices.push(i);
        unexpectedNames.push(name);
      }
    }
    let missingRequired: string[] = [];
    let unsetFields: string[] = [];
    let unwrittenExpected: string[] = [];
    for (const f of expected) {
      if (!written.has(f.name)) unwrittenExpected.push(f.name);
      if (
        typeof type === "string" ||
        this.typing().field(type, f.name) === undefined
      ) {
        if (!written.has(f.name)) unsetFields.push(f.name);
        if (f.optional === undefined) missingRequired.push(f.name);
      }
    }
    for (let i: usize = 0; i < unexpectedIndices.length; i++) {
      const p: Ref<ObjectProp> = e.props[unexpectedIndices[i]!]!;
      const name = unexpectedNames[i]!;
      const span = this.propKeySpan(p);
      const near = this.nearFieldFrom(
        name,
        span.quote,
        missingRequired,
        unsetFields,
        unwrittenExpected,
      );
      if (near !== undefined) {
        return withFixes(
          catalogued(
            "E0101",
            "expr.unknownLiteralPropertyDidYouMean",
            [name, this.typing().show(target!), near!],
            span.start,
            span.end,
          ),
          this.propRenameFixes(p, near!, span.start, span.end, span.quote),
        );
      }
    }
    if (missingRequired.length > 0 || unexpectedIndices.length > 0) {
      let parts: string[] = [];
      if (missingRequired.length > 0)
        parts.push(
          `missing ${missingRequired.map((n) => `'${n}'`).join(", ")}`,
        );
      if (unexpectedNames.length > 0)
        parts.push(
          `unexpected ${unexpectedNames.map((n) => `'${n}'`).join(", ")}`,
        );
      const detail = parts.join("; ");
      const base =
        message !== ""
          ? message
          : `type '${this.typing().show(type)}' is not assignable to type '${this.typing().show(target!)}'`;
      if (unexpectedIndices.length > 0) {
        const span = this.propKeySpan(e.props[unexpectedIndices[0]!]!);
        return catalogued(
          "E0101",
          "expr.because",
          [base, detail],
          span.start,
          span.end,
        );
      }
      return catalogued(
        "E0101",
        "expr.because",
        [base, detail],
        e.start,
        e.end,
      );
    }
    for (const p of e.props) {
      if (p.kind !== "property") continue;
      const name = propName(p);
      if (name === "") continue;
      const f = this.typing().field(target!, name);
      if (f === undefined) continue;
      const have = this.ctx.held().types.get(p.value);
      if (have === undefined || have === f.type) continue;
      const nestedMsg = `type '${this.typing().show(have)}' is not assignable to type '${this.typing().show(f.type)}'`;
      const nested = this.objectLiteralMismatch(
        p.value,
        have,
        f.type,
        nestedMsg,
      );
      if (nested !== undefined) return nested;
    }
    return undefined;
  }

  /** @throws {CompileError} */
  excessNow(this: Mut<this>, e: Ref<Expr>, to: Type): void {
    to = this.typing().unfold(to);
    if (
      e.kind !== "object" ||
      typeof to === "string" ||
      this.typing().isUnknown(to)
    )
      return;
    let written = new Set<string>();
    for (const p of e.props) {
      if (p.kind === "spread") continue;
      const name = propName(p);
      if (name !== "") written.add(name);
    }
    // Against a union, a name no member has is excess, and the literal is checked as the one
    // member that has all its names, when one does.
    const u = this.typing().rec(to);
    if (u.kind === "union") {
      let objects: Exclude<Type, string>[] = [];
      for (const member of u.members) {
        const t = this.typing().unfold(member);
        const m = recOf(this.typing(), t);
        if (
          typeof t !== "string" &&
          (m?.kind === "object" || m?.kind === "class")
        )
          objects.push(t);
      }
      if (objects.length === 0) return;
      let whole: Exclude<Type, string>[] = objects.slice();
      for (const p of e.props) {
        if (p.kind === "spread") continue;
        const name = propName(p);
        if (!objects.some((m) => this.typing().field(m, name) !== undefined)) {
          let unset: string[] = [];
          for (const m of objects) {
            for (const f of this.expectedFieldsOf(m)) {
              if (!written.has(f.name) && !unset.includes(f.name))
                unset.push(f.name);
            }
          }
          const span = this.propKeySpan(p);
          const none: string[] = [];
          const near = this.nearFieldFrom(name, span.quote, none, unset, none);
          if (near !== undefined) {
            throw withFixes(
              catalogued(
                "E0101",
                "expr.unknownLiteralPropertyDidYouMean",
                [name, this.typing().show(to), near!],
                span.start,
                span.end,
              ),
              this.propRenameFixes(p, near!, span.start, span.end, span.quote),
            );
          }
          throw catalogued(
            "E0101",
            "expr.unknownLiteralProperty",
            [name, this.typing().show(to)],
            p.start,
            p.end,
          );
        }
        whole = whole.filter((m) => this.typing().field(m, name) !== undefined);
      }
      if (whole.length === 1) this.ctx.excess(e, whole[0]!);
      return;
    }
    const expected = this.expectedFieldsOf(to);
    let unset: string[] = [];
    for (const f of expected) {
      if (!written.has(f.name)) unset.push(f.name);
    }
    const none: string[] = [];
    for (const p of e.props) {
      // A spread's fields aren't checked as excess, as in TypeScript.
      if (p.kind === "spread") continue;
      const name = propName(p);
      const found = this.typing().field(to, name);
      if (found === undefined) {
        const span = this.propKeySpan(p);
        const near = this.nearFieldFrom(name, span.quote, none, unset, none);
        if (near !== undefined) {
          throw withFixes(
            catalogued(
              "E0101",
              "expr.unknownLiteralPropertyDidYouMean",
              [name, this.typing().show(to), near!],
              span.start,
              span.end,
            ),
            this.propRenameFixes(p, near!, span.start, span.end, span.quote),
          );
        }
        throw catalogued(
          "E0101",
          "expr.unknownLiteralProperty",
          [name, this.typing().show(to)],
          p.start,
          p.end,
        );
      }
      if (p.kind === "property") this.ctx.excess(p.value, found.type);
    }
  }

  // Properties are checked in source order, which is the order they run in.
  // `{ ...a, x: 1, ...b }`: the fields of each part in order, a later one replacing an earlier one
  // of its name. An optional field (`field?: T` or `Partial<T>`) in a spread overrides an earlier
  // field only when present; when absent or `undefined` (both represented as Option None), the
  // earlier value is kept, preserving its plain non-optional type. A spread takes an object's
  // fields, or an instance's public ones.
  /** @throws {CompileError} */
  objectSpread(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
  ): Type {
    let merged = new Map<string, Field>();
    let written = new Set<string>();
    // Each spread that copies a place for a field, kept for every spread whose value can survive.
    let copied = new Map<string, { prop: ObjectProp; type: Type }[]>();
    for (const p of e.props) {
      if (p.kind !== "spread") {
        const f = this.property(p);
        if (written.has(f.name))
          throw catalogued(
            "E0402",
            "expr.duplicateProperty",
            [f.name],
            p.start,
            p.end,
          );
        written.add(f.name);
        merged.delete(f.name);
        copied.delete(f.name);
        merged.set(f.name, f);
        continue;
      }
      const t = this.ctx.value(p.value);
      // Remember the un-lowered spread type so codegen and jsgen know which fields are optional.
      {
        let instance = this.ctx.instance();
        if (instance.spelled === undefined)
          instance.spelled = new NodeMap<Expr, Type>();
        instance.spelled?.setId(p.value.id, t);
      }
      const arg9532_1 = isRefType(this.typing(), t)
        ? this.typing().rec(t).to
        : t;
      const low = this.ctx.tables().typing.lowerKeepingBrands(arg9532_1);
      // An object-typed parameter stands for any type with its fields, which its bound names.
      const lr = recOf(this.typing(), low);
      const br =
        lr?.kind === "param" ? recOf(this.typing(), lr.bound) : undefined;
      const heldType = br?.kind === "object" ? (lr as ParamRecord).bound! : low;
      const held = recOf(this.typing(), heldType);
      if (
        held === undefined ||
        (held.kind !== "object" && held.kind !== "class") ||
        this.typing().isTuple(heldType)
      ) {
        const either = membersOf(this.typing(), heldType).every((m) => {
          const k = kindOf(this.typing(), paramBound(this.typing(), m) ?? m);
          return k === "object" || k === "class";
        });
        throw catalogued(
          "E0119",
          held?.kind === "union" && either
            ? "expr.spreadUnion"
            : "expr.spreadNotObject",
          [
            this.typing().show(t),
            declareAs(this.ctx.tables().typing, t, p.value, true),
          ],
          p.start,
          p.end,
        );
      }
      if (held.kind === "class" && held.cUnion === true) {
        this.expecting().needsUnsafe(
          `spreading @c union '${held.name}'`,
          p,
          "the compiler can't know which field of a C union was last written",
        );
      }
      if (this.typing().holdsRef(heldType))
        throw unsupported("unsupported.spreadsValuesHoldingReferences", p);
      if (rustClassOf(this.ctx.tables().typing, heldType) !== undefined)
        throw catalogued(
          "E1004",
          "expr.spreadRust",
          [rustClassOf(this.ctx.tables().typing, heldType)!.name],
          p.start,
          p.end,
        );
      const place = this.copiesPlace(p.value);
      // A value made for the spread is taken apart field by field, which would skip its disposer,
      // and so is a place a `?:`, `??` or `match` gives, which the choice moves.
      if (
        this.ctx.tables().typing.disposable(heldType) &&
        !this.copiesPlace(p.value, true)
      ) {
        const name = this.typing().show(heldType);
        throw catalogued(
          "E0214",
          place ? "expr.spreadMovedDisposable" : "expr.spreadNewDisposable",
          [name],
          p.start,
          p.end,
        );
      }
      const parts =
        held.kind === "class"
          ? this.typing()
              .allFields(heldType as ClassType)
              .filter((f) => (f.access ?? "public") === "public")
          : held.fields;
      for (const f of parts) {
        const mark =
          this.typing().optionalMark(arg9532_1, f.name) ??
          (br?.kind === "object"
            ? this.typing().optionalMark((lr as ParamRecord).bound!, f.name)
            : undefined);
        const isOpt = mark !== undefined && mark !== "undefined";
        const prev = merged.get(f.name);
        if (prev !== undefined && isOpt) {
          if (f.type === "null") continue;
          const present = this.typing().isOption(f.type)
            ? this.ctx.tables().typing.withoutNull(f.type)
            : f.type;
          const combined = this.ctx
            .tables()
            .typing.unionType([prev.type, present]);
          let kept: Field = { name: f.name, type: combined };
          if (prev.optional !== undefined) kept.optional = prev.optional;
          merged.delete(f.name);
          merged.set(f.name, kept);
          if (place) {
            let list = copied.get(f.name) ?? [];
            list.push({ prop: cloneObjectProp(p), type: present });
            copied.set(f.name, list);
          }
          continue;
        }
        merged.delete(f.name);
        let given: Field = { name: f.name, type: f.type };
        if (mark !== undefined) given.optional = mark;
        merged.set(f.name, given);
        if (place)
          copied.set(f.name, [{ prop: cloneObjectProp(p), type: f.type }]);
        else copied.delete(f.name);
      }
    }
    // A spread of a place copies the fields it gives, which must be ones a clone may copy; its
    // Dyns copy one by one, as an array method's elements do.
    for (const list of copied.values())
      for (const item of list)
        this.receivers().clonable(
          item.type,
          { start: item.prop.start, end: item.prop.end },
          undefined,
          true,
        );
    return this.ctx.tables().typing.objectType([...merged.values()]);
  }

  // Whether a value may be a place's, which taking it copies: a place, or any branch of `!`,
  // `?:`, `??` or a `match` giving one, a match arm's block through its `return`s. A place here
  // is what codegen copies rather than takes over: any field read but a getter's, a shared
  // value's copy or one the runtime computes, through unions and optional chains too.
  // With `direct`, whether it is a place itself, not one a choice gives: a choice moves the place
  // it gives.
  private copiesPlace(
    this: Mut<this>,
    e: Ref<Expr>,
    direct: boolean = false,
  ): boolean {
    // A reference, whatever gives it, is read where its value lives; an assignment gives its
    // target's value.
    const given = this.ctx.held().types.get(e);
    if (
      (given !== undefined && isRefType(this.typing(), given)) ||
      e.kind === "assign"
    )
      return true;
    if (
      e.kind === "nonNull" ||
      (e.kind === "as" &&
        kindOf(
          this.typing(),
          this.ctx.held().coercions.get(e.expr) ??
            this.ctx.held().types.get(e.expr),
        ) === "union" &&
        !this.ctx
          .tables()
          .typing.fits(
            this.ctx.held().coercions.get(e.expr) ??
              this.ctx.held().types.get(e.expr)!,
            given!,
          ))
    )
      return this.copiesPlace(e.expr, direct);
    if (
      direct &&
      (e.kind === "conditional" ||
        e.kind === "match" ||
        (e.kind === "binary" && e.op === "??"))
    )
      return false;
    if (e.kind === "conditional")
      return (
        (this.ctx.held().types.has(e.then) && this.copiesPlace(e.then)) ||
        (this.ctx.held().types.has(e.else) && this.copiesPlace(e.else))
      );
    if (e.kind === "binary" && e.op === "??")
      return this.copiesPlace(e.left) || this.copiesPlace(e.right);
    if (e.kind === "match")
      return e.arms.some((a) =>
        a.body.kind === "block"
          ? armReturns(a.body).some((x) => this.copiesPlace(x))
          : this.copiesPlace(a.body),
      );
    if (e.kind === "member")
      return (
        !this.ctx.held().calls.has(e) &&
        !this.ctx.copiesOut().has(e) &&
        !this.ctx.view().computed.has(e)
      );
    if (e.kind === "index") return this.receivers().element(e);
    return e.kind === "ident" || e.kind === "this";
  }

  /** @throws {CompileError} */
  property(this: Mut<this>, p: Ref<ObjectProp>): Field {
    const field = this.propertyField(p);
    // A generic function value is held as it is, captures nothing, and is called by name.
    const fr = recOf(this.typing(), field.type);
    if (fr?.kind === "closure" && fr.generic !== undefined) return field;
    // A value for a field the object's type holds a Dyn in is boxed into it. An array literal's
    // wanted type is its element's, which its elements are boxed into instead.
    const boxed =
      p.kind === "property" && p.value.kind !== "array"
        ? this.ctx.exprsState.wanted.get(p.value)
        : undefined;
    // `null`, or an Option, already is what an optional Dyn field holds.
    const plain = this.ctx.tables().typing.lower(field.type);
    const already =
      plain === "null" ||
      (typeof plain !== "string" && this.typing().kindOf(plain) === "union") ||
      (boxed !== undefined && plain === this.ctx.tables().typing.lower(boxed));
    if (
      p.kind === "property" &&
      boxed !== undefined &&
      typeof boxed !== "string" &&
      kindOf(this.typing(), boxed) === "dyn" &&
      !already
    ) {
      this.ctx.coerceAs(
        p.value,
        field.type,
        boxed,
        "expr.typeNotAssignable",
        [],
      );
      return { ...field, type: boxed };
    }
    // An arrow written for a field the object's type stores a callable in is boxed into it.
    const want =
      p.kind === "property"
        ? this.ctx.exprsState.wanted.get(p.value)
        : undefined;
    if (
      p.kind === "property" &&
      typeof field.type !== "string" &&
      this.typing().kindOf(field.type) === "closure" &&
      want !== undefined &&
      this.expecting().isCallable(want)
    ) {
      this.ctx.coerceAs(
        p.value,
        field.type,
        want,
        "expr.typeNotAssignable",
        [],
      );
      return { ...field, type: want };
    }
    // With no type to say which, a sync arrow is stored as a callable of its own signature.
    const fn = recOf(this.typing(), field.type);
    if (
      fn?.kind === "closure" &&
      p.kind === "property" &&
      kindOf(this.typing(), fn.returns) !== "future"
    ) {
      const names = fn.params.map((_, i) => `p${i}`);
      const shown = this.typing().show(field.type);
      const signature: FunctionRecord =
        fn.throws !== undefined
          ? {
              kind: "function",
              names,
              shown,
              params: fn.params.slice(),
              returns: fn.returns,
              throws: fn.throws,
              fields: [],
            }
          : {
              kind: "function",
              names,
              shown,
              params: fn.params.slice(),
              returns: fn.returns,
              fields: [],
            };
      const own = this.ctx.tables().typing.callableFrom(signature);
      this.ctx.coerceAs(p.value, field.type, own, "expr.typeNotAssignable", []);
      return { ...field, type: own };
    }
    if (
      typeof field.type !== "string" &&
      this.typing().kindOf(field.type) === "closure"
    )
      throw unsupported("unsupported.functionsStoredInObjects", p);
    return field;
  }

  /** @throws {CompileError} */
  private propertyField(this: Mut<this>, p: Ref<ObjectProp>): Field {
    if (p.kind === "property") {
      // An object stores its fields, so an arrow written in one owns what it captures.
      if (p.value.kind === "arrow") this.ctx.exprsState.owning.add(p.value.id);
      const type = this.ctx.value(p.value);
      // A value written `as const` keeps its literal type.
      if (this.writtenConst(p.value)) return { name: nameText(p.key)!, type };
      const widened = this.typing().widenLet(type);
      if (widened !== type) this.ctx.coerce(p.value, type, widened, "");
      return this.ctx.view().restOptional.has(p.value)
        ? { name: nameText(p.key)!, type: widened, optional: "held" }
        : { name: nameText(p.key)!, type: widened };
    }
    if (p.kind !== "shorthand") {
      throw unsupported(
        p.kind === "spread"
          ? "unsupported.spreadElements"
          : p.kind === "method"
            ? "unsupported.methodsBesideSpreadOrComputedKey"
            : "unsupported.accessorsBesideSpreadOrComputedKey",
        p,
      );
    }
    if (p.default !== undefined)
      throw catalogued(
        "E0004",
        "expr.defaultOutsidePattern",
        [],
        p.start,
        p.end,
      );
    // A shorthand reads its variable like a name does: within its switch case, narrowed, and
    // widened from an enum member to the enum like any property.
    const localId = this.ctx.lookup(p.name, { ...p });
    if (localId === undefined)
      throw catalogued(
        "E0401",
        "expr.cannotFindName",
        [p.name, didYouMean(p.name, this.ctx.names(p.start))],
        p.start,
        p.end,
      );
    const localType = this.ctx.view().arenas.localOf(localId).type;
    if (!this.ctx.reachable(localId)) {
      throw catalogued(
        "E0403",
        "expr.switchCaseDeclaration",
        [p.name],
        p.start,
        p.end,
      );
    }
    if (this.ctx.tables().session.plain === true)
      this.ctx.locals().setId(p.id, localId);
    else this.ctx.locals().set({ ...p }, localId);
    const narrowed = this.ctx.narrowed(localId);
    const js = this.typing().jsRead(localType, narrowed);
    if (js === "one") {
      const readAs = this.ctx.narrowed(localId)!;
      throw catalogued(
        "E1005",
        "expr.shorthandFromJs",
        [p.name, this.typing().show(readAs)],
        p.start,
        p.end,
      );
    }
    if (js === "several")
      return { name: p.name, type: this.stillJs(localType) };
    const read = this.ctx.narrowed(localId);
    if (read !== undefined) this.ctx.numberRead(localId, p.id, read);
    return { name: p.name, type: this.typing().widenEnum(read ?? localType) };
  }

  // What a variable holding a JsValue reads as where `typeof` left several kinds of JS value:
  // the JsValue, taken out of a union holding it, through a reference too.
  stillJs(this: Mut<this>, t: Type): Type {
    if (isRefType(this.typing(), t)) {
      const arg9623_1 = this.typing().rec(t).to;
      const to = this.stillJs(arg9623_1);
      const arg9661_1 = this.typing().rec(t).mutable;
      return this.ctx.tables().typing.refType(to, arg9661_1);
    }
    const u = recOf(this.typing(), t);
    return u?.kind === "union"
      ? u.members.find((t) => this.typing().isPlainJs(t))!
      : t;
  }

  // The type of what an assignment replaces: a `let` variable, or a field inside one.
  // `const` is deeply immutable, so no field of a constant can change.
  // The type an assignment stores. Through an accessor that is the setter's parameter, and
  // an assignment that also reads, like `+=`, needs the getter too.
  /** @throws {CompileError} */
  assignable(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    const now = this.ctx.tables().rewrites.rewritten(target);
    return now !== undefined
      ? this.assignableWritten(target, now, reads)
      : this.assignableWritten(target, target, reads);
  }

  // The place a write changes is what it names, through a `!`.
  /** @throws {CompileError} */
  private assignableWritten(
    this: Mut<this>,
    target: Ref<Expr>,
    written: Ref<Expr>,
    reads: boolean,
  ): Type {
    if (written.kind !== "nonNull")
      return this.assignableAt(target, written, reads);
    const now = this.ctx.tables().rewrites.rewritten(written.expr);
    return now !== undefined
      ? this.assignableAt(target, now, reads)
      : this.assignableAt(target, written.expr, reads);
  }

  /** @throws {CompileError} */
  private assignableAt(
    this: Mut<this>,
    target: Ref<Expr>,
    place: Ref<Expr>,
    reads: boolean,
  ): Type {
    const outer = this.ctx.exprsState.writing;
    const updating = this.ctx.exprsState.updating;
    this.ctx.exprsState.writing = target.id;
    this.ctx.exprsState.updating = reads ? place.id : undefined;
    try {
      const type = this.assignableTo(target, reads);
      if (!reads) this.ctx.numberUnread(place.id);
      // A field narrowed to one member, read and written back as `+=` does, keeps that member in
      // its union's payload; any other write is of the place as declared.
      const declared = reads
        ? this.ctx.instance().narrowedFields?.get(place)
        : undefined;
      const kept =
        declared === undefined ? undefined : this.ctx.narrowedField(place);
      if (reads) this.changesUnknown(place, kept ?? type);
      const stored =
        kept !== undefined && kindOf(this.typing(), kept) !== "union"
          ? this.stored(place)
          : undefined;
      const storedUnfolded =
        kept !== undefined && stored !== undefined
          ? this.ctx.tables().typing.unfolded(stored)
          : undefined;
      const storedLow =
        storedUnfolded !== undefined
          ? this.ctx.tables().typing.lower(storedUnfolded)
          : undefined;
      if (
        kept !== undefined &&
        storedLow !== undefined &&
        storedLow === this.ctx.tables().typing.lower(declared!)
      ) {
        this.ctx.types().set(place, kept);
        return kept;
      }
      this.ctx.instance().narrowedFields?.delete(place);
      return type;
    } finally {
      this.ctx.exprsState.writing = outer;
      this.ctx.exprsState.updating = updating;
    }
  }

  // Whether a `!` is on a value that can't be empty, decided where the `!` is first checked and
  // marked there. Only `null` itself is always empty.
  /** @throws {CompileError} */
  redundant(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "nonNull" }>>,
    given: Type,
  ): boolean {
    if (this.redundantMark(e) === undefined) this.ctx.asWritten();
    const known = this.redundantMark(e);
    if (known !== undefined) return known;
    const held = isRefType(this.typing(), given)
      ? this.typing().rec(given).to
      : given;
    if (held === "null")
      throw catalogued("E0108", "expr.unwrapNull", [], e.start, e.end);
    const redundant = !this.typing().isOption(held);
    const now = this.ctx.tables().rewrites.rewritten(e);
    const marked: Expr =
      now !== undefined && now.kind === "nonNull"
        ? { ...now, redundant }
        : { ...e, redundant };
    this.ctx.tables().rewrites.replace(e, marked);
    return redundant;
  }

  // Whether a `!` was marked redundant, as checking has it so far.
  private redundantMark(this: Mut<this>, e: Ref<Expr>): boolean | undefined {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return now !== undefined ? bangMark(now) : bangMark(e);
  }

  /** @throws {CompileError} */
  private assignableTo(
    this: Mut<this>,
    target: Ref<Expr>,
    reads: boolean,
  ): Type {
    // Only a `!` that can't fail is a place: the place it is written on.
    if (target.kind === "nonNull") {
      const type = this.assignableTo(target.expr, reads);
      if (!this.redundant(target, this.ctx.held().types.get(target.expr)!))
        throw catalogued(
          "E0003",
          "expr.assignMayBeNull",
          [],
          target.start,
          target.end,
        );
      this.ctx.types().set(target, this.ctx.held().types.get(target.expr)!);
      return type;
    }
    this.calls().untuple(target);
    const now = this.ctx.tables().rewrites.rewritten(target);
    return now !== undefined
      ? this.assignableToNow(now, reads)
      : this.assignableToNow(target, reads);
  }

  /** @throws {CompileError} */
  private assignableToNow(
    this: Mut<this>,
    target: Ref<Expr>,
    reads: boolean,
  ): Type {
    if (
      target.kind === "ident" &&
      this.ctx.lookup(target.name, undefined) === undefined &&
      this.ctx.tables().cGlobals.has(target.name)
    )
      return this.ctx.cGlobal(target, true);
    if (
      target.kind === "ident" &&
      this.ctx.lookup(target.name, undefined) === undefined &&
      this.ctx.tables().threadLocals.has(target.name)
    )
      return this.ctx.threadLocal(target, true);
    if (
      (target.kind === "member" || target.kind === "index") &&
      target.object.kind === "ident"
    )
      this.ctx.exprsState.objects.add(target.object.id);
    const setter = target.kind === "member" ? this.accessor(target) : undefined;
    const over =
      target.kind === "member"
        ? this.ctx.held().types.get(target.object)
        : undefined;
    if (
      target.kind === "member" &&
      over !== undefined &&
      this.expecting().jsonValue(over)
    ) {
      throw new CompileError(
        "E0502",
        `a 'Json' value's properties are read, not written; narrow it with 'instanceof Map' and call 'set', as in 'if (v instanceof Map) v.set("${target.name}", x)'`,
        target.start,
        target.end,
      );
    }
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    intoMember(tb.typing, target, tb.arenas.instanceOf(checking).types);
    const indexed =
      target.kind === "index" ? this.ctx.read(target.object) : undefined;
    if (
      target.kind === "index" &&
      indexed !== undefined &&
      this.typing().isPoison(indexed)
    ) {
      this.ctx.value(target.index);
      return indexed;
    }
    if (
      indexed !== undefined &&
      stringLike(this.ctx.tables().typing, indexed)
    ) {
      throw catalogued(
        "E0802",
        "expr.stringsImmutable",
        [],
        target.start,
        target.end,
      );
    }
    if (
      indexed !== undefined &&
      target.kind === "index" &&
      this.typing().isPlainJs(indexed)
    )
      throw catalogued(
        "E1005",
        "expr.jsElementWrite",
        [this.receivers().placeText(target.object)],
        target.start,
        target.end,
      );
    const holder =
      target.kind === "member"
        ? this.ctx.held().types.get(target.object)
        : undefined;
    if (holder !== undefined && this.typing().isPoison(holder)) return holder;
    if (
      target.kind === "member" &&
      holder !== undefined &&
      isArray(
        this.typing(),
        isRefType(this.typing(), holder)
          ? this.typing().rec(holder).to
          : holder,
      )
    ) {
      const name = target.name;
      const capacity = name === "capacity";
      if (TYPED_MEMBERS.has(name))
        throw catalogued(
          "E0208",
          "expr.typedArrayMemberSet",
          [name],
          target.start,
          target.end,
        );
      throw catalogued(
        "E0208",
        capacity ? "expr.capacitySet" : "expr.lengthSet",
        [],
        target.start,
        target.end,
      );
    }
    const table =
      holder !== undefined
        ? isRefType(this.typing(), holder)
          ? this.typing().rec(holder).to
          : holder
        : undefined;
    if (
      table !== undefined &&
      typeof table !== "string" &&
      this.typing().kindOf(table) === "map"
    ) {
      throw catalogued("E0208", "expr.sizeSet", [], target.start, target.end);
    }
    const heldType =
      holder !== undefined && isRefType(this.typing(), holder)
        ? this.typing().rec(holder).to
        : holder;
    if (
      target.kind === "member" &&
      heldType !== undefined &&
      stringLike(this.ctx.tables().typing, heldType)
    ) {
      throw catalogued(
        "E0802",
        "expr.stringMemberSet",
        [target.name],
        target.start,
        target.end,
      );
    }
    // A top-level const, or a part of one, was computed while compiling and never changes.
    const root = rootName(target);
    if (
      root !== undefined &&
      this.ctx.lookup(root, undefined) === undefined &&
      this.ctx.byName().has(`lazy ${root}`)
    ) {
      throw catalogued(
        "E0207",
        "expr.lazyConstAssign",
        [root],
        target.start,
        target.end,
      );
    }
    if (
      root !== undefined &&
      this.ctx.lookup(root, undefined) === undefined &&
      this.ctx.byName().has(`const ${root}`)
    ) {
      throw catalogued(
        "E0207",
        "expr.topConstAssign",
        [root],
        target.start,
        target.end,
      );
    }
    if (!this.ctx.place(target) && !this.throughNull(target))
      this.expecting().throughUnion(target, "assign to");
    if (!this.ctx.place(target))
      throw catalogued(
        "E0003",
        this.throughNull(target) ? "expr.assignMayBeNull" : "expr.assignTarget",
        [],
        target.start,
        target.end,
      );
    if (setter === undefined || target.kind !== "member") {
      const read = this.ctx.value(target);
      // Below a read through a Dyn, the place is part of a copy.
      if (
        !this.ctx.view().computed.has(target) &&
        this.receivers().readCopy(target)
      )
        throw catalogued(
          "E0211",
          "expr.writeDynCopy",
          [],
          target.start,
          target.end,
        );
      if (this.ctx.view().computed.has(target)) {
        const holder =
          target.kind === "member" || target.kind === "index"
            ? this.ctx.held().types.get(target.object)
            : undefined;
        const named = target.kind === "member" ? target.name : undefined;
        // A JS handle's property is written in JS, whatever holds the handle.
        const handle =
          holder === undefined
            ? undefined
            : this.typing().jsShape(
                isRefType(this.typing(), holder)
                  ? this.typing().rec(holder).to
                  : holder,
              );
        const shape = recOf(this.typing(), handle);
        let field: Field | undefined = undefined;
        if (shape !== undefined)
          for (const f of shape.fields)
            if (field === undefined && f.name === named) field = { ...f };
        if (field !== undefined) {
          if (field.readonly === true)
            throw catalogued(
              "E0208",
              "expr.readOnlyDeclaration",
              [field.name],
              target.start,
              target.end,
            );
          return this.interop().crossing(
            field.type,
            "expr.jsFieldIs",
            [field.name],
            { start: target.start, end: target.end },
            true,
          );
        }
        const hr = recOf(this.typing(), holder);
        const through =
          hr?.kind === "dyn" ||
          (hr?.kind === "ref" && kindOf(this.typing(), hr.to) === "dyn");
        // An interface's getter declares a property only read through a Dyn, as in TypeScript.
        const dyn =
          hr?.kind === "dyn"
            ? hr
            : hr?.kind === "ref"
              ? recOf(this.typing(), hr.to)
              : undefined;
        const of =
          dyn?.kind === "dyn" ? recOf(this.typing(), dyn.of) : undefined;
        const declared =
          of?.kind === "interface"
            ? of.fields.find((f) => f.name === named)
            : undefined;
        if (declared?.readonly === true)
          throw catalogued(
            "E0208",
            "expr.readOnlyProperty",
            [shownName(declared.name)],
            target.start,
            target.end,
          );
        // A field written through a Dyn goes through its slot, into the value the Dyn holds.
        const writes =
          through && target.kind === "member" ? declared?.type : undefined;
        if (writes !== undefined) {
          this.ctx.changeable(target, "assign to", true);
          const within = holder!;
          const to = isRefType(this.typing(), within)
            ? this.typing().rec(within).to
            : within;
          const set = {
            of: this.ctx.tables().typing.dynInterface(to as DynType),
            name: declared!.name,
            takes: writes,
            start: target.start,
            end: target.end,
          };
          this.ctx.told().dynUses.push(set);
          this.ctx.types().set(target, writes);
          return writes;
        }
        throw through
          ? catalogued(
              "E0211",
              "expr.writeThroughDyn",
              [],
              target.start,
              target.end,
            )
          : catalogued(
              "E0208",
              "expr.runtimeKeeps",
              [named ?? "undefined"],
              target.start,
              target.end,
            );
      }
      // A whole value assigned to a mutable reference is written through it, to what it was
      // declared to point to, whatever a check narrowed it to. An update like `+=` keeps the
      // member, so it goes through the narrowed reference.
      const declared =
        target.kind === "ident" && !reads
          ? this.ctx
              .view()
              .arenas.localOf(this.ctx.held().locals.getById(target.id))!.type
          : read;
      // A constructor's assignment to a field of `this` sets the field rather than writing through it.
      const initialises =
        target.kind === "member" &&
        target.object.kind === "this" &&
        this.ctx.st.self?.constructor === true &&
        this.selfDeclares(target.name);
      if (
        (target.kind === "ident" || target.kind === "member") &&
        !initialises &&
        isRefType(this.typing(), declared) &&
        this.typing().rec(declared).mutable
      ) {
        // What a type parameter stands for may be wider than any value written here.
        if (kindOf(this.typing(), this.typing().rec(declared).to) === "param") {
          throw catalogued(
            "E0206",
            "expr.wholeThroughReference",
            [this.receivers().placeText(target)],
            target.start,
            target.end,
          );
        }
        if (target.kind === "member")
          this.ctx.changeable(target, "assign to", false);
        else {
          const id = this.ctx
            .view()
            .arenas.localOf(
              this.ctx.held().locals.getById(idOfExpr(target)),
            )!.localId;
          if (this.ctx.captured(id))
            this.ctx.changesCapture(id, "", "assign to", target, true);
        }
        this.ctx.types().set(target, declared);
        this.ctx.coercions().set(target, this.typing().rec(declared).to);
        return this.typing().rec(declared).to;
      }
      // A whole value goes in a variable as declared, whatever a check narrowed it to.
      if (
        target.kind === "ident" &&
        !reads &&
        declared !== read &&
        !isRefType(this.typing(), declared)
      ) {
        this.ctx.types().set(target, declared);
        this.ctx.copiesOut().delete(target);
      }
      const checking = this.ctx.checking();
      const tb = this.ctx.tables();
      intoMember(tb.typing, target, tb.arenas.instanceOf(checking).types);
      this.ctx.changeable(target, "assign to", false);
      const type = this.stored(target);
      this.ctx.types().set(target, type);
      return type;
    }
    const setterInstance = this.ctx.instanceOf(setter, undefined);
    const type = this.ctx.paramTypes(setterInstance)[0]!;
    if (reads && this.ctx.value(target) !== type) {
      throw catalogued(
        "E0705",
        "expr.accessorTypes",
        [target.name],
        target.start,
        target.end,
      );
    }
    const soaObj = this.soaArrayIndex(target.object);
    if (soaObj !== undefined)
      throw catalogued(
        "E0206",
        "expr.soaBorrowElement",
        [this.typing().show(soaObj)],
        target.object.start,
        target.object.end,
      );
    this.ctx.changeable(target, "assign to", true);
    const instance = this.ctx.instanceOf(setter, undefined);
    this.ctx.setters().set(cloneExpr(target), instance);
    this.ctx.types().set(target, type);
    return type;
  }

  // The type a setter takes, when assigning to `target` runs one.
  /** @throws {CompileError} */
  setterType(this: Mut<this>, target: Ref<Expr>): Type | undefined {
    if (target.kind !== "member") return undefined;
    const found = this.expecting().staticProperty(target);
    const setter = found !== undefined ? found.setter : this.accessor(target);
    if (setter === undefined) return undefined;
    const instance = this.ctx.instanceOf(setter, undefined);
    return this.ctx.paramTypes(instance)[0]!;
  }

  // A write through a setter that throws raises at the assignment, apart from the read a compound
  // update makes of the same place, which a getter that throws raises at the place itself.
  /** @throws {CompileError} */
  setterRaises(this: Mut<this>, at: Ref<Expr>, target: Ref<Expr>): void {
    const place = this.expecting().bare(target);
    const setter = this.ctx.held().setters.get(place);
    if (setter === undefined || place.kind !== "member") return;
    const error = this.ctx.errorOf(setter);
    if (error !== undefined)
      this.ctx.raise(at, error, `the setter '${place.name}'`);
  }

  // Whether the class whose constructor or method this is declares a field of this name.
  private selfDeclares(this: Mut<this>, name: string): boolean {
    const self = this.ctx.st.self?.type;
    if (self === undefined) return false;
    const record = this.typing().rec(self);
    for (const f of record.fields) if (f.name === name) return true;
    return false;
  }

  // The type a write stores. Read through a type parameter, a field has its bound's type, but
  // in an instance it is stored as the concrete type's field, which may be narrower.
  /** @throws {CompileError} */
  private stored(this: Mut<this>, target: Ref<Expr>): Type {
    if (target.kind !== "member") return this.keptOrRead(target);
    // Through a reference, what it points to stores the field; a field a check narrowed holds
    // its member inside the union.
    const written =
      target.object.kind !== "member" || this.isNarrowedField(target.object)
        ? this.keptOrRead(target.object)
        : this.stored(target.object);
    const object = this.throughParam(target.object)
      ? this.holderIn(written)
      : this.loweredThrough(written)!;
    if (stringLike(this.ctx.tables().typing, object))
      throw catalogued(
        "E0802",
        "expr.stringMemberSet",
        [target.name],
        target.start,
        target.end,
      );
    if (
      typeof object !== "string" &&
      this.typing().kindOf(object) === "union"
    ) {
      const alike = this.sharedField(target.object, object, target.name);
      if (alike !== undefined) return alike;
      throw this.expecting().unionWrite(target, object, "assign to");
    }
    const found =
      typeof object !== "string"
        ? this.typing().field(object, target.name)?.type
        : undefined;
    // A pattern or brand the field was declared with is what a write must match, though lowering
    // made it a string or the brand's base, and whatever a check narrowed the field to.
    const declared =
      this.ctx.instance().narrowedFields?.get(target) ??
      this.ctx.held().types.get(target)!;
    if (
      found !== undefined &&
      (this.ctx.tables().typing.holdsPattern(declared) ||
        this.ctx.tables().typing.holdsBrand(declared)) &&
      this.ctx.tables().typing.lower(declared) ===
        this.ctx.tables().typing.lower(found) &&
      !this.ctx.tables().typing.heldApart(found, declared)
    )
      return declared;
    return found !== undefined ? found : declared;
  }

  // The setter an assignment to a class member runs, if it is an accessor. A getter alone
  // makes the property read-only.
  /** @throws {CompileError} */
  private accessor(
    this: Mut<this>,
    target: Ref<Extract<Expr, { kind: "member" }>>,
  ): BodyId | undefined {
    const read = this.ctx.value(target.object);
    const object = this.ctx
      .tables()
      .typing.lower(
        isRefType(this.typing(), read) ? this.typing().rec(read).to : read,
      );
    const or = recOf(this.typing(), object);
    if (
      or?.kind !== "class" ||
      this.typing().field(object as ClassType, target.name) !== undefined
    )
      return undefined;
    if (
      this.expecting().inheritedOf(
        object as ClassType,
        "methods",
        target.name,
      ) !== undefined
    )
      throw catalogued(
        "E0208",
        "expr.methodAssigned",
        [target.name],
        target.start,
        target.end,
      );
    const getter =
      this.expecting().inheritedOf(
        object as ClassType,
        "getters",
        target.name,
      ) !== undefined;
    const setter = this.expecting().inheritedOf(
      object as ClassType,
      "setters",
      target.name,
    );
    if (setter === undefined && getter) {
      throw catalogued(
        "E0208",
        "expr.readOnlyProperty",
        [shownName(target.name)],
        target.start,
        target.end,
      );
    }
    if (setter === undefined) return undefined;
    const declaring = setter.declared ?? setter.owner!;
    const bodyId = setter.bodyId;
    const access = setter.access;
    this.expecting().visible(access, declaring, target.name, target);
    return bodyId;
  }

  placeNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const bare = this.expecting().bare(e);
    return this.placeIn(bare);
  }

  // Whether what is assigned to would be a place but for a `!` on what may be null.
  private throughNull(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull") return this.ctx.place(e.expr);
    return (
      (e.kind === "member" || e.kind === "index") && this.throughNull(e.object)
    );
  }

  private keyUnionPlace(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index" || e.optional) return false;
    const obj = this.ctx.held().types.get(e.object);
    if (obj === undefined) return false;
    const held = isRefType(this.typing(), obj)
      ? this.typing().rec(obj).to
      : obj;
    const ok = kindOf(this.typing(), held);
    if (ok !== "object" && ok !== "class") return false;
    const key = this.ctx.held().types.get(e.index);
    if (key === undefined) return false;
    return this.calls().literalKeyUnion(key) !== undefined;
  }

  private placeIn(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "ident" && this.ctx.copiesOut().has(e)) return false;
    if (e.kind === "member" && !e.optional && !this.ctx.held().calls.has(e))
      return this.placeThrough(e.object, e.name);
    if (
      e.kind === "index" &&
      (this.receivers().element(e) || this.keyUnionPlace(e))
    )
      return this.placeThrough(e.object, undefined);
    return (
      e.kind === "this" ||
      (e.kind === "ident" &&
        (this.ctx.lookup(e.name, undefined) !== undefined ||
          this.ctx.tables().threadLocals.has(e.name)))
    );
  }

  // The type of a field each member of `union`, which `object` is read as, holds in one place. A union
  // a check left some members of is a copy, whose fields have no place, unless it left out only `null`.
  private sharedField(
    this: Mut<this>,
    object: Ref<Expr>,
    union: Type,
    name: string,
  ): Type | undefined {
    const base = this.expecting().bare(object);
    const localId =
      base.kind === "ident" ? this.ctx.held().locals.get(base) : undefined;
    const kept =
      localId !== undefined
        ? this.ctx.view().arenas.localOf(localId).type
        : this.ctx.held().types.get(base);
    const declared = this.ctx.instance().narrowedFields?.get(base) ?? kept;
    const held = this.expecting().heldBy(declared);
    return held !== undefined &&
      (held === this.ctx.tables().typing.lower(union) ||
        opensNull(this.ctx.tables().typing, held, union))
      ? commonField(this.ctx.tables().typing, union, name)
      : undefined;
  }

  private placeThrough(
    this: Mut<this>,
    object: Ref<Expr>,
    name: string | undefined,
  ): boolean {
    // An enum's member is a value, not a place, as is a field a union's members hold differently.
    const t = this.ctx.held().types.get(object);
    const held =
      typeof t !== "string" && kindOf(this.typing(), t) === "ref"
        ? this.typing().rec(t as RefType).to
        : t;
    if (
      held === undefined ||
      (typeof held !== "string" &&
        this.typing().kindOf(held) === "union" &&
        (name === undefined ||
          this.sharedField(object, held, name) === undefined))
    )
      return false;
    const base = this.expecting().bare(object);
    // A field of what a reference points at lives there, whatever expression gives the reference.
    if (t !== undefined && isRefType(this.typing(), t)) {
      const mutable = this.typing().rec(t).mutable;
      if (!mutable || base.kind === "call") return true;
    }
    return this.placeIn(base);
  }

  /** @throws {CompileError} */
  changeableNow(
    this: Mut<this>,
    target: Ref<Expr>,
    action: string,
    setter: boolean,
  ): void {
    if (action !== "assign to") this.changedAsHeld(target, action);
    // A method runs only on what is there.
    if (
      [
        "assign to",
        "mutably borrow",
        "borrow part of",
        "point mutably at",
      ].includes(action)
    )
      this.changesLeftOut(target, target, action, setter);
    // Below a read through a Dyn, the place is part of a copy.
    if (
      this.receivers().readCopy(target) &&
      !this.ctx.view().computed.has(target)
    )
      throw catalogued(
        "E0211",
        "expr.changeDynCopy",
        [action],
        target.start,
        target.end,
      );
    // A change to a field of a holder read as a copy would change the copy. Assigning to a field is
    // refused where it is stored, and an array's elements are shared with the copy.
    if (
      (action !== "assign to" || setter || this.inInlineElement(target)) &&
      !this.changesShared(target, action) &&
      (!this.holdersAsRead(target) ||
        !this.narrowedInPlace(target) ||
        this.copiesPointee(target)) &&
      !this.neverHeld(target)
    ) {
      let part: Ref<Expr> = bareOf(target);
      while (part.kind === "index") part = bareOf(partOf(part));
      const field = part;
      throw heldAsSeveral(field.kind === "member" ? field.name : "", target);
    }
    let cur = this.expecting().bare(target);
    if (action !== "assign to") {
      let direct = this.expecting().bare(target);
      while (direct.kind === "nonNull")
        direct = this.expecting().bare(direct.expr);
      const whole = this.ctx.held().types.get(direct);
      const wr = whole !== undefined ? recOf(this.typing(), whole) : undefined;
      const targetType = wr?.kind === "ref" ? wr.to : whole;
      if (
        targetType !== undefined &&
        this.typing().isReadonlyContainer(targetType)
      ) {
        const shownTarget = this.receivers().placeText(target);
        const shownDirect = this.receivers().placeText(direct);
        throw catalogued(
          "E0208",
          "expr.changeReadOnlyValue",
          [action, shownTarget, shownDirect],
          target.start,
          target.end,
        );
      }
    }
    let path = "";
    // The part of the path naming the field the setter is for.
    let named: string | undefined = undefined;
    // Through a mutable reference anything below it may change, whatever variable holds the
    // reference, as long as nothing above it is shared.
    let throughMut = false;
    let refused: CompileError | undefined = undefined;
    // A setter has no place of its own: what it may change is the whole object it is called on.
    // A field written through a Dyn is stored in its slot.
    const calling = setter && !this.ctx.view().computed.has(target);
    while (true) {
      const root = cur;
      if (root.kind === "nonNull") {
        cur = this.expecting().bare(root.expr);
        continue;
      }
      if (
        (root.kind !== "member" &&
          !(
            root.kind === "index" &&
            (this.receivers().element(root) || this.keyUnionPlace(root))
          )) ||
        (named !== undefined && this.ctx.held().calls.has(root))
      ) {
        cur = root;
        break;
      }
      if (root.kind === "member") this.readonly(root, target, action);
      const holder = this.ctx.held().types.get(root.object);
      const referred =
        typeof holder !== "string" && kindOf(this.typing(), holder) === "ref"
          ? this.typing().rec(holder as RefType).to
          : holder;
      if (
        referred !== undefined &&
        this.typing().isReadonlyContainer(referred)
      ) {
        const shownTarget = this.receivers().placeText(target);
        const rootObject = this.expecting().bare(root.object);
        const shownRoot = this.receivers().placeText(rootObject);
        throw catalogued(
          "E0208",
          "expr.changeReadOnlyValue",
          [action, shownTarget, shownRoot],
          target.start,
          target.end,
        );
      }
      if (
        typeof referred !== "string" &&
        kindOf(this.typing(), referred) === "shared"
      ) {
        const key =
          this.typing().rec(referred as SharedType).which === "shared"
            ? "expr.changeShared"
            : "expr.changeRc";
        const shownTarget = this.receivers().placeText(target);
        const rootObject = this.expecting().bare(root.object);
        const shownRoot = this.receivers().placeText(rootObject);
        throw catalogued(
          "E0304",
          key,
          [action, shownTarget, shownRoot],
          target.start,
          target.end,
        );
      }
      if (
        this.ctx.st.sharing &&
        !(calling && named === undefined) &&
        this.typing().interiorMutable(this.ctx.held().types.get(root)!) &&
        this.isParamPath(root)
      ) {
        throw catalogued(
          "E0304",
          this.ctx.st.counting
            ? "expr.changeInUpdateBorrowed"
            : "expr.changeInUpdateUnlocked",
          [
            action,
            this.receivers().placeText(target),
            this.receivers().placeText(root),
          ],
          target.start,
          target.end,
        );
      }
      if (
        typeof holder !== "string" &&
        kindOf(this.typing(), holder) === "ref" &&
        this.typing().rec(holder as RefType).mutable
      )
        throughMut = true;
      else if (
        typeof holder !== "string" &&
        kindOf(this.typing(), holder) === "ref"
      ) {
        // One a `Mut` was read as is refused at the shared reference it was read through.
        refused = this.throughShared(root, target, action);
        if (!this.ctx.exprsState.readShared.has(root.object.id)) throw refused;
      }
      // A rest tuple's element is named by its place in the tuple, its array left unsaid.
      if (
        root.kind === "index" &&
        root.index.kind === "int" &&
        this.ctx.view().restStarts.has(root.object)
      )
        path = `[${BigInt(this.ctx.view().restStarts.get(root.object)!) + root.index.value}]${path}`;
      else if (!(
        root.kind === "member" && this.ctx.view().restStarts.has(root)
      ))
        path = `${root.kind === "member" ? (/^\d+$/.test(root.name) ? `[${root.name}]` : `.${shownName(root.name)}`) : "[...]"}${path}`;
      // The last part, the field the setter is named for.
      if (named === undefined) named = path;
      cur = this.expecting().bare(root.object);
    }
    const root = cur;
    if (
      this.ctx.st.sharing &&
      (path === "" || (calling && path === named)) &&
      this.isParamPath(root)
    ) {
      const whole = this.ctx.held().types.get(root)!;
      const wr = recOf(this.typing(), whole);
      if (this.typing().interiorMutable(wr?.kind === "ref" ? wr.to : whole)) {
        throw catalogued(
          "E0304",
          this.ctx.st.counting
            ? "expr.changeWholeBorrowed"
            : "expr.changeWholeUnlocked",
          calling && target.kind === "member"
            ? [
                `call the setter of '${target.name}' on`,
                this.receivers().placeText(target.object),
              ]
            : [action, this.receivers().placeText(target)],
          target.start,
          target.end,
        );
      }
    }
    // A setter may change any field of its object, as a method taking `Mut<this>` may.
    if (setter && target.kind === "member") {
      const changed =
        root.kind === "ident"
          ? this.ctx
              .view()
              .arenas.localOf(this.ctx.held().locals.getById(root.id))!.localId
          : "this";
      this.ctx.changesPath(
        changed,
        path.slice(0, (path.length - named!.length) as i64),
        `call the setter of '${target.name}' on`,
        target.object,
      );
    }
    if (root.kind === "this" || root.kind === "super") {
      this.ctx.exprsChangesThis(path, action, target);
      return;
    }
    if (refused !== undefined) throw refused;
    // Through a mutable reference a call gives, what it refers to may change; a shared one was
    // refused on the way up.
    if (root.kind !== "ident") return;
    if (
      this.ctx.held().locals.getById(idOfExpr(root)) === undefined &&
      this.ctx.tables().threadLocalUses.has(root)
    )
      return;
    const id = this.ctx
      .view()
      .arenas.localOf(this.ctx.held().locals.getById(idOfExpr(root)))!.localId;
    this.ctx.exprsChangesLocal(id, path, action, target, throughMut);
  }

  // The refusal of a change below `root`, whose holder is a shared reference.
  private throughShared(
    this: Mut<this>,
    root: Ref<Extract<Expr, { kind: "member" | "index" }>>,
    target: Ref<Expr>,
    action: string,
  ): CompileError {
    const copied = this.expecting().copiedMut(root.object);
    if (copied !== undefined && root.kind === "member")
      return this.expecting().unionWrite(root, copied, action);
    const sharedRoot = this.expecting().bare(root.object);
    const shownRoot = this.receivers().placeText(sharedRoot);
    let fixes: Fix[] = [];
    if (sharedRoot.kind === "ident") {
      const lid = this.ctx
        .view()
        .arenas.localOf(this.ctx.held().locals.getById(sharedRoot.id))?.localId;
      if (lid !== undefined) fixes = this.receivers().paramRefToMutFix(lid);
    }
    return withFixes(
      catalogued(
        "E0206",
        "expr.changeThroughRef",
        [action, this.receivers().placeText(target), shownRoot],
        target.start,
        target.end,
      ),
      fixes,
    );
  }

  // A value moved into a new `Dyn`: its type implements the interface, and owns everything and
  // changes only under locks, since a Dyn hides what it holds from every later check and may
  // cross to another thread.
  /** @throws {CompileError} */
  boxing(
    this: Mut<this>,
    given: Ref<Expr>,
    type: Type,
    to: DynType,
    message: string,
  ): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.boxingNow(now, type, to, message);
    else this.boxingNow(given, type, to, message);
  }

  /** @throws {CompileError} */
  private boxingNow(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
    message: string,
  ): void {
    if (this.typing().promiseElement(this.typing().rec(to).of) !== undefined) {
      const lowered = this.ctx.tables().typing.lower(type);
      this.boxingFuture(e, lowered, to, message);
      // Lowering forgets a refinement or a brand in what the promise gives.
      const r = recOf(this.typing(), type);
      if (
        r?.kind === "future" &&
        !this.ctx
          .tables()
          .typing.fits(
            r.gives,
            this.typing().promiseElement(this.typing().rec(to).of)!,
          )
      )
        throw new CompileError("E0101", message, e.start, e.end);
      return;
    }
    const low = this.ctx.tables().typing.lower(type);
    if (this.relaying(low, to)) {
      if (isRefType(this.typing(), this.ctx.held().types.get(e)!))
        throw withFixes(
          catalogued("E0202", "expr.moveRefIntoDyn", [], e.start, e.end),
          this.cloneExprFix(e, low),
        );
      const held = this.typing().callableOf.get(
        this.typing().rec(low as DynType).of,
      )!;
      const gives = this.typing().rec(held).returns;
      const into = this.typing().callableOf.get(this.typing().rec(to).of)!;
      if (
        this.typing().rec(into).returns === "void" &&
        this.typing().promiseElement(gives) !== undefined
      )
        this.startable(this.typing().promiseThrows(gives), to, e);
      const lowTo = this.ctx.tables().typing.lower(to);
      this.ctx
        .told()
        .stores.set(
          `${this.typing().keyId(low)} ${this.typing().keyId(lowTo)}`,
          { methods: [], fields: [], clone: "copy" },
        );
      this.ctx.coercions().set(e, to);
      return;
    }
    if (this.typing().callableOf.has(this.typing().rec(to).of))
      this.storing(e, low, to, message);
    else if (isRefType(this.typing(), this.ctx.held().types.get(e)!))
      throw withFixes(
        catalogued("E0202", "expr.moveRefIntoDyn", [], e.start, e.end),
        this.cloneExprFix(e, low),
      );
    const held = this.ctx.tables().typing.lower(type);
    if (typeof held !== "string" && this.typing().kindOf(held) === "dyn")
      throw catalogued(
        "E0801",
        "expr.dynFromDyn",
        [this.typing().show(type), this.typing().show(to)],
        e.start,
        e.end,
      );
    // A Dyn's copy is the compiler's, which an instance with a disposer never gets. A generator is
    // never copied, so its frame may hold one, as a boxed future's may.
    if (
      this.typing().kindOf(held) !== "generator" &&
      this.typing().holdsPart(held, (u) => this.typing().disposable(u))
    ) {
      throw unsupported(
        this.typing().callableOf.has(this.typing().rec(to).of)
          ? "unsupported.closuresHoldingDisposableAsValues"
          : "unsupported.disposablesInDyn",
        e,
      );
    }
    const reason = this.typing().callableOf.has(this.typing().rec(to).of)
      ? undefined
      : unsatisfied(type, this.typing().rec(to).of, this.ctx.members(), {
          start: e.start,
          end: e.end,
        });
    if (reason !== undefined)
      throw catalogued(
        "E0101",
        "expr.because",
        [message, reason],
        e.start,
        e.end,
      );
    if (!this.typing().callableOf.has(this.typing().rec(to).of))
      this.narrower(e, type, to);
    const blocker = weakHook(this.typing(), held, e)
      ? undefined
      : this.interop().unsent(held);
    if (blocker !== undefined) {
      const key =
        rustClassOf(this.ctx.tables().typing, blocker)?.local === true
          ? "expr.crossesLocal"
          : typeof blocker !== "string" &&
              this.typing().kindOf(blocker) === "interior"
            ? "expr.crossesUnlocked"
            : typeof blocker !== "string" &&
                this.typing().kindOf(blocker) === "pointer"
              ? "expr.crossesPointer"
              : typeof blocker !== "string" &&
                  this.typing().kindOf(blocker) === "shared"
                ? "expr.crossesCounted"
                : "expr.crossesBorrow";
      throw catalogued(
        "E0303",
        key,
        [this.typing().show(to), this.typing().show(blocker)],
        e.start,
        e.end,
      );
    }
    // A Dyn of a generic interface made in a generic body is keyed as codegen finds it, lowered.
    if (typeof held === "string" || this.typing().kindOf(held) !== "param") {
      const lowTo = this.ctx.tables().typing.lower(to);
      const table = this.dynTable(e, held, lowTo as DynType);
      const lowAfter = this.ctx.tables().typing.lower(to);
      const key = `${this.typing().keyId(held)} ${this.typing().keyId(lowAfter)}`;
      const kept: DynTable = {
        methods: table.methods.slice(),
        fields: table.fields.slice(),
        clone: table.clone,
        setters:
          table.setters !== undefined ? table.setters.slice() : undefined,
        at: this.ctx.told().stores.get(key)?.at ?? {
          start: e.start,
          end: e.end,
        },
      };
      this.ctx.told().stores.set(key, kept);
      this.ctx.dynOf(e, table);
    }
    this.ctx.coercions().set(e, to);
  }

  // A stored callable held in one taking and giving the same, that throws what it throws or
  // more: its calls are passed on through a slot of their own. One giving a Promise is held in one
  // giving nothing too, whose slot starts what each call gives.
  relaying(this: Mut<this>, from: Type, to: DynType): boolean {
    const d = recOf(this.typing(), from);
    const arg10018_1 =
      d?.kind === "dyn" ? this.typing().callableOf.get(d.of) : undefined;
    const f = recOf(this.typing(), arg10018_1);
    const arg10057_1 = this.typing().callableOf.get(this.typing().rec(to).of);
    const g = recOf(this.typing(), arg10057_1);
    if (f === undefined || g === undefined) return false;
    const starts =
      g.returns === "void" &&
      this.typing().promiseElement(f.returns) !== undefined;
    if (g.throws === undefined && !starts) return false;
    const fParams = f.params.slice();
    const gParams = g.params.slice();
    const fReturns = f.returns;
    const gReturns = g.returns;
    const fThrows = f.throws;
    const gThrows = g.throws;
    if (
      fParams.length !== gParams.length ||
      (!starts &&
        this.ctx.tables().typing.lower(fReturns) !==
          this.ctx.tables().typing.lower(gReturns))
    )
      return false;
    for (let i: usize = 0; i < fParams.length; i++)
      if (
        this.ctx.tables().typing.lower(fParams[i]!) !==
        this.ctx.tables().typing.lower(gParams[i]!)
      )
        return false;
    return (
      fThrows === undefined ||
      (gThrows !== undefined && this.ctx.tables().typing.fits(fThrows, gThrows))
    );
  }

  // A future stored as a `Promise<T>`: one an async function's call made, giving T, throwing
  // nothing, and owning what it holds, since it may be awaited on any thread.
  /** @throws {CompileError} */
  private boxingFuture(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
    message: string,
  ) {
    const r = recOf(this.typing(), type);
    if (r?.kind === "param") {
      this.ctx.coercions().set(e, to);
      return;
    }
    this.storedFuture(type, to, message, { start: e.start, end: e.end });
    this.ctx.coercions().set(e, to);
  }

  // A future boxed as a `Promise<T>` where `at` makes it, as each call of `map`'s async callback does.
  /** @throws {CompileError} */
  storedFuture(
    this: Mut<this>,
    type: Type,
    to: DynType,
    message: string,
    at: Ref<Span>,
  ) {
    const r = recOf(this.typing(), type);
    if (
      r?.kind !== "future" ||
      type === YIELD_NOW ||
      type === SLEEP ||
      this.ctx.tables().typing.leafOf.has(type as FutureType)
    ) {
      throw r?.kind === "future"
        ? catalogued(
            "E0101",
            "expr.storeAsyncCall",
            [message],
            at.start,
            at.end,
          )
        : new CompileError("E0101", message, at.start, at.end);
    }
    if (
      this.ctx.tables().typing.lower(r.gives) !==
      this.ctx
        .tables()
        .typing.lower(this.typing().promiseElement(this.typing().rec(to).of)!)
    )
      throw new CompileError("E0101", message, at.start, at.end);
    const thrown = this.typing().promiseThrows(to);
    if (
      r.throws !== undefined &&
      !(thrown !== undefined && this.ctx.tables().typing.fits(r.throws, thrown))
    )
      throw catalogued(
        "E0602",
        "expr.storedFutureThrows",
        [this.typing().show(to), this.typing().show(r.throws)],
        at.start,
        at.end,
      );
    const blocker = this.interop().unsent(type);
    if (blocker !== undefined)
      throw catalogued(
        "E0303",
        "expr.storedFutureHolds",
        [this.typing().show(to), this.typing().show(blocker)],
        at.start,
        at.end,
      );
    // Keyed as written and lowered, as codegen finds a `Promise<T>` made in a generic body.
    for (const key of [to, this.ctx.tables().typing.lower(to)])
      this.ctx
        .told()
        .stores.set(
          `${this.typing().keyId(type)} ${this.typing().keyId(key)}`,
          { methods: [], fields: [], clone: undefined },
        );
  }

  // A closure stored as a callable: it fits the function type, owns what it captures, changes
  // none of it, and can run any number of times.
  /** @throws {CompileError} */
  private storing(
    this: Mut<this>,
    given: Ref<Expr>,
    type: Type,
    to: DynType,
    message: string,
  ): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.storingNow(now, type, to, message);
    else this.storingNow(given, type, to, message);
  }

  /** @throws {CompileError} */
  private storingNow(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
    message: string,
  ): void {
    const arg10101_1 = this.typing().rec(to).of;
    const fn = this.typing().callableOf.get(arg10101_1)!;
    const c = recOf(this.typing(), type);
    if (c?.kind !== "closure") {
      // A function-typed parameter is checked when its instance knows the closure.
      if (c?.kind === "function" || c?.kind === "param") return;
      throw new CompileError("E0101", message, e.start, e.end);
    }
    // One given to JS may throw: JS gets its error as an exception.
    const f = this.typing().rec(fn);
    const taking =
      c.throws !== undefined && this.ctx.tables().jsThrowing.has(e)
        ? this.ctx
            .tables()
            .typing.functionType(
              f.names.slice(),
              f.params.slice(),
              f.returns,
              c.throws,
            )
        : fn;
    if (!this.ctx.tables().typing.fits(type, taking)) {
      const returns = f.returns;
      if (
        kindOf(this.typing(), returns) === "interface" &&
        this.typing().promiseElement(returns) === undefined
      )
        throw catalogued(
          "E0115",
          this.typing().generated(returns)
            ? "expr.storedReturnsGenerator"
            : "expr.storedReturnsInterface",
          [this.typing().show(returns)],
          e.start,
          e.end,
        );
      throw new CompileError("E0101", message, e.start, e.end);
    }
    const body = this.ctx.closureBody(type as ClosureType);
    // A call through a stored callable passes every argument, with no default to fall back on.
    const closureBody = this.ctx.view().arenas.instanceOf(body).body;
    const tb = this.ctx.tables();
    if (tb.arenas.bodyOf(closureBody).params.some((p) => tb.defaulted.has(p)))
      throw catalogued("E0801", "expr.storedDefaults", [], e.start, e.end);
    const borrowed = c.fields.find((f) => isRefType(this.typing(), f.type));
    // One that already owns what it can is left borrowing `this` or a reference, which doesn't move.
    const owns =
      borrowed?.name === "this" ||
      this.ctx.view().arenas.bodyOf(closureBody).closure?.move === true;
    if (borrowed !== undefined)
      throw catalogued(
        "E0210",
        owns ? "expr.storedKeepsBorrow" : "expr.storedBorrows",
        [borrowed.name],
        e.start,
        e.end,
      );
    if (c.once !== undefined)
      throw catalogued(
        "E0210",
        "expr.storedMovesOut",
        [c.once],
        e.start,
        e.end,
      );
    const changedIds = this.ctx.view().arenas.instanceOf(body).changed === undefined ? undefined : this.ctx.view().arenas.instanceOf(body).changed.clone();
    let firstChanged: LocalId | undefined = undefined;
    if (changedIds !== undefined)
      for (const l of changedIds)
        if (firstChanged === undefined) firstChanged = l;
    const changed = this.ctx.view().arenas.localOf(firstChanged);
    if (changed !== undefined)
      throw catalogued(
        "E0210",
        "expr.storedChanges",
        [changed.name],
        e.start,
        e.end,
      );
    // Each call of an async callable runs on its own copy of what it captures, which would split
    // an Atomic's or a Lock's state in two.
    const asyncBody = this.ctx.view().arenas.instanceOf(body).body;
    const now = this.ctx.tables();
    const held =
      now.arenas.bodyOf(asyncBody).async === true
        ? c.fields.find((f) => holdsPinned(now.typing, f.type))
        : undefined;
    if (held !== undefined)
      throw catalogued(
        "E0303",
        "expr.asyncCapturesPinned",
        [held.name],
        e.start,
        e.end,
      );
  }

  // Whether a `from` is lent to `to` as a Dyn that reads what it holds as something wider, as a
  // `Dyn<I<Low>>` is to a `Ref<Dyn<I<i64>>>`. Nothing is written through the reference, but a clone
  // of what it points at is a Dyn of its own, so the narrower fields are noted.
  lendsWider(this: Mut<this>, e: Ref<Expr>, from: Type, to: RefType): boolean {
    const wider = this.typing().rec(to).to;
    if (
      this.typing().rec(to).mutable ||
      kindOf(this.typing(), from) !== "dyn" ||
      kindOf(this.typing(), wider) !== "dyn" ||
      !this.ctx.tables().typing.readsWider(from as DynType, wider as DynType)
    )
      return false;
    this.narrower(e, from, wider as DynType);
    return true;
  }

  // A write through a Dyn knows only the interface, so the fields that take less than the
  // interface's are noted, and refused once the whole program is known if one is written.
  private narrower(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
  ): void {
    const of = this.ctx.tables().typing.dynInterface(to);
    const wanted = this.typing()
      .rec(of)
      .fields.filter((f) => f.readonly !== true)
      .map((f) => copyField(f));
    if (wanted.length === 0) return;
    const kept = this.ctx.tables().typing.lowerKeepingBrands(type, true);
    // An object has no methods to read its fields as what it was made with.
    const kind = kindOf(this.typing(), kept);
    const holder =
      kind === "dyn"
        ? this.typing().rec(kept as DynType).of
        : kind === "class"
          ? kept
          : this.ctx.tables().typing.lower(type);
    if (typeof holder === "string") return;
    for (const f of wanted) {
      const keeps = this.typing().field(holder, f.name)?.type;
      if (
        keeps === undefined ||
        keeps === f.type ||
        this.ctx.tables().typing.fits(f.type, keeps)
      )
        continue;
      const found = {
        of,
        name: f.name,
        from: kept,
        keeps,
        takes: f.type,
        start: e.start,
        end: e.end,
      };
      this.ctx.told().dynNarrower.push(found);
    }
  }

  // What a Dyn of this type runs for each interface member. A method may not need more of its
  // object than the interface declares, since a call through a Dyn only knows the interface,
  // and one taking an interface or function has a version per argument type, so no one slot.
  /** @throws {CompileError} */
  private dynTable(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
  ): DynTable {
    const r = recOf(this.typing(), type);
    const classId =
      r?.kind === "class" ? this.ctx.classOf(type as ClassType) : undefined;
    const fixed = this.typing().holdsPart(type, (u) => {
      const p = recOf(this.typing(), u);
      return (
        (p?.kind === "interior" && p.which !== "Cell") ||
        (p?.kind === "block" &&
          (p.which === "Semaphore" || p.which === "Permit")) ||
        p?.kind === "handle" ||
        p?.kind === "dyn"
      );
    });
    // A boxed async generator's method is its `next()`, whose future borrows the generator in
    // the Dyn's block and is boxed in turn. A generator runs once, so it is never copied.
    if (r?.kind === "generator") {
      const next = this.ctx
        .tables()
        .typing.leafFuture("next", type as GeneratorType);
      const result = this.ctx.tables().typing.nextResult(r.yields);
      const written = this.ctx.tables().typing.lentPromise(result);
      const lent = this.ctx.tables().typing.lower(written);
      const arg10148_1 = `${this.typing().keyId(next)} ${this.typing().keyId(lent)}`;
      this.ctx.told().stores.set(arg10148_1, {
        methods: [],
        fields: [],
        clone: undefined,
      });
      return { methods: [undefined], fields: [], clone: undefined };
    }
    if (r?.kind === "closure") {
      const body = this.ctx.closureBody(type as ClosureType);
      const arg10180_1 = this.typing().rec(this.typing().rec(to).of).methods[0]!
        .returns;
      this.futureTable(body, arg10180_1, false, e);
      if (arg10180_1 === "void") this.startedTask(body, to, e);
      return { methods: [body], fields: [], clone: fixed ? undefined : "copy" };
    }
    const wanted = this.typing().rec(this.typing().rec(to).of).methods.slice();
    let methods: (InstanceId | undefined)[] = [];
    for (const m of wanted) methods.push(this.dynSlot(e, type, to, classId, m));
    const read = this.typing().rec(this.typing().rec(to).of).fields.slice();
    let fields: (InstanceId | undefined)[] = [];
    let setters: (InstanceId | undefined)[] = [];
    for (const f of read) {
      if (
        typeof type !== "string" &&
        this.typing().field(type, f.name) !== undefined
      ) {
        fields.push(undefined);
        setters.push(undefined);
        continue;
      }
      const arenas: Ref<Arenas> = this.ctx.tables().arenas;
      const getter =
        classId !== undefined
          ? accessorId(arenas, arenas.classOf(classId), "getters", f.name)
          : undefined;
      fields.push(
        getter !== undefined
          ? this.ctx.instanceOf(getter, undefined)
          : undefined,
      );
      const now: Ref<Arenas> = this.ctx.tables().arenas;
      const setter =
        classId !== undefined && f.readonly !== true
          ? accessorId(now, now.classOf(classId), "setters", f.name)
          : undefined;
      setters.push(
        setter !== undefined
          ? this.ctx.instanceOf(setter, undefined)
          : undefined,
      );
    }
    const own =
      classId !== undefined
        ? this.ctx.view().arenas.classOf(classId).methods.get("clone")
        : undefined;
    return {
      methods,
      fields,
      clone:
        own !== undefined
          ? this.ctx.instanceOf(own, undefined)
          : fixed
            ? undefined
            : "copy",
      setters,
    };
  }

  // The instance a Dyn's slot for an interface method runs, or nothing: an optional method the
  // type leaves out has an empty slot, and a generic method has no one function for the table,
  // so calls of it through a Dyn are refused.
  /** @throws {CompileError} */
  private dynSlot(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
    classId: ClassId | undefined,
    m: Ref<Method>,
  ): InstanceId | undefined {
    const tb = this.ctx.tables();
    const found =
      classId !== undefined
        ? inheritedId(tb.arenas, tb.arenas.classOf(classId), "methods", m.name)
        : undefined;
    if (found === undefined) return undefined;
    if (m.generic !== undefined) return undefined;
    const runs = wholeOf(this.ctx.tables(), classId!, found);
    const body = this.ctx.view().arenas.bodyOf(runs);
    if (
      body.typeParams !== undefined &&
      body.typeParams.some((p) => !isLifetime(p))
    )
      throw catalogued(
        "E0211",
        "expr.dynGenericMethod",
        [this.typing().show(type), this.typing().show(to), m.name],
        e.start,
        e.end,
      );
    let comptime = false;
    for (const p of body.params) if (p.comptime) comptime = true;
    if (comptime)
      throw catalogued(
        "E1102",
        "expr.dynComptimeMethod",
        [this.typing().show(type), this.typing().show(to), m.name],
        e.start,
        e.end,
      );
    // A Rust method's error comes back through its shim at the call, which a Dyn's slot has no
    // place for yet.
    if (body.rust !== undefined && body.throws !== undefined)
      throw catalogued(
        "E1004",
        "expr.dynRustThrows",
        [this.typing().show(type), this.typing().show(to), m.name],
        e.start,
        e.end,
      );
    const owned = body.self?.owned === true;
    const mutable = body.self?.mutable === true;
    if (owned && m.owned !== true)
      throw this.dynRefused(e, type, to, m.name, "expr.dynUndeclaredOwn");
    if (mutable && !owned && m.mutable !== true && m.owned !== true)
      throw this.dynRefused(e, type, to, m.name, "expr.dynUndeclaredMut");
    let scope = new Map<string, Type>();
    if (body.scope !== undefined)
      for (const [k, v] of body.scope) scope.set(k, v);
    // An object-typed parameter takes exactly its own type through a Dyn; an interface or a
    // function has a version per argument type, and no one to call.
    const implicit = this.ctx.implicitOf(runs);
    for (const b of implicit.values())
      if (this.typing().kindOf(b) !== "object")
        throw catalogued(
          "E0211",
          "expr.dynImplicitMethod",
          [this.typing().show(type), this.typing().show(to), m.name],
          e.start,
          e.end,
        );
    for (const [i, b] of implicit) scope.set(`#${i}`, b);
    const instance = this.ctx.instanceOf(runs, scope);
    this.futureTable(instance, m.returns, true, e);
    return instance;
  }

  private dynRefused(
    this: Ref<this>,
    e: Ref<Expr>,
    type: Type,
    to: DynType,
    name: string,
    key: string,
  ): CompileError {
    return catalogued(
      "E0702",
      key,
      [
        this.typing().show(type),
        this.typing().show(to),
        name,
        this.typing().rec(this.typing().rec(to).of).name,
      ],
      e.start,
      e.end,
    );
  }

  // `new C(...)`: a class's constructor run on a new object, or one of the built-in types.
  /** @throws {CompileError} */
  newValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>): Type {
    const spread = this.builtins().spreadTuples(e);
    if (spread !== undefined) return this.ctx.typeOf(spread);
    // `new ctor(...)` on a variable holding a class named as a value calls the closure
    // constructing it.
    const local =
      e.callee.kind === "ident"
        ? this.ctx.lookup(e.callee.name, undefined)
        : undefined;
    const held =
      local !== undefined
        ? this.ctx.view().arenas.localOf(local).type
        : undefined;
    if (held !== undefined && this.typing().constructs(held)) {
      if (e.typeArgs.length > 0)
        throw new CompileError(
          "E0106",
          `'${e.callee.kind === "ident" ? e.callee.name : ""}' constructs one class, so it takes no type arguments`,
          e.start,
          e.end,
        );
      let args: Expr[] = [];
      if (e.args !== undefined) for (const a of e.args) args.push(cloneExpr(a));
      const tables = this.ctx.tables();
      const call = tables.rewrites.replace(e, {
        id: e.id,
        kind: "call",
        callee: cloneExpr(e.callee),
        typeArgs: [],
        args,
        optional: false,
        start: e.start,
        end: e.end,
      });
      this.ctx.tables().constructCalls.addId(call.id);
      return this.ctx.typeOf(call);
    }
    return this.newList(e);
  }

  /** @throws {CompileError} */
  private newList(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
  ): Type {
    if (e.args !== undefined) return this.newListOf(e, e.args);
    const none: Expr[] = [];
    return this.newListOf(e, none);
  }

  /** @throws {CompileError} */
  private newListOf(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    list: Ref<Expr[]>,
  ): Type {
    if (
      e.callee.kind === "ident" &&
      INTERIORS.has(e.callee.name) &&
      this.ctx.lookup(e.callee.name, undefined) === undefined &&
      !this.ctx.classes().has(e.callee.name)
    ) {
      return this.builtins().interiorNew(
        e,
        interiorNamed(e.callee.name)!,
        list,
      );
    }
    if (
      e.callee.kind === "ident" &&
      (e.callee.name === "Rc" || e.callee.name === "Weak") &&
      this.ctx.lookup(e.callee.name, undefined) === undefined &&
      !this.ctx.classes().has(e.callee.name)
    ) {
      return this.builtins().countedNew(
        e,
        e.callee.name === "Rc" ? "Rc" : "Weak",
        list,
      );
    }
    if (
      e.callee.kind === "ident" &&
      (e.callee.name === "Semaphore" || e.callee.name === "Channel") &&
      this.ctx.lookup(e.callee.name, undefined) === undefined &&
      !this.ctx.classes().has(e.callee.name)
    ) {
      return this.builtins().blockNew(
        e,
        e.callee.name === "Channel" ? "Channel" : "Semaphore",
        list,
      );
    }
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "Symbol" &&
      this.ctx.lookup("Symbol", undefined) === undefined &&
      !this.ctx.classes().has("Symbol")
    )
      throw catalogued(
        "E0502",
        "expr.symbolNotConstructor",
        [],
        e.start,
        e.end,
      );
    if (
      e.callee.kind === "ident" &&
      (e.callee.name === "Map" || e.callee.name === "Set") &&
      this.ctx.lookup(e.callee.name, undefined) === undefined
    )
      return this.builtins().mapNew(e, e.callee.name === "Set", list);
    if (
      e.callee.kind === "ident" &&
      this.ctx.lookup(e.callee.name, undefined) === undefined &&
      this.ctx.view().jsClasses.has(e.callee.name)
    )
      return this.interop().jsNew(
        e,
        this.ctx.view().jsClasses.get(e.callee.name)!,
      );
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "Promise" &&
      this.ctx.lookup("Promise", undefined) === undefined &&
      !this.ctx.classes().has("Promise")
    ) {
      const made = this.interop().promiseNew(e, list);
      return this.ctx.typeOf(made);
    }
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "RegExp" &&
      this.ctx.lookup("RegExp", undefined) === undefined &&
      !this.ctx.classes().has("RegExp")
    )
      return this.regexNew(e, list);
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "AbortController" &&
      this.ctx.lookup(e.callee.name, undefined) === undefined &&
      !this.ctx.classes().has(e.callee.name)
    ) {
      if (list.length > 0 || e.typeArgs.length > 0)
        throw catalogued(
          "E0504",
          "expr.noArgs",
          ["AbortController"],
          e.start,
          e.end,
        );
      return this.ctx.tables().typing.blockType("AbortController");
    }
    if (
      e.callee.kind === "ident" &&
      isTypedName(e.callee.name) &&
      this.ctx.lookup(e.callee.name, undefined) === undefined &&
      !this.ctx.classes().has(e.callee.name)
    )
      return this.typedNew(e, typedNamed(e.callee.name)!, list);
    const namedId =
      e.callee.kind === "ident" &&
      this.ctx.lookup(e.callee.name, undefined) === undefined
        ? this.ctx.classes().get(e.callee.name)
        : undefined;
    const named = this.ctx.view().arenas.classOf(namedId);
    const abstract =
      namedId !== undefined &&
      this.ctx.view().arenas.classNodeOf(namedId!).abstract === true;
    const namedType = named !== undefined ? named.type : undefined;
    const ctorId = named !== undefined ? named.constructor : undefined;
    if (abstract)
      throw catalogued(
        "E0701",
        "expr.abstractInstance",
        [this.typing().rec(namedType!).name],
        e.start,
        e.end,
      );
    let written: Param[] | undefined = undefined;
    if (ctorId !== undefined) {
      let copied: Param[] = [];
      for (const p of this.ctx.view().arenas.bodyOf(ctorId).params)
        copied.push(cloneParam(p));
      written = copied;
    } else if (
      e.callee.kind === "ident" &&
      this.ctx.lookup(e.callee.name, undefined) === undefined
    )
      written = this.ctx.templateParams(e.callee.name);
    if (
      written !== undefined &&
      written.length > 0 &&
      written[written.length - 1]!.rest === true &&
      e.args !== undefined
    ) {
      const packed = this.builtins().packRest(e, e.args, written);
      if (
        packed !== undefined &&
        packed.kind === "new" &&
        packed.args !== undefined
      )
        return this.newChecked(e, packed.args);
      return this.newChecked(e, e.args);
    }
    this.builtins().refuseSpread(list);
    return this.newChecked(e, list);
  }

  /** @throws {CompileError} */
  private newChecked(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    list: Ref<Expr[]>,
  ): Type {
    const namedId =
      e.callee.kind === "ident" &&
      this.ctx.lookup(e.callee.name, undefined) === undefined
        ? this.ctx.classes().get(e.callee.name)
        : undefined;
    if (namedId !== undefined) {
      const ctor = this.ctx.view().arenas.classOf(namedId).constructor;
      this.calls().expectFrom(ctor, list);
    }
    // A generic class's written type arguments type the arrows given for parameters they name,
    // as in `new Box<(n: i64) => i64>((n) => n * 2)`.
    const earlyId =
      namedId === undefined &&
      e.typeArgs.length > 0 &&
      e.callee.kind === "ident" &&
      this.ctx.lookup(e.callee.name, undefined) === undefined
        ? this.ctx.construct(e.callee.name, e.typeArgs, [], e)
        : undefined;
    if (earlyId !== undefined) this.expectEarly(earlyId, list);
    // JavaScript's `new Array(n)` holds n holes, which Fish has no way to make.
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "Array" &&
      this.ctx.lookup("Array", undefined) === undefined &&
      !this.ctx.classes().has("Array")
    ) {
      const one = list.length === 1 ? this.ctx.value(list[0]!) : undefined;
      throw catalogued(
        "E0104",
        list.length === 0
          ? "expr.newArrayEmpty"
          : one !== undefined && isInteger(one)
            ? "expr.newArrayLength"
            : list.length === 1
              ? "expr.newArrayOne"
              : "expr.newArrayMany",
        [],
        e.start,
        e.end,
      );
    }
    let argTypes: Type[] = [];
    for (const a of list) argTypes.push(this.ctx.value(a));
    const constructed =
      e.callee.kind === "ident"
        ? this.ctx.construct(e.callee.name, e.typeArgs, argTypes.slice(), e)
        : undefined;
    if (constructed === undefined)
      throw catalogued(
        "E0503",
        "expr.newNotClass",
        [
          e.callee.kind === "ident" &&
          this.ctx.lookup(e.callee.name, undefined) === undefined
            ? didYouMean(e.callee.name, this.ctx.classNames(e.callee.start))
            : "",
        ],
        e.callee.start,
        e.callee.end,
      );
    const c = this.ctx.view().arenas.classOf(constructed);
    const made = c.type;
    const madeBody = c.constructor;
    const stored = c.scope.get("T");
    const declaredAt = this.ctx.view().arenas.classNodeOf(constructed).start;
    if (stdModuleAt(this.ctx.tables().files, declaredAt) === "std:async_hooks")
      this.storable(stored, e);
    this.expecting().constructible(madeBody, made, e);
    this.interop().constructorOverload(e, list, made, argTypes.slice());
    const rust = rustClassOf(this.ctx.tables().typing, made);
    const native = this.ctx.view().arenas.bodyOf(madeBody).rust !== undefined;
    if (rust !== undefined && !native)
      throw catalogued(
        "E1004",
        "expr.rustNoConstructor",
        [rust.name],
        e.start,
        e.end,
      );
    this.ctx.constructs(madeBody, list, argTypes.slice());
    const noTypeArgs: TypeNode[] = [];
    const constructor = this.ctx.instantiate(
      madeBody,
      noTypeArgs,
      list,
      argTypes.slice(),
      e,
      undefined,
    );
    this.ctx.args(list, argTypes, constructor, e);
    this.ctx.calls().set(e, constructor);
    const error = this.ctx.errorOf(constructor);
    if (error !== undefined)
      this.ctx.raise(e, error, `'new ${this.typing().rec(made).name}'`);
    // An instance holding references borrows from what it was built from.
    if (this.typing().holdsRef(made)) {
      let lent: Expr[] = [];
      for (const a of list)
        if (this.expecting().lends(a)) lent.push(cloneExpr(a));
      this.expecting().borrowsAt(e, lent);
    }
    return made;
  }

  // An AsyncLocalStorage's getStore gives a copy of its store, so the store's type is one that
  // copies, or a shared<T> whose copy is another handle on the same value.
  /** @throws {CompileError} */
  private storable(this: Mut<this>, t: Type | undefined, at: Ref<Span>): void {
    if (
      t === undefined ||
      this.typing().isCopy(t) ||
      this.typing().kindOf(t) === "shared"
    )
      return;
    throw catalogued(
      "E0116",
      "expr.asyncStoreCopies",
      [this.typing().show(t)],
      at.start,
      at.end,
    );
  }

  // A generic class's written type arguments type the arrows given for parameters they name, and
  // for parameters written as function types over them, as in
  // `new PriorityQueue<i64>((a, b) => a - b)`.
  /** @throws {CompileError} */
  private expectEarly(
    this: Mut<this>,
    classId: ClassId,
    list: Ref<Expr[]>,
  ): void {
    const ctorId = this.ctx.view().arenas.classOf(classId).constructor;
    const ctor = this.ctx.view().arenas.bodyOf(ctorId);
    let wanted: [usize, Type][] = [];
    let written: [usize, TypeNode][] = [];
    for (let i: usize = 0; i < ctor.params.length; i++) {
      const name = refParamName(ctor.params[i]!);
      const held =
        name === undefined
          ? undefined
          : ctor.scope !== undefined
            ? ctor.scope.get(name)
            : this.ctx.view().arenas.classOf(classId).scope.get(name);
      if (i >= list.length) continue;
      const made =
        madeLiteral(list[i]!) ||
        list[i]!.kind === "array" ||
        list[i]!.kind === "object";
      if (list[i]!.kind !== "arrow" && !made) continue;
      const type =
        ctor.params[i]!.type !== undefined
          ? cloneTypeNode(ctor.params[i]!.type!)
          : undefined;
      if (held !== undefined) wanted.push([i, held]);
      else if (type !== undefined && (type.kind === "function" || made))
        written.push([i, type]);
    }
    const scope =
      ctor.scope !== undefined
        ? joinedScope(ctor.scope, new Map<string, Type>())
        : joinedScope(
            this.ctx.view().arenas.classOf(classId).scope,
            new Map<string, Type>(),
          );
    for (const [i, type] of written)
      wanted.push([
        i,
        this.ctx.resolveWith(type, joinedScope(scope, new Map<string, Type>())),
      ]);
    for (const [i, held] of wanted) this.ctx.expect(list[i]!, held);
  }

  // A slot giving a `Promise<T>` boxes the future its method or closure makes: borrowing the
  // Dyn's value for a method, owning its captures for a closure. Its vtable is made here.
  /** @throws {CompileError} */
  private futureTable(
    this: Mut<this>,
    target: InstanceId,
    returns: Type,
    lent: boolean,
    at: Ref<Expr>,
  ): void {
    const gives = this.typing().promiseElement(returns);
    if (gives === undefined) return;
    const future = this.ctx.view().arenas.instanceOf(target).future;
    const given = future !== undefined ? future : this.ctx.returnOf(target, at);
    const made = this.ctx.tables().typing.lower(given);
    const fr = recOf(this.typing(), made);
    if (fr?.kind !== "future")
      throw unsupported("unsupported.dynMethodsGivingPromiseIsntAsync", at);
    const thrown = lent ? undefined : this.typing().promiseThrows(returns);
    if (
      fr.throws !== undefined &&
      !(
        thrown !== undefined && this.ctx.tables().typing.fits(fr.throws, thrown)
      )
    ) {
      const targetBody = this.ctx.view().arenas.instanceOf(target).body;
      const named = this.ctx.view().arenas.bodyOf(targetBody).name;
      throw catalogued(
        "E0602",
        "expr.dynPromiseThrows",
        [named, this.typing().show(fr.throws)],
        at.start,
        at.end,
      );
    }
    const written = lent
      ? this.ctx.tables().typing.lentPromise(gives)
      : this.ctx.tables().typing.stored(returns);
    // Codegen asks for the table of the lowered type, as it lays the slot out.
    const boxed = this.ctx.tables().typing.lower(written);
    const arg10341_1 = `${this.typing().keyId(made)} ${this.typing().keyId(boxed)}`;
    this.ctx.told().stores.set(arg10341_1, {
      methods: [],
      fields: [],
      clone: undefined,
    });
  }

  // An async function stored as one giving nothing starts a task at each call, which nothing awaits:
  // it needs the runtime, runs on any thread, and has nobody to give an error to.
  /** @throws {CompileError} */
  private startedTask(
    this: Mut<this>,
    target: InstanceId,
    to: DynType,
    at: Ref<Expr>,
  ): void {
    const future = this.ctx.view().arenas.instanceOf(target).future;
    const given = future !== undefined ? future : this.ctx.returnOf(target, at);
    const made = this.ctx.tables().typing.lower(given);
    const r = recOf(this.typing(), made);
    // A stored Promise already runs on any thread.
    if (r?.kind === "dyn" && this.typing().promiseElement(r.of) !== undefined) {
      this.startable(this.typing().promiseThrows(r.of), to, at);
      return;
    }
    if (r?.kind !== "future") return;
    this.startable(r.throws, to, at);
    const blocker = this.interop().unsent(made);
    if (blocker !== undefined)
      throw catalogued(
        "E0303",
        "expr.startedHolds",
        [this.typing().show(to), this.typing().show(blocker)],
        at.start,
        at.end,
      );
  }

  // Where a Promise is started with nothing awaiting it.
  /** @throws {CompileError} */
  private startable(
    this: Mut<this>,
    throws: Type | undefined,
    to: DynType,
    at: Ref<Expr>,
  ): void {
    const shown = this.typing().show(to);
    if (
      !this.ctx.st.runtime &&
      !this.ctx.st.async &&
      !this.ctx.library() &&
      at.start < STD_BASE
    )
      throw catalogued(
        "E0301",
        "expr.startedRuntime",
        [shown],
        at.start,
        at.end,
      );
    if (throws !== undefined)
      throw catalogued(
        "E0602",
        "expr.startedThrows",
        [this.typing().show(throws), shown],
        at.start,
        at.end,
      );
  }

  // A method call through a Dyn: the interface's method, run through its slot.
  /** @throws {CompileError} */
  dynCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: DynType,
  ): { type: Type; what: string } {
    if (this.typing().callableOf.has(this.typing().rec(t).of))
      throw catalogued(
        "E0503",
        "expr.storedCallDirect",
        [this.receivers().placeText(callee.object)],
        callee.start,
        callee.end,
      );
    const index = this.typing()
      .rec(this.typing().rec(t).of)
      .methods.findIndex((m) => m.name === callee.name);
    if (index < 0) {
      if (
        this.typing()
          .rec(this.typing().rec(t).of)
          .fields.some((f) => f.name === callee.name)
      )
        throw catalogued(
          "E0502",
          "expr.dynCallField",
          [shownName(callee.name), this.typing().show(t)],
          callee.start,
          callee.end,
        );
      throw catalogued(
        "E0502",
        "expr.noProperty",
        [
          shownName(callee.name),
          this.typing().show(t),
          didYouMean(callee.name, this.receivers().memberNames(t)),
        ],
        callee.start,
        callee.end,
      );
    }
    const m: Method = {
      ...this.typing().rec(this.typing().rec(t).of).methods[index as usize]!,
    };
    if (this.receivers().linked(callee)) {
      if (m.owned === true)
        throw unsupported(
          "unsupported.optionalChainsCallingMethodsTakingDynOver",
          callee,
        );
      if (this.typing().promiseElement(m.returns) !== undefined)
        throw unsupported(
          "unsupported.optionalChainsCallingAsyncMethodsThroughDyn",
          callee,
        );
      if (this.receivers().linkedRef(callee))
        throw unsupported(
          "unsupported.optionalChainsCallingMethodsThroughDynReference",
          callee,
        );
    }
    this.receivers().omittableCall(
      e,
      callee,
      m,
      this.typing().rec(this.typing().rec(t).of).name,
    );
    if (m.generic !== undefined)
      throw catalogued(
        "E0211",
        "expr.dynCallGeneric",
        [m.name, this.typing().rec(this.typing().rec(t).of).name],
        callee.start,
        callee.end,
      );
    const async = this.typing().promiseElement(m.returns);
    if (async !== undefined && m.owned === true)
      throw unsupported(
        "unsupported.asyncMethodsTakingObjectOverThrough",
        callee,
      );
    const mr = recOf(this.typing(), m.returns);
    if (mr?.kind === "interface" && async === undefined) {
      throw catalogued(
        "E0115",
        "expr.dynCallInterface",
        [m.name, mr.name, this.typing().rec(this.typing().rec(t).of).name],
        callee.start,
        callee.end,
      );
    }
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.noTypeArgs", [m.name], e.start, e.end);
    // A boxed async generator's vtable only polls or ends it, so it has nowhere to put a value.
    if (
      m.name === "next" &&
      e.args.length > 0 &&
      this.typing().generatorSends(this.typing().rec(t).of) !== undefined
    )
      throw unsupported(
        "unsupported.valuesSentThroughDynAsyncGeneratorNext",
        e.args[0]!,
      );
    if (m.rest === true) {
      const packed = this.expecting().packRestOf(e, m.params.length);
      if (
        packed !== undefined &&
        packed.kind === "call" &&
        packed.callee.kind === "member"
      )
        return this.dynCall(packed, packed.callee, t);
    }
    const count = m.params.length;
    const least = m.least ?? count;
    if (e.args.length < count && e.args.length >= least) {
      const filled = this.expecting().fillNulls(e, count);
      if (
        filled !== undefined &&
        filled.kind === "call" &&
        filled.callee.kind === "member"
      )
        return this.dynCall(filled, filled.callee, t);
    }
    if (e.args.length !== count)
      throw catalogued(
        "E0501",
        count === 1 ? "expr.expectedOneArg" : "expr.expectedArgs",
        [`${count}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    // A reference it gives borrows the Dyn, unless the call frees the Dyn's block.
    if (this.typing().holdsRef(m.returns)) {
      if (m.owned === true)
        throw catalogued(
          "E0209",
          "expr.dynCallOwned",
          [m.name],
          callee.start,
          callee.end,
        );
      this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
    }
    // A boxed async generator's `next()` runs it on, changing it.
    const mutable =
      m.mutable === true ||
      this.typing().generatorElement(this.typing().rec(t).of, true) !==
        undefined;
    if (m.owned === true) this.receivers().takesOver(callee.object, m.name);
    else if (mutable)
      this.receivers().mutates(callee.object, m.name, callee.id);
    for (let i: usize = 0; i < e.args.length; i++) {
      const want = m.params[i]!;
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
    const tables = this.ctx.tables();
    tables.dynCalls.setId(e.id, {
      index: index as usize,
      mutable,
      owned: m.owned === true,
    });
    // An async method's future, boxed, borrows the Dyn until it is done.
    if (async !== undefined) {
      let lent: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args)
        if (this.expecting().lends(a)) lent.push(cloneExpr(a));
      this.expecting().borrowsAt(e, lent);
      return {
        type: this.ctx.tables().typing.lentPromise(async),
        what: `'${m.name}'`,
      };
    }
    if (m.throws !== undefined) this.ctx.raise(e, m.throws, `'${m.name}'`);
    return { type: m.returns, what: `'${m.name}'` };
  }

  // A call of a stored callable: whatever expression gives it, run through its one slot.
  // A call of a field holding an optional function: `o.f?.(x)`, or `o.f(x)` once a check found
  // it there.
  /** @throws {CompileError} */
  optionalFieldCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Expr>,
  ): { type: Type; what: string } {
    const read = this.ctx.value(callee);
    if (this.expecting().isCallable(read))
      return this.interop().callableCall(e, callee, read as DynType);
    const inner = this.optionalCallable(read);
    if (e.optional && inner !== undefined) {
      const union = this.expecting().heldBy(read) as UnionType;
      return this.optionalCallableCall(e, callee, union, inner);
    }
    if (callee.kind !== "member")
      throw catalogued(
        "E0108",
        "expr.optionalFunctionCall",
        [],
        e.start,
        e.end,
      );
    throw catalogued(
      "E0108",
      "expr.optionalMethodCall",
      [callee.name, this.receivers().placeText(callee)],
      e.start,
      e.end,
    );
  }

  // The stored callable an Option holds, when it holds one and nothing else.
  optionalCallable(this: Mut<this>, t: Type): DynType | undefined {
    const plain = this.expecting().heldBy(t);
    const r = plain !== undefined ? recOf(this.typing(), plain) : undefined;
    if (
      r === undefined ||
      r.kind !== "union" ||
      r.members.length !== 2 ||
      !r.members.includes("null")
    )
      return undefined;
    const held = this.expecting().heldBy(r.members.find((m) => m !== "null")!);
    return held !== undefined && this.expecting().isCallable(held)
      ? (held as DynType)
      : undefined;
  }

  // `f?.(x)`: the call when the Option holds a callable, nothing when it is empty.
  /** @throws {CompileError} */
  optionalCallableCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Expr>,
    read: UnionType,
    held: DynType,
  ): { type: Type; what: string } {
    const fn = this.typing().callableOf.get(this.typing().rec(held).of)!;
    if (
      this.typing().promiseElement(this.typing().rec(fn).returns) !== undefined
    )
      throw unsupported("unsupported.optionalCallsFunctionsGivingPromise", e);
    let instance = this.ctx.instance();
    if (instance.optionalCallables === undefined)
      instance.optionalCallables = new NodeMap<Expr, UnionType>();
    instance.optionalCallables?.setId(e.id, read);
    return this.interop().callableCall(e, callee, held);
  }

  // A field read through a Dyn, through its slot: a copy of the value.
  /** @throws {CompileError} */
  dynField(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    t: DynType,
  ): Type {
    if (this.receivers().linked(e))
      throw unsupported("unsupported.optionalChainsThroughDyn", e);
    const f = this.typing()
      .rec(this.typing().rec(t).of)
      .fields.find((x) => x.name === e.name);
    if (f === undefined) {
      if (
        this.typing()
          .rec(this.typing().rec(t).of)
          .methods.some((m) => m.name === e.name)
      )
        throw catalogued(
          "E0502",
          "expr.dynFieldMethod",
          [shownName(e.name), this.typing().show(t)],
          e.start,
          e.end,
        );
      throw catalogued(
        "E0502",
        "expr.noProperty",
        [
          shownName(e.name),
          this.typing().show(t),
          didYouMean(e.name, this.receivers().memberNames(t)),
        ],
        e.start,
        e.end,
      );
    }
    // A copy of an Atomic, a Lock or a Dyn would change apart from the original.
    if (
      this.typing().interiorMutable(f.type) ||
      this.typing().holdsHandle(f.type)
    )
      throw catalogued(
        "E0211",
        "expr.dynFieldCopy",
        [e.name, this.typing().show(f.type)],
        e.start,
        e.end,
      );
    this.ctx.tables().computed.addId(e.id);
    return f.type;
  }

  // Whether a place is inside the value a callback is passed: its parameter, or a field of it.
  private isParamPath(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" || e.kind === "index")
      return this.isParamPath(e.object);
    return (
      e.kind === "ident" &&
      this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(e.id))
        ?.param === true
    );
  }

  // Machine-applicable edit changing a single-declarator `const` local to `let`.
  constToLetFix(this: Mut<this>, id: LocalId): Fix[] {
    const at = this.ctx.view().arenas.localOf(id).constAt;
    if (at === undefined || at >= STD_BASE) return [];
    return [
      {
        kind: "mut",
        message: `change 'const' to 'let' on '${this.ctx.view().arenas.localOf(id).name}'`,
        edits: [{ start: at, end: at + 5, text: "let" }],
      },
    ];
  }

  // Machine-applicable `.clone()` fallback for moving out of a reference.
  cloneExprFix(this: Ref<this>, e: Ref<Expr>, type: Type): Fix[] {
    if (e.start >= STD_BASE) return [];
    const nonCloneable =
      this.typing().holdsHandle(type, true) ||
      this.typing().holdsPart(
        type,
        (u) => {
          const r = recOf(this.typing(), u);
          return (
            (r?.kind === "block" &&
              (r.which === "Semaphore" || r.which === "Permit")) ||
            r?.kind === "future" ||
            r?.kind === "generator"
          );
        },
        true,
      );
    if (nonCloneable) return [];
    const parens =
      e.kind === "binary" ||
      e.kind === "conditional" ||
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "unary" ||
      e.kind === "assign" ||
      e.kind === "pipe" ||
      e.kind === "assertion" ||
      e.kind === "unsafe" ||
      e.kind === "comptime" ||
      e.kind === "yield" ||
      e.kind === "sequence" ||
      e.kind === "arrow" ||
      e.kind === "function" ||
      (e.kind === "new" && e.args === undefined);
    const edits = parens
      ? [
          { start: e.start, end: e.start, text: "(" },
          { start: e.end, end: e.end, text: ").clone()" },
        ]
      : [{ start: e.end, end: e.end, text: ".clone()" }];
    return [{ kind: "clone", message: "clone value out of reference", edits }];
  }

  // The literal type of `t.length` on a tuple whose count is known, if `e` is one.
  tupleLength(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member" || e.name !== "length" || e.optional)
      return undefined;
    const t = this.ctx.held().types.get(e.object);
    const held =
      t !== undefined && isRefType(this.typing(), t)
        ? this.typing().rec(t).to
        : t;
    return held !== undefined && this.typing().isTuple(held)
      ? this.ctx.tables().typing.tupleLength(held as ObjectType)
      : undefined;
  }

  // A readonly field can't change once constructed, nor can anything inside it. Only its own
  // class's constructor may assign it, through `this`.
  /** @throws {CompileError} */
  private readonly(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    target: Ref<Expr>,
    action: string,
  ): void {
    const found = this.ctx.held().types.get(e.object);
    const object =
      typeof found !== "string" && kindOf(this.typing(), found) === "ref"
        ? this.typing().rec(found as RefType).to
        : found;
    if (object !== undefined && stringLike(this.ctx.tables().typing, object))
      throw catalogued(
        "E0802",
        "expr.stringMemberSet",
        [e.name],
        target.start,
        target.end,
      );
    // Through a mutable reference, the value written is someone else's: in an instance, its
    // field is as read-only as the field of the type it really is. A copy is the body's own.
    const own =
      object !== undefined && typeof object !== "string"
        ? this.typing().field(object, e.name)
        : undefined;
    const locked =
      own?.readonly === true ||
      (this.throughMutable(e.object) &&
        this.concreteField(e)?.readonly === true);
    if (typeof object === "string" || object === undefined || !locked) return;
    if (
      e.id === idOfExpr(target) &&
      e.object.kind === "this" &&
      this.ctx.st.self?.constructor === true &&
      this.selfDeclares(e.name)
    )
      return;
    if (this.typing().isTuple(object))
      throw catalogued(
        "E0208",
        "expr.tupleElementsReadOnly",
        [
          action,
          this.receivers().placeText(target),
          this.receivers().placeText(e.object),
          this.typing().show(object),
        ],
        target.start,
        target.end,
      );
    if (e.id === idOfExpr(target))
      throw catalogued(
        "E0208",
        "expr.changeReadOnly",
        [action, shownName(e.name)],
        target.start,
        target.end,
      );
    throw catalogued(
      "E0208",
      "expr.changeBelowReadOnly",
      [action, this.receivers().placeText(target), e.name],
      target.start,
      target.end,
    );
  }

  // Whether a place is reached through a mutable reference anywhere along its path; `this`
  // is one, to the object the method was called on.
  private throughMutable(this: Mut<this>, x: Ref<Expr>): boolean {
    const t = this.ctx.held().types.get(x);
    if (
      typeof t !== "string" &&
      kindOf(this.typing(), t) === "ref" &&
      this.typing().rec(t as RefType).mutable
    )
      return true;
    if (x.kind !== "member") return x.kind === "this" || x.kind === "super";
    return this.throughMutable(x.object);
  }

  // A field as the concrete types along its path declare it, type parameters taken as what
  // they stand for in this instance.
  private concreteField(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Field | undefined {
    const holder = this.concreteType(e.object);
    return holder !== undefined && typeof holder !== "string"
      ? this.typing().field(holder, e.name)
      : undefined;
  }

  concreteType(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member")
      return this.loweredThrough(this.ctx.held().types.get(e));
    const holder = this.concreteType(e.object);
    if (holder === undefined || typeof holder === "string") return undefined;
    const unfolded = this.typing().unfold(holder);
    if (typeof unfolded === "string") return undefined;
    if (this.typing().kindOf(unfolded) === "union") {
      const members = this.typing()
        .rec(unfolded as UnionType)
        .members.slice();
      let found: Type[] = [];
      for (const m of members) {
        if (typeof m === "string") continue;
        const u = this.typing().unfold(m);
        if (typeof u === "string") continue;
        const f = this.typing().field(u, e.name);
        if (f !== undefined) {
          const low = this.loweredThrough(f.type);
          if (low !== undefined) found.push(low);
        }
      }
      if (found.length === 0) return undefined;
      return found.length === 1
        ? found[0]!
        : this.ctx.tables().typing.unionType(found);
    }
    return this.loweredThrough(this.typing().field(unfolded, e.name)?.type);
  }

  // A type lowered, through a reference to it.
  private loweredThrough(
    this: Mut<this>,
    t: Type | undefined,
  ): Type | undefined {
    const low = t !== undefined ? this.ctx.tables().typing.lower(t) : undefined;
    return typeof low !== "string" && kindOf(this.typing(), low) === "ref"
      ? this.ctx.tables().typing.lower(this.typing().rec(low as RefType).to)
      : low;
  }

  // What a place holds in this instance, type parameters taken as what they stand for, with the
  // brands and patterns its reads through a bound lose. One a check narrowed gives the member it
  // is read as.
  private keptIn(this: Mut<this>, given: Ref<Expr>): Type | undefined {
    const e = bareOf(given);
    const known = this.ctx.held().types.get(given);
    if (known === undefined || !this.throughParam(e)) return known;
    const read = this.keptThrough(known);
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "get"
    ) {
      const of = this.keptIn(e.callee.object);
      if (of === undefined) return read;
      const holder = this.holderIn(of);
      if (typeof holder === "string") return read;
      const r = recOf(this.typing(), holder);
      if (r?.kind !== "map") return read;
      const part = this.ctx.tables().typing.unionType([r.value, "null"]);
      const own = this.keptThrough(part);
      const low = this.ctx.tables().typing.lower(read);
      if (
        this.ctx.tables().typing.lower(own) === low ||
        membersOf(this.ctx.tables().typing, read).includes("null")
      )
        return own;
      const members = membersOf(this.ctx.tables().typing, own).filter(
        (m) => m !== "null",
      );
      for (const m of members)
        if (this.ctx.tables().typing.lower(m) === low) return m;
      return members.length === 1 ? members[0]! : own;
    }
    if (
      (e.kind !== "member" && e.kind !== "index") ||
      this.ctx.held().calls.has(e)
    )
      return read;
    const of = this.keptIn(e.object);
    if (of === undefined) return read;
    const holder = this.holderIn(of);
    if (typeof holder === "string") return read;
    const r = recOf(this.typing(), holder);
    const part =
      e.kind === "member"
        ? this.typing().field(holder, e.name)?.type
        : r?.kind === "array" || r?.kind === "fixed"
          ? r.element
          : undefined;
    if (part === undefined) return read;
    const own = this.keptThrough(part);
    const low = this.ctx.tables().typing.lower(read);
    if (
      this.ctx.tables().typing.lower(own) === low ||
      membersOf(this.ctx.tables().typing, read).includes("null")
    )
      return own;
    const members = membersOf(this.ctx.tables().typing, own).filter(
      (m) => m !== "null",
    );
    for (const m of members)
      if (this.ctx.tables().typing.lower(m) === low) return m;
    return members.length === 1 ? members[0]! : own;
  }

  // Whether a place is below a type parameter whose argument keeps something apart from what the
  // parameter reads there, or has its type. Any other place is read as what it holds.
  private throughParam(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = bareOf(given);
    const t = this.ctx.held().types.get(e);
    const r = recOf(this.typing(), t);
    if (
      this.ctx
        .tables()
        .typing.keepsApart(r?.kind === "ref" ? r.to : (t ?? "void"))
    )
      return true;
    if (e.kind === "member" || e.kind === "index")
      return this.throughParam(e.object);
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "get" &&
      this.throughParam(e.callee.object)
    ) {
      const of = this.keptIn(e.callee.object);
      if (of !== undefined) {
        const raw = this.keptThrough(of);
        const kept = this.typing().unfold(raw);
        if (
          typeof kept !== "string" &&
          recOf(this.typing(), kept)?.kind === "map"
        )
          return true;
      }
    }
    return false;
  }

  // A type lowered through a reference to it, its brands and patterns kept.
  private keptThrough(this: Mut<this>, t: Type): Type {
    const kept = this.ctx.tables().typing.lowerKeepingBrands(t, true);
    return isRefType(this.typing(), kept)
      ? this.ctx
          .tables()
          .typing.lowerKeepingBrands(this.typing().rec(kept).to, true)
      : kept;
  }

  // The object, array or class whose parts a place of type `t` holds.
  private holderIn(this: Mut<this>, t: Type): Type {
    const kept = this.keptThrough(t);
    return this.typing().unfold(
      this.typing().unbranded(this.typing().unfold(kept)),
    );
  }

  // Whether mutably borrowing `e` as `target` only exposes object fields whose held types are not
  // refined/branded differently from `target`'s fields. Whole-object brands are never stripped.
  private partialObjectBorrowSafe(
    this: Mut<this>,
    e: Ref<Expr>,
    target: Type,
  ): boolean {
    if (!this.throughParam(e)) return false;
    const rawTarget = recOf(this.typing(), target);
    let fields: Field[] | undefined = undefined;
    if (rawTarget?.kind === "object") {
      fields = rawTarget.fields.slice();
    } else if (rawTarget?.kind === "param") {
      if (rawTarget.fields.length > 0) {
        fields = rawTarget.fields.slice();
      } else if (rawTarget.bound !== undefined) {
        const br = recOf(this.typing(), rawTarget.bound);
        if (br?.kind === "object") fields = br.fields.slice();
      }
    }
    if (fields === undefined) return false;
    const own = this.keptOrRead(e);
    const raw = this.keptThrough(own);
    const holder = this.typing().unfold(raw);
    if (typeof holder === "string") return false;
    const hr = recOf(this.typing(), holder);
    if (hr?.kind !== "object" && hr?.kind !== "class") return false;
    for (const f of fields) {
      const held = this.typing().field(holder, f.name);
      if (held === undefined) return false;
      if (this.ctx.tables().typing.heldApart(held.type, f.type)) return false;
    }
    return true;
  }

  // What a place is read as, or what it holds where that is kept apart from it.
  keptOrRead(this: Mut<this>, e: Ref<Expr>): Type {
    const read = this.ctx.held().types.get(e)!;
    if (!this.throughParam(e)) return read;
    const own = this.keptIn(e);
    return own !== undefined && this.ctx.tables().typing.heldApart(own, read)
      ? own
      : read;
  }

  // A function's instance reads its argument's fields as its parameter's type gives them. What is
  // written below such a field, or by what it is lent to, must be what the argument holds there.
  /** @throws {CompileError} */
  private changedAsHeld(
    this: Mut<this>,
    target: Ref<Expr>,
    action: string,
  ): void {
    if (PUTS_NOTHING.includes(action)) return;
    const read = this.ctx.held().types.get(target);
    if (read === undefined || !this.throughParam(target)) return;
    const own = this.keptOrRead(target);
    if (own === read) return;
    if (
      action === "mutably borrow the elements of" ||
      action === "call 'get' on" ||
      action === "update"
    ) {
      const raw = this.keptThrough(own);
      const kept = this.typing().unfold(raw);
      const kr =
        typeof kept === "string" ? undefined : recOf(this.typing(), kept);
      if (action === "mutably borrow the elements of" && kr?.kind === "array")
        return;
      if (
        (action === "call 'get' on" || action === "update") &&
        kr?.kind === "map"
      )
        return;
    }
    const seen = this.keptThrough(read);
    throw catalogued(
      "E0101",
      "expr.changeHeldAs",
      [
        action,
        this.receivers().placeText(target),
        this.typing().show(own),
        this.typing().show(seen),
      ],
      target.start,
      target.end,
    );
  }

  // What a type parameter stands for may leave out an optional field of its bound, which then has no
  // place to change. Code a check keeps from running where it is left out changes nothing.
  /** @throws {CompileError} */
  private changesLeftOut(
    this: Mut<this>,
    target: Ref<Expr>,
    part: Ref<Expr>,
    action: string,
    setter: boolean,
  ): void {
    const at = bareOf(part);
    if (at.kind !== "member" && at.kind !== "index") return;
    const holder = bareOf(partOf(at));
    if (at.kind === "member" && !setter && !this.ctx.held().calls.has(at))
      for (const h of this.heldWhere(holder) ?? [])
        for (const m of this.present(h)) {
          const kind = kindOf(this.typing(), m);
          if (
            (kind !== "object" && kind !== "class") ||
            this.typing().field(m as ObjectType | ClassType, at.name) !==
              undefined ||
            this.neverHeld(target)
          )
            continue;
          let refused = catalogued(
            "E0101",
            "expr.changeLeftOut",
            [
              action,
              this.receivers().placeText(target),
              this.receivers().placeText(holder),
              this.typing().show(m),
              at.name,
            ],
            target.start,
            target.end,
          );
          refused.notes = this.ctx.askedFor();
          throw refused;
        }
    this.changesLeftOut(target, holder, action, false);
  }

  // The first member of a union that isn't a number, `null` before any other.
  private notNumber(this: Mut<this>, t: Type): Type | undefined {
    if (kindOf(this.typing(), t) !== "union") return undefined;
    const union = this.typing().rec(t as UnionType);
    if (union.unknown === true) return undefined;
    if (union.members.includes("null")) return "null";
    return union.members.find((m) => !this.numbersOnly(m));
  }

  // Whether every value of a type is a number: a type parameter's are those of its bound.
  private numbersOnly(this: Mut<this>, t: Type): boolean {
    const stands = this.ctx.tables().typing.lower(t);
    const r = recOf(this.typing(), stands);
    if (r?.kind === "param" && r.concrete !== undefined)
      return this.numbersOnly(r.concrete);
    if (r?.kind === "union") {
      const members = [...r.members];
      return members.every((m) => this.numbersOnly(m));
    }
    return r?.kind === "literal"
      ? typeof r.value !== "string" && typeof r.value !== "boolean"
      : isNumeric(this.ctx.tables().typing.unbranded(stands));
  }

  // `e as written`: a conversion between numbers or into and out of a brand, or a widening.
  /** @throws {CompileError} */
  converted(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    written: Type,
  ): Type {
    // A function type or a `Promise<T>` makes the value a stored one, as a declared variable's does.
    // An empty object literal cast to a dictionary makes an empty dictionary of that type.
    const to = this.ctx.tables().typing.stored(written);
    const emptyDict =
      (e.expr.kind === "object" && e.expr.props.length === 0) ||
      this.ctx.view().dictAs.has(e);
    const dict = emptyDict
      ? this.expecting().literalDict(this.typing().unbranded(to))
      : undefined;
    if (dict !== undefined) {
      this.ctx.tables().dictAs.addId(e.id);
      this.ctx.expect(e.expr, dict);
    } else if (
      to !== written ||
      chooses(e.expr) ||
      (e.expr.kind === "call" &&
        e.expr.callee.kind === "member" &&
        e.expr.callee.name === "keys" &&
        e.expr.callee.object.kind === "ident" &&
        e.expr.callee.object.name === "Object" &&
        isArray(this.typing(), to))
    )
      this.ctx.expect(e.expr, to);
    const base = this.typing().unbranded(to);
    const numbers = isNumeric(base)
      ? [base]
      : membersOf(this.typing(), to).filter((m) => isNumeric(m));
    if (numbers.length === 1)
      this.expecting().choicesCast(e.expr, numbers[0]! as Numeric);
    const from = this.ctx.operand(e.expr);
    if (this.typing().isPoison(from)) return to;
    // A conversion the compiler wrote for a function taking a number checks nothing at run time:
    // a union that can be absent, or anything but a number, is refused here rather than failing as
    // the program runs.
    const other = this.ctx.tables().numericAs.has(e)
      ? this.notNumber(from)
      : undefined;
    if (other !== undefined) {
      throw catalogued(
        "E0101",
        other === "null" ? "expr.numberMaybeNull" : "expr.numberMaybeOther",
        [this.typing().show(from)],
        e.expr.start,
        e.expr.end,
      );
    }
    // A raw pointer converts to another, or to and from an address, only inside `unsafe`.
    const toPointer =
      typeof to !== "string" && this.typing().kindOf(to) === "pointer";
    const fromPointer =
      typeof from !== "string" && this.typing().kindOf(from) === "pointer";
    if (toPointer || fromPointer) {
      this.expecting().needsUnsafe("'as' with a raw pointer", {
        start: e.start,
        end: e.end,
      });
      if (!(
        (toPointer && (fromPointer || isInteger(from))) ||
        (to === "usize" && fromPointer)
      )) {
        throw catalogued(
          "E1006",
          "expr.pointerAs",
          [this.typing().show(toPointer ? from : to)],
          e.start,
          e.end,
        );
      }
      return to;
    }
    // A reference widened or narrowed to what it points to would be a copy nobody wrote.
    const read = this.ctx.held().types.get(e.expr) ?? from;
    const lowFrom =
      isRefType(this.typing(), from) || isRefType(this.typing(), read)
        ? this.ctx.tables().typing.lower(from)
        : undefined;
    if (
      lowFrom !== undefined &&
      !this.typing().isCopy(lowFrom) &&
      !isRefType(this.typing(), to) &&
      this.typing().optionRef(to) === undefined
    )
      throw withFixes(
        catalogued(
          "E0202",
          "expr.asBorrowed",
          [this.typing().show(read)],
          e.start,
          e.end,
        ),
        this.cloneExprFix(e.expr, lowFrom),
      );
    if (this.skipsRefinement(from, to)) {
      const one = this.refinementIn(to);
      if (one !== undefined)
        throw catalogued(
          "E0111",
          "expr.asOneRefinement",
          [
            this.typing().show(from),
            this.typing().show(to),
            membersOf(this.typing(), to).includes("null")
              ? `x === null ? null : x as ${this.typing().show(one)}`
              : `x as ${this.typing().show(one)}`,
          ],
          e.start,
          e.end,
        );
      throw catalogued(
        "E0111",
        this.ctx.tables().typing.fits(to, from)
          ? "expr.asNarrow"
          : "expr.asNeither",
        [this.typing().show(from), this.typing().show(to)],
        e.start,
        e.end,
      );
    }
    const number = this.numberLeftOver(from, to);
    if (number !== undefined)
      throw catalogued(
        "E0111",
        "expr.asNumberIn",
        [
          this.typing().show(number),
          this.typing().show(from),
          this.typing().show(to),
        ],
        e.start,
        e.end,
      );
    // A brand is made and taken apart with 'as', between its base and what converts to it.
    const fb = this.typing().unbranded(from);
    const tb = this.typing().unbranded(to);
    if (fb !== from || tb !== to) {
      // A refinement checks a literal while compiling, and any other value as the program runs.
      const refined = recOf(this.typing(), to);
      if (
        refined?.kind === "brand" &&
        refined.refine !== undefined &&
        from !== to &&
        !this.choosesHeld(e.expr, to)
      ) {
        if (!this.refinedLiteral(e.expr, to)) {
          let instance = this.ctx.instance();
          if (instance.refinedAs === undefined)
            instance.refinedAs = new NodeSet<Expr>();
          instance.refinedAs?.addId(e.id);
        }
      }
      if (tb !== to && this.ctx.adapt(e.expr, tb)) return to;
      if (isNumeric(fb) && isNumeric(tb)) return to;
      if (fb === tb || this.ctx.tables().typing.fits(fb, tb)) {
        if (from !== tb) this.ctx.coerce(e.expr, from, tb, "");
        return to;
      }
      if (this.narrowsFromUnion(e.expr, from, to)) return to;
      throw catalogued(
        "E0111",
        "expr.asCantConvert",
        [this.typing().show(from), this.typing().show(to)],
        e.start,
        e.end,
      );
    }
    // A bigint becomes a number with 'as', truncated to an integer type's bits as
    // 'BigInt.asIntN' does; a number becomes a bigint only through 'BigInt(x)'.
    if (to === "bigint" && from !== "bigint")
      throw catalogued(
        "E0111",
        "expr.asBigint",
        [this.typing().show(from)],
        e.start,
        e.end,
      );
    if (from === "bigint" && (isNumeric(to) || to === "bigint")) return to;
    // Between other types, 'as' widens, or narrows a union by checking its tag at run time.
    if (!isNumeric(to) || !isNumeric(from)) {
      if (
        this.ctx.tables().numericAs.has(e) &&
        to === "f64" &&
        this.numbersOnly(from)
      )
        return to;
      if (
        !(from === "boolean" && isInteger(to)) &&
        (this.ctx.tables().typing.fits(from, to) ||
          this.ctx.tables().typing.fits(from, written))
      ) {
        this.ctx.coerce(e.expr, from, to, "");
        return to;
      }
      if (this.narrowsFromUnion(e.expr, from, to)) return to;
      if (this.ctx.tables().typing.fits(to, from))
        throw catalogued(
          "E0111",
          "expr.asNarrow",
          [this.typing().show(from), this.typing().show(to)],
          e.start,
          e.end,
        );
      if (!(from === "boolean" && isInteger(to)))
        throw catalogued(
          "E0111",
          "expr.asNeither",
          [this.typing().show(from), this.typing().show(to)],
          e.start,
          e.end,
        );
    }
    return to;
  }

  // Whether `e` is a literal, which is checked against the refinement `to` while compiling.
  /** @throws {CompileError} */
  refinedLiteral(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    const r = this.typing().rec(to as BrandType);
    const signed = e.kind === "unary" && (e.op === "-" || e.op === "+");
    const negated = e.kind === "unary" && e.op === "-";
    const of: Ref<Expr> =
      e.kind === "unary" && (e.op === "-" || e.op === "+") ? e.operand : e;
    let value: bigint | f64 | string;
    if (of.kind === "int") value = negated ? -of.value : of.value;
    else if (of.kind === "float") value = negated ? -of.value : of.value;
    else if (of.kind === "string" && !signed) value = of.value;
    else return false;
    if (!refinementHolds(r.refine!, value)) {
      const shown =
        typeof value === "string"
          ? JSON.stringify(value)
          : typeof value === "bigint"
            ? value.toString()
            : String(value);
      throw catalogued(
        "E0101",
        "expr.refinementLiteral",
        [shown, refinementWants(r.refine!, r.base), this.typing().show(to)],
        e.start,
        e.end,
      );
    }
    return true;
  }

  // A number the union `from` may hold that a cast to `to` neither keeps nor can convert: `to` has
  // several number types to choose from, or it is a bigint, which only a plain number is made from.
  private numberLeftOver(
    this: Mut<this>,
    from: Type,
    to: Type,
  ): Type | undefined {
    const typing: Mut<Typing> = this.ctx.tables().typing;
    const target = recOf(typing, to);
    if (
      target?.kind === "brand"
        ? target.refine !== undefined
        : target?.kind !== "union"
    )
      return undefined;
    const into = typing.lower(to);
    const numbers = membersOf(typing, into).filter((m) => isNumeric(m));
    if (numbers.length === 0) return undefined;
    const held = typing.lower(from);
    if (kindOf(typing, held) !== "union") return undefined;
    return membersOf(typing, held).find(
      (m) =>
        typing.castsTo(m, numbers[0]!) &&
        !typing.fits(m, into) &&
        (numbers.length > 1 || typing.unfold(m) === "bigint"),
    );
  }

  // Whether `as` narrows a union to members it holds, which a check of its tag tells apart, or
  // converts every member to a number. A refinement checks the member it is of, converting none.
  /** @throws {CompileError} */
  private narrowsFromUnion(
    this: Mut<this>,
    e: Ref<Expr>,
    from: Type,
    to: Type,
  ): boolean {
    const fr = recOf(this.typing(), from);
    if (fr === undefined || fr.kind !== "union") return false;
    const froms = fr.members.slice();
    const brand = recOf(this.typing(), to);
    const base = this.typing().unbranded(to);
    if (
      !(brand?.kind === "brand" && brand.refine !== undefined) &&
      froms.every((m) => this.typing().castsTo(m, base))
    )
      return true;
    const targets = membersOf(this.typing(), to);
    if (targets.length === 0) return false;
    for (const t of targets) {
      let held = false;
      for (const m of froms) {
        if (
          m === t ||
          this.typing().unfold(m) === t ||
          this.ctx.tables().typing.sameLowered(m, t)
        )
          held = true;
        else {
          const unfolded = this.typing().unfold(m);
          if (this.ctx.tables().typing.sameLowered(unfolded, t)) held = true;
        }
        if (held) break;
      }
      if (!held) return false;
    }
    // A member that is none of the targets is converted to the one it fits.
    if (kindOf(this.typing(), to) === "union")
      for (const m of froms) {
        const typing: Mut<Typing> = this.ctx.tables().typing;
        const own = typing.unfold(m);
        if (targets.some((t) => t === own || typing.sameLowered(own, t)))
          continue;
        const into = typing.membersFor(m, to as UnionType);
        if (into.length > 1) throw fitsSeveral(typing, m, to, into, e);
      }
    return true;
  }

  // Whether `as` would take a value for a refinement or a pattern it may not hold to. A cast to
  // one refinement is checked as the program runs; any other checks a union's tag at most, which
  // two members told apart only by what they hold to share.
  private skipsRefinement(this: Mut<this>, from: Type, to: Type): boolean {
    const typing: Mut<Typing> = this.ctx.tables().typing;
    if (!typing.holdsBrand(to) && !typing.holdsPattern(to)) return false;
    const into = typing.lowerKeepingBrands(to, true);
    if (kindOf(typing, into) === "brand") return false;
    let refined: Type[] = [];
    for (const t of membersOf(typing, into))
      if (
        typing.holdsPattern(t) ||
        typing.holdsPart(
          t,
          (u) => {
            const r = recOf(typing, u);
            return r?.kind === "brand" && r.refine !== undefined;
          },
          true,
        )
      )
        refined.push(typing.lower(typing.unfold(t)));
    if (refined.length === 0) return false;
    const converts =
      isNumeric(typing.unbranded(into)) || refined.some((t) => isNumeric(t));
    const whole = typing.lowerKeepingBrands(from, true);
    for (const m of membersOf(typing, whole)) {
      const low = typing.lower(typing.unfold(m));
      const stored =
        kindOf(typing, low) === "literal"
          ? typing.baseOf(low as LiteralType)
          : low;
      if (
        (refined.includes(stored) || (converts && isNumeric(stored))) &&
        !typing.fits(m, into)
      )
        return true;
    }
    return false;
  }

  // The first refinement a union names, which a cast to it alone would check.
  private refinementIn(to: Type): Type | undefined {
    return membersOf(this.typing(), to).find((m) => {
      const r = recOf(this.typing(), m);
      return r?.kind === "brand" && r.refine !== undefined;
    });
  }

  // Whether a value is written `as const`, as checking has it so far.
  private writtenConst(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? constAssertion(now) : constAssertion(given);
  }

  // A checked value of `type`, loaded from where it points when it is a reference.
  loaded(this: Mut<this>, e: Ref<Expr>, type: Type): Type {
    const r = recOf(this.typing(), type);
    if (r?.kind !== "ref") return type;
    this.ctx.coercions().set(e, r.to);
    return r.to;
  }

  // `loaded` of a value kept past the read, which one that is only moved can't be copied for. One
  // holding a `Cell` may still be read where it lives, so codegen refuses its copies.
  /** @throws {CompileError} */
  copiedOut(this: Mut<this>, e: Ref<Expr>, type: Type): Type {
    const r = recOf(this.typing(), type);
    if (
      r?.kind === "ref" &&
      this.ctx.tables().typing.holdsMoveOnly(r.to) &&
      !this.ctx.tables().typing.changesApart(r.to)
    )
      throw catalogued("E0202", "expr.moveOutOfReference", [], e.start, e.end);
    return this.loaded(e, type);
  }

  // An operand of an enum, a union of integer literals, works as an i64 too.
  widen(this: Mut<this>, e: Ref<Expr>, type: Type): Type {
    // A pattern's value is a string, as is a union of patterns and string literals.
    if (
      this.ctx.tables().typing.holdsPattern(type) &&
      this.ctx.tables().typing.lower(type) === "string"
    ) {
      this.ctx.coercions().set(e, "string");
      return "string";
    }
    // The one base type every member is a literal of, if there is one.
    let base: Type | undefined = undefined;
    let first = true;
    for (const t of membersOf(this.typing(), type)) {
      const l = recOf(this.typing(), t);
      const b =
        l?.kind === "literal"
          ? this.typing().baseOf(t as LiteralType)
          : undefined;
      if (first) base = b;
      else if (b !== base) base = undefined;
      if (!first && base === undefined) break;
      first = false;
    }
    // A string literal keeps its type, so comparing two different ones is caught.
    if (base === undefined || base === "string") return type;
    this.ctx.coercions().set(e, base);
    return base;
  }
}

// std's weak collections and FinalizationRegistry keep a Dyn of a hook holding a Weak to their
// table in a process-wide registry; a hook is made, run and dropped only on the thread its table
// and keys belong to.
function weakHook(typing: Ref<Typing>, held: Type, e: Ref<Expr>): boolean {
  if (e.start < STD_BASE || typeof held === "string") return false;
  const r = typing.rec(held);
  if (r.kind !== "class") return false;
  const name = r.generic?.name ?? r.name;
  return name === "__WeakTableHook" || name === "__FinalizationHook";
}
