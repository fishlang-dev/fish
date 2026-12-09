import { stdModuleAt } from "./program.fsh";
import { KEPT_LOCAL, localRustIn, rustClassOf } from "./rust.fsh";
import { cloneSignature, shownName, isLifetime } from "./classes.fsh";
import { unsatisfied } from "./interfaces.fsh";
import { CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type { Expr, Interface, ObjectProp, Param, Pattern, Span, Stmt, TypeMember, TypeNode, TypeParam } from "./parser.fsh";
import { made, missing } from "./match.fsh";
import { fields, COUNTED_UNLOCKED, counted, interior, shareable } from "./resolve.fsh";
import { substituted } from "./generics.fsh";
import { TypeMap, type FutureType, TypeSet, SLEEP, YIELD_NOW, isFloat, isInteger, isNumeric, range, type DynType, type HandleType, type BlockType, type SharedType, type InteriorType, type InterfaceType, type Method, type RustClass, type Typing } from "./typing.fsh";
import type { ArrayType, VariantType, ClassType, ClosureType, Field, FunctionType, ObjectType, Type } from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { STD_BASE } from "./std.fsh";
import { parseExpression } from "./parser.fsh";
import type { BodyId, Body, LocalId } from "./arenas.fsh";
import { nextId, respanExpr, Rewrites, walk, walkWhile } from "./nodes.fsh";
import { cloneExpr, cloneJsName, cloneParam, clonePattern, cloneStmt, cloneTypeMember, cloneTypeNode, cloneTypeParam, idOfExpr, rebuiltExpr } from "./rebuild.fsh";
import { COMBINERS, type Call, type Combiner, type Context, GENERATOR_HELPERS, PREDICATES, ROUTE_METHODS, type RouteHandler, TIMER_KINDS, argCount, article, boundFunction, callNode, cloneTypeNodes, genericIn, isArray, isClassType, isDyn, isFutureOrHandle, isInterface, isRefType, joinedScope, kindOf, memberName, numberLiteral, patternName, placeholder, plainArg, recOf, refName, routerState, writtenAs } from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";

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
    return offset >= STD_BASE || stdModuleAt(this.ctx.tables().files, offset) !== undefined;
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
    if (callback.kind === "instantiation") return this.instantiationArrow(callback);
    if (callback.kind === "member") {
      const object: Ref<Expr> = callback.object;
      const onThis = object.kind === "this";
      const held = object.kind === "ident" ? `${object.name}` : "";
      const name = `${callback.name}`;
      const method = onThis || held !== "" ? this.methodNamed(onThis, held, name) : undefined;
      if (method === undefined) return undefined;
      return this.methodValue(callback.id, { start: callback.start, end: callback.end }, { start: object.start, end: object.end }, onThis, held, name, method);
    }
    if (callback.kind !== "ident") return undefined;
    const nested = this.ctx.st.owning ? undefined : this.ctx.peek(callback.name);
    if (nested !== undefined && this.ctx.nestedLocal(nested)) return this.nestedValue(callback, nested);
    const local = this.ctx.lookup(callback.name, undefined);
    if (local !== undefined) {
      const written = this.ctx.view().arenas.localOf(local).type;
      const held = this.ctx.tables().typing.lower(written);
      const kind = kindOf(this.typing(), held);
      if (kind === "closure" || kind === "function" || this.expecting().isCallable(held) || boundFunction(this.typing(), held) !== undefined) {
        throw new CompileError("E0801", `a local function passed by name isn't supported yet; write an arrow calling it, as in '(x) => ${callback.name}(x)'`, callback.start, callback.end);
      }
      return undefined;
    }
    const declared = this.ctx.view().arenas.bodyOf(this.ctx.byName().get(callback.name));
    return declared !== undefined && declared.comptime === undefined ? this.functionValue(callback, declared.bodyId) : undefined;
  }

  // `f<T>` as a value: an arrow taking f's parameters with its type arguments put in, calling
  // `f<T>` with them, so it is the one instance of f those arguments make.
  /** @throws {CompileError} */
  instantiationArrow(this: Mut<this>, e: Ref<Extract<Expr, { kind: "instantiation" }>>): Expr {
    const base: Ref<Expr> = e.expr;
    const name = base.kind === "ident" ? this.expecting().genericNamed(base) : undefined;
    const named = name === undefined ? undefined : this.ctx.view().arenas.bodyOf(this.ctx.byName().get(name));
    if (named === undefined) throw unsupported("instantiation expressions of anything but a generic function's name", e);
    if (named!.env !== undefined) throw unsupported("instantiation expressions of a nested function using locals of the function around it", e);
    const f = cloneSignature(named!);
    this.expecting().plainParams(f, e);
    let typeParams: TypeParam[] = [];
    if (f.typeParams !== undefined) for (const p of f.typeParams!) if (!isLifetime(p)) typeParams.push(cloneTypeParam(p));
    const counted = `expected ${typeParams.length} type argument${typeParams.length === 1 ? "" : "s"}, but got ${e.typeArgs.length}`;
    if (e.typeArgs.length > typeParams.length) throw new CompileError("E0106", counted, e.start, e.end);
    let given = new Map<string, TypeNode>();
    for (let k: usize = 0; k < typeParams.length; k++) {
      const p: Ref<TypeParam> = typeParams[k]!;
      if (k < e.typeArgs.length) given.set(p.name, cloneTypeNode(e.typeArgs[k]!));
      else if (p.default !== undefined) given.set(p.name, cloneTypeNode(p.default!));
      else throw new CompileError("E0106", counted, e.start, e.end);
    }
    const at = { start: e.start, end: e.end };
    const names = f.params.map((p, i) => (p.pattern.kind === "ident" && p.pattern.name !== name ? p.pattern.name : `arg${i}`));
    let params: Param[] = [];
    for (let k: usize = 0; k < f.params.length; k++) {
      const written: Ref<Param> = f.params[k]!;
      const type = written.type === undefined ? undefined : substituted(this.ctx.tables().ids, written.type!, given);
      params.push({ ...at, id: nextId(this.ctx.tables().ids), pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: names[k]!, ...at }, type, optional: written.optional, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false });
    }
    let typeArgs: TypeNode[] = [];
    for (const t of e.typeArgs) typeArgs.push(cloneTypeNode(t));
    const call: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: name!, ...at }, typeArgs, args: names.map((n): Expr => ({ id: nextId(this.ctx.tables().ids), kind: "ident", name: n, ...at })), optional: false, ...at };
    const returnType = f.returnType === undefined ? undefined : substituted(this.ctx.tables().ids, f.returnType!, given);
    const throws = f.throws === undefined ? undefined : substituted(this.ctx.tables().ids, f.throws!, given);
    let made: Extract<Expr, { kind: "arrow" }> = { id: 0, kind: "arrow", move: false, async: false, typeParams: [], params, returnType, throws, body: call, ...at };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replace(e, made);
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // `double` named where a value is wanted becomes `(x) => double(x)`, its parameters and their
  // types its declaration's, capturing nothing, so it passes, stores and boxes as any closure.
  /** @throws {CompileError} */
  functionValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>, fId: BodyId): Expr | undefined {
    const written = e.name;
    // A generic one given as a callback is the instance the callback's types make.
    if (genericIn(this.ctx.view().arenas.bodyOf(fId))) return this.expecting().instanceArrow(e);
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: written, start: e.start, end: e.end };
    return this.callingArrow(e.id, { start: e.start, end: e.end }, written, [written], fId, callee);
  }

  // A method named as a value, `c.get` or `this.handle`, is the closure calling it on that
  // receiver, which it borrows as any closure does. The receiver is `this` or a variable, so the
  // closure reads the same one each time.
  /** @throws {CompileError} */
  methodValue(this: Mut<this>, id: usize, at: Span, from: Span, onThis: boolean, held: string, name: string, mId: BodyId): Expr {
    if (genericIn(this.ctx.view().arenas.bodyOf(mId))) throw unsupported("generic methods used as values", at);
    const receiver: Expr = onThis ? { id: nextId(this.ctx.tables().ids), kind: "this", start: from.start, end: from.end } : { id: nextId(this.ctx.tables().ids), kind: "ident", name: held, start: from.start, end: from.end };
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: receiver, name, optional: false, start: at.start, end: at.end };
    const avoid = onThis ? [name] : [name, held];
    return this.callingArrow(id, at, onThis ? `this.${name}` : `${held}.${name}`, avoid, mId, callee)!;
  }

  // The method `name` read on `this`, or on the variable `held`, names: one of the class of its
  // instance, which has no field of that name.
  /** @throws {CompileError} */
  methodNamed(this: Mut<this>, onThis: boolean, held: string, name: string): BodyId | undefined {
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
    if (typeof plain === "string" || recOf(this.typing(), plain)?.kind !== "class") return undefined;
    if (this.typing().field(plain, name) !== undefined) return undefined;
    const classId = this.ctx.classOf(plain as ClassType);
    return this.expecting().inheritedIn(classId, "methods", name)?.bodyId;
  }

  // The closure calling the declared function `fId`, refused where it can't be one.
  /** @throws {CompileError} */
  private callingArrow(this: Mut<this>, id: usize, e: Span, written: string, avoid: string[], fId: BodyId, callee: Expr): Expr | undefined {
    const f = this.ctx.view().arenas.bodyOf(fId);
    if (f.foreign === true) throw unsupported(`${f.rust !== undefined ? "Rust" : "C"} functions used as values`, e);
    // A package's function Fish couldn't type is refused where it is used as a value too.
    let refused = f.js !== undefined ? this.ctx.tables().typing.jsUncalled.get(f) : undefined;
    if (refused !== undefined) {
      if (refused.note === undefined) refused.note = { message: `'${f.js!.name}' is used here`, start: e.start, end: e.end };
      throw refused;
    }
    if (f.throws !== undefined) throw unsupported("functions that throw used as values", e);
    // Typed where it is declared, so a type name means what it means there.
    const fnInstance = this.ctx.instanceOf(fId, undefined);
    const types = this.ctx.paramTypes(fnInstance);
    return this.arrowCalling(id, e, written, avoid, fId, types, callee);
  }

  // `add` named as a callback, a nested function, is the closure calling it with its parameters,
  // so each call borrows what `add` uses, as a call of it written in the body does.
  /** @throws {CompileError} */
  private nestedValue(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>, local: LocalId): Expr | undefined {
    const written = this.ctx.view().arenas.localOf(local).type;
    const lowered = this.ctx.tables().typing.lower(written);
    const called = this.ctx.closureBody(lowered as ClosureType);
    const fId = this.ctx.view().arenas.instanceOf(called).body;
    const types = this.typing().rec(lowered as ClosureType).params.slice();
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: e.name, start: e.start, end: e.end };
    return this.arrowCalling(e.id, { start: e.start, end: e.end }, e.name, [e.name], fId, types, callee);
  }

  // The closure calling `callee` with the parameters of the function `fId`, typed `given`, in
  // place of the node `id` at `e`; `written` is how the function is named in messages, and
  // `avoid` the names its parameters can't take.
  /** @throws {CompileError} */
  private arrowCalling(this: Mut<this>, id: usize, e: Span, written: string, avoid: string[], fId: BodyId, given: Type[], callee: Expr): Expr | undefined {
    const f = this.ctx.view().arenas.bodyOf(fId);
    for (const p of f.params) {
      if (this.ctx.view().defaulted.has(p) || p.comptime || p.rest) throw unsupported(p.comptime ? "functions with comptime parameters used as values" : p.rest ? "functions with rest parameters used as values" : "functions with defaulted parameters used as values", e);
    }
    // A function it takes is a stored callable, as a function type's parameters are.
    let types: Type[] = [];
    for (const t of given) {
      const bound = boundFunction(this.typing(), t);
      const fn = bound !== undefined ? bound : t;
      const r = recOf(this.typing(), fn);
      const stored = r?.kind === "function" && r.generic === undefined ? this.ctx.tables().typing.stored(fn as FunctionType) : t;
      if (kindOf(this.typing(), stored) === "function" || kindOf(this.typing(), stored) === "closure" || boundFunction(this.typing(), stored) !== undefined) throw unsupported("functions taking functions used as values", e);
      types.push(stored);
    }
    const at = { start: e.start, end: e.end };
    // A parameter keeps its name unless it would hide the function, or has none of its own.
    const declared = this.ctx.view().arenas.bodyOf(fId);
    let names: string[] = [];
    let optional: boolean[] = [];
    let i: usize = 0;
    for (const p of declared.params) {
      names.push(p.pattern.kind === "ident" && !avoid.includes(p.pattern.name) && p.pattern.name !== declared.name ? p.pattern.name : `${avoid[0]!}-arg${i}`);
      optional.push(p.optional);
      i++;
    }
    let clones: boolean[] = [];
    for (const t of types) clones.push(!this.typing().isCopy(t));
    let params: Param[] = [];
    for (let i: usize = 0; i < names.length; i++) {
      const id = nextId(this.ctx.tables().ids);
      const p: Param = { start: at.start, end: at.end, id, pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: names[i]!, start: at.start, end: at.end }, type: undefined, optional: optional[i]!, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false };
      this.ctx.tables().presetParams.set(cloneParam(p), types[i]!);
      const tables = this.ctx.tables();
      tables.namedParams.set(cloneParam(p), { fn: written, names: names.slice(), clones: clones.slice() });
      params.push(p);
    }
    let args: Expr[] = [];
    for (const n of names) args.push({ id: nextId(this.ctx.tables().ids), kind: "ident", name: n, start: at.start, end: at.end });
    const callId = nextId(this.ctx.tables().ids);
    const call: Expr = { id: callId, kind: "call", callee, typeArgs: [], args, optional: false, start: at.start, end: at.end };
    const tables = this.ctx.tables();
    const arrow = tables.rewrites.replaceAt(id, { id: 0, kind: "arrow", move: false, async: false, typeParams: [], params, returnType: undefined, body: call, start: at.start, end: at.end });
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // Refuses a type with a part JSON can't hold, saying why.
  /** @throws {CompileError} */
  jsonable(this: Mut<this>, t: Type, at: Ref<Span>, verb: string) {
    // What an unknown holds is known once the whole program is checked, and checked then.
    if (this.typing().holdsPart(t, (u) => this.typing().isUnknown(u), true)) {
      if (verb !== "written as") throw new CompileError("E0509", "'JSON.parse' can't read into an 'unknown', which holds only what the program puts in one; read into 'Json' to take any JSON", at.start, at.end);
      this.ctx.tables().unknownJson.push({ start: at.start, end: at.end });
    }
    const part = this.unjsonPart(t);
    // A 'never' holds no value, so there is nothing to write: an optional parameter of an
    // implicit type parameter is 'never' in a call leaving it out.
    if (part === undefined || (part === "never" && verb === "written as")) return;
    const r = recOf(this.typing(), part);
    const declared = r !== undefined && r.kind === "class" ? this.expecting().cls(part as ClassType).node.start : 0;
    const secret = r !== undefined && r.kind === "class" && this.fromStd(declared) && this.ctx.declares(part as ClassType, "expose");
    const why = r === undefined ? "it has no JSON form"
      : secret ? "a Secret never is; write its '.expose()' value where it is meant to go"
      : r.kind === "class" ? `a class is ${verb} JSON when it has '@derive(Json)', which '${r.name}' doesn't`
      : r.kind === "variant" ? `an enum holding values is ${verb} JSON when it has '@derive(Json)', which '${r.enum}' doesn't`
      : r.kind === "map" ? (r.set ? "a Set has no JSON form; use an array of its members" : "only a Map with string keys has a JSON form, an object")
      : "it has no JSON form";
    throw new CompileError("E0509", `values of type '${this.typing().show(part)}' can't be ${verb} JSON: ${why}`, at.start, at.end);
  }

  // Whether JSON can write t, with nothing left to ask once the program is checked.
  /** @throws {CompileError} */
  writable(this: Mut<this>, t: Type): boolean {
    return !this.typing().holdsPart(t, (u) => this.typing().isUnknown(u), true) && this.unjsonPart(t) === undefined;
  }

  // The first part of t JSON can't hold. Whether a class or a data enum derives Json is asked
  // outside the walk, which can't lend the checker: the walk stops at the first not yet known,
  // which is asked and the walk run again, so they are asked in the order the walk reaches them.
  /** @throws {CompileError} */
  private unjsonPart(this: Mut<this>, t: Type): Type | undefined {
    let known = new TypeMap<ClassType | VariantType, boolean>();
    for (;;) {
      const part = this.ctx.tables().typing.unjson(t, (c) => known.get(c) === true);
      const kind = kindOf(this.typing(), part);
      if (part === undefined || (kind !== "class" && kind !== "variant") || known.has(part as ClassType)) return part;
      known.set(part as ClassType, this.derivesJson(part as ClassType));
    }
  }

  /** @throws {CompileError} */
  private derivesJson(this: Mut<this>, t: ClassType | VariantType): boolean {
    const r = this.typing().rec(t);
    if (r.kind === "variant") {
      const name = r.enum;
      for (const info of this.ctx.enums().values()) if (info.data !== undefined && info.data.name === name && info.data.json) return true;
      return false;
    }
    const derives = this.expecting().cls(t as ClassType).node.derives;
    return derives !== undefined && derives.includes("Json");
  }

  // A method calling a callback converts each value it passes to the parameter's type, so a
  // literal may widen, except a reference or, with `converted` false, an index, which it passes
  // as it is. The argument always comes, so the parameter can't be optional.
  /** @throws {CompileError} */
  passedExactly(this: Mut<this>, name: string, given: Type, written: Type, p: Ref<Param> | undefined, at: Ref<Span>, converted = true) {
    const optional = p !== undefined && (p.optional || this.ctx.view().defaulted.has(p));
    if (optional && !this.ctx.tables().typing.sameLowered(given, written)) throw new CompileError("E0506", `'${name}' always passes its callback this argument, so the parameter can't be optional or have a default`, at.start, at.end);
    if (this.ctx.tables().typing.sameLowered(given, written) || (converted && !isRefType(this.typing(), given) && this.ctx.tables().typing.fits(given, written))) return;
    if (optional) throw new CompileError("E0506", `'${name}' always passes its callback this argument, so the parameter can't be optional or have a default`, at.start, at.end);
    // A declared function given by name takes its own value, which a lent element isn't.
    const named = p !== undefined ? this.ctx.view().namedParams.get(p) : undefined;
    if (named !== undefined && isRefType(this.typing(), given)) {
      const to = this.typing().rec(given).to;
      if (this.ctx.tables().typing.sameLowered(to, written)) {
        let passed: string[] = [];
        for (let i: usize = 0; i < named.names.length; i++) passed.push(named.clones[i] === true ? `${named.names[i]!}.clone()` : named.names[i]!);
        const arrow = `(${named.names.join(", ")}) => ${named.fn}(${passed.join(", ")})`;
        throw new CompileError("E0506", `'${name}' lends its callback ${article(this.typing().show(given))}, and '${named.fn}' takes its own '${this.typing().show(written)}'; write '${arrow}', or have '${named.fn}' take a '${this.typing().show(given)}'`, at.start, at.end);
      }
    }
    throw new CompileError("E0506", `'${name}' passes its callback ${article(this.typing().show(given))} here, not ${article(this.typing().show(written))}`, at.start, at.end);
  }

  // A closure that moves a capture out of itself can run only once, which a method calling it
  // again and again can't allow.
  /** @throws {CompileError} */
  runsOften(this: Mut<this>, c: ClosureType, name: string, calls: string, at: Ref<Span>) {
    const once = this.typing().rec(c).once;
    if (once !== undefined) throw new CompileError("E0210", `'${name}' calls ${calls}, but this closure moves '${once}' out, so it can run only once; clone it inside instead`, at.start, at.end);
  }

  // An argument checked against the parameter type it is passed as.
  /** @throws {CompileError} */
  argumentTo(this: Mut<this>, x: Ref<Expr>, to: Type): void {
    this.ctx.expect(x, to);
    const got = this.ctx.value(x);
    this.ctx.coerceAs(x, got, to, "argument of type ", " is not assignable to parameter of type ", "");
  }

  // A `spawn` of a Promise: the task runs on any thread, so it must own all it uses.
  /** @throws {CompileError} */
  spawnOf(this: Mut<this>, e: Ref<Call>, spawning: string): { type: Type; what: string } {
    const t = this.ctx.value(e.args[0]!);
    const r = recOf(this.typing(), t);
    if (r?.kind !== "future" || t === YIELD_NOW || t === SLEEP || this.ctx.tables().typing.leafOf.has(t as FutureType)) throw new CompileError("E0305", `'spawn' needs a Promise from an async function's call, not '${this.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
    const blocker = this.unsent(t);
    if (blocker !== undefined) {
      throw new CompileError("E0303", `'${spawning}' runs this ${spawning === "spawn" ? "Promise" : "function"} on another thread, so it must own everything it uses; it holds a '${this.typing().show(blocker)}', which ${rustClassOf(this.ctx.tables().typing, blocker)?.local === true ? KEPT_LOCAL : typeof blocker !== "string" && this.typing().kindOf(blocker) === "pointer" ? "is a raw pointer no thread can vouch for; pass an owned value, or a clone" : typeof blocker !== "string" && this.typing().kindOf(blocker) === "interior" ? "changes without a lock, so only one thread may use it; use an 'Atomic' or a 'Lock' instead" : typeof blocker !== "string" && this.typing().kindOf(blocker) === "shared" ? COUNTED_UNLOCKED : "borrows from this function; pass an owned value, or a clone"}`, e.args[0]!.start, e.args[0]!.end);
    }
    const given = localRustIn(this.ctx.tables().typing, r.gives);
    if (given !== undefined) throw new CompileError("E0303", `'${spawning}' gives its result to whoever awaits it, on any thread, so it can't give a '${this.typing().show(given)}', which ${KEPT_LOCAL}`, e.args[0]!.start, e.args[0]!.end);
    return { type: this.ctx.tables().typing.handleType(r.gives, r.throws), what: "'spawn'" };
  }

  // `taskGroup(async (group) => ...)`: the closure's call with a new group, whose future is done
  // once the closure and every task spawned into the group are. It is awaited where it is made,
  // as a combined future is.
  /** @throws {CompileError} */
  taskGroup(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const example = "as in 'await taskGroup(async (group) => { group.spawn(work()); })'";
    if (!this.ctx.st.async) throw new CompileError("E0301", "'taskGroup' can only be used inside an 'async' function, where the runtime is running", e.callee.start, e.callee.end);
    if (!this.ctx.view().awaitedNow.has(e)) throw new CompileError("E0305", `'taskGroup' is awaited where it is called, ${example}`, e.start, e.end);
    if (e.args.length !== 1 && e.args.length !== 2) throw new CompileError("E0305", `'taskGroup' takes one async arrow function, after '{ maxConcurrent: n }' when its tasks are limited, ${example}`, e.start, e.end);
    const given: Ref<Expr> = e.args[e.args.length - 1]!;
    const limit = e.args.length === 2 ? this.groupLimit(e.args[0]!) : undefined;
    if (given.kind !== "arrow" || !given.async || given.params.length !== 1) throw new CompileError("E0305", `'taskGroup' takes an async arrow function written in place, which takes the group, ${example}`, given.start, given.end);
    const group = this.ctx.tables().typing.blockType("TaskGroup");
    const signature = this.ctx.tables().typing.functionType(["group"], [group], "void");
    this.ctx.tables().typing.groupCallbacks.add(signature);
    this.ctx.tables().typing.openThrows.add(signature);
    const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "task group", start: given.start, end: given.start };
    const limited: Expr[] = limit === undefined ? [] : [limit];
    const fresh: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: made, typeArgs: [], args: limited, optional: false, start: given.start, end: given.start };
    const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(given), typeArgs: [], args: [fresh], optional: false, start: given.start, end: given.end };
    this.ctx.expect(given, signature);
    const later = this.ctx.tables();
    const replaced = later.rewrites.replace(e, { ...e, args: [run] });
    const t = replaced.kind === "call" ? this.ctx.value(replaced.args[0]!) : "void";
    const r = recOf(this.typing(), t);
    if (r?.kind !== "future") throw new CompileError("E0305", `'taskGroup' takes an async arrow function written in place, which takes the group, ${example}`, given.start, given.end);
    this.ctx.tables().groupCalls.addId(replaced.id);
    return { type: this.ctx.tables().typing.groupFuture(t as FutureType, { start: e.start, end: e.end }), what: "'taskGroup'" };
  }

  // The `n` of `taskGroup({ maxConcurrent: n }, ...)`, the argument the group is made with.
  /** @throws {CompileError} */
  private groupLimit(this: Mut<this>, options: Ref<Expr>): Expr {
    const message = "'taskGroup' takes its options as '{ maxConcurrent: n }' written in place, as in 'await taskGroup({ maxConcurrent: 4 }, async (group) => { ... })'";
    if (options.kind !== "object" || options.props.length !== 1) throw new CompileError("E0305", message, options.start, options.end);
    const p: Ref<ObjectProp> = options.props[0]!;
    if (p.kind === "property" && p.key === "maxConcurrent") return cloneExpr(p.value);
    if (p.kind === "shorthand" && p.name === "maxConcurrent" && p.default === undefined) return { id: nextId(this.ctx.tables().ids), kind: "ident", name: p.name, start: p.start, end: p.end };
    throw new CompileError("E0305", message, p.start, p.end);
  }

  // `group.spawn(p)`: the Promise runs as a task the group waits for. What it throws surfaces
  // where the group is awaited, so it joins what the group's closure throws; only that closure's
  // own body, spawning into its own group, can say so.
  /** @throws {CompileError} */
  groupSpawn(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'TaskGroup' methods", callee);
    if (e.args.length !== 1) throw new CompileError("E0305", "'spawn' takes the Promise to run, like 'group.spawn(save(user))'", e.start, e.end);
    const given: Ref<Expr> = e.args[0]!;
    if (given.kind === "arrow" && given.async && given.params.length === 0) {
      const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(given), typeArgs: [], args: [], optional: false, start: given.start, end: given.end };
      const then = this.ctx.tables();
      const made = then.rewrites.replace(e, { ...e, args: [run] });
      if (made.kind === "call") return this.groupSpawned(made, callee);
    }
    return this.groupSpawned(e, callee);
  }

  /** @throws {CompileError} */
  private groupSpawned(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const handle = this.spawnOf(e, "spawn").type as HandleType;
    const throws = this.typing().rec(handle).throws;
    if (throws !== undefined) {
      const local = callee.object.kind === "ident" ? this.ctx.held().locals.getById(callee.object.id) : undefined;
      const own = this.ctx.st.grouping && local !== undefined && this.ctx.view().arenas.localOf(local).param;
      if (!own) throw new CompileError("E0306", `this task can throw '${this.typing().show(throws)}', which only the group's own closure can pass to its 'await taskGroup'; spawn it in that closure's body, or catch the error inside the task with try/catch`, e.args[0]!.start, e.args[0]!.end);
      this.ctx.raisePast(e, throws);
    }
    return { type: "void", what: "'spawn'" };
  }

  /** @throws {CompileError} */
  socketStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, which: "TcpListener" | "TcpStream" | "UnixListener" | "UnixStream" | "UdpSocket"): { type: Type; what: string } {
    const listens = which === "TcpListener" || which === "UnixListener" || which === "UdpSocket";
    const internal = e.start >= STD_BASE && (which === "TcpListener" || which === "TcpStream") && callee.name === "unix";
    const unix = internal || which === "UnixListener" || which === "UnixStream";
    const method: "bind" | "connect" = listens ? "bind" : "connect";
    if (callee.name !== method && !internal) throw new CompileError("E0502", `'${which}' has no static method '${callee.name}'; it has '${method}'`, callee.start, callee.end);
    const name = `'${which}.${callee.name}'`;
    if (!this.ctx.st.runtime && e.start < STD_BASE) throw new CompileError("E0301", `${name} works only when 'main' is an async function, whose runtime waits on sockets`, e.start, e.end);
    // Connecting waits, so it may take an AbortSignal; binding doesn't.
    const most: usize = unix ? 1 : 2;
    const signalled = method === "connect" && e.args.length === most + 1;
    const example = unix ? `like '${which}.${method}("/tmp/app.sock")'` : `like '${which}.${method}("127.0.0.1", 8080)'`;
    if (e.args.length !== most && !signalled) throw new CompileError("E0504", `${name} takes ${unix ? "a socket path" : "a host address and a port"}, ${example}${method === "connect" ? ", and may take an AbortSignal" : ""}`, e.start, e.end);
    if (signalled) this.signalArgument(e.args[most]!, name);
    this.ctx.expect(e.args[0]!, "string");
    const h = this.ctx.value(e.args[0]!);
    const arg5065_1 = unix ? `the socket path is a 'string' like "/tmp/app.sock", not '${this.typing().show(h)}'` : `the host is a 'string' like "127.0.0.1", not '${this.typing().show(h)}'`;
    this.ctx.coerce(e.args[0]!, h, "string", arg5065_1);
    if (!unix) {
      this.ctx.expect(e.args[1]!, "i64");
      const p = this.ctx.value(e.args[1]!);
      const arg5081_1 = `the port is an 'i64', not '${this.typing().show(p)}'`;
      this.ctx.coerce(e.args[1]!, p, "i64", arg5081_1);
    }
    const gives: Type = unix || which === "UdpSocket" ? this.ctx.tables().typing.blockType(which) : "void";
    const error = this.socketError(signalled);
    return { type: this.ctx.tables().typing.leafFuture(method, gives, error, signalled), what: name };
  }

  // The std `IoError` class, which failed socket calls throw.
  ioError(this: Mut<this>): Type {
    return this.ctx.view().arenas.classOf(this.ctx.classes().get("IoError")!).type;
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
    const arg5071_1 = `${what} takes an 'AbortSignal' to stop waiting early, not '${this.typing().show(given)}'`;
    this.ctx.coerce(a, given, lent, arg5071_1);
  }

  // `new Promise<T>(executor)`, rewritten as the prelude's cell its executor settles, awaited.
  // T is written or the `Promise<T>` it meets; reject's error is its annotation's, or what the
  // function declares it throws, or `Error`.
  /** @throws {CompileError} */
  promiseNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, list: Ref<Expr[]>): Expr {
    const example = "as in 'new Promise<i64>((resolve, reject) => resolve(1))'";
    if (list.length !== 1 || list[0]!.kind === "spread") throw new CompileError("E0305", `'new Promise' takes one executor, ${example}`, e.start, e.end);
    if (e.typeArgs.length > 1) throw new CompileError("E0305", "'Promise' takes one type argument, what it gives", e.start, e.end);
    return this.promiseFrom(e, list[0]!, example);
  }

  /** @throws {CompileError} */
  private promiseFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, executor: Ref<Expr>, example: string): Expr {
    const expected = this.ctx.exprsState.wanted.get(e);
    // A stored `Promise<T>`, or one a parameter takes, gives its T and can't throw; one awaited
    // where a T is wanted gives that T and may.
    const stored = expected === undefined ? undefined : this.expecting().promiseMet(expected);
    let gives: Type | undefined = undefined;
    if (e.typeArgs.length > 0) gives = this.ctx.resolveType(e.typeArgs[0]!);
    else gives = stored !== undefined ? stored : this.ctx.exprsState.awaitedAs.get(e);
    if (gives === undefined) throw new CompileError("E0305", `can't tell what this Promise gives; write it, ${example}`, e.start, e.end);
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
      if (executor.params.length > 1 && executor.params[1]!.type !== undefined) annotated = cloneTypeNode(executor.params[1]!.type!);
    } else if (executor.kind === "ident" && (this.ctx.lookup(executor.name, undefined) === undefined)) {
      const body = this.ctx.view().arenas.bodyOf(this.ctx.byName().get(executor.name));
      if (body !== undefined) {
        declared = true;
        declaredAsync = body.async === true;
        declaredTakes = body.params.length;
        if (body.params.length > 1 && body.params[1]!.type !== undefined) annotated = cloneTypeNode(body.params[1]!.type!);
      }
    }
    let raw: Type | undefined = undefined;
    if (!declared) {
      const t = this.ctx.value(executor);
      raw = this.ctx.tables().typing.lower(t);
    }
    const bound = raw !== undefined ? boundFunction(this.typing(), raw) : undefined;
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
    if (!declared && !typed) throw new CompileError("E0305", `'new Promise' takes an executor, a function given 'resolve' and 'reject', ${example}; not '${this.typing().show(held!)}'`, executor.start, executor.end);
    const returned = typed ? recOf(this.typing(), fnReturns) : undefined;
    let async = declaredAsync;
    if (!async && returned !== undefined) {
      const inner = returned.kind === "dyn" ? returned.of : fnReturns;
      async = returned.kind === "future" || this.typing().promiseElement(inner) !== undefined;
    }
    if (async) throw new CompileError("E0305", "an executor runs at once, so it can't be async; call an async function that awaits and then calls 'resolve' instead", executor.start, executor.end);
    const takes = declared ? declaredTakes : fnParams.length;
    const rejects = takes >= 2;
    if (rejects && stored !== undefined) throw new CompileError("E0305", `a Promise stored as a '${this.typing().show(expected!)}' can't throw yet, so its executor can't take 'reject'; await it where it is made, or resolve it with a value saying it failed`, executor.start, executor.end);
    // Reject's own type, written on the executor's parameter or in its signature.
    const reason = annotated !== undefined ? this.ctx.resolveType(annotated) : fnParams.length > 1 ? fnParams[1]! : undefined;
    const rejecting = recOf(this.typing(), reason);
    let signature: Type[] | undefined = undefined;
    if (rejecting?.kind === "function") signature = rejecting.params.slice();
    else if (reason !== undefined && this.expecting().isCallable(reason)) {
      const arg5194_1 = this.typing().rec(reason as DynType).of;
      const callable = this.typing().callableOf.get(arg5194_1);
      const cr = recOf(this.typing(), callable);
      if (cr?.kind === "function") signature = cr.params.slice();
    }
    if (reason !== undefined && (signature === undefined || signature.length !== 1)) throw new CompileError("E0305", `'reject' takes the error it fails with, as in 'reject: (reason: Error) => void', not '${this.typing().show(reason)}'`, annotated !== undefined ? annotated.start : executor.start, annotated !== undefined ? annotated.end : executor.end);
    let error: Type;
    if (signature !== undefined && signature.length > 0) error = signature[0]!;
    else {
      const thrown = this.ctx.throwsDeclared();
      error = thrown !== undefined ? thrown : this.ctx.view().arenas.classOf(this.ctx.classes().get("Error")!).type;
    }
    const variant = `${rejects ? "" : " resolve"}${gives === "void" ? " void" : ""}`;
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    if (rejects) typeArgs.push(this.presetNode(error, e));
    const at = { start: e.start, end: e.end };
    const cell: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: `promise cell${variant}`, ...at }, typeArgs: cloneTypeNodes(typeArgs), args: [cloneExpr(executor)], optional: false, ...at };
    const awaitId = nextId(this.ctx.tables().ids);
    const tables = this.ctx.tables();
    const awaited = tables.rewrites.replace(e, { id: 0, kind: "call", callee: { id: awaitId, kind: "ident", name: `promise await${variant}`, ...at }, typeArgs: cloneTypeNodes(typeArgs), args: [cloneExpr(cell)], optional: false, ...at });
    if (gives !== "void") {
      const resolves = rejects ? "" : " resolve";
      const tables = this.ctx.tables();
      tables.promiseVariants.set(cell, { name: `promise cell${resolves}`, typeArgs: cloneTypeNodes(typeArgs) });
      const later = this.ctx.tables();
      later.promiseVariants.setId(awaited.id, { name: `promise await${resolves}`, typeArgs });
    }
    return awaited;
  }

  // A type argument for a rewritten call, standing for a type already known.
  presetNode(this: Mut<this>, t: Type, at: Ref<Span>): TypeNode {
    const made: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: this.typing().show(t), args: [], start: at.start, end: at.end };
    this.ctx.tables().presetTypes.set(cloneTypeNode(made), t);
    return made;
  }

  // `setTimeout(callback, ms)`, `setInterval`, `setImmediate(callback)`, `queueMicrotask` and
  // std's `__nextTick` behind `process.nextTick`, and the clears, rewritten as the std's timers.
  /** @throws {CompileError} */
  timerCall(this: Mut<this>, e: Ref<Call>, called: string): Call {
    const name = called === "__nextTick" ? "process.nextTick" : called;
    const at = { start: e.start, end: e.end };
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    if (e.args.some((a) => a.kind === "spread")) throw new CompileError("E0504", `'${name}' takes its arguments written out, not spread`, e.start, e.end);
    if (name === "clearTimeout" || name === "clearInterval" || name === "clearImmediate") {
      if (e.args.length > 1) throw new CompileError("E0504", `'${name}' takes the timer to clear`, e.start, e.end);
      const cleared: Expr = e.args.length > 0 ? cloneExpr(e.args[0]!) : { id: nextId(this.ctx.tables().ids), kind: "null", start: at.start, end: at.end };
      return this.timerHelper(e, "timeout clear", [cleared]);
    }
    // The runtime's kind of timer: a timeout, an interval, a tick, a microtask or an immediate.
    const kind = TIMER_KINDS.indexOf(called);
    const due = kind < 2;
    if (e.args.length === 0) throw new CompileError("E0504", due ? `'${name}' takes the function to run, then the milliseconds to wait` : `'${name}' takes the function to run`, e.start, e.end);
    if (!this.ctx.st.runtime && !this.ctx.st.async && e.start < STD_BASE && stdModuleAt(this.ctx.tables().files, e.start) === undefined) throw new CompileError("E0301", `'${name}' can only be used inside an 'async' function here, where the runtime is running`, e.callee.start, e.callee.end);
    this.ctx.tables().timerNames.setId(e.id, name);
    const first: usize = due ? 2 : 1;
    if (kind === 2 || kind === 3) {
      if (e.args.length > 1) throw new CompileError("E0504", `'${name}' takes only the function to run; pass values through an arrow, as in '${name}(() => f(a))'`, e.args[1]!.start, e.args[e.args.length - 1]!.end);
    } else if (e.args.length > first + 2) throw new CompileError("E0504", `'${name}' passes at most two arguments on to its function so far; pass the rest through an arrow, as in '${name}(() => f(a, b, c)${due ? ", ms" : ""})'`, e.args[first + 2]!.start, e.args[e.args.length - 1]!.end);
    // What it passes on is captured when the timer is set, so each is a name or a literal, which
    // capturing then and reading later can't tell apart.
    let passed: Expr[] = [];
    for (let i: usize = first; i < e.args.length; i++) passed.push(cloneExpr(e.args[i]!));
    for (const x of passed) if (!plainArg(x)) throw new CompileError("E0504", `'${name}' passes on a name or a literal; give this value a name first, as in 'const v = ...; ${name}(f, ${due ? "ms, " : ""}v)'`, x.start, x.end);
    // The callback runs inside an async arrow the timer keeps, which owns what it captures. It is
    // named or written in place, so making that arrow evaluates nothing early or late.
    const callback = this.timerCallback(e.args[0]!, passed, name);
    const span = { start: callback.start, end: callback.end };
    // Each run passes its own copy of a value that doesn't copy, as each of node's runs passes it.
    let given: Expr[] = [];
    for (let i: usize = 0; i < passed.length; i++) given.push(this.timerPassed(passed[i]!));
    const run: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(callback), args: given, typeArgs: [], optional: false, start: span.start, end: span.end };
    const body: Expr = this.givesPromise(callback) ? { id: nextId(this.ctx.tables().ids), kind: "unary", op: "await", operand: run, start: span.start, end: span.end } : run;
    // An async arrow taking nothing is what the timer keeps, so its captures are made once.
    const own = callback.kind === "arrow" && callback.async && callback.params.length === 0 && Array.isArray(callback.body);
    const promised = this.givesPromise(callback);
    const kept: Expr = own ? callback
      : { id: nextId(this.ctx.tables().ids), kind: "arrow", move: false, async: true, typeParams: [], params: [], returnType: undefined, body: [{ id: nextId(this.ctx.tables().ids), kind: "expr", expr: body, start: span.start, end: span.end }], start: span.start, end: span.end };
    this.ctx.tables().timerWrappers.addId(kept.id);
    if (!own) this.ctx.tables().madeArrows.addId(kept.id);
    const wrapper: Expr = promised ? { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "timer detached", start: span.start, end: span.end }, args: [kept], typeArgs: [], optional: false, start: span.start, end: span.end } : kept;
    const loop: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "timer loop", start: at.start, end: at.end }, args: [], typeArgs: [], optional: false, start: at.start, end: at.end };
    const ms: Expr = due && e.args.length > 1 ? cloneExpr(e.args[1]!) : { id: nextId(this.ctx.tables().ids), kind: "int", value: 0n, start: at.start, end: at.end };
    this.ctx.tables().timerSets.addId(e.id);
    const kindArg: Expr = { id: nextId(this.ctx.tables().ids), kind: "int", value: BigInt(kind), start: at.start, end: at.end };
    return this.timerHelper(e, "timerSet", [wrapper, ms, kindArg, loop]);
  }

  // A call of the std's timer helper `named` in place of `e`.
  private timerHelper(this: Mut<this>, e: Ref<Call>, named: string, args: Expr[]): Call {
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: named, start: e.callee.start, end: e.callee.end };
    return this.replacedCall(e, { ...callNode(e), callee, args, typeArgs: [] });
  }

  // A timer's callback, named or written in place; an arrow's unwritten parameters take the types
  // of what is passed, as TypeScript infers.
  /** @throws {CompileError} */
  private timerCallback(this: Mut<this>, callback: Ref<Expr>, passed: Ref<Expr[]>, name: string): Expr {
    if (callback.kind === "ident") return cloneExpr(callback);
    if (callback.kind !== "arrow") throw new CompileError("E0504", `'${name}' takes a function written here or named, as in '${name}(() => tick(), ms)'; give this one a name first`, callback.start, callback.end);
    let params: Param[] = [];
    for (let i: usize = 0; i < callback.params.length; i++) {
      if (callback.params[i]!.type === undefined && i < passed.length) {
        const v = this.ctx.value(passed[i]!);
        const widened = this.typing().widenLet(v);
        const type = this.presetNode(widened, callback.params[i]!);
        const tables = this.ctx.tables();
        params.push(tables.rewrites.replaceParam(callback.params[i]!, { ...cloneParam(callback.params[i]!), type }));
      } else params.push(cloneParam(callback.params[i]!));
    }
    const arrow = cloneExpr(callback);
    if (arrow.kind !== "arrow") return arrow;
    return this.ctx.tables().rewrites.replace(callback, { ...arrow, params });
  }

  // What a timer passes its callback on each run: a name of a value that doesn't copy is cloned.
  /** @throws {CompileError} */
  private timerPassed(this: Mut<this>, x: Ref<Expr>): Expr {
    if (x.kind !== "ident") return cloneExpr(x);
    const t = this.ctx.value(x);
    if (this.typing().isCopy(t)) return cloneExpr(x);
    const id = nextId(this.ctx.tables().ids);
    return { id, kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(x), name: "clone", optional: false, start: x.start, end: x.end }, args: [], typeArgs: [], optional: false, start: x.start, end: x.end };
  }

  // Whether a timer's callback gives a Promise to await: an async arrow or one whose body calls a
  // function that does, or a function or value that does.
  private givesPromise(this: Mut<this>, callback: Ref<Expr>): boolean {
    if (callback.kind === "arrow") {
      if (callback.async) return true;
      // A block body gives what its last statement returns.
      if (!Array.isArray(callback.body)) return callback.body.kind === "call" && this.givesPromise(callback.body.callee);
      const n = callback.body.length;
      return n > 0 && this.returnsPromise(callback.body[n - 1]!);
    }
    if (callback.kind !== "ident") return false;
    const localId = this.ctx.lookup(callback.name, undefined);
    if (localId === undefined) {
      const f = this.ctx.view().arenas.bodyOf(this.ctx.byName().get(callback.name));
      if (f === undefined) return false;
      if (f.async === true) return true;
      return f.returnType !== undefined && f.returnType.kind === "ref" && f.returnType.name === "Promise";
    }
    const declared = this.ctx.view().arenas.localOf(localId).type;
    const held = this.ctx.tables().typing.lower(declared);
    const r = recOf(this.typing(), held);
    const fn = r?.kind === "closure" || r?.kind === "function" ? r : this.expecting().isCallable(held) ? recOf(this.typing(), this.typing().callableOf.get(this.typing().rec(held as DynType).of)) : undefined;
    const returns = fn?.returns;
    return returns !== undefined && (kindOf(this.typing(), returns) === "future" || this.expecting().promiseMet(returns) !== undefined);
  }

  // Whether a block's last statement returns a call giving a Promise.
  private returnsPromise(this: Mut<this>, s: Ref<Stmt>): boolean {
    return s.kind === "return" && s.value !== undefined && s.value.kind === "call" && this.givesPromise(s.value.callee);
  }

  // `Promise.withResolvers<T>()`, rewritten as the prelude's cell with its promise and the
  // closures settling it; reject's error is what the function declares it throws, or `Error`.
  /** @throws {CompileError} */
  promiseResolvers(this: Mut<this>, e: Ref<Call>): Call {
    if (e.args.length > 0) throw new CompileError("E0305", "'Promise.withResolvers' takes no arguments", e.start, e.end);
    if (e.typeArgs.length > 1) throw new CompileError("E0305", "'Promise.withResolvers' takes one type argument, what its Promise gives", e.start, e.end);
    if (e.typeArgs.length === 0) throw new CompileError("E0305", "can't tell what this Promise gives; write it, as in 'Promise.withResolvers<i64>()'", e.start, e.end);
    const gives = this.ctx.resolveType(e.typeArgs[0]!);
    const declared = this.ctx.throwsDeclared();
    const error = declared !== undefined ? declared : this.ctx.view().arenas.classOf(this.ctx.classes().get("Error")!).type;
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? "promise with resolvers void" : "promise with resolvers", start: e.start, end: e.end };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    typeArgs.push(this.presetNode(error, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void") tables.promiseVariants.setId(made.id, { name: "promise with resolvers", typeArgs: cloneTypeNodes(made.typeArgs) });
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
    if (callee.kind !== "member" || e.typeArgs.length !== 2 || e.args.length < 3 || this.ctx.view().routes.has(e)) return;
    const method = this.ctx.view().arenas.bodyOf(found);
    if (method.start < STD_BASE || method.owner === undefined || this.typing().rec(method.owner!).name !== "Router") return;
    const router = callee.object.kind === "ident" ? this.ctx.lookup(callee.object.name, undefined) : undefined;
    const first: Ref<Expr> = e.args[0]!;
    const version: Ref<Expr> = e.args[1]!;
    if (version.kind !== "int") return;
    const sent = this.ctx.resolveType(e.typeArgs[0]!);
    const answered = this.ctx.resolveType(e.typeArgs[1]!);
    this.ctx.tables().routes.set(cloneExpr(e), { mount: false, method: "GET", path: first.kind === "string" ? first.value : undefined, router, body: sent, response: answered, channel: true, version: `${version.value}` });
  }

  // The arguments of a route added to std's Router or StateRouter whose handler says its body's
  // type or what it answers with, can throw, or is async: the handler becomes a plain one,
  // `handler |> (async (req) => ...)`, whose arrow reads the body as JSON, answers 400 with why
  // when it isn't that, calls the handler, answers with what it gives as JSON or as its own
  // response, and answers what it throws by the error's type. As the pipe's value the handler
  // keeps what it captures, so the arrow captures nothing of its own. Its helpers are std's, under
  // names no program can write. A StateRouter's handler takes its state second, before the body.
  /** @throws {CompileError} */
  routeArgs(this: Mut<this>, e: Ref<Call>, found: BodyId): Expr[] | undefined {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || e.start >= STD_BASE) return undefined;
    const added = ROUTE_METHODS.includes(callee.name) && e.args.length === 2;
    const mounted = callee.name === "route" && e.args.length === 2;
    if (callee.name === "channel") {
      this.channelRoute(e, found);
      return undefined;
    }
    if (!added && !mounted && (callee.name !== "route" || e.args.length !== 3)) return undefined;
    const method = this.ctx.view().arenas.bodyOf(found);
    const owner = method.start >= STD_BASE ? method.owner : undefined;
    if (owner === undefined) return undefined;
    const named = this.typing().rec(owner).name;
    const state = routerState(this.typing(), owner);
    if (named !== "Router" && state === undefined) return undefined;
    const skip: usize = state === undefined ? 1 : 2;
    // Each call is recorded once, as written: checked again, its handler is the one made here.
    const record = !this.ctx.view().routes.has(e);
    const router = callee.object.kind === "ident" ? this.ctx.lookup(callee.object.name, undefined) : undefined;
    const first: Ref<Expr> = e.args[0]!;
    const given: Ref<Expr> = e.args[e.args.length - 1]!;
    if (mounted) {
      const child = given.kind === "ident" ? this.ctx.lookup(given.name, undefined) : undefined;
      if (record) this.ctx.tables().routes.set(cloneExpr(e), { mount: true, path: first.kind === "string" ? first.value : undefined, router, child });
      return undefined;
    }
    const where: Ref<Expr> = e.args[e.args.length - 2]!;
    const reading = where.kind === "string" ? this.paramsRead(given, where.value) : undefined;
    const rewrote = reading !== undefined;
    const handler: Expr = reading ?? cloneExpr(given);
    const at: Span = { start: handler.start, end: handler.end };
    const typed = this.typedHandler(handler, skip);
    const into = typed !== undefined && typed.gives !== undefined && typed.gives !== "void" && this.intoResponse(typed.gives!, at.start, at.end);
    const verb = added ? callee.name : first.kind === "string" ? first.value.toLowerCase() : undefined;
    if (record) this.ctx.tables().routes.set(cloneExpr(e), { mount: false, method: verb === undefined ? undefined : verb.toUpperCase(), path: where.kind === "string" ? where.value : undefined, router, body: typed?.reads, response: into ? undefined : typed?.gives });
    if (typed === undefined) {
      if (!rewrote) return undefined;
      let plain: Expr[] = [];
      for (let i: usize = 0; i + 1 < e.args.length; i++) plain.push(cloneExpr(e.args[i]!));
      plain.push(handler);
      return plain;
    }
    const takes = state === undefined ? "the request" : "the request, the router's state";
    if (typed.params > skip + 1) throw new CompileError("E0511", `a route's handler takes ${takes} and, to have its body read as JSON, a parameter of the body's type, not ${typed.params} parameters`, at.start, at.end);
    if (typed.params > skip && typed.reads === undefined) throw new CompileError("E0511", `a route's handler's parameter after ${takes} is its body, read as JSON, so it needs the body's type written, as in 'body: NewUser'`, at.start, at.end);
    if (typed.reads !== undefined && verb === "get") throw new CompileError("E0511", `a GET request carries no body, so its handler can't take one after ${takes}; take ${takes} alone, or add the route with 'post', 'put' or 'patch'`, at.start, at.end);
    if (typed.reads !== undefined) this.jsonable(typed.reads, at, "read from");
    if (typed.gives !== undefined && typed.gives !== "void" && !into) this.jsonable(typed.gives, at, "written as");
    const request = this.ctx.view().arenas.classOf(this.ctx.classes().get("Request")!).type;
    // As a pipe's value the handler meets no function type to take its parameters' types from.
    if (handler.kind === "arrow" && handler.params.length > 0 && handler.params[0]!.type === undefined) this.ctx.tables().presetParams.set(cloneParam(handler.params[0]!), request);
    if (state !== undefined && handler.kind === "arrow" && handler.params.length > 1 && handler.params[1]!.type === undefined) this.ctx.tables().presetParams.set(cloneParam(handler.params[1]!), state!);
    const count = typed.params;
    const passed = (state === undefined ? ["req", "body"] : ["req", "state", "body"]).slice(0, count as i64).join(", ");
    // A named function is called by its name, since one that throws can't be a pipe's value.
    const byName = handler.kind === "ident";
    const run = `${typed.awaits ? "await " : ""}${byName ? "fsh_handler" : "%"}(${passed})`;
    const head = `${count === 0 ? "_req" : "req"}${state === undefined ? "" : count < 2 ? ", _state" : ", state"}`;
    const read = typed.reads === undefined ? "" : "let body: fsh_body; try { body = await req.json<fsh_body>(); } catch (e) { return fsh_refused(e.message); } ";
    const answer = typed.gives === undefined ? `return ${run};` : typed.gives === "void" ? `${run}; return fsh_empty();` : `const out: fsh_out = ${run}; return ${into ? "fsh_into" : "fsh_json"}(out);`;
    const made = `(async (${head}) => { ${read}try { ${answer} } catch (fsh_error) { return fsh_caught(fsh_error); } })`;
    const text = byName ? made : `fsh_handler |> ${made}`;
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let slots: TypeNode[] = [];
    let names: Expr[] = [];
    let caught: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (n.of === "typeNode" && n.node.kind === "ref" && n.node.name.startsWith("fsh_")) slots.push(cloneTypeNode(n.node));
      else if (n.of === "expr" && n.node.kind === "ident" && n.node.name.startsWith("fsh_")) names.push(cloneExpr(n.node));
      else if (n.of === "pattern" && n.node.kind === "ident" && n.node.name.startsWith("fsh_")) caught.push(clonePattern(n.node));
    });
    // An arrow's types are read as it wrote them; a named function's are its declaration's. What
    // the handler gives is held as that type, so a field written `name?: T` is left out while empty.
    let rewrites = new Rewrites();
    for (const slot of slots) {
      if (slot.kind !== "ref") continue;
      if (slot.name === "fsh_body") {
        if (typed.body !== undefined) rewrites.replaceTypeNode(slot, cloneTypeNode(typed.body!));
        else this.ctx.tables().presetTypes.set(cloneTypeNode(slot), typed.reads!);
      } else if (typed.answer !== undefined) rewrites.replaceTypeNode(slot, cloneTypeNode(typed.answer!));
      else this.ctx.tables().presetTypes.set(cloneTypeNode(slot), typed.gives!);
    }
    for (const name of names) {
      if (name.kind !== "ident") continue;
      if (name.name === "fsh_handler") rewrites.replace(name, typed.gives === undefined ? this.answering(cloneExpr(handler), at.start, at.end) : cloneExpr(handler));
      else rewrites.replace(name, { ...name, name: `router ${name.name.slice(4)}` });
    }
    // The check makes this try a plain block when the handler throws nothing.
    for (const p of caught) if (p.kind === "ident") rewrites.replacePattern(p, { ...p, name: "router error" });
    const wrapped = rebuiltExpr(parsed, rewrites);
    const arrow = wrapped.kind === "pipe" ? cloneExpr(wrapped.body) : cloneExpr(wrapped);
    if (arrow.kind === "arrow") {
      this.ctx.tables().presetParams.set(cloneParam(arrow.params[0]!), request);
      if (state !== undefined) this.ctx.tables().presetParams.set(cloneParam(arrow.params[1]!), state!);
      this.ctx.tables().madeArrows.addId(arrow.id);
    }
    let args: Expr[] = [];
    for (let i: usize = 0; i + 1 < e.args.length; i++) args.push(cloneExpr(e.args[i]!));
    args.push(wrapped);
    return args;
  }

  // A handler arrow reading `.params` of its request, added at a path written as a literal, made
  // to read the path's :params instead: its body first binds them, typed by std's RouteParams of
  // the path, under a name no program can write, and each `req.params` reads that binding. A
  // function inside that takes a parameter of the request's name is left as it is.
  /** @throws {CompileError} */
  private paramsRead(this: Mut<this>, handler: Ref<Expr>, path: string): Expr | undefined throws CompileError {
    if (handler.kind !== "arrow" || handler.params.length === 0) return undefined;
    const first: Ref<Pattern> = handler.params[0]!.pattern;
    if (first.kind !== "ident") return undefined;
    const req = first.name;
    const root = handler.id;
    let reads: Expr[] = [];
    walkWhile({ of: "expr", node: handler }, (n) => {
      if (n.of !== "expr") return true;
      const x = n.node;
      if ((x.kind === "arrow" || x.kind === "function") && x.id !== root) return !x.params.some((q) => q.pattern.kind === "ident" && q.pattern.name === req);
      if (x.kind === "member" && x.name === "params" && !x.optional && x.object.kind === "ident" && x.object.name === req) reads.push(cloneExpr(x));
      return true;
    });
    if (reads.length === 0) return undefined;
    let names: string[] = [];
    for (const s of path.split("/")) if (s.startsWith(":") && !names.includes(s.slice(1))) names.push(s.slice(1));
    const props = names.map((n) => `${JSON.stringify(n)}: ${req}.param(${JSON.stringify(n)})`).join(", ");
    const text = `(() => { const fsh_params: RouteParams<${JSON.stringify(path)}> = { ${props} }; return fsh_value; })`;
    const at: Span = { start: handler.start, end: handler.end };
    const tb = this.ctx.tables();
    const parsed = respanExpr(parseExpression(text, tb.ids), at);
    let named: Pattern[] = [];
    walk({ of: "expr", node: parsed }, (n) => {
      if (n.of === "pattern" && n.node.kind === "ident" && n.node.name === "fsh_params") named.push(clonePattern(n.node));
    });
    let hidden = new Rewrites();
    for (const p of named) if (p.kind === "ident") hidden.replacePattern(p, { ...p, name: "route params" });
    const made = rebuiltExpr(parsed, hidden);
    let rewrites = new Rewrites();
    for (const r of reads) rewrites.replace({ id: idOfExpr(r) }, { id: nextId(this.ctx.tables().ids), kind: "ident", name: "route params", start: r.start, end: r.end });
    const rewritten = rebuiltExpr(cloneExpr(handler), rewrites);
    if (made.kind !== "arrow" || rewritten.kind !== "arrow" || !Array.isArray(made.body)) return undefined;
    const bind = cloneStmt(made.body[0]!);
    const ret = cloneStmt(made.body[1]!);
    let body: Stmt[] = [bind];
    if (Array.isArray(rewritten.body)) for (const s of rewritten.body) body.push(cloneStmt(s));
    else if (ret.kind === "return") body.push({ ...ret, value: cloneExpr(rewritten.body) });
    return { ...rewritten, body };
  }

  // A handler arrow written with no return type gives a Response, as the router's own handler
  // type says: as a pipe's value it meets no type to take that from, and one that only throws
  // would otherwise give nothing.
  private answering(this: Mut<this>, handler: Expr, start: usize, end: usize): Expr {
    if (handler.kind !== "arrow" || handler.returnType !== undefined) return handler;
    const response: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: "Response", args: [], start, end };
    const returnType: TypeNode = handler.async ? { id: nextId(this.ctx.tables().ids), kind: "ref", name: "Promise", args: [response], start, end } : response;
    return { ...handler, returnType };
  }

  // Whether a type makes its own response, satisfying std's IntoResponse.
  /** @throws {CompileError} */
  private intoResponse(this: Mut<this>, t: Type, start: usize, end: usize): boolean {
    if (typeof t === "string") return false;
    const refId = nextId(this.ctx.tables().ids);
    const trait = this.ctx.resolveType({ id: refId, kind: "ref", name: "IntoResponse", args: [], start, end });
    return isInterface(this.typing(), trait) && unsatisfied(t, trait, this.ctx.members(), { start, end }) === undefined;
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
    if (t === this.ctx.view().arenas.classOf(this.ctx.classes().get("Response")!).type) return "router given";
    return this.intoResponse(t, error.start, error.end) ? "router into" : "router failed";
  }

  // What a route's handler says, for an arrow written in place or a function named there, or
  // undefined for one that says nothing a wrapper is needed for. `skip` is how many parameters
  // come before the body's.
  /** @throws {CompileError} */
  private typedHandler(this: Mut<this>, handler: Ref<Expr>, skip: usize): RouteHandler | undefined {
    if (handler.kind === "arrow") {
      if (handler.typeParams.length > 0) return undefined;
      const returns = handler.returnType === undefined ? undefined : cloneTypeNode(handler.returnType);
      return this.handlerTypes(handler.params, returns, handler.async, handler.throws !== undefined, undefined, skip);
    }
    if (handler.kind !== "ident" || this.ctx.lookup(handler.name, undefined) !== undefined) return undefined;
    const id = this.ctx.byName().get(handler.name);
    if (id === undefined || genericIn(this.ctx.view().arenas.bodyOf(id))) return undefined;
    const f = cloneSignature(this.ctx.view().arenas.bodyOf(id));
    if (f.foreign === true || f.js !== undefined) return undefined;
    const returns = f.returnType === undefined ? undefined : cloneTypeNode(f.returnType);
    return this.handlerTypes(f.params, returns, f.async === true, f.throws !== undefined, id, skip);
  }

  // The parameter after the first `skip` is the body's type, and a written return type that
  // isn't a Response is what the handler answers with. A function `named` is typed where it is
  // declared. An async handler is wrapped whatever it says, since only its check finds whether
  // it throws.
  /** @throws {CompileError} */
  private handlerTypes(this: Mut<this>, params: Ref<Param[]>, returns: TypeNode | undefined, async: boolean, throws: boolean, named: BodyId | undefined, skip: usize): RouteHandler | undefined {
    let awaits = async;
    let given: TypeNode | undefined = undefined;
    if (returns !== undefined && returns.kind === "ref" && returns.name === "Promise" && returns.args.length === 1) {
      given = cloneTypeNode(returns.args[0]!);
      awaits = true;
    } else if (returns !== undefined && !async) given = cloneTypeNode(returns);
    const gives = given === undefined ? undefined : this.ctx.resolveType(cloneTypeNode(given!));
    const response = this.ctx.view().arenas.classOf(this.ctx.classes().get("Response")!).type;
    const answers = gives !== response ? gives : undefined;
    const answer = named === undefined && answers !== undefined ? given : undefined;
    let body: TypeNode | undefined = undefined;
    let reads: Type | undefined = undefined;
    if (params.length > skip && named !== undefined) {
      const declared = this.ctx.instanceOf(named, undefined);
      reads = this.ctx.paramTypes(declared)[skip]!;
    } else if (params.length > skip && params[skip]!.type !== undefined) {
      body = cloneTypeNode(params[skip]!.type!);
      reads = this.ctx.resolveType(cloneTypeNode(params[skip]!.type!));
    }
    if (reads === undefined && answers === undefined && !throws && !awaits) return undefined;
    return { params: params.length, body, reads, answer, gives: answers, awaits, throws };
  }

  // `Promise.resolve(v)` and `Promise.reject(e)`, rewritten as the prelude's async functions
  // giving v or throwing e. Each gives the T it is written with or meets; a rejected one with
  // neither gives nothing.
  /** @throws {CompileError} */
  promiseSettled(this: Mut<this>, e: Ref<Call>, name: "resolve" | "reject"): Call {
    if (e.args.length > 1 || (e.args.length > 0 && e.args[0]!.kind === "spread")) throw new CompileError("E0305", `'Promise.${name}' takes ${name === "resolve" ? "the value it gives" : "the error it throws"}`, e.start, e.end);
    if (e.typeArgs.length > 1) throw new CompileError("E0305", `'Promise.${name}' takes one type argument, what it gives`, e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    const promised = expected === undefined ? undefined : this.expecting().promiseMet(expected);
    const met = promised !== undefined ? promised : this.ctx.exprsState.awaitedAs.get(e);
    const written = e.typeArgs.length > 0 ? this.ctx.resolveType(e.typeArgs[0]!) : undefined;
    if (name === "resolve") {
      const gives = written !== undefined ? written : e.args.length === 0 ? "void" : met;
      if (gives === "void" && e.args.length > 0) throw new CompileError("E0305", "a 'Promise<void>' gives nothing, so 'Promise.resolve' takes no value for it", e.args[0]!.start, e.args[0]!.end);
      if (gives !== "void" && e.args.length === 0) throw new CompileError("E0305", `'Promise.resolve' takes the value it gives, of type '${this.typing().show(gives!)}'`, e.start, e.end);
      const given = e.args.length > 0 ? this.ctx.value(e.args[0]!) : undefined;
      const r = recOf(this.typing(), given);
      if (r !== undefined && (r.kind === "future" || r.kind === "handle" || (r.kind === "dyn" && this.typing().promiseElement(r.of) !== undefined))) {
        throw new CompileError("E0305", "'Promise.resolve' of a Promise would hold one Promise inside another, which Fish doesn't flatten; await it first, or use the Promise itself", e.args[0]!.start, e.args[0]!.end);
      }
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? "promise resolve void" : "promise resolve", start: e.start, end: e.end };
      let typeArgs: TypeNode[] = [];
      if (gives !== "void" && gives !== undefined) typeArgs.push(this.presetNode(gives, e));
      return this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    }
    if (e.args.length === 0) throw new CompileError("E0305", "'Promise.reject' takes the error it throws, as in 'Promise.reject(new Error(\"failed\"))'", e.start, e.end);
    const gives = written !== undefined ? written : met !== undefined ? met : "void";
    const reason = this.ctx.value(e.args[0]!);
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? "promise reject void" : "promise reject", start: e.start, end: e.end };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    const widened = this.typing().widenLet(reason);
    typeArgs.push(this.presetNode(widened, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void") tables.promiseVariants.setId(made.id, { name: "promise reject", typeArgs: cloneTypeNodes(made.typeArgs) });
    return made;
  }

  // `Promise.try(f)`, rewritten as the prelude's function running f now and settling a promise
  // with its outcome, typed by what f gives and throws; one that can't throw gives a plain Promise.
  /** @throws {CompileError} */
  promiseTry(this: Mut<this>, e: Ref<Call>): Call {
    if (e.typeArgs.length > 0) throw new CompileError("E0305", "'Promise.try' takes no type arguments; it gives what its function gives", e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0305", "'Promise.try' takes the function it runs, as in 'Promise.try(() => parse(text))', with any arguments given inside it", e.start, e.end);
    const named = this.throwingByName(e.args[0]!);
    if (named !== undefined) return this.promiseTryOf(e, named);
    return this.promiseTryOf(e, e.args[0]!);
  }

  /** @throws {CompileError} */
  private promiseTryOf(this: Mut<this>, e: Ref<Call>, f: Ref<Expr>): Call {
    const t = this.ctx.value(f);
    const held = this.expecting().heldBy(t);
    const r = recOf(this.typing(), held);
    const fn = r?.kind === "dyn" && this.typing().callableOf.has(r.of) ? this.typing().rec(this.typing().callableOf.get(r.of)!) : r;
    if (fn?.kind !== "closure" && fn?.kind !== "function") throw new CompileError("E0305", `'Promise.try' needs a function taking no arguments, like 'Promise.try(() => work())', not '${this.typing().show(t)}'`, f.start, f.end);
    if (fn.params.length > 0) throw new CompileError("E0305", `'Promise.try' calls its function with no arguments, but this one takes ${fn.params.length}; wrap it, as in 'Promise.try(() => f(x))'`, f.start, f.end);
    const given = recOf(this.typing(), fn.returns);
    if (given !== undefined && (given.kind === "future" || given.kind === "handle" || (given.kind === "dyn" && this.typing().promiseElement(given.of) !== undefined))) {
      throw new CompileError("E0305", "'Promise.try' of a function giving a Promise would hold one Promise inside another, which Fish doesn't flatten; call the function instead, as its Promise is already one", f.start, f.end);
    }
    const gives = fn.returns === "void" ? "void" : this.typing().widenLet(fn.returns);
    const name = fn.throws === undefined ? "promise try safe" : "promise try";
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: gives === "void" ? `${name} void` : name, start: e.start, end: e.end };
    let typeArgs: TypeNode[] = [];
    if (gives !== "void") typeArgs.push(this.presetNode(gives, e));
    if (fn.throws !== undefined) typeArgs.push(this.presetNode(fn.throws!, e));
    const made = this.replacedCall(e, { ...callNode(e), callee, typeArgs });
    const tables = this.ctx.tables();
    if (gives !== "void") tables.promiseVariants.setId(made.id, { name, typeArgs: cloneTypeNodes(made.typeArgs) });
    return made;
  }

  // A declared function that can throw, named for 'Promise.try', is the arrow calling it, which
  // throws what it throws; a function value that can throw isn't supported elsewhere yet.
  /** @throws {CompileError} */
  private throwingByName(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    if (given.kind !== "ident" || this.ctx.lookup(given.name, undefined) !== undefined || this.ctx.peek(given.name) !== undefined) return undefined;
    const declared = this.ctx.view().arenas.bodyOf(this.ctx.byName().get(given.name));
    if (declared === undefined || declared.throws === undefined || declared.params.length > 0 || declared.foreign === true || declared.comptime !== undefined || genericIn(declared)) return undefined;
    const at = { start: given.start, end: given.end };
    const call: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: given.name, ...at }, typeArgs: [], args: [], optional: false, ...at };
    const made: Extract<Expr, { kind: "arrow" }> = { id: 0, kind: "arrow", move: false, async: false, typeParams: [], params: [], returnType: undefined, throws: undefined, body: call, ...at };
    const arrow = this.ctx.tables().rewrites.replace(given, made);
    this.ctx.tables().madeArrows.addId(arrow.id);
    return arrow;
  }

  // The std `AbortError` class, which aborted work throws.
  abortError(this: Mut<this>): Type {
    return this.ctx.view().arenas.classOf(this.ctx.classes().get("AbortError")!).type;
  }

  // Whether a value passes where a JS shape is wanted: a handle of a shape with its fields, or a
  // Fish value with them, converted; methods only a handle has.
  takesShape(this: Mut<this>, from: Type, shape: InterfaceType | ObjectType): boolean {
    return this.missingField(from, shape) === undefined;
  }

  // Why a value doesn't pass where a JS shape is wanted, said of the first field that fails.
  missingField(this: Mut<this>, from: Type, shape: InterfaceType | ObjectType): string | undefined {
    // A borrowed handle is the handle, counted again where it goes.
    if (isRefType(this.typing(), from) && (this.typing().jsShape(this.typing().rec(from).to) !== undefined)) from = this.typing().rec(from).to;
    // A package's interface met inside a handle's shape is that handle's, as a JsValue of it is.
    const own: InterfaceType | ObjectType | undefined = this.typing().jsShape(from) ?? (isInterface(this.typing(), from) ? from : undefined);
    if (own === shape) return undefined;
    // A pair of types met again while it is compared: handles' shapes referring to themselves
    // fit; a Fish type referring to itself has no value JS could take yet. Object types are
    // interned, so a nested value of another type is a pair of its own.
    const source: Type = own !== undefined ? own : from;
    const pairs = this.ctx.exprsState.comparing.get(source);
    if (pairs !== undefined && pairs.has(shape)) return own !== undefined ? undefined : `'${this.typing().show(from)}' refers to itself, which can't cross between Fish and JS yet`;
    if (!this.ctx.exprsState.comparing.has(source)) this.ctx.exprsState.comparing.set(source, new TypeSet<Type>());
    this.ctx.exprsState.comparing.get(source)!.add(shape);
    try {
      return this.shapeMisses(from, own, shape);
    } finally {
      this.ctx.exprsState.comparing.get(source)!.delete(shape);
    }
  }

  private shapeMisses(this: Mut<this>, from: Type, own: InterfaceType | ObjectType | undefined, shape: InterfaceType | ObjectType): string | undefined {
    const kind = kindOf(this.typing(), from);
    const source: Type | undefined = own !== undefined ? own : (kind === "object" || kind === "class") && !this.typing().isTuple(from) ? from : undefined;
    if (source === undefined) return `a '${this.typing().show(from)}' isn't an object`;
    if (own === undefined && isInterface(this.typing(), shape) && this.typing().rec(shape).methods.length > 0) return `its methods come only with a value JS made`;
    // A handle of another shape has the methods this one declares, by name and types.
    if (own !== undefined && isInterface(this.typing(), shape)) {
      const wanted = this.typing().rec(shape).methods.slice();
      const methods: Method[] = isInterface(this.typing(), own) ? this.typing().rec(own).methods.slice() : [];
      for (const m of wanted) {
        let fits = false;
        for (const n of methods) if (!fits && n.name === m.name && this.jsMethodFits(n, m)) fits = true;
        if (fits) continue;
        let named = false;
        for (const n of methods) if (n.name === m.name) named = true;
        return named ? `method '${m.name}' takes or gives other types` : `property '${m.name}' is missing`;
      }
    }
    // A member Fish couldn't type that the shape declares is one only a handle of it has.
    let aside: string[] = [];
    if (isInterface(this.typing(), shape)) {
      const held = this.ctx.tables().typing.jsUntyped.get(shape);
      const optional = this.ctx.tables().typing.jsOptional.get(shape);
      if (held !== undefined) for (const n of held.keys()) if (optional === undefined || !optional.has(n)) aside.push(n);
    }
    let unseen: string | undefined = undefined;
    if (own !== undefined && isInterface(this.typing(), own)) {
      const kept = this.ctx.tables().typing.jsUntyped.get(own);
      for (const n of aside) if (unseen === undefined && (kept === undefined || !kept.has(n))) unseen = n;
    } else if (aside.length > 0) unseen = aside[0]!;
    if (unseen !== undefined) return unseen.startsWith("[") ? `its ${unseen === "[index]" ? "index" : "call"} signature comes only with a value JS made` : `property '${unseen}' is missing`;
    // A Fish class's private fields stay its own.
    let fields: Field[] = [];
    if (typeof source !== "string") {
      const r = this.typing().rec(source);
      for (const g of r.fields) if (r.kind !== "class" || g.access === undefined || g.access === "public") fields.push({ ...g });
    }
    const wantedFields = this.typing().rec(shape).fields.slice();
    for (const f of wantedFields) {
      let found: Field | undefined = undefined;
      for (const g of fields) if (found === undefined && g.name === f.name) found = { ...g };
      if (found === undefined) {
        if (this.typing().isOption(f.type)) continue;
        return `property '${f.name}' is missing`;
      }
      if (!this.ctx.passesJs(found.type, f.type)) return `property '${f.name}' is a '${this.typing().show(found.type)}', not a '${this.typing().show(f.type)}'`;
      const why = own !== undefined ? undefined : this.typing().uncrossable(found.type);
      if (why !== undefined && why !== "") return `property '${f.name}' is a '${this.typing().show(found.type)}', which can't cross between Fish and JS yet: ${why}`;
    }
    return undefined;
  }

  // Whether a handle's method `a` fits a wanted one `b` as TypeScript's do: it may take fewer
  // parameters, an extra one of its own is optional, the wanted one's arguments pass for those it
  // has, and what it gives passes for what is wanted; a generic one is matched by its parameters'
  // count.
  private jsMethodFits(this: Mut<this>, a: Ref<Method>, b: Ref<Method>): boolean {
    for (let i: usize = b.params.length; i < a.params.length; i++) if (!this.typing().isOption(a.params[i]!)) return false;
    if (a.generic !== undefined || b.generic !== undefined) return a.params.length === b.params.length;
    for (let i: usize = 0; i < a.params.length && i < b.params.length; i++) if (!this.ctx.passesJs(b.params[i]!, a.params[i]!)) return false;
    return b.returns === "void" || this.ctx.passesJs(a.returns, b.returns);
  }

  // Whether a value is a package's handle, or arrays and unions of them: inside a handle's shape
  // its fields are the package's interfaces themselves, which no Fish value is typed as.
  handleHeld(this: Mut<this>, t: Type): boolean {
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (held === "null") return true;
    if (this.typing().jsShape(held) !== undefined || isInterface(this.typing(), held)) return true;
    const r = recOf(this.typing(), held);
    if (r?.kind === "array") return this.handleHeld(r.element);
    if (r?.kind === "union") return r.members.every((m) => this.handleHeld(m));
    return false;
  }

  passesJsOnce(this: Mut<this>, from: Type, to: Type): boolean {
    const referred = isRefType(this.typing(), from) ? recOf(this.typing(), this.typing().rec(from).to) : undefined;
    if (isRefType(this.typing(), from) && referred?.kind === "block" && referred.which === "JsValue") from = this.typing().rec(from).to;
    if (this.ctx.tables().typing.fits(from, to)) return true;
    // An integer is a number in JS, as a literal in an object for one is written.
    // ponytail: past 2^53 an integer loses precision, as it would in JS; refuse if that matters
    if (isInteger(from) && to === "f64") return true;
    const source = recOf(this.typing(), from);
    if (source?.kind === "union") return source.members.every((m) => this.ctx.passesJs(m, to));
    if (typeof to === "string") return false;
    const r = this.typing().rec(to);
    if (r.kind === "union") return r.members.some((m) => this.ctx.passesJs(from, m));
    if (r.kind === "array") return source?.kind === "array" && this.ctx.passesJs(source.element, r.element);
    // A nested object becomes a new JS object as the one holding it does, so it takes a Fish value
    // of its shape the same way.
    const shape = this.typing().jsShape(to) ?? (r.kind === "object" && (r.tuple === undefined) ? (to as ObjectType) : undefined);
    if ((shape !== undefined)) return this.takesShape(from, shape);
    return r.kind === "block" && r.which === "JsValue" && this.typing().uncrossable(from) === undefined;
  }

  // Whether a type holds a JS handle or an any, where Fish values of other types pass.
  holdsJs(this: Mut<this>, t: Type): boolean {
    return this.typing().holdsPart(t, (u) => {
      const r = recOf(this.typing(), u);
      return r?.kind === "block" && r.which === "JsValue";
    });
  }

  // A shape's member Fish couldn't type, as the refusal of its declaration, noting this use.
  private untyped(this: Mut<this>, shape: InterfaceType | ObjectType | undefined, name: string, at: Ref<Span>): CompileError | undefined {
    if (shape === undefined || !isInterface(this.typing(), shape)) return undefined;
    const errors = this.ctx.tables().typing.jsUntyped.get(shape);
    const why = errors === undefined ? undefined : errors.get(name);
    if (why === undefined) return undefined;
    let out = why.clone();
    if (out.note !== undefined) return out;
    // The first use found is the one noted, each time the refusal is given.
    out.note = { message: `'${name}' is used here`, start: at.start, end: at.end };
    let noted = new Map<string, CompileError>();
    for (const [k, v] of errors!) noted.set(k, k === name ? out.clone() : v.clone());
    this.ctx.tables().typing.jsUntyped.set(shape, noted);
    return out;
  }

  // A type a handle's member gives or takes, refused when it can't cross between Fish and JS.
  /** @throws {CompileError} */
  crossing(this: Mut<this>, t: Type, what: string, at: Ref<Span>): Type {
    // A generic body's definition holds placeholders, which each instance checks as what they are.
    if (this.typing().holdsPart(t, (p) => placeholder(this.typing(), p))) return t;
    const why = t === "void" ? undefined : this.typing().uncrossable(t);
    if ((why !== undefined)) throw new CompileError("E1005", `${what} '${this.typing().show(t)}', which can't cross between Fish and JS yet: ${why}`, at.start, at.end);
    return t;
  }

  // A JS handle's property, as its shape declares it, read from JS.
  /** @throws {CompileError} */
  private jsProperty(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): Type {
    if (this.typing().rec(t).of === "void") {
      if (this.ctx.exprsState.writing === e.id) throw new CompileError("E1005", "writing a JS value's properties isn't supported yet; a 'JsValue' is read with 'get'", e.start, e.end);
      if (["get", "at", "has", "call", "invoke"].includes(e.name)) throw new CompileError("E1005", `'${e.name}' is a method of a 'JsValue'; call it, as in '${this.receivers().placeText(e)}(...)'`, e.start, e.end);
      throw new CompileError("E1005", `a 'JsValue' could be anything, as an 'unknown' could, so it has no property '${e.name}' to use; read one with '${this.receivers().placeText(e.object)}.get("${e.name}")'`, e.start, e.end);
    }
    const shape = this.typing().jsShape(t);
    let found: Field | undefined = undefined;
    if (shape !== undefined) {
      const fields = this.typing().rec(shape).fields;
      for (const f of fields) if (found === undefined && f.name === e.name) found = { ...f };
    }
    if (found !== undefined) {
      this.ctx.tables().jsMembers.addId(e.id);
      // A callback or a Promise goes to JS when written, but Fish has no reading of one back.
      if (this.ctx.exprsState.writing !== e.id && this.keptByJsIn(found.type, false)) {
        const promise = this.keptByJsIn(found.type, true);
        throw new CompileError("E0801", `reading property '${e.name}' of '${this.typing().show(t)}' isn't supported yet: it holds a ${promise ? "Promise" : "function"}, which Fish can give JS but not read back`, e.start, e.end);
      }
      const view = this.ctx.tables().typing.jsView(found.type);
      const what = `property '${e.name}' of '${this.typing().show(t)}' is a`;
      return this.crossing(view, what, e);
    }
    const r = recOf(this.typing(), shape);
    let method = false;
    if (r !== undefined && r.kind === "interface") for (const m of r.methods) if (m.name === e.name) method = true;
    if (method) throw new CompileError("E0503", `'${e.name}' is a method of '${this.typing().show(t)}'; call it, as in '${this.receivers().placeText(e)}(...)'`, e.start, e.end);
    const why = this.untyped(shape, e.name, e);
    throw why !== undefined ? why : new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.typing().show(t)}'`, e.start, e.end);
  }

  // Whether a type holds a callback or a Promise JS keeps, or with `promised` a Promise only.
  private keptByJsIn(this: Mut<this>, t: Type, promised: boolean): boolean {
    for (const u of this.typing().partsOf(t)) {
      if (typeof u === "string") continue;
      const r = this.typing().rec(u);
      if (r.kind !== "dyn" || !this.typing().keptByJs(u)) continue;
      if (!promised || this.typing().promiseElement(r.of) !== undefined) return true;
    }
    return false;
  }

  // `v.get(key)` and `v.at(i)` read a property or an element of a JsValue, and `v.has(key)` tests
  // for one.
  /** @throws {CompileError} */
  private jsAccessor(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    if (name === "call" || name === "invoke") return this.jsInvoke(e, name);
    const takes: Type | undefined = name === "get" || name === "has" ? "string" : name === "at" ? "i64" : undefined;
    if (takes === undefined) throw new CompileError("E1005", `a 'JsValue' has no method '${name}': its own are 'get', 'at', 'has', 'call' and 'invoke', and it is narrowed with 'typeof' to read it`, callee.start, callee.end);
    const what = takes === "i64" ? "an index, as an 'i64'" : "a key, as a 'string'";
    if (e.args.length !== 1) throw new CompileError("E0504", `'${name}' takes ${what}`, e.start, e.end);
    this.ctx.expect(e.args[0]!, takes);
    const given = this.ctx.value(e.args[0]!);
    const message = `'${name}' takes ${what}, not '${this.typing().show(given)}'`;
    this.ctx.coerce(e.args[0]!, given, takes, message);
    this.ctx.tables().jsAccessors.addId(e.id);
    return { type: name === "has" ? "boolean" : this.ctx.tables().typing.blockType("JsValue"), what: `'${name}'` };
  }

  // `v.call(...args)` calls a JsValue, and `v.invoke("m", ...args)` its method `m` with it as
  // `this`: each argument goes to JS as a package's `any` parameter takes it, the call gives a
  // JsValue, and what JS throws is a JsError.
  /** @throws {CompileError} */
  private jsInvoke(this: Mut<this>, e: Ref<Call>, name: string): { type: Type; what: string } {
    const js = this.ctx.tables().typing.blockType("JsValue");
    let first: usize = 0;
    if (name === "invoke") {
      const usage = "'invoke' takes the method's name, as a 'string', then its arguments, as in 'v.invoke(\"push\", 1)'";
      if (e.args.length === 0 || e.args[0]!.kind === "spread") throw new CompileError("E0504", usage, e.start, e.end);
      this.ctx.expect(e.args[0]!, "string");
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerce(e.args[0]!, given, "string", `'invoke' takes the method's name, as a 'string', not '${this.typing().show(given)}'`);
      first = 1;
    }
    for (let i = first; i < e.args.length; i++) this.jsArg(e.args[i]!, js);
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsAccessors.addId(e.id);
    const error = this.ctx.view().arenas.classOf(this.ctx.classes().get("JsError")!).type;
    this.ctx.raise(e, error, `'${name}'`);
    return { type: js, what: `'${name}'` };
  }

  // A JS handle's method, called with its declared parameters.
  /** @throws {CompileError} */
  jsMethodCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): { type: Type; what: string } {
    if (this.typing().rec(t).of === "void") return this.jsAccessor(e, callee);
    const shape = this.typing().jsShape(t);
    const r = recOf(this.typing(), shape);
    let candidates: Method[] = [];
    let field = false;
    if (r !== undefined && r.kind === "interface") for (const m of r.methods) if (m.name === callee.name) candidates.push({ ...m });
    if (r !== undefined) for (const f of r.fields) if (f.name === callee.name) field = true;
    let method: Method | undefined = undefined;
    if (candidates.length > 1) {
      let signatures: Type[][] = [];
      let generic: boolean[] = [];
      for (const m of candidates) {
        let params: Type[] = [];
        for (const p of m.params) params.push(this.ctx.tables().typing.jsTakes(p));
        signatures.push(params);
        generic.push(m.generic !== undefined);
      }
      const k = this.jsSignature(e, signatures, generic, `'${callee.name}' of '${this.ctx.typing().show(t)}'`);
      method = { ...candidates[k]! };
    } else if (candidates.length === 1) method = candidates.pop();
    if (method === undefined) {
      const why = this.untyped(shape, callee.name, callee);
      throw why !== undefined ? why : new CompileError(field ? "E0503" : "E0502", field ? `'${callee.name}' is a property of '${this.typing().show(t)}', not a method` : `property '${shownName(callee.name)}' does not exist on type '${this.typing().show(t)}'`, callee.start, callee.end);
    }
    this.ctx.tables().jsMethods.addId(e.id);
    // A generic one is typed for the call's type arguments, written or inferred.
    if (method.generic !== undefined) {
      // An optional parameter left out is undefined, as JS gives it.
      let nulls: Expr[] = [];
      for (let i: usize = e.args.length; i < method.params.length && this.typing().isOption(method.params[i]!); i++) nulls.push({ id: nextId(this.ctx.tables().ids), kind: "null", start: e.end, end: e.end });
      if (nulls.length === 0) return this.jsGenericCall(e, callee.name, t, method);
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      while (nulls.length > 0) args.push(nulls.shift()!);
      const made = this.replacedCall(e, { ...callNode(e), args });
      return this.jsGenericCall(made, callee.name, t, method);
    }
    // A callback or a Promise it takes is one JS keeps, and an object type a JS object's shape.
    let params: Type[] = [];
    for (const p of method.params) params.push(this.ctx.tables().typing.jsTakes(p));
    const takes = `'${callee.name}' of '${this.typing().show(t)}' takes a`;
    for (const p of params) this.crossing(p, takes, e);
    this.jsArgs(e, params, method.optional !== undefined ? method.optional : []);
    const returns = method.returns === "void" ? "void" : this.ctx.tables().typing.jsView(method.returns);
    const gives = `'${callee.name}' of '${this.typing().show(t)}' gives a`;
    return { type: this.crossing(returns, gives, e), what: `'${callee.name}'` };
  }

  // A JS handle's generic method, typed for the call's type arguments, written or inferred.
  /** @throws {CompileError} */
  private jsGenericCall(this: Mut<this>, e: Ref<Call>, name: string, t: BlockType, method: Method): { type: Type; what: string } {
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsOptionalOf.setId(e.id, method.optional !== undefined ? method.optional : []);
    const typed = this.receivers().familyCall(e, { generic: method.generic }, `'${name}'`);
    const given = `'${name}' of '${this.typing().show(t)}' is given a`;
    for (const a of e.args) {
      const at = this.ctx.held().types.get(a);
      this.crossing(at !== undefined ? at : "void", given, { start: a.start, end: a.end });
    }
    const returns = typed.type === "void" ? "void" : this.ctx.tables().typing.jsView(typed.type);
    const gives = `'${name}' of '${this.typing().show(t)}' gives a`;
    return { type: this.crossing(returns, gives, e), what: typed.what };
  }

  // Which of a package's method's signatures a call takes: the first, in the order declared, whose
  // parameters its arguments pass for, as TypeScript picks an overload. One with an arrow or a
  // spread takes the first, and a generic one is taken on the count of its arguments.
  /** @throws {CompileError} */
  jsSignature(this: Mut<this>, e: Ref<Call>, signatures: Ref<Type[][]>, generic: Ref<boolean[]>, named: string): usize {
    for (const a of e.args) if (a.kind === "arrow" || a.kind === "spread") return 0;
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
      while (required > 0 && this.ctx.typing().isOption(params[required - 1]!)) required--;
      if (given.length < required || given.length > params.length) continue;
      let fits = true;
      if (!generic[k]! && !open) for (let i: usize = 0; i < given.length; i++) if (fits && !this.ctx.passesJs(given[i]!, params[i]!)) fits = false;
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
    throw new CompileError("E0507", `no signature of ${named} takes (${args.join(", ")}); it takes ${shown.join(", ")}`, e.start, e.end);
  }

  // The signature of a package's function a call takes: the first, in the order declared, whose
  // parameters the arguments pass for; a generic one is taken on the count of its arguments.
  /** @throws {CompileError} */
  jsOverload(this: Mut<this>, e: Ref<Call>, first: Ref<Body>): Body {
    let ids: BodyId[] = [first.bodyId];
    if (first.js !== undefined && first.js.overloads !== undefined) for (const f of first.js.overloads) ids.push(this.ctx.view().jsBodies.get(f)!);
    for (const a of e.args) if (a.kind === "arrow" || a.kind === "spread") return { ...first };
    let given: Type[] = [];
    for (const a of e.args) given.push(this.ctx.value(a));
    // In a generic body's definition an argument may be a placeholder: each instance picks again.
    let open = false;
    for (const t of given) {
      const parts = this.typing().partsOf(t);
      for (const p of parts) if (placeholder(this.typing(), p)) open = true;
    }
    for (const id of ids) if (this.jsFits(id, given, open)) return { ...this.ctx.view().arenas.bodyOf(id) };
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
        parts.push(`${patternName(p.pattern)}${p.optional ? "?" : ""}: ${type}`);
      }
      shown.push(`(${parts.join(", ")})`);
    }
    let args: string[] = [];
    for (const t of given) args.push(this.typing().show(t));
    throw new CompileError("E0507", `no signature of '${first.js!.name}' takes (${args.join(", ")}); it takes ${shown.join(", ")}`, e.start, e.end);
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
  private jsFits(this: Mut<this>, id: BodyId, given: Ref<Type[]>, open: boolean): boolean {
    const params = this.bodyParams(id);
    const body = this.ctx.view().arenas.bodyOf(id);
    const generic = body.typeParams !== undefined && body.typeParams.length > 0;
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (given.length < required || (given.length > params.length && !restLast)) return false;
    if (generic || open) return true;
    for (let i: usize = 0; i < given.length; i++) {
      const j = i < params.length - 1 ? i : params.length - 1;
      const declared = params[j]!.type !== undefined ? this.ctx.resolveType(params[j]!.type!) : this.ctx.tables().typing.blockType("JsValue");
      const to = params[j]!.optional ? this.ctx.tables().typing.unionType([declared, "null"]) : declared;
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
    for (const a of e.args) given.push(a.kind === "arrow" ? undefined : a.kind === "spread" ? this.spreadElement(a.value) : this.tried(a));
    const ids = impl.overloads!.slice();
    for (const id of ids) if (this.overloadFits(e, id, given)) return { ...this.ctx.view().arenas.bodyOf(id) };
    let shown: string[] = [];
    for (const id of ids) {
      const types = this.signatureTypes(id);
      const params = this.bodyParams(id);
      // A destructured parameter, named only to be passed on, shows as its type alone.
      let parts: string[] = [];
      for (let i: usize = 0; i < params.length; i++) {
        const name = patternName(params[i]!.pattern);
        const type = types !== undefined ? this.typing().show(types[i]!) : "_";
        parts.push(name.startsWith("argument ") ? type : `${params[i]!.rest ? "..." : ""}${name}${params[i]!.optional ? "?" : ""}: ${type}`);
      }
      const body = this.ctx.view().arenas.bodyOf(id);
      const node = body.returnType !== undefined ? cloneTypeNode(body.returnType) : undefined;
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
    throw new CompileError("E0507", `no overload of '${writtenAs(impl.name)}' takes (${args.join(", ")}); its overloads are ${shown.join(", ")}`, e.start, e.end);
  }

  // Whether an overload's parameters take a call's arguments.
  /** @throws {CompileError} */
  private overloadFits(this: Mut<this>, e: Ref<Call>, id: BodyId, given: Ref<(Type | undefined)[]>): boolean {
    const params = this.bodyParams(id);
    let required: usize = 0;
    for (const p of params) if (!p.optional && !p.rest) required++;
    const restLast = params.length > 0 && params[params.length - 1]!.rest;
    if (e.args.length < required || (e.args.length > params.length && !restLast)) return false;
    // A spread fills the rest parameter, so it comes no earlier than it.
    for (let i: usize = 0; i < e.args.length; i++) if (e.args[i]!.kind === "spread" && (!restLast || i + 1 < params.length)) return false;
    const types = this.signatureTypes(id);
    if (types === undefined) return true;
    for (let i: usize = 0; i < e.args.length; i++) {
      const t = i < types.length - 1 ? i : types.length - 1;
      const p = i < params.length - 1 ? i : params.length - 1;
      if (!this.passes(e.args[i]!, given[i], types[t]!, params[p]!)) return false;
    }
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
    if (r !== undefined && r.kind === "union") for (const m of r.members) if (this.ctx.tables().typing.fits(m, to)) kept.push(m);
    if (kept.length === 0 && this.ctx.tables().typing.fits(to, from)) throw new CompileError("E0410", `it returns '${this.typing().show(to)}', narrower than the implementation's '${this.typing().show(from)}', which isn't a union whose members it could be narrowed to; give the implementation a union return type, as in '${this.typing().show(to)} | ...'`, node.start, node.end);
    if (kept.length === 0) throw new CompileError("E0410", `this overload signature is not compatible with its implementation, which returns '${this.typing().show(from)}', never a '${this.typing().show(to)}'`, node.start, node.end);
    return kept.length === 1 ? kept[0]! : this.ctx.tables().typing.unionType(kept);
  }

  // The element type of an array spread as an argument, or nothing when it isn't an array.
  /** @throws {CompileError} */
  private spreadElement(this: Mut<this>, a: Ref<Expr>): Type | undefined {
    const t = this.tried(a);
    const held = this.expecting().heldBy(t);
    return held !== undefined && isArray(this.typing(), held) ? this.typing().rec(held).element : undefined;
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
    if (body.typeParams !== undefined) for (const p of body.typeParams) if (!isLifetime(p)) generic = true;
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
    let known: Type[] = [];
    if (bounds.size > 0) known = this.ctx.members().paramTypesOf(id);
    else {
      const instance = this.ctx.instanceOf(id, undefined);
      known = this.ctx.paramTypes(instance);
    }
    let out: Type[] = [];
    for (let i: usize = 0; i < optional.length; i++) {
      const bound = bounds.get(i);
      const t = bound !== undefined ? bound : known[i]!;
      if (optional[i]!) out.push(this.ctx.tables().typing.unionType([t, "null"]));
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
  private passes(this: Mut<this>, a: Ref<Expr>, given: Type | undefined, to: Type, p: Ref<Param>): boolean {
    if (a.kind === "arrow") return this.arrowPasses(a, to);
    if (given === undefined) return true;
    if (this.ctx.tables().typing.fits(given, to)) return true;
    if (isRefType(this.typing(), to)) return this.passes(a, isRefType(this.typing(), given) ? this.typing().rec(given).to : given, this.typing().rec(to).to, p);
    if (isRefType(this.typing(), given)) return this.passes(a, this.typing().rec(given).to, to, p);
    const n = numberLiteral(a);
    if (typeof to === "string") {
      if (n === undefined || !isNumeric(to)) return false;
      if (isFloat(to)) return true;
      return typeof n === "bigint" && isInteger(to) && n >= range(to)[0] && n <= range(to)[1];
    }
    const r = this.typing().rec(to);
    if (r.kind === "union") {
      const members = r.members.slice();
      for (const m of members) if (this.passes(a, given, m, p)) return true;
      return false;
    }
    if (isInterface(this.typing(), to)) return unsatisfied(given, to, this.ctx.members(), { start: a.start, end: a.end }) === undefined;
    if (r.kind === "object" && a.kind === "object") return this.objectPasses(a, given, r.fields.slice(), p);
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
  private objectPasses(this: Mut<this>, a: Ref<Extract<Expr, { kind: "object" }>>, given: Type, fields: Ref<Field[]>, p: Ref<Param>): boolean {
    const r = recOf(this.typing(), given);
    if (r === undefined || r.kind !== "object") return false;
    for (const prop of a.props) if (prop.kind !== "property") return false;
    for (const f of fields) {
      const prop = a.props.find((q) => q.kind === "property" && q.key === f.name);
      const held = r.fields.find((g) => g.name === f.name);
      if (prop === undefined || prop.kind !== "property" || held === undefined) {
        if (f.optional === undefined) return false;
        continue;
      }
      if (!this.passes(prop.value, held.type, f.type, p)) return false;
    }
    return true;
  }

  // Whether an arrow passes for a function type: no more parameters than it takes, each one
  // written with a type taking what it is given. Without a function type, the call decides.
  /** @throws {CompileError} */
  private arrowPasses(this: Mut<this>, a: Ref<Extract<Expr, { kind: "arrow" }>>, to: Type): boolean {
    const r = recOf(this.typing(), to);
    if (r !== undefined && r.kind === "union") {
      const members = r.members.slice();
      for (const m of members) if (this.arrowPasses(a, m)) return true;
      return false;
    }
    if (r === undefined || r.kind !== "function" || r.generic !== undefined) return true;
    const takes = r.params.slice();
    if (a.params.length > takes.length) return false;
    for (let i: usize = 0; i < a.params.length; i++) {
      if (a.params[i]!.type === undefined) continue;
      const written = this.tryType(a.params[i]!.type!);
      if (written !== undefined && !this.ctx.tables().typing.fits(takes[i]!, written)) return false;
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
  jsArgs(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>, params: Ref<Type[]>, optional: boolean[]): void {
    this.ctx.tables().jsCrossings.addId(e.id);
    this.ctx.tables().jsOptionalOf.setId(e.id, optional);
    const count = argCount(e);
    let required = params.length;
    while (required > 0 && this.typing().isOption(params[required - 1]!)) required--;
    if (count < required || count > params.length) {
      const expected = required === params.length ? `${required}` : `${required}-${params.length}`;
      throw new CompileError("E0501", `expected ${expected} argument${expected === "1" ? "" : "s"}, but got ${count}`, e.start, e.end);
    }
    for (let i: usize = 0; i < count; i++) this.jsArg(e.kind === "call" ? e.args[i]! : e.args![i]!, params[i]!);
  }

  // An argument given to a JS declaration's parameter.
  /** @throws {CompileError} */
  private jsArg(this: Mut<this>, a: Ref<Expr>, param: Type): void {
    if (a.kind === "spread") throw new CompileError("E1005", "spreading arguments into a package's functions isn't supported yet", a.start, a.end);
    this.ctx.expect(a, param);
    const given = this.ctx.value(a);
    this.ctx.coerceAs(a, given, param, "argument of type ", " is not assignable to parameter of type ", "");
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
      if (r === undefined || r.kind !== "param" || r.concrete === undefined) break;
      given = r.concrete;
    }
    // A callback given to JS is kept by JS, which may call it later from whichever task calls
    // into JS next, so what it holds goes with it to any thread.
    // A future given to JS is a promise, running as a task from when it is given.
    const kind = kindOf(this.typing(), given);
    if (kind === "future" || kind === "handle") {
      if (!this.ctx.st.async) throw new CompileError("E1005", "a Promise given to JS starts running as a task when it is given, so it is given only inside an 'async' function", a.start, a.end);
      const blocker = this.unsent(given);
      if (blocker !== undefined) throw new CompileError("E1005", `a Promise given to JS runs as a task of its own, so it must own everything it uses; it holds a '${this.typing().show(blocker)}'`, a.start, a.end);
      return;
    }
    if (kind === "closure" || kind === "function" || kind === "dyn") {
      const blocker = this.unsent(given);
      if (blocker !== undefined) throw new CompileError("E1005", `a callback given to JS must own everything it uses, as JS may keep it and call it from another task; it holds a '${this.typing().show(blocker)}'`, a.start, a.end);
      return;
    }
    // JS keeps a callback or a future, so one only borrowed here can't be given; one inside
    // another value would be dropped by Fish as well as kept by JS.
    if (isRefType(this.typing(), given) && this.typing().keptByJs(this.typing().rec(given).to)) throw new CompileError("E1005", "JS keeps a callback or a Promise given to it, so it is given owned, not borrowed; give it a clone, or take it owned", a.start, a.end);
    const parts = this.typing().partsOf(given);
    let inside = false;
    let open = false;
    for (const u of parts) {
      if (u !== given && this.typing().keptByJs(u)) inside = true;
      if (placeholder(this.typing(), u)) open = true;
    }
    if (inside) throw new CompileError("E1005", "a callback or a Promise inside another value isn't supported yet; give it to JS on its own", a.start, a.end);
    if (!open && !this.typing().jsConverts(given)) throw new CompileError("E1005", `a '${this.typing().show(given)}' has no JS form yet, so it can't be given to JS`, a.start, a.end);
  }

  // A package's declared parameters as Fish types: an optional one is an Option. A generic
  // declaration's are typed under its type arguments, `scope`.
  /** @throws {CompileError} */
  jsParams(this: Mut<this>, params: Ref<Param[]>, scope: Map<string, Type> | undefined = undefined): Type[] {
    let out: Type[] = [];
    for (const p of params) {
      const written = p.type === undefined ? this.ctx.tables().typing.blockType("JsValue") : scope !== undefined ? this.ctx.resolveWith(p.type, joinedScope(scope, new Map<string, Type>())) : this.ctx.resolveType(p.type);
      const declared = this.ctx.tables().typing.jsTakes(written);
      out.push(p.optional ? this.ctx.tables().typing.unionType([declared, "null"]) : declared);
    }
    return out;
  }

  // `new C(...)` of a package's class: its constructor's parameters, giving a handle.
  /** @throws {CompileError} */
  jsNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, c: Ref<Interface>): Type {
    // A class without its own constructor takes its base's, as in JS.
    let constructor: Param[] = [];
    let found = false;
    if (c.jsClass !== undefined && c.jsClass.constructors.length > 0) {
      for (const p of c.jsClass.constructors[0]!) constructor.push(cloneParam(p));
      found = true;
    }
    if (!found) for (const name of this.jsBases(c)) {
      const k = this.ctx.view().jsClasses.get(name)!;
      if (found || k.jsClass === undefined || k.jsClass.constructors.length === 0) continue;
      for (const p of k.jsClass.constructors[0]!) constructor.push(cloneParam(p));
      found = true;
    }
    // A generic class is made for type arguments written, wanted or inferred, as TypeScript's are.
    let scope: Map<string, Type> | undefined = undefined;
    if (c.typeParams.length > 0) {
      let wanted = new Map<string, Type>();
      const want = this.ctx.exprsState.wanted.get(e);
      const shape = want !== undefined ? this.typing().jsShape(want) : undefined;
      const r = shape !== undefined ? recOf(this.typing(), shape) : undefined;
      if (r !== undefined && r.kind === "interface" && r.generic !== undefined && r.generic.name === c.name && r.generic.args.length === c.typeParams.length) {
        for (let i: usize = 0; i < c.typeParams.length; i++) wanted.set(c.typeParams[i]!.name, r.generic.args[i]!);
      }
      const none: Expr[] = [];
      scope = this.jsTypeArgs(c.typeParams, constructor, e.typeArgs, e.args !== undefined ? e.args : none, wanted, `new ${c.name}`, e);
    } else if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${c.name}' takes no type arguments`, e.start, e.end);
    const params = this.jsParams(constructor, scope !== undefined ? joinedScope(scope, new Map<string, Type>()) : undefined);
    const takes = `'${c.name}''s constructor takes a`;
    for (const p of params) this.crossing(p, takes, e);
    let optional: boolean[] = [];
    for (const p of constructor) optional.push(p.optional);
    this.jsArgs(e, params, optional);
    this.ctx.tables().jsNews.setId(e.id, cloneJsName(c.js!));
    let typeArgs: TypeNode[] = [];
    for (const p of c.typeParams) typeArgs.push({ id: nextId(this.ctx.tables().ids), kind: "ref", name: p.name, args: [], start: e.start, end: e.end });
    const refId = nextId(this.ctx.tables().ids);
    const made: TypeNode = { id: refId, kind: "ref", name: c.name, args: typeArgs, start: e.start, end: e.end };
    return scope !== undefined ? this.ctx.resolveWith(made, scope) : this.ctx.resolveType(made);
  }

  // A package's generic declaration's type arguments for one `new` or call: as written, else as
  // the type it is wanted as gives them, else inferred from its arguments; then defaults, and
  // each checked against its constraint, as for a generic function.
  /** @throws {CompileError} */
  jsTypeArgs(this: Mut<this>, typeParams: Ref<TypeParam[]>, params: Ref<Param[]>, written: Ref<TypeNode[]>, args: Ref<Expr[]>, wanted: Map<string, Type>, named: string, at: Ref<Span>): Map<string, Type> {
    let names: string[] = [];
    for (const p of typeParams) names.push(p.name);
    let bindings = new Map<string, Type>();
    let least: usize = 0;
    for (const p of typeParams) if (p.default === undefined) least++;
    if (written.length > 0) {
      if (written.length < least || written.length > names.length) {
        const expected = least === names.length ? `${least}` : `${least}-${names.length}`;
        throw new CompileError("E0106", `expected ${expected} type argument${expected === "1" ? "" : "s"}, but got ${written.length}`, at.start, at.end);
      }
      for (let i: usize = 0; i < written.length; i++) bindings.set(names[i]!, this.ctx.resolveType(written[i]!));
    } else if (wanted.size > 0) bindings = wanted;
    else {
      // Only an argument whose parameter names a type parameter is read here, and once: the
      // others meet their declared type first, as a literal given to a `number` must.
      const open = new Set<string>(names.slice());
      for (let i: usize = 0; i < args.length && i < params.length; i++) {
        const a: Ref<Expr> = args[i]!;
        const p: Ref<Param> = params[i]!;
        if (p.type === undefined || a.kind === "arrow" || a.kind === "function" || a.kind === "spread" || !namesAny(p.type, open)) continue;
        const t = this.ctx.value(a);
        this.ctx.exprsState.once.add(a.id);
        this.ctx.inferArgs(p.type, t, open, bindings, a);
      }
    }
    for (let i: usize = 0; i < names.length; i++) {
      const d: Ref<TypeNode | undefined> = typeParams[i]!.default;
      if (!bindings.has(names[i]!) && d !== undefined) bindings.set(names[i]!, this.ctx.resolveWith(cloneTypeNode(d), joinedScope(bindings, new Map<string, Type>())));
    }
    for (let i: usize = 0; i < names.length; i++) {
      const n = names[i]!;
      const bound = bindings.get(n);
      if (bound === undefined) throw new CompileError("E0104", `can't infer a type for '${n}' in '${named}(...)'; pass it, as in '${named}<i64>(...)'`, at.start, at.end);
      const constraint: Ref<TypeNode | undefined> = typeParams[i]!.constraint;
      if (constraint === undefined) continue;
      const limit = this.ctx.resolveWith(cloneTypeNode(constraint), joinedScope(bindings, new Map<string, Type>()));
      const reason = typeof limit !== "string" && this.typing().kindOf(limit) === "interface" ? unsatisfied(bound, limit as InterfaceType, this.ctx.members(), { start: at.start, end: at.end }) : this.ctx.tables().typing.fits(bound, limit) ? undefined : `'${this.typing().show(bound)}' is not a '${this.typing().show(limit)}'`;
      if (reason !== undefined) throw new CompileError("E0107", `type '${this.typing().show(bound)}' does not satisfy the constraint '${this.typing().show(limit)}' of '${n}' in '${named}': ${reason}`, at.start, at.end);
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
      if (base === undefined || base.id === c.id || names.includes(at)) return names;
      names.push(at);
      at = base.extends.length > 0 ? refName(base.extends[0]!) : undefined;
    }
    return names;
  }

  // A package's class's static member: a property read, or a method called.
  /** @throws {CompileError} */
  jsStatic(this: Mut<this>, c: Ref<Interface>, name: string, at: Ref<Expr>): TypeMember {
    let all = this.jsStatics(c, name, at);
    return all.shift()!;
  }

  // Every signature of a package's class's static member, in the order declared, from the class
  // nearest that declares it.
  /** @throws {CompileError} */
  jsStatics(this: Mut<this>, c: Ref<Interface>, name: string, at: Ref<Expr>): TypeMember[] {
    let found: TypeMember[] = [];
    if (c.jsClass !== undefined) for (const m of c.jsClass.statics) if (memberName(m) === name) found.push(cloneTypeMember(m));
    if (found.length === 0) for (const base of this.jsBases(c)) {
      const k = this.ctx.view().jsClasses.get(base)!;
      if (found.length === 0 && k.jsClass !== undefined) for (const m of k.jsClass.statics) if (memberName(m) === name) found.push(cloneTypeMember(m));
    }
    if (found.length === 0) throw new CompileError("E0502", `property '${name}' does not exist on '${c.name}'`, at.start, at.end);
    this.ctx.tables().jsStatics.setId(at.id, cloneJsName(c.js!));
    return found;
  }

  // `c.signal` on a controller, another handle to its signal, and `signal.aborted`, whether
  // its controller has aborted: values computed by the runtime, not fields.
  /** @throws {CompileError} */
  blockProperty(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): Type {
    if (this.receivers().linked(e)) throw unsupported(`optional chains through '${this.typing().rec(t).which}' values`, e);
    this.ctx.tables().computed.addId(e.id);
    if (this.typing().rec(t).which === "JsValue") return this.jsProperty(e, t);
    if (this.typing().rec(t).which === "AbortController" && e.name === "signal") return this.ctx.tables().typing.blockType("AbortSignal");
    if (this.typing().rec(t).which === "AbortSignal" && e.name === "aborted") return "boolean";
    if (this.typing().rec(t).which === "AbortSignal" && e.name === "reason") return this.ctx.tables().typing.unionType(["string", "null"]);
    if (this.typing().rec(t).which === "TaskGroup" && e.name === "signal") return this.ctx.tables().typing.blockType("AbortSignal");
    if ((this.typing().rec(t).which === "TcpListener" || this.typing().rec(t).which === "UdpSocket") && e.name === "port") return "i64";
    throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.typing().show(t)}'`, e.start, e.end);
  }

  // `shared(v)`: v moved into a new counted block, of its type argument, the type expected of
  // it, or else v's own type.
  /** @throws {CompileError} */
  sharedNew(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 1 || e.typeArgs.length > 1) throw new CompileError("E0504", "'shared' takes the value it starts with, as in 'shared({ hits: 0 })'", e.start, e.end);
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
    let of: Type = t;
    if (given !== undefined) of = given;
    else {
      const widened = this.typing().widenLet(t);
      of = this.ctx.tables().typing.heldArgument(widened);
    }
    this.ctx.coerceAs(e.args[0]!, t, of, "argument of type ", " is not assignable to parameter of type ", "");
    return { type: shareable(this.ctx.tables().typing, of, e), what: "'shared'" };
  }

  // A shared value's `update`, a Lock's: the callback changes the value under the block's lock.
  /** @throws {CompileError} */
  sharedCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: SharedType): { type: Type; what: string } {
    const which = this.typing().rec(t).which;
    const of = this.typing().rec(t).of;
    if (which === "Weak") return this.weakCall(e, callee, t);
    if (which === "Rc" && callee.name === "downgrade") {
      if (e.args.length > 0) throw new CompileError("E0504", "'downgrade' takes no arguments", e.start, e.end);
      return { type: this.ctx.tables().typing.sharedType(of, "Weak"), what: "'downgrade'" };
    }
    const inner = this.ctx.tables().typing.lowerKeepingBrands(of);
    let stored: Type | undefined = undefined;
    if (typeof inner !== "string") {
      const kind = this.typing().kindOf(inner);
      const f = kind === "object" || kind === "class" ? this.typing().field(inner, callee.name) : undefined;
      if (f !== undefined) stored = f.type;
    }
    if (stored !== undefined) {
      const lowered = this.ctx.tables().typing.lower(stored);
      if (this.expecting().isCallable(lowered) && isDyn(this.typing(), lowered)) return this.callableCall(e, callee, lowered);
    }
    if (which === "Rc" && callee.name === "read") {
      const lock = this.ctx.tables().typing.interiorType("RwLock", of);
      return this.lockCall(e, callee, lock, true, true);
    }
    if (which === "Rc" && isClassType(this.typing(), inner)) {
      const method = this.expecting().inheritedOf(inner, "methods", callee.name);
      if (method !== undefined) {
        const changes = method.self !== undefined && (method.self.mutable || method.self.owned === true);
        return this.rcMethod(e, callee, changes);
      }
    }
    if (callee.name !== "update") throw new CompileError("E0502", `'${which}' has no method '${callee.name}'; read its fields, change it with 'update', ${which === "Rc" ? "read it in place with 'read', share it again with 'clone', or reach it weakly with 'downgrade'" : "or share it again with 'clone'"}`, callee.start, callee.end);
    const lock = this.ctx.tables().typing.interiorType("Lock", of);
    return this.lockCall(e, callee, lock, true, which === "Rc");
  }

  // `rc.m(args)` for a method that only reads: `rc.read((v) => v.m(args))`, so its call counts as
  // a read of the value, which nested reads may share and an update may not.
  /** @throws {CompileError} */
  private rcMethod(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, changes: boolean): { type: Type; what: string } {
    if (changes) {
      const object = this.expecting().bare(callee.object);
      const shown = this.receivers().placeText(object);
      throw new CompileError("E0304", `'${callee.name}' changes its object, so on an Rc it runs inside 'update', as in '${shown}.update((v) => v.${callee.name}(...))'`, callee.start, callee.end);
    }
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling methods through an Rc", callee);
    const name = "rc value";
    const paramId = nextId(this.ctx.tables().ids);
    const pattern: Pattern = { id: nextId(this.ctx.tables().ids), kind: "ident", name, start: e.start, end: e.end };
    const param: Param = { id: paramId, pattern, type: undefined, optional: false, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false, start: e.start, end: e.end };
    const innerId = nextId(this.ctx.tables().ids);
    const calleeId = nextId(this.ctx.tables().ids);
    const object: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name, start: callee.object.start, end: callee.object.end };
    const member: Expr = { id: calleeId, kind: "member", object, name: callee.name, optional: callee.optional, start: callee.start, end: callee.end };
    const inner: Expr = { ...callNode(e), id: innerId, callee: member };
    const arrow: Expr = { id: nextId(this.ctx.tables().ids), kind: "arrow", move: false, async: false, typeParams: [], params: [param], returnType: undefined, body: inner, start: e.start, end: e.end };
    const reading: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(callee.object), name: "read", optional: callee.optional, start: callee.start, end: callee.end };
    const read = this.replacedCall(e, { ...callNode(e), callee: reading, args: [arrow], typeArgs: [] });
    return this.ctx.call(read);
  }

  // `Rc.ptrEq(a, b)`: whether two Rcs share one block, which `===` doesn't ask, since it
  // compares values. Each is borrowed for the test.
  /** @throws {CompileError} */
  ptrEq(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name !== "ptrEq") throw new CompileError("E0502", `'Rc' has no '${callee.name}'; it has 'ptrEq', which tells whether two Rcs share one value`, callee.start, callee.end);
    if (callee.optional || e.optional) throw new CompileError("E0505", "'Rc' is always there, so 'Rc.ptrEq' is called without '?.'", e.start, e.end);
    if (e.args.length !== 2 || e.typeArgs.length > 0 || e.args.some((a) => a.kind === "spread")) throw new CompileError("E0504", "'Rc.ptrEq' takes the two Rcs to compare, as in 'Rc.ptrEq(a, b)'", e.start, e.end);
    const first = this.rcHeld(e.args[0]!);
    const second = this.rcHeld(e.args[1]!);
    if (first !== second) throw new CompileError("E0504", `'Rc.ptrEq' compares two Rcs of one type, not '${this.typing().show(this.ctx.held().types.get(e.args[0]!)!)}' and '${this.typing().show(this.ctx.held().types.get(e.args[1]!)!)}'`, e.start, e.end);
    return { type: "boolean", what: "'Rc.ptrEq'" };
  }

  // What an Rc given to `Rc.ptrEq` holds, the Rc borrowed for the test.
  /** @throws {CompileError} */
  private rcHeld(this: Mut<this>, a: Ref<Expr>): Type {
    const t = this.ctx.value(a);
    const to = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const r = recOf(this.typing(), to);
    if (r === undefined || r.kind !== "shared" || r.which !== "Rc") throw new CompileError("E0504", `'Rc.ptrEq' compares two Rcs, not '${this.typing().show(t)}'`, a.start, a.end);
    const of = r.of;
    if (!isRefType(this.typing(), t)) {
      const lent = this.ctx.tables().typing.refType(t, false);
      this.ctx.coerce(a, t, lent, "");
    }
    return this.ctx.tables().typing.lower(of);
  }

  // `w.upgrade()`: an Rc of the value a Weak reaches while any Rc of it is left, or else null.
  /** @throws {CompileError} */
  private weakCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: SharedType): { type: Type; what: string } {
    if (callee.name !== "upgrade") throw new CompileError("E0502", `'Weak' has no method '${callee.name}'; reach its value with 'upgrade', which gives an 'Rc' or null, or copy it with 'clone'`, callee.start, callee.end);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'Weak' methods", callee);
    if (e.args.length > 0) throw new CompileError("E0504", "'upgrade' takes no arguments", e.start, e.end);
    const of = this.typing().rec(t).of;
    const rc = this.ctx.tables().typing.sharedType(of, "Rc");
    return { type: this.ctx.tables().typing.unionType([rc, "null"]), what: "'upgrade'" };
  }

  // `s.f` on a shared value: an interior-mutable field is borrowed where it lives, unlocked,
  // since it changes only through its own methods; any other is copied out under the lock.
  /** @throws {CompileError} */
  sharedField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: SharedType): Type {
    if (this.receivers().linked(e)) throw unsupported("optional chains through shared values", e);
    const object = this.expecting().bare(e.object);
    const shown = this.receivers().placeText(object);
    if (this.typing().rec(t).which === "Weak") throw new CompileError("E0502", `a 'Weak' reaches its value only through 'upgrade()', which gives an 'Rc' while one is left, as in 'const p = ${shown}.upgrade()'`, e.start, e.end);
    const of = this.typing().rec(t).of;
    const inner = this.ctx.tables().typing.lowerKeepingBrands(of);
    if (isClassType(this.typing(), inner)) this.expecting().cls(inner);
    const kind = kindOf(this.typing(), inner);
    const found = typeof inner === "string" || kind === "closure" ? undefined : this.typing().field(inner, e.name);
    if (found === undefined) {
      const names = this.receivers().memberNames(inner);
      throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.typing().show(t)}'${didYouMean(e.name, names)}`, e.start, e.end);
    }
    if (isClassType(this.typing(), inner)) {
      const declaring = this.receivers().declaring(inner, e.name);
      this.expecting().visible(found.access, declaring, e.name, { start: e.start, end: e.end });
    }
    // A Rust value is reached only under the lock, and a read here would copy its handle out.
    let rust: RustClass | undefined = undefined;
    const parts = this.typing().partsOf(found.type);
    for (const u of parts) if (rust === undefined) rust = rustClassOf(this.typing(), u);
    if (rust !== undefined) {
      throw new CompileError("E1004", `'${e.name}' holds a Rust '${rust.name}', which a shared value gives only inside 'update', as in 's.update((v) => v.${e.name}...)'`, e.start, e.end);
    }
    if (this.typing().holdsPart(found.type, (u) => this.typing().disposable(u))) {
      throw new CompileError("E0214", `'${e.name}' holds a value with a '[Symbol.dispose]' method, which reading it out of a shared value would copy; use it inside 'update', as in 's.update((v) => v.${e.name}...)'`, e.start, e.end);
    }
    if (!this.typing().interiorMutable(found.type)) this.ctx.copiesOut().addId(e.id);
    return found.type;
  }

  // `lock.update(v => ...)`: the callback changes what the lock holds while it is locked, and
  // gives what the callback gives; an RwLock's `read` lends it read-only, beside other readers.
  // A closure can't return a reference, so nothing it gives borrows from the value once the
  // lock is released.
  /** @throws {CompileError} */
  lockCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType, sharing = false, counting = false): { type: Type; what: string } {
    const method = callee.name;
    const which = this.typing().rec(t).which;
    const trying = method === "tryLock" && !sharing;
    if (method !== "update" && !(method === "read" && which === "RwLock") && !trying) {
      const has = which === "RwLock" ? "'read' runs a callback with a read-only view of what it holds, 'update' with a mutable one, and 'tryLock' as 'update' does unless it would wait" : "'update' runs a callback with what it holds, and 'tryLock' does unless it would wait";
      throw new CompileError("E0502", `'${which}' has no method '${method}'; ${has}`, callee.start, callee.end);
    }
    if (this.receivers().linked(callee)) throw unsupported(`optional chains calling '${which}' methods`, callee);
    if (e.args.length !== 1) throw new CompileError("E0506", `'${method}' takes 1 argument, a callback like 'v => ...'`, e.start, e.end);
    const of = this.typing().rec(t).of;
    const kept = this.ctx.tables().typing.lowerKeepingBrands(of);
    const given: Ref<Expr> = e.args[0]!;
    // A function given by name gets the value whole, where a value with interior-mutable parts
    // lends a sharing callback only its fields.
    if (given.kind !== "arrow" && sharing && this.typing().interiorMutable(kept)) {
      const shown = this.receivers().placeText(given);
      throw new CompileError("E0304", `${counting ? "an Rc's" : "a shared value's"} '${method}' lends its callback only the fields of a value with interior-mutable parts, which '${shown}' would get whole; write the arrow in place, as in '(v) => ${shown}(v.field)'`, given.start, given.end);
    }
    const made = this.namedFunction(given);
    const callback: Ref<Expr> = made !== undefined ? made : given;
    if (callback.kind !== "arrow") throw new CompileError("E0506", `'${method}' takes an arrow function written in place, or a function by name`, callback.start, callback.end);
    const held = this.ctx.tables().typing.refType(kept, method !== "read");
    const signature = this.ctx.tables().typing.functionType(["value"], [held], "void");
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
  private lockTried(this: Mut<this>, returns: Type, callback: Ref<Expr>): { type: Type; what: string } {
    if (returns === "void") return { type: "boolean", what: "'tryLock'" };
    if (returns === "null" || this.typing().isOption(returns)) throw new CompileError("E0504", `'tryLock' gives null when the lock is held, so its callback can't give '${this.typing().show(returns)}', which a null from it would look the same as; wrap it, as in '{ value: ... }'`, callback.start, callback.end);
    return { type: this.ctx.tables().typing.unionType([returns, "null"]), what: "'tryLock'" };
  }

  // A lock's callback, passed a borrow of what the lock holds.
  /** @throws {CompileError} */
  private lockCallback(this: Mut<this>, method: string, held: Type, callback: Ref<Expr>): { type: Type; what: string } {
    const got = this.ctx.value(callback);
    const c = recOf(this.typing(), got);
    if (c === undefined || c.kind !== "closure" || c.params.length > 1) throw new CompileError("E0506", `'${method}' passes its callback a '${this.typing().show(held)}'`, callback.start, callback.end);
    const returns = c.returns;
    if (c.params.length > 0) {
      const written = c.params[0]!;
      if (callback.kind === "arrow" && callback.params.length > 0) this.passedExactly(method, held, written, callback.params[0]!, { start: callback.start, end: callback.end });
      else this.passedExactly(method, held, written, undefined, { start: callback.start, end: callback.end });
    }
    return { type: returns, what: `'${method}'` };
  }

  // `Promise.all`, `race`, `allSettled` and `any`: one future awaiting those in the list at once,
  // in this task. It is awaited where it is made, so the futures' borrows end with the await.
  /** @throws {CompileError} */
  combined(this: Mut<this>, e: Ref<Call>, kind: Combiner): { type: Type; what: string } {
    const name = `'Promise.${kind}'`;
    if (e.optional) throw new CompileError("E0505", `${name} is always there, so it is called without '?.'`, e.start, e.end);
    if (!this.ctx.view().awaitedNow.has(e)) throw new CompileError("E0305", `${name} is awaited where it is called, as in 'await Promise.${kind}([a(), b()])'`, e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0305", `${name} takes an array of Promises, as in 'Promise.${kind}([a(), b()])'`, e.start, e.end);
    return this.combinedOf(e, e.args[0]!, kind, name);
  }

  /** @throws {CompileError} */
  private combinedOf(this: Mut<this>, e: Ref<Call>, list: Ref<Expr>, kind: Combiner, name: string): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    // An array of `Promise<T>` values gives a `T[]`, or for `race` a `T`.
    if (list.kind !== "array") {
      // Lowered, so one in a generic body keeps what its type parameters stand for.
      const read = this.ctx.value(list);
      const t = this.ctx.tables().typing.lower(read);
      const lr = recOf(this.typing(), t);
      const element = lr !== undefined && lr.kind === "array" ? lr.element : undefined;
      const er = recOf(this.typing(), element);
      if (er === undefined || er.kind !== "dyn" || this.typing().promiseElement(er.of) === undefined || !isArray(this.typing(), t)) throw new CompileError("E0305", `${name} takes an array of Promises, as in 'Promise.${kind}([a(), b()])' or a 'Promise<T>[]', not '${this.typing().show(t)}'`, list.start, list.end);
      this.ctx.tables().combinedCalls.addId(e.id);
      // Boxed futures throw nothing, so an `any` over them fails only when the array is empty,
      // with no errors, typed as null.
      const aggregate = kind === "any" ? this.aggregateOf("null", e) : undefined;
      const tables = this.ctx.tables();
      return { type: tables.typing.combinedFuture({ kind, futures: [], array: t, aggregate, at }), what: name };
    }
    if (list.elements.length === 0) throw new CompileError("E0305", `${name} needs a Promise to wait for${kind === "race" ? "; an empty race never settles" : ""}`, list.start, list.end);
    let futures: (FutureType | HandleType | DynType)[] = [];
    for (const x of list.elements) {
      if (x === undefined) throw new CompileError("E0305", `${name} takes each Promise written in the list`, list.start, list.end);
      futures.push(this.combinedPart(x, name));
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
    const type = this.ctx.tables().typing.combinedFuture({ kind, futures, aggregate, at });
    this.ctx.tables().combinedCalls.addId(e.id);
    return { type, what: name };
  }

  // One Promise written in the list `Promise.all` and the others take.
  /** @throws {CompileError} */
  private combinedPart(this: Mut<this>, x: Ref<Expr>, name: string): FutureType | HandleType | DynType {
    if (x.kind === "spread") throw new CompileError("E0305", `${name} takes each Promise written in the list`, x.start, x.end);
    if (x.kind === "call" && x.callee.kind === "member" && x.callee.object.kind === "ident" && x.callee.object.name === "Promise" && COMBINERS.includes(x.callee.name) && (this.ctx.lookup("Promise", undefined) === undefined) && !this.ctx.classes().has("Promise")) {
      throw new CompileError("E0305", `'Promise.${x.callee.name}' can't be in another Promise's list; give it an async function of its own, as in 'async function both() { return await Promise.all([...]); }', and put its call in the list`, x.start, x.end);
    }
    let t = this.ctx.value(x);
    const p = recOf(this.typing(), t);
    if (p !== undefined && p.kind === "param" && p.concrete !== undefined) t = p.concrete;
    const r = recOf(this.typing(), t);
    if (r !== undefined && r.kind === "dyn" && this.typing().promiseElement(r.of) !== undefined && isDyn(this.typing(), t)) return t;
    if (isFutureOrHandle(this.typing(), t)) return t;
    throw new CompileError("E0305", `${name} takes Promises, like an async function's call, not '${this.typing().show(t)}'`, x.start, x.end);
  }

  // The prelude's `AggregateError<E>` for errors of type `E`.
  /** @throws {CompileError} */
  private aggregateOf(this: Mut<this>, errors: Type, at: Ref<Span>): ClassType {
    const none: TypeNode[] = [];
    const array = this.ctx.tables().typing.arrayType(errors);
    const made = this.ctx.construct("AggregateError", none, [array], at);
    return this.ctx.view().arenas.classOf(made!).type;
  }

  // What keeps a value from moving to another thread: a reference, which borrows from the
  // thread that made it, a raw pointer, which nothing checks, a Cell, which changes unlocked, or
  // an Rc or a Weak, whose counts do.
  unsent(this: Mut<this>, t: Type): Type | undefined {
    let seen = new TypeSet<Type>();
    return this.unsentIn(t, seen);
  }

  private unsentIn(this: Mut<this>, t: Type, seen: Mut<TypeSet<Type>>): Type | undefined {
    // A type holding itself is looked into once.
    if (typeof t === "string" || seen.has(t)) return undefined;
    seen.add(t);
    const r = this.typing().rec(t);
    if (r.kind === "ref" || r.kind === "pointer" || (r.kind === "interior" && r.which === "Cell") || (r.kind === "shared" && r.which !== "shared") || (r.kind === "dyn" && this.ctx.tables().typing.borrowing.has(r.of))) return t;
    // A Rust type is Send, which the shim asserts, unless it is `@rust.local`.
    const rust = rustClassOf(this.ctx.tables().typing, t);
    if (rust !== undefined) return rust.local ? t : undefined;
    let parts: Type[] = [];
    if (r.kind === "interior") parts.push(r.of);
    else if (r.kind === "future" || r.kind === "generator") for (const f of r.params) parts.push(f.type);
    else if (r.kind === "union") for (const m of r.members) parts.push(m);
    else if (r.kind === "array" || r.kind === "fixed") parts.push(r.element);
    else if (r.kind === "map") {
      parts.push(r.key);
      parts.push(r.value);
    } else if (r.kind === "class" && r.base !== undefined) {
      parts.push(r.base);
      for (const f of r.fields) parts.push(f.type);
    } else for (const f of this.typing().fieldsOf(t)) parts.push(f.type);
    for (const part of parts) {
      const found = this.unsentIn(part, seen);
      if (found !== undefined) return found;
    }
    return undefined;
  }

  // `g.next()` runs a generator to its next `yield`, changing it, so it needs a place. An async
  // generator's gives a future borrowing it, awaited where it is made so the borrow ends there.
  /** @throws {CompileError} */
  generatorCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, generator: Type, yields: Type, async = false): { type: Type; what: string } {
    const helpers = Object.keys(GENERATOR_HELPERS);
    if (!async && helpers.includes(callee.name)) return this.helperCall(e, callee, yields);
    if (!async && callee.name === "return") return this.generatorReturn(e, callee, generator, yields);
    if (!async && callee.name === "throw") return this.generatorThrow(e, callee, generator, yields);
    if (callee.name !== "next") throw new CompileError("E0502", `generators have no method '${callee.name}' yet${didYouMean(callee.name, async ? ["next"] : ["next", "return", "throw", ...helpers])}`, callee.start, callee.end);
    if (async && !this.ctx.view().awaitedNow.has(e)) throw new CompileError("E0305", "an async generator's 'next()' is awaited where it is called, as in 'await g.next()'", e.start, e.end);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    const sends = this.typing().generatorSends(generator);
    if (e.args.length > 0 && async) throw unsupported("values sent into an async generator's 'next'", e.args[0]!);
    if (e.args.length > 0 && sends === undefined) throw new CompileError("E0606", `this generator takes nothing through 'next'; to send it values, declare what it takes, as in 'Generator<${this.typing().show(yields)}, void, string>'`, e.args[0]!.start, e.args[0]!.end);
    if (e.args.length > 1) throw new CompileError("E0606", "'next' takes at most 1 argument, the value the generator's 'yield' gives", e.args[1]!.start, e.args[1]!.end);
    // Like JavaScript, `next()` with nothing sent is allowed; a `yield` whose value is used panics.
    if (e.args.length > 0 && sends !== undefined) {
      this.ctx.expect(e.args[0]!, sends);
      const t = this.ctx.value(e.args[0]!);
      if (this.typing().holdsRef(t)) throw unsupported("references sent into generators", e.args[0]!);
      this.ctx.coerceAs(e.args[0]!, t, sends, "argument of type ", " is not assignable to parameter of type ", "");
    }
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held)) this.ctx.coercions().set(callee.object, generator);
    if (!this.ctx.place(callee.object)) throw new CompileError("E0212", "'next' changes its generator, so call it on a variable or a field", callee.start, callee.end);
    this.ctx.changeable(callee.object, "advance", false);
    const error = this.typing().generatorThrows(generator);
    if (!async && error !== undefined) this.ctx.raise(e, error, "'next'");
    if (!async) return { type: this.ctx.tables().typing.nextResult(yields, this.ctx.typing().generatorReturns(generator)), what: "'next'" };
    const g = recOf(this.typing(), generator);
    const concrete = g !== undefined && g.kind === "param" && g.concrete !== undefined ? g.concrete : generator;
    if (kindOf(this.typing(), concrete) === "generator") return { type: this.ctx.tables().typing.leafFuture("next", concrete), what: "'next'" };
    const result = this.ctx.tables().typing.nextResult(yields);
    return { type: this.ctx.tables().typing.promiseInterface(result), what: "'next'" };
  }

  // `g.return()` ends a generator where it stopped, running its `finally` blocks, and gives
  // `{ done: true }`; one that returns a value is given it, as `return(v)`, and gives it back.
  /** @throws {CompileError} */
  private generatorReturn(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, generator: Type, yields: Type): { type: Type; what: string } {
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    const returns = this.ctx.typing().generatorReturns(generator);
    if (returns === undefined && e.args.length > 0) throw new CompileError("E0606", "'return' here takes no argument: this generator returns no value", e.args[0]!.start, e.args[0]!.end);
    if (returns !== undefined) this.generatorArgument(e, returns, "return", "the value the generator returns");
    this.generatorChanged(callee, generator, "'return' ends its generator", "end");
    const error = this.ctx.typing().generatorThrows(generator);
    if (error !== undefined) this.ctx.raise(e, error, "'return'");
    return { type: this.ctx.tables().typing.nextResult(yields, returns), what: "'return'" };
  }

  // `g.throw(e)` raises `e` at the `yield` the generator stopped at, so `e` is what its `throws`
  // clause declares; what the generator doesn't catch comes back out of `throw()`.
  /** @throws {CompileError} */
  private generatorThrow(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, generator: Type, yields: Type): { type: Type; what: string } {
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    const error = this.ctx.typing().generatorThrows(generator);
    if (error === undefined) throw new CompileError("E0606", "'throw' raises an error inside the generator, and this one declares none; declare what it throws, as in 'function* g(): Generator<i64> throws string'", callee.start, callee.end);
    this.generatorArgument(e, error, "throw", "the error the generator throws");
    this.generatorChanged(callee, generator, "'throw' resumes its generator", "advance");
    this.ctx.raise(e, error, "'throw'");
    return { type: this.ctx.tables().typing.nextResult(yields, this.ctx.typing().generatorReturns(generator)), what: "'throw'" };
  }

  // The one argument `return(v)` or `throw(e)` hands the generator, which must fit `type`.
  /** @throws {CompileError} */
  private generatorArgument(this: Mut<this>, e: Ref<Call>, type: Type, name: string, what: string): void {
    if (e.args.length !== 1) {
      const start = e.args.length > 1 ? e.args[1]!.start : e.start;
      const end = e.args.length > 1 ? e.args[1]!.end : e.end;
      throw new CompileError("E0606", `'${name}' takes 1 argument, ${what}, a '${this.typing().show(type)}'`, start, end);
    }
    this.ctx.expect(e.args[0]!, type);
    const t = this.ctx.value(e.args[0]!);
    if (this.typing().holdsRef(t)) throw unsupported("references passed into generators", e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, type, "argument of type ", " is not assignable to parameter of type ", "");
  }

  // `return()` and `throw()` run the generator, so it is a place this code may change.
  /** @throws {CompileError} */
  private generatorChanged(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "member" }>>, generator: Type, does: string, how: string): void {
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.ctx.typing(), held)) this.ctx.coercions().set(callee.object, generator);
    if (!this.ctx.place(callee.object)) throw new CompileError("E0212", `${does}, so call it on a variable or a field`, callee.start, callee.end);
    this.ctx.changeable(callee.object, how, false);
  }

  // The iterator helpers call std's generators and functions over the generator, which they take
  // over. `map`, `filter`, `take`, `drop`, `flatMap`, `zip`, `chunk` and `withIndex` give a
  // generator that pulls from it only when pulled; the rest run it at once. Callbacks get each value and its index, the predicates
  // a borrow of the value.
  /** @throws {CompileError} */
  private helperCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, yields: Type): { type: Type; what: string } {
    const name = callee.name;
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling generator methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    if (isRefType(this.typing(), this.ctx.held().types.get(callee.object)!)) throw new CompileError("E0202", `'${name}' takes its generator over, and this one is borrowed; call it on a generator this code owns`, callee.object.start, callee.object.end);
    this.ctx.exprsState.once.add(callee.object.id);
    const counted = name === "take" || name === "drop" || name === "chunk";
    const bare = name === "toArray" || name === "withIndex";
    if (bare ? e.args.length !== 0 : name === "reduce" ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) {
      const takes = bare ? "no arguments" : name === "chunk" ? "1 argument, a size" : counted ? "1 argument, a count" : name === "zip" ? "1 argument, the generator to pair with" : name === "reduce" ? "a callback and an optional initial value" : "1 argument, a callback like 'x => ...'";
      throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    }
    // `zip` takes the other generator over too, as an argument of std's call.
    if (bare || name === "zip") {
      const args = name === "zip" ? [cloneExpr(callee.object), cloneExpr(e.args[0]!)] : [cloneExpr(callee.object)];
      const helper = this.stdHelper(name, GENERATOR_HELPERS[name]!, args, e);
      const made = this.ctx.tables().rewrites.replace(e, helper);
      return this.receivers().callMade(made);
    }
    if (counted) {
      const sized = name === "chunk";
      const counting = this.stdHelper(name, sized ? "iter size" : "iter count", [cloneExpr(e.args[0]!)], e);
      const count = this.panicking(counting, sized ? "'chunk''s size has to be at least 1" : `'${name}''s count can't be negative`, e);
      const helper = this.stdHelper(name, GENERATOR_HELPERS[name]!, [cloneExpr(callee.object), count], e);
      const made = this.ctx.tables().rewrites.replace(e, helper);
      return this.receivers().callMade(made);
    }
    // A declared function given by name becomes an arrow calling it, as for array methods.
    const made = this.namedFunction(e.args[0]!);
    if (made !== undefined) return this.helperNamed(e, callee, yields, made);
    return this.helperNamed(e, callee, yields, e.args[0]!);
  }

  // A call of one of std's helpers, shown as the method `name` in messages.
  stdHelper(this: Mut<this>, name: string, helperName: string, args: Expr[], at: Ref<Span>): Expr {
    const id = nextId(this.ctx.tables().ids);
    return { id, kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: helperName, start: at.start, end: at.end }, args, typeArgs: [], optional: false, shown: name, start: at.start, end: at.end };
  }

  // A count or a fold that can't give a value panics at the call, with JavaScript's reason.
  private panicking(this: Mut<this>, expr: Expr, reason: string, at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "nonNull", expr, reason, start: at.start, end: at.end };
  }

  /** @throws {CompileError} */
  private helperNamed(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, yields: Type, callback: Ref<Expr>): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce";
    const lent = PREDICATES.has(name);
    const each = lent ? this.ctx.tables().typing.refType(yields, false) : yields;
    const init = e.args.length > 1 ? this.ctx.value(e.args[1]!) : undefined;
    const acc = !reducing ? undefined : init !== undefined ? this.typing().widenLet(init) : yields;
    if (e.args.length > 1) this.ctx.exprsState.once.add(e.args[1]!.id);
    const params: Type[] = acc !== undefined ? [acc, each, "i64"] : [each, "i64"];
    if (callback.kind === "arrow" && callback.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${acc !== undefined ? "the accumulator, " : ""}the value and its index`, callback.params[params.length]!.start, callback.params[params.length]!.end);
    }
    // std calls the callback with every argument, so an arrow leaving some out takes them under
    // names no program can write.
    if (callback.kind === "arrow" && callback.params.length < params.length) {
      const names = acc !== undefined ? ["accumulator", "value", "index"] : ["value", "index"];
      const at = { start: callback.start, end: callback.start };
      let all: Param[] = [];
      for (const p of callback.params) all.push(cloneParam(p));
      for (let i = callback.params.length; i < params.length; i++) {
        const id = nextId(this.ctx.tables().ids);
        all.push({ id, pattern: { id: nextId(this.ctx.tables().ids), kind: "ident", name: `_ ${names[i]!}`, start: at.start, end: at.end }, type: undefined, optional: false, rest: false, default: undefined, modifiers: [], decorators: [], comptime: false, start: at.start, end: at.end });
      }
      const widened = this.ctx.tables().rewrites.replace(callback, { ...callback, params: all });
      return this.helperWith(e, callee, yields, widened, params, acc);
    }
    return this.helperWith(e, callee, yields, callback, params, acc);
  }

  /** @throws {CompileError} */
  private helperWith(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, yields: Type, callback: Ref<Expr>, params: Ref<Type[]>, acc: Type | undefined): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce";
    const lent = PREDICATES.has(name);
    const names = acc !== undefined ? ["accumulator", "value", "index"] : ["value", "index"];
    // std lends a predicate even a value that copies; a function taking the copy reads it there.
    if (callback.kind === "arrow" && lent && this.typing().isCopy(yields) && callback.params.length > 0 && this.ctx.view().presetParams.get(callback.params[0]!) === yields) this.ctx.tables().presetParams.delete(callback.params[0]!);
    const signature = this.ctx.tables().typing.functionType(names, params.slice(), "void");
    this.ctx.expect(callback, signature);
    const called = this.ctx.value(callback);
    const c = recOf(this.typing(), called);
    this.ctx.exprsState.once.add(callback.id);
    if (c?.kind !== "closure") throw new CompileError("E0506", `'${name}' takes a callback like 'x => ...'`, callback.start, callback.end);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (callback.kind === "arrow" && i < callback.params.length) this.passedExactly(name, params[i]!, c.params[i]!, callback.params[i]!, { start: callback.start, end: callback.end }, i + 1 !== params.length);
      else this.passedExactly(name, params[i]!, c.params[i]!, undefined, { start: callback.start, end: callback.end }, i + 1 !== params.length);
    }
    this.runsOften(called as ClosureType, name, "its callback once per value", { start: callback.start, end: callback.end });
    const gives = c.returns;
    if (lent && gives !== "boolean") {
      throw new CompileError("E0506", `'${name}''s callback has to give a 'boolean', since Fish has no truthiness; this one gives '${this.typing().show(gives)}'`, callback.start, callback.end);
    }
    if (acc !== undefined && !this.ctx.tables().typing.fits(gives, acc)) throw new CompileError("E0506", `'${name}''s callback gives the next accumulator, a '${this.typing().show(acc)}', but this one gives '${this.typing().show(gives)}'`, callback.start, callback.end);
    if (name === "map" && (gives === "void" || this.typing().holdsRef(gives))) throw new CompileError("E0506", `'map''s callback has to give a value to keep, not '${this.typing().show(gives)}'`, callback.start, callback.end);
    let target = GENERATOR_HELPERS[name]!;
    if (name === "flatMap") {
      const lowered = this.ctx.tables().typing.lower(gives);
      if (this.typing().yieldsOf(lowered) !== undefined) target = "iter flat map generator";
      else if (!isArray(this.typing(), lowered)) throw new CompileError("E0506", `'flatMap''s callback gives a generator or an array for each value, whose values make up the result; this one gives '${this.typing().show(gives)}'`, callback.start, callback.end);
      else this.receivers().clonable(this.typing().rec(lowered as ArrayType).element, { start: callback.start, end: callback.end }, "flatMap");
    }
    const at = { start: e.start, end: e.end };
    if (reducing && e.args.length < 2) {
      // std gives the fold in a one-element tuple, or nothing when the generator was empty.
      const first = this.stdHelper(name, "iter reduce first", [cloneExpr(callee.object), cloneExpr(callback)], e);
      const folded = this.panicking(first, "reduce of empty generator with no initial value", e);
      const index: Expr = { id: nextId(this.ctx.tables().ids), kind: "int", value: 0n, start: at.start, end: at.end };
      const tables = this.ctx.tables();
      const read = tables.rewrites.replace(e, { id: 0, kind: "index", object: folded, index, optional: false, start: at.start, end: at.end });
      return { type: this.ctx.typeOf(read), what: "'reduce'" };
    }
    const args: Expr[] = e.args.length > 1 ? [cloneExpr(callee.object), cloneExpr(callback), cloneExpr(e.args[1]!)] : [cloneExpr(callee.object), cloneExpr(callback)];
    const helper = this.stdHelper(name, target, args, e);
    const made = this.ctx.tables().rewrites.replace(e, helper);
    return this.receivers().callMade(made);
  }

  /** @throws {CompileError} */
  callableCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, t: DynType): { type: Type; what: string } {
    const arg10396_1 = this.typing().rec(t).of;
    const fn = this.typing().callableOf.get(arg10396_1)!;
    // A field holding it is read as any field is.
    if (!this.ctx.held().types.has(callee)) this.ctx.value(callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "a stored function takes no type arguments", e.start, e.end);
    if (e.args.length !== this.typing().rec(fn).params.length) throw new CompileError("E0501", `expected ${this.typing().rec(fn).params.length} argument${this.typing().rec(fn).params.length === 1 ? "" : "s"}, but got ${e.args.length}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const want = this.typing().rec(fn).params[i]!;
      this.ctx.expect(e.args[i]!, want);
      const given = this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(e.args[i]!, given, want, "argument of type ", " is not assignable to parameter of type ", "");
    }
    if (this.typing().holdsRef(this.typing().rec(fn).returns)) this.expecting().borrowsAt(e, [cloneExpr(callee)]);
    const tables = this.ctx.tables();
    tables.dynCalls.setId(e.id, { index: 0, mutable: false, owned: false, callable: cloneExpr(callee) });
    const thrown = this.typing().rec(fn).throws;
    if (thrown !== undefined) this.ctx.raise(e, thrown, callee.kind === "ident" || callee.kind === "member" ? `'${callee.name}'` : "this function");
    // One returning a Promise gives its future boxed, owning what it holds.
    return { type: this.ctx.tables().typing.stored(this.typing().rec(fn).returns), what: "this function" };
  }
}

// Whether a written type names any of these type parameters.
function namesAny(t: Ref<TypeNode>, names: Ref<Set<string>>): boolean {
  let hits = new Set<string>();
  walk({ of: "typeNode", node: t }, (n) => {
    if (n.of === "typeNode" && n.node.kind === "ref" && names.has(n.node.name)) hits.add(n.node.name);
  });
  return hits.size > 0;
}
