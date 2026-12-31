import type { Arenas, BodyId, ClassId, Body } from "./arenas.fsh";
import { accessorId, inheritedId, isLifetime } from "./classes.fsh";
import type { CompileError } from "./diag.fsh";
import { message } from "./messages.fsh";
import type { Span } from "./parser.fsh";
import { openParam } from "./typefns.fsh";
import {
  copyField,
  copyMethod,
  TypeMap,
  TypeSet,
  type ClassType,
  type Field,
  type FunctionType,
  type InterfaceType,
  type Method,
  type Type,
  type Typing,
} from "./typing.fsh";
import { declareAs } from "./unions.fsh";

// Each class whose `implements` claim was refused and the interface, as shown, with why, which an
// error at a use of it as that interface repeats.
export type Refused = { type: string; trait: string; reason: string };

// What satisfying an interface needs from the checker: a class's members and their types.
export type Members = {
  /** @throws {CompileError} */
  classIdOf(t: ClassType): ClassId;
  /** @throws {CompileError} */
  returnOf(f: BodyId, at: Span): Type;
  /** @throws {CompileError} */
  throwsOf(f: BodyId): Type | undefined;
  // The T a method's `this is T` names.
  /** @throws {CompileError} */
  thisPredicateOf(f: BodyId): Type | undefined;
  // A method's parameter types, resolved with its class's type arguments.
  /** @throws {CompileError} */
  paramTypesOf(f: BodyId): Type[];
  // A generic method's own type parameters' placeholders, in order.
  /** @throws {CompileError} */
  typeParamsOf(f: BodyId): Type[];
  // A function declared at the top level, or lifted there, by its name.
  bodyIdNamed(name: string): BodyId | undefined;
  /** @throws {CompileError} */
  replaced(t: Type, swap: Ref<TypeMap<Type, Type>>): Type;
  typing(): Mut<Typing>;
  // The typing, for reads that change nothing.
  typingView(): Ref<Typing>;
  arenas(): Ref<Arenas>;
  // The pairs of a type and an interface being checked, each taken as satisfied while it is.
  assuming(): Mut<Set<string>>;
  refused(): Mut<Refused[]>;
};

// Why the generic function `f` can't be given where the generic function type `family` is, or
// undefined when it can: as many type parameters, bounded alike, and the same signature with
// them standing for the type's.
/** @throws {CompileError} */
export function familyMismatch(
  f: BodyId,
  family: FunctionType,
  members: Mut<Members>,
  at: Span,
): string | undefined {
  const g = members.typingView().rec(family).generic!;
  const own = ownTypeParams(members.arenas().bodyOf(f));
  if (own.length !== g.names.length)
    return `it has ${own.length} type parameter${own.length === 1 ? "" : "s"}, where '${members.typingView().show(family)}' has ${g.names.length}`;
  const written = members
    .paramTypesOf(f)
    .map((p) => implicitBound(members.typing(), p));
  if (written.length !== members.typingView().rec(family).params.length)
    return `it takes ${written.length} parameter${written.length === 1 ? "" : "s"}, where '${members.typingView().show(family)}' takes ${members.typingView().rec(family).params.length}`;
  if (members.arenas().bodyOf(f).throws !== undefined)
    return `it can throw, which '${members.typingView().show(family)}' doesn't say`;
  const given = members.returnOf(f, { start: at.start, end: at.end });
  const placeholders = members.typeParamsOf(f);
  const swap = byName(
    members.typing(),
    [...written, given, ...placeholders],
    own,
    g.own,
  );
  if (boundsDiffer(members, placeholders, g.own, swap))
    return "its type parameters' bounds differ";
  const params = written.map((p) => members.replaced(p, swap));
  const expected = members.typingView().rec(family).params;
  const wrong = params.findIndex(
    (p, i) => !same(members.typing(), p, expected[i as usize]!),
  );
  if (wrong >= 0)
    return `its parameter ${wrong + 1} is '${members.typingView().show(params[wrong as usize]!)}', where '${members.typingView().show(family)}' passes '${members.typingView().show(members.typingView().rec(family).params[wrong as usize]!)}'`;
  const givenReplaced = members.replaced(given, swap);
  if (
    !members
      .typing()
      .resultFits(givenReplaced, members.typingView().rec(family).returns)
  )
    return `it returns '${members.typingView().show(givenReplaced)}', where '${members.typingView().show(family)}' returns '${members.typingView().show(members.typingView().rec(family).returns)}'`;
  return undefined;
}

// The type parameters named `names` found in `types`, each mapped to the one at its place in `to`:
// a method's own placeholders may be met as more than one type, so they are found by name.
function byName(
  typing: Mut<Typing>,
  types: Ref<Type[]>,
  names: Ref<string[]>,
  to: Ref<Type[]>,
): TypeMap<Type, Type> {
  let swap = new TypeMap<Type, Type>();
  let seen = new TypeSet<Type>();
  let left: Type[] = [...types];
  while (left.length > 0) {
    const t = left.pop()!;
    if (typeof t === "string" || seen.has(t)) continue;
    seen.add(t);
    const r = typing.rec(t);
    if (r.kind === "param" && names.includes(r.name))
      swap.set(t, to[names.indexOf(r.name) as usize]!);
    for (const u of typing.links(t)) left.push(u);
  }
  return swap;
}

// Whether type parameters standing for those at their places in `to` are bounded otherwise, a
// bound naming its fellows, as `U extends Holder<T>`, read with `swap` standing them for `to`'s.
/** @throws {CompileError} */
function boundsDiffer(
  members: Mut<Members>,
  own: Ref<Type[]>,
  to: Ref<Type[]>,
  swap: Ref<TypeMap<Type, Type>>,
): boolean {
  for (let i: usize = 0; i < own.length; i++) {
    const x = boundOf(members.typingView(), own[i]!);
    const y = boundOf(members.typingView(), to[i]!);
    if (x === undefined || y === undefined) {
      if (x !== y) return true;
      continue;
    }
    const z = members.replaced(x, swap);
    if (
      z !== y &&
      members.typingView().keyId(z) !== members.typingView().keyId(y)
    )
      return true;
  }
  return false;
}

function boundOf(typing: Ref<Typing>, t: Type): Type | undefined {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  return r?.kind === "param" ? r.bound : undefined;
}

// Why a value of `type` doesn't satisfy `trait`, or undefined when it does. Satisfying is
// by shape: a public field or getter of a fitting type for each of the interface's fields,
// and a public method taking exactly its parameter types and returning a fitting type for
// each of its methods. `implements` is never needed.
/** @throws {CompileError} */
export function unsatisfied(
  type: Type,
  trait: InterfaceType,
  members: Mut<Members>,
  at: Span,
): string | undefined {
  // An interface can name itself, as a builder's methods return the builder, so a pair already
  // being checked is taken as satisfied rather than checked again forever.
  const key = `${members.typingView().keyId(type)} ${members.typingView().keyId(trait)}`;
  if (members.assuming().has(key)) return undefined;
  members.assuming().add(key);
  try {
    const why = check(type, trait, members, at);
    const one =
      why === undefined ? "" : declareAs(members.typing(), type, undefined);
    return one === ""
      ? why
      : `it holds one of several types, and '${members.typingView().show(trait)}' takes one${one}`;
  } finally {
    members.assuming().delete(key);
  }
}

// Two parameter types are one when they differ only in a reference's lifetime, which each
// method names for itself, or in how an optional field is spelled.
// A function-typed parameter of a generic method is its implicit type parameter, bounded by the
// function type written, which is what it is compared as.
function implicitBound(typing: Ref<Typing>, t: Type): Type {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  return r?.kind === "param" && typing.kindOf(r.bound) === "function"
    ? r.bound!
    : t;
}

// Whether a type parameter that stands for no type yet is anywhere in `t`, one bounded by values
// among them.
function undecided(typing: Mut<Typing>, t: Type): boolean {
  const outer = typing.openWithin;
  typing.openWithin = true;
  const open = openParam(typing, t, true) !== undefined;
  typing.openWithin = outer;
  return open;
}

// Whether two types are the same, function types compared by their parts.
export function same(typing: Mut<Typing>, a: Type, b: Type): boolean {
  const left = implicitBound(typing, a);
  const right = implicitBound(typing, b);
  const x = typeof left === "string" ? undefined : typing.rec(left);
  const y = typeof right === "string" ? undefined : typing.rec(right);
  // Function types, which each signature makes anew, are the same when their parts are.
  if (x?.kind === "function" && y?.kind === "function") {
    if (x.params.length !== y.params.length) return false;
    for (let i: usize = 0; i < x.params.length; i++)
      if (!same(typing, x.params[i]!, y.params[i as usize]!)) return false;
    return (
      same(typing, x.returns, y.returns) &&
      x.generic?.names.length === y.generic?.names.length
    );
  }
  return plain(typing, left) === plain(typing, right);
}

function plain(typing: Mut<Typing>, t: Type): string {
  const r = typeof t === "string" ? undefined : typing.rec(t);
  const shaped = r?.kind === "ref" ? typing.refType(r.to, r.mutable) : t;
  return typing.shapeKey(shaped);
}

/** @throws {CompileError} */
function check(
  type: Type,
  trait: InterfaceType,
  members: Mut<Members>,
  at: Span,
): string | undefined {
  if (type === trait) return undefined;
  // An array, a Map, a Set, a string or a generator is an `Iterable<T>` for exactly what a loop
  // over it reads; a class is one through its `[Symbol.iterator]` method, checked as any method.
  const iterable = members.typingView().iterableElement(trait);
  const gives =
    iterable === undefined
      ? undefined
      : members.typing().iteratedBy(type, true);
  // A pair is the `readonly [K, V]` a table's entries are written as, whether or not it is readonly.
  if (gives !== undefined && iterable !== undefined) {
    const givesWritable = members.typing().writable(gives);
    const wantsWritable = members.typing().writable(iterable);
    if (members.typing().pointsAs(givesWritable, wantsWritable))
      return undefined;
    const loweredGives = members.typing().lower(gives);
    if (
      members.typing().lower(iterable) === "string" &&
      text(members.typing(), loweredGives)
    )
      return undefined;
    // A parameter's type names one element type, so an interface there needs a type parameter.
    if (
      describes(members, iterable) &&
      returnsFit(members, at, gives, iterable)
    )
      return `it gives '${members.typingView().show(gives)}', only one of the types '${members.typingView().show(iterable)}' describes; a parameter can take them as 'Iterable<T>' with 'T extends ${members.typingView().show(iterable)}'${members.typingView().kindOf(gives) === "generator" ? "" : `, and anywhere can name the one type, as 'Iterable<${members.typingView().show(gives)}>'`}`;
    return `it gives '${members.typingView().show(gives)}', not '${members.typingView().show(iterable)}'`;
  }
  const t =
    typeof type === "string" ? undefined : members.typingView().rec(type);
  // A type parameter has what its bound has.
  if (t?.kind === "param") {
    return t.bound !== undefined
      ? unsatisfied(t.bound, trait, members, at)
      : `type '${t.name}' has no members`;
  }
  // A future is a `Promise<T>` for exactly what it gives, a type parameter's union in an
  // instance being the one it flattens into.
  if (t?.kind === "future") {
    const element = members.typingView().promiseElement(trait);
    if (element === undefined)
      return `a promise has no members, which type '${members.typingView().rec(trait).name}' expects`;
    return members.typing().pointsAs(t.gives, element)
      ? undefined
      : `it gives '${members.typingView().show(t.gives)}', not '${members.typingView().show(element)}'`;
  }
  // A generator is a `Generator<T>` for exactly what it yields, its `next` being its only member.
  if (t?.kind === "generator") {
    const element = members
      .typingView()
      .generatorElement(trait, t.async === true);
    if (element === undefined)
      return `${t.async === true ? "an async" : "a"} generator has only 'next', which type '${members.typingView().rec(trait).name}' doesn't describe`;
    if (t.throws !== undefined)
      return `its 'next' throws '${members.typingView().show(t.throws)}', which '${members.typingView().rec(trait).name}' doesn't`;
    // One taking values may still be advanced without, as `Generator<T>`'s `next()` is.
    const sends = members.typingView().generatorSends(trait);
    if (
      sends !== undefined &&
      (t.sends === undefined || !members.typing().pointsAs(sends, t.sends))
    )
      return `its 'next' takes ${t.sends === undefined ? "nothing" : `'${members.typingView().show(t.sends)}'`}, not '${members.typingView().show(sends)}'`;
    // One sent `void` is resumed with nothing, so it takes only one that allows it.
    if (
      members.typingView().sentVoid(trait) &&
      t.sends !== undefined &&
      !members.typing().hasUndefined(t.sends)
    )
      return `its 'next' takes '${members.typingView().show(t.sends)}', not 'void'`;
    // What the last `next()` gives is part of its result's layout, so it must match exactly.
    const returned = members.typingView().generatorReturns(trait);
    const returnsIt =
      t.returns !== undefined &&
      describes(members, returned) &&
      (t.returns === "never" ||
        boxes(members, t.returns, returned!) ||
        returnsFit(members, at.clone(), t.returns, returned!));
    if (
      !returnsIt &&
      (returned === undefined || t.returns === undefined
        ? returned !== t.returns
        : !members.typing().pointsAs(t.returns, returned))
    )
      return `it returns ${t.returns === undefined ? "nothing" : `'${members.typingView().show(t.returns)}'`}, not ${returned === undefined ? "nothing" : `'${members.typingView().show(returned)}'`}`;
    // One yielding generators, or values an interface describes, yields a type satisfying it.
    if (
      describes(members, element) &&
      returnsFit(members, at.clone(), t.yields, element)
    )
      return undefined;
    return members.typing().pointsAs(t.yields, element)
      ? undefined
      : `it yields '${members.typingView().show(t.yields)}', not '${members.typingView().yieldsVoid(trait) ? "void" : members.typingView().show(element)}'`;
  }
  const c =
    t !== undefined && t.kind === "class"
      ? members.classIdOf(type as ClassType)
      : undefined;
  const wanted = members.typingView().rec(trait);
  for (const f of wanted.fields) {
    const own =
      typeof type === "string"
        ? undefined
        : members.typingView().field(type, f.name);
    const arenas = members.arenas();
    const getter =
      own === undefined && c !== undefined
        ? accessorId(arenas, arenas.classOf(c), "getters", f.name)
        : undefined;
    const setter =
      getter !== undefined && f.readonly !== true
        ? accessorId(arenas, arenas.classOf(c!), "setters", f.name)
        : undefined;
    if (
      getter !== undefined &&
      members.arenas().bodyOf(getter).access === "public"
    ) {
      if (
        members.arenas().bodyOf(getter).throws !== undefined ||
        (setter !== undefined &&
          members.arenas().bodyOf(setter).throws !== undefined)
      )
        return `property '${f.name}' has an accessor that can throw, and a property of '${members.typingView().show(trait)}' can't declare errors`;
      const gets = members.returnOf(getter, { start: at.start, end: at.end });
      if (!members.typing().fits(gets, f.type))
        return `types of property '${f.name}' are incompatible`;
      if (setter === undefined) continue;
      // What is written there may be anything the interface's type allows. A type parameter
      // standing for no type yet is left to each instance.
      const written = members.paramTypesOf(setter)[0]!;
      const declared = implicitBound(members.typingView(), written);
      if (
        !undecided(members.typing(), declared) &&
        !undecided(members.typing(), f.type) &&
        !members.typing().fits(f.type, declared)
      ) {
        const takes = members.typing().lowerKeepingBrands(declared, true);
        const given = members.typing().lowerKeepingBrands(f.type, true);
        return `the setter of '${f.name}' takes only '${members.typingView().show(takes)}', where '${members.typingView().show(trait)}' may be given any '${members.typingView().show(given)}'; let the setter take that, or make '${f.name}' readonly in '${members.typingView().show(trait)}'`;
      }
      continue;
    }
    if (own === undefined || (own.access ?? "public") !== "public") {
      if (
        own === undefined &&
        f.optional !== undefined &&
        getter === undefined &&
        t !== undefined &&
        ((t.kind === "object" && !members.typingView().isTuple(type)) ||
          t.kind === "class")
      ) {
        const arenasAfter = members.arenas();
        if (
          c === undefined ||
          (methodFor(arenasAfter, c, f.name) === undefined &&
            accessorId(arenasAfter, arenasAfter.classOf(c), "setters", f.name) ===
              undefined)
        )
          continue;
      }
      return missing(
        members.typing(),
        type,
        trait,
        "expr.missingProperty",
        f.name,
      );
    }
    if (!members.typing().fits(own.type, f.type))
      return `types of property '${f.name}' are incompatible`;
  }
  for (const m of wanted.methods) {
    const found =
      t?.kind === "interface"
        ? t.methods.find((x) => x.name === m.name)
        : undefined;
    if (found !== undefined) {
      if (found.omittable === true && m.omittable !== true)
        return `method '${m.name}' is optional in type '${members.typingView().show(type)}' but required in type '${members.typingView().rec(trait).name}'`;
      // Generic methods are compared with their type parameters standing for each other.
      let swap = new TypeMap<Type, Type>();
      if (m.generic !== undefined || found.generic !== undefined) {
        if (found.generic?.names.length !== m.generic?.names.length)
          return `types of method '${m.name}' are incompatible`;
        let parts: Type[] = [
          ...found.params,
          found.returns,
          ...found.generic!.own,
        ];
        if (found.throws !== undefined) parts.push(found.throws);
        swap = byName(
          members.typing(),
          parts,
          found.generic!.names,
          m.generic!.own,
        );
        if (boundsDiffer(members, found.generic!.own, m.generic!.own, swap))
          return `types of method '${m.name}' are incompatible: their type parameters' bounds differ`;
      }
      const params = found.params.map((p) => members.replaced(p, swap));
      const thrown =
        found.throws !== undefined
          ? members.replaced(found.throws, swap)
          : undefined;
      let fit =
        params.length === m.params.length &&
        !params.some(
          (p, i) => !same(members.typing(), p, m.params[i as usize]!),
        );
      if (fit) {
        const returns = members.replaced(found.returns, swap);
        fit = returnsFit(
          members,
          { start: at.start, end: at.end },
          returns,
          m.returns,
        );
      }
      if (
        fit &&
        thrown !== undefined &&
        (m.throws === undefined || !members.typing().fits(thrown, m.throws))
      )
        fit = false;
      if (!fit) return `types of method '${m.name}' are incompatible`;
      continue;
    }
    const arenas = members.arenas();
    const method = c !== undefined ? methodFor(arenas, c, m.name) : undefined;
    const access =
      method !== undefined ? members.arenas().bodyOf(method).access : undefined;
    // An optional method may be left out, but not stood in for by a field.
    if (
      method === undefined &&
      m.omittable === true &&
      (typeof type === "string" ||
        members.typingView().field(type, m.name) === undefined)
    )
      continue;
    if (m.omittable === true && method === undefined)
      return `property '${m.name}' of type '${members.typingView().show(type)}' is a field, where '${members.typingView().rec(trait).name}' declares an optional method`;
    if (m.omittable === true && access !== "public")
      return `method '${m.name}' is ${access === undefined ? "public" : access} in type '${members.typingView().show(type)}', where '${members.typingView().rec(trait).name}' declares it public`;
    // An object's fields hold values, and a callable held in one isn't a method yet.
    if (t?.kind === "object")
      return missing(
        members.typing(),
        type,
        trait,
        "interfaces.missingMethodObject",
        m.name,
      );
    if (method === undefined || access !== "public")
      return missing(
        members.typing(),
        type,
        trait,
        m.name.includes(" overload ")
          ? "interfaces.missingOverload"
          : "interfaces.missingMethod",
        m.name,
      );
    if (members.throwsOf(method) !== undefined && m.throws === undefined)
      return `method '${m.name}' can throw, and an interface's methods can't declare errors yet`;
    // A generic method stands in for one with as many type parameters, compared with them
    // standing for the interface's.
    let swap = new TypeMap<Type, Type>();
    const written = members
      .paramTypesOf(method)
      .map((p) => implicitBound(members.typing(), p));
    const given = members.returnOf(method, { start: at.start, end: at.end });
    const thrown = members.throwsOf(method);
    if (m.generic !== undefined) {
      const own = ownTypeParams(members.arenas().bodyOf(method));
      if (own.length !== m.generic.names.length)
        return `method '${m.name}' must be generic with ${m.generic.names.length} type parameter${m.generic.names.length === 1 ? "" : "s"}, as '${members.typingView().rec(trait).name}' declares it`;
      const placeholders = members.typeParamsOf(method);
      let parts: Type[] = [...written, given, ...placeholders];
      if (thrown !== undefined) parts.push(thrown);
      swap = byName(members.typing(), parts, own, m.generic.own);
      if (boundsDiffer(members, placeholders, m.generic.own, swap))
        return `types of method '${m.name}' are incompatible: its type parameters' bounds differ from '${members.typingView().rec(trait).name}''s`;
    }
    const params = written.map((p) => members.replaced(p, swap));
    const result = members.replaced(given, swap);
    const error =
      thrown !== undefined ? members.replaced(thrown, swap) : undefined;
    if (
      params.length !== m.params.length ||
      params.some(
        (p, i) => !same(members.typing(), p, m.params[i as usize]!),
      ) ||
      !returnsFit(
        members,
        { start: at.start, end: at.end },
        result,
        m.returns,
      ) ||
      (error !== undefined &&
        (m.throws === undefined || !members.typing().fits(error, m.throws)))
    ) {
      return `types of method '${m.name}' are incompatible`;
    }
    // An interface method's reference borrows from its receiver, so one borrowing from a
    // parameter instead can't stand in for it.
    const r =
      typeof result === "string" ? undefined : members.typingView().rec(result);
    if (r !== undefined && r.kind === "ref" && r.life !== undefined) {
      return `method '${m.name}' returns a reference tied to lifetime '${r.life}' of a parameter, where '${members.typingView().rec(trait).name}' borrows from 'this'`;
    }
  }
  return wanted.statics !== undefined
    ? staticsUnsatisfied(type, trait, c, members, at)
    : undefined;
}

// Why `type` lacks a static method `trait` declares, or undefined when it has each: a class's
// public static method taking exactly its parameter types and returning a fitting type, `this`
// in the interface's signature standing for the class. An interface has those it declares.
/** @throws {CompileError} */
function staticsUnsatisfied(
  type: Type,
  trait: InterfaceType,
  c: ClassId | undefined,
  members: Mut<Members>,
  at: Span,
): string | undefined {
  const wanted = members.typingView().rec(trait);
  const t =
    typeof type === "string" ? undefined : members.typingView().rec(type);
  let swap = new TypeMap<Type, Type>();
  swap.set(wanted.self!, type);
  for (const m of wanted.statics!) {
    const params = m.params.map((p) => members.replaced(p, swap));
    const returns = members.replaced(m.returns, swap);
    const throws =
      m.throws !== undefined ? members.replaced(m.throws, swap) : undefined;
    if (t?.kind === "interface") {
      const found =
        t.statics === undefined
          ? undefined
          : t.statics.find((x) => x.name === m.name);
      if (found === undefined)
        return missing(
          members.typing(),
          type,
          trait,
          "interfaces.missingStaticMethod",
          m.name,
        );
      let own = new TypeMap<Type, Type>();
      own.set(t.self!, type);
      const given = found.params.map((p) => members.replaced(p, own));
      const gives = members.replaced(found.returns, own);
      const thrown =
        found.throws !== undefined
          ? members.replaced(found.throws, own)
          : undefined;
      if (
        given.length !== params.length ||
        given.some((p, i) => !same(members.typing(), p, params[i as usize]!)) ||
        !returnsFit(
          members,
          { start: at.start, end: at.end },
          gives,
          returns,
        ) ||
        (thrown !== undefined &&
          (throws === undefined || !members.typing().fits(thrown, throws)))
      )
        return `types of static method '${m.name}' are incompatible`;
      continue;
    }
    if (c === undefined)
      return missing(
        members.typing(),
        type,
        trait,
        "interfaces.missingStaticNotClass",
        m.name,
      );
    const arenas = members.arenas();
    const method = inheritedId(arenas, arenas.classOf(c), "statics", m.name);
    if (
      method === undefined ||
      members.arenas().bodyOf(method).access !== "public"
    )
      return missing(
        members.typing(),
        type,
        trait,
        "interfaces.missingStaticMethod",
        m.name,
      );
    if (ownTypeParams(members.arenas().bodyOf(method)).length > 0)
      return `static method '${m.name}' is generic, where '${wanted.name}' declares it with no type parameters`;
    const written = members.paramTypesOf(method);
    const returned = members.returnOf(method, { start: at.start, end: at.end });
    // std's FromRequest is made per request inside a route's async wrapper, which awaits it and
    // answers what it throws, so its fromRequest may be async and may throw anything.
    const lenient = wanted.name === "FromRequest";
    const given = lenient ? settled(members, returned) : returned;
    const thrown = lenient ? undefined : members.throwsOf(method);
    if (
      written.length !== params.length ||
      written.some((p, i) => !same(members.typing(), p, params[i as usize]!)) ||
      !returnsFit(members, { start: at.start, end: at.end }, given, returns) ||
      (thrown !== undefined &&
        (throws === undefined || !members.typing().fits(thrown, throws)))
    ) {
      return `types of static method '${m.name}' are incompatible`;
    }
  }
  return undefined;
}
// What a value gives once awaited: a future's or a Promise's element, or the value itself.
function settled(members: Mut<Members>, t: Type): Type {
  const r = typeof t === "string" ? undefined : members.typingView().rec(t);
  if (r !== undefined && r.kind === "future") return r.gives;
  return members.typing().promiseElement(t) ?? t;
}

function describes(members: Ref<Members>, t: Type | undefined): boolean {
  return t !== undefined && members.typingView().kindOf(t) === "interface";
}

// Whether a type is the `Dyn` of an interface, whose members it has.
function boxes(members: Ref<Members>, t: Type, of: Type): boolean {
  const r = members.typingView().recOf(t);
  return r?.kind === "dyn" && r.of === of;
}

// A return type fits an interface method's when it fits, or, for an interface, satisfies it.
/** @throws {CompileError} */
function returnsFit(
  members: Mut<Members>,
  at: Span,
  actual: Type,
  expected: Type,
): boolean {
  const r =
    typeof expected === "string"
      ? undefined
      : members.typingView().rec(expected);
  return r?.kind === "interface"
    ? unsatisfied(actual, expected as InterfaceType, members, at) === undefined
    : members.typing().resultFits(actual, expected);
}

// The method of class `c` an interface's `name` stands for. A class declaring a method again hides
// its base's overload signatures of it, which would run the base's.
function methodFor(
  arenas: Ref<Arenas>,
  c: ClassId,
  name: string,
): BodyId | undefined {
  const found = inheritedId(arenas, arenas.classOf(c), "methods", name);
  const at = name.indexOf(" overload ");
  if (found === undefined || at < 0) return found;
  const runs = inheritedId(
    arenas,
    arenas.classOf(c),
    "methods",
    name.slice(0, at),
  );
  return runs !== undefined &&
    writtenIn(arenas, runs) === writtenIn(arenas, found)
    ? found
    : undefined;
}

// The class a method is written in, a copy of it in a subclass included.
const writtenIn = (arenas: Ref<Arenas>, id: BodyId): ClassType | undefined =>
  arenas.bodyOf(arenas.bodyOf(id).copyOf ?? id).owner;

// The catalog's message `key`: the member `name` of `trait` is missing in `type`.
// An overload, named `<name> overload <n>`, is named as written with its place.
function missing(
  typing: Mut<Typing>,
  type: Type,
  trait: InterfaceType,
  key: string,
  name: string,
): string {
  const at = name.indexOf(" overload ");
  if (at >= 0)
    return message(key, [
      name.slice(0, at),
      typing.show(type),
      typing.rec(trait).name,
      name.slice(at + 10),
    ]);
  return message(key, [name, typing.show(type), typing.rec(trait).name]);
}

// A function's own type parameters' names, its lifetimes left out.
function ownTypeParams(f: Ref<Body>): string[] {
  let own: string[] = [];
  if (f.typeParams !== undefined)
    for (const p of f.typeParams) if (!isLifetime(p)) own.push(p.name);
  return own;
}

// String literals, or a union of them, give strings, as a `let` of one widens.
function text(typing: Mut<Typing>, t: Type): boolean {
  const r = typing.recOf(t);
  if (r?.kind !== "union") return typing.widenLet(t) === "string";
  for (const m of r.members) if (typing.widenLet(m) !== "string") return false;
  return true;
}

// A field a class still needs to satisfy an interface. `hasSetter` is true when the class already
// defines a setter for the property (so a getter should be generated rather than a field).
export type MissingField = {
  field: Field;
  hasSetter: boolean;
};

// All fields, methods and static methods a class still lacks for an interface, using the same
// satisfaction rules as `unsatisfied`.
export type MissingMembers = {
  fields: MissingField[];
  methods: Method[];
  statics: Method[];
};

function cloneMissingMethod(
  m: Ref<Method>,
  params: Type[],
  returns: Type,
  throws: Type | undefined,
): Method {
  let out = copyMethod(m);
  out.params = params;
  out.returns = returns;
  out.throws = throws;
  return out;
}

// Collects every field, instance method and static method that class `type` does not yet declare
// for `trait`, with `this` in static signatures substituted to `type`.
/** @throws {CompileError} */
export function missingMembers(
  type: ClassType,
  trait: InterfaceType,
  members: Mut<Members>,
): MissingMembers {
  const c = members.classIdOf(type);
  const wanted = members.typingView().rec(trait);
  let fields: MissingField[] = [];
  let methods: Method[] = [];
  let statics: Method[] = [];

  for (const f of wanted.fields) {
    const own = members.typingView().field(type, f.name);
    const arenas = members.arenas();
    const getter =
      own === undefined
        ? accessorId(arenas, arenas.classOf(c), "getters", f.name)
        : undefined;
    const hasSetter =
      accessorId(arenas, arenas.classOf(c), "setters", f.name) !== undefined;
    if (own !== undefined || getter !== undefined) continue;
    const hasMethod = methodFor(arenas, c, f.name) !== undefined;
    if (hasMethod) continue;
    if (f.optional !== undefined && !hasSetter) continue;
    fields.push({ field: copyField(f), hasSetter });
  }

  for (const m of wanted.methods) {
    if (m.omittable === true || m.name.includes(" overload ")) continue;
    const hasField = members.typingView().field(type, m.name) !== undefined;
    const arenas = members.arenas();
    if (methodFor(arenas, c, m.name) !== undefined) continue;
    if (
      hasField ||
      accessorId(arenas, arenas.classOf(c), "getters", m.name) !== undefined ||
      accessorId(arenas, arenas.classOf(c), "setters", m.name) !== undefined
    )
      continue;
    methods.push(cloneMissingMethod(m, [...m.params], m.returns, m.throws));
  }

  if (wanted.statics !== undefined && wanted.self !== undefined) {
    let swap = new TypeMap<Type, Type>();
    swap.set(wanted.self!, type);
    for (const m of wanted.statics!) {
      const arenas = members.arenas();
      if (inheritedId(arenas, arenas.classOf(c), "statics", m.name) !== undefined)
        continue;
      const params = m.params.map((p) => members.replaced(p, swap));
      const returns = members.replaced(m.returns, swap);
      const throws =
        m.throws !== undefined ? members.replaced(m.throws, swap) : undefined;
      statics.push(cloneMissingMethod(m, params, returns, throws));
    }
  }

  return { fields, methods, statics };
}
