import { catalogued, CompileError } from "./diag.fsh";
import type { Span } from "./parser.fsh";
import {
  TypeSet,
  isNumeric,
  type ClassType,
  type Field,
  type Hole,
  type ObjectType,
  type ParamType,
  type Type,
  type Typing,
  type VariantType,
  isFloat,
  isInteger,
  type MapType,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";

// The type parameter `t` is, or with `deep` the first anywhere in it, standing for no type yet.
export function openParam(
  typing: Ref<Typing>,
  t: Type,
  deep: boolean,
): ParamType | undefined {
  let seen = new TypeSet<Type>();
  return openParamIn(typing, t, deep, seen);
}

function openParamIn(
  typing: Ref<Typing>,
  t: Type,
  deep: boolean,
  seen: Mut<TypeSet<Type>>,
): ParamType | undefined {
  // A type holding itself is looked into once.
  if (typeof t === "string" || seen.has(t)) return undefined;
  seen.add(t);
  const r = typing.recRef(t);
  if (r.kind === "param")
    return r.concrete !== undefined && !(r.within === true && typing.openWithin)
      ? openParamIn(typing, r.concrete, deep, seen)
      : (t as ParamType);
  if (!deep) return undefined;
  for (const part of partsOf(typing, t)) {
    const open = openParamIn(typing, part, deep, seen);
    if (open !== undefined) return open;
  }
  return undefined;
}

// The types a type is made of, looked into for a type parameter.
function partsOf(typing: Ref<Typing>, t: Exclude<Type, string>): Type[] {
  const promised = typing.promiseElement(t);
  if (promised !== undefined) return [promised];
  const r = typing.rec(t);
  let parts: Type[] = [];
  if (r.kind === "union") for (const m of r.members) parts.push(m);
  else if (r.kind === "array") parts.push(r.element);
  else if (r.kind === "ref") parts.push(r.to);
  else if (r.kind === "object") for (const f of r.fields) parts.push(f.type);
  else if (r.kind === "class") {
    if (r.generic !== undefined) for (const a of r.generic.args) parts.push(a);
  } else if (r.kind === "function" || r.kind === "closure") {
    for (const p of r.params) parts.push(p);
    parts.push(r.returns);
  }
  return parts;
}

// A type function can't look inside a type parameter: the type it stands for is known only per
// instance. While a generic alias is checked before any use, the parameter stands in for the
// result, so the rest of the alias is still checked; generic function code is refused.
/** @throws {CompileError} */
export function standIn(
  typing: Ref<Typing>,
  types: Ref<Type[]>,
  what: string,
  at: Ref<Span>,
  deep: boolean,
  deferring: boolean,
): Type | undefined {
  for (const t of types) {
    const open = openParam(typing, t, deep);
    if (open === undefined) continue;
    if (deferring) return open;
    throw catalogued(
      "E0114",
      "typefns.typeParamNotYet",
      [what, typing.rec(open).name],
      at.start,
      at.end,
    );
  }
  return undefined;
}

// Whether `e` is a type function `standIn` refused over a type parameter, as `keyof T` or `T[K]`,
// which a generic definition can't compute but each instance, its type arguments known, can.
export function perInstance(e: Ref<CompileError>): boolean {
  return e.key === "typefns.typeParamNotYet";
}

// The type the checker stands in for a `keyof` or `T[K]` known only per instance, where a caller
// inferring its callee's type arguments reads one.
export const PER_INSTANCE = "per instance";

export function perInstanceStandIn(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  return r.kind === "param" && r.name === PER_INSTANCE;
}

// What the type-level functions ask of the code using them: whether a class's fields are known,
// laying it out when first asked; whether a generic alias is being checked before any use; and
// whether a type fits another, an interface by shape, as `extends` asks.
export interface TypeFunctionsHost {
  typingOf(this: Mut<this>): Mut<Typing>;
  /** @throws {CompileError} */
  fieldsKnown(this: Mut<this>, c: ClassType): boolean;
  isDeferring(): boolean;
  /** @throws {CompileError} */
  conforms(this: Mut<this>, from: Type, to: Type, at: Ref<Span>): boolean;
}

// The utility types by name: how many type arguments each takes, an example, which arguments it
// reads inside, and whether it compares them by fitting, which a type parameter anywhere in them
// would decide wrongly.
export const UTILITIES = new Map<string, [usize, string, usize[], boolean]>([
  ["Partial", [1, "Partial<User>", [0], false]],
  ["Required", [1, "Required<User>", [0], false]],
  ["Readonly", [1, "Readonly<User>", [0], false]],
  ["Pick", [2, 'Pick<User, "id">', [0, 1], false]],
  ["Omit", [2, 'Omit<User, "id">', [0, 1], false]],
  ["Record", [2, 'Record<"a" | "b", i64>', [0], false]],
  ["Exclude", [2, 'Exclude<"a" | "b", "a">', [0, 1], true]],
  ["Extract", [2, 'Extract<"a" | "b", "a">', [0, 1], true]],
  ["NonNullable", [1, "NonNullable<string | null>", [0], false]],
  ["ReturnType", [1, "ReturnType<typeof f>", [0], false]],
  ["Parameters", [1, "Parameters<typeof f>", [0], false]],
  [
    "ConstructorParameters",
    [1, "ConstructorParameters<typeof Point>", [0], false],
  ],
  ["InstanceType", [1, "InstanceType<typeof Point>", [0], false]],
  ["Awaited", [1, "Awaited<Promise<i64>>", [0], false]],
  ["Uppercase", [1, 'Uppercase<"a">', [0], false]],
  ["Lowercase", [1, 'Lowercase<"A">', [0], false]],
  ["Capitalize", [1, 'Capitalize<"a">', [0], false]],
  ["Uncapitalize", [1, 'Uncapitalize<"A">', [0], false]],
  ["Equal", [2, "Equal<A, B>", [0, 1], true]],
]);

type Spelled = { quasis: string[]; holes: Hole[] };

// TypeScript's type-level functions, computed while compiling into ordinary types: `keyof`,
// indexed access, and the utility types. A class's fields are known once it is laid out.
export class TypeFunctions<H extends TypeFunctionsHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  typing(this: Mut<this>): Mut<Typing> {
    return this.host.typingOf();
  }

  private recOf(this: Mut<this>, t: Type) {
    return typeof t === "string" ? undefined : this.typing().rec(t);
  }
  private kindOf(this: Mut<this>, t: Type | undefined) {
    return this.typing().kindOf(t);
  }

  // What a type parameter that has been given a type stands for.
  private concreteOf(this: Mut<this>, t: Type): Type | undefined {
    const r = this.recOf(t);
    return r !== undefined && r.kind === "param" ? r.concrete : undefined;
  }

  // t, or the type a type parameter given one stands for.
  private settled(this: Mut<this>, t: Type): Type {
    const concrete = this.concreteOf(t);
    return concrete === undefined ? t : this.settled(concrete);
  }

  // The fields a type-level function reads: an object type's, or a class's public fields, which
  // are its data (a class's methods aren't values in Fish).
  /** @throws {CompileError} */
  fieldsOf(this: Mut<this>, t: Type, what: string, at: Ref<Span>): Field[] {
    const r = this.recOf(t);
    if (r !== undefined && r.kind === "object") {
      let out: Field[] = [];
      for (const f of r.fields) out.push(copyField(f));
      return out;
    }
    if (r !== undefined && r.kind === "class") {
      const name = r.name;
      if (!this.host.fieldsKnown(t as ClassType))
        throw catalogued(
          "E0114",
          "typefns.fieldsPending",
          [what, name],
          at.start,
          at.end,
        );
      let out: Field[] = [];
      for (const f of this.typing().allFields(t as ClassType)) {
        if (f.access !== undefined && f.access !== "public") continue;
        let kept: Field = { name: f.name, type: f.type };
        if (f.readonly === true) kept.readonly = true;
        if (f.optional !== undefined) kept.optional = f.optional;
        out.push(kept);
      }
      return out;
    }
    const concrete = this.concreteOf(t);
    if (concrete !== undefined) return this.fieldsOf(concrete, what, at);
    if (r !== undefined && r.kind === "interface") {
      throw catalogued(
        "E0114",
        "typefns.interfaceNotObject",
        [what, this.typing().show(t)],
        at.start,
        at.end,
      );
    }
    throw catalogued(
      "E0114",
      "typefns.notObject",
      [what, this.typing().show(t)],
      at.start,
      at.end,
    );
  }

  // The keys a type names: a string literal, or a union of them. Members of a union that share a
  // value, as two enums' may, name one key.
  /** @throws {CompileError} */
  keysOf(this: Mut<this>, k: Type, what: string, at: Ref<Span>): string[] {
    const concrete = this.concreteOf(k);
    if (concrete !== undefined) return this.keysOf(concrete, what, at);
    let keys: string[] = [];
    let all = true;
    for (const m of this.membersOf(k)) {
      const r = this.recOf(m);
      if (
        r !== undefined &&
        r.kind === "literal" &&
        typeof r.value === "string"
      ) {
        if (!keys.includes(r.value)) keys.push(r.value);
      } else all = false;
    }
    if (all) return keys;
    throw catalogued(
      "E0114",
      "typefns.keysNotLiterals",
      [what, this.typing().show(k)],
      at.start,
      at.end,
    );
  }

  // `keyof T`: the union of T's field names.
  /** @throws {CompileError} */
  keyofType(this: Mut<this>, t: Type, at: Ref<Span>): Type {
    const held = standIn(
      this.typing(),
      [t],
      "'keyof'",
      at,
      false,
      this.host.isDeferring(),
    );
    if (held !== undefined) return held;
    const concrete = this.concreteOf(t);
    if (concrete !== undefined) return this.keyofType(concrete, at);
    // A dictionary's keys are known only when the program runs, so they are any string.
    const r = this.recOf(t);
    if (r !== undefined && r.kind === "map" && r.dict === true) return "string";
    const fields = this.fieldsOf(t, "'keyof'", at);
    if (fields.length === 0)
      throw catalogued(
        "E0114",
        "typefns.keyofNoFields",
        [this.typing().show(t)],
        at.start,
        at.end,
      );
    let keys: Type[] = [];
    for (const f of fields) keys.push(this.typing().literalType(f.name));
    return this.typing().unionType(keys);
  }

  // `T[K]`: the type of the field K names, or the union of those a union of keys names; an array's
  // `T[number]` is its element type.
  /** @throws {CompileError} */
  indexedType(
    this: Mut<this>,
    t: Type,
    k: Type,
    at: Ref<Span>,
    keyAt: Ref<Span>,
  ): Type {
    const held = standIn(
      this.typing(),
      [t, k],
      "an indexed access type",
      at,
      false,
      this.host.isDeferring(),
    );
    if (held !== undefined) return held;
    const concrete = this.concreteOf(t);
    if (concrete !== undefined) return this.indexedType(concrete, k, at, keyAt);
    const concreteKey = this.concreteOf(k);
    if (concreteKey !== undefined)
      return this.indexedType(t, concreteKey, at, keyAt);
    const r = this.recOf(t);
    if (r !== undefined && r.kind === "array") {
      if (isNumeric(k)) return r.element;
      throw catalogued(
        "E0114",
        "typefns.arrayIndex",
        [this.typing().show(r.element)],
        keyAt.start,
        keyAt.end,
      );
    }
    if (r !== undefined && r.kind === "fixed") {
      if (isNumeric(k)) return r.element;
      throw catalogued(
        "E0114",
        "typefns.fixedArrayIndex",
        [this.typing().show(r.element)],
        keyAt.start,
        keyAt.end,
      );
    }
    // A dictionary gives its value type for any string key, a literal one included.
    if (r !== undefined && r.kind === "map" && r.dict === true) {
      let named = true;
      for (const m of this.membersOf(k)) {
        const mr = this.recOf(m);
        if (
          m !== "string" &&
          (mr === undefined ||
            mr.kind !== "literal" ||
            typeof mr.value !== "string")
        )
          named = false;
      }
      if (named) return r.value;
      throw catalogued(
        "E0114",
        "typefns.dictionaryIndex",
        [this.typing().show(r.value)],
        keyAt.start,
        keyAt.end,
      );
    }
    // A tuple's `T[number]` is the union of its elements, and `T[0]` its first.
    if (r !== undefined && r.kind === "object" && r.tuple === true) {
      const rest = r.rest;
      if (isNumeric(k)) {
        let all = this.typing().elementsOf(t as ObjectType);
        if (rest !== undefined) all.push(rest);
        for (const u of this.typing().tailOf(t as ObjectType)) all.push(u);
        return this.typing().unionType(all);
      }
      const kr = this.recOf(k);
      if (kr !== undefined && kr.kind === "literal" && kr.value === "length")
        return this.typing().tupleLength(t as ObjectType);
      let positions: bigint[] = [];
      let all = true;
      for (const m of this.membersOf(k)) {
        const mr = this.recOf(m);
        if (
          mr !== undefined &&
          mr.kind === "literal" &&
          typeof mr.value === "bigint"
        )
          positions.push(mr.value);
        else all = false;
      }
      if (all) {
        const count = BigInt(this.typing().elementsOf(t as ObjectType).length);
        let types: Type[] = [];
        // A position past the fixed elements of a tuple with a rest element is the rest's type.
        for (const p of positions) {
          if (rest !== undefined && p >= count) {
            types.push(rest);
            for (const u of this.typing().tailOf(t as ObjectType))
              types.push(u);
          } else
            types.push(this.fieldType(t, p.toString(), at, keyAt, undefined));
        }
        return this.typing().unionType(types);
      }
    }
    const names = this.keysOf(k, "an indexed access type", keyAt);
    // As in TypeScript, a union gives the union of each member's field, which every member must have.
    if (r !== undefined && r.kind === "union") {
      let types: Type[] = [];
      for (const m of this.membersOf(t)) {
        const mr = this.recOf(m);
        const kind = mr !== undefined ? mr.kind : undefined;
        if (kind !== "object" && kind !== "class" && kind !== "param") {
          throw catalogued(
            "E0114",
            "typefns.unionIndexMember",
            [this.typing().show(t), this.typing().show(m)],
            at.start,
            at.end,
          );
        }
        for (const name of names)
          types.push(this.fieldType(m, name, at, keyAt, t));
      }
      return this.typing().unionType(types);
    }
    let types: Type[] = [];
    for (const name of names)
      types.push(this.fieldType(t, name, at, keyAt, undefined));
    return this.typing().unionType(types);
  }

  // The type of the field `name` of t, which is a member of the union `whole` if given.
  /** @throws {CompileError} */
  private fieldType(
    this: Mut<this>,
    t: Type,
    name: string,
    at: Ref<Span>,
    keyAt: Ref<Span>,
    whole: Type | undefined,
  ): Type {
    let found: Type | undefined = undefined;
    for (const f of this.fieldsOf(t, "an indexed access type", at))
      if (found === undefined && f.name === name) found = f.type;
    if (found === undefined)
      throw whole === undefined
        ? catalogued(
            "E0114",
            "typefns.notField",
            [name, this.typing().show(t)],
            keyAt.start,
            keyAt.end,
          )
        : catalogued(
            "E0114",
            "typefns.notFieldOfMember",
            [name, this.typing().show(t), this.typing().show(whole)],
            keyAt.start,
            keyAt.end,
          );
    return found;
  }

  // The utility type `name` applied to its type arguments, the span of the whole use and of each
  // argument, after the arguments it reads are checked for type parameters.
  /** @throws {CompileError} */
  utility(
    this: Mut<this>,
    name: string,
    args: Ref<Type[]>,
    at: Ref<Span>,
    argAt: Ref<Span[]>,
  ): Type {
    const entry = UTILITIES.get(name)!;
    let read: Type[] = [];
    for (const i of entry[2]) read.push(args[i]!);
    const held = standIn(
      this.typing(),
      read,
      `'${name}'`,
      at,
      entry[3],
      this.host.isDeferring(),
    );
    return held !== undefined ? held : this.applyUtility(name, args, at, argAt);
  }

  /** @throws {CompileError} */
  private applyUtility(
    this: Mut<this>,
    name: string,
    args: Ref<Type[]>,
    at: Ref<Span>,
    argAt: Ref<Span[]>,
  ): Type {
    const first = args[0]!;
    switch (name) {
      case "Partial":
        return this.partialType(first, at);
      case "Required":
        return this.requiredType(first, at);
      case "Readonly":
        return this.readonlyType(first, at);
      case "Pick":
        return this.pickType(first, args[1]!, at, argAt[1]!);
      case "Omit":
        return this.omitType(first, args[1]!, at, argAt[1]!);
      case "Record":
        return this.recordType(first, args[1]!, at, argAt[0]!);
      case "Exclude":
        return this.excludeType(first, args[1]!, at);
      case "Extract":
        return this.extractType(first, args[1]!, at);
      case "NonNullable":
        return this.nonNullableType(first);
      case "ReturnType":
        return this.returnType(first, at);
      case "Parameters":
        return this.parametersType(first, at);
      case "ConstructorParameters":
        throw catalogued(
          "E0114",
          "typefns.constructorParametersClass",
          [this.typing().show(first)],
          at.start,
          at.end,
        );
      case "InstanceType":
        return this.instanceType(first, at);
      case "Awaited":
        return this.awaitedType(first);
      case "Equal": {
        const same = this.settled(first) === this.settled(args[1]!);
        return this.typing().literalType(same);
      }
      default:
        return this.intrinsic(name, first, at);
    }
  }

  // `Record<K, V>`: an object type with a field of type V for each key K names, or a dictionary
  // when K is `string`.
  /** @throws {CompileError} */
  private recordType(
    this: Mut<this>,
    k: Type,
    v: Type,
    at: Ref<Span>,
    keyAt: Ref<Span>,
  ): Type {
    const concrete = this.concreteOf(k);
    if (concrete !== undefined) return this.recordType(concrete, v, at, keyAt);
    if (k === "string")
      return collection(this.typing(), "string", v, false, at, true);
    let fields: Field[] = [];
    for (const name of this.keysOf(k, "'Record'", keyAt))
      fields.push({ name, type: v });
    return this.typing().objectType(fields, true);
  }

  // The tuple t is, or a type parameter given one; a regex match's tuple, with fields beside its
  // elements, maps as an object.
  private tupleOf(this: Mut<this>, t: Type): ObjectType | undefined {
    const concrete = this.concreteOf(t);
    if (concrete !== undefined) return this.tupleOf(concrete);
    const r = this.recOf(t);
    return r !== undefined &&
      r.kind === "object" &&
      r.tuple === true &&
      r.match !== true
      ? (t as ObjectType)
      : undefined;
  }

  // `Partial<T>`: every field optional. A tuple's elements become optional ones, each holding the
  // empty value, as `Partial<[A, B]>` is `[A?, B?]`.
  /** @throws {CompileError} */
  private partialType(this: Mut<this>, t: Type, at: Ref<Span>): Type {
    const tuple = this.tupleOf(t);
    if (tuple !== undefined) {
      const { rest } = this.typing().rec(tuple);
      const elements = this.typing().elementsOf(tuple);
      if (
        rest !== undefined &&
        (elements.length > 0 || this.typing().tailOf(tuple).length > 0)
      )
        throw catalogued(
          "E0114",
          "typefns.partialTupleRest",
          [this.typing().show(t)],
          at.start,
          at.end,
        );
      let optional: Type[] = [];
      for (const e of elements)
        optional.push(this.typing().unionType([e, "null"]));
      const many =
        rest === undefined
          ? undefined
          : this.typing().unionType([rest, "null"]);
      const readonly = this.typing().readonlyTuple(tuple);
      return this.typing().tupleType(optional, 0, many, readonly);
    }
    let fields: Field[] = [];
    for (const f of this.fieldsOf(t, "'Partial'", at)) {
      if (f.optional !== undefined) {
        fields.push(copyField(f));
        continue;
      }
      let made = this.typing().optionalField(f.name, f.type);
      if (f.access !== undefined) made.access = f.access;
      if (f.readonly !== undefined) made.readonly = f.readonly;
      fields.push(made);
    }
    const ordered = this.typing().inDeclaredOrder(t, fields);
    return this.typing().objectType(ordered, true);
  }

  // `Required<T>`: no field optional, each without the empty value `?` added to it. A tuple's
  // optional elements become required ones, without the empty value.
  /** @throws {CompileError} */
  private requiredType(this: Mut<this>, t: Type, at: Ref<Span>): Type {
    const tuple = this.tupleOf(t);
    if (tuple !== undefined) {
      const { required, rest } = this.typing().rec(tuple);
      let elements = this.typing().elementsOf(tuple);
      if (required !== undefined)
        for (let k: usize = required; k < elements.length; k++)
          elements[k] = this.typing().withoutNull(elements[k]!);
      const count = elements.length;
      const readonly = this.typing().readonlyTuple(tuple);
      const tail = this.typing().tailOf(tuple);
      return this.typing().tupleType(elements, count, rest, readonly, tail);
    }
    let fields: Field[] = [];
    for (const f of this.fieldsOf(t, "'Required'", at)) {
      let kept: Field = {
        name: f.name,
        type:
          f.optional === "added" ? this.typing().withoutNull(f.type) : f.type,
      };
      if (f.access !== undefined) kept.access = f.access;
      if (f.readonly !== undefined) kept.readonly = f.readonly;
      fields.push(kept);
    }
    const ordered = this.typing().inDeclaredOrder(t, fields);
    return this.typing().objectType(ordered, true);
  }

  // `Readonly<T>`: every field read-only; a tuple stays a tuple, `readonly [A, B]`.
  /** @throws {CompileError} */
  private readonlyType(this: Mut<this>, t: Type, at: Ref<Span>): Type {
    const tuple = this.tupleOf(t);
    if (tuple !== undefined) {
      const { required, rest } = this.typing().rec(tuple);
      const elements = this.typing().elementsOf(tuple);
      const count = required ?? elements.length;
      const tail = this.typing().tailOf(tuple);
      return this.typing().tupleType(elements, count, rest, true, tail);
    }
    let fields: Field[] = [];
    for (const f of this.fieldsOf(t, "'Readonly'", at)) {
      let kept = copyField(f);
      kept.readonly = true;
      fields.push(kept);
    }
    const ordered = this.typing().inDeclaredOrder(t, fields);
    return this.typing().objectType(ordered, true);
  }

  // `Pick<T, K>`: only the fields K names, each of which T must have.
  /** @throws {CompileError} */
  private pickType(
    this: Mut<this>,
    t: Type,
    k: Type,
    at: Ref<Span>,
    keyAt: Ref<Span>,
  ): Type {
    const fields = this.fieldsOf(t, "'Pick'", at);
    const names = this.keysOf(k, "'Pick'", keyAt);
    for (const name of names)
      if (!fields.some((f) => f.name === name))
        throw catalogued(
          "E0114",
          "typefns.pickNotField",
          [name, this.typing().show(t)],
          keyAt.start,
          keyAt.end,
        );
    let kept: Field[] = [];
    for (const f of fields) if (names.includes(f.name)) kept.push(copyField(f));
    const ordered = this.typing().inDeclaredOrder(t, kept);
    return this.typing().objectType(ordered, true);
  }

  // `Omit<T, K>`: every field but those K names; as in TypeScript, K may name fields T lacks.
  /** @throws {CompileError} */
  private omitType(
    this: Mut<this>,
    t: Type,
    k: Type,
    at: Ref<Span>,
    keyAt: Ref<Span>,
  ): Type {
    const names = this.keysOf(k, "'Omit'", keyAt);
    let kept: Field[] = [];
    for (const f of this.fieldsOf(t, "'Omit'", at))
      if (!names.includes(f.name)) kept.push(copyField(f));
    const ordered = this.typing().inDeclaredOrder(t, kept);
    return this.typing().objectType(ordered, true);
  }

  // The members of a union, or the one type that isn't one, through a type parameter given a type.
  private membersOf(this: Mut<this>, t: Type): Type[] {
    const concrete = this.concreteOf(t);
    if (concrete !== undefined) return this.membersOf(concrete);
    const r = this.recOf(t);
    let out: Type[] = [];
    if (r !== undefined && r.kind === "union")
      for (const m of r.members) out.push(m);
    else out.push(t);
    return out;
  }

  private kept(this: Mut<this>, members: Type[]): Type {
    return members.length === 0 ? "never" : this.typing().unionType(members);
  }

  // `Exclude<T, U>`: T's members that don't fit U.
  /** @throws {CompileError} */
  private excludeType(this: Mut<this>, t: Type, u: Type, at: Ref<Span>): Type {
    let kept: Type[] = [];
    for (const m of this.membersOf(t))
      if (!this.host.conforms(m, u, { start: at.start, end: at.end }))
        kept.push(m);
    return this.kept(kept);
  }

  // `Extract<T, U>`: T's members that fit U.
  /** @throws {CompileError} */
  private extractType(this: Mut<this>, t: Type, u: Type, at: Ref<Span>): Type {
    let kept: Type[] = [];
    for (const m of this.membersOf(t))
      if (this.host.conforms(m, u, { start: at.start, end: at.end }))
        kept.push(m);
    return this.kept(kept);
  }

  // `NonNullable<T>`: T without the empty value.
  private nonNullableType(this: Mut<this>, t: Type): Type {
    let kept: Type[] = [];
    for (const m of this.membersOf(t)) if (m !== "null") kept.push(m);
    return this.kept(kept);
  }

  // `ReturnType<F>`: what a function of type F returns.
  /** @throws {CompileError} */
  private returnType(this: Mut<this>, f: Type, at: Ref<Span>): Type {
    const concrete = this.concreteOf(f);
    if (concrete !== undefined) return this.returnType(concrete, at);
    const r = this.recOf(f);
    if (r !== undefined && (r.kind === "function" || r.kind === "closure"))
      return r.returns;
    throw catalogued(
      "E0114",
      "typefns.returnTypeFunction",
      [this.typing().show(f)],
      at.start,
      at.end,
    );
  }

  // `Parameters<F>`: the tuple of F's parameter types.
  /** @throws {CompileError} */
  private parametersType(this: Mut<this>, f: Type, at: Ref<Span>): Type {
    const concrete = this.concreteOf(f);
    if (concrete !== undefined) return this.parametersType(concrete, at);
    const r = this.recOf(f);
    if (r === undefined || (r.kind !== "function" && r.kind !== "closure"))
      throw catalogued(
        "E0114",
        "typefns.parametersFunction",
        [this.typing().show(f)],
        at.start,
        at.end,
      );
    let params: Type[] = [];
    for (const p of r.params) params.push(p);
    return this.parameterTuple(params, "Parameters", at);
  }

  // `InstanceType<T>`: the instance type a constructor type T constructs.
  /** @throws {CompileError} */
  private instanceType(this: Mut<this>, f: Type, at: Ref<Span>): Type {
    const concrete = this.concreteOf(f);
    if (concrete !== undefined) return this.instanceType(concrete, at);
    const r = this.recOf(f);
    if (
      r !== undefined &&
      (r.kind === "function" || r.kind === "closure") &&
      r.construct === true
    )
      return r.returns;
    throw catalogued(
      "E0114",
      "typefns.instanceTypeConstructor",
      [this.typing().show(f)],
      at.start,
      at.end,
    );
  }

  // A function's parameter types as a tuple. A borrowed parameter would put a borrow of the
  // caller's value in the tuple, which has no lifetime to name it by.
  /** @throws {CompileError} */
  parameterTuple(
    this: Mut<this>,
    params: Type[],
    what: string,
    at: Ref<Span>,
  ): Type {
    for (const p of params)
      if (this.typing().holdsRef(p))
        throw catalogued(
          "E0114",
          "typefns.parametersBorrow",
          [what, this.typing().show(p)],
          at.start,
          at.end,
        );
    return this.typing().tupleType(params);
  }

  // `Awaited<T>`: what awaiting a T gives, through promises of promises; any other type is itself.
  private awaitedType(this: Mut<this>, t: Type): Type {
    const concrete = this.concreteOf(t);
    if (concrete !== undefined) return this.awaitedType(concrete);
    const promised = this.typing().promiseElement(t);
    if (promised !== undefined) return this.awaitedType(promised);
    const r = this.recOf(t);
    if (r !== undefined && r.kind === "future")
      return this.awaitedType(r.gives);
    return t;
  }

  // A template literal type: the union of every string it spells, where each hole is a literal
  // or a union of them, spelled as JavaScript would; a hole of `string` or a number type leaves a
  // pattern, the strings matching it, and a pattern in a hole is spliced in.
  /** @throws {CompileError} */
  templateType(
    this: Mut<this>,
    quasis: Ref<string[]>,
    holes: Ref<Type[]>,
    at: Ref<Span>,
    holeAt: Ref<Span[]>,
  ): Type {
    let spelled: Spelled[] = [{ quasis: [quasis[0]!], holes: [] }];
    // A hole of `never` spells nothing, and `boolean` is `true | false`.
    if (holes.includes("never")) return "never";
    for (let i: usize = 0; i < holes.length; i++) {
      const hole = holes[i]!;
      let members: Type[] = [];
      if (hole === "boolean") {
        members.push(this.typing().literalType(true));
        members.push(this.typing().literalType(false));
      } else members = this.unionOrSelf(hole);
      let pieces: Spelled[] = [];
      for (const m of members) {
        const r = this.recOf(m);
        if (r !== undefined && r.kind === "literal")
          pieces.push({ quasis: [spelling(r.value)], holes: [] });
        else if (m === "string" || isNumeric(m))
          pieces.push({ quasis: ["", ""], holes: [m] });
        else if (r !== undefined && r.kind === "pattern")
          pieces.push({ quasis: [...r.quasis], holes: [...r.holes] });
        else
          throw catalogued(
            "E0114",
            "typefns.templateHole",
            [this.typing().show(m)],
            holeAt[i]!.start,
            holeAt[i]!.end,
          );
      }
      if (spelled.length * pieces.length > 10_000)
        throw catalogued(
          "E0114",
          "typefns.templateTooMany",
          [],
          at.start,
          at.end,
        );
      const after: Spelled = { quasis: [quasis[i + 1]!], holes: [] };
      let next: Spelled[] = [];
      for (const s of spelled)
        for (const p of pieces) next.push(joined(joined(s, p), after));
      spelled = next;
      if (spelled.some((s) => s.quasis.some((q) => q.length > 100_000)))
        throw catalogued(
          "E0114",
          "typefns.templateTooLong",
          [],
          at.start,
          at.end,
        );
    }
    let made: Type[] = [];
    while (spelled.length > 0) {
      const s = spelled.shift()!;
      made.push(
        s.holes.length === 0
          ? this.typing().literalType(s.quasis[0]!)
          : this.typing().patternType(s.quasis, s.holes),
      );
    }
    return this.kept(made);
  }

  // A union's own members, without looking through a type parameter, or the one type.
  private unionOrSelf(this: Mut<this>, t: Type): Type[] {
    const r = this.recOf(t);
    let out: Type[] = [];
    if (r !== undefined && r.kind === "union")
      for (const m of r.members) out.push(m);
    else out.push(t);
    return out;
  }

  // `Uppercase<S>` and its kin: each string literal of S changed as JavaScript changes it.
  /** @throws {CompileError} */
  private intrinsic(
    this: Mut<this>,
    what: string,
    s: Type,
    at: Ref<Span>,
  ): Type {
    let made: Type[] = [];
    for (const m of this.membersOf(s)) {
      const r = this.recOf(m);
      if (
        r === undefined ||
        r.kind !== "literal" ||
        typeof r.value !== "string"
      )
        throw catalogued(
          "E0114",
          "typefns.stringLiterals",
          [what, this.typing().show(m)],
          at.start,
          at.end,
        );
      made.push(this.typing().literalType(changed(what, r.value)));
    }
    return this.kept(made);
  }
}

// A literal's value as a template literal type spells it, as JavaScript would.
function spelling(value: string | bigint | boolean): string {
  if (typeof value === "string") return value;
  if (typeof value === "boolean") return value ? "true" : "false";
  return value.toString();
}

// A string literal as `Uppercase`, `Lowercase`, `Capitalize` or `Uncapitalize` changes it.
function changed(what: string, s: string): string {
  if (what === "Uppercase") return s.toUpperCase();
  if (what === "Lowercase") return s.toLowerCase();
  if (what === "Capitalize") return s.charAt(0).toUpperCase() + s.slice(1);
  return s.charAt(0).toLowerCase() + s.slice(1);
}

function copyField(f: Ref<Field>): Field {
  let out: Field = { name: f.name, type: f.type };
  if (f.access !== undefined) out.access = f.access;
  if (f.readonly !== undefined) out.readonly = f.readonly;
  if (f.optional !== undefined) out.optional = f.optional;
  return out;
}

// Two templates one after the other: the first's last piece and the second's first run together.
function joined(a: Ref<Spelled>, b: Ref<Spelled>): Spelled {
  let quasis: string[] = [];
  for (let i: usize = 0; i + 1 < a.quasis.length; i++)
    quasis.push(a.quasis[i]!);
  quasis.push(a.quasis[a.quasis.length - 1]! + b.quasis[0]!);
  for (let i: usize = 1; i < b.quasis.length; i++) quasis.push(b.quasis[i]!);
  let holes: Hole[] = [];
  for (const h of a.holes) holes.push(h);
  for (const h of b.holes) holes.push(h);
  return { quasis, holes };
}

// A key a Map or a Set hashes: a string or a sized integer, or a union of literals of one of
// them, such as an enum's members, or else a composite key. A type parameter is checked again in
// each instance.
function keyable(typing: Mut<Typing>, t: Type): boolean {
  return simpleKey(typing, t) || compositeKey(typing, t);
}

// A key the runtime hashes from its bits alone: a string, a number, or a union of literals of one.
export function simpleKey(typing: Mut<Typing>, t: Type): boolean {
  const lowered = typing.lower(t);
  // A key is hashed as 64 bits, which a 128-bit integer doesn't fit.
  if (
    lowered === "string" ||
    lowered === "symbol" ||
    isFloat(lowered) ||
    (isInteger(lowered) && lowered !== "i128" && lowered !== "u128")
  )
    return true;
  if (typeof lowered === "string") return false;
  const k = typing.rec(lowered);
  if (k.kind === "param") return k.concrete === undefined;
  if (k.kind === "literal") return typeof k.value !== "boolean";
  if (k.kind !== "union") return false;
  let bases = new Set<string>();
  for (const m of k.members) {
    const r = typeof m === "string" ? undefined : typing.rec(m);
    if (r?.kind !== "literal") bases.add("");
    else if (typeof r.value === "string") bases.add("string");
    else if (typeof r.value === "boolean") bases.add("boolean");
    else if (typeof r.value === "bigint") bases.add("bigint");
    else bases.add("number");
  }
  return bases.size === 1 && !bases.has("") && !bases.has("boolean");
}

// A key hashed and compared part by part: a tuple, a class or a data enum deriving Hash, or a
// union holding one, with every part hashable.
export function compositeKey(typing: Mut<Typing>, t: Type): boolean {
  const lowered = typing.lower(t);
  if (typeof lowered === "string") return false;
  let found = composite(typing, lowered);
  const r = typing.rec(lowered);
  if (r.kind === "union")
    for (const m of r.members) found = found || composite(typing, m);
  let seen = new TypeSet<Type>();
  return found && hashable(typing, lowered, seen);
}

// Whether `t` is a tuple, a class or an enum's member.
function composite(typing: Mut<Typing>, t: Type): boolean {
  const lowered = typing.lower(t);
  if (typeof lowered === "string") return false;
  const k = typing.rec(lowered);
  return (
    k.kind === "class" ||
    k.kind === "variant" ||
    (k.kind === "object" && k.tuple === true)
  );
}

// Whether every part of a value of `t` hashes: no float, which Rust doesn't hash either, since
// NaN isn't equal to itself, and nothing JavaScript compares by identity.
function hashable(
  typing: Mut<Typing>,
  t: Type,
  seen: Mut<TypeSet<Type>>,
): boolean {
  const lowered = typing.lower(t);
  if (typeof lowered === "string")
    return (
      lowered === "string" ||
      lowered === "boolean" ||
      lowered === "null" ||
      lowered === "symbol" ||
      isInteger(lowered)
    );
  if (seen.has(lowered)) return true;
  seen.add(lowered);
  const r = typing.rec(lowered);
  let parts: Type[] = [];
  if (r.kind === "literal") return true;
  else if (r.kind === "param") {
    if (r.concrete === undefined) return true;
    parts.push(r.concrete);
  } else if (r.kind === "recursive") parts.push(r.of);
  else if (r.kind === "union") {
    if (r.unknown === true) return false;
    for (const m of r.members) parts.push(m);
  } else if (r.kind === "object") {
    if (r.tuple !== true) return false;
    for (const f of r.fields) parts.push(f.type);
  } else if (r.kind === "class") {
    if (r.hash !== true || r.rust !== undefined) return false;
    if (r.base !== undefined) parts.push(r.base);
    for (const f of r.fields) parts.push(f.type);
  } else if (r.kind === "variant") {
    if (!typing.hashed(lowered as VariantType)) return false;
    for (const f of r.fields) parts.push(f.type);
  } else return false;
  for (const p of parts) if (!hashable(typing, p, seen)) return false;
  return true;
}

// A closure inferred for a type parameter is compiled as its own type, so where the body holds
// that parameter in a type argument it would need boxing the caller never did; refused there.
/** @throws {CompileError} */
export function unboxedClosure(typing: Mut<Typing>, t: Type, at: Ref<Span>) {
  if (typeof t === "string") return;
  const p = typing.rec(t);
  if (p.kind !== "param" || p.concrete === undefined) return;
  const lowered = typing.lower(t);
  if (typeof lowered === "string") return;
  const c = typing.rec(lowered);
  if (
    (c.kind !== "closure" && c.kind !== "function") ||
    c.generic !== undefined
  )
    return;
  throw catalogued(
    "E0115",
    "typefns.closureOwnType",
    [p.name, typing.show(lowered)],
    at.start,
    at.end,
  );
}

// A `Map<K, V>`, or a `Set<K>` when `set`: keys it can hash, and values it can own.
/** @throws {CompileError} */
export function collection(
  typing: Mut<Typing>,
  key: Type,
  value: Type,
  set: boolean,
  at: Ref<Span>,
  dict?: true,
): MapType {
  if (!keyable(typing, key)) {
    const compound = typeof typing.lower(key) !== "string";
    const which = set
      ? compound
        ? "typefns.setKeyCompound"
        : "typefns.setKey"
      : compound
        ? "typefns.mapKeyCompound"
        : "typefns.mapKey";
    throw catalogued("E0116", which, [typing.show(key)], at.start, at.end);
  }
  if (typing.holdsRef(value))
    throw unsupported("unsupported.mapsReferences", at);
  const lowered = typing.lower(value);
  const v = typeof lowered === "string" ? undefined : typing.rec(lowered);
  if (
    (v?.kind === "closure" || v?.kind === "function") &&
    v.generic !== undefined
  )
    throw unsupported("unsupported.mapsGenericFunctions", at);
  if (v?.kind === "interface")
    throw catalogued(
      "E0115",
      "typefns.mapInterface",
      [v.name],
      at.start,
      at.end,
    );
  unboxedClosure(typing, value, at);
  const held = typing.heldArgument(value);
  const stored = typing.stored(held);
  return typing.mapType(key, stored, set, dict);
}
