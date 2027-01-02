import { rustClassOf } from "./rust.fsh";
import { soaElementClass } from "./soa.fsh";
import {
  copyFor,
  inheritedId,
  selfTyped,
  shownName,
  wholeOf,
} from "./classes.fsh";
import { same as sameType, unsatisfied } from "./interfaces.fsh";
import { catalogued, CompileError, withFixes, type Fix } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type { Expr, MatchArm, Pattern, Span, Stmt, TypeNode } from "./parser.fsh";
import { bindings, made, missing } from "./match.fsh";
import { fields } from "./resolve.fsh";
import {
  EMBEDDED,
  TypeMap,
  type FunctionRecord,
  type ParamType,
  isFloat,
  isInteger,
  isNumeric,
  redundantBang,
  range,
  type InterfaceType,
  type Method,
  type Typing,
} from "./typing.fsh";
import type {
  Access,
  LiteralType,
  VariantType,
  UnionType,
  ClassType,
  Type,
} from "./typing.fsh";
import { reverseMapping, type EnumInfo } from "./enums.fsh";
import { unsupported } from "./unsupported.fsh";
import { STD_BASE } from "./std.fsh";
import {
  type Arenas,
  bodyOf,
  type BodyId,
  type ClassId,
  type LocalId,
  type Local,
  type Body,
  type ClassInfo,
  type GetterChange,
  type InstanceId,
} from "./arenas.fsh";
import { armReturns, patternNames } from "./flow.fsh";
import { typeofTest } from "./narrow.fsh";
import { declareAs, intoMember } from "./unions.fsh";
import { nextId, NodeSet, walk } from "./nodes.fsh";
import { stdModuleAt, writtenSpan } from "./program.fsh";
import { declaredIn as declaredInBlock, wrapped } from "./places.fsh";
import { cloneExpr, cloneTypeNode } from "./rebuild.fsh";
import {
  type Call,
  type Context,
  boundFunction,
  chainedNow,
  cloneRefused,
  cloneTypeNodes,
  collectionMember,
  genericIn,
  renumbered,
  declaredIn,
  declaresMember,
  identName,
  indexText,
  isArray,
  isClassType,
  isFixed,
  isInterface,
  isRefType,
  joinedScope,
  kindOf,
  literalText,
  recOf,
  restSuffix,
  unnarrowed,
  valueParam,
  writtenEmpty,
  rootName,
} from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Calls } from "./calls.fsh";

// The methods giving a copy of an element, and those giving a new collection of copies of them.
const COPYING_ONE = new Set([
  "at",
  "find",
  "findLast",
  "first",
  "get",
  "getOrSet",
  "last",
  "peek",
]);
const COPYING_ALL = new Set([
  "concat",
  "entries",
  "filter",
  "flat",
  "keys",
  "slice",
  "toArray",
  "toReversed",
  "toSorted",
  "toSpliced",
  "values",
  "with",
]);

// Std's collections whose methods give copies of what they hold; its other classes, as a query's
// `Statement`, give values of their own.
const HOLDERS = new Set([
  "Cache",
  "ConcurrentMap",
  "Deque",
  "LWWMap",
  "LiveEnv",
  "PersistentList",
  "PersistentMap",
  "PriorityQueue",
  "SortedMap",
  "SortedSet",
  "WeakMap",
]);

// Whether `copied` names a lookup, as `at()`, `[key]` or `[...]`, rather than an operator.
export function isLookup(through: string): boolean {
  return through.endsWith("()") || through.startsWith("[");
}

// Whether `copied` names a property's getter, as `get x`, or `set x` when it has a setter too.
export function isGetter(through: string): boolean {
  return through.startsWith("get ") || through.startsWith("set ");
}

// The property such a getter is for, and whether it has a setter.
export function getterOf(through: string): { name: string; settable: boolean } {
  return {
    name: shownName(through.slice(4)),
    settable: through.startsWith("set "),
  };
}

// Members reached through a value: enum variants, copies and clones, receivers and the classes
// they belong to, trait calls, optional members, statics, embedded bases, and who may see what.
export class Receivers<C extends Context> {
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

  calls(this: Mut<this>): Calls<C> {
    return new Calls(this.ctx);
  }

  // A call through a generic function type, in a body checked before it knows the function: its
  // type parameters are inferred from the arguments, or written, and its signature resolved
  // with them.
  /** @throws {CompileError} */
  familyCall(
    this: Mut<this>,
    e: Ref<Call>,
    type: Pick<FunctionRecord, "generic">,
    name: string,
  ): { type: Type; throws: Type | undefined; what: string } {
    const generic = type.generic!;
    const names = generic.names;
    const written = generic.node;
    const scope = generic.scope;
    if (e.args.length !== written.params.length)
      throw catalogued(
        "E0501",
        written.params.length === 1
          ? "expr.expectedOneArg"
          : "expr.expectedArgs",
        [`${written.params.length}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    let argTypes: Type[] = [];
    for (const a of e.args) argTypes.push(this.ctx.value(a));
    let bindings = new Map<string, Type>();
    if (e.typeArgs.length > 0) {
      const least = written.typeParams.filter(
        (p) => p.default === undefined,
      ).length;
      if (e.typeArgs.length < least || e.typeArgs.length > names.length) {
        const expected =
          least === names.length ? `${least}` : `${least}-${names.length}`;
        throw catalogued(
          "E0106",
          expected === "1"
            ? "expr.expectedOneTypeArg"
            : "expr.expectedTypeArgs",
          [expected, `${e.typeArgs.length}`],
          e.start,
          e.end,
        );
      }
      for (let i: usize = 0; i < e.typeArgs.length; i++)
        bindings.set(names[i]!, this.ctx.resolveType(e.typeArgs[i]!));
    } else {
      let i: usize = 0;
      for (const p of written.params) {
        if (p.type !== undefined)
          this.ctx.inferArgs(
            p.type,
            argTypes[i]!,
            new Set(names.slice()),
            bindings,
            { start: e.args[i]!.start, end: e.args[i]!.end },
          );
        i++;
      }
    }
    // A parameter neither written nor inferred takes its default, seeing those before it.
    for (let i: usize = 0; i < names.length; i++) {
      const d: Ref<TypeNode | undefined> = written.typeParams[i]!.default;
      if (!bindings.has(names[i]!) && d !== undefined)
        bindings.set(
          names[i]!,
          this.ctx.resolveWith(cloneTypeNode(d), joinedScope(scope, bindings)),
        );
    }
    for (let i: usize = 0; i < names.length; i++) {
      const n = names[i]!;
      const bound = bindings.get(n);
      if (bound === undefined)
        throw catalogued(
          "E0104",
          "expr.inferTypeArg",
          [n, name, (e.callee as { name?: string }).name ?? "f"],
          e.start,
          e.end,
        );
      const constraint =
        written.typeParams[i]!.constraint !== undefined
          ? cloneTypeNode(written.typeParams[i]!.constraint!)
          : undefined;
      if (constraint !== undefined) {
        const limit = this.ctx.resolveWith(
          constraint,
          joinedScope(scope, bindings),
        );
        const reason =
          typeof limit !== "string" &&
          this.typing().kindOf(limit) === "interface"
            ? unsatisfied(bound, limit as InterfaceType, this.ctx.members(), {
                start: e.start,
                end: e.end,
              })
            : this.ctx.tables().typing.fits(bound, limit)
              ? undefined
              : `'${this.typing().show(bound)}' is not a '${this.typing().show(limit)}'`;
        if (reason !== undefined)
          throw catalogued(
            "E0107",
            "expr.constraint",
            [
              this.typing().show(bound),
              this.typing().show(limit),
              n,
              name,
              reason,
            ],
            e.start,
            e.end,
          );
      }
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      const declared = this.ctx.resolveWith(
        written.params[i]!.type!,
        joinedScope(scope, bindings),
      );
      // An optional parameter is an Option, as a call may leave it empty.
      const want = written.params[i]!.optional
        ? this.ctx.tables().typing.unionType([declared, "null"])
        : declared;
      this.ctx.coerceAs(
        e.args[i]!,
        argTypes[i]!,
        want,
        "expr.argumentNotAssignable",
        [],
      );
    }
    // A function it gives back is a stored callable, as one a declared function returns is.
    const given = this.ctx.resolveWith(
      written.returns,
      joinedScope(scope, bindings),
    );
    const returns =
      kindOf(this.typing(), given) === "function"
        ? this.ctx.tables().typing.stored(given)
        : given;
    let throws =
      written.throws !== undefined
        ? this.ctx.resolveWith(written.throws, joinedScope(scope, bindings))
        : undefined;
    if (throws !== undefined) throws = this.ctx.tables().typing.stored(throws);
    if (throws !== undefined && this.typing().isNever(throws))
      throws = undefined;
    return { type: returns, throws, what: name };
  }

  // Whether a place is read through a Dyn, or a runtime-computed property, anywhere along its
  // path: such a read gives a copy, which a change would be lost in.
  readCopy(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.readCopyNow(now) : this.readCopyNow(given);
  }

  private readCopyNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (this.ctx.view().computed.has(e)) return true;
    if (e.kind === "member" || e.kind === "index")
      return this.readCopyNow(e.object);
    if (e.kind === "nonNull") return this.readCopyNow(e.expr);
    return false;
  }

  // Whether an expression is an index into an array, a place inside it.
  element(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.elementNow(now) : this.elementNow(given);
  }

  private elementNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    const object = this.ctx.held().types.get(e.object);
    if (object === undefined) return false;
    const held = isRefType(this.typing(), object)
      ? this.typing().rec(object).to
      : object;
    return isArray(this.typing(), held) || isFixed(this.typing(), held);
  }

  // A string read where a string's property or method is used: a literal becomes its string,
  // and a reference is read through. In an optional chain the chain reads the Option, and what
  // it holds, a string literal or a union of them, is read as a string.
  /** @throws {CompileError} */
  text(this: Mut<this>, object: Ref<Expr>, type: Type, chained: boolean): void {
    const held = this.ctx.held().types.get(object);
    if (held !== undefined && isRefType(this.typing(), held))
      this.ctx.coercions().set(object, "string");
    else if (type === "string") return;
    else if (chained && held !== undefined && this.typing().isOption(held))
      this.ctx.coercions().set(object, "string");
    else this.ctx.coerce(object, type, "string", "");
  }

  // A member of a data-carrying enum: a variant, read on its own only when it holds nothing.
  // A generic enum's type arguments come from those written, then from the payload, then from
  // the type expected where the value goes.
  /** @throws {CompileError} */
  variant(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    named: Ref<EnumInfo>,
    alone: boolean,
    given: Type[] = [],
    typeArgs: TypeNode[] = [],
  ): VariantType {
    const enumName = named.data!.name;
    const params = named.data!.params.slice();
    let payload: TypeNode[] = [];
    let member = false;
    let names: string[] = [];
    for (const m of named.data!.members) {
      names.push(m.name);
      if (member || m.name !== e.name) continue;
      member = true;
      if (m.payload !== undefined) payload = cloneTypeNodes(m.payload);
    }
    if (!member)
      throw catalogued(
        "E0502",
        "expr.noEnumMember",
        [e.name, enumName, didYouMean(e.name, names)],
        e.start,
        e.end,
      );
    if (typeArgs.length > 0 && typeArgs.length !== params.length) {
      const n = params.length;
      throw catalogued(
        "E0707",
        n === 1 ? "expr.enumOneTypeArg" : "expr.enumTypeArgs",
        [enumName, `${n}`],
        e.start,
        e.end,
      );
    }
    let bindings = new Map<string, Type>();
    const expected =
      typeArgs.length > 0
        ? undefined
        : this.expectedVariant(e, named, given.slice());
    if (typeArgs.length > 0)
      for (let i: usize = 0; i < params.length; i++)
        bindings.set(params[i]!, this.ctx.resolveType(typeArgs[i]!));
    else if (expected !== undefined) {
      const args = this.typing().rec(expected).args.slice();
      for (let i: usize = 0; i < params.length; i++)
        bindings.set(params[i]!, args[i]!);
    } else {
      const unknown = new Set(params.slice());
      for (let i: usize = 0; i < payload.length && i < given.length; i++) {
        const widened = this.typing().widenLet(given[i]!);
        this.ctx.inferArgs(payload[i]!, widened, unknown, bindings, e);
      }
    }
    let missing: string | undefined = undefined;
    for (const p of params)
      if (missing === undefined && !bindings.has(p)) missing = p;
    if (missing !== undefined) {
      throw catalogued(
        "E0104",
        "expr.inferVariantTypeArg",
        [missing, enumName, e.name, params.join(", ")],
        e.start,
        e.end,
      );
    }
    let args: Type[] = [];
    for (const p of params) args.push(bindings.get(p)!);
    const instance = this.ctx.enumInstance(enumName, args, e);
    const found = instance.variants.get(e.name)!;
    if (alone && this.typing().rec(found).fields.length > 0)
      throw catalogued(
        "E0503",
        this.typing().rec(found).fields.length === 1
          ? "expr.variantHoldsValue"
          : "expr.variantHoldsValues",
        [this.typing().rec(found).name],
        e.start,
        e.end,
      );
    if (!alone && this.typing().rec(found).fields.length === 0)
      throw catalogued(
        "E0503",
        "expr.variantNotCalled",
        [this.typing().rec(found).name],
        e.start,
        e.end,
      );
    return found;
  }

  // The variant of this enum the type expected here holds: of the instances it names, one whose
  // fields the payload fits, if it is given, or else the first.
  /** @throws {CompileError} */
  expectedVariant(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    named: Ref<EnumInfo>,
    given: Type[] = [],
  ): VariantType | undefined {
    const want = this.ctx.exprsState.wanted.get(e);
    if (want === undefined) return undefined;
    const wr = recOf(this.typing(), want);
    const members: Type[] =
      wr !== undefined && wr.kind === "union" ? wr.members.slice() : [want];
    const enumName = named.data!.name;
    let candidates: VariantType[] = [];
    for (const t of members) {
      const m = recOf(this.typing(), t);
      if (m === undefined || m.kind !== "variant" || m.enum !== enumName)
        continue;
      const args = m.args.slice();
      const instance = this.ctx.enumInstance(enumName, args, e);
      const v = instance.variants.get(e.name);
      if (v !== undefined) candidates.push(v);
    }
    // A payload that fits exactly decides first; then a number takes a number type of its own
    // kind, an integer an integer type and a float a float type. With no payload given, the first
    // fits.
    for (const v of candidates) if (this.variantSuits(v, given, true)) return v;
    for (const v of candidates)
      if (this.variantSuits(v, given, false)) return v;
    return candidates.length > 0 ? candidates[0]! : undefined;
  }

  // Whether a payload of these types fits a variant's fields, exactly or by its kind of number.
  private variantSuits(
    this: Mut<this>,
    v: VariantType,
    given: Ref<Type[]>,
    exact: boolean,
  ): boolean {
    const fields = this.typing().rec(v).fields;
    for (let i: usize = 0; i < fields.length && i < given.length; i++) {
      const g = given[i]!;
      const f = fields[i]!.type;
      if (this.ctx.tables().typing.fits(g, f)) continue;
      if (exact || !isNumeric(g) || !isNumeric(f) || isFloat(g) !== isFloat(f))
        return false;
    }
    return true;
  }

  // Whether `x.clone()` is the compiler's copy: for any value whose class doesn't declare a
  // `clone` method of its own. A base's `clone` makes a base, so it doesn't count.
  /** @throws {CompileError} */
  copies(this: Mut<this>, t: Type): boolean {
    if (typeof t === "string") return true;
    const kind = this.typing().kindOf(t);
    if (kind === "literal" || kind === "pattern") return true;
    // A generator's frame may hold a view into what it iterates, which a copy would share.
    if (kind === "generator") return false;
    if (isClassType(this.typing(), t))
      return !this.expecting().cls(t).methods.has("clone");
    const r = this.typing().rec(t);
    const bound = recOf(
      this.typing(),
      r.kind === "param" ? r.bound : r.kind === "interface" ? t : undefined,
    );
    if (bound === undefined || bound.kind !== "interface") return true;
    for (const m of bound.methods) if (m.name === "clone") return false;
    return true;
  }

  // The compiler's copy of a value, or in an instance, the concrete class's own `clone()`.
  /** @throws {CompileError} */
  cloned(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: Type,
  ): { type: Type; what: string } {
    if (e.args.length > 0 || e.typeArgs.length > 0)
      throw catalogued("E0213", "expr.cloneArgs", [], e.start, e.end);
    const stored = this.ctx.tables().typing.lower(receiver);
    // A generator runs once, through its frame, so there is no second one to make.
    if (kindOf(this.typing(), stored) === "generator")
      throw catalogued("E0213", "expr.cloneGenerator", [], e.start, e.end);
    // A copy of a value holding references borrows what it does.
    if (this.typing().holdsRef(receiver))
      this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
    if (
      stored !== receiver &&
      isClassType(this.typing(), stored) &&
      this.expecting().cls(stored).methods.has("clone")
    ) {
      return {
        type: this.concreteMethod(e, callee, stored, receiver),
        what: "'clone'",
      };
    }
    this.clonable(receiver, { start: e.start, end: e.end });
    // A clone of what a recursive type's block holds is a value of its own.
    return { type: this.typing().unfold(receiver), what: "'clone'" };
  }

  // Refuses a value that can't be cloned, for `clone()` and for the array methods that give
  // clones of elements, named by `by`; `dyns` copies Dyns one by one, as those methods do.
  /** @throws {CompileError} */
  clonable(
    this: Mut<this>,
    type: Type,
    at: Ref<Span>,
    by?: string,
    dyns: boolean = by !== undefined,
  ): void {
    const stored = this.ctx.tables().typing.lower(type);
    const parts = this.typing().partsOf(stored);
    let permit = false;
    let dyn = false;
    let promised = false;
    for (const u of parts) {
      const r = recOf(this.typing(), u);
      if (r === undefined) continue;
      if (
        r.kind === "block" &&
        (r.which === "Semaphore" || r.which === "Permit")
      )
        permit = true;
      if (r.kind === "dyn") dyn = true;
      if (r.kind === "future" && r.name.startsWith("promise await"))
        promised = true;
    }
    if (permit) throw cloneRefused("expr.cloneSemaphore", [], at, by);
    let rust: ClassType | undefined = undefined;
    const behind = isRefType(this.typing(), stored)
      ? this.typing().rec(stored).to
      : stored;
    const reached = this.typing().partsOf(behind);
    for (const u of reached)
      if (
        rust === undefined &&
        rustClassOf(this.typing(), u) !== undefined &&
        isClassType(this.typing(), u)
      )
        rust = u;
    if (rust !== undefined) {
      const name = rustClassOf(this.ctx.tables().typing, rust)!.name;
      if (this.expecting().cls(rust).methods.has("clone"))
        throw cloneRefused("expr.cloneRustEach", [name], at, by);
      throw cloneRefused(
        rustClassOf(this.ctx.tables().typing, behind) !== undefined
          ? "expr.cloneRust"
          : "expr.cloneRustHolding",
        [name],
        at,
        by,
      );
    }
    // An instance with a disposer is copied only as its class says, or two would be disposed.
    let disposed: ClassType | undefined = undefined;
    for (const u of reached)
      if (
        disposed === undefined &&
        this.typing().disposable(u) &&
        isClassType(this.typing(), u)
      )
        disposed = u;
    if (disposed !== undefined) {
      const name = this.typing().rec(disposed).name;
      if (this.expecting().cls(disposed).methods.has("clone"))
        throw cloneRefused("expr.cloneDisposableEach", [name], at, by);
      throw cloneRefused(
        behind === disposed
          ? "expr.cloneDisposable"
          : "expr.cloneDisposableHolding",
        [name],
        at,
        by,
      );
    }
    // An array method's copy of a Dyn may panic, which unwinds as a Dyn's own copy does; only
    // `clone()` written on a value holding one asks for its Dyns to be cloned one by one.
    if (!dyns && kindOf(this.typing(), stored) !== "dyn" && dyn)
      throw cloneRefused("expr.cloneDyn", [], at, by);
    const inner = this.typing().holdsInterior(stored);
    if (inner !== undefined) {
      const which = this.typing().rec(inner).which;
      const an = /^[aeiou]/i.test(which);
      throw cloneRefused(
        inner === stored
          ? an
            ? "expr.cloneInteriorAn"
            : "expr.cloneInterior"
          : an
            ? "expr.cloneInteriorHoldingAn"
            : "expr.cloneInteriorHolding",
        [which],
        at,
        by,
      );
    }
    if (this.typing().holdsHandle(stored))
      throw cloneRefused("expr.cloneHandle", [], at, by);
    // Its value is given once, so a copy awaited after the first would find nothing to give.
    if (promised) throw cloneRefused("expr.clonePromise", [], at, by);
    // Two mutable references to one thing can't be.
    if (this.typing().holdsMut(type))
      throw cloneRefused("expr.cloneMut", [], at, by);
  }

  // The type of a member call's receiver, unless it is `super` or a class's name.
  /** @throws {CompileError} */
  receiverType(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): Type | undefined {
    if (
      callee.object.kind === "super" ||
      (callee.object.kind === "ident" &&
        this.ctx.lookup(callee.object.name, undefined) === undefined &&
        (this.ctx.classes().has(callee.object.name) ||
          this.ctx.definedClass(callee.object.name) !== undefined ||
          this.ctx.enums().has(callee.object.name)))
    )
      return undefined;
    if (callee.object.kind === "ident")
      this.ctx.exprsState.objects.add(callee.object.id);
    const type = this.linked(callee)
      ? this.unwrapped(callee.object, callee.optional)
      : this.ctx.value(callee.object);
    // A method called through a reference gets the pointer itself.
    const r = recOf(this.typing(), type);
    const plain =
      r !== undefined && r.kind === "ref" ? r.to : this.plainOf(type);
    return this.typing().unfold(plain);
  }

  // Whether a field read or method call is a link of an optional chain: written `?.`, or after
  // one in the same chain. Such a link reads what the Option holds, and gives an Option, empty
  // when the chain was.
  linked(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): boolean {
    return e.optional || this.chained(e.object);
  }

  // Whether an index is a link of an optional chain, as `linked` says of a member.
  linkedIndex(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
  ): boolean {
    return e.optional || this.chained(e.object);
  }

  // Whether a member call's link reads through an Option of a reference, which a link of a
  // builtin's call can't yet: it reads its receiver where the Option holds it.
  linkedRef(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): boolean {
    if (!this.linked(callee)) return false;
    const option = this.ctx.held().types.get(callee.object);
    if (option === undefined || !this.typing().isOption(option)) return false;
    const held = this.held(option as UnionType);
    return isRefType(this.typing(), held);
  }

  private chained(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? chainedNow(now) : chainedNow(given);
  }

  // What a link of an optional chain gives: an Option of what it reads.
  /** @throws {CompileError} */
  optional(this: Mut<this>, t: Type, at: Ref<Span>): Type {
    if (this.typing().holdsRef(t) && !isRefType(this.typing(), t))
      throw unsupported("unsupported.optionsHoldingReferences", at);
    return this.ctx.tables().typing.unionType([t, "null"]);
  }

  // The object a link reads, as what its Option holds.
  /** @throws {CompileError} */
  unwrapped(this: Mut<this>, object: Ref<Expr>, written: boolean): Type {
    const option = this.ctx.value(object);
    if (option === "never") return "never";
    if (!this.typing().isOption(option)) {
      if (written)
        throw catalogued(
          "E0108",
          "expr.optionalNeverEmpty",
          [this.typing().show(option)],
          object.start,
          object.end,
        );
      return option;
    }
    // A builtin's string or number is read out of a reference the Option holds, as of any other.
    const held = this.held(option);
    const to = isRefType(this.typing(), held)
      ? this.typing().rec(held).to
      : held;
    const low = this.ctx.tables().typing.lower(to);
    const inner = low === "string" || isNumeric(low) ? to : held;
    this.ctx.coercions().set(object, inner);
    return inner;
  }

  // A method of an interface, called while checking a generic body at its definition on a
  // value of a type parameter bounded by it, or of an interface a call returned. Each
  // instance resolves the call to its concrete type's method.
  /** @throws {CompileError} */
  traitCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: ParamType | InterfaceType,
  ): { type: Type; what: string } {
    const r = this.typing().rec(receiver);
    const shown = r.name;
    const stored = r.kind === "param" ? r.concrete : undefined;
    const trait = recOf(this.typing(), r.kind === "param" ? r.bound : receiver);
    let found: Method | undefined = undefined;
    if (trait !== undefined && trait.kind === "interface")
      for (const m of trait.methods)
        if (found === undefined && m.name === callee.name) found = { ...m };
    if (found === undefined) {
      const names = this.memberNames(receiver);
      throw catalogued(
        "E0502",
        "expr.noProperty",
        [shownName(callee.name), shown, didYouMean(callee.name, names)],
        callee.start,
        callee.end,
      );
    }
    this.omittableCall(e, callee, found, shown);
    const what = `'${callee.name}'`;
    // An instance whose type leaves an optional method out never calls it.
    const absent = found.omittable === true && this.lacks(stored, callee.name);
    if (absent) this.markAbsent(e);
    const concrete =
      !absent && stored !== undefined && isClassType(this.typing(), stored)
        ? stored
        : undefined;
    // A generic method's call infers its types, then in an instance runs the concrete method's.
    if (found.generic !== undefined) {
      const typed = this.familyCall(e, { generic: found.generic }, what);
      const throws = typed.throws;
      if (concrete !== undefined)
        return {
          type: this.concreteMethod(e, callee, concrete, typed.type, throws),
          what,
        };
      if (!absent && throws !== undefined) this.ctx.raise(e, throws, what);
      return { type: typed.type, what };
    }
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.noTypeArgsExpected", [], e.start, e.end);
    if (found.rest === true) {
      const packed = this.expecting().packRestOf(e, found.params.length);
      if (
        packed !== undefined &&
        packed.kind === "call" &&
        packed.callee.kind === "member"
      )
        return this.traitCall(packed, packed.callee, receiver);
    }
    const count = found.params.length;
    const least = found.least ?? count;
    if (e.args.length < count && e.args.length >= least) {
      const filled = this.expecting().fillNulls(e, count);
      if (
        filled !== undefined &&
        filled.kind === "call" &&
        filled.callee.kind === "member"
      )
        return this.traitCall(filled, filled.callee, receiver);
    }
    if (e.args.length !== count) {
      throw catalogued(
        "E0501",
        count === 1 ? "expr.expectedOneArg" : "expr.expectedArgs",
        [`${count}`, `${e.args.length}`],
        e.start,
        e.end,
      );
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      this.ctx.expect(e.args[i]!, found.params[i]!);
      const type = this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(
        e.args[i]!,
        type,
        found.params[i]!,
        "expr.argumentNotAssignable",
        [],
      );
    }
    // A reference an interface's method returns borrows from its receiver, as may the future a
    // `Promise<T>` describes, which in the definition is checked as one borrowing it.
    const returns = found.returns;
    const throws = found.throws;
    const promised = this.typing().promiseElement(returns);
    if (this.typing().holdsRef(returns) || promised !== undefined) {
      let lent: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args)
        if (this.expecting().lends(a)) lent.push(cloneExpr(a));
      this.expecting().borrowsAt(e, lent);
    }
    if (concrete !== undefined)
      return {
        type: this.concreteMethod(e, callee, concrete, returns, throws),
        what,
      };
    if (!absent && throws !== undefined && promised === undefined)
      this.ctx.raise(e, throws, what);
    return {
      type:
        promised !== undefined
          ? this.ctx.tables().typing.lentPromise(promised)
          : returns,
      what,
    };
  }

  // Notes that this instance never runs `e`, a call or test of a method its type leaves out.
  private markAbsent(this: Mut<this>, e: Ref<Expr>): void {
    if (this.ctx.instance().absent === undefined)
      this.ctx.instance().absent = new NodeSet<Expr>();
    this.ctx.instance().absent?.addId(e.id);
  }

  // Whether an instance's concrete type for a type parameter leaves out a method: an object,
  // or a class without it.
  /** @throws {CompileError} */
  private lacks(
    this: Mut<this>,
    stored: Type | undefined,
    name: string,
  ): boolean {
    if (stored === undefined) return false;
    if (!isClassType(this.typing(), stored)) return true;
    return this.expecting().inheritedOf(stored, "methods", name) === undefined;
  }

  // `h.m !== undefined`, `h.m === null` or `typeof h.m === "function"` on an interface's optional
  // method tests whether the value's type has it; read any other way, a method is called.
  /** @throws {CompileError} */
  presence(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): boolean {
    if (e.op !== "===" && e.op !== "!==") return false;
    const test = typeofTest(this.ctx.tables().typeofChains, e);
    const tested = test !== undefined;
    const named = test !== undefined ? literalText(test.name) : undefined;
    const typed = test !== undefined && test.name.kind === "string";
    if (tested && (!typed || (named !== "function" && named !== "undefined")))
      return false;
    const leftEmpty = writtenEmpty(e.left, this.ctx.locals());
    const rightEmpty = writtenEmpty(e.right, this.ctx.locals());
    if (!tested && !leftEmpty && !rightEmpty) return false;
    const picked =
      test !== undefined
        ? test.operand
        : rightEmpty
          ? cloneExpr(e.left)
          : cloneExpr(e.right);
    const member = this.ctx.tables().rewrites.current(picked);
    if (member.kind !== "member") return false;
    return this.presenceOf(e, member, tested, named);
  }

  /** @throws {CompileError} */
  private presenceOf(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    member: Ref<Extract<Expr, { kind: "member" }>>,
    tested: boolean,
    named: string | undefined,
  ): boolean {
    if (member.optional || this.chained(member.object)) return false;
    // A class's or an enum's name reads a static, not a method.
    const objectName = identName(member.object);
    if (
      objectName !== undefined &&
      this.ctx.lookup(objectName, undefined) === undefined
    )
      return false;
    if (objectName !== undefined)
      this.ctx.exprsState.objects.add(member.object.id);
    const object = this.ctx.value(member.object);
    const r = recOf(this.typing(), object);
    const plain =
      r !== undefined && r.kind === "ref" ? r.to : this.plainOf(object);
    const t = this.typing().unfold(plain);
    const held = recOf(this.typing(), t);
    const heldKind = held?.kind;
    const concrete =
      held !== undefined && held.kind === "param" ? held.concrete : undefined;
    const trait = recOf(
      this.typing(),
      held !== undefined && held.kind === "dyn"
        ? held.of
        : held !== undefined && held.kind === "param"
          ? held.bound
          : t,
    );
    let m: Method | undefined = undefined;
    let traitName = "";
    if (trait !== undefined && trait.kind === "interface") {
      traitName = trait.name;
      for (const x of trait.methods)
        if (m === undefined && x.name === member.name) m = { ...x };
    }
    if (m === undefined || m.omittable !== true) {
      this.ctx.exprsState.once.add(member.object.id);
      return false;
    }
    // A Dyn's table has no slot for a method no Dyn can call, so it can't say whether one is there.
    const generic = m.generic !== undefined;
    if (
      heldKind === "dyn" &&
      (generic ||
        (kindOf(this.typing(), m.returns) === "interface" &&
          this.typing().promiseElement(m.returns) === undefined))
    ) {
      throw catalogued(
        "E0211",
        generic ? "expr.dynGeneric" : "expr.dynInterface",
        [m.name, traitName],
        member.start,
        member.end,
      );
    }
    const when = tested
      ? (e.op === "===") === (named === "function")
      : e.op === "!==";
    const tables = this.ctx.tables();
    tables.presenceTests.setId(e.id, {
      object: cloneExpr(member.object),
      name: member.name,
      when,
    });
    if (heldKind === "param" && this.lacks(concrete, member.name))
      this.markAbsent(e);
    return true;
  }

  // `h.m?.()` calls only an optional method, which a plain call may call only where a check
  // found it there.
  /** @throws {CompileError} */
  omittableCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    m: Ref<Method>,
    shown: string,
  ): void {
    if (!e.optional) {
      if (m.omittable !== undefined && !this.ctx.present(callee.object, m.name))
        throw catalogued(
          "E0108",
          "expr.optionalMethod",
          [m.name, shown, this.placeText(callee)],
          callee.start,
          callee.end,
        );
      return;
    }
    if (m.omittable === undefined)
      throw catalogued(
        "E0505",
        "expr.alwaysThereIn",
        [m.name, shown],
        e.start,
        e.end,
      );
    if (m.owned === true)
      throw unsupported("unsupported.optionalCallsMethodsTakingObjectOver", e);
    if (this.typing().promiseElement(m.returns) !== undefined)
      throw unsupported("unsupported.optionalCallsMethodsGivingPromise", e);
    this.ctx.tables().optionalCalls.addId(e.id);
  }

  // In an instance, a call through a type parameter runs its concrete class's method. An
  // interface it returns is, as for any call, the one concrete type the method returns.
  /** @throws {CompileError} */
  private concreteMethod(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    c: ClassType,
    returns: Type,
    declaredThrows?: Type,
  ): Type {
    const target = this.expecting().inheritedOf(c, "methods", callee.name)!;
    const owned = target.self!.owned === true;
    const mutable = target.self!.mutable;
    const async = target.async === true;
    const bodyId = target.bodyId;
    if (owned) this.takesOver(callee.object, callee.name);
    else if (mutable) this.mutates(callee.object, callee.name, callee.id);
    let argTypes: Type[] = [];
    for (const a of e.args) {
      const coerced = this.ctx.held().coercions.get(a);
      argTypes.push(
        coerced !== undefined ? coerced : this.ctx.held().types.get(a)!,
      );
    }
    const instance = this.ctx.instantiate(
      bodyId,
      e.typeArgs,
      e.args,
      argTypes.slice(),
      e,
      undefined,
    );
    this.ctx.calls().set(e, instance);
    this.storesCallbacks(e.args, argTypes, instance);
    if (
      declaredThrows !== undefined &&
      !async &&
      this.typing().promiseElement(returns) === undefined
    )
      this.ctx.raise(e, declaredThrows, `'${callee.name}'`);
    const error = this.ctx.errorOf(instance);
    if (error !== undefined && error !== declaredThrows && !async)
      this.ctx.raise(e, error, `'${callee.name}'`);
    if (!isInterface(this.typing(), returns)) return returns;
    const name = this.typing().rec(returns).name;
    const given = this.ctx.returnOf(instance, e);
    const lowered = this.ctx.tables().typing.lower(given);
    return this.ctx.tables().typing.wrapped(name, returns, lowered);
  }

  // An async function given for a callback returning nothing is stored for the method an interface's
  // call runs, as an ordinary call stores it.
  /** @throws {CompileError} */
  storesCallbacks(
    this: Mut<this>,
    args: Ref<Expr[]>,
    given: Ref<Type[]>,
    instance: InstanceId,
  ): void {
    const params = this.ctx.paramTypes(instance);
    for (let i: usize = 0; i < args.length && i < params.length; i++) {
      const p = recOf(this.typing(), params[i]!);
      if (p?.kind !== "dyn") continue;
      if (
        kindOf(this.typing(), given[i]!) !== "dyn" ||
        (this.typing().callableOf.has(p.of) && given[i]! !== params[i]!)
      )
        this.ctx.coerce(args[i]!, given[i]!, params[i]!, "");
    }
  }

  // An owning method takes its object over, which can't happen through a borrow.
  /** @throws {CompileError} */
  takesOver(this: Mut<this>, object: Ref<Expr>, name: string): void {
    const type = this.ctx.held().types.get(object);
    if (type !== undefined && isRefType(this.typing(), type)) {
      throw catalogued(
        "E0202",
        "expr.consumeThroughReference",
        [name, this.placeText(object)],
        object.start,
        object.end,
      );
    }
    const owns = this.ctx.st.self?.owned === true;
    if ((object.kind === "this" || object.kind === "super") && !owns) {
      throw catalogued(
        "E0202",
        "expr.consumeThis",
        [name],
        object.start,
        object.end,
      );
    }
  }

  // A mutating method's receiver must be a place that could change, or a temporary. `at` is the id
  // of the member read that names the method.
  /** @throws {CompileError} */
  mutates(this: Mut<this>, object: Ref<Expr>, name: string, at: usize): void {
    const type = this.ctx.held().types.get(object);
    if (
      type !== undefined &&
      isRefType(this.typing(), type) &&
      !this.typing().rec(type).mutable
    ) {
      const copied = this.expecting().copiedMut(object);
      if (copied !== undefined)
        throw catalogued(
          "E0109",
          "unions.throughUnion",
          [
            `call '${name}'`,
            this.placeText(object),
            this.typing().show(copied),
            "",
          ],
          object.start,
          object.end,
        );
      let fixes: Fix[] = [];
      const bare = this.expecting().bare(object);
      if (bare.kind === "ident") {
        const lid = this.localOfId(bare.id)?.localId;
        if (lid !== undefined) fixes = this.paramRefToMutFix(lid);
      }
      throw withFixes(
        catalogued(
          "E0206",
          "expr.callSharedReference",
          [name, this.placeText(object)],
          object.start,
          object.end,
        ),
        fixes,
      );
    }
    if (object.kind === "conditional") {
      throw catalogued(
        "E0212",
        "expr.mutateConditional",
        [name, "?:"],
        object.start,
        object.end,
      );
    }
    // `x!` gives a copy of what x holds, which a change wouldn't reach.
    const through = this.copied(object);
    if (through !== undefined) {
      if (!isGetter(through)) throw this.lostChange(object, name, through);
      this.ctx.exprsState.changedCopies.set(at, through);
      this.changesGetters(object, name, through);
    }
    // An element read through `?.` may be none, so it has no place to change.
    let element = this.expecting().bare(object);
    while (element.kind === "nonNull")
      element = this.expecting().bare(element.expr);
    if (element.kind === "index" && element.optional)
      throw catalogued(
        "E0212",
        "expr.mutateChainedElement",
        [name],
        object.start,
        object.end,
      );
    if (this.readCopy(object))
      throw catalogued(
        "E0211",
        "expr.mutateThroughDyn",
        [name],
        object.start,
        object.end,
      );
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    intoMember(
      tb.typing,
      object,
      tb.arenas.instanceOf(checking).types,
      `call '${name}' on`,
    );
    if (this.ctx.place(object)) {
      const touched =
        object.kind === "this"
          ? this.thisTouchedFields(this.ctx.held().types.get(object), name)
          : undefined;
      if (touched !== undefined) {
        this.ctx.exprsState.mutatedThisFields = touched;
        try {
          this.ctx.changeable(object, `call '${name}' on`, false);
        } finally {
          this.ctx.exprsState.mutatedThisFields = undefined;
        }
      } else {
        this.ctx.changeable(object, `call '${name}' on`, false);
      }
    } else {
      this.expecting().throughUnion(object, `call '${name}' on`);
      this.changesUnder(object, `call '${name}' on`);
    }
  }

  // Returns the field names of `this` referenced by a concrete method on `this`, or `undefined`
  // when `this` may escape, call another method or accessor on itself, or be indexed dynamically.
  /** @throws {CompileError} */
  private thisTouchedFields(
    this: Mut<this>,
    type: Type | undefined,
    name: string,
  ): string[] | undefined {
    if (type === undefined) return undefined;
    const unwrapped = isRefType(this.typing(), type)
      ? this.typing().rec(type).to
      : type;
    if (!isClassType(this.typing(), unwrapped)) return undefined;
    const cid = this.ctx.classOf(unwrapped);
    const info = this.ctx.view().arenas.classOf(cid);
    if (info.abstracts.some((a) => a.name === name)) return undefined;
    const methodId = info.methods.get(name);
    if (methodId === undefined) return undefined;
    const body = this.ctx.view().arenas.bodyOf(methodId);
    if (
      body.foreign === true ||
      body.async === true ||
      body.generator === true
    )
      return undefined;
    let accessors = new Set<string>();
    let cur: ClassId | undefined = cid;
    while (cur !== undefined) {
      const ci = this.ctx.view().arenas.classOf(cur);
      for (const g of ci.getters.keys()) accessors.add(g);
      for (const s of ci.setters.keys()) accessors.add(s);
      for (const m of ci.methods.keys()) accessors.add(m);
      for (const a of ci.abstracts) accessors.add(a.name);
      cur = ci.base;
    }
    const stmts = this.ctx.view().arenas.treeOf(body.tree);
    let touched = new Set<string>();
    let safeThis = new Set<usize>();
    let escapes = false;
    walk({ of: "stmts", node: stmts }, (n) => {
      if (escapes) return;
      if (n.of === "expr") {
        const e: Ref<Expr> = n.node;
        if (e.kind === "super") {
          escapes = true;
          return;
        }
        if (
          e.kind === "call" &&
          e.callee.kind === "member" &&
          e.callee.object.kind === "this"
        ) {
          escapes = true;
          return;
        }
        if (e.kind === "member" && e.object.kind === "this") {
          if (accessors.has(e.name)) {
            escapes = true;
            return;
          }
          safeThis.add(e.object.id);
          touched.add(e.name);
        }
      }
    });
    if (escapes) return undefined;
    walk({ of: "stmts", node: stmts }, (n) => {
      if (escapes) return;
      if (
        n.of === "expr" &&
        n.node.kind === "this" &&
        !safeThis.has(n.node.id)
      )
        escapes = true;
    });
    if (escapes) return undefined;
    let out: string[] = [];
    for (const f of touched) out.push(f);
    return out;
  }

  // Notes a change to what a getter gives, refused later if that is a copy of something held.
  changesGetters(
    this: Mut<this>,
    object: Ref<Expr>,
    name: string,
    through: string,
  ): void {
    const { name: getter, settable } = getterOf(through);
    let instance = this.ctx.instance();
    if (instance.getterChanges === undefined)
      instance.getterChanges = new Map<usize, GetterChange>();
    if (instance.getterChanges !== undefined)
      instance.getterChanges.set(object.id, {
        name,
        getter,
        settable,
        start: object.start,
        end: object.end,
      });
  }

  // Refuses a change to a copy whose result nothing uses: the change is lost with it.
  /** @throws {CompileError} */
  dropped(this: Mut<this>, given: Ref<Expr>): void {
    if (this.ctx.exprsState.changedCopies.size === 0) return;
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.droppedNow(now);
    else this.droppedNow(given);
  }

  /** @throws {CompileError} */
  private droppedNow(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "conditional") {
      this.dropped(e.then);
      this.dropped(e.else);
    } else if (e.kind === "match") {
      for (const arm of e.arms)
        if (arm.body.kind !== "block") this.dropped(arm.body);
    } else if (e.kind === "nonNull" || e.kind === "as") this.dropped(e.expr);
    else if (
      e.kind === "binary" &&
      (e.op === "&&" || e.op === "||" || e.op === "??")
    )
      this.dropped(e.right);
    else {
      if (e.kind === "call" && e.callee.kind === "member") {
        const through = this.ctx.exprsState.changedCopies.get(e.id);
        if (through !== undefined)
          throw this.lostChange(
            e.callee.object,
            e.callee.name === "toSorted" ? "sort" : "reverse",
            through,
          );
      }
      this.droppedChain(e);
    }
  }

  // Refuses a method's change to a getter's value when what its chain of calls gives is dropped,
  // as in `db.query.where("a").limit(2);`.
  /** @throws {CompileError} */
  private droppedChain(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "call" && e.callee.kind === "member") {
      this.changedFor(e.callee);
      this.droppedChain(e.callee.object);
    } else if (e.kind === "member" || e.kind === "index")
      this.droppedChain(e.object);
    else if (e.kind === "nonNull" || e.kind === "as") this.droppedChain(e.expr);
    else if (e.kind === "assign") this.droppedChain(e.target);
    else if (e.kind === "update" || (e.kind === "unary" && e.op === "await"))
      this.droppedChain(e.operand);
  }

  // Refuses the change the method `callee` names makes to a getter's value, if it makes one.
  /** @throws {CompileError} */
  changedFor(this: Mut<this>, callee: Ref<Expr>): void {
    if (callee.kind !== "member") return;
    const through = this.ctx.exprsState.changedCopies.get(callee.id);
    if (through !== undefined)
      throw this.lostChange(callee.object, callee.name, through);
  }

  // The error for calling a method that changes `object`, a copy read through `through`.
  lostChange(
    this: Mut<this>,
    object: Ref<Expr>,
    name: string,
    through: string,
  ): CompileError {
    const sorts = name === "sort" || name === "reverse";
    return catalogued(
      "E0212",
      sorts && !isGetter(through) && through !== "[key]"
        ? isLookup(through)
          ? "expr.sortThroughLookup"
          : "expr.sortThroughOption"
        : isGetter(through)
          ? getterOf(through).settable
            ? "expr.mutateThroughAccessor"
            : "expr.mutateThroughGetter"
          : through === "?:" || through === "match"
            ? "expr.mutateConditional"
            : through === "[key]"
              ? sorts
                ? "expr.sortThroughKey"
                : "expr.mutateThroughKey"
              : isLookup(through)
                ? "expr.mutateThroughLookup"
                : "expr.mutateThroughOption",
      [
        name,
        isGetter(through) ? getterOf(through).name : through,
        name === "sort" ? "toSorted" : "toReversed",
      ],
      object.start,
      object.end,
    );
  }

  // Refuses a change to a place through a wrapper that may give a copy of it.
  /** @throws {CompileError} */
  wrappedPlace(this: Mut<this>, e: Ref<Expr>, action: string): void {
    if (this.wrapsShared(e, false))
      throw catalogued("E0212", "expr.changeWrapped", [action], e.start, e.end);
  }

  // Whether `given` is a place with a wrapper on it.
  wrapsPlace(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.wrapsPlaceNow(now)
      : this.wrapsPlaceNow(given);
  }

  private wrapsPlaceNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const inner = wrapped(e);
    return (
      inner.id !== e.id && (this.ctx.place(inner) || this.wrapsPlace(inner))
    );
  }

  // Whether `given`, under any wrappers, is an assignment, whose value is in the place it stored
  // to, or, with `parts`, a field or an element, which is in the value it is read from.
  assigned(this: Mut<this>, given: Ref<Expr>, parts: boolean): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.assignedNow(now, parts)
      : this.assignedNow(given, parts);
  }

  private assignedNow(this: Mut<this>, e: Ref<Expr>, parts: boolean): boolean {
    const inner = wrapped(e);
    if (inner.id !== e.id) return this.assigned(inner, parts);
    if (e.kind === "assign") return true;
    if (!parts) return false;
    return e.kind === "member"
      ? !this.ctx.held().calls.has(e)
      : e.kind === "index" && this.element(e);
  }

  // Refuses a change through a wrapper still on the path to a place, one a generic body's
  // instance finds to convert nothing or an `unsafe`: whether it would reach the place is not
  // known where the body is written.
  /** @throws {CompileError} */
  changesUnder(this: Mut<this>, e: Ref<Expr>, action: string): void {
    const type = this.ctx.held().types.get(e);
    if (type !== undefined) this.ctx.relends(e, type);
    this.wrappedPlace(e, action);
    // What an Rc or a shared value holds is read as a copy, a temporary one's too, as `w.upgrade()!`.
    let part = this.expecting().bare(e);
    while (true) {
      const at = part;
      if (
        (at.kind !== "member" && at.kind !== "index") ||
        this.ctx.held().calls.has(at)
      )
        return;
      const type = this.pointed(at.object);
      const held = recOf(this.typing(), type);
      if (held?.kind === "shared")
        throw catalogued(
          "E0304",
          held.which === "shared" ? "expr.changeShared" : "expr.changeRc",
          [action, this.placeText(e), this.placeText(at.object)],
          e.start,
          e.end,
        );
      part = this.expecting().bare(at.object);
    }
  }

  // Whether a path has a wrapper converting nothing, `wrapped` when one is above `given`, on a
  // variable, `this` or what a shared reference points at, rather than on a value of its own.
  private wrapsShared(
    this: Mut<this>,
    given: Ref<Expr>,
    wrapped: boolean,
  ): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.wrapsSharedNow(now, wrapped)
      : this.wrapsSharedNow(given, wrapped);
  }

  private wrapsSharedNow(
    this: Mut<this>,
    e: Ref<Expr>,
    wrapped: boolean,
  ): boolean {
    if (e.kind === "unsafe") return this.wrapsShared(e.expr, true);
    if (e.kind === "as" || e.kind === "satisfies")
      return this.unchanged(e, e.expr) && this.wrapsShared(e.expr, true);
    if (e.kind === "nonNull") return this.wrapsShared(e.expr, wrapped);
    if (e.kind === "member" || e.kind === "index") {
      const held = this.ctx.held().types.get(e.object);
      const r = held !== undefined ? recOf(this.typing(), held) : undefined;
      if (wrapped && r?.kind === "ref" && !r.mutable) return true;
      return this.wrapsShared(e.object, wrapped);
    }
    return wrapped && (e.kind === "ident" || e.kind === "this");
  }

  // Whether a wrapper gives the type its operand is read as, with nothing converted. Loading what
  // a reference points at converts nothing.
  private unchanged(
    this: Mut<this>,
    e: Ref<Expr>,
    operand: Ref<Expr>,
  ): boolean {
    const given = this.ctx.held().types.get(operand);
    const from =
      given !== undefined && isRefType(this.typing(), given)
        ? this.typing().rec(given).to
        : given;
    const to = this.ctx.held().types.get(e);
    if (from === undefined || to === undefined) return false;
    return this.ctx.tables().typing.sameLowered(from, to);
  }

  // The `!`, `??`, `?:`, `match`, getter or lookup, as `at()`, a place is read through, if any, which gives a
  // copy of what the place holds, so a change through it would be lost. A temporary has no place to
  // change. `below` is set under a read of a part, as an array made by a `slice()` is new but its
  // elements are copies.
  /** @throws {CompileError} */
  copied(
    this: Mut<this>,
    given: Ref<Expr>,
    through?: string,
    below: boolean = false,
  ): string | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now === undefined) return this.copiedNow(given, through, below);
    // What was rewritten is named as the program wrote it.
    if (given.kind === "call" && this.copiesFrom(given, below) === "argument") {
      const callee: Ref<Expr> = given.callee;
      const by = callee.kind === "member" ? `${callee.name}()` : "";
      const found = this.copied(given.args[0]!, by, true);
      if (found !== undefined) return found;
    }
    const found = this.copiedNow(now, through, below);
    if (found === undefined || !isLookup(found)) return found;
    // A tuple's element, rewritten to a field, is a part of what was looked up.
    // So is a record's, read as `r.key`.
    if (given.kind === "index" || given.kind === "member")
      return now.kind === "member" || now.kind === "index" ? found : "[key]";
    if (given.kind !== "call" || found !== "from()") return found;
    const callee: Ref<Expr> = given.callee;
    return callee.kind === "member" ? `${callee.name}()` : found;
  }

  /** @throws {CompileError} */
  private copiedNow(
    this: Mut<this>,
    e: Ref<Expr>,
    through?: string,
    below: boolean = false,
  ): string | undefined {
    switch (e.kind) {
      case "member": {
        if (!this.ctx.held().calls.has(e))
          return this.copied(e.object, through, true);
        const held = this.expecting().heldBy(
          this.ctx.held().types.get(e.object),
        );
        const settable =
          held !== undefined &&
          isClassType(this.typing(), held) &&
          this.expecting().inheritedOf(held, "setters", e.name) !== undefined;
        return this.fromGetter(e, e.name, settable, through);
      }
      case "index":
        if (this.element(e)) return this.copied(e.object, through, true);
        const table = this.pointed(e.object);
        return kindOf(this.typing(), table) === "map"
          ? this.copied(e.object, "[key]", true)
          : undefined;
      case "nonNull":
        return this.copied(
          e.expr,
          redundantBang(e) || (through !== undefined && isLookup(through))
            ? through
            : "!",
          below,
        );
      case "satisfies":
        return this.copied(e.expr, through, below);
      case "unsafe":
        return this.copied(e.expr, through, below);
      case "as": {
        const coerced = this.ctx.held().coercions.get(e.expr);
        const from =
          coerced !== undefined ? coerced : this.ctx.held().types.get(e.expr);
        const to = this.ctx.held().types.get(e);
        const narrows =
          from !== undefined &&
          to !== undefined &&
          kindOf(this.typing(), from) === "union" &&
          !this.ctx.tables().typing.fits(from, to);
        return this.copied(e.expr, narrows ? "as" : through, below);
      }
      case "binary": {
        if (e.op !== "??") return undefined;
        const left = this.copied(e.left, "??", below);
        return left !== undefined ? left : this.copied(e.right, "??", below);
      }
      case "conditional": {
        const by = through ?? "?:";
        const then = this.ctx.held().types.has(e.then)
          ? this.copied(e.then, by, below)
          : undefined;
        if (then !== undefined) return then;
        return this.ctx.held().types.has(e.else)
          ? this.copied(e.else, by, below)
          : undefined;
      }
      case "match": {
        const by = through ?? "match";
        for (const arm of e.arms) {
          // What the arm binds is part of the subject.
          const names = patternNames(arm.pattern);
          if (arm.body.kind !== "block") {
            const root = rootName(arm.body);
            const bound = root !== undefined && names.includes(root);
            const found = bound
              ? this.copied(e.subject, by, below)
              : this.copied(arm.body, by, below);
            if (found !== undefined) return found;
            continue;
          }
          let own: string[] = [];
          declaredInBlock(arm.body, own);
          for (const x of armReturns(arm.body)) {
            const root = rootName(x);
            // What the block declares goes with it.
            if (root !== undefined && own.includes(root)) continue;
            const bound = root !== undefined && names.includes(root);
            const found = bound
              ? this.copied(e.subject, by, below)
              : this.copied(x, by, below);
            if (found !== undefined) return found;
          }
        }
        return undefined;
      }
      case "this":
        return through;
      case "ident":
        return through !== undefined &&
          through !== "" &&
          (this.ctx.lookup(e.name, undefined) !== undefined ||
            this.ctx.byName().has(`const ${e.name}`) ||
            this.ctx.byName().has(`lazy ${e.name}`))
          ? through
          : undefined;
      case "array":
        if (below)
          for (const x of e.elements) {
            if (x === undefined || x.kind !== "spread") continue;
            const found = this.copied(x.value, "[...]", true);
            if (found !== undefined) return found;
          }
        return undefined;
      case "call": {
        const type = this.ctx.held().types.get(e);
        if (type !== undefined && isRefType(this.typing(), type))
          return through;
        // So does a reference an Option holds, which a `!` or a `?.` reads.
        if (
          type !== undefined &&
          through !== undefined &&
          isLookup(through) &&
          this.typing().holdsRef(type)
        )
          return through;
        const callee: Ref<Expr> = e.callee;
        // A static getter became a call of the static method it is.
        if (callee.kind === "member" && callee.name.startsWith("get ")) {
          const name = callee.name.slice(4);
          const owner = this.classCalled(identName(callee.object) ?? "");
          const settable =
            owner !== undefined &&
            this.expecting().staticOf(owner, name)?.setter !== undefined;
          return this.fromGetter(e, name, settable, through);
        }
        // The helper `Map.groupBy` and `Object.groupBy` became, whose groups hold copies.
        if (
          below &&
          callee.kind === "ident" &&
          callee.name.startsWith("collection group by")
        )
          return this.copied(e.args[0]!, "groupBy()", true);
        const from = this.copiesFrom(e, below);
        if (from === undefined || callee.kind !== "member") return undefined;
        const by = `${callee.name}()`;
        return from === "object"
          ? this.copied(callee.object, by, true)
          : this.copied(e.args[0]!, by, true);
      }
      default: {
        // What a reference points at is a place too.
        const type = this.ctx.held().types.get(e);
        return type !== undefined && isRefType(this.typing(), type)
          ? through
          : undefined;
      }
    }
  }

  // What a property's getter gives is a value of its own, which the object doesn't see change,
  // unless it is a reference.
  private fromGetter(
    this: Mut<this>,
    read: Ref<Expr>,
    name: string,
    settable: boolean,
    through: string | undefined,
  ): string | undefined {
    const type = this.ctx.held().types.get(read);
    if (type !== undefined && isRefType(this.typing(), type)) return through;
    return `${settable ? "set" : "get"} ${name}`;
  }

  // The type of a value a member is read on, through a reference to it or the Option a `?.` reads.
  private pointed(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    const type =
      this.ctx.held().coercions.get(e) ?? this.ctx.held().types.get(e);
    return type !== undefined && isRefType(this.typing(), type)
      ? this.typing().rec(type).to
      : type;
  }

  // Which part of a call holds the value it gives, when that is a copy its holder keeps apart: an
  // element looked up, or, `below` it, the elements of a collection made from another's.
  private copiesFrom(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    below: boolean,
  ): "object" | "argument" | undefined {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return undefined;
    const name = callee.name;
    const object: Ref<Expr> = callee.object;
    const copies = COPYING_ONE.has(name) || (below && COPYING_ALL.has(name));
    if (!copies && !(below && name === "from")) return undefined;
    const id = this.ctx.held().calls.get(e);
    if (id !== undefined) {
      // A method the program writes gives whatever it makes; std's collections say what theirs do,
      // called on a class extending one too.
      const arenas: Ref<Arenas> = this.ctx.view().arenas;
      const body = bodyOf(arenas, arenas.instanceOf(id));
      const at = body.start;
      const owner = body.declared ?? body.owner;
      if (owner === undefined) return undefined;
      const by = this.typing().recClass(owner);
      const called = by.generic === undefined ? by.name : by.generic.name;
      if (!HOLDERS.has(shownName(called))) return undefined;
      return at >= STD_BASE ||
        stdModuleAt(this.ctx.tables().files, at) !== undefined
        ? "object"
        : undefined;
    }
    if (
      below &&
      object.kind === "ident" &&
      e.args.length === 1 &&
      ((object.name === "Object" && COPYING_ALL.has(name)) ||
        (object.name === "Array" && name === "from")) &&
      this.ctx.lookup(object.name, undefined) === undefined
    )
      return "argument";
    const pointed = this.pointed(object);
    const kind = kindOf(this.typing(), pointed);
    if (
      kind !== "array" &&
      kind !== "map" &&
      kind !== "fixed" &&
      kind !== "dyn" &&
      kind !== "interface"
    )
      return undefined;
    return copies ? "object" : undefined;
  }

  // A class's static property, `C.x`: a `static readonly` field, the const `C.x`, or a static
  // accessor, the static methods `get x` and `set x`. Reads and writes of one are rewritten in
  // place into a read of that const or a call of those methods, forms the rest of the compiler knows.

  // The class, or the base it extends, holding the Map or Set its `extends` names.
  /** @throws {CompileError} */
  embeddedOf(this: Mut<this>, t: Type | undefined): Ref<ClassInfo> | undefined {
    const id = this.embeddedId(t);
    return id === undefined ? undefined : this.ctx.view().arenas.classOf(id);
  }

  /** @throws {CompileError} */
  embeddedId(this: Mut<this>, t: Type | undefined): ClassId | undefined {
    if (t === undefined || !isClassType(this.typing(), t)) return undefined;
    let at: ClassId | undefined = this.expecting().cls(t).classId;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      if (b.embedded !== undefined) return at;
      at = b.base;
    }
    return undefined;
  }

  // Whether `name` on a class reaches the Map or Set it embeds: neither it nor its bases declare it.
  // Only the collection's own members are: `clone`, `equals` and the like stay the class's.
  /** @throws {CompileError} */
  delegated(this: Mut<this>, t: Type | undefined, name: string): boolean {
    const embedding = this.embeddedId(t);
    if (
      embedding === undefined ||
      !collectionMember(this.ctx.view().arenas.classOf(embedding), name)
    )
      return false;
    if (t === undefined || !isClassType(this.typing(), t)) return false;
    const c = this.ctx.classOf(t);
    if (this.typing().field(t, name) !== undefined) return false;
    const arenas: Ref<Arenas> = this.ctx.tables().arenas;
    return !declaresMember(arenas, arenas.classOf(c), name);
  }

  // Whether `super.name` reaches the embedded Map or Set: no base between declares it.
  /** @throws {CompileError} */
  superDelegated(this: Mut<this>, name: string): boolean {
    const self = this.ctx.st.self?.type;
    if (self === undefined) return false;
    const embedding = this.embeddedId(self);
    if (
      embedding === undefined ||
      !collectionMember(this.ctx.view().arenas.classOf(embedding), name)
    )
      return false;
    const baseId = this.expecting().cls(self).base;
    if (baseId === undefined) return true;
    const base = this.ctx.view().arenas.classOf(baseId);
    if (this.typing().field(base.type, name) !== undefined) return false;
    return !declaresMember(this.ctx.view().arenas, base, name);
  }

  // `super.name` reading a field of the base, or of a base it embeds, as `this.name`: a class
  // can't declare a field its base has, so that is the same field. Undefined for a method or an
  // accessor of the base.
  /** @throws {CompileError} */
  superField(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Expr | undefined {
    const base = this.superBase(e);
    if (this.typing().field(base, e.name) === undefined) {
      const member =
        this.expecting().inheritedOf(base, "methods", e.name) ??
        this.expecting().inheritedOf(base, "getters", e.name) ??
        this.expecting().inheritedOf(base, "setters", e.name);
      if (member !== undefined) return undefined;
      throw catalogued(
        "E0502",
        "expr.noField",
        [
          this.typing().rec(base).name,
          e.name,
          didYouMean(e.name, this.memberNames(base)),
        ],
        e.start,
        e.end,
      );
    }
    if (!this.ctx.thisReady(e.object))
      throw catalogued(
        "E0703",
        "expr.superBeforeFields",
        [],
        e.object.start,
        e.object.end,
      );
    const self: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "this",
      start: e.object.start,
      end: e.object.end,
    };
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: self,
      name: e.name,
      optional: e.optional,
      start: e.start,
      end: e.end,
    };
  }

  // The base `super` names: in a copy of a base's member, the base of the class it was written in.
  /** @throws {CompileError} */
  private superBase(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): ClassType {
    const owner = this.ctx.st.owner;
    const self = this.ctx.st.self?.type;
    const from =
      owner !== undefined &&
      self !== undefined &&
      this.typing().derives(self, owner)
        ? owner
        : self;
    const base = from === undefined ? undefined : this.typing().rec(from).base;
    if (base === undefined)
      throw catalogued(
        "E0708",
        "expr.superWithoutBase",
        [],
        callee.start,
        callee.end,
      );
    return base!;
  }

  // `x.name` as `x`'s embedded collection's `name`; `super.name` as `this`'s.
  throughEmbedded(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Extract<Expr, { kind: "member" }> {
    const at = { start: e.object.start, end: e.object.end };
    const object: Expr =
      e.object.kind === "super"
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "this",
            start: at.start,
            end: at.end,
          }
        : cloneExpr(e.object);
    const id = nextId(this.ctx.tables().ids);
    const inner: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object,
      name: EMBEDDED,
      optional: false,
      start: at.start,
      end: at.end,
    };
    return {
      id,
      kind: "member",
      object: inner,
      name: e.name,
      optional: e.optional,
      start: e.start,
      end: e.end,
    };
  }

  // Checks a call made in place of another expression.
  /** @throws {CompileError} */
  callMade(this: Mut<this>, made: Ref<Expr>): { type: Type; what: string } {
    if (made.kind === "call") return this.ctx.call(made);
    return { type: this.ctx.typeOf(made), what: "this expression" };
  }

  // `e`, a dictionary's read, write, delete or key test, become the call of its Map method.
  dictCall(
    this: Mut<this>,
    e: Ref<Expr>,
    object: Ref<Expr>,
    name: string,
    args: Expr[],
  ): Expr {
    const method = this.expecting().dictMethod(object, name, args, {
      start: e.start,
      end: e.end,
    });
    const call = this.expecting().become(e, method);
    this.ctx.tables().dictCalls.addId(call.id);
    return call;
  }

  // `o[k]` or `o.k` on a dictionary, being written or deleted: its object, checked, and its key.
  /** @throws {CompileError} */
  dictEntry(
    this: Mut<this>,
    written: Ref<Expr>,
  ): { place: Expr; object: Expr; key: Expr } | undefined {
    const place = this.expecting().bare(written);
    if ((place.kind !== "index" && place.kind !== "member") || place.optional)
      return undefined;
    // A name that isn't a variable may be a class or an enum, which the write's own check reads.
    const name = identName(place.object);
    if (name !== undefined && this.ctx.lookup(name, undefined) === undefined)
      return undefined;
    if (name !== undefined) this.ctx.exprsState.objects.add(place.object.id);
    const t = this.ctx.value(place.object);
    this.ctx.exprsState.once.add(place.object.id);
    if (this.expecting().dictOf(t) === undefined) return undefined;
    const key: Expr =
      place.kind === "index"
        ? this.expecting().dictKey(place.index)
        : {
            id: nextId(this.ctx.tables().ids),
            kind: "string",
            value: place.name,
            start: place.start,
            end: place.end,
          };
    const object = cloneExpr(place.object);
    return { place, object, key };
  }

  // Why a dictionary's entry can't be updated in place.
  dictWrite(this: Mut<this>, place: Ref<Expr>): CompileError {
    return catalogued(
      "E0801",
      "expr.dictionaryEntryUpdate",
      [this.placeText(place)],
      place.start,
      place.end,
    );
  }

  // `Color[n]`, an enum's reverse mapping: the name of the member whose value is n, or nothing
  // when no member has it. As in TypeScript, a later member of the same value wins and string
  // members have no reverse mapping. It is checked as a `match` on n, so n is read once.
  /** @throws {CompileError} */
  enumReverse(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    name: string,
  ): Type {
    if (e.optional)
      throw unsupported("unsupported.optionalIndexExpressions", e);
    if (this.ctx.enums().get(name)!.data !== undefined)
      throw catalogued("E0502", "expr.enumReverseData", [name], e.start, e.end);
    this.ctx.enumMemberNames(name);
    const members = new Map<string, LiteralType>([
      ...this.ctx.enums().get(name)!.members,
    ]);
    const { values, names } = reverseMapping(this.typing(), members);
    if (values.length === 0)
      throw catalogued(
        "E0502",
        "expr.enumReverseStrings",
        [name],
        e.start,
        e.end,
      );
    const at = { start: e.start, end: e.end };
    // A value the index's type can't hold, such as a negative one for a 'u8', never matches,
    // and as a pattern it would not fit the subject.
    const indexType = this.ctx.value(e.index);
    this.ctx.exprsState.once.add(e.index.id);
    const bounds = isInteger(indexType) ? range(indexType) : undefined;
    let arms: MatchArm[] = [];
    for (let i: usize = 0; i < values.length; i++) {
      const value = values[i]!;
      const member = names[i]!;
      if (bounds !== undefined && (value < bounds[0] || value > bounds[1]))
        continue;
      const int: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "int",
        value: value < 0n ? -value : value,
        ...at,
      };
      const literal: Expr =
        value < 0n
          ? {
              id: nextId(this.ctx.tables().ids),
              kind: "unary",
              op: "-",
              operand: int,
              ...at,
            }
          : int;
      const text: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: `${member}`,
        ...at,
      };
      const body: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "as",
        expr: text,
        type: {
          id: nextId(this.ctx.tables().ids),
          kind: "ref",
          name: "string",
          args: [],
          ...at,
        },
        ...at,
      };
      arms.push({
        id: nextId(this.ctx.tables().ids),
        pattern: {
          id: nextId(this.ctx.tables().ids),
          kind: "literal",
          value: literal,
          ...at,
        },
        guard: undefined,
        body,
        ...at,
      });
    }
    arms.push({
      id: nextId(this.ctx.tables().ids),
      pattern: { id: nextId(this.ctx.tables().ids), kind: "wildcard", ...at },
      guard: undefined,
      body: { id: nextId(this.ctx.tables().ids), kind: "null", ...at },
      ...at,
    });
    const read: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "match",
      subject: cloneExpr(e.index),
      arms,
      ...at,
    };
    const made = this.expecting().become(e, read);
    return this.ctx.typeOf(made);
  }

  // `o[k]` on a dictionary reads the entry under k as an Option, as the Map's `get` does.
  /** @throws {CompileError} */
  undict(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.undictNow(now) : this.undictNow(given);
  }

  /** @throws {CompileError} */
  private undictNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    const through = this.ctx.value(e.object);
    this.ctx.exprsState.once.add(e.object.id);
    if (this.expecting().dictOf(through) === undefined) return false;
    if (e.optional)
      throw unsupported("unsupported.optionalIndexExpressions", e);
    if (this.ctx.exprsState.writing === e.id) throw this.dictWrite(e);
    const key = this.expecting().dictKey(e.index);
    this.dictCall(e, e.object, "get", [key]);
    return true;
  }

  // The method a member call names: a static one on a class name, or an instance one, whose
  // receiver must be able to change when the method changes it.
  /** @throws {CompileError} */
  method(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: Type | undefined,
  ): Ref<Body> {
    const name = callee.name;
    const objectName = identName(callee.object);
    const namedId =
      objectName !== undefined &&
      this.ctx.lookup(objectName, undefined) === undefined
        ? this.classCalled(objectName)
        : undefined;
    if (namedId !== undefined) {
      const tb = this.ctx.tables();
      const found = inheritedId(
        tb.arenas,
        tb.arenas.classOf(namedId),
        "statics",
        name,
      );
      const property =
        found !== undefined
          ? undefined
          : this.expecting().staticOf(namedId, name);
      const shown = this.expecting().className(namedId);
      if (property !== undefined)
        throw catalogued(
          "E0706",
          property.field !== undefined
            ? "expr.staticFieldNotMethod"
            : "expr.staticAccessorNotMethod",
          [name, this.expecting().className(property.declaring), shown],
          callee.start,
          callee.end,
        );
      if (found === undefined) {
        const names = this.staticNames(namedId);
        throw catalogued(
          "E0502",
          "expr.noStaticOn",
          [name, shown, didYouMean(name, names)],
          callee.start,
          callee.end,
        );
      }
      this.bodyVisible(found, name, callee);
      return this.ctx.view().arenas.bodyOf(found);
    }
    if (callee.object.kind === "super") return this.superMethod(callee);
    const type = receiver!;
    const tr = recOf(this.typing(), type);
    const className =
      tr !== undefined && tr.kind === "class" ? tr.name : undefined;
    const unknown = tr !== undefined && tr.kind === "unknown";
    const target = isClassType(this.typing(), type)
      ? this.expecting().inheritedOf(type, "methods", name)
      : undefined;
    const found = target !== undefined ? target.bodyId : undefined;
    if (
      found === undefined &&
      className === "RequestCookies" &&
      isClassType(this.typing(), type)
    ) {
      const constructor = this.expecting().cls(type).constructor;
      if (
        this.ctx.view().arenas.bodyOf(constructor).start >= STD_BASE &&
        (name === "set" || name === "delete")
      )
        throw catalogued(
          "E0502",
          "expr.requestCookies",
          [name],
          callee.start,
          callee.end,
        );
    }
    if (unknown) throw unnarrowed(callee);
    if (found === undefined) {
      const names = this.memberNames(type);
      throw catalogued(
        "E0502",
        "expr.noMethod",
        [
          this.typing().show(type),
          name,
          tr?.kind === "union"
            ? declareAs(this.ctx.tables().typing, type, callee.object)
            : didYouMean(name, names),
        ],
        callee.start,
        callee.end,
      );
    }
    this.bodyVisible(found, name, callee);
    const soaObj = this.soaArrayIndex(callee.object);
    if (soaObj !== undefined)
      throw catalogued(
        "E0206",
        "expr.soaBorrowElement",
        [this.typing().show(soaObj)],
        callee.object.start,
        callee.object.end,
      );
    const self = this.ctx.view().arenas.bodyOf(found).self!.clone();
    const owned = self.owned === true;
    const mutable = self.mutable;
    if (owned) this.takesOver(callee.object, name);
    else if (mutable) this.mutates(callee.object, name, callee.id);
    return this.ctx.view().arenas.bodyOf(found);
  }

  // `pet.m(args)` on a union of classes that each have `m` taking the same parameters: a match on
  // the union's tag calling the member's own `m`, so the call gives what the arms give. The arms
  // see a place's member borrowed, so a method changing or taking over `this` is refused.
  /** @throws {CompileError} */
  unionCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: Type | undefined,
  ): { type: Type; what: string } | undefined {
    const r = recOf(this.typing(), receiver);
    // A getter returning a callable or closure, called directly as `g.f()` when no method has that name.
    const getterBody =
      r !== undefined &&
      r.kind === "class" &&
      !e.optional &&
      this.expecting().inheritedOf(
        receiver as ClassType,
        "methods",
        callee.name,
      ) === undefined
        ? this.expecting().inheritedOf(
            receiver as ClassType,
            "getters",
            callee.name,
          )?.bodyId
        : undefined;
    if (getterBody !== undefined) {
      const soaObj = this.soaArrayIndex(callee.object);
      if (soaObj !== undefined)
        throw catalogued(
          "E0206",
          "expr.soaBorrowElement",
          [this.typing().show(soaObj)],
          callee.object.start,
          callee.object.end,
        );
      this.ctx.exprsState.once.add(callee.object.id);
      const given = this.ctx.value(callee);
      const getterReturn = this.ctx
        .members()
        .returnOf(getterBody, { start: callee.start, end: callee.end });
      const linked = this.linked(callee);
      const target =
        linked &&
        !this.typing().isOption(getterReturn) &&
        this.typing().isOption(given)
          ? this.held(given)
          : given;
      const through = this.expecting().heldBy(target);
      const tr = recOf(this.typing(), through);
      const callable =
        through !== undefined &&
        (this.expecting().isCallable(through) ||
          tr?.kind === "closure" ||
          tr?.kind === "function" ||
          boundFunction(this.typing(), target) !== undefined);
      if (callable) {
        if (linked && target !== given) this.ctx.coercions().set(callee, target);
        return this.calls().closureCall(e, callee, target);
      }
      return undefined;
    }
    const linked = this.linked(callee);
    if (
      r === undefined ||
      r.kind !== "union" ||
      e.optional ||
      (linked && this.linkedRef(callee))
    )
      return undefined;
    const option = linked ? this.ctx.held().types.get(callee.object) : undefined;
    const optional =
      linked && option !== undefined && this.typing().isOption(option);
    const members = r.members.slice();
    for (const m of members)
      if (!isClassType(this.typing(), m)) return undefined;
    const name = callee.name;
    const shown = this.typing().show(receiver!);
    let params: Type[] | undefined = undefined;
    let first = "";
    let gives: Type[] = [];
    // The T every member's method says `this is T` of, when they agree.
    let proves: Type | undefined = undefined;
    let agreeing = true;
    for (const m of members) {
      const member = this.typing().show(m);
      const found = this.expecting().inheritedOf(
        m as ClassType,
        "methods",
        name,
      );
      if (found === undefined)
        throw new CompileError(
          "E0502",
          `'${shown}' has no method '${name}': '${member}' doesn't declare it, and every member must`,
          callee.start,
          callee.end,
        );
      if (genericIn(found))
        throw unsupported("unsupported.genericMethodsOnUnion", callee, [
          `${member}.${name}`,
        ]);
      const changes = found.self!.mutable || found.self!.owned === true;
      if (changes)
        throw unsupported("unsupported.changingMethodsOnUnion", callee, [
          `${member}.${name}`,
        ]);
      const bodyId = found.bodyId;
      const own = this.ctx.members().paramTypesOf(bodyId);
      const said = this.ctx.members().thisPredicateOf(bodyId);
      if (said === undefined || (proves !== undefined && said !== proves))
        agreeing = false;
      else proves = said;
      gives.push(
        this.ctx
          .members()
          .returnOf(bodyId, { start: callee.start, end: callee.end }),
      );
      if (params === undefined) {
        params = own;
        first = member;
        continue;
      }
      let agree = own.length === params!.length;
      for (let i: usize = 0; agree && i < own.length; i++)
        if (!sameType(this.ctx.tables().typing, own[i]!, params![i]!))
          agree = false;
      if (!agree)
        throw new CompileError(
          "E0502",
          `'${name}' takes different parameters in '${first}' and '${member}', so it can't be called on '${shown}'; narrow the value to one of them first`,
          callee.start,
          callee.end,
        );
    }
    // The receiver was checked for its type already; the match reads it as checked.
    this.ctx.exprsState.once.add(callee.object.id);
    const at = { start: e.start, end: e.end };
    const allVoid = gives.every((t) => t === "void");
    if (optional) {
      this.ctx.coercions().delete(callee.object);
      for (const g of gives) if (g !== "void") this.optional(g, at);
    }
    const bound = "union receiver";
    let arms: MatchArm[] = [];
    for (const m of members) {
      const memberName = this.typing().show(m);
      const tb = this.ctx.tables();
      const written: TypeNode = {
        id: nextId(tb.ids),
        kind: "ref",
        name: memberName,
        args: [],
        ...at,
      };
      const target: Pattern = {
        id: nextId(tb.ids),
        kind: "ident",
        name: bound,
        ...at,
      };
      const pattern: Pattern = {
        id: nextId(tb.ids),
        kind: "typed",
        target,
        type: written,
        ...at,
      };
      tb.unionArms.set(pattern.id, m);
      const object: Expr = {
        id: nextId(tb.ids),
        kind: "ident",
        name: bound,
        start: callee.object.start,
        end: callee.object.end,
      };
      const method: Expr = {
        id: nextId(tb.ids),
        kind: "member",
        object,
        name,
        optional: false,
        start: callee.start,
        end: callee.end,
      };
      let args: Expr[] = [];
      for (const a of e.args) args.push(renumbered(cloneExpr(a), tb.ids));
      const body: Expr = {
        id: nextId(tb.ids),
        kind: "call",
        callee: method,
        args,
        typeArgs: cloneTypeNodes(e.typeArgs),
        optional: false,
        ...at,
      };
      arms.push({ id: nextId(tb.ids), pattern, guard: undefined, body, ...at });
    }
    if (optional) {
      const tb = this.ctx.tables();
      const pattern: Pattern = {
        id: nextId(tb.ids),
        kind: "literal",
        value: { id: nextId(tb.ids), kind: "null", ...at },
        ...at,
      };
      const body: Expr | Extract<Stmt, { kind: "block" }> = allVoid
        ? { id: nextId(tb.ids), kind: "block", body: [], ...at }
        : { id: nextId(tb.ids), kind: "null", ...at };
      arms.push({ id: nextId(tb.ids), pattern, guard: undefined, body, ...at });
    }
    const read: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "match",
      subject: cloneExpr(callee.object),
      arms,
      ...at,
    };
    const made = this.expecting().become(e, read);
    if (!optional && agreeing && proves !== undefined)
      this.ctx.tables().thisPredicates.set(made.id, proves);
    if (made.kind === "match" && allVoid) {
      this.expecting().match(made, false);
      return { type: "void", what: `'${name}'` };
    }
    return { type: this.ctx.typeOf(made), what: `'${name}'` };
  }

  // The class a name in code names: one declared at the top, or one defined here.
  private classCalled(this: Mut<this>, name: string): ClassId | undefined {
    const top = this.ctx.classes().get(name);
    return top !== undefined ? top : this.ctx.definedClass(name);
  }

  // Refuses a member body `found` where this code can't reach it.
  /** @throws {CompileError} */
  private bodyVisible(
    this: Mut<this>,
    found: BodyId,
    name: string,
    at: Ref<Span>,
  ): void {
    const body = this.ctx.view().arenas.bodyOf(found);
    const access = body.access;
    const declaring = body.declared !== undefined ? body.declared : body.owner!;
    this.expecting().visible(access, declaring, name, at);
  }

  // `super.m()` runs the base's `m` on the embedded base.
  /** @throws {CompileError} */
  private superMethod(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): Ref<Body> {
    const base = this.superBase(callee);
    if (!this.ctx.thisReady(callee.object))
      throw catalogued(
        "E0703",
        "expr.superBeforeFields",
        [],
        callee.object.start,
        callee.object.end,
      );
    const target = this.expecting().inheritedOf(base, "methods", callee.name);
    const targetId = target !== undefined ? target.bodyId : undefined;
    const abstract = target !== undefined && target.abstract !== undefined;
    const declaredIn = target !== undefined ? target.owner : undefined;
    const copyOf = target !== undefined ? target.copyOf : undefined;
    if (targetId === undefined) {
      const names = this.memberNames(base);
      throw catalogued(
        "E0502",
        "expr.noMethod",
        [
          this.typing().rec(base).name,
          callee.name,
          didYouMean(callee.name, names),
        ],
        callee.start,
        callee.end,
      );
    }
    let found = targetId;
    if (abstract)
      throw catalogued(
        "E0701",
        "expr.superAbstract",
        [callee.name, this.typing().rec(declaredIn!).name],
        callee.start,
        callee.end,
      );
    // A template runs as this class's own copy of it, on this class's `this`.
    const original = copyOf !== undefined ? copyOf : found;
    const written = this.ctx.view().arenas.bodyOf(original);
    const concrete =
      this.typing().rec(this.ctx.st.self!.type).abstract !== true;
    let copied = (written.template === true || selfTyped(written)) && concrete;
    const classId = this.expecting().cls(this.ctx.st.self!.type).classId;
    if (copied) found = copyFor(this.ctx.tables(), classId, original);
    else if (concrete) {
      // So does one that takes over an object a disposer runs on the whole of.
      const whole = wholeOf(this.ctx.tables(), classId, original);
      copied = whole !== original;
      if (copied) found = whole;
    }
    this.bodyVisible(found, callee.name, callee);
    const flags = this.ctx.view().arenas.bodyOf(found).self!.clone();
    const mutable = flags.mutable;
    const owned = flags.owned === true;
    // Inside a closure, `super` borrows the `this` the closure captures.
    this.ctx.noteThis(callee.object);
    if (mutable && !this.ctx.st.closing && !this.ctx.st.self!.mutable) {
      throw withFixes(
        catalogued(
          "E0206",
          "expr.superReadOnly",
          [callee.name],
          callee.start,
          callee.end,
        ),
        this.thisMutFix(),
      );
    }
    // It may change any of this object's fields, as a method called on `this` may.
    if (mutable)
      this.ctx.exprsChangesThis("", `call '${callee.name}' on`, callee.object);
    this.ctx.types().set(callee.object, copied ? this.ctx.st.self!.type : base);
    if (owned) this.takesOver(callee.object, callee.name);
    return this.ctx.view().arenas.bodyOf(found);
  }

  // Inside an abstract class's code, its copies included, `this.name` naming one of its abstract
  // members is typed by the declaration, which each implementation's result is converted to.
  /** @throws {CompileError} */
  abstractDeclaration(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    table: "methods" | "getters",
  ): Ref<Body> | undefined {
    const owner = this.ctx.st.owner;
    if (
      e.object.kind !== "this" ||
      owner === undefined ||
      recOf(this.typing(), owner)?.abstract === undefined
    )
      return undefined;
    const declared = this.expecting().inheritedOf(owner, table, e.name);
    if (declared === undefined || declared.abstract === undefined)
      return undefined;
    return declared;
  }

  // The members of a type this body can reach, for suggesting one: an object's fields; a
  // class's fields, methods and accessors with its bases', those private or protected only where
  // accessible; an interface's or a Dyn's fields and methods.
  /** @throws {CompileError} */
  memberNames(this: Mut<this>, t: Type | undefined): string[] {
    if (t === undefined || typeof t === "string") return [];
    const r = this.typing().rec(t);
    if (r.kind === "ref") return this.memberNames(r.to);
    if (r.kind === "param") return this.memberNames(r.bound);
    if (r.kind === "dyn") return this.memberNames(r.of);
    let names: string[] = [];
    if (r.kind === "interface") {
      for (const f of r.fields) names.push(f.name);
      for (const m of r.methods) names.push(m.name);
      return names;
    }
    if (r.kind === "object") {
      for (const f of r.fields) names.push(f.name);
      return names;
    }
    if (!isClassType(this.typing(), t)) return names;
    let at: ClassId | undefined = this.expecting().cls(t).classId;
    while (at !== undefined) {
      const c: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      const declaring = c.type;
      const next = c.base;
      let members: [string, Access | undefined][] = [];
      for (const [name, body] of c.methods)
        members.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      for (const [name, body] of c.getters)
        members.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      for (const [name, body] of c.setters)
        members.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      const fields = this.typing().rec(declaring).fields.slice();
      for (const f of fields)
        if (this.expecting().accessible(f.access, declaring, f.name))
          names.push(shownName(f.name));
      for (const [name, access] of members)
        if (this.expecting().accessible(access, declaring, name))
          names.push(shownName(name));
      at = next;
    }
    return names;
  }

  // A class's static members, with its bases', for suggesting one.
  /** @throws {CompileError} */
  private staticNames(this: Mut<this>, c: ClassId): string[] {
    let names: string[] = [];
    let at: ClassId | undefined = c;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = this.ctx.view().arenas.classOf(at);
      const type = b.type;
      const next = b.base;
      let statics: [string, Access | undefined][] = [];
      for (const [name, body] of b.statics)
        statics.push([name, this.ctx.view().arenas.bodyOf(body).access]);
      let fields: [string, Access][] = [];
      for (const [name, f] of b.staticFields) fields.push([name, f.access]);
      for (const [name, access] of statics)
        if (this.expecting().accessible(access, type, name))
          names.push(shownName(name.replace(/^[gs]et /, "")));
      for (const [name, access] of fields)
        if (this.expecting().accessible(access, type, name))
          names.push(shownName(name));
      at = next;
    }
    return names;
  }

  // The class whose own fields include `name`: `t` itself or a base it embeds.
  declaring(this: Mut<this>, t: ClassType, name: string): ClassType {
    const r = this.typing().rec(t);
    for (const f of r.fields) if (f.name === name) return t;
    return r.base === undefined ? t : this.declaring(r.base, name);
  }

  // What an Option holds when it isn't empty.
  held(this: Mut<this>, option: UnionType): Type {
    const arg8586_1 = this.typing()
      .rec(option)
      .members.filter((m) => m !== "null");
    return this.ctx.tables().typing.unionType(arg8586_1);
  }

  // The binding a node names, by the node's id.
  localOfId(this: Mut<this>, id: usize): Ref<Local> | undefined {
    const arg9193_1 = this.ctx.held().locals.getById(id);
    return this.ctx.view().arenas.localOf(arg9193_1);
  }

  // Machine-applicable edit turning a `Ref<T>` parameter of the current body into `Mut<T>`.
  paramRefToMutFix(this: Mut<this>, id: LocalId): Fix[] {
    const local = this.ctx.view().arenas.localOf(id);
    if (!local.param) return [];
    const curId = this.ctx.checking();
    const arenas: Ref<Arenas> = this.ctx.view().arenas;
    const body = bodyOf(arenas, arenas.instanceOf(curId));
    if (
      body.start >= STD_BASE ||
      body.foreign === true ||
      body.rust !== undefined
    )
      return [];
    for (const p of body.params) {
      if (
        p.pattern.kind === "ident" &&
        p.pattern.name === local.name &&
        p.type !== undefined &&
        p.type.kind === "ref" &&
        p.type.name === "Ref"
      ) {
        return [
          {
            kind: "mut",
            message: `change parameter '${local.name}' from 'Ref' to 'Mut'`,
            edits: [
              { start: p.type.start, end: p.type.start + 3, text: "Mut" },
            ],
          },
        ];
      }
    }
    return [];
  }

  // Machine-applicable edit adding `this: Mut<this>` (or upgrading `this: Ref<this>`) on the current method.
  thisMutFix(this: Mut<this>): Fix[] {
    const curId = this.ctx.checking();
    const arenas: Ref<Arenas> = this.ctx.view().arenas;
    const body = bodyOf(arenas, arenas.instanceOf(curId));
    if (
      body.self === undefined ||
      body.self.constructor ||
      body.accessor === true ||
      body.signature === true ||
      body.start >= STD_BASE ||
      body.foreign === true
    )
      return [];
    if (body.self.explicit === true) {
      if (body.self.refAt !== undefined && body.self.refAt < STD_BASE) {
        return [
          {
            kind: "mut",
            message: "change 'this: Ref<this>' to 'this: Mut<this>'",
            edits: [
              { start: body.self.refAt, end: body.self.refAt + 3, text: "Mut" },
            ],
          },
        ];
      }
      return [];
    }
    const bodyStart = body.start;
    const bodyEnd = body.end;
    const hasParams = body.params.length > 0;
    const written = writtenSpan(this.ctx.view().files, {
      start: bodyStart,
      end: bodyEnd,
    });
    let fileSrc = "";
    let fileBase: usize = 0;
    let found = false;
    const fileCount = this.ctx.view().files.length;
    for (let fi: usize = 0; fi < fileCount; fi++) {
      const fBase = this.ctx.view().files[fi]!.base;
      const fLen = this.ctx.view().files[fi]!.src.length;
      if (written.start >= fBase && written.start < fBase + fLen) {
        fileSrc = this.ctx.view().files[fi]!.src;
        fileBase = fBase;
        found = true;
        break;
      }
    }
    if (!found) return [];
    const relStart = written.start - fileBase;
    const relEnd =
      written.end > fileBase && written.end - fileBase <= fileSrc.length
        ? written.end - fileBase
        : fileSrc.length;
    let depth: i64 = 0;
    let bracketDepth: i64 = 0;
    let i = relStart;
    while (i < relEnd) {
      const ch = fileSrc.charAt(i as i64);
      if (
        ch === "/" &&
        i + 1 < relEnd &&
        fileSrc.charAt((i + 1) as i64) === "/"
      ) {
        while (i < relEnd && fileSrc.charAt(i as i64) !== "\n") i++;
        continue;
      }
      if (
        ch === "/" &&
        i + 1 < relEnd &&
        fileSrc.charAt((i + 1) as i64) === "*"
      ) {
        i += 2;
        while (
          i + 1 < relEnd &&
          !(
            fileSrc.charAt(i as i64) === "*" &&
            fileSrc.charAt((i + 1) as i64) === "/"
          )
        )
          i++;
        i += 2;
        continue;
      }
      if (ch === '"' || ch === "'" || ch === "`") {
        const quote = ch;
        i++;
        while (i < relEnd) {
          const qc = fileSrc.charAt(i as i64);
          if (qc === "\\") {
            i += 2;
            continue;
          }
          i++;
          if (qc === quote) break;
        }
        continue;
      }
      if (
        ch === "=" &&
        i + 1 < relEnd &&
        fileSrc.charAt((i + 1) as i64) === ">"
      ) {
        i += 2;
        continue;
      }
      if (ch === "[") bracketDepth++;
      else if (ch === "]" && bracketDepth > 0) bracketDepth--;
      else if (bracketDepth === 0) {
        if (ch === "<") depth++;
        else if (ch === ">" && depth > 0) depth--;
        else if (ch === "(" && depth === 0) {
          const at = fileBase + i + 1;
          const text = hasParams ? "this: Mut<this>, " : "this: Mut<this>";
          return [
            {
              kind: "mut",
              message: "declare 'this: Mut<this>' on method",
              edits: [{ start: at, end: at, text }],
            },
          ];
        }
      }
      i++;
    }
    return [];
  }

  // How a place reads in a message, like `p.inner.x`.
  placeText(this: Mut<this>, e: Ref<Expr>): string {
    if (
      e.kind === "index" &&
      e.index.kind === "int" &&
      this.ctx.view().restStarts.has(e.object) &&
      e.object.kind === "member"
    )
      return `${this.placeText(e.object.object)}${restSuffix(this.ctx.tables().restStarts, e)}`;
    if (e.kind === "member" && this.ctx.view().restStarts.has(e))
      return `${this.placeText(e.object)}${restSuffix(this.ctx.tables().restStarts, e)}`;
    // The collection a class extending Map or Set embeds reads as the object itself.
    if (e.kind === "member" && e.name === EMBEDDED)
      return this.placeText(e.object);
    if (e.kind === "member")
      return /^\d+$/.test(e.name)
        ? `${this.placeText(e.object)}[${e.name}]`
        : `${this.placeText(e.object)}.${shownName(e.name)}`;
    if (e.kind === "index")
      return `${this.placeText(e.object)}[${indexText(e.index)}]`;
    if (e.kind === "nonNull") return `${this.placeText(e.expr)}!`;
    return e.kind === "ident" ? e.name : e.kind === "this" ? "this" : "(...)";
  }

  plainOf(this: Mut<this>, t: Type): Type {
    const r = recOf(this.typing(), t);
    if (
      r === undefined ||
      r.kind !== "param" ||
      r.concrete === undefined ||
      !valueParam(this.typing(), r)
    )
      return t;
    const concrete = r.concrete;
    const within = r.within !== undefined;
    return within ? concrete : this.ctx.tables().typing.lowerKeepingBrands(t);
  }

  private soaArrayIndex(this: Mut<this>, e: Ref<Expr>): Type | undefined {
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

  // The part of a type that keeps `===` from comparing its values. The walk asks whether each
  // class or data enum compares; each answer is found here, between walks, so the walk's
  // callback needn't lend 'this', and the walk is run again until it meets no class unanswered.
  /** @throws {CompileError} */
  unequalPart(this: Mut<this>, t: Type): Type | undefined {
    let known = new TypeMap<ClassType | VariantType, boolean>();
    while (true) {
      let missing: ClassType | VariantType | undefined = undefined;
      const part = this.typing().unequal(t, (c) => {
        const answer = known.get(c);
        if (answer !== undefined) return answer;
        if (missing === undefined) missing = c;
        return true;
      });
      const ask = missing;
      if (ask === undefined) return part;
      known.set(ask, this.comparesAsValue(ask));
    }
  }

  // Whether a class or a data enum's values compare: a class through its `equals`, an enum
  // when it derives Eq.
  /** @throws {CompileError} */
  private comparesAsValue(
    this: Mut<this>,
    t: ClassType | VariantType,
  ): boolean {
    if (rustClassOf(this.ctx.tables().typing, t) !== undefined) return false;
    const r = this.typing().rec(t);
    if (r.kind === "variant") {
      const named = r.enum;
      for (const en of this.ctx.enums().values())
        if (en.data !== undefined && en.data.name === named && en.data.eq)
          return true;
      return false;
    }
    const known = this.ctx.view().equalities.get(t as ClassType);
    if (known !== undefined) return true;
    const method = this.expecting().inheritedOf(
      t as ClassType,
      "methods",
      "equals",
    );
    if (method === undefined) return false;
    const methodId = method.bodyId;
    const selfMutable = method.self?.mutable === true;
    const selfOwned = method.self?.owned === true;
    const at = { start: method.start, end: method.end };
    const instance = this.ctx.instanceOf(methodId, undefined);
    const params = this.ctx.paramTypes(instance);
    const ar = recOf(this.typing(), params.length > 0 ? params[0] : undefined);
    const arTo =
      ar !== undefined && ar.kind === "ref" && !ar.mutable ? ar.to : undefined;
    const toClass =
      arTo !== undefined && kindOf(this.typing(), arTo) === "class";
    const shaped =
      !selfMutable &&
      !selfOwned &&
      params.length <= 1 &&
      arTo !== undefined &&
      (this.ctx.tables().typing.lower(arTo) ===
        this.ctx.tables().typing.lower(t) ||
        (toClass &&
          this.typing().derives(t as ClassType, arTo as ClassType))) &&
      this.ctx.returnOf(instance, at) === "boolean";
    if (!shaped)
      throw catalogued(
        "E0702",
        "expr.equalsShape",
        [this.typing().rec(t as ClassType).name],
        at.start,
        at.end,
      );
    this.ctx.tables().equalities.set(t as ClassType, instance);
    return true;
  }
}
