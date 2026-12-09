import { rustClassOf } from "./rust.fsh";
import { inheritedId, shownName, isLifetime } from "./classes.fsh";
import { unsatisfied } from "./interfaces.fsh";
import { CompileError, withFixes, type Fix } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type { Expr, ObjectProp, Param, Span, TypeNode } from "./parser.fsh";
import { made, missing } from "./match.fsh";
import { fields, COUNTED_UNLOCKED, interior } from "./resolve.fsh";
import { type ParamRecord, type FunctionRecord, type FutureType, SLEEP, YIELD_NOW, isInteger, isNumeric, bare as bareOf, type DynType, type SharedType, INTERIORS, type Method, isTypedName, typedSize, type TypedName, type Typing } from "./typing.fsh";
import type { ArrayType, GeneratorType, LiteralType, UnionType, ClassType, ClosureType, Field, ObjectType, RefType, RegexType, Type } from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { compile as compileRegex, parsePattern, RegexSyntaxError } from "./regex.fsh";
import { STD_BASE } from "./std.fsh";
import { stdModuleAt } from "./program.fsh";
import type { BodyId, ClassId, InstanceId, LocalId, Local, DynTable } from "./arenas.fsh";
import { literalValue } from "./narrow.fsh";
import { intoMember } from "./unions.fsh";
import { nextId } from "./nodes.fsh";
import { cloneExpr, cloneObjectProp, cloneParam, cloneTypeNode, idOfExpr } from "./rebuild.fsh";
import { typedNamed, refinementHolds, refinementWants, type BrandType } from "./typing.fsh";
import { type Call, type Context, TYPED_MEMBERS, armReturns, bangMark, constAssertion, floatInto, holdsPinned, holdsRefArray, interiorNamed, isArray, isObjectType, isRefType, joinedScope, kindOf, lentType, membersOf, nameText, propName, propertyHolds, propertyKey, recOf, refParamName, rootName, shownSource, stringLike, typedElement, writtenEmpty } from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { Calls } from "./calls.fsh";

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
  regexLiteral(this: Mut<this>, source: string, flags: string, at: Ref<Span>, shown: string = source): RegexType {
    try {
      const pattern = parsePattern(source, flags, this.ctx.tables().regex);
      compileRegex(pattern, this.ctx.tables().regex);
      return this.ctx.tables().typing.regexType(source, flags, pattern.captures, shown);
    } catch (err) {
      throw new CompileError("E0508", (err as RegexSyntaxError).message, at.start, at.end);
    }
  }

  // `new RegExp(pattern, flags?)` with both known while compiling is a regex like a literal's.
  /** @throws {CompileError} */
  private regexNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Type {
    if (list.length < 1 || list.length > 2) throw new CompileError("E0508", "'new RegExp' takes a pattern and optional flags", e.start, e.end);
    const known = list.map((a) => (a.kind === "string" ? a.value : a.kind === "template" && a.exprs.length === 0 ? a.quasis[0]! : undefined));
    if (known.some((k) => k === undefined)) {
      throw new CompileError("E0508", "a regex is compiled while compiling, so 'new RegExp' takes its pattern and flags as string literals; for a pattern known only when the program runs, Fish has no regex", e.start, e.end);
    }
    this.ctx.tables().regexNews.addId(e.id);
    return this.regexLiteral(known[0]!, (known.length > 1 ? known[1] : undefined) ?? "", e, shownSource(known[0]!));
  }

  // `new Uint8Array(...)` and its siblings: an empty one, n zeros, a copy of an array's elements,
  // or the elements an ArrayBuffer holds, which it takes, as every typed array owns its own.
  /** @throws {CompileError} */
  private typedNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, name: TypedName, list: Ref<Expr[]>): Type {
    const typed = this.ctx.tables().typing.typedArray(name);
    const element = this.typing().rec(typed).element;
    const at = { start: e.start, end: e.end };
    const usage = name === "ArrayBuffer" ? "'new ArrayBuffer(n)' takes its length in bytes" : `'new ${name}' takes a length, an array to copy, or an ArrayBuffer with an optional byte offset and length`;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    this.builtins().refuseSpread(list);
    if (list.length === 0) {
      const empty: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements: [], ...at };
      return this.typedAs(e, empty, typed);
    }
    const source: Ref<Expr> = list[0]!;
    const rest: usize = list.length - 1;
    if (rest > (name === "ArrayBuffer" ? 0 : 2)) throw new CompileError("E0504", usage, e.start, e.end);
    if (source.kind === "array" && rest === 0 && name !== "ArrayBuffer") return this.typedAs(e, cloneExpr(source), typed);
    const t = this.ctx.value(source);
    this.ctx.exprsState.once.add(source.id);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (isInteger(t) && rest === 0) {
      const length = this.builtins().arrayLength(source, false);
      const zero = this.typedZero(name, { start: source.start, end: source.end });
      const zeros = this.builtins().typedCall("array typed zeros", [length, zero], at);
      return this.typedAs(e, zeros, typed);
    }
    if (this.ctx.tables().typing.typedName(held) === "ArrayBuffer" && name !== "ArrayBuffer") {
      const size = BigInt(typedSize(name));
      const helper = `array from buffer ${typedElement(this.typing(), element)}`;
      const offset = rest >= 1 ? this.builtins().arrayLength(list[1]!, false) : this.intAt(0n, at);
      const count = rest >= 2 ? this.builtins().arrayLength(list[2]!, false) : this.intAt(-1n, at);
      const bytes = this.intAt(size, at);
      const label: Expr = { id: nextId(this.ctx.tables().ids), kind: "string", value: name, ...at };
      const made = this.builtins().typedCall(helper, [cloneExpr(source), offset, count, bytes, label], at);
      return this.typedAs(e, made, typed);
    }
    if (isArray(this.typing(), held) && rest === 0 && name !== "ArrayBuffer") {
      const inner = this.typing().rec(held).element;
      const got = this.ctx.tables().typing.lower(inner);
      if (got !== element) throw new CompileError("E0101", `'new ${name}' copies elements of type '${this.typing().show(element)}', not '${this.typing().show(got)}'; convert them first, as in 'xs.map((x) => x as ${this.typing().show(element)})'${floatInto(got, element)}`, source.start, source.end);
      const callId = nextId(this.ctx.tables().ids);
      const memberId = nextId(this.ctx.tables().ids);
      const sliced: Expr = { id: callId, kind: "call", callee: { id: memberId, kind: "member", object: cloneExpr(source), name: "slice", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
      return this.typedAs(e, sliced, typed);
    }
    throw new CompileError("E0504", usage, e.start, e.end);
  }

  // `e` rewritten as `to`, which makes a typed array's elements, typed as that typed array.
  /** @throws {CompileError} */
  typedAs(this: Mut<this>, e: Ref<Expr>, to: Expr, typed: ArrayType, mapped = false): Type {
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
    if (mapped && element !== undefined && isNumeric(element) && !this.ctx.tables().typing.fits(t, typed)) {
      throw new CompileError("E0101", `'${name}.from' holds elements of type '${this.typing().show(want)}', and this function gives '${this.typing().show(element)}'; convert what it gives, as in '(x) => (...) as ${this.typing().show(want)}'${floatInto(element, want)}`, e.start, e.end);
    }
    this.ctx.coerceAs(made, t, typed, "type ", " is not assignable to type ", "");
    return typed;
  }

  intAt(this: Mut<this>, value: bigint, at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "int", value, start: at.start, end: at.end };
  }

  // A zero of a typed array's element, which picks the helper's instance.
  private typedZero(this: Mut<this>, name: TypedName, at: Ref<Span>): Expr {
    const span = { start: at.start, end: at.end };
    const typed = this.ctx.tables().typing.typedArray(name);
    const element = this.typing().rec(typed).element;
    return { id: nextId(this.ctx.tables().ids), kind: "as", expr: { id: nextId(this.ctx.tables().ids), kind: "int", value: 0n, ...span }, type: { id: nextId(this.ctx.tables().ids), kind: "ref", name: this.typing().show(element), args: [], ...span }, ...span };
  }

  // A fresh object literal's literal properties take the number types of the fields they meet,
  // in nested literals too; the literal's type is then made again from its properties.
  // The part of an object literal that gives its field `name`: the last that has it, by its
  // place. A spread of an object-typed parameter has its bound's fields, each instance being
  // checked with its own.
  winner(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, name: string): usize | undefined {
    for (let i = e.props.length; i > 0; i--) if (this.givesField(e.props[i - 1]!, name)) return i - 1;
    return undefined;
  }

  private givesField(this: Mut<this>, q: Ref<ObjectProp>, name: string): boolean {
    if (q.kind === "property") return propertyKey(q) === name;
    if (q.kind === "shorthand") return q.name === name;
    if (q.kind !== "spread") return false;
    const t = this.ctx.held().types.get(q.value)!;
    const low = this.expecting().heldBy(t)!;
    const lr = recOf(this.typing(), low);
    const param = lr !== undefined && lr.kind === "param";
    const bound = lr !== undefined && lr.kind === "param" ? lr.bound : undefined;
    const bounded = kindOf(this.typing(), bound) === "object";
    const source = bounded ? bound! : low;
    if (typeof source === "string" || (!bounded && param)) return true;
    return this.typing().field(source, name) !== undefined;
  }

  // Each side of a `?:` that has a type meets `to` on its own.
  /** @throws {CompileError} */
  coerceSides(this: Mut<this>, e: Ref<Extract<Expr, { kind: "conditional" }>>, to: Type, message: string): void {
    const then = this.ctx.held().types.has(e.then);
    const otherwise = this.ctx.held().types.has(e.else);
    if (then) {
      this.ctx.coercions().delete(e.then);
      const arg9078_1 = this.ctx.held().types.get(e.then)!;
      this.ctx.coerce(e.then, arg9078_1, to, message);
    }
    if (otherwise) {
      this.ctx.coercions().delete(e.else);
      const arg9116_1 = this.ctx.held().types.get(e.else)!;
      this.ctx.coerce(e.else, arg9116_1, to, message);
    }
  }

  // Marks a narrowed variable compared with `null` or a literal to be read as declared; false when
  // there is none.
  asDeclared(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): boolean {
    const left = this.asDeclaredSide(e.left, e.right);
    const right = this.asDeclaredSide(e.right, e.left);
    return left || right;
  }

  private asDeclaredSide(this: Mut<this>, side: Ref<Expr>, other: Ref<Expr>): boolean {
    const plain = writtenEmpty(other, this.ctx.locals()) || literalValue(other) !== undefined;
    const local = side.kind === "ident" ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(side.id)) : undefined;
    if (local === undefined || !plain || this.ctx.held().types.get(side) === local.type || this.ctx.narrowed(local.localId) === undefined) return false;
    this.ctx.exprsState.asDeclared.add(side.id);
    return true;
  }

  // A value meeting a reference is lent rather than handed over. A place is lent where it
  // lives, so it must be exactly the type borrowed; a temporary is converted first. Lending
  // mutably needs a place that could be assigned.
  /** @throws {CompileError} */
  borrow(this: Mut<this>, given: Ref<Expr>, type: Type, to: RefType, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.borrowNow(now, type, to, message);
    else this.borrowNow(given, type, to, message);
  }

  /** @throws {CompileError} */
  private borrowNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: RefType, message: string): void {
    // A `?:` choosing between places lends whichever it chooses, where it lives.
    if (e.kind === "conditional" && ((this.ctx.held().types.has(e.then) && this.builtins().rooted(e.then)) || (this.ctx.held().types.has(e.else) && this.builtins().rooted(e.else)))) {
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
    if ((e.kind === "object" || e.kind === "array") && !this.ctx.tables().typing.fits(type, this.typing().rec(to).to)) {
      this.ctx.coerce(e, type, this.typing().rec(to).to, message);
      type = this.ctx.held().coercions.get(e) ?? this.ctx.held().types.get(e)!;
    }
    // A narrowed variable lent mutably is lent whole, as declared.
    const lent = e.kind === "ident" && this.typing().rec(to).mutable ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(e.id)) : undefined;
    const lentType = lent !== undefined ? lent.type : undefined;
    const lentId = lent !== undefined ? lent.localId : undefined;
    // Lent as the member a check narrowed it to, it keeps that member, and the check holds.
    if (lentType !== undefined && lentId !== undefined && !this.typing().holdsRef(lentType) && this.ctx.tables().typing.sameLowered(lentType, this.typing().rec(to).to)) {
      this.ctx.lendsWhole(lentId, e);
      this.ctx.types().set(e, lentType);
      type = lentType;
    }
    // So is a narrowed field.
    const storedWhole = e.kind === "member" && this.typing().rec(to).mutable && this.isNarrowedField(e) ? this.stored(e) : undefined;
    const whole = storedWhole !== undefined ? this.ctx.tables().typing.unfolded(storedWhole) : undefined;
    if (whole !== undefined && this.ctx.tables().typing.sameLowered(whole, this.typing().rec(to).to)) {
      this.ctx.instance().narrowedFields?.delete(e);
      this.ctx.types().set(e, whole);
      type = whole;
    }
    const exact = this.ctx.tables().typing.sameLowered(type, this.typing().rec(to).to);
    // A type that holds itself may lend a part of a parameter's value as the parameter's type,
    // which each instance checks against the type it is made for.
    const part = this.ctx.tables().typing.partOfItself(type, this.typing().rec(to).to);
    if (!exact && !part && !this.ctx.tables().typing.fits(type, this.typing().rec(to).to)) throw new CompileError("E0101", message, e.start, e.end);
    const unlocked = this.typing().rec(to).mutable ? this.ctx.tables().typing.unlocks(type, this.typing().rec(to).to) : undefined;
    if (unlocked !== undefined) throw new CompileError("E0206", `'${unlocked}' is read-only here, so it can't be lent mutably as '${this.typing().show(this.typing().rec(to).to)}', which could change it`, e.start, e.end);
    const through = this.typing().rec(to).mutable ? this.receivers().copied(e) : undefined;
    if (through !== undefined) throw new CompileError("E0206", `can't lend this mutably through '${through}', which would lend a copy; check '!== null' first and lend the variable`, e.start, e.end);
    if (this.typing().rec(to).mutable && this.receivers().readCopy(e)) throw new CompileError("E0211", "this is part of a value read through a Dyn, which gives a copy, so lending it mutably would change only the copy; change it through a method", e.start, e.end);
    // A shared borrow of anything but such a place lends a copy, but a mutable one of anything
    // that isn't a temporary must reach the place.
    if (this.typing().rec(to).mutable && this.builtins().rooted(e)) {
      if (!this.ctx.place(e) || !this.inPlace(e, to)) {
        throw new CompileError("E0101", `${message}: only a place holding exactly '${this.typing().show(this.typing().rec(to).to)}' can be lent mutably`, e.start, e.end);
      }
      this.ctx.changeable(e, "mutably borrow", false);
    }
    this.ctx.coercions().set(e, to);
  }

  // Whether an `as` that only widens, or a `satisfies`, hands on a `?:` its operand chooses, through
  // any further such wrappers or `unsafe { }`.
  handsOnChoice(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "as" && (constAssertion(e) || !this.widening(e))) return false;
    if (e.kind !== "as" && e.kind !== "satisfies") return false;
    return this.choiceUnder(e.expr);
  }

  // Whether a `?:` is under any widening `as`, `satisfies` or `unsafe { }` wrappers.
  private choiceUnder(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.choiceUnderNow(now) : this.choiceUnderNow(given);
  }

  private choiceUnderNow(this: Mut<this>, inner: Ref<Expr>): boolean {
    if (inner.kind === "unsafe" || inner.kind === "satisfies") return this.choiceUnder(inner.expr);
    if (inner.kind === "as" && !constAssertion(inner) && this.widening(inner)) return this.choiceUnder(inner.expr);
    return inner.kind === "conditional";
  }

  // Whether an `as` widens, rather than converting a number, a bigint or a pointer or checking
  // a union's tag.
  private widening(this: Mut<this>, e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>): boolean {
    const [from, to] = [this.ctx.held().coercions.get(e.expr) ?? this.ctx.held().types.get(e.expr), this.ctx.held().types.get(e)];
    if (from !== undefined && to !== undefined && kindOf(this.typing(), from) === "union" && from !== to && !this.ctx.tables().typing.fits(from, to)) return false;
    return to !== undefined && !isNumeric(to) && to !== "bigint" && kindOf(this.typing(), to) !== "pointer";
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
    const local = e.kind === "ident" ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(e.id)) : undefined;
    const ref = recOf(this.typing(), type);
    const held = ref?.kind === "ref" ? ref.to : type;
    if (local !== undefined && local.type !== type && kindOf(this.typing(), held) === "union") return false;
    // A field narrowed to one member lives inside its union, where it is stored as declared.
    const declared = this.ctx.instance().narrowedFields?.get(e);
    if (declared !== undefined) {
      if (kindOf(this.typing(), type) === "union") return false;
      const storedHere = this.stored(e);
      const unfolded = this.ctx.tables().typing.unfolded(storedHere);
      if (this.ctx.tables().typing.lower(unfolded) !== this.ctx.tables().typing.lower(declared)) return false;
    }
    // A field read through a type parameter may be stored as a different type by the concrete
    // type; at a definition, where nothing is concrete, each instance decides.
    if (e.kind === "member" && declared === undefined) {
      const stored = this.stored(e);
      if (this.ctx.tables().typing.lower(stored) !== this.ctx.tables().typing.lower(type)) return false;
    }
    return typeof type !== "string" && this.typing().kindOf(type) === "ref" ? this.ctx.tables().typing.fits(type, to) : (this.ctx.tables().typing.sameLowered(type, this.typing().rec(to).to) && this.ctx.tables().typing.sameLowered(this.typing().rec(to).to, type)) || this.ctx.tables().typing.partOfItself(type, this.typing().rec(to).to);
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
    const lives = root === "this" || (root !== undefined && this.ctx.depthOf(root) <= this.ctx.depthOf(target.localId));
    if (!lives || !this.ctx.place(e) || !this.inPlace(e, to)) {
      throw new CompileError("E0204", `'${target.name}' can only be pointed at a variable, or a field of one, declared in its own scope or an enclosing one, so that it lives as long as '${target.name}'`, e.start, e.end);
    }
  }

  // Whether `e` reads or pops an element of an array of references declared in the target's
  // scope or an enclosing one: the element lives as long as what the array borrows.
  private elementOutlives(this: Mut<this>, target: Ref<Local>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull") return this.elementOutlives(target, e.expr);
    if (e.kind === "index") return this.arrayOutlives(target, e.object);
    if (e.kind === "call" && e.callee.kind === "member" && ["pop", "at", "find", "findLast", "shift"].includes(e.callee.name)) return this.arrayOutlives(target, e.callee.object);
    return false;
  }

  private arrayOutlives(this: Mut<this>, target: Ref<Local>, elements: Ref<Expr>): boolean {
    if (!holdsRefArray(this.typing(), this.ctx.held().types.get(elements)!)) return false;
    const held = this.rootLocal(elements);
    return held === "this" || (held !== undefined && this.ctx.depthOf(held) <= this.ctx.depthOf(target.localId));
  }

  // The binding a place is a field of, through member reads that aren't getters, or `this`.
  private rootLocal(this: Mut<this>, e: Ref<Expr>): LocalId | "this" | undefined {
    if (e.kind === "member" && !this.ctx.held().calls.has(e)) return this.rootLocal(e.object);
    if (e.kind === "this") return "this";
    return e.kind === "ident" ? this.ctx.held().locals.getById(e.id) : undefined;
  }

  // The member holding references an object literal meeting a union goes into: the one object
  // member whose literal fields its literal properties all match, as a tag picks it.
  lentMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, to: UnionType): ObjectType | undefined {
    const members = this.typing().rec(to).members.slice();
    let found: ObjectType[] = [];
    for (const m of members) if (isObjectType(this.typing(), m) && this.typing().holdsRef(m) && this.literalsMatch(e, m)) found.push(m);
    return found.length === 1 ? found[0]! : undefined;
  }

  // Whether an object literal's properties give each literal field of `m` its value.
  private literalsMatch(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, m: ObjectType): boolean {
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
  lendFields(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, to: ObjectType, message: string): Type {
    const own = this.ctx.held().types.get(e)!;
    if (!isObjectType(this.typing(), own)) return own;
    const fields = this.typing().rec(own).fields.slice();
    let lent: Field[] = [];
    for (const f of fields) lent.push(this.lentField(e, to, f, message));
    const type = this.ctx.tables().typing.objectType(lent);
    this.ctx.types().set(e, type);
    return type;
  }

  /** @throws {CompileError} */
  private lentField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>, to: ObjectType, f: Ref<Field>, message: string): Field {
    const want = this.typing().field(to, f.name)?.type;
    const i = this.winner(e, f.name);
    if (want === undefined || i === undefined || e.props[i]!.kind === "spread" || !this.typing().holdsRef(want) || this.ctx.tables().typing.fits(f.type, want)) return { ...f };
    this.lendProp(e.props[i]!, want, message);
    return { ...f, type: want };
  }

  /** @throws {CompileError} */
  private lendProp(this: Mut<this>, p: Ref<ObjectProp>, want: Type, message: string): void {
    if (p.kind === "property") {
      const t = this.ctx.held().types.get(p.value)!;
      this.ctx.coerce(p.value, t, want, message);
      return;
    }
    if (p.kind !== "shorthand") return;
    // A shorthand lends its variable where it lives, so only as exactly what it holds.
    const held = this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(p.id))!.type;
    const wr = recOf(this.typing(), want);
    const to = wr !== undefined && wr.kind === "ref" && !wr.mutable ? wr.to : undefined;
    if (to === undefined || this.ctx.tables().typing.lower(held) !== this.ctx.tables().typing.lower(to)) {
      throw new CompileError("E0101", `${message}: write '${p.name}: ${p.name}' to lend '${p.name}' here`, p.start, p.end);
    }
  }

  // An object literal builds a class it is declared as, without its constructor, when it
  // gives every field and the class has no field hidden from it. Nested literals may build
  // the classes of nested fields.
  /** @throws {CompileError} */
  builds(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.buildsNow(now, type, to) : this.buildsNow(given, type, to);
  }

  /** @throws {CompileError} */
  private buildsNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: Type): boolean {
    const c = recOf(this.typing(), to);
    if (e.kind !== "object" || typeof type === "string" || c?.kind !== "class") return false;
    this.expecting().cls(to as ClassType);
    for (const f of this.typing().allFields(to as ClassType)) {
      if ((f.access ?? "public") !== "public") {
        throw new CompileError("E0709", `an object literal can't build '${c.name}' because '${f.name}' is ${f.access ?? "public"}; use 'new'`, e.start, e.end);
      }
      const given = this.typing().field(type, f.name);
      if ((given === undefined)) {
        throw new CompileError("E0101", `property '${f.name}' is missing in type '${this.typing().show(type)}' but required in type '${c.name}'`, e.start, e.end);
      }
      const prop = e.props.find((p) => p.kind === "property" && p.key === f.name);
      if (!this.ctx.tables().typing.fits(given.type, f.type) && !(prop?.kind === "property" && this.builds(prop.value, given.type, f.type))) {
        const start = prop !== undefined ? prop.start : e.start;
        const end = prop !== undefined ? prop.end : e.end;
        throw new CompileError("E0101", `type '${this.typing().show(given.type)}' is not assignable to type '${this.typing().show(f.type)}'`, start, end);
      }
    }
    return true;
  }

  /** @throws {CompileError} */
  excessNow(this: Mut<this>, e: Ref<Expr>, to: Type): void {
    to = this.typing().unfold(to);
    if (e.kind !== "object" || typeof to === "string" || this.typing().isUnknown(to)) return;
    // Against a union, a name no member has is excess, and the literal is checked as the one
    // member that has all its names, when one does.
    const u = this.typing().rec(to);
    if (u.kind === "union") {
      let objects: Exclude<Type, string>[] = [];
      for (const member of u.members) {
        const t = this.typing().unfold(member);
        const m = recOf(this.typing(), t);
        if (typeof t !== "string" && (m?.kind === "object" || m?.kind === "class")) objects.push(t);
      }
      if (objects.length === 0) return;
      let whole: Exclude<Type, string>[] = objects.slice();
      for (const p of e.props) {
        if (p.kind === "spread") continue;
        const name = propName(p);
        if (!objects.some((m) => this.typing().field(m, name) !== undefined)) {
          throw new CompileError("E0101", `object literal may only specify known properties, and '${name}' does not exist in type '${this.typing().show(to)}'`, p.start, p.end);
        }
        whole = whole.filter((m) => this.typing().field(m, name) !== undefined);
      }
      if (whole.length === 1) this.ctx.excess(e, whole[0]!);
      return;
    }
    for (const p of e.props) {
      // A spread's fields aren't checked as excess, as in TypeScript.
      if (p.kind === "spread") continue;
      const name = propName(p);
      const found = this.typing().field(to, name);
      if (found === undefined) {
        throw new CompileError("E0101", `object literal may only specify known properties, and '${name}' does not exist in type '${this.typing().show(to)}'`, p.start, p.end);
      }
      if (p.kind === "property") this.ctx.excess(p.value, found.type);
    }
  }

  // Properties are checked in source order, which is the order they run in.
  // `{ ...a, x: 1, ...b }`: the fields of each part in order, a later one replacing an earlier one
  // of its name. A spread takes an object's fields, or an instance's public ones.
  /** @throws {CompileError} */
  objectSpread(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): Type {
    let merged = new Map<string, Field>();
    let written = new Set<string>();
    // The spread a field comes from, when that spread copies a place rather than taking over a
    // value made for it.
    let copied = new Map<string, ObjectProp>();
    for (const p of e.props) {
      if (p.kind !== "spread") {
        const f = this.property(p);
        if (written.has(f.name)) throw new CompileError("E0402", `duplicate property '${f.name}'`, p.start, p.end);
        written.add(f.name);
        merged.delete(f.name);
        copied.delete(f.name);
        merged.set(f.name, f);
        continue;
      }
      const t = this.ctx.value(p.value);
      const arg9532_1 = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const low = this.ctx.tables().typing.lowerKeepingBrands(arg9532_1);
      // An object-typed parameter stands for any type with its fields, which its bound names.
      const lr = recOf(this.typing(), low);
      const br = lr?.kind === "param" ? recOf(this.typing(), lr.bound) : undefined;
      const heldType = br?.kind === "object" ? (lr as ParamRecord).bound! : low;
      const held = recOf(this.typing(), heldType);
      if (held === undefined || (held.kind !== "object" && held.kind !== "class") || this.typing().isTuple(heldType)) {
        throw new CompileError("E0119", `'...' in an object literal spreads an object or an instance, not '${this.typing().show(t)}'`, p.start, p.end);
      }
      if (this.typing().holdsRef(heldType)) throw unsupported("spreads of values holding references", p);
      if ((rustClassOf(this.ctx.tables().typing, heldType) !== undefined)) throw new CompileError("E1004", `a Rust '${rustClassOf(this.ctx.tables().typing, heldType)!.name}' has no fields Fish can read, so it can't be spread; call its methods for what it holds`, p.start, p.end);
      const place = this.copiesPlace(p.value);
      // A value made for the spread is taken apart field by field, which would skip its disposer,
      // and so is a place a `?:`, `??` or `match` gives, which the choice moves.
      if (this.ctx.tables().typing.disposable(heldType) && !this.copiesPlace(p.value, true)) {
        const name = this.typing().show(heldType);
        throw new CompileError("E0214", `this spread would take apart ${place ? `the '${name}' this choice moves` : `a new '${name}'`}, but '${name}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; put it in a variable and spread that, which copies its fields`, p.start, p.end);
      }
      const parts = held.kind === "class" ? this.typing().allFields(heldType as ClassType).filter((f) => (f.access ?? "public") === "public") : held.fields;
      for (const f of parts) {
        merged.delete(f.name);
        merged.set(f.name, { name: f.name, type: f.type });
        if (place) copied.set(f.name, cloneObjectProp(p));
        else copied.delete(f.name);
      }
    }
    // A spread of a place copies the fields it gives, which must be ones a clone may copy; its
    // Dyns copy one by one, as an array method's elements do.
    for (const [name, p] of copied) this.receivers().clonable(merged.get(name)!.type, { start: p.start, end: p.end }, undefined, true);
    return this.ctx.tables().typing.objectType([...merged.values()]);
  }

  // Whether a value may be a place's, which taking it copies: a place, or any branch of `!`,
  // `?:`, `??` or a `match` giving one, a match arm's block through its `return`s. A place here
  // is what codegen copies rather than takes over: any field read but a getter's, a shared
  // value's copy or one the runtime computes, through unions and optional chains too.
  // With `direct`, whether it is a place itself, not one a choice gives: a choice moves the place
  // it gives.
  private copiesPlace(this: Mut<this>, e: Ref<Expr>, direct: boolean = false): boolean {
    // A reference, whatever gives it, is read where its value lives; an assignment gives its
    // target's value.
    const given = this.ctx.held().types.get(e);
    if ((given !== undefined && isRefType(this.typing(), given)) || e.kind === "assign") return true;
    if (e.kind === "nonNull" || (e.kind === "as" && kindOf(this.typing(), this.ctx.held().coercions.get(e.expr) ?? this.ctx.held().types.get(e.expr)) === "union" && !this.ctx.tables().typing.fits(this.ctx.held().coercions.get(e.expr) ?? this.ctx.held().types.get(e.expr)!, given!))) return this.copiesPlace(e.expr, direct);
    if (direct && (e.kind === "conditional" || e.kind === "match" || (e.kind === "binary" && e.op === "??"))) return false;
    if (e.kind === "conditional") return (this.ctx.held().types.has(e.then) && this.copiesPlace(e.then)) || (this.ctx.held().types.has(e.else) && this.copiesPlace(e.else));
    if (e.kind === "binary" && e.op === "??") return this.copiesPlace(e.left) || this.copiesPlace(e.right);
    if (e.kind === "match") return e.arms.some((a) => (a.body.kind === "block" ? armReturns(a.body).some((x) => this.copiesPlace(x)) : this.copiesPlace(a.body)));
    if (e.kind === "member") return !this.ctx.held().calls.has(e) && !this.ctx.copiesOut().has(e) && !this.ctx.view().computed.has(e);
    if (e.kind === "index") return this.receivers().element(e);
    return e.kind === "ident" || e.kind === "this";
  }

  /** @throws {CompileError} */
  property(this: Mut<this>, p: Ref<ObjectProp>): Field {
    const field = this.propertyField(p);
    // A generic function value is held as it is, captures nothing, and is called by name.
    const fr = recOf(this.typing(), field.type);
    if (fr?.kind === "closure" && (fr.generic !== undefined)) return field;
    // A value for a field the object's type holds a Dyn in is boxed into it.
    const boxed = p.kind === "property" ? this.ctx.exprsState.wanted.get(p.value) : undefined;
    // `null`, or an Option, already is what an optional Dyn field holds.
    const plain = this.ctx.tables().typing.lower(field.type);
    const already = plain === "null" || (typeof plain !== "string" && this.typing().kindOf(plain) === "union") || (boxed !== undefined && plain === this.ctx.tables().typing.lower(boxed));
    if (p.kind === "property" && boxed !== undefined && typeof boxed !== "string" && kindOf(this.typing(), boxed) === "dyn" && !already) {
      this.ctx.coerceAs(p.value, field.type, boxed, "type ", " is not assignable to type ", "");
      return { ...field, type: boxed };
    }
    // An arrow written for a field the object's type stores a callable in is boxed into it.
    const want = p.kind === "property" ? this.ctx.exprsState.wanted.get(p.value) : undefined;
    if (p.kind === "property" && typeof field.type !== "string" && this.typing().kindOf(field.type) === "closure" && (want !== undefined) && this.expecting().isCallable(want)) {
      this.ctx.coerceAs(p.value, field.type, want, "type ", " is not assignable to type ", "");
      return { ...field, type: want };
    }
    // With no type to say which, a sync arrow is stored as a callable of its own signature.
    const fn = recOf(this.typing(), field.type);
    if (fn?.kind === "closure" && p.kind === "property" && kindOf(this.typing(), fn.returns) !== "future") {
      const names = fn.params.map((_, i) => `p${i}`);
      const signature: FunctionRecord = fn.throws !== undefined ? { kind: "function", name: fn.name, names, params: fn.params.slice(), returns: fn.returns, throws: fn.throws, fields: [] } : { kind: "function", name: fn.name, names, params: fn.params.slice(), returns: fn.returns, fields: [] };
      const own = this.ctx.tables().typing.callableFrom(signature);
      this.ctx.coerceAs(p.value, field.type, own, "type ", " is not assignable to type ", "");
      return { ...field, type: own };
    }
    if (typeof field.type !== "string" && this.typing().kindOf(field.type) === "closure") throw unsupported("functions stored in objects", p);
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
      return { name: nameText(p.key)!, type: widened };
    }
    if (p.kind !== "shorthand") {
      throw unsupported(p.kind === "spread" ? "spread elements" : p.kind === "method" ? "methods in object literals beside a spread or a computed key" : "accessors in object literals beside a spread or a computed key", p);
    }
    if ((p.default !== undefined)) throw new CompileError("E0004", "'=' in an object literal is only valid in a destructuring pattern", p.start, p.end);
    // A shorthand reads its variable like a name does: within its switch case, narrowed, and
    // widened from an enum member to the enum like any property.
    const localId = this.ctx.lookup(p.name, { ...p });
    if (localId === undefined) throw new CompileError("E0401", `cannot find name '${p.name}'${didYouMean(p.name, this.ctx.names(p.start))}`, p.start, p.end);
    const localType = this.ctx.view().arenas.localOf(localId).type;
    if (!this.ctx.reachable(localId)) {
      throw new CompileError("E0403", `'${p.name}' is declared in another case of this switch, which jumping straight here skips; declare it before the switch`, p.start, p.end);
    }
    if (this.ctx.tables().session.plain === true) this.ctx.locals().setId(p.id, localId);
    else this.ctx.locals().set({ ...p }, localId);
    const narrowed = this.ctx.narrowed(localId);
    const js = this.typing().jsRead(localType, narrowed);
    if (js === "one") {
      const readAs = this.ctx.narrowed(localId)!;
      throw new CompileError("E1005", `'${p.name}' is read out of JS as a '${this.typing().show(readAs)}' here; write '${p.name}: ${p.name}'`, p.start, p.end);
    }
    if (js === "several") return { name: p.name, type: this.stillJs(localType) };
    const read = this.ctx.narrowed(localId);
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
    return u?.kind === "union" ? u.members.find((t) => this.typing().isPlainJs(t))! : t;
  }

  // The type of what an assignment replaces: a `let` variable, or a field inside one.
  // `const` is deeply immutable, so no field of a constant can change.
  // The type an assignment stores. Through an accessor that is the setter's parameter, and
  // an assignment that also reads, like `+=`, needs the getter too.
  /** @throws {CompileError} */
  assignable(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    const now = this.ctx.tables().rewrites.rewritten(target);
    return now !== undefined ? this.assignableWritten(target, now, reads) : this.assignableWritten(target, target, reads);
  }

  // The place a write changes is what it names, through a `!`.
  /** @throws {CompileError} */
  private assignableWritten(this: Mut<this>, target: Ref<Expr>, written: Ref<Expr>, reads: boolean): Type {
    if (written.kind !== "nonNull") return this.assignableAt(target, written, reads);
    const now = this.ctx.tables().rewrites.rewritten(written.expr);
    return now !== undefined ? this.assignableAt(target, now, reads) : this.assignableAt(target, written.expr, reads);
  }

  /** @throws {CompileError} */
  private assignableAt(this: Mut<this>, target: Ref<Expr>, place: Ref<Expr>, reads: boolean): Type {
    const outer = this.ctx.exprsState.writing;
    const updating = this.ctx.exprsState.updating;
    this.ctx.exprsState.writing = target.id;
    this.ctx.exprsState.updating = reads ? place.id : undefined;
    try {
      const type = this.assignableTo(target, reads);
      // A field narrowed to one member, read and written back as `+=` does, keeps that member in
      // its union's payload; any other write is of the place as declared.
      const declared = reads ? this.ctx.instance().narrowedFields?.get(place) : undefined;
      const kept = declared === undefined ? undefined : this.ctx.narrowedField(place);
      const stored = kept !== undefined && kindOf(this.typing(), kept) !== "union" ? this.stored(place) : undefined;
      const storedUnfolded = kept !== undefined && stored !== undefined ? this.ctx.tables().typing.unfolded(stored) : undefined;
      const storedLow = storedUnfolded !== undefined ? this.ctx.tables().typing.lower(storedUnfolded) : undefined;
      if (kept !== undefined && storedLow !== undefined && storedLow === this.ctx.tables().typing.lower(declared!)) {
        this.ctx.types().set(place, kept);
        return kept;
      }
      this.ctx.instance().narrowedFields?.delete(place);
      if (reads && this.ctx.view().jsMembers.has(target)) throw unsupported("compound assignments to a package's properties", target);
      return type;
    } finally {
      this.ctx.exprsState.writing = outer;
      this.ctx.exprsState.updating = updating;
    }
  }

  // Whether a `!` is on a value that can't be empty, decided where the `!` is first checked and
  // marked there. Only `null` itself is always empty.
  /** @throws {CompileError} */
  redundant(this: Mut<this>, e: Ref<Extract<Expr, { kind: "nonNull" }>>, given: Type): boolean {
    if (this.redundantMark(e) === undefined) this.ctx.asWritten();
    const known = this.redundantMark(e);
    if (known !== undefined) return known;
    const held = isRefType(this.typing(), given) ? this.typing().rec(given).to : given;
    if (held === "null") throw new CompileError("E0108", "'!' takes the value out of an Option, and this is a 'null', which is always empty", e.start, e.end);
    const redundant = !this.typing().isOption(held);
    const now = this.ctx.tables().rewrites.rewritten(e);
    const marked: Expr = now !== undefined && now.kind === "nonNull" ? { ...now, redundant } : { ...e, redundant };
    this.ctx.tables().rewrites.replace(e, marked);
    return redundant;
  }

  // Whether a `!` was marked redundant, as checking has it so far.
  private redundantMark(this: Mut<this>, e: Ref<Expr>): boolean | undefined {
    const now = this.ctx.tables().rewrites.rewritten(e);
    return now !== undefined ? bangMark(now) : bangMark(e);
  }

  /** @throws {CompileError} */
  private assignableTo(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    // Only a `!` that can't fail is a place: the place it is written on.
    if (target.kind === "nonNull") {
      const type = this.assignableTo(target.expr, reads);
      if (!this.redundant(target, this.ctx.held().types.get(target.expr)!)) throw new CompileError("E0003", "can only assign to a variable or a field", target.start, target.end);
      this.ctx.types().set(target, this.ctx.held().types.get(target.expr)!);
      return type;
    }
    this.calls().untuple(target);
    const now = this.ctx.tables().rewrites.rewritten(target);
    return now !== undefined ? this.assignableToNow(now, reads) : this.assignableToNow(target, reads);
  }

  /** @throws {CompileError} */
  private assignableToNow(this: Mut<this>, target: Ref<Expr>, reads: boolean): Type {
    if (target.kind === "ident" && this.ctx.lookup(target.name, undefined) === undefined && this.ctx.tables().cGlobals.has(target.name)) return this.ctx.cGlobal(target, true);
    if ((target.kind === "member" || target.kind === "index") && target.object.kind === "ident") this.ctx.exprsState.objects.add(target.object.id);
    const setter = target.kind === "member" ? this.accessor(target) : undefined;
    const over = target.kind === "member" ? this.ctx.held().types.get(target.object) : undefined;
    if (target.kind === "member" && over !== undefined && this.expecting().jsonValue(over)) {
      throw new CompileError("E0502", `a 'Json' value's properties are read, not written; narrow it with 'instanceof Map' and call 'set', as in 'if (v instanceof Map) v.set("${target.name}", x)'`, target.start, target.end);
    }
    const checking = this.ctx.checking();
    const tb = this.ctx.tables();
    intoMember(tb.typing, target, tb.arenas.instanceOf(checking).types);
    const indexed = target.kind === "index" ? this.ctx.read(target.object) : undefined;
    if (indexed !== undefined && stringLike(this.ctx.tables().typing, indexed)) {
      throw new CompileError("E0802", "strings can't be changed; build a new one instead, joining parts with '+'", target.start, target.end);
    }
    if (indexed !== undefined && this.typing().isPlainJs(indexed)) throw new CompileError("E1005", "writing a JS value's elements isn't supported yet; a 'JsValue' is read with 'at'", target.start, target.end);
    const holder = target.kind === "member" ? this.ctx.held().types.get(target.object) : undefined;
    if (target.kind === "member" && holder !== undefined && isArray(this.typing(), isRefType(this.typing(), holder) ? this.typing().rec(holder).to : holder)) {
      const name = target.name;
      const capacity = name === "capacity";
      if (TYPED_MEMBERS.has(name)) throw new CompileError("E0208", `a typed array's '${name}' can't be set`, target.start, target.end);
      throw new CompileError("E0208", capacity ? "an array's 'capacity' can't be set; use 'reserve(n)' to make room, or 'shrinkToFit()' to give it back" : "an array's 'length' is only set with '=', as in 'xs.length = n', which drops the elements past n; use 'push' to add them", target.start, target.end);
    }
    const table = holder !== undefined ? (isRefType(this.typing(), holder) ? this.typing().rec(holder).to : holder) : undefined;
    if (table !== undefined && typeof table !== "string" && this.typing().kindOf(table) === "map") {
      throw new CompileError("E0208", "a Map's or a Set's 'size' can't be set; use 'delete' or 'clear' to remove entries", target.start, target.end);
    }
    const heldType = holder !== undefined && isRefType(this.typing(), holder) ? this.typing().rec(holder).to : holder;
    if (target.kind === "member" && heldType !== undefined && stringLike(this.ctx.tables().typing, heldType)) {
      throw new CompileError("E0802", `a string's '${target.name}' can't be changed; strings can't be changed, so build a new one instead`, target.start, target.end);
    }
    // A top-level const, or a part of one, was computed while compiling and never changes.
    const root = rootName(target);
    if (root !== undefined && (this.ctx.lookup(root, undefined) === undefined) && this.ctx.byName().has(`lazy ${root}`)) {
      throw new CompileError("E0207", `'${root}' is a lazy top-level const, made once on its first use, so it never changes after; a global that changes is a const holding an Atomic or a Lock`, target.start, target.end);
    }
    if (root !== undefined && (this.ctx.lookup(root, undefined) === undefined) && this.ctx.byName().has(`const ${root}`)) {
      throw new CompileError("E0207", `'${root}' is a top-level const, computed while compiling, so it never changes; a global that changes is a const holding an Atomic or a Lock`, target.start, target.end);
    }
    if (!this.ctx.place(target)) throw new CompileError("E0003", "can only assign to a variable or a field", target.start, target.end);
    if (setter === undefined || target.kind !== "member") {
      const read = this.ctx.value(target);
      // Below a read through a Dyn, the place is part of a copy.
      if (!this.ctx.view().computed.has(target) && this.receivers().readCopy(target)) throw new CompileError("E0211", "this is part of a value read through a Dyn, which gives a copy, so writing it would change only the copy; change it through a method", target.start, target.end);
      if (this.ctx.view().computed.has(target)) {
        const holder = target.kind === "member" || target.kind === "index" ? this.ctx.held().types.get(target.object) : undefined;
        const named = target.kind === "member" ? target.name : undefined;
        // A JS handle's property is written in JS, whatever holds the handle.
        const handle = holder === undefined ? undefined : this.typing().jsShape(isRefType(this.typing(), holder) ? this.typing().rec(holder).to : holder);
        const shape = recOf(this.typing(), handle);
        let field: Field | undefined = undefined;
        if (shape !== undefined) for (const f of shape.fields) if (field === undefined && f.name === named) field = { ...f };
        if (field !== undefined) {
          if (field.readonly === true) throw new CompileError("E0208", `'${field.name}' is read-only in its declaration`, target.start, target.end);
          return this.interop().crossing(field.type, `property '${field.name}' is a`, { start: target.start, end: target.end });
        }
        const hr = recOf(this.typing(), holder);
        const through = hr?.kind === "dyn" || (hr?.kind === "ref" && kindOf(this.typing(), hr.to) === "dyn");
        // An interface's getter declares a property only read through a Dyn, as in TypeScript.
        const dyn = hr?.kind === "dyn" ? hr : hr?.kind === "ref" ? recOf(this.typing(), hr.to) : undefined;
        const of = dyn?.kind === "dyn" ? recOf(this.typing(), dyn.of) : undefined;
        const declared = of?.kind === "interface" ? of.fields.find((f) => f.name === named) : undefined;
        if (declared?.readonly === true) throw new CompileError("E0208", `cannot assign to '${declared.name}' because it is a read-only property`, target.start, target.end);
        // A field written through a Dyn goes through its slot, into the value the Dyn holds.
        const writes = through && target.kind === "member" ? declared?.type : undefined;
        if (writes !== undefined) {
          this.ctx.changeable(target, "assign to", true);
          this.ctx.types().set(target, writes);
          return writes;
        }
        throw new CompileError(through ? "E0211" : "E0208", through ? "writing a field through a Dyn isn't supported yet; change it through a method" : `'${named ?? "undefined"}' is read-only: the runtime keeps it`, target.start, target.end);
      }
      // A whole value assigned to a mutable reference is written through it, to what it was
      // declared to point to, whatever a check narrowed it to. An update like `+=` keeps the
      // member, so it goes through the narrowed reference.
      const declared = target.kind === "ident" && !reads ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(target.id))!.type : read;
      // A constructor's assignment to a field of `this` sets the field rather than writing through it.
      const initialises = target.kind === "member" && target.object.kind === "this" && this.ctx.st.self?.constructor === true && this.selfDeclares(target.name);
      if ((target.kind === "ident" || target.kind === "member") && !initialises && isRefType(this.typing(), declared) && this.typing().rec(declared).mutable) {
        // What a type parameter stands for may be wider than any value written here.
        if (kindOf(this.typing(), this.typing().rec(declared).to) === "param") {
          throw new CompileError("E0206", `can't assign a whole value through '${this.receivers().placeText(target)}', which may point to a wider value; assign its fields instead`, target.start, target.end);
        }
        if (target.kind === "member") this.ctx.changeable(target, "assign to", false);
        else {
          const id = this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(idOfExpr(target)))!.localId;
          if (this.ctx.captured(id)) this.ctx.changesCapture(id, "", "assign to", target, true);
        }
        this.ctx.types().set(target, declared);
        this.ctx.coercions().set(target, this.typing().rec(declared).to);
        return this.typing().rec(declared).to;
      }
      // A whole value goes in a variable as declared, whatever a check narrowed it to.
      if (target.kind === "ident" && !reads && declared !== read && !isRefType(this.typing(), declared)) {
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
      throw new CompileError("E0705", `the getter and setter of '${target.name}' must have the same type`, target.start, target.end);
    }
    this.ctx.changeable(target, "assign to", true);
    const instance = this.ctx.instanceOf(setter, undefined);
    this.ctx.setters().set(cloneExpr(target), instance);
    this.ctx.types().set(target, type);
    return type;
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
    if (target.kind !== "member") return this.ctx.held().types.get(target)!;
    // Through a reference, what it points to stores the field; a field a check narrowed holds
    // its member inside the union.
    const written = this.isNarrowedField(target.object) ? this.ctx.held().types.get(target.object)! : this.stored(target.object);
    const holder = this.ctx.tables().typing.lower(written);
    const hr = recOf(this.typing(), holder);
    const object = hr?.kind === "ref" ? this.ctx.tables().typing.lower(hr.to) : holder;
    if (stringLike(this.ctx.tables().typing, object)) throw new CompileError("E0802", `a string's '${target.name}' can't be changed; strings can't be changed, so build a new one instead`, target.start, target.end);
    if (typeof object !== "string" && this.typing().kindOf(object) === "union") {
      throw new CompileError("E0109", `can't assign to '${target.name}' through '${this.typing().show(object)}'; narrow it to one member first`, target.start, target.end);
    }
    const found = typeof object !== "string" ? this.typing().field(object, target.name)?.type : undefined;
    // A pattern or brand the field was declared with is what a write must match, though lowering
    // made it a string or the brand's base.
    const declared = this.ctx.held().types.get(target)!;
    if (found !== undefined && (this.ctx.tables().typing.holdsPattern(declared) || this.ctx.tables().typing.holdsBrand(declared)) && this.ctx.tables().typing.lower(declared) === this.ctx.tables().typing.lower(found)) return declared;
    return found !== undefined ? found : declared;
  }

  // The setter an assignment to a class member runs, if it is an accessor. A getter alone
  // makes the property read-only.
  /** @throws {CompileError} */
  private accessor(this: Mut<this>, target: Ref<Extract<Expr, { kind: "member" }>>): BodyId | undefined {
    const read = this.ctx.value(target.object);
    const object = this.ctx.tables().typing.lower(read);
    const or = recOf(this.typing(), object);
    if (or?.kind !== "class" || (this.typing().field(object as ClassType, target.name) !== undefined)) return undefined;
    const getter = this.expecting().inheritedOf(object as ClassType, "getters", target.name) !== undefined;
    const setter = this.expecting().inheritedOf(object as ClassType, "setters", target.name);
    if ((setter === undefined) && getter) {
      throw new CompileError("E0208", `cannot assign to '${target.name}' because it is a read-only property`, target.start, target.end);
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

  private placeIn(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" && !e.optional && !this.ctx.held().calls.has(e)) return this.placeThrough(e.object);
    if (e.kind === "index" && this.receivers().element(e)) return this.placeThrough(e.object);
    return e.kind === "this" || (e.kind === "ident" && this.ctx.lookup(e.name, undefined) !== undefined);
  }

  private placeThrough(this: Mut<this>, object: Ref<Expr>): boolean {
    // An enum's member, and a field every member of a union shares, are values, not places.
    const t = this.ctx.held().types.get(object);
    const held = typeof t !== "string" && kindOf(this.typing(), t) === "ref" ? this.typing().rec(t as RefType).to : t;
    if (held === undefined || (typeof held !== "string" && this.typing().kindOf(held) === "union")) return false;
    // A field of what a call's reference points at lives there, as one through a variable does.
    const base = this.expecting().bare(object);
    if (base.kind === "call") return t !== undefined && isRefType(this.typing(), t);
    return this.placeIn(base);
  }

  /** @throws {CompileError} */
  changeableNow(this: Mut<this>, target: Ref<Expr>, action: string, setter: boolean): void {
    // Below a read through a Dyn, the place is part of a copy.
    if (this.receivers().readCopy(target) && !this.ctx.view().computed.has(target)) throw new CompileError("E0211", `cannot ${action} this: it is part of a value read through a Dyn, which gives a copy, so the change would be lost; change it through a method`, target.start, target.end);
    let cur = this.expecting().bare(target);
    let path = "";
    // The part of the path naming the field the setter is for.
    let named: string | undefined = undefined;
    // Through a mutable reference anything below it may change, whatever variable holds the
    // reference, as long as nothing above it is shared.
    let throughMut = false;
    while (true) {
      const root = cur;
      if (root.kind !== "member" && !(root.kind === "index" && this.receivers().element(root))) {
        cur = root;
        break;
      }
      if (root.kind === "member") this.readonly(root, target, action);
      const holder = this.ctx.held().types.get(root.object);
      const referred = typeof holder !== "string" && kindOf(this.typing(), holder) === "ref" ? this.typing().rec(holder as RefType).to : holder;
      if (typeof referred !== "string" && kindOf(this.typing(), referred) === "shared") {
        const why = (this.typing().rec(referred as SharedType)).which === "shared" ? "is shared between threads" : "is an 'Rc', whose value every clone of it reads";
        const shownTarget = this.receivers().placeText(target);
        const rootObject = this.expecting().bare(root.object);
        const shownRoot = this.receivers().placeText(rootObject);
        throw new CompileError("E0304", `cannot ${action} '${shownTarget}' because '${shownRoot}' ${why}; change it inside '${shownRoot}.update(...)'`, target.start, target.end);
      }
      if (this.ctx.st.sharing && this.typing().interiorMutable(this.ctx.held().types.get(root)!) && this.isParamPath(root)) {
        const why = this.ctx.st.counting ? `'${this.receivers().placeText(root)}' is borrowed where it lives, outside 'update'` : `other tasks borrow '${this.receivers().placeText(root)}' without the lock`;
        throw new CompileError("E0304", `cannot ${action} '${this.receivers().placeText(target)}' inside 'update': ${why}, so it changes only through its own methods`, target.start, target.end);
      }
      if (typeof holder !== "string" && kindOf(this.typing(), holder) === "ref" && this.typing().rec(holder as RefType).mutable) throughMut = true;
      else if (typeof holder !== "string" && kindOf(this.typing(), holder) === "ref") {
        const sharedRoot = this.expecting().bare(root.object);
        const shownRoot = this.receivers().placeText(sharedRoot);
        let fixes: Fix[] = [];
        if (sharedRoot.kind === "ident") {
          const lid = this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(sharedRoot.id))?.localId;
          if (lid !== undefined) fixes = this.receivers().paramRefToMutFix(lid);
        }
        throw withFixes(new CompileError("E0206", `cannot ${action} '${this.receivers().placeText(target)}' because '${shownRoot}' is a shared reference ('Ref'), which only reads`, target.start, target.end), fixes);
      }
      // A rest tuple's element is named by its place in the tuple, its array left unsaid.
      if (root.kind === "index" && root.index.kind === "int" && this.ctx.view().restStarts.has(root.object)) path = `[${BigInt(this.ctx.view().restStarts.get(root.object)!) + root.index.value}]${path}`;
      else if (!(root.kind === "member" && this.ctx.view().restStarts.has(root))) path = `${root.kind === "member" ? (/^\d+$/.test(root.name) ? `[${root.name}]` : `.${shownName(root.name)}`) : "[...]"}${path}`;
      // The last part, the field the setter is named for.
      if (named === undefined) named = path;
      cur = this.expecting().bare(root.object);
    }
    const root = cur;
    if (this.ctx.st.sharing && path === "" && this.isParamPath(root)) {
      const whole = this.ctx.held().types.get(root)!;
      const wr = recOf(this.typing(), whole);
      if (this.typing().interiorMutable(wr?.kind === "ref" ? wr.to : whole)) {
        const why = this.ctx.st.counting ? "its interior-mutable fields are borrowed where they live, outside 'update'" : "other tasks borrow its interior-mutable fields without the lock";
        throw new CompileError("E0304", `cannot ${action} '${this.receivers().placeText(target)}' as a whole inside 'update': ${why}; change its other fields one by one`, target.start, target.end);
      }
    }
    // A setter may change any field of its object, as a method taking `Mut<this>` may.
    if (setter && target.kind === "member") {
      const changed = root.kind === "ident" ? this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(root.id))!.localId : "this";
      this.ctx.changesPath(changed, path.slice(0, (path.length - named!.length) as i64), `call the setter of '${target.name}' on`, target.object);
    }
    if (root.kind === "this" || root.kind === "super") {
      this.ctx.exprsChangesThis(path, action, target);
      return;
    }
    // Through a mutable reference a call gives, what it refers to may change; a shared one was
    // refused on the way up.
    if (root.kind === "call") return;
    const id = this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(idOfExpr(root)))!.localId;
    this.ctx.exprsChangesLocal(id, path, action, target, throughMut);
  }

  // A value moved into a new `Dyn`: its type implements the interface, and owns everything and
  // changes only under locks, since a Dyn hides what it holds from every later check and may
  // cross to another thread.
  /** @throws {CompileError} */
  boxing(this: Mut<this>, given: Ref<Expr>, type: Type, to: DynType, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.boxingNow(now, type, to, message);
    else this.boxingNow(given, type, to, message);
  }

  /** @throws {CompileError} */
  private boxingNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, message: string): void {
    if (this.typing().promiseElement(this.typing().rec(to).of) !== undefined) {
      const lowered = this.ctx.tables().typing.lower(type);
      this.boxingFuture(e, lowered, to, message);
      return;
    }
    const low = this.ctx.tables().typing.lower(type);
    if (this.relaying(low, to)) {
      if (isRefType(this.typing(), this.ctx.held().types.get(e)!)) throw withFixes(new CompileError("E0202", "can't move a value out of a reference to it into a Dyn, since the reference only borrows it; use '.clone()' to hand over a copy", e.start, e.end), this.cloneExprFix(e, low));
      const lowTo = this.ctx.tables().typing.lower(to);
      this.ctx.tables().dynMembers.set(`${this.typing().keyId(low)} ${this.typing().keyId(lowTo)}`, { methods: [], fields: [], clone: "copy" });
      this.ctx.coercions().set(e, to);
      return;
    }
    if (this.typing().callableOf.has(this.typing().rec(to).of)) this.storing(e, low, to, message);
    else if (isRefType(this.typing(), this.ctx.held().types.get(e)!)) throw withFixes(new CompileError("E0202", "can't move a value out of a reference to it into a Dyn, since the reference only borrows it; use '.clone()' to hand over a copy", e.start, e.end), this.cloneExprFix(e, low));
    const held = this.ctx.tables().typing.lower(type);
    if (typeof held !== "string" && this.typing().kindOf(held) === "dyn") throw new CompileError("E0801", `a '${this.typing().show(held)}' can't become a '${this.typing().show(to)}' yet; box the value it was made from`, e.start, e.end);
    // A Dyn's copy is the compiler's, which an instance with a disposer never gets.
    if (this.typing().holdsPart(held, (u) => this.typing().disposable(u))) {
      throw unsupported(this.typing().callableOf.has(this.typing().rec(to).of) ? "closures holding a value with a '[Symbol.dispose]' method, when stored or passed on as function values," : "values with a '[Symbol.dispose]' method held in a Dyn", e);
    }
    const reason = this.typing().callableOf.has(this.typing().rec(to).of) ? undefined : unsatisfied(type, this.typing().rec(to).of, this.ctx.members(), { start: e.start, end: e.end });
    if (reason !== undefined) throw new CompileError("E0101", `${message}: ${reason}`, e.start, e.end);
    const blocker = this.interop().unsent(held);
    if (blocker !== undefined) {
      const why = typeof blocker !== "string" && this.typing().kindOf(blocker) === "interior" ? "changes without a lock" : typeof blocker !== "string" && this.typing().kindOf(blocker) === "pointer" ? "is a raw pointer no thread can vouch for" : typeof blocker !== "string" && this.typing().kindOf(blocker) === "shared" ? COUNTED_UNLOCKED : "borrows from where it was made";
      throw new CompileError("E0303", `a '${this.typing().show(to)}' may cross to another thread, so it can't hold a '${this.typing().show(blocker)}', which ${why}`, e.start, e.end);
    }
    // A Dyn of a generic interface made in a generic body is keyed as codegen finds it, lowered.
    if (typeof held === "string" || this.typing().kindOf(held) !== "param") {
      const lowTo = this.ctx.tables().typing.lower(to);
      const table = this.dynTable(e, held, lowTo as DynType);
      const lowAfter = this.ctx.tables().typing.lower(to);
      const kept: DynTable = { methods: table.methods.slice(), fields: table.fields.slice(), clone: table.clone, setters: table.setters !== undefined ? table.setters.slice() : undefined };
      this.ctx.tables().dynMembers.set(`${this.typing().keyId(held)} ${this.typing().keyId(lowAfter)}`, kept);
      this.ctx.dynOf(e, table);
    }
    this.ctx.coercions().set(e, to);
  }

  // A stored callable held in one taking and giving the same, that throws what it throws or
  // more: its calls are passed on through a slot of their own.
  private relaying(this: Mut<this>, from: Type, to: DynType): boolean {
    const d = recOf(this.typing(), from);
    const arg10018_1 = d?.kind === "dyn" ? this.typing().callableOf.get(d.of) : undefined;
    const f = recOf(this.typing(), arg10018_1);
    const arg10057_1 = this.typing().callableOf.get(this.typing().rec(to).of);
    const g = recOf(this.typing(), arg10057_1);
    if (f === undefined || g === undefined || g.throws === undefined) return false;
    const fParams = f.params.slice();
    const gParams = g.params.slice();
    const fReturns = f.returns;
    const gReturns = g.returns;
    const fThrows = f.throws;
    const gThrows = g.throws;
    if (fParams.length !== gParams.length || this.ctx.tables().typing.lower(fReturns) !== this.ctx.tables().typing.lower(gReturns)) return false;
    for (let i: usize = 0; i < fParams.length; i++) if (this.ctx.tables().typing.lower(fParams[i]!) !== this.ctx.tables().typing.lower(gParams[i]!)) return false;
    return fThrows === undefined || this.ctx.tables().typing.fits(fThrows, gThrows);
  }

  // A future stored as a `Promise<T>`: one an async function's call made, giving T, throwing
  // nothing, and owning what it holds, since it may be awaited on any thread.
  /** @throws {CompileError} */
  private boxingFuture(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, message: string) {
    const r = recOf(this.typing(), type);
    if (r?.kind === "param") {
      this.ctx.coercions().set(e, to);
      return;
    }
    if (r?.kind !== "future" || type === YIELD_NOW || type === SLEEP || this.ctx.tables().typing.leafOf.has(type as FutureType)) {
      const what = r?.kind === "future" ? "; store the async function's call instead" : "";
      throw new CompileError("E0101", `${message}${what}`, e.start, e.end);
    }
    if (this.ctx.tables().typing.lower(r.gives) !== this.ctx.tables().typing.lower(this.typing().promiseElement(this.typing().rec(to).of)!)) throw new CompileError("E0101", message, e.start, e.end);
    if (r.throws !== undefined) throw new CompileError("E0602", `a stored '${this.typing().show(to)}' can't throw yet, and this one can throw '${this.typing().show(r.throws)}'; await it where it is made, or catch inside the async function`, e.start, e.end);
    const blocker = this.interop().unsent(type);
    if ((blocker !== undefined)) throw new CompileError("E0303", `a stored '${this.typing().show(to)}' may be awaited on any thread, so its future can't hold a '${this.typing().show(blocker)}'`, e.start, e.end);
    // Keyed as written and lowered, as codegen finds a `Promise<T>` made in a generic body.
    for (const at of [to, this.ctx.tables().typing.lower(to)]) this.ctx.tables().dynMembers.set(`${this.typing().keyId(type)} ${this.typing().keyId(at)}`, { methods: [], fields: [], clone: undefined });
    this.ctx.coercions().set(e, to);
  }

  // A closure stored as a callable: it fits the function type, owns what it captures, changes
  // none of it, and can run any number of times.
  /** @throws {CompileError} */
  private storing(this: Mut<this>, given: Ref<Expr>, type: Type, to: DynType, message: string): void {
    const now = this.ctx.tables().rewrites.rewritten(given);
    if (now !== undefined) this.storingNow(now, type, to, message);
    else this.storingNow(given, type, to, message);
  }

  /** @throws {CompileError} */
  private storingNow(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, message: string): void {
    const arg10101_1 = this.typing().rec(to).of;
    const fn = this.typing().callableOf.get(arg10101_1)!;
    const c = recOf(this.typing(), type);
    if (c?.kind !== "closure") {
      // A function-typed parameter is checked when its instance knows the closure.
      if (c?.kind === "function" || c?.kind === "param") return;
      throw new CompileError("E0101", message, e.start, e.end);
    }
    if (!this.ctx.tables().typing.fits(type, fn)) throw new CompileError("E0101", message, e.start, e.end);
    const body = this.ctx.closureBody(type as ClosureType);
    // A call through a stored callable passes every argument, with no default to fall back on.
    const closureBody = this.ctx.view().arenas.instanceOf(body).body;
    const tb = this.ctx.tables();
    if (tb.arenas.bodyOf(closureBody).params.some((p) => tb.defaulted.has(p))) throw new CompileError("E0801", "a closure with default parameter values can't be stored as a value yet, since calls through it pass every argument; give the parameters no defaults", e.start, e.end);
    const capture = (name: string) => `'${name}'`;
    const borrowed = c.fields.find((f) => isRefType(this.typing(), f.type));
    if ((borrowed !== undefined)) throw new CompileError("E0210", `this closure borrows ${capture(borrowed.name)}, but a stored callable owns what it captures; write the closure where it is stored, so it captures by move, or as 'move (...) => ...'`, e.start, e.end);
    if ((c.once !== undefined)) throw new CompileError("E0210", `this closure moves ${capture(c.once)} out of what it captures, so it can run only once, but a stored callable may run any number of times; clone ${capture(c.once)} inside it instead`, e.start, e.end);
    const changedIds = this.ctx.view().arenas.instanceOf(body).changed;
    let firstChanged: LocalId | undefined = undefined;
    if (changedIds !== undefined) for (const l of changedIds) if (firstChanged === undefined) firstChanged = l;
    const changed = this.ctx.view().arenas.localOf(firstChanged);
    if (changed !== undefined) throw new CompileError("E0210", `this closure changes ${capture(changed.name)}, which it captures, but a stored callable can't change what it captures; keep that state in an 'Atomic' or a 'Lock'`, e.start, e.end);
    // Each call of an async callable runs on its own copy of what it captures, which would split
    // an Atomic's or a Lock's state in two.
    const asyncBody = this.ctx.view().arenas.instanceOf(body).body;
    const now = this.ctx.tables();
    const held = now.arenas.bodyOf(asyncBody).async === true ? c.fields.find((f) => holdsPinned(now.typing, f.type)) : undefined;
    if ((held !== undefined)) throw new CompileError("E0303", `this async function captures ${capture(held.name)}, which holds an Atomic, a Lock, a Semaphore or a JoinHandle; each call works on its own copy of what it captures, which would split that state, so capture a shared value holding it instead, like 'shared({ count: new Atomic(0) })'`, e.start, e.end);
  }

  // What a Dyn of this type runs for each interface member. A method may not need more of its
  // object than the interface declares, since a call through a Dyn only knows the interface,
  // and one taking an interface or function has a version per argument type, so no one slot.
  /** @throws {CompileError} */
  private dynTable(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType): DynTable {
    const r = recOf(this.typing(), type);
    const classId = r?.kind === "class" ? this.ctx.classOf(type as ClassType) : undefined;
    const fixed = this.typing().holdsPart(type, (u) => {
      const p = recOf(this.typing(), u);
      return (p?.kind === "interior" && p.which !== "Cell") || (p?.kind === "block" && (p.which === "Semaphore" || p.which === "Permit")) || p?.kind === "handle" || p?.kind === "dyn";
    });
    // A boxed async generator's one slot is its `next()`, whose future borrows the generator in
    // the Dyn's block and is boxed in turn. A generator runs once, so it is never copied.
    if (r?.kind === "generator") {
      const next = this.ctx.tables().typing.leafFuture("next", type as GeneratorType);
      const result = this.ctx.tables().typing.nextResult(r.yields);
      const lent = this.ctx.tables().typing.lentPromise(result);
      const arg10148_1 = `${this.typing().keyId(next)} ${this.typing().keyId(lent)}`;
      const tables = this.ctx.tables();
      tables.dynMembers.set(arg10148_1, { methods: [], fields: [], clone: undefined });
      return { methods: [undefined], fields: [], clone: undefined };
    }
    if (r?.kind === "closure") {
      const body = this.ctx.closureBody(type as ClosureType);
      const arg10180_1 = this.typing().rec(this.typing().rec(to).of).methods[0]!.returns;
      this.futureTable(body, arg10180_1, false, e);
      return { methods: [body], fields: [], clone: fixed ? undefined : "copy" };
    }
    const wanted = this.typing().rec(this.typing().rec(to).of).methods.slice();
    let methods: (InstanceId | undefined)[] = [];
    for (const m of wanted) methods.push(this.dynSlot(e, type, to, classId, m));
    const read = this.typing().rec(this.typing().rec(to).of).fields.slice();
    let fields: (InstanceId | undefined)[] = [];
    let setters: (InstanceId | undefined)[] = [];
    for (const f of read) {
      if (typeof type !== "string" && this.typing().field(type, f.name) !== undefined) {
        fields.push(undefined);
        setters.push(undefined);
        continue;
      }
      const arenas = this.ctx.tables().arenas;
      const getter = classId !== undefined ? inheritedId(arenas, arenas.classOf(classId), "getters", f.name) : undefined;
      fields.push(getter !== undefined ? this.ctx.instanceOf(getter, undefined) : undefined);
      const now = this.ctx.tables().arenas;
      const setter = classId !== undefined && f.readonly !== true ? inheritedId(now, now.classOf(classId), "setters", f.name) : undefined;
      setters.push(setter !== undefined ? this.ctx.instanceOf(setter, undefined) : undefined);
    }
    const own = classId !== undefined ? this.ctx.view().arenas.classOf(classId).methods.get("clone") : undefined;
    return { methods, fields, clone: own !== undefined ? this.ctx.instanceOf(own, undefined) : fixed ? undefined : "copy", setters };
  }

  // The instance a Dyn's slot for an interface method runs, or nothing: an optional method the
  // type leaves out has an empty slot, and a generic method has no one function for the table,
  // so calls of it through a Dyn are refused.
  /** @throws {CompileError} */
  private dynSlot(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, classId: ClassId | undefined, m: Ref<Method>): InstanceId | undefined {
    const tb = this.ctx.tables();
    const found = classId !== undefined ? inheritedId(tb.arenas, tb.arenas.classOf(classId), "methods", m.name) : undefined;
    if (found === undefined) return undefined;
    if (m.generic !== undefined) return undefined;
    const body = this.ctx.view().arenas.bodyOf(found);
    if (body.typeParams !== undefined && body.typeParams.some((p) => !isLifetime(p))) throw new CompileError("E0211", `'${this.typing().show(type)}' can't be a '${this.typing().show(to)}': its method '${m.name}' is generic, a family of methods made one per call, and a Dyn's table holds one function per method`, e.start, e.end);
    let comptime = false;
    for (const p of body.params) if (p.comptime) comptime = true;
    if (comptime) throw new CompileError("E1102", `'${this.typing().show(type)}' can't be a '${this.typing().show(to)}': its method '${m.name}' takes a comptime parameter, so it has a version per value and no one method a Dyn could call`, e.start, e.end);
    // A Rust method's error comes back through its shim at the call, which a Dyn's slot has no
    // place for yet.
    if (body.rust !== undefined && body.throws !== undefined) throw new CompileError("E1004", `'${this.typing().show(type)}' can't be a '${this.typing().show(to)}' yet: its Rust method '${m.name}' throws, which a Dyn can't call through yet; call it on the value itself`, e.start, e.end);
    const owned = body.self?.owned === true;
    const mutable = body.self?.mutable === true;
    if (owned && m.owned !== true) throw this.dynRefused(e, type, to, m.name, "takes its object over", "this: Own<this>");
    if (mutable && !owned && m.mutable !== true && m.owned !== true) throw this.dynRefused(e, type, to, m.name, "changes its object", "this: Mut<this>");
    let scope = new Map<string, Type>();
    if (body.scope !== undefined) for (const [k, v] of body.scope) scope.set(k, v);
    // An object-typed parameter takes exactly its own type through a Dyn; an interface or a
    // function has a version per argument type, and no one to call.
    const implicit = this.ctx.implicitOf(found);
    for (const b of implicit.values()) if (this.typing().kindOf(b) !== "object") throw new CompileError("E0211", `'${this.typing().show(type)}' can't be a '${this.typing().show(to)}': its method '${m.name}' takes an interface or a function, so it has a version per argument type and no one to call through a Dyn`, e.start, e.end);
    for (const [i, b] of implicit) scope.set(`#${i}`, b);
    const instance = this.ctx.instanceOf(found, scope);
    this.futureTable(instance, m.returns, true, e);
    return instance;
  }

  private dynRefused(this: Mut<this>, e: Ref<Expr>, type: Type, to: DynType, name: string, does: string, declare: string): CompileError {
    return new CompileError("E0702", `'${this.typing().show(type)}' can't be a '${this.typing().show(to)}': its method '${name}' ${does}, which '${this.typing().rec(this.typing().rec(to).of).name}' doesn't declare; declare '${declare}' on it in the interface`, e.start, e.end);
  }

  // `new C(...)`: a class's constructor run on a new object, or one of the built-in types.
  /** @throws {CompileError} */
  newValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>): Type {
    const spread = this.builtins().spreadTuples(e);
    if (spread !== undefined) return this.ctx.typeOf(spread);
    // `new ctor(...)` on a variable holding a class named as a value calls the closure
    // constructing it.
    const local = e.callee.kind === "ident" ? this.ctx.lookup(e.callee.name, undefined) : undefined;
    const held = local !== undefined ? this.ctx.view().arenas.localOf(local).type : undefined;
    if (held !== undefined && this.typing().constructs(held)) {
      if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${e.callee.kind === "ident" ? e.callee.name : ""}' constructs one class, so it takes no type arguments`, e.start, e.end);
      let args: Expr[] = [];
      if (e.args !== undefined) for (const a of e.args) args.push(cloneExpr(a));
      const tables = this.ctx.tables();
      const call = tables.rewrites.replace(e, { id: e.id, kind: "call", callee: cloneExpr(e.callee), typeArgs: [], args, optional: false, start: e.start, end: e.end });
      this.ctx.tables().constructCalls.addId(call.id);
      return this.ctx.typeOf(call);
    }
    return this.newList(e);
  }

  /** @throws {CompileError} */
  private newList(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>): Type {
    if (e.args !== undefined) return this.newListOf(e, e.args);
    const none: Expr[] = [];
    return this.newListOf(e, none);
  }

  /** @throws {CompileError} */
  private newListOf(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Type {
    if (e.callee.kind === "ident" && INTERIORS.has(e.callee.name) && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      return this.builtins().interiorNew(e, interiorNamed(e.callee.name)!, list);
    }
    if (e.callee.kind === "ident" && (e.callee.name === "Rc" || e.callee.name === "Weak") && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      return this.builtins().countedNew(e, e.callee.name === "Rc" ? "Rc" : "Weak", list);
    }
    if (e.callee.kind === "ident" && (e.callee.name === "Semaphore" || e.callee.name === "Channel") && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      return this.builtins().blockNew(e, e.callee.name === "Channel" ? "Channel" : "Semaphore", list);
    }
    if (e.callee.kind === "ident" && (e.callee.name === "Map" || e.callee.name === "Set") && (this.ctx.lookup(e.callee.name, undefined) === undefined)) return this.builtins().mapNew(e, e.callee.name === "Set", list);
    if (e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) && this.ctx.view().jsClasses.has(e.callee.name)) return this.interop().jsNew(e, this.ctx.view().jsClasses.get(e.callee.name)!);
    if (e.callee.kind === "ident" && e.callee.name === "Promise" && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      const made = this.interop().promiseNew(e, list);
    return this.ctx.typeOf(made);
    }
    if (e.callee.kind === "ident" && e.callee.name === "RegExp" && (this.ctx.lookup("RegExp", undefined) === undefined) && !this.ctx.classes().has("RegExp")) return this.regexNew(e, list);
    if (e.callee.kind === "ident" && e.callee.name === "AbortController" && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) {
      if (list.length > 0 || e.typeArgs.length > 0) throw new CompileError("E0504", "'AbortController' takes no arguments", e.start, e.end);
      return this.ctx.tables().typing.blockType("AbortController");
    }
    if (e.callee.kind === "ident" && isTypedName(e.callee.name) && (this.ctx.lookup(e.callee.name, undefined) === undefined) && !this.ctx.classes().has(e.callee.name)) return this.typedNew(e, typedNamed(e.callee.name)!, list);
    const namedId = e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? this.ctx.classes().get(e.callee.name) : undefined;
    const named = this.ctx.view().arenas.classOf(namedId);
    const abstract = named !== undefined && named.node.abstract === true;
    const namedType = named !== undefined ? named.type : undefined;
    const ctorId = named !== undefined ? named.constructor : undefined;
    if (abstract) throw new CompileError("E0701", `cannot create an instance of the abstract class '${this.typing().rec(namedType!).name}'`, e.start, e.end);
    let written: Param[] | undefined = undefined;
    if (ctorId !== undefined) {
      let copied: Param[] = [];
      for (const p of this.ctx.view().arenas.bodyOf(ctorId).params) copied.push(cloneParam(p));
      written = copied;
    } else if (e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined)) written = this.ctx.templateParams(e.callee.name);
    if (written !== undefined && written.length > 0 && written[written.length - 1]!.rest === true && e.args !== undefined) {
      const packed = this.builtins().packRest(e, e.args, written);
      if (packed !== undefined && packed.kind === "new" && packed.args !== undefined) return this.newChecked(e, packed.args);
      return this.newChecked(e, e.args);
    }
    this.builtins().refuseSpread(list);
    return this.newChecked(e, list);
  }

  /** @throws {CompileError} */
  private newChecked(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Type {
    const namedId = e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? this.ctx.classes().get(e.callee.name) : undefined;
    if ((namedId !== undefined)) {
      const ctor = this.ctx.view().arenas.classOf(namedId).constructor;
      this.calls().expectFrom(ctor, list);
    }
    // A generic class's written type arguments type the arrows given for parameters they name,
    // as in `new Box<(n: i64) => i64>((n) => n * 2)`.
    const earlyId = (namedId === undefined) && e.typeArgs.length > 0 && e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? this.ctx.construct(e.callee.name, e.typeArgs, [], e) : undefined;
    if (earlyId !== undefined) this.expectEarly(earlyId, list);
    // JavaScript's `new Array(n)` holds n holes, which Fish has no way to make.
    if (e.callee.kind === "ident" && e.callee.name === "Array" && (this.ctx.lookup("Array", undefined) === undefined) && !this.ctx.classes().has("Array")) {
      const one = list.length === 1 ? this.ctx.value(list[0]!) : undefined;
      throw new CompileError("E0104", list.length === 0 ? "'new Array()' is an empty array; write '[]', with its type where it can't be inferred, as in 'const xs: string[] = []'"
        : one !== undefined && isInteger(one) ? "'new Array(n)' would hold n empty slots, which Fish has no way to make; fill it, as in 'new Array(n).fill(0)', or use 'Array.from({ length: n }, (_, i) => ...)'"
        : list.length === 1 ? "'new Array(x)' of one value that isn't a length makes '[x]'; write 'Array.of(x)' or '[x]'"
        : "'new Array(a, b)' makes an array of its arguments; write 'Array.of(a, b)' or '[a, b]'", e.start, e.end);
    }
    let argTypes: Type[] = [];
    for (const a of list) argTypes.push(this.ctx.value(a));
    const constructed = e.callee.kind === "ident" ? this.ctx.construct(e.callee.name, e.typeArgs, argTypes.slice(), e) : undefined;
    const c = this.ctx.view().arenas.classOf(constructed);
    if (c === undefined) throw new CompileError("E0503", `only a class can be constructed with 'new'${e.callee.kind === "ident" && (this.ctx.lookup(e.callee.name, undefined) === undefined) ? didYouMean(e.callee.name, this.ctx.classNames(e.callee.start)) : ""}`, e.callee.start, e.callee.end);
    if (stdModuleAt(this.ctx.tables().files, c.node.start) === "std:async_hooks") this.storable(c.scope.get("T"), e);
    const made = c.type;
    const madeBody = c.constructor;
    const rust = rustClassOf(this.ctx.tables().typing, made);
    const native = this.ctx.view().arenas.bodyOf(madeBody).rust !== undefined;
    if (rust !== undefined && !native) throw new CompileError("E1004", `the Rust type '${rust.name}' declares no constructor; declare one, as in 'constructor(x: i64);', or make it with a static function`, e.start, e.end);
    this.ctx.constructs(madeBody, list, argTypes.slice());
    const noTypeArgs: TypeNode[] = [];
    const constructor = this.ctx.instantiate(madeBody, noTypeArgs, list, argTypes.slice(), e);
    this.ctx.args(list, argTypes, constructor, e);
    this.ctx.calls().set(e, constructor);
    const error = this.ctx.errorOf(constructor);
    if (error !== undefined) this.ctx.raise(e, error, `'new ${this.typing().rec(made).name}'`);
    // An instance holding references borrows from what it was built from.
    if (this.typing().holdsRef(made)) {
      let lent: Expr[] = [];
      for (const a of list) if (this.expecting().lends(a)) lent.push(cloneExpr(a));
      this.expecting().borrowsAt(e, lent);
    }
    return made;
  }

  // An AsyncLocalStorage's getStore gives a copy of its store, so the store's type is one that
  // copies, or a shared<T> whose copy is another handle on the same value.
  /** @throws {CompileError} */
  private storable(this: Mut<this>, t: Type | undefined, at: Ref<Span>): void {
    if (t === undefined || this.typing().isCopy(t) || this.typing().kindOf(t) === "shared") return;
    throw new CompileError("E0116", `an AsyncLocalStorage's store must be a type that copies or a 'shared<T>', since 'getStore' gives a copy, and a '${this.typing().show(t)}' doesn't copy; hold it as 'AsyncLocalStorage<shared<${this.typing().show(t)}>>'`, at.start, at.end);
  }

  // A generic class's written type arguments type the arrows given for parameters they name, and
  // for parameters written as function types over them, as in
  // `new PriorityQueue<i64>((a, b) => a - b)`.
  /** @throws {CompileError} */
  private expectEarly(this: Mut<this>, classId: ClassId, list: Ref<Expr[]>): void {
    const ctorId = this.ctx.view().arenas.classOf(classId).constructor;
    const ctor = this.ctx.view().arenas.bodyOf(ctorId);
    let wanted: [usize, Type][] = [];
    let written: [usize, TypeNode][] = [];
    for (let i: usize = 0; i < ctor.params.length; i++) {
      const name = refParamName(ctor.params[i]!);
      const held = name === undefined ? undefined : ctor.scope !== undefined ? ctor.scope.get(name) : this.ctx.view().arenas.classOf(classId).scope.get(name);
      if (i >= list.length || list[i]!.kind !== "arrow") continue;
      const type = ctor.params[i]!.type !== undefined ? cloneTypeNode(ctor.params[i]!.type!) : undefined;
      if (held !== undefined) wanted.push([i, held]);
      else if (type !== undefined && type.kind === "function") written.push([i, type]);
    }
    const scope = ctor.scope !== undefined ? joinedScope(ctor.scope, new Map<string, Type>()) : joinedScope(this.ctx.view().arenas.classOf(classId).scope, new Map<string, Type>());
    for (const [i, type] of written) wanted.push([i, this.ctx.resolveWith(type, joinedScope(scope, new Map<string, Type>()))]);
    for (const [i, held] of wanted) this.ctx.expect(list[i]!, held);
  }

  // A slot giving a `Promise<T>` boxes the future its method or closure makes: borrowing the
  // Dyn's value for a method, owning its captures for a closure. Its vtable is made here.
  /** @throws {CompileError} */
  private futureTable(this: Mut<this>, target: InstanceId, returns: Type, lent: boolean, at: Ref<Expr>): void {
    const gives = this.typing().promiseElement(returns);
    if (gives === undefined) return;
    const future = this.ctx.view().arenas.instanceOf(target).future;
    const given = future !== undefined ? future : this.ctx.returnOf(target, at);
    const made = this.ctx.tables().typing.lower(given);
    const fr = recOf(this.typing(), made);
    if (fr?.kind !== "future") throw unsupported("Dyn methods giving a Promise that isn't an async function's future", at);
    if (fr.throws !== undefined) {
      const targetBody = this.ctx.view().arenas.instanceOf(target).body;
      const named = this.ctx.view().arenas.bodyOf(targetBody).name;
      throw new CompileError("E0602", `'${named}' can throw '${this.typing().show(fr.throws)}', and a Promise given through a Dyn or a stored function can't throw yet`, at.start, at.end);
    }
    const boxed = lent ? this.ctx.tables().typing.lentPromise(gives) : this.ctx.tables().typing.stored(returns);
    const arg10341_1 = `${this.typing().keyId(made)} ${this.typing().keyId(boxed)}`;
    const tables = this.ctx.tables();
    tables.dynMembers.set(arg10341_1, { methods: [], fields: [], clone: undefined });
  }

  // A method call through a Dyn: the interface's method, run through its slot.
  /** @throws {CompileError} */
  dynCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: DynType): { type: Type; what: string } {
    if (this.typing().callableOf.has(this.typing().rec(t).of)) throw new CompileError("E0503", `a stored function is called directly, as '${this.receivers().placeText(callee.object)}(...)'`, callee.start, callee.end);
    const index = this.typing().rec(this.typing().rec(t).of).methods.findIndex((m) => m.name === callee.name);
    if (index < 0) {
      const hint = this.typing().rec(this.typing().rec(t).of).fields.some((f) => f.name === callee.name) ? "; it is a field, read without calling" : didYouMean(callee.name, this.receivers().memberNames(t));
      throw new CompileError("E0502", `property '${shownName(callee.name)}' does not exist on type '${this.typing().show(t)}'${hint}`, callee.start, callee.end);
    }
    const m: Method = { ...this.typing().rec(this.typing().rec(t).of).methods[index as usize]! };
    if (this.receivers().linked(callee)) {
      if (m.owned === true) throw unsupported("optional chains calling methods that take a Dyn over", callee);
      if (this.typing().promiseElement(m.returns) !== undefined) throw unsupported("optional chains calling async methods through a Dyn", callee);
      if (this.receivers().linkedRef(callee)) throw unsupported("optional chains calling methods through a reference to a Dyn", callee);
    }
    this.receivers().omittableCall(e, callee, m, this.typing().rec(this.typing().rec(t).of).name);
    if (m.generic !== undefined) throw new CompileError("E0211", `'${m.name}' is generic, a family of methods made one per call, and a Dyn's table holds one function per method, so it can't be called through a Dyn; take a type parameter bounded by '${this.typing().rec(this.typing().rec(t).of).name}' instead`, callee.start, callee.end);
    const async = this.typing().promiseElement(m.returns);
    if (async !== undefined && m.owned === true) throw unsupported("async methods taking their object over through a Dyn", callee);
    const mr = recOf(this.typing(), m.returns);
    if (mr?.kind === "interface" && async === undefined) {
      throw new CompileError("E0115", `'${m.name}' returns the interface type '${mr.name}', which each type implementing '${this.typing().rec(this.typing().rec(t).of).name}' gives its own way, so a Dyn can't call it; have it return 'Dyn<${mr.name}>'`, callee.start, callee.end);
    }
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${m.name}' takes no type arguments`, e.start, e.end);
    if (m.rest === true) {
      const packed = this.expecting().packRestOf(e, m.params.length);
      if (packed !== undefined && packed.kind === "call" && packed.callee.kind === "member") return this.dynCall(packed, packed.callee, t);
    }
    if (e.args.length !== m.params.length) throw new CompileError("E0501", `expected ${m.params.length} argument${m.params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    // A reference it gives borrows the Dyn, unless the call frees the Dyn's block.
    if (this.typing().holdsRef(m.returns)) {
      if (m.owned === true) throw new CompileError("E0209", `'${m.name}' takes its object over and frees it, so the reference it gives would point at nothing`, callee.start, callee.end);
      this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
    }
    // A boxed async generator's `next()` runs it on, changing it.
    const mutable = m.mutable === true || this.typing().generatorElement(this.typing().rec(t).of, true) !== undefined;
    if (m.owned === true) this.receivers().takesOver(callee.object, m.name);
    else if (mutable) this.receivers().mutates(callee.object, m.name);
    for (let i: usize = 0; i < e.args.length; i++) {
      const want = m.params[i]!;
      this.ctx.expect(e.args[i]!, want);
      const given = this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(e.args[i]!, given, want, "argument of type ", " is not assignable to parameter of type ", "");
    }
    const tables = this.ctx.tables();
    tables.dynCalls.setId(e.id, { index: index as usize, mutable, owned: m.owned === true });
    // An async method's future, boxed, borrows the Dyn until it is done.
    if (async !== undefined) {
      let lent: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) if (this.expecting().lends(a)) lent.push(cloneExpr(a));
      this.expecting().borrowsAt(e, lent);
      return { type: this.ctx.tables().typing.lentPromise(async), what: `'${m.name}'` };
    }
    if (m.throws !== undefined) this.ctx.raise(e, m.throws, `'${m.name}'`);
    return { type: m.returns, what: `'${m.name}'` };
  }

  // A call of a stored callable: whatever expression gives it, run through its one slot.
  // A call of a field holding an optional function: `o.f?.(x)`, or `o.f(x)` once a check found
  // it there.
  /** @throws {CompileError} */
  optionalFieldCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>): { type: Type; what: string } {
    const read = this.ctx.value(callee);
    if (this.expecting().isCallable(read)) return this.interop().callableCall(e, callee, read as DynType);
    const inner = this.optionalCallable(read);
    if (e.optional && inner !== undefined) return this.optionalCallableCall(e, callee, read as UnionType, inner);
    const name = callee.kind === "member" ? callee.name : "this function";
    throw new CompileError("E0108", `'${name}' may be missing, since its type is optional; call it as '${callee.kind === "member" ? this.receivers().placeText(callee) : name}?.()', or check it first`, e.start, e.end);
  }

  // The stored callable an Option holds, when it holds one and nothing else.
  optionalCallable(this: Mut<this>, t: Type): DynType | undefined {
    const r = recOf(this.typing(), t);
    if (r === undefined || r.kind !== "union" || r.members.length !== 2 || !r.members.includes("null")) return undefined;
    const held = r.members.find((m) => m !== "null")!;
    return this.expecting().isCallable(held) ? (held as DynType) : undefined;
  }

  // `f?.(x)`: the call when the Option holds a callable, nothing when it is empty.
  /** @throws {CompileError} */
  optionalCallableCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, read: UnionType, held: DynType): { type: Type; what: string } {
    if (e.callee.kind === "member" && this.receivers().linked(e.callee)) throw unsupported("optional calls in an optional chain", e);
    const fn = this.typing().callableOf.get(this.typing().rec(held).of)!;
    if (this.typing().promiseElement(this.typing().rec(fn).returns) !== undefined) throw unsupported("optional calls of functions giving a Promise", e);
    this.ctx.tables().optionalCallables.setId(e.id, read);
    return this.interop().callableCall(e, callee, held);
  }

  // A field read through a Dyn, through its slot: a copy of the value.
  /** @throws {CompileError} */
  dynField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: DynType): Type {
    if (this.receivers().linked(e)) throw unsupported("optional chains through a Dyn", e);
    const f = this.typing().rec(this.typing().rec(t).of).fields.find((x) => x.name === e.name);
    if ((f === undefined)) {
      const hint = this.typing().rec(this.typing().rec(t).of).methods.some((m) => m.name === e.name) ? "; it is a method, so call it" : didYouMean(e.name, this.receivers().memberNames(t));
      throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.typing().show(t)}'${hint}`, e.start, e.end);
    }
    // A copy of an Atomic, a Lock or a Dyn would change apart from the original.
    if (this.typing().interiorMutable(f.type) || this.typing().holdsHandle(f.type)) throw new CompileError("E0211", `'${e.name}' can't be read through a Dyn, which gives a copy of it, and a copy of a '${this.typing().show(f.type)}' would change apart from the one the Dyn holds; read it through a method`, e.start, e.end);
    this.ctx.tables().computed.addId(e.id);
    return f.type;
  }

  // Whether a place is inside the value a callback is passed: its parameter, or a field of it.
  private isParamPath(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" || e.kind === "index") return this.isParamPath(e.object);
    return e.kind === "ident" && this.ctx.view().arenas.localOf(this.ctx.held().locals.getById(e.id))?.param === true;
  }

  // Machine-applicable edit changing a single-declarator `const` local to `let`.
  constToLetFix(this: Mut<this>, id: LocalId): Fix[] {
    const at = this.ctx.view().arenas.localOf(id).constAt;
    if (at === undefined || at >= STD_BASE) return [];
    return [{ kind: "mut", message: `change 'const' to 'let' on '${this.ctx.view().arenas.localOf(id).name}'`, edits: [{ start: at, end: at + 5, text: "let" }] }];
  }

  // Machine-applicable `.clone()` fallback for moving out of a reference.
  cloneExprFix(this: Ref<this>, e: Ref<Expr>, type: Type): Fix[] {
    if (e.start >= STD_BASE) return [];
    const nonCloneable = this.typing().holdsHandle(type, true) || this.typing().holdsPart(type, (u) => {
      const r = recOf(this.typing(), u);
      return (r?.kind === "block" && (r.which === "Semaphore" || r.which === "Permit")) || r?.kind === "future" || r?.kind === "generator";
    }, true);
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
      ? [{ start: e.start, end: e.start, text: "(" }, { start: e.end, end: e.end, text: ").clone()" }]
      : [{ start: e.end, end: e.end, text: ".clone()" }];
    return [{ kind: "clone", message: "clone value out of reference", edits }];
  }

  // The literal type of `t.length` on a tuple whose count is known, if `e` is one.
  tupleLength(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member" || e.name !== "length" || e.optional) return undefined;
    const t = this.ctx.held().types.get(e.object);
    const held = t !== undefined && isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    return held !== undefined && this.typing().isTuple(held) ? this.ctx.tables().typing.tupleLength(held as ObjectType) : undefined;
  }

  // A readonly field can't change once constructed, nor can anything inside it. Only its own
  // class's constructor may assign it, through `this`.
  /** @throws {CompileError} */
  private readonly(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, target: Ref<Expr>, action: string): void {
    const found = this.ctx.held().types.get(e.object);
    const object = typeof found !== "string" && kindOf(this.typing(), found) === "ref" ? this.typing().rec(found as RefType).to : found;
    if (object !== undefined && stringLike(this.ctx.tables().typing, object)) throw new CompileError("E0802", `a string's '${e.name}' can't be changed; strings can't be changed, so build a new one instead`, target.start, target.end);
    // Through a mutable reference, the value written is someone else's: in an instance, its
    // field is as read-only as the field of the type it really is. A copy is the body's own.
    const own = object !== undefined && typeof object !== "string" ? this.typing().field(object, e.name) : undefined;
    const locked = own?.readonly === true || (this.throughMutable(e.object) && this.concreteField(e)?.readonly === true);
    if (typeof object === "string" || object === undefined || !locked) return;
    if (e.id === idOfExpr(target) && e.object.kind === "this" && this.ctx.st.self?.constructor === true && this.selfDeclares(e.name)) return;
    if (this.typing().isTuple(object)) throw new CompileError("E0208", `cannot ${action} '${this.receivers().placeText(target)}' because '${this.receivers().placeText(e.object)}' is a '${this.typing().show(object)}', whose elements are read-only`, target.start, target.end);
    const what = e.id === idOfExpr(target) ? `'${e.name}' because it is` : `'${this.receivers().placeText(target)}' because '${e.name}' is`;
    throw new CompileError("E0208", `cannot ${action} ${what} a read-only property`, target.start, target.end);
  }

  // Whether a place is reached through a mutable reference anywhere along its path; `this`
  // is one, to the object the method was called on.
  private throughMutable(this: Mut<this>, x: Ref<Expr>): boolean {
    const t = this.ctx.held().types.get(x);
    if (typeof t !== "string" && kindOf(this.typing(), t) === "ref" && this.typing().rec(t as RefType).mutable) return true;
    if (x.kind !== "member") return x.kind === "this" || x.kind === "super";
    return this.throughMutable(x.object);
  }

  // A field as the concrete types along its path declare it, type parameters taken as what
  // they stand for in this instance.
  private concreteField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): Field | undefined {
    const holder = this.concreteType(e.object);
    return (holder !== undefined) && typeof holder !== "string" ? this.typing().field(holder, e.name) : undefined;
  }

  private concreteType(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    if (e.kind !== "member") return this.loweredThrough(this.ctx.held().types.get(e));
    const holder = this.concreteType(e.object);
    return holder !== undefined && typeof holder !== "string" ? this.loweredThrough(this.typing().field(holder, e.name)?.type) : undefined;
  }

  // A type lowered, through a reference to it.
  private loweredThrough(this: Mut<this>, t: Type | undefined): Type | undefined {
    const low = t !== undefined ? this.ctx.tables().typing.lower(t) : undefined;
    return typeof low !== "string" && kindOf(this.typing(), low) === "ref" ? this.ctx.tables().typing.lower(this.typing().rec(low as RefType).to) : low;
  }

  // `e as written`: a conversion between numbers or into and out of a brand, or a widening.
  /** @throws {CompileError} */
  converted(this: Mut<this>, e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>, written: Type): Type {
    // A function type or a `Promise<T>` makes the value a stored one, as a declared variable's does.
    const to = this.ctx.tables().typing.stored(written);
    if (to !== written) this.ctx.expect(e.expr, to);
    const from = this.ctx.operand(e.expr);
    // A conversion the compiler wrote for a function taking a number checks nothing at run time:
    // a union that can be absent is refused here rather than failing as the program runs.
    if (this.ctx.tables().numericAs.has(e) && kindOf(this.typing(), from) === "union" && this.typing().rec(from as UnionType).members.includes("null")) {
      throw new CompileError("E0101", `expected a number, but this can be '${this.typing().show(from)}'; narrow it first, as with '!== null'`, e.expr.start, e.expr.end);
    }
    // A raw pointer converts to another, or to and from an address, only inside `unsafe`.
    const toPointer = typeof to !== "string" && this.typing().kindOf(to) === "pointer";
    const fromPointer = typeof from !== "string" && this.typing().kindOf(from) === "pointer";
    if (toPointer || fromPointer) {
      this.expecting().needsUnsafe("'as' with a raw pointer", { start: e.start, end: e.end });
      if (!((toPointer && (fromPointer || isInteger(from))) || (to === "usize" && fromPointer))) {
        throw new CompileError("E1006", `a raw pointer converts only to another raw pointer or a 'usize', not '${this.typing().show(toPointer ? from : to)}'`, e.start, e.end);
      }
      return to;
    }
    // A reference widened or narrowed to what it points to would be a copy nobody wrote.
    const read = this.ctx.held().types.get(e.expr) ?? from;
    const lowFrom = isRefType(this.typing(), from) || isRefType(this.typing(), read) ? this.ctx.tables().typing.lower(from) : undefined;
    if (lowFrom !== undefined && !this.typing().isCopy(lowFrom) && !isRefType(this.typing(), to) && (this.typing().optionRef(to) === undefined)) throw withFixes(new CompileError("E0202", `'as' can't take the value out of '${this.typing().show(read)}', which only borrows it; use '.clone()' for a copy`, e.start, e.end), this.cloneExprFix(e.expr, lowFrom));
    // A brand is made and taken apart with 'as', between its base and what converts to it.
    const fb = this.typing().unbranded(from);
    const tb = this.typing().unbranded(to);
    if (fb !== from || tb !== to) {
      // A refinement checks a literal while compiling, and any other value as the program runs.
      const refined = recOf(this.typing(), to);
      if (refined?.kind === "brand" && refined.refine !== undefined && from !== to) {
        if (!this.refinedLiteral(e.expr, to)) this.ctx.tables().refinedAs.addId(e.id);
      }
      if (tb !== to && this.ctx.adapt(e.expr, tb)) return to;
      if (isNumeric(fb) && isNumeric(tb)) return to;
      if (fb === tb || this.ctx.tables().typing.fits(fb, tb)) {
        if (from !== tb) this.ctx.coerce(e.expr, from, tb, "");
        return to;
      }
      if (this.narrowsFromUnion(from, to)) return to;
      throw new CompileError("E0111", `'${this.typing().show(from)}' can't be converted to '${this.typing().show(to)}' with 'as'`, e.start, e.end);
    }
    // A bigint becomes a number with 'as', truncated to an integer type's bits as
    // 'BigInt.asIntN' does; a number becomes a bigint only through 'BigInt(x)'.
    if (to === "bigint" && from !== "bigint") throw new CompileError("E0111", `'${this.typing().show(from)}' converts to a bigint with 'BigInt(x)', not 'as'`, e.start, e.end);
    if (from === "bigint" && (isNumeric(to) || to === "bigint")) return to;
    // Between other types, 'as' widens, or narrows a union by checking its tag at run time.
    if (!isNumeric(to) || !isNumeric(from)) {
      if (!(from === "boolean" && isInteger(to)) && (this.ctx.tables().typing.fits(from, to) || this.ctx.tables().typing.fits(from, written))) {
        this.ctx.coerce(e.expr, from, to, "");
        return to;
      }
      if (this.narrowsFromUnion(from, to)) return to;
      if (this.ctx.tables().typing.fits(to, from)) throw new CompileError("E0111", `'as' can't narrow '${this.typing().show(from)}' to '${this.typing().show(to)}', since nothing would check it while the program runs; narrow it with a check, like 'typeof', 'instanceof' or '!== null'`, e.start, e.end);
      if (!(from === "boolean" && isInteger(to))) throw new CompileError("E0111", `'${this.typing().show(from)}' can't be converted to '${this.typing().show(to)}' with 'as', since neither fits the other`, e.start, e.end);
    }
    return to;
  }

  // Whether `e` is a literal, which is checked against the refinement `to` while compiling.
  /** @throws {CompileError} */
  refinedLiteral(this: Mut<this>, e: Ref<Expr>, to: Type): boolean {
    const r = this.typing().rec(to as BrandType);
    const negated = e.kind === "unary" && e.op === "-";
    const of: Ref<Expr> = e.kind === "unary" && e.op === "-" ? e.operand : e;
    let value: bigint | f64 | string;
    if (of.kind === "int") value = negated ? -of.value : of.value;
    else if (of.kind === "float") value = negated ? -of.value : of.value;
    else if (of.kind === "string" && !negated) value = of.value;
    else return false;
    if (!refinementHolds(r.refine!, value)) {
      const shown = typeof value === "string" ? JSON.stringify(value) : typeof value === "bigint" ? value.toString() : String(value);
      throw new CompileError("E0101", `${shown} is not ${refinementWants(r.refine!, r.base)}, which '${this.typing().show(to)}' holds`, e.start, e.end);
    }
    return true;
  }

  // Whether `as` narrows a union to members it holds, which a check of its tag tells apart.
  private narrowsFromUnion(this: Mut<this>, from: Type, to: Type): boolean {
    const fr = recOf(this.typing(), from);
    if (fr === undefined || fr.kind !== "union") return false;
    const froms = fr.members.slice();
    const targets = membersOf(this.typing(), to);
    if (targets.length === 0) return false;
    for (const t of targets) {
      let held = false;
      for (const m of froms) {
        if (m === t || this.typing().unfold(m) === t || this.ctx.tables().typing.sameLowered(m, t)) held = true;
        else {
          const unfolded = this.typing().unfold(m);
          if (this.ctx.tables().typing.sameLowered(unfolded, t)) held = true;
        }
        if (held) break;
      }
      if (!held) return false;
    }
    return true;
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

  // An operand of an enum, a union of integer literals, works as an i64 too.
  widen(this: Mut<this>, e: Ref<Expr>, type: Type): Type {
    // A pattern's value is a string, as is a union of patterns and string literals.
    if (this.ctx.tables().typing.holdsPattern(type) && this.ctx.tables().typing.lower(type) === "string") {
      this.ctx.coercions().set(e, "string");
      return "string";
    }
    // The one base type every member is a literal of, if there is one.
    let base: Type | undefined = undefined;
    let first = true;
    for (const t of membersOf(this.typing(), type)) {
      const l = recOf(this.typing(), t);
      const b = l?.kind === "literal" ? this.typing().baseOf(t as LiteralType) : undefined;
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
