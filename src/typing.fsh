import assert from "std:assert";
import type { CompileError } from "./diag.fsh";
import type { Expr, Param, Span, TypeNode, TypeParam } from "./parser.fsh";
import { NodeMap, type Id } from "./nodes.fsh";
import { IdSet } from "./idmap.fsh";
import { NameInterner, NameMap, type NameId } from "./interner.fsh";
import { cloneParam, cloneTypeNode, cloneTypeParam } from "./rebuild.fsh";

// The checker's types: a primitive's name, or the id of a record in its program's arena, read
// through `rec`. Object types are interned, so two types are structurally identical, the same
// fields with the same types in any order, exactly when they are the same id.

// A class member that isn't public is reachable only from inside its class, and never
// counts toward a structural fit, as in TypeScript.
export type Access = "public" | "private" | "protected";

/** @throws {CompileError} */
export type TypePred = (t: ClassType | VariantType) => boolean;

// A readonly field can't be written after construction, at any depth.
// `optional` marks a field written `name?: T`, whose type holds `null` for the value left out:
// "added" when `?` added it, "held" when T already held it, so `Required` removes only the first.
// "undefined" marks a field spelled `T | undefined`, which may be left out like an optional one,
// and which printing and JSON leave out while it is empty. `definite` marks a class field written
// `name!: T`, held as `T | null` and read as `T`, panicking while it is still `null`.
export type Field = {
  name: string;
  type: Type;
  access?: Access;
  readonly?: boolean;
  optional?: "added" | "held" | "undefined";
  definite?: true;
  align?: usize;
};

// How a brand is made: loose, from an idiom's field, a unit with its powers, or a refinement.
export type BrandHow = {
  loose?: true;
  field?: string;
  unit?: Record<string, i64>;
  refine?: Refinement;
};

// What `Range<min, max>`, `MinLength<n>` and `MaxLength<n>` ask of a value, bounds included; a
// length counts UTF-16 units, as `length` does.
export type Refinement = {
  range?: { min: bigint; max: bigint };
  minLength?: bigint;
  maxLength?: bigint;
};

// A refinement as written after its base, as in `MinLength<1> & MaxLength<64>`.
export function refinementText(r: Ref<Refinement>): string {
  let parts: string[] = [];
  if (r.range !== undefined)
    parts.push(`Range<${r.range.min}, ${r.range.max}>`);
  if (r.minLength !== undefined) parts.push(`MinLength<${r.minLength}>`);
  if (r.maxLength !== undefined) parts.push(`MaxLength<${r.maxLength}>`);
  return parts.join(" & ");
}

// The values a refinement of `base` holds, as an error names them: "an integer from 1 to 100".
export function refinementWants(r: Ref<Refinement>, base: Type): string {
  if (r.range !== undefined)
    return `${isInteger(base) ? "an integer" : "a number"} from ${r.range.min} to ${r.range.max}`;
  const units = (n: bigint) => `${n} character${n === 1n ? "" : "s"}`;
  if (r.minLength !== undefined && r.maxLength !== undefined)
    return `a string of ${r.minLength} to ${units(r.maxLength)}`;
  if (r.maxLength !== undefined)
    return `a string of at most ${units(r.maxLength)}`;
  return `a string of at least ${units(r.minLength!)}`;
}

// What a value held as its base is asked to tell whether it is one member of a type: a refinement, a
// template literal type or a literal.
export type Trait =
  | { kind: "refine"; refine: Refinement }
  | { kind: "pattern"; quasis: string[]; holes: Hole[] }
  | { kind: "literal"; type: LiteralType }
  // Every element, entry and field being of this array, Map, Set, tuple or object type.
  | { kind: "inside"; type: Type };

// Whether a value known while compiling, a number or a string, holds to a refinement.
export function refinementHolds(
  r: Ref<Refinement>,
  value: bigint | f64 | string,
): boolean {
  if (typeof value === "string") {
    const n = BigInt(value.length);
    return (
      (r.minLength === undefined || n >= r.minLength) &&
      (r.maxLength === undefined || n <= r.maxLength)
    );
  }
  if (r.range === undefined) return true;
  if (typeof value === "bigint")
    return value >= r.range.min && value <= r.range.max;
  return value >= (r.range.min as f64) && value <= (r.range.max as f64);
}

export function copyFamily(g: Ref<Family>): Family {
  let typeParams: TypeParam[] = [];
  for (const p of g.node.typeParams) typeParams.push(cloneTypeParam(p));
  let params: Param[] = [];
  for (const p of g.node.params) params.push(cloneParam(p));
  let node: FamilyNode = {
    typeParams,
    params,
    returns: cloneTypeNode(g.node.returns),
  };
  if (g.node.throws !== undefined) node.throws = cloneTypeNode(g.node.throws);
  let names: string[] = [];
  for (const n of g.names) names.push(n);
  let scope = new Map<string, Type>();
  for (const [n, t] of g.scope) scope.set(n, t);
  let own: Type[] = [];
  for (const t of g.own) own.push(t);
  return { names, node, scope, own };
}

export function copyMethod(m: Ref<Method>): Method {
  let params: Type[] = [];
  for (const p of m.params) params.push(p);
  let out: Method = { name: m.name, params, returns: m.returns };
  if (m.throws !== undefined) out.throws = m.throws;
  if (m.mutable !== undefined) out.mutable = m.mutable;
  if (m.owned !== undefined) out.owned = m.owned;
  if (m.generic !== undefined) out.generic = copyFamily(m.generic);
  if (m.optional !== undefined) {
    let optional: boolean[] = [];
    for (const o of m.optional) optional.push(o);
    out.optional = optional;
  }
  if (m.omittable !== undefined) out.omittable = m.omittable;
  if (m.rest !== undefined) out.rest = m.rest;
  if (m.least !== undefined) out.least = m.least;
  return out;
}

export function copyField(f: Ref<Field>): Field {
  let out: Field = { name: f.name, type: f.type };
  if (f.access !== undefined) out.access = f.access;
  if (f.readonly !== undefined) out.readonly = f.readonly;
  if (f.optional !== undefined) out.optional = f.optional;
  if (f.align !== undefined) out.align = f.align;
  return out;
}

// Fields are sorted by name, which is also their order in memory.
// A tuple is an object whose fields are its positions, `0`, `1` and on, marked `tuple`.
// A regex match is a tuple of its captures with `index`, `input` and `groups` beside them.
// A tuple with optional elements has `required`, the count before them; each optional one holds
// `T | null`. A tuple ending in `...T[]` has `rest`, T, and holds those elements as an array in
// its field `...`.
// A tuple and a match also link `shape`, the object of their fields, and hold copies of its fields.
export type ObjectRecord = {
  kind: "object";
  fields: Field[];
  readonly?: true;
  tuple?: true;
  match?: true;
  required?: usize;
  rest?: Type;
  shape?: ObjectType;
  version?: string;
  strict?: true;
};
export type ObjectType = Brand<usize, "object">;

// What a class's `@json` attributes say of its own field `name`, if anything.
export function jsonAttributes(
  r: Ref<ClassRecord>,
  name: string,
): JsonAttributes | undefined {
  if (r.json === undefined) return undefined;
  for (const a of r.json) if (a.field === name) return { ...a };
  return undefined;
}

// A class is nominal: one per declaration, so `===` is identity. Its own fields are in
// declaration order, filled in once resolved, and follow the base it embeds in memory.
// An instance of a generic class also records the class it came from and its type arguments.
// `disposes`: the class declares a disposer, a `[Symbol.dispose]` method. `changesLate`: it declares
// one, or an async one, that takes `this: Mut<this>`, so may change what the instance holds. `c`: `@c` lays it out
// as a C struct, its fields in declaration order with C's alignment, and lets it cross to C by value.
// `rust`: the Rust type a class a Rust module declares stands for. An abstract class only ever
// exists embedded in a concrete one, so it is never a value's type.
// `json`: what `@json.rename`, `@json.skip` and `@json.default` say of its own fields.
export type ClassRecord = {
  kind: "class";
  name: string;
  fields: Field[];
  base?: ClassType;
  generic?: { name: string; args: Type[] };
  rust?: RustClass;
  abstract?: true;
  disposes?: true;
  changesLate?: true;
  c?: true;
  cUnion?: true;
  soa?: true;
  align?: usize;
  fieldSlots?: usize[];
  copy?: true;
  hash?: true;
  raw?: true;
  date?: true;
  strict?: true;
  json?: JsonAttributes[];
};
// A field's JSON key when renamed, whether JSON leaves it out, the JSON text a missing constant
// default reads as, or the synthesized static method name a missing computed default calls.
export type JsonAttributes = {
  field: string;
  key?: string;
  skip?: true;
  fallback?: string;
  computed?: string;
};
export type ClassType = Brand<usize, "class">;

// An interface is a trait: fields and method signatures that any value with those members
// satisfies. It describes values but is never one, so it never reaches codegen. Its members
// are filled in once resolved.
// An interface's method; `mutable` and `owned` when it declares `this: Mut<this>` or
// `this: Own<this>`, which a call through a Dyn must allow for.
// A generic method, `map<U>(f: (x: T) => U): U`, keeps its type parameters' names and the node it
// was written as, as a generic function type does, each call resolving it.
// `optional`: which parameters are written with `?`, kept for JS, which tells left out from null.
// `throws`: what a stored callable's call may throw.
// `omittable`: declared `m?()`, so a type satisfying the interface may leave it out.
export type Method = {
  name: string;
  params: Type[];
  returns: Type;
  throws?: Type;
  mutable?: boolean;
  owned?: boolean;
  generic?: Family;
  optional?: boolean[];
  omittable?: true;
  rest?: boolean;
  least?: usize;
};
// A generic interface's instance knows the interface and the type arguments it was made from.
// `statics`: the static methods a declared interface writes, which a class satisfies with its own
// statics and a type parameter bounded by it calls as `T.parse(s)`; `this` in their signatures is
// `self`, a placeholder for the type satisfying it.
export type InterfaceRecord = {
  kind: "interface";
  name: string;
  fields: Field[];
  methods: Method[];
  generic?: { name: string; args: Type[] };
  statics?: Method[];
  self?: ParamType;
};
export type InterfaceType = Brand<usize, "interface">;

// A type parameter: it stands for any type satisfying its bound, and offers only the bound's
// fields. At the definition it stands for nothing in particular. In an instance it also holds
// the concrete type it stands for, so the instance checks exactly as the definition did while
// codegen lays the value out as its concrete type; `lower` removes it before codegen. A
// parameter bounded by a union, primitive, literal or brand stands at its definition for that
// whole bound, so the definition checks as TypeScript's does against the constraint, and each
// instance again with its own argument.
export type ParamRecord = {
  kind: "param";
  name: string;
  bound: Bound | undefined;
  fields: Field[];
  concrete?: Type;
  within?: true;
  // In an instance, the union, primitive, literal or brand it is bounded by, as its definition
  // was checked.
  among?: Type;
};
export type ParamType = Brand<usize, "param">;

// A literal type has one value, known at compile time, so on its own it takes no space: it
// has no fields. An integer or boolean literal fits its base type; a string literal has none yet.
// An enum's member is a literal that knows its enum, so a plain literal is never one.
export type LiteralRecord = {
  kind: "literal";
  value: string | bigint | boolean;
  fields: Field[];
  // For an enum's member: the enum, unique to its declaration, and the enum's own type.
  owner?: { enum: string; member: string; id: usize; of?: Type };
};
export type LiteralType = Brand<usize, "literal">;

// A union holds a value of one of its members: a tag naming which, then that member's value.
// It has no fields; reaching into one takes narrowing to a member first.
export type UnionRecord = {
  kind: "union";
  members: Type[];
  fields: Field[];
  name?: string;
  unknown?: true;
};
export type UnionType = Brand<usize, "union">;

// `unknown`: a value of any type the program stores in one. While checking, nothing can be done
// with it but narrow it; once every body is checked, `closeUnknown` makes it a union over every
// type that went in, marked `unknown`, so narrowing it is a check of its tag. It moves, whatever
// it holds, since what it holds isn't known where it is checked.
export type UnknownRecord = {
  kind: "unknown";
  name: string;
  fields: Field[];
  poison?: true;
};
export type UnknownType = Brand<usize, "unknown">;

// A borrow of a value that lives elsewhere: `Ref<T>` shared, `Mut<T>` mutable. It is a pointer
// to the value, reads through to it, and copies like a pointer. A written lifetime names the
// function's lifetime parameter it lives for; it is checked, then erased.
export type RefRecord = {
  kind: "ref";
  to: Type;
  mutable: boolean;
  fields: Field[];
  life?: string;
};
export type RefType = Brand<usize, "ref">;

// A member of a data-carrying enum: a nominal value holding positional fields named `0`, `1`,
// ..., laid out as an object's. One per enum instance and member, so `===` is identity. A
// generic enum's variant knows the enum's type arguments, to be made again from lowered ones.
export type VariantRecord = {
  kind: "variant";
  name: string;
  member: string;
  enum: string;
  fields: Field[];
  args: Type[];
  // The enum it belongs to, a union of its variants, once the enum is made.
  of?: Type;
};
export type VariantType = Brand<usize, "variant">;

// An owned array of elements of one type, growable like Rust's Vec. One per element type, so
// `===` is identity. It has no fields; its length and elements are reached by name and index.
// A typed array, such as `Uint8Array`, is one of its sized element tagged with its name, which
// lowering drops, so it is laid out as the plain array and the two fit each other.
export type ArrayRecord = {
  kind: "array";
  element: Type;
  fields: Field[];
  typed?: TypedName;
  readonly?: true;
};
export type ArrayType = Brand<usize, "array">;

// `FixedArray<T, N>`: exactly `size` elements stored inline, laid out as `[size x T]`; interned,
// so `===` is identity.
// `simd` marks a SIMD vector, `f32x4` and the like, or a mask of its lanes when they are boolean:
// held as the fixed array is, with lane-wise operators lowered to LLVM vectors.
export type FixedRecord = {
  kind: "fixed";
  element: Type;
  size: usize;
  fields: Field[];
  simd?: boolean;
  readonly?: true;
};
export type FixedType = Brand<usize, "fixed">;
// `Map<K, V>` and `Set<T>` (a Set's value is `void`): a pointer to an owned hash table in the
// runtime, its entries kept in insertion order. A dictionary, `{ [k: string]: V }`, is a Map with
// string keys that the program sees as an object: no methods, its keys read as properties.
export type MapRecord = {
  kind: "map";
  key: Type;
  value: Type;
  set: boolean;
  dict?: true;
  readonly?: true;
  fields: Field[];
};
export type MapType = Brand<usize, "map">;

// A closure: an arrow function and what it captures. Each arrow, in each instance of the body
// it is written in, is its own type, so `===` is identity. Its value is its captures, laid out
// as its fields, which are never read by name.
// A closure that moves a captured value out of itself can run only once; `once` names one. A
// closure made in a generic body's definition check is never compiled, so it isn't concrete.
// A generic function used as a value, `generic` naming it, is a closure capturing nothing whose
// calls each instantiate that function, as calls of it by name do.
// `throws` is what a call of it may throw; an async arrow's error is its future's instead.
// `construct` marks a class named as a value, the closure constructing it, which `new` calls.
// A signature's text can be long, so one is kept as its parts, `names` its parameters', and spelled
// when shown; `shown` is the text of a type shown as something else.
export type ClosureRecord = {
  kind: "closure";
  names: string[];
  shown?: string;
  params: Type[];
  returns: Type;
  throws?: Type;
  fields: Field[];
  once?: string;
  concrete: boolean;
  generic?: string;
  rest?: boolean;
  construct?: true;
};
export type ClosureType = Brand<usize, "closure">;

// A function type: the signature a closure must have to be passed where it is declared. Like an
// interface, it describes values without being one, so it never reaches codegen.
// A generic one, `<T>(x: T) => T`, is a family: `generic` holds its type parameters' names and
// the node it was written as, each call resolving it for that call's types.
// The type parameters around it, `scope`, are those it was written among; `own` are its type
// parameters' placeholders, in order, for comparing it with another.
export type FamilyNode = {
  typeParams: TypeParam[];
  params: Param[];
  returns: TypeNode;
  throws?: TypeNode;
};
export type Family = {
  names: string[];
  node: FamilyNode;
  scope: Map<string, Type>;
  own: Type[];
};
// `rest` marks a last parameter a call fills with the arguments after the others, as one array.
// `construct` marks a constructor type, `new (x: A) => T` or `typeof C`, which only a class
// named as a value fits, called with `new`.
export type FunctionRecord = {
  kind: "function";
  names: string[];
  shown?: string;
  params: Type[];
  returns: Type;
  throws?: Type;
  fields: Field[];
  generic?: Family;
  rest?: boolean;
  construct?: true;
};
export type FunctionType = Brand<usize, "function">;
// The function type an argument is checked against, and whether what it gives is still to be
// inferred, when `type` says it gives nothing.
export type CallbackType = { type: FunctionType; open: boolean };

// What a type parameter may be bounded by.
export type Bound = ObjectType | InterfaceType | FunctionType | RegexType;

// The sized numbers. `isize` and `usize` are 64 bits on every target Fish supports.
export type Integer =
  | "i8"
  | "i16"
  | "i32"
  | "i64"
  | "i128"
  | "isize"
  | "u8"
  | "u16"
  | "u32"
  | "u64"
  | "u128"
  | "usize";
export type Numeric = Integer | "f32" | "f64";

// The frame fields holding what `return(v)` and `throw(e)` hand a synchronous generator, and
// what an async one's `next(x)` sends it and whether it sent one.
export const GIVEN_RETURN = "return value";
export const GIVEN_ERROR = "thrown";
export const GIVEN_SENT = "sent";
export const GIVEN_SENT_HAS = "sent given";

// The frame field holding where the frame was when it last ran. A synchronous generator moves
// between `next()` calls, and an async one's copy has a frame of its own: a reference the frame
// holds into itself, at a match's subject or a value kept inline, is moved with it on the next
// resume.
export const FRAME_AT = "frame at";

// The frame field owning a match's subject kept outside the frame, as the one element of an array.
export const KEPT_SUBJECT = "kept subject";

// The frame field, just before a match's subject or an awaited future, owning the temporaries made
// for it.
export const HELD_TEMPORARIES = "held temporaries";

// The frame field of a value made by a loop's choice of what to run over, which the loop owns. A
// loop's come after its position, in the order `Places.given` finds them.
export const LOOP_OWN = "loop own";

// The frame fields of a `for await` loop that ends its generator when it is left early: which way
// it was left, and the value returned or the error raised there, kept while that is awaited.
export const LEFT_BY = "left by";
export const LEFT_RETURN = "left with";
export const LEFT_ERROR = "left throwing";

export const INTEGERS: Record<Integer, { bits: usize; signed: boolean }> = {
  i8: { bits: 8, signed: true },
  i16: { bits: 16, signed: true },
  i32: { bits: 32, signed: true },
  i64: { bits: 64, signed: true },
  i128: { bits: 128, signed: true },
  isize: { bits: 64, signed: true },
  u8: { bits: 8, signed: false },
  u16: { bits: 16, signed: false },
  u32: { bits: 32, signed: false },
  u64: { bits: 64, signed: false },
  u128: { bits: 128, signed: false },
  usize: { bits: 64, signed: false },
};
const INTEGER_MAP = new Map<string, { bits: usize; signed: boolean }>([
  ["i8", { bits: 8, signed: true }],
  ["i16", { bits: 16, signed: true }],
  ["i32", { bits: 32, signed: true }],
  ["i64", { bits: 64, signed: true }],
  ["i128", { bits: 128, signed: true }],
  ["isize", { bits: 64, signed: true }],
  ["u8", { bits: 8, signed: false }],
  ["u16", { bits: 16, signed: false }],
  ["u32", { bits: 32, signed: false }],
  ["u64", { bits: 64, signed: false }],
  ["u128", { bits: 128, signed: false }],
  ["usize", { bits: 64, signed: false }],
]);
export const integerInfo = (t: Integer): { bits: usize; signed: boolean } =>
  INTEGER_MAP.get(t)!;

const reach = (t: Type): usize => (isInteger(t) ? integerInfo(t).bits : 0);

// JavaScript's typed arrays, by the element each holds; an ArrayBuffer is its bytes, and Node's
// Buffer bytes with methods of its own.
export const TYPED_ARRAYS = {
  Uint8Array: "u8",
  Int8Array: "i8",
  Uint16Array: "u16",
  Int16Array: "i16",
  Uint32Array: "u32",
  Int32Array: "i32",
  Float16Array: "f64",
  Float32Array: "f32",
  Float64Array: "f64",
  ArrayBuffer: "u8",
  Buffer: "u8",
} as const;
// TYPED_ARRAYS' names, written out since reading an object's keys needs a value to read them from.
const TYPED_ARRAY_KEYS: (keyof typeof TYPED_ARRAYS)[] = [
  "Uint8Array",
  "Int8Array",
  "Uint16Array",
  "Int16Array",
  "Uint32Array",
  "Int32Array",
  "Float16Array",
  "Float32Array",
  "Float64Array",
  "ArrayBuffer",
  "Buffer",
];
export const TYPED_ARRAY_NAMES = new Set<string>([...TYPED_ARRAY_KEYS]);

// The typed array a name is, if it is one.
export function typedNamed(name: string): TypedName | undefined {
  for (const k of TYPED_ARRAY_KEYS) if (k === name) return k;
  return undefined;
}
const TYPED_ARRAY_MAP = new Map<string, Numeric>([
  ["Uint8Array", "u8"],
  ["Int8Array", "i8"],
  ["Uint16Array", "u16"],
  ["Int16Array", "i16"],
  ["Uint32Array", "u32"],
  ["Int32Array", "i32"],
  ["Float16Array", "f64"],
  ["Float32Array", "f32"],
  ["Float64Array", "f64"],
  ["ArrayBuffer", "u8"],
  ["Buffer", "u8"],
]);
export const typedElement = (name: TypedName): Numeric =>
  TYPED_ARRAY_MAP.get(name)!;
// Written out rather than read from TYPED_ARRAYS, since a class's fields name it before Fish has
// worked out the constant's type.
export type TypedName =
  | "Uint8Array"
  | "Int8Array"
  | "Uint16Array"
  | "Int16Array"
  | "Uint32Array"
  | "Int32Array"
  | "Float16Array"
  | "Float32Array"
  | "Float64Array"
  | "ArrayBuffer"
  | "Buffer";
export const isTypedName = (name: string): name is TypedName =>
  TYPED_ARRAY_MAP.has(name);
// The bytes each element of a typed array takes, its BYTES_PER_ELEMENT.
export const typedSize = (name: TypedName): usize => {
  if (name === "Float16Array") return 2;
  const e = typedElement(name);
  return e === "f32" ? 4 : e === "f64" ? 8 : integerInfo(e).bits / 8;
};

export const isInteger = (t: Type): t is Integer =>
  typeof t === "string" && INTEGER_MAP.has(t);

// A template literal type with open holes, like `${number}px`: the strings that match it. Its
// values are strings, so it is a checker type only, which `lower` makes `string`.
export type PatternRecord = {
  kind: "pattern";
  quasis: string[];
  holes: Hole[];
  fields: Field[];
};
export type PatternType = Brand<usize, "pattern">;
export type Hole = "string" | Numeric;

// The powers of each base unit a unit's text writes, as `"kg*m/s^2"` does: names with integer
// powers, multiplied with `*`, over at most one `/`. Undefined for text of another form.
export function unitPowers(text: string): Record<string, i64> | undefined {
  const parts = text.split("/");
  if (parts.length > 2) return undefined;
  const top = parts[0]!;
  let powers: Record<string, i64> = {};
  const add = (part: string, sign: i64): boolean => {
    if (part.trim() === "1") return true;
    for (const factor of part.split("*")) {
      const m = /^\s*([A-Za-z_]\w*)\s*(?:\^\s*(-?\d+))?\s*$/.exec(factor);
      if (m === null) return false;
      powers[m[1]!] =
        (powers[m[1]!] ?? 0) + sign * (Number(m[2] ?? "1")! as i64);
    }
    return true;
  };
  return add(top, 1) && (parts.length < 2 || add(parts[1]!, -1))
    ? powers
    : undefined;
}

// A unit's text in one form for each unit: names in order, positive powers over negative ones.
export function unitText(powers: Ref<Record<string, i64>>): string {
  let names = Object.keys(powers);
  names.sort();
  const part = (ns: string[]) =>
    ns
      .map((n) =>
        Math.abs(powers[n]!) === 1 ? n : `${n}^${Math.abs(powers[n]!)}`,
      )
      .join("*");
  const top = names.filter((n) => powers[n]! > 0);
  const bottom = names.filter((n) => powers[n]! < 0);
  return `${top.length > 0 ? part(top) : "1"}${bottom.length > 0 ? `/${part(bottom)}` : ""}`;
}

// A brand: the values of a primitive `base` under a `tag`, as `Brand<usize, "UserId">` writes
// it, laid out as its base, which `lower` makes it. A brand fits its base and a family brand
// whose tag its tag fits; its base fits it only through `as`, unless it is `loose`, as
// TypeScript's `B & { readonly f?: "X" }` is. `field` is that idiom's property, kept for display.
// A unit is a numeric brand whose `unit` maps each base unit to its power, which `*` and `/`
// combine. A refinement is a brand whose `refine` its values are checked against where they are
// made, its tag the refinement's text; one with a `never` base is a refinement not yet given its
// base, which only an intersection resolves.
export type BrandRecord = {
  kind: "brand";
  base: Type;
  tag: Type;
  loose?: true;
  field?: string;
  unit?: Record<string, i64>;
  refine?: Refinement;
  fields: Field[];
};
export type BrandType = Brand<usize, "brand">;

// The texts a template's holes take in `s`, as TypeScript matches: each hole but the last takes
// text up to the next piece's first occurrence (one character before another hole), the last
// takes what is left before the final piece.
export function splitTemplate(
  s: string,
  quasis: Ref<string[]>,
): string[] | undefined {
  const last = (quasis.length - 1) as i64;
  const head = quasis[0]!;
  const tail = quasis[last as usize]!;
  if (
    !s.startsWith(head) ||
    !s.endsWith(tail) ||
    s.length < head.length + tail.length
  )
    return undefined;
  const end = (s.length - tail.length) as i64;
  let parts: string[] = [];
  let pos = head.length as i64;
  for (let i: i64 = 1; i < last; i++) {
    const next = quasis[i as usize]!;
    const at = next === "" ? (pos < end ? pos + 1 : -1) : s.indexOf(next, pos);
    if (at < 0 || at + (next.length as i64) > end) return undefined;
    parts.push(s.slice(pos, at));
    pos = at + (next.length as i64);
  }
  parts.push(s.slice(pos, end));
  return parts;
}

// The SIMD vector types, by name, and their lanes: Rust's std::simd shapes that fit 128 or 256 bits.
export const SIMD_TYPES = new Map<string, [Numeric, usize]>([
  ["f32x4", ["f32", 4]],
  ["f32x8", ["f32", 8]],
  ["f64x2", ["f64", 2]],
  ["f64x4", ["f64", 4]],
  ["i8x16", ["i8", 16]],
  ["u8x16", ["u8", 16]],
  ["i16x8", ["i16", 8]],
  ["i32x4", ["i32", 4]],
  ["i32x8", ["i32", 8]],
  ["i64x2", ["i64", 2]],
  ["u32x4", ["u32", 4]],
  ["u64x2", ["u64", 2]],
]);
// The masks lane comparisons give, by their lane count.
export const SIMD_MASKS = new Map<string, usize>([
  ["mask2", 2],
  ["mask4", 4],
  ["mask8", 8],
  ["mask16", 16],
]);

// The SIMD vector or mask type `name` names, or undefined for any other name.
export function simdTypeNamed(
  typing: Mut<Typing>,
  name: string,
): FixedType | undefined {
  const lanes = SIMD_TYPES.get(name);
  if (lanes !== undefined) return typing.fixedType(lanes[0], lanes[1], true);
  const mask = SIMD_MASKS.get(name);
  return mask !== undefined
    ? typing.fixedType("boolean", mask, true)
    : undefined;
}

export function simdName(element: Type, size: usize): string {
  return typeof element !== "string"
    ? ""
    : element === "boolean"
      ? `mask${size}`
      : `${element}x${size}`;
}

export const isFloat = (t: Type): t is "f32" | "f64" =>
  t === "f32" || t === "f64";
export const isNumeric = (t: Type): t is Numeric => isInteger(t) || isFloat(t);

// A literal's own type, as an integer, float or boolean literal is a value of: `0` an i64.
export function literalBase(typing: Ref<Typing>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = typing.recOf(t);
  if (r?.kind !== "literal" || r.owner !== undefined) return t;
  return typeof r.value === "bigint"
    ? "i64"
    : typeof r.value === "boolean"
      ? "boolean"
      : t;
}

// A `!` on a value that can't be empty is that value itself in every stage. The checker marks
// it where it first types the `!`, which for a generic body is its definition, so every
// instance agrees: as in TypeScript, `x!` on a `T` never unwraps, whatever `T` stands for.
export type Bang = { redundant?: boolean };

export function redundantBang(e: Ref<Expr>): boolean {
  return e.kind === "nonNull" && e.redundant === true;
}

// The array a destructuring takes its next element out of with `x.shift()!`, the one `!` on a call
// given a reason. The element is there while the array holds any, even one that is null.
export function takenFrom<A extends Lifetime>(
  e: Ref<Expr, A>,
): Ref<Expr, A> | undefined {
  if (e.kind !== "nonNull" || e.reason === undefined) return undefined;
  if (e.expr.kind !== "call" || e.expr.callee.kind !== "member")
    return undefined;
  return e.expr.callee.object;
}

// An expression with its redundant `!`s taken off.
export function bare<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  if (e.kind === "nonNull" && redundantBang(e)) return bare(e.expr);
  return e;
}

// What a field read, a `!` or an `as`, `satisfies` or `unsafe` wrapper reads its value out of, one
// link along a field path toward the value the path starts at, which is given back as it is. The
// move check and codegen both follow a path a field is moved along by these links.
export function readsFrom<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  if (e.kind === "member") return e.object;
  if (e.kind === "nonNull") return e.expr;
  if (e.kind === "as") return e.expr;
  if (e.kind === "satisfies") return e.expr;
  if (e.kind === "unsafe") return e.expr;
  return e;
}

// A tuple's element types, in order, from its fields.
export function tupleElements(fields: Field[]): Type[] {
  return fields
    .filter((f) => /^\d+$/.test(f.name))
    .toSorted((a, b) => Number(a.name)! - Number(b.name)!)
    .map((f) => f.type);
}

// The elements after a tuple's rest, as in `[A, ...B[], C]`, in order: each a field named by its
// place counted from the end, `-1` the last.
export function tupleTail(fields: Field[]): Type[] {
  return fields
    .filter((f) => /^-\d+$/.test(f.name))
    .toSorted((a, b) => Number(a.name)! - Number(b.name)!)
    .map((f) => f.type);
}

// The values an integer type holds.
export function range(t: Integer): [bigint, bigint] {
  const { bits, signed } = integerInfo(t);
  return signed
    ? [-(1n << BigInt(bits - 1)), (1n << BigInt(bits - 1)) - 1n]
    : [0n, (1n << BigInt(bits)) - 1n];
}

// `null` is the empty Option: `T | null`, `T | undefined` and `x?: T` are all a union holding
// it, which flattening keeps from nesting.
// `never` is the type of an expression that never finishes, like a throw expression; it fits
// anywhere, and a union drops it.
// One part a type turned on when it didn't fit another, as a catalog key and its arguments.
export type FitReason = { key: string; args: string[] };
// A `FitReason`, with the pair of types to look into next when the part is one that doesn't fit.
type FitStep = { key: string; args: string[]; from?: Type; to?: Type };

export type Type =
  | Numeric
  | "boolean"
  | "void"
  | "null"
  | "never"
  | "string"
  | "bigint"
  | "symbol"
  | ObjectType
  | ClassType
  | InterfaceType
  | ParamType
  | LiteralType
  | PatternType
  | BrandType
  | UnionType
  | RefType
  | ClosureType
  | FunctionType
  | ArrayType
  | FixedType
  | MapType
  | VariantType
  | GeneratorType
  | PointerType
  | FutureType
  | HandleType
  | InteriorType
  | SharedType
  | BlockType
  | DynType
  | RegexType
  | RecursiveType
  | UnknownType;

// What a type's record holds.
export type TypeRecord =
  | ObjectRecord
  | ClassRecord
  | InterfaceRecord
  | ParamRecord
  | LiteralRecord
  | PatternRecord
  | BrandRecord
  | UnionRecord
  | RefRecord
  | ClosureRecord
  | FunctionRecord
  | ArrayRecord
  | FixedRecord
  | MapRecord
  | VariantRecord
  | GeneratorRecord
  | PointerRecord
  | FutureRecord
  | HandleRecord
  | InteriorRecord
  | SharedRecord
  | BlockRecord
  | DynRecord
  | RegexRecord
  | RecursiveRecord
  | UnknownRecord;

// The record a type of `T` has, from its brand's tag: a type that isn't a primitive is its
// record's index in its program's arena, from 22 up, since 1 to 21 are the primitives' ids.
export type RecordOf<T> = T extends ObjectType
  ? ObjectRecord
  : T extends ClassType
    ? ClassRecord
    : T extends InterfaceType
      ? InterfaceRecord
      : T extends ParamType
        ? ParamRecord
        : T extends LiteralType
          ? LiteralRecord
          : T extends PatternType
            ? PatternRecord
            : T extends BrandType
              ? BrandRecord
              : T extends UnionType
                ? UnionRecord
                : T extends RefType
                  ? RefRecord
                  : T extends ClosureType
                    ? ClosureRecord
                    : T extends FunctionType
                      ? FunctionRecord
                      : T extends ArrayType
                        ? ArrayRecord
                        : T extends FixedType
                          ? FixedRecord
                          : T extends MapType
                            ? MapRecord
                            : T extends VariantType
                              ? VariantRecord
                              : T extends GeneratorType
                                ? GeneratorRecord
                                : T extends PointerType
                                  ? PointerRecord
                                  : T extends FutureType
                                    ? FutureRecord
                                    : T extends HandleType
                                      ? HandleRecord
                                      : T extends InteriorType
                                        ? InteriorRecord
                                        : T extends SharedType
                                          ? SharedRecord
                                          : T extends BlockType
                                            ? BlockRecord
                                            : T extends DynType
                                              ? DynRecord
                                              : T extends RegexType
                                                ? RegexRecord
                                                : T extends RecursiveType
                                                  ? RecursiveRecord
                                                  : T extends UnknownType
                                                    ? UnknownRecord
                                                    : never;

// The name a `[Symbol.iterator]` method takes, which no identifier or member read can spell.
export const ITERATOR = "[Symbol.iterator]";
// The name a `[Symbol.asyncIterator]` method takes, which `for await` over its class calls.
export const ASYNC_ITERATOR = "[Symbol.asyncIterator]";

// The name a class's `[Symbol.dispose]` method takes, its disposer, which runs when an instance is
// dropped and which no call can name.
export const DISPOSE = "[Symbol.dispose]";

// The name a class's `[Symbol.asyncDispose]` method takes, its async disposer, which an
// `await using` declaration awaits where its scope ends and which no call can name.
export const ASYNC_DISPOSE = "[Symbol.asyncDispose]";

// The field an instance with a disposer keeps its liveness in: `new` sets it once the constructor
// returns, and the drop clears it as it calls the disposer, so an instance never finished, or
// moved away, is not disposed. A private name no source can spell, as `EMBEDDED` is.
export const LIVE = "#not disposed";

// The field a class extending Map or Set holds its collection in: a private name no source can
// spell, so printing and JSON leave it out.
export const EMBEDDED = "#embedded base";

// A Map's and a Set's methods.
export const MAP_METHODS = new Set([
  "set",
  "get",
  "has",
  "delete",
  "clear",
  "update",
  "getOrInsert",
  "getOrInsertComputed",
  "keys",
  "values",
  "entries",
  "forEach",
]);
// ES2025's methods combining two Sets, and the prelude helper the checker calls for each.
export const SET_OPERATIONS: Record<string, string> = {
  union: "collection union",
  intersection: "collection intersection",
  difference: "collection difference",
  symmetricDifference: "collection symmetric difference",
  isSubsetOf: "collection is subset of",
  isSupersetOf: "collection is superset of",
  isDisjointFrom: "collection is disjoint from",
};
export const SET_METHODS = new Set([
  "add",
  "has",
  "delete",
  "clear",
  "keys",
  "values",
  "entries",
  "forEach",
  ...Object.keys(SET_OPERATIONS),
]);

// The ids the primitives key tables by, below every type record's.
const PRIMITIVES: Extract<Type, string>[] = [
  "i8",
  "i16",
  "i32",
  "i64",
  "i128",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "u128",
  "usize",
  "f32",
  "f64",
  "boolean",
  "void",
  "null",
  "never",
  "string",
  "bigint",
  "symbol",
];
function primitiveIds(): Map<string, usize> {
  let ids = new Map<string, usize>();
  for (let i = 0; i < PRIMITIVES.length; i++)
    ids.set(PRIMITIVES[i]!, (i + 1) as usize);
  return ids;
}
const PRIMITIVE_IDS = primitiveIds();

// The id a type keys a table by: a primitive's reserved one, or the type itself.
export function idOf(t: usize | string): usize {
  return typeof t === "string" ? PRIMITIVE_IDS.get(t)! : t;
}

export const literalText = (v: string | bigint | boolean): string =>
  typeof v === "string" ? v : typeof v === "bigint" ? `${v}` : `${v}`;

// The type an id keys.
const typeAt = (id: usize): Type =>
  id <= PRIMITIVES.length ? PRIMITIVES[id - 1]! : (id as Exclude<Type, string>);

// A `Map` from types, keyed by their ids.
export class TypeMap<K extends Type, V> {
  private keyed = new IdSet();
  private held: V[] = [];

  constructor(entries?: (readonly [K, V])[]) {
    if (entries !== undefined) {
      let a = entries!;
      a.reverse();
      while (a.length > 0) {
        const [type, value] = a.pop()!;
        this.set(type, value);
      }
    }
  }

  get size(): usize {
    return this.keyed.size;
  }

  get(type: K): V | undefined {
    const place = this.keyed.find(idOf(type));
    if (place === 0) return undefined;
    return this.held[place - 1]!.clone() as V;
  }

  getRef(type: K): Ref<V> | undefined {
    const place = this.keyed.find(idOf(type));
    if (place === 0) return undefined;
    return this.held[place - 1]!;
  }

  has(type: K): boolean {
    return this.keyed.has(idOf(type));
  }

  set(this: Mut<this>, type: K, value: V): Mut<this> {
    const place = this.keyed.add(idOf(type));
    if (place > this.held.length) this.held.push(value);
    else this.held[place - 1] = value;
    return this;
  }

  delete(this: Mut<this>, type: K): boolean {
    const place = this.keyed.remove(idOf(type));
    if (place > 0) this.held.splice((place - 1) as i64, 1);
    return place > 0;
  }

  clear(this: Mut<this>): void {
    this.keyed = new IdSet();
    this.held = [];
  }

  // Takes out every entry but the first `count`.
  keep(this: Mut<this>, count: usize): void {
    this.keyed.keep(count);
    this.held.splice(count as i64);
  }

  *keys(): IterableIterator<K> {
    for (let i: usize = 0; i < this.held.length; i++)
      yield typeAt(this.keyed.at(i + 1)) as K;
  }

  *values(): IterableIterator<V> {
    for (let i: usize = 0; i < this.held.length; i++)
      yield this.held[i]!.clone() as V;
  }

  *entries(): IterableIterator<[K, V]> {
    for (let i: usize = 0; i < this.held.length; i++)
      yield [typeAt(this.keyed.at(i + 1)) as K, this.held[i]!.clone() as V];
  }

  [Symbol.iterator](): IterableIterator<[K, V]> {
    return this.entries();
  }

  forEach(each: (value: V, type: K) => void): void {
    for (let i: usize = 0; i < this.held.length; i++)
      each(this.held[i]!.clone() as V, typeAt(this.keyed.at(i + 1)) as K);
  }
}

// A `Set` of types, keyed by their ids.
export class TypeSet<K extends Type> {
  private table = new IdSet();

  constructor(types?: K[]) {
    if (types !== undefined) {
      let a = types!;
      a.reverse();
      while (a.length > 0) this.add(a.pop()!);
    }
  }

  get size(): usize {
    return this.table.size;
  }

  has(type: K): boolean {
    return this.table.has(idOf(type));
  }

  add(this: Mut<this>, type: K): Mut<this> {
    this.table.add(idOf(type));
    return this;
  }

  delete(this: Mut<this>, type: K): boolean {
    return this.table.remove(idOf(type)) > 0;
  }

  clear(this: Mut<this>): void {
    this.table = new IdSet();
  }

  *values(): IterableIterator<K> {
    for (const id of this.table.ids()) yield typeAt(id) as K;
  }

  [Symbol.iterator](): IterableIterator<K> {
    return this.values();
  }

  forEach(each: (type: K) => void): void {
    for (const id of this.table.ids()) each(typeAt(id) as K);
  }
}

// `Atomic<T>`, `Lock<T>`, `RwLock<T>` and `Cell<T>`: a value changed through a shared reference,
// so a `const` or a `Ref` can still change what it holds. An Atomic and a Cell are laid out as
// what they hold, a Lock and an RwLock as a lock word, then what they hold.
export type InteriorRecord = {
  kind: "interior";
  which: "Atomic" | "Lock" | "RwLock" | "Cell";
  of: Type;
  fields: Field[];
};
export type InteriorType = Brand<usize, "interior">;

// Whether an interior type is laid out as a lock word, then what it holds.
export const isLock = (r: Ref<InteriorRecord>) =>
  r.which === "Lock" || r.which === "RwLock";

// `shared<T>`: a counted pointer to a block holding the count, a lock word and the value, so
// every clone is the same value, read and changed from any thread.
// `shared<T>` counts its owners atomically for every thread; `Rc<T>` counts them for one, and
// `Weak<T>` reaches an Rc's value without keeping it alive.
export type SharedRecord = {
  kind: "shared";
  which: "shared" | "Rc" | "Weak";
  of: Type;
  fields: Field[];
};
export type SharedType = Brand<usize, "shared">;

// `Dyn<I>`: a value of any type implementing interface I, owned in a heap block, with a vtable
// of what that type does: drop it, clone it, and each of I's members.
// A stored callable written with other parameter names is its own DynType, `shown` as written,
// for the same interface and key, which `lower` gives.
export type DynRecord = {
  kind: "dyn";
  of: InterfaceType;
  fields: Field[];
  shown?: string;
  // The fewest arguments a call of a callable takes, as this spelling of it was written.
  least?: usize;
};
export type DynType = Brand<usize, "dyn">;

// `Semaphore`, its `Permit` and `Channel<T>`: each a pointer to a counted block in the runtime,
// which tasks wait on without holding a thread. A Permit holds a count on its Semaphore. An
// `AbortController` and its `AbortSignal`s are handles to one block.
// A FileJob is a file read or write handed to the runtime's blocking pool.
// A JsValue is a value of the JS engine, which Fish holds without knowing its type.
// A FileDescriptor is an open file's descriptor, closed when its last count goes.
// A TaskGroup is the handle a `taskGroup` closure spawns through, and a TaskScope the awaiter's
// handle to the same block, whose drop before the group is over aborts the group's signal.
// `Held`, which no program names, owns the temporaries a match's subject was made from while its
// arms pause: `of` holds each type they may have.
export type BlockRecord = {
  kind: "block";
  which:
    | "Semaphore"
    | "Permit"
    | "Channel"
    | "AbortController"
    | "AbortSignal"
    | "TcpListener"
    | "TcpStream"
    | "UnixListener"
    | "UnixStream"
    | "UdpSocket"
    | "FileJob"
    | "JsValue"
    | "FileDescriptor"
    | "TaskGroup"
    | "TaskScope"
    | "Held";
  of: Type;
  fields: Field[];
};
export type BlockType = Brand<usize, "block">;

// The futures a Semaphore's and a Channel's methods give, and a `sleep` given a signal, polled by
// the runtime: each frame holds its state, a count on the block (or a sleep's deadline), and for
// `send` the value going in. One given an AbortSignal ends with a count on it and whether it is
// waiting on it, and throws the `AbortError` it is given. `leafOf` names each one's method and
// what it carries.
export type Leaf =
  | "acquire"
  | "send"
  | "receive"
  | "sleep"
  | "bind"
  | "connect"
  | "accept"
  | "read"
  | "write"
  | "sendTo"
  | "receiveFrom"
  | "udpConnect"
  | "readFile"
  | "writeFile"
  | "timerNext"
  | "jsAwait"
  | "next";

// A spawned task's `JoinHandle<T>`: what its future gives and may throw, awaited like it. A
// counted pointer to the task; dropping it detaches the task.
// `joined` marks what `handle.join()` gives: the same task, awaited so that its panic is thrown as
// the TaskPanic `panic` rather than panicking its awaiter.
export type HandleRecord = {
  kind: "handle";
  gives: Type;
  throws?: Type;
  fields: Field[];
  joined?: { base: HandleType; panic: Type };
};
export type HandleType = Brand<usize, "handle">;

// An async function's future, a `Promise<T>`: what it gives once awaited, what it may throw,
// its parameters, which say what it borrows, and the frame its state lives in, as a
// generator's. Polled where it lives and never moved after its first poll. One per async
// instance, so `===` is nominal identity; it has no properties. `finalizes` marks one that can
// stop inside a `try` with a `finally`, which a cancel there runs.
export type FutureRecord = {
  kind: "future";
  name: string;
  gives: Type;
  throws?: Type;
  fields: Field[];
  params: Field[];
  frame: Field[];
  concrete: boolean;
  finalizes?: true;
};
export type FutureType = Brand<usize, "future">;

// `sleep(ms)`'s future: its state, then the delay, then the deadline the runtime sets.
export const SLEEP = 22 as FutureType;

// A future awaiting several at once in its task, made for one `Promise.all` or `Promise.race`
// call: `all` gives each one's value as a tuple, `race` the first to settle's. Its frame is its
// state, then for each future the future, its value, and how far it got: 0 not yet polled, 1
// waiting, 2 done. A future giving nothing gives null here.
// Over an array of `Promise<T>` values, `array` is its type, and the frame holds the array, the
// values and a flag per future instead. `aggregate` is the AggregateError an `any` throws when
// every future fails.
// `select` is a race whose value says which future won; `signals` marks the AbortSignals in its
// list, each waited on as a sleep that never ends unless the signal aborts.
export type Combined = {
  kind: "all" | "race" | "allSettled" | "any" | "select";
  futures: (FutureType | HandleType | DynType)[];
  array?: ArrayType;
  // What each of the array's futures gives as written, whose refinements `array` has lost.
  given?: Type;
  aggregate?: ClassType;
  signals?: boolean[];
  at: { start: usize; end: usize };
};

// `yieldNow()`'s future, which is pending once, then done.
export const YIELD_NOW = 23 as FutureType;

// A raw pointer, `Ptr<T>` or `MutPtr<T>`: an address the borrow checker doesn't follow, used
// only inside `unsafe`. It copies like a number and owns nothing.
export type PointerRecord = {
  kind: "pointer";
  to: Type;
  mutable: boolean;
  fields: Field[];
};
export type PointerType = Brand<usize, "pointer">;

// A regex: its pattern and flags, which fix what each capture may hold. Its value points at a
// compiled program that never changes, so it copies freely and needs no drop.
// `source` is how JavaScript shows the pattern; `pattern` what is matched, which differ only for
// a `new RegExp` whose string held a `/` or a line terminator.
export type RegexRecord = {
  kind: "regex";
  source: string;
  pattern: string;
  flags: string;
  captures: { name: string | undefined; optional: boolean }[];
  fields: Field[];
  any?: true;
};
export type RegexType = Brand<usize, "regex">;

// The `RegExp` annotation: any regex. A parameter of it is an implicit type parameter, so each
// instance knows its regex; elsewhere it holds one whose pattern isn't known there.
export const ANY_REGEX = 24 as RegexType;

// Where a type leads back to itself, as `next` does in `type Node = { next: Node | null }`: a
// pointer to a block holding `of`, the type it stands for, which is set once that is made. It
// is that type everywhere but in its layout, and every walk over types stops at it.
// `args` are the alias's type arguments, so one made from type parameters is remade for what
// they stand for.
export type RecursiveRecord = {
  kind: "recursive";
  name: string;
  args: Type[];
  of: Type;
  fields: Field[];
  // Set on the pointer a union's large member is laid out as, which only codegen meets.
  boxed?: true;
};
export type RecursiveType = Brand<usize, "recursive">;

// A generator: what it yields, its parameters, which say what it borrows, and the frame its
// state lives in, filled once the body is checked. It has no properties, so `fields` stays
// empty. One per generator instance, so `===` is nominal identity. An async one's `next()` gives
// a future, and its body may await between yields. `throws` is what advancing it may throw, and
// `sends` what `next(x)` gives the `yield` it resumes at. `finalizes` marks one that can stop
// inside a `try` with a `finally`, which a drop there, or a cancel at an `await`, runs (for an async
// one, leaving a `for await` loop over it does and a drop doesn't), and
// `readsLate` one whose drop then reads what the generator borrows, and whether `return()` ends it.
// `throwsLate` is where a `finally` that `return()` runs may throw, or jump out to code that may.
export type GeneratorRecord = {
  kind: "generator";
  name: string;
  yields: Type;
  fields: Field[];
  params: Field[];
  frame: Field[];
  concrete: boolean;
  async?: boolean;
  throws?: Type;
  sends?: Type;
  returns?: Type;
  finalizes?: true;
  readsLate?: LateReads;
  throwsLate?: Span;
};
export type GeneratorType = Brand<usize, "generator">;
// `goingOn` is a generator with a `finally` that can jump out to more of its code.
export type LateReads = "ending" | "goingOn";

export const INTERIORS = new Set(["Atomic", "Lock", "RwLock", "Cell"]);

// A short name for what `description` describes, the same in every program that has it: six
// base-36 digits of its 64-bit FNV-1a hash over UTF-8, so every build names an instance alike.
export function digest(description: string): string {
  return fullDigest(description).slice(-6);
}

// A symbol with each type argument list longer than this written as a hash of it: a generic
// class made from a structural type spells its fields in its name, which every method's symbol
// and frame name repeats.
export const LONGEST_ARGUMENTS: usize = 160;

export function shortened(name: string): string {
  if (name.length <= LONGEST_ARGUMENTS) return name;
  let out = "";
  let depth = 0;
  let from = 0;
  let inText = false;
  // By code unit, so no one-character string is made for each.
  for (let i = 0; i < name.length; i++) {
    const c = name.charCodeAt(i);
    // A literal type's text may hold `<` or `>`, as a function type's arrow holds `>`.
    if (c === 34) inText = !inText;
    else if (inText && c === 92) i++;
    if (inText || c === 34) continue;
    if (c === 60) {
      if (depth === 0) {
        out += name.slice(from as i64, (i + 1) as i64);
        from = i + 1;
      }
      depth++;
    } else if (c === 62 && depth > 0 && name.charCodeAt(i - 1) !== 61) {
      depth--;
      if (depth === 0) {
        const inner = name.slice(from as i64, i as i64);
        out += inner.length > LONGEST_ARGUMENTS ? `#${digest(inner)}` : inner;
        from = i;
      }
    }
  }
  return out + name.slice(from as i64);
}

// An instance's symbol without the digest telling it from its body's other instances, or what
// follows it. A digest standing for a class's type arguments stays.
export function undigested(symbol: string): string {
  return symbol.replace(/(?<!<)#.*$/, "");
}

// All 64 bits of `digest`'s hash, as up to 13 base-36 digits: for names a big module makes so many
// of that six digits would collide.
export function fullDigest(description: string): string {
  // The hash in four 16-bit limbs, lowest first, so every step is exact both as a double and as
  // an i64, with no bigint made per byte. FNV's prime is 2^40 + 0x1b3.
  let a0: i64 = 0x2325;
  let a1: i64 = 0x8422;
  let a2: i64 = 0x9ce4;
  let a3: i64 = 0xcbf2;
  for (const b of new TextEncoder().encode(description)) {
    a0 = a0 ^ (b as i64);
    const s0 = a0 * 0x1b3;
    const s1 = a1 * 0x1b3 + (s0 >> 16);
    const s2 = a2 * 0x1b3 + (s1 >> 16) + ((a0 & 0xff) << 8);
    const s3 = a3 * 0x1b3 + (s2 >> 16) + (a0 >> 8) + ((a1 & 0xff) << 8);
    a0 = s0 & 0xffff;
    a1 = s1 & 0xffff;
    a2 = s2 & 0xffff;
    a3 = s3 & 0xffff;
  }
  // Base 36 by long division of the limbs, highest first.
  let limbs: i64[] = [a3, a2, a1, a0];
  let digits = "";
  while (limbs.some((l) => l !== 0)) {
    let rest: i64 = 0;
    for (let i: usize = 0; i < 4; i++) {
      const at = rest * 65536 + limbs[i]!;
      limbs[i] = (at - (at % 36)) / 36;
      rest = at % 36;
    }
    digits = "0123456789abcdefghijklmnopqrstuvwxyz".charAt(rest) + digits;
  }
  return digits === "" ? "0" : digits;
}

// The number a kept key holds from the mark at `at`, and where the mark closing it is.
function numberAt(key: string, at: usize): [usize, usize] {
  let n: usize = 0;
  let end = at + 1;
  for (
    let c = key.charCodeAt(end);
    c >= 48 && c <= 57;
    c = key.charCodeAt(end)
  ) {
    n = n * 10 + ((c - 48) as usize);
    end += 1;
  }
  return [n, end];
}

// One program's types: the tables its types are interned in, so `===` is identity within it, and
// the operations over them. Each compilation makes its own, so no type of one meets another's.
// The first type id a record has; 1 to 21 are the primitives'.
const FIRST_ID: usize = 22;

// The number of each module constant's key, which `Typing.keyTexts` starts with.
function constantNumbers(): TypeMap<Exclude<Type, string>, usize> {
  let out = new TypeMap<Exclude<Type, string>, usize>();
  out.set(SLEEP, 1);
  out.set(YIELD_NOW, 2);
  out.set(ANY_REGEX, 3);
  return out;
}

// The fewest arguments a signature of `count` parameters takes: those before its last ones whose
// names end in '?', which a call may leave out.
export function leastArgs(names: Ref<string[]>, count: usize): usize {
  let least = count;
  while (least > 0 && least <= names.length && names[least - 1]!.endsWith("?"))
    least--;
  return least;
}

// What one question about a type found for each it was asked of, kept in an RwLock so a method
// that only reads the types can add to it safely across worker threads.
class Answers {
  private kept: RwLock<TypeMap<Exclude<Type, string>, boolean>> = new RwLock(
    new TypeMap<Exclude<Type, string>, boolean>(),
  );

  of(t: Exclude<Type, string>, find: () => boolean): boolean {
    const was = this.kept.read((known) => known.get(t));
    if (was !== undefined) return was;
    const found = find();
    this.kept.update((known) => {
      known.set(t, found);
    });
    return found;
  }

  forget(): void {
    this.kept.update((known) => {
      known.clear();
    });
  }

  clone(): Answers {
    const copy = new Answers();
    const entries = this.kept.read((known) => {
      let out: [Exclude<Type, string>, boolean][] = [];
      known.forEach((v, k) => out.push([k, v]));
      return out;
    });
    copy.kept.update((known) => {
      for (const [k, v] of entries) known.set(k, v);
    });
    return copy;
  }
}

const SPLITMIX_INC: u64 = 0x9e3779b97f4a7c15;
const SPLITMIX_M1: u64 = 0xbf58476d1ce4e5b9;
const SPLITMIX_M2: u64 = 0x94d049bb133111eb;
const FNV_OFFSET: u64 = 0xcbf29ce484222325;
const FNV_PRIME: u64 = 0x100000001b3;

// SplitMix64 step used to draw deterministic field permutations when layout shuffling is active.
function splitmix64(state: u64): [u64, u64] {
  const next = state.wrappingAdd(SPLITMIX_INC);
  let z = next;
  z = (z ^ (z >> (30 as u64))).wrappingMul(SPLITMIX_M1);
  z = (z ^ (z >> (27 as u64))).wrappingMul(SPLITMIX_M2);
  return [next, z ^ (z >> (31 as u64))];
}

// Hashes a layout seed together with a struct's field names so the same fields under the same seed
// always produce the same stored order, regardless of type-id assignment order.
function layoutOrderSeed(seed: u64, fields: Ref<Field[]>): u64 {
  let h: u64 = seed ^ FNV_OFFSET;
  for (const f of fields) {
    for (let i: usize = 0; i < f.name.length; i++) {
      h = (h ^ (f.name.charCodeAt(i) as u64)).wrappingMul(FNV_PRIME);
    }
    h = (h ^ (0xff as u64)).wrappingMul(FNV_PRIME);
  }
  return h;
}

// Fisher-Yates permutation of 0..fields.length-1 where `order[slot]` is the logical field index.
function shuffledOrder(seed: u64, fields: Ref<Field[]>): usize[] {
  const n = fields.length;
  let order: usize[] = [];
  for (let i: usize = 0; i < n; i++) order.push(i);
  let state = layoutOrderSeed(seed, fields);
  for (let i: usize = n - 1; i > 0; i--) {
    const [next, rand] = splitmix64(state);
    state = next;
    const j = (rand % ((i + 1) as u64)) as usize;
    const tmp = order[i]!;
    order[i] = order[j]!;
    order[j] = tmp;
  }
  return order;
}

export class Typing {
  // Per-typing name interner for field names, symbols, and compiler identifiers.
  names: NameInterner = new NameInterner();
  // Cached NameId -> logical field index maps per type, cleared when type records change.
  private fieldNameIndex = new TypeMap<Exclude<Type, string>, NameMap<usize>>();
  // Optional seed for shuffled-layout test mode; undefined uses size/alignment optimal order.
  layoutSeed?: u64;
  // Cached physical-to-logical field orders populated before codegen (empty during checking).
  layoutOrders = new TypeMap<Exclude<Type, string>, usize[]>();
  // Whether a generic definition that each instance can check instead is being checked, where a
  // type parameter bounded by values, as `K extends "a" | "b"`, is left open for type functions
  // rather than read as its bound's union.
  openWithin: boolean = false;
  // Every record of this program, the one for type id N at N - FIRST_ID: the module constants'
  // first, then those this program makes. An array rather than a map, so a record can be lent.
  private arena: TypeRecord[] = [
    {
      kind: "future",
      name: "sleep",
      gives: "void",
      fields: [],
      params: [],
      frame: [
        { name: "state", type: "i32" },
        { name: "deadline", type: "i64" },
      ],
      concrete: true,
    },
    {
      kind: "future",
      name: "yieldNow",
      gives: "void",
      fields: [],
      params: [],
      frame: [{ name: "state", type: "i32" }],
      concrete: true,
    },
    {
      kind: "regex",
      source: "",
      pattern: "",
      flags: "",
      captures: [],
      fields: [],
      any: true,
    },
  ];

  // The record a type that isn't a primitive stands for, which its changes are made through.
  rec<T extends Exclude<Type, string>>(t: T): RecordOf<T> {
    return copyRecord(this.arena[(t as usize) - FIRST_ID]!) as RecordOf<T>;
  }

  // `rec` without the copy, which natively is a deep copy of the record on every call; for reads
  // that don't outlive a change to the typing.
  recRef(this: Ref<this>, t: Exclude<Type, string>): Ref<TypeRecord> {
    return this.arena[(t as usize) - FIRST_ID]!;
  }

  // `recRef` for a type whose kind its brand says, so its fields read without a test of the kind.
  recClass(this: Ref<this>, t: ClassType): Ref<ClassRecord> {
    const r = this.recRef(t);
    assert(r.kind === "class");
    return r;
  }

  recUnion(this: Ref<this>, t: UnionType): Ref<UnionRecord> {
    const r = this.recRef(t);
    assert(r.kind === "union");
    return r;
  }

  recLiteral(this: Ref<this>, t: LiteralType): Ref<LiteralRecord> {
    const r = this.recRef(t);
    assert(r.kind === "literal");
    return r;
  }

  // Gives a generator's or a future's type the fields its frame holds, once its body is checked.
  setFrame(
    this: Mut<this>,
    t: GeneratorType | FutureType,
    frame: Field[],
  ): void {
    const r = this.rec(t);
    if (r.kind === "generator")
      this.arena[(t as usize) - FIRST_ID] = { ...r, frame };
    else if (r.kind === "future")
      this.arena[(t as usize) - FIRST_ID] = { ...r, frame };
    this.recordsChanged();
  }

  // Marks a class as standing for a Rust type.
  setRust(this: Mut<this>, t: ClassType, rust: RustClass): void {
    const r = this.rec(t);
    this.arena[(t as usize) - FIRST_ID] = { ...r, rust };
    this.recordsChanged();
  }

  // Updates the record of a type that isn't a primitive.
  setRec<T extends Exclude<Type, string>>(
    this: Mut<this>,
    t: T,
    record: RecordOf<T>,
  ): void {
    this.arena[(t as usize) - FIRST_ID] = record;
    this.settled.clear();
    this.recordsChanged();
  }

  // These read every record a type reaches, so a change to any record forgets what they found.
  private recordsChanged(this: Mut<this>): void {
    this.copyKnown.forget();
    this.mutKnown.forget();
    this.moveKnown.forget();
    this.lateKnown.forget();
    this.changeKnown.forget();
    this.homeKnown.forget();
    this.interiorKnown.forget();
    this.recursiveKnown.forget();
    if (this.pairsKnown.size > 0) this.pairsKnown.clear();
    this.splitKnown.forget();
    this.apartKnown.forget();
    this.refCache.forget();
    if (this.unionMemberSets.size > 0) this.unionMemberSets.clear();
    if (this.membersForCache.size > 0) this.membersForCache.clear();
    if (this.loweredBrands.size > 0) this.loweredBrands.clear();
    if (this.loweredBrandsPatterns.size > 0) this.loweredBrandsPatterns.clear();
    if (this.fieldNameIndex.size > 0) this.fieldNameIndex.clear();
  }

  // The record of a type that isn't a primitive, or undefined for a primitive or no type.
  recOf<T extends Type>(t: T | undefined): RecordOf<T> | undefined {
    return t === undefined || typeof t === "string"
      ? undefined
      : this.rec(t as Exclude<T, string>);
  }

  // A record's kind, read without copying the record out.
  kindOf(t: Exclude<Type, string>): TypeRecord["kind"];
  kindOf(t: Type | undefined): TypeRecord["kind"] | undefined;
  kindOf(t: Type | undefined): TypeRecord["kind"] | undefined {
    return t === undefined || typeof t === "string"
      ? undefined
      : this.recRef(t).kind;
  }

  // Whether a hole of type `t` takes `text`: any text for a string, the text a number of that type
  // prints as for a number type, a literal's own text, or for a union, what any member takes.
  textFits(text: string, t: Type): boolean {
    if (t === "string") return true;
    if (t === "boolean") return text === "true" || text === "false";
    // A number's text must be what that number prints as, so `-0` and `01` aren't integers.
    if (isInteger(t)) {
      if (!/^-?(0|[1-9]\d*)$/.test(text) || text === "-0") return false;
      const { bits, signed } = integerInfo(t);
      const neg = text.startsWith("-");
      let n = 0n;
      for (let i: usize = neg ? 1 : 0; i < text.length; i++)
        n = n * 10n + BigInt(text.charCodeAt(i) - 48);
      if (neg) n = -n;
      return signed
        ? n >= -(1n << BigInt(bits - 1)) && n < 1n << BigInt(bits - 1)
        : n >= 0n && n < 1n << BigInt(bits);
    }
    // As TypeScript's `${number}`: any text JavaScript reads as a finite number.
    if (isFloat(t)) {
      if (text.trim() === "") return false;
      const num = Number(text);
      return num !== null && num - num === 0;
    }
    if (typeof t === "string") return false;
    const r = this.rec(t);
    if (r.kind === "literal")
      return r.owner === undefined && literalText(r.value) === text;
    if (r.kind === "union")
      return r.members.some((m) => this.textFits(text, m));
    if (r.kind === "pattern") return this.holesFit(text, r.quasis, r.holes);
    return false;
  }

  // Whether text is of the template literal type with these pieces and holes.
  holesFit(text: string, quasis: Ref<string[]>, holes: Ref<Hole[]>): boolean {
    const parts = splitTemplate(text, quasis);
    return (
      parts !== undefined &&
      parts.every((p, i) => this.textFits(p, holes[i as usize]!))
    );
  }

  // Whether a type is an Option: a union one of whose members is the empty value.
  isOption(t: Type): t is UnionType {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return r.kind === "union" && r.members.includes("null");
  }

  // Whether a type is an Option of a reference a check left several members, or one it lends
  // mutably. Only a copy laid out as those members could be read as that, which nothing keeps
  // while the Option may be empty, so what holds one is read as declared.
  widelyLent(t: Type): boolean {
    const ref = this.optionRef(t);
    if (ref === undefined) return false;
    return this.rec(ref).mutable || this.kindOf(this.rec(ref).to) === "union";
  }

  // The reference a `Ref<T> | null` holds when it isn't empty.
  optionRef(t: Type | undefined): RefType | undefined {
    if (t === undefined || !this.isOption(t)) return undefined;
    const r = this.recUnion(t);
    if (r.members.length !== 2) return undefined;
    const ref = r.members.find((m) => m !== "null")!;
    return this.kindOf(ref) === "ref" ? (ref as RefType) : undefined;
  }

  // What a type is read as through a shared reference, which lends nothing mutably: a `Mut`, or
  // an Option of one, is a `Ref` there.
  readShared(this: Mut<this>, t: Type): Type {
    const option = this.optionRef(t);
    const ref =
      option ?? (this.kindOf(t) === "ref" ? (t as RefType) : undefined);
    if (ref === undefined) return t;
    const { to, mutable, life } = this.rec(ref);
    if (!mutable) return t;
    const lent = this.refType(to, false, life);
    return option !== undefined ? this.unionType([lent, "null"]) : lent;
  }

  // The shape a JS handle's declaration gives it, when it has one.
  jsShape(t: Type): InterfaceType | ObjectType | undefined {
    const r = this.recOf(t);
    if (
      r?.kind !== "block" ||
      r.which !== "JsValue" ||
      typeof r.of === "string"
    )
      return undefined;
    const kind = this.kindOf(r.of);
    return kind === "interface" || kind === "object"
      ? (r.of as InterfaceType | ObjectType)
      : undefined;
  }

  // A JsValue a program holds without knowing its type, not a package's handle of a known shape.
  isPlainJs(t: Type) {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return r.kind === "block" && r.which === "JsValue" && r.of === "void";
  }

  // The same, or a reference to one.
  holdsPlainJs(t: Type) {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return this.isPlainJs(r.kind === "ref" ? r.to : t);
  }

  thrownBy(f: FutureType | HandleType | DynType): Type | undefined {
    const r = this.rec(f);
    return r.kind === "dyn" ? this.promiseThrows(f) : r.throws;
  }

  // The part of a type that keeps `===` from comparing its values, or undefined when every part
  // compares: primitives, strings and literals, and objects, tuples, arrays and unions of them. A
  // class compares through its `equals`, and a data enum when it derives Eq; `eq` says which do.
  /** @throws {CompileError} */
  unequal(t: Type, eq: TypePred): Type | undefined {
    let seen = new TypeSet<Type>();
    return this.unequalIn(t, eq, seen);
  }

  // Walked with a stack, in the order a recursive walk would take, so `eq` is called rather than
  // handed on, which would make another instance of this method for each closure handed on.
  /** @throws {CompileError} */
  private unequalIn(
    start: Type,
    eq: TypePred,
    seen: Mut<TypeSet<Type>>,
  ): Type | undefined {
    let stack: Type[] = [start];
    while (stack.length > 0) {
      const t = stack.pop()!;
      if (typeof t === "string" || seen.has(t)) continue;
      seen.add(t);
      const r = this.rec(t);
      let parts: Type[] = [];
      switch (r.kind) {
        case "brand":
        case "literal":
        case "pattern":
        case "pointer":
        // An unknown is compared only with primitives, which the comparison itself checks.
        case "unknown":
          break;
        case "ref":
          parts = [r.to];
          break;
        case "recursive":
          parts = [r.of];
          break;
        // An open type parameter is judged in each instance, where it is concrete.
        case "param":
          if (r.concrete !== undefined) parts = [r.concrete];
          break;
        case "union":
          parts = r.members.slice();
          break;
        case "array": {
          let el: Type = r.element;
          while (typeof el !== "string") {
            const er = this.recRef(el);
            if (er.kind === "brand") {
              el = er.base;
              continue;
            }
            if (
              er.kind === "param" &&
              er.concrete !== undefined &&
              er.within !== true
            ) {
              el = er.concrete;
              continue;
            }
            if (er.kind === "class" && er.soa === true) return t;
            break;
          }
          parts = [r.element];
          break;
        }
        case "fixed":
          parts = [r.element];
          break;
        case "object":
          if (r.match === true) return t;
          parts = r.fields.map((f) => f.type);
          break;
        case "class":
          if (!eq(t as ClassType)) return t;
          break;
        case "variant": {
          if (!eq(t as VariantType)) return t;
          const of = this.recOf(this.rec(t as VariantType).of);
          const members: Type[] = of?.kind === "union" ? of.members : [t];
          for (const v of members) {
            const w = this.recOf(v);
            if (w?.kind === "variant")
              for (const f of w.fields) parts.push(f.type);
          }
          break;
        }
        default:
          return t;
      }
      for (let i = parts.length; i > 0; i--) stack.push(parts[i - 1]!);
    }
    return undefined;
  }

  // The part of a type that `console.log` can't print as Node's util.inspect would, or undefined:
  // every value but handles and other runtime objects prints, a type parameter in each instance once
  // it is concrete.
  uninspectable(t: Type): Type | undefined {
    let seen = new TypeSet<Type>();
    return this.uninspectableIn(t, seen);
  }

  private uninspectableIn(t: Type, seen: Mut<TypeSet<Type>>): Type | undefined {
    if (typeof t === "string") return undefined;
    if (seen.has(t)) return undefined;
    seen.add(t);
    const r = this.rec(t);
    switch (r.kind) {
      case "brand":
        return undefined;
      case "literal":
      case "pattern":
        return undefined;
      case "ref":
        return this.uninspectableIn(r.to, seen);
      case "recursive":
        return this.uninspectableIn(r.of, seen);
      case "param":
        return r.concrete !== undefined
          ? this.uninspectableIn(r.concrete, seen)
          : undefined;
      case "union": {
        for (const m of r.members) {
          const p = this.uninspectableIn(m, seen);
          if (p !== undefined) return p;
        }
        return undefined;
      }
      // What an unknown holds prints, as nothing that doesn't goes in.
      case "unknown":
        return undefined;
      // A function prints as its name, a stored callable as the function it holds.
      case "closure":
        return undefined;
      case "dyn":
        return this.callableOf.has(r.of) ? undefined : t;
      case "array":
      case "fixed":
        return this.uninspectableIn(r.element, seen);
      case "map": {
        const parts: Type[] = r.set ? [r.key] : [r.key, r.value];
        for (const p of parts) {
          const found = this.uninspectableIn(p, seen);
          if (found !== undefined) return found;
        }
        return undefined;
      }
      case "object": {
        if (r.match === true) return t;
        for (const f of r.fields) {
          const found = this.uninspectableIn(f.type, seen);
          if (found !== undefined) return found;
        }
        return undefined;
      }
      case "class": {
        // The prelude's Error prints its cause through what ErrorLike gives.
        if (r.name === "Error" && r.generic === undefined) return undefined;
        // A JsError prints as an Error, the JS value it keeps left out.
        if (r.name === "JsError" && r.generic === undefined) return undefined;
        const base: Type[] = r.base !== undefined ? [r.base] : [];
        for (const p of [
          ...base,
          ...r.fields.filter((f) => !f.name.startsWith("#")).map((f) => f.type),
        ]) {
          const found = this.uninspectableIn(p, seen);
          if (found !== undefined) return found;
        }
        return undefined;
      }
      case "variant": {
        const of = this.recOf(r.of);
        const members: Type[] = of?.kind === "union" ? of.members : [t];
        for (const v of members) {
          const w = this.recOf(v);
          if (w?.kind !== "variant") continue;
          for (const f of w.fields) {
            const found = this.uninspectableIn(f.type, seen);
            if (found !== undefined) return found;
          }
        }
        return undefined;
      }
      default:
        return t;
    }
  }

  // The type a recursive type stands for, or the type itself.
  unfold(t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.recRef(t);
    return r.kind === "recursive" ? r.of : t;
  }

  // The types still being made that `t` is one of or holds by itself. An object's fields and a
  // union's members keep the pointer once those are made, so they are left out.
  unfinishedIn(t: Type): RecursiveType[] {
    let found: RecursiveType[] = [];
    let seen: Type[] = [];
    let stack: Type[] = [t];
    while (stack.length > 0) {
      const u = stack.pop()!;
      if (typeof u === "string" || seen.includes(u)) continue;
      seen.push(u);
      const r = this.recRef(u);
      if (r.kind === "recursive") {
        if (r.of === "never") found.push(u as RecursiveType);
      } else if (r.kind === "object") {
        if (r.tuple === true) stack.push(...r.fields.map((f) => f.type));
      } else if (r.kind === "class") {
        if (r.generic !== undefined) stack.push(...r.generic.args);
      } else if (r.kind === "interface") {
        const of = this.promised.get(u as InterfaceType);
        if (of !== undefined) stack.push(of);
        const fn = this.callableOf.get(u as InterfaceType);
        if (fn !== undefined) stack.push(fn);
        if (r.generic !== undefined) stack.push(...r.generic.args);
      } else if (r.kind !== "union") stack.push(...this.links(u));
    }
    return found;
  }

  // An enum's member widens to its enum where TypeScript widens it: a `let`, a field, a type
  // argument or a property, since the place may later hold another member.
  widenEnum(t: Type): Type {
    const r = this.recOf(t);
    if (r?.kind === "variant" && r.of !== undefined) return r.of;
    return r?.kind === "literal" &&
      r.owner !== undefined &&
      r.owner.of !== undefined
      ? r.owner.of
      : t;
  }

  // A `let` holds its literal's whole type too, as in TypeScript: `let s = "a"` is a string.
  widenLet(t: Type): Type {
    const r = this.recOf(t);
    if (
      r?.kind === "literal" &&
      r.owner === undefined &&
      typeof r.value === "string"
    )
      return "string";
    // A `let` may later hold another regex, so it holds any.
    if (r?.kind === "regex") return ANY_REGEX;
    return this.widenEnum(t);
  }

  // The type a literal's value belongs to, if Fish has it yet.
  baseOf(t: LiteralType): "i64" | "boolean" | "string" {
    const r = this.recRef(t);
    const value = r.kind === "literal" ? r.value : "";
    return typeof value === "bigint"
      ? "i64"
      : typeof value === "boolean"
        ? "boolean"
        : "string";
  }

  // Primitives, literals, references, and unions of nothing else are copied; objects,
  // instances, interface values and type parameters move. A closure copies like what it holds. A mutable reference passed on is
  // lent again rather than moved, so it copies too.
  // Whether a type is the class `c`, or a class extending it: what `instanceof c` tests.
  isSubclass(t: Type, c: Type): boolean {
    let x: ClassType | undefined =
      this.kindOf(t) === "class" ? (t as ClassType) : undefined;
    while (x !== undefined) {
      if (x === c) return true;
      x = this.recClass(x).base;
    }
    return false;
  }

  // Whether a type is an instance of the class `c` names, itself or through its bases: of any
  // instance of a generic one, which a program names without its type arguments.
  isNamed(t: Type, c: ClassType): boolean {
    const name = this.recClass(c).generic?.name;
    let x: ClassType | undefined =
      this.kindOf(t) === "class" ? (t as ClassType) : undefined;
    while (x !== undefined) {
      const r = this.recClass(x);
      if (x === c || (name !== undefined && r.generic?.name === name))
        return true;
      x = r.base;
    }
    return false;
  }

  // Whether a type is a class with a disposer, its own or a base's: an instance is moved, and
  // never copied or taken apart, so the disposer runs once on the whole of it.
  disposable(t: Type): boolean {
    let x: ClassType | undefined =
      this.kindOf(t) === "class" ? (t as ClassType) : undefined;
    while (x !== undefined) {
      const r = this.recClass(x);
      if (r.disposes === true) return true;
      x = r.base;
    }
    return false;
  }

  // Whether a value of the type is a pointer to its frame, in a block of its own: an async
  // generator's. A `next()` dropped before it finished leaves one paused at an `await`, where what
  // it holds may point anywhere into the frame, so the frame stays put when the generator moves.
  heldFrame(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return r.kind === "generator" && r.async === true;
  }

  // Whether a value of the type is a frame that moves with it: a synchronous generator's.
  movingFrame(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return r.kind === "generator" && r.async !== true;
  }

  // Whether a value of the type may own a part a pointer can lead into on the heap: an array's
  // elements, a Map's entries or a box, say. Nothing points into a string's bytes, and what is
  // shared stays while any holder does.
  ownsBuffer(t: Type): boolean {
    let seen = new TypeSet<Type>();
    let todo: Type[] = [t];
    while (todo.length > 0) {
      const u = todo.pop()!;
      if (typeof u === "string" || seen.has(u)) continue;
      seen.add(u);
      const kind = this.recRef(u).kind;
      if (
        kind === "array" ||
        kind === "map" ||
        kind === "recursive" ||
        kind === "dyn" ||
        kind === "closure" ||
        kind === "generator" ||
        kind === "future"
      )
        return true;
      if (kind === "ref" || kind === "shared" || kind === "block") continue;
      for (const l of this.links(u)) todo.push(l);
    }
    return false;
  }

  // Whether a value of the type holds one that only ever moves, a Rust handle or an instance with
  // a disposer: the compiler makes no copy of either.
  holdsMoveOnly(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.moveKnown.of(t, () =>
      this.holdsPart(
        t,
        (u) => {
          if (typeof u === "string") return false;
          const r = this.recRef(u);
          return (
            r.kind === "class" && (r.rust !== undefined || this.disposable(u))
          );
        },
        false,
        true,
      ),
    );
  }

  // Whether dropping a value of the type runs code that may read a reference it holds: a disposer,
  // or the `finally` a synchronous generator stopped inside.
  readsWhenDropped(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.lateKnown.of(t, () =>
      this.holdsPart(t, (u) => {
        if (typeof u === "string") return false;
        const r = this.recRef(u);
        return (
          (this.disposable(u) ||
            (r.kind === "generator" &&
              r.async !== true &&
              r.readsLate !== undefined)) &&
          this.holdsRef(u)
        );
      }),
    );
  }

  // Where a generator's `return()` may throw: in a `finally` of its own or of a generator it holds. An
  // async one whose body isn't checked yet may, said to at `loop`, which leaves it.
  throwsWhenClosed(t: GeneratorType, loop: Ref<Span>): Span | undefined {
    const r = this.recRef(t);
    if (r.kind !== "generator" || r.throws === undefined) return undefined;
    let at: Span | undefined = undefined;
    this.holdsPart(t, (u) => {
      if (typeof u === "string") return false;
      const r = this.recRef(u);
      if (r.kind !== "generator") return false;
      if (r.throwsLate !== undefined)
        at = { start: r.throwsLate!.start, end: r.throwsLate!.end };
      else if (this.unchecked(r)) at = { start: loop.start, end: loop.end };
      return at !== undefined;
    });
    return at;
  }

  // Whether a `for await` loop over a value of the type, left early, has something to run: an async
  // generator that can stop inside a `try` with a `finally`, one whose body isn't checked yet, or a
  // boxed one, which may hold either.
  endsWhenLeft(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return (
      r.kind === "dyn" ||
      (r.kind === "generator" &&
        r.async === true &&
        (r.finalizes === true || this.unchecked(r)))
    );
  }

  // Whether it is an async generator whose body isn't checked yet: a checked one's frame has a field.
  private unchecked(r: Ref<GeneratorRecord>): boolean {
    return r.async === true && r.frame.length === 0;
  }

  // Whether dropping a value of the type, or awaiting its async disposer, runs code that may change
  // what a `Mut` it holds refers to.
  changesWhenDropped(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.changeKnown.of(t, () => this.changesLate(t, false));
  }

  // Whether leaving a `for await` loop over it does, which runs the `finally` a drop leaves alone.
  changesWhenLeft(t: Type): boolean {
    return typeof t !== "string" && this.changesLate(t, true);
  }

  private changesLate(t: Exclude<Type, string>, left: boolean): boolean {
    return this.holdsPart(t, (u) => {
      if (typeof u === "string") return false;
      const r = this.recRef(u);
      let changes =
        r.kind === "generator" &&
        (left || r.async !== true) &&
        r.readsLate !== undefined;
      let c: ClassType | undefined =
        r.kind === "class" ? (u as ClassType) : undefined;
      while (c !== undefined) {
        const own = this.recClass(c);
        if (own.changesLate === true) changes = true;
        c = own.base;
      }
      return changes && this.holdsMut(u);
    });
  }

  // Whether such a reference may point into the frame of a future the value holds, so that is
  // dropped before the place it is in is emptied. An async generator's frame is in its own block.
  droppedAtHome(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.homeKnown.of(t, () =>
      this.holdsPart(t, (u) => {
        if (typeof u === "string") return false;
        const r = this.recRef(u);
        return r.kind === "future" && this.readsWhenDropped(u);
      }),
    );
  }

  // Whether a value holds a member of a union that leads back to itself, as it is written: a
  // pointer codegen keeps a member behind is none.
  holdsRecursive(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.recursiveKnown.of(t, () =>
      this.holdsPart(
        t,
        (u) => this.kindOf(u) === "recursive" && this.unboxed(u) === u,
      ),
    );
  }

  // Whether a copy of a value's bytes would change apart from it: a Cell, a Lock or an Atomic is
  // kept in the value itself. A union keeps a member that does behind a pointer, so it holds none.
  splits(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.splitKnown.of(t, () => {
      const r = this.recRef(t);
      if (r.kind === "interior") return true;
      if (r.kind === "param")
        return r.concrete !== undefined && this.splits(r.concrete);
      if (r.kind === "fixed") return r.size > 0 && this.splits(r.element);
      if (r.kind === "generator" || r.kind === "future")
        return r.frame.some((f) => this.splits(f.type));
      if (r.kind === "class" && r.base !== undefined && this.splits(r.base))
        return true;
      return (
        (r.kind === "class" ||
          r.kind === "object" ||
          r.kind === "closure" ||
          r.kind === "variant") &&
        r.fields.some((f) => this.splits(f.type))
      );
    });
  }

  // Whether a union keeps a member behind a pointer because its bytes can't be copied.
  keptWhole(m: Type): boolean {
    const kind = this.kindOf(this.unboxed(m));
    return (
      (kind === "object" ||
        kind === "class" ||
        kind === "interior" ||
        kind === "fixed" ||
        kind === "variant") &&
      this.splits(this.unboxed(m))
    );
  }

  // Whether a copy of a value, however deep, would change apart from it, as one owning a Cell, a
  // Lock or an Atomic would.
  changesApart(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.apartKnown.of(t, () => this.holdsInterior(t) !== undefined);
  }

  // What the questions codegen and the checker ask over and over found; `recordsChanged` empties
  // them.
  private copyKnown = new Answers();
  private mutKnown = new Answers();
  private moveKnown = new Answers();
  private lateKnown = new Answers();
  private changeKnown = new Answers();
  private homeKnown = new Answers();
  private interiorKnown = new Answers();
  private recursiveKnown = new Answers();
  private splitKnown = new Answers();
  private apartKnown = new Answers();

  isCopy(t: Type): boolean {
    if (typeof t === "string") return true;
    return this.copyKnown.of(t, () => this.copies(t));
  }

  private copies(t: Exclude<Type, string>): boolean {
    const r = this.recRef(t);
    if (
      r.kind === "literal" ||
      r.kind === "pattern" ||
      r.kind === "brand" ||
      r.kind === "ref" ||
      r.kind === "pointer" ||
      r.kind === "regex"
    )
      return true;
    // A closure copies when what it captures does, and it changes nothing through it.
    if (r.kind === "closure")
      return r.fields.every(
        (f) => this.isCopy(f.type) && !this.holdsMut(f.type),
      );
    // A parameter of a generic function type holds a generic function value, which captures nothing.
    if (r.kind === "param" && r.bound !== undefined) {
      const bound = this.recRef(r.bound);
      if (bound.kind === "function" && bound.generic !== undefined) return true;
    }
    // One bounded by a union or primitive copies when every value of its bound does, and in an
    // instance as its argument does.
    if (
      r.kind === "param" &&
      r.concrete !== undefined &&
      this.isCopy(r.concrete)
    )
      return true;
    // A fixed array copies when its elements do, as Rust's `[T; N]` does.
    if (r.kind === "fixed")
      return this.isCopy(r.element) && !this.holdsMut(r.element);
    // A tuple copies when everything in it does, as a union does.
    // A copy of a mutable reference would be a second one, so a tuple holding one moves.
    if (r.kind === "object" && r.tuple === true)
      return r.fields.every(
        (f) => this.isCopy(f.type) && !this.holdsMut(f.type),
      );
    // A class copies only when it derives Copy, and then, as Rust's derive does, only while its
    // base and every field copy, which a generic class's type arguments decide per instance.
    if (r.kind === "class" && r.copy === true)
      return (
        (r.base === undefined || this.isCopy(r.base)) &&
        r.fields.every((f) => this.isCopy(f.type) && !this.holdsMut(f.type))
      );
    return (
      r.kind === "union" &&
      r.unknown !== true &&
      r.members.every((t) => this.isCopy(t))
    );
  }

  // Whether a value of `t` holds a mutable reference anywhere, which a copy would alias.
  holdsMut(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.mutKnown.of(t, () => {
      let seen = new TypeSet<Type>();
      return this.holdsMutIn(t, seen);
    });
  }

  private holdsMutIn(t: Type, seen: Mut<TypeSet<Type>>): boolean {
    if (typeof t === "string" || seen.has(t)) return false;
    seen.add(t);
    const r = this.recRef(t);
    if (r.kind === "ref") return r.mutable;
    if (r.kind === "recursive")
      return this.holdsPart(r.of, (u) => {
        if (typeof u === "string") return false;
        const v = this.recRef(u);
        return v.kind === "ref" && v.mutable;
      });
    if (r.kind === "param")
      return r.concrete !== undefined
        ? this.holdsMutIn(r.concrete, seen)
        : r.bound !== undefined && this.holdsMutIn(r.bound, seen);
    if (r.kind === "union") {
      for (const m of r.members) if (this.holdsMutIn(m, seen)) return true;
      return false;
    }
    if (r.kind === "array" || r.kind === "fixed")
      return this.holdsMutIn(r.element, seen);
    if (r.kind === "map") return this.holdsMutIn(r.value, seen);
    if (r.kind === "variant") {
      for (const f of r.fields) if (this.holdsMutIn(f.type, seen)) return true;
      return false;
    }
    if (r.kind === "class") {
      for (const f of r.fields) if (this.holdsMutIn(f.type, seen)) return true;
      return r.base !== undefined && this.holdsMutIn(r.base, seen);
    }
    if (r.kind === "generator" || r.kind === "future") {
      for (const f of r.params) if (this.holdsMutIn(f.type, seen)) return true;
      return false;
    }
    if (r.kind === "object" || r.kind === "closure") {
      for (const f of r.fields) if (this.holdsMutIn(f.type, seen)) return true;
    }
    return false;
  }

  // Whether a value has a part `found` picks anywhere in it, or with `throughRefs` also behind a
  // reference it holds. What a `shared` holds isn't its own part: copies of it are the same value.
  // Every part of a type, in the order `holdsPart` visits them.
  partsOf(t: Type, throughRefs = false): Type[] {
    let out: Type[] = [];
    this.holdsPart(
      t,
      (u) => {
        out.push(u);
        return false;
      },
      throughRefs,
    );
    return out;
  }

  // The parts of a type, through the references it holds too, looking into none already in `seen`.
  partsBeyond(t: Type, seen: Mut<TypeSet<Type>>): Type[] {
    let out: Type[] = [];
    this.holdsPartIn(
      t,
      (u) => {
        out.push(u);
        return false;
      },
      true,
      false,
      seen,
    );
    return out;
  }

  holdsPart(
    t: Type,
    found: (t: Type) => boolean,
    throughRefs = false,
    skipEmptyFixed = false,
  ): boolean {
    let seen = new TypeSet<Type>();
    return this.holdsPartIn(t, found, throughRefs, skipEmptyFixed, seen);
  }

  // Walked with a stack, in the order a recursive walk would take, so `found` is called rather than
  // handed on, which would make another instance of this method for each closure handed on.
  private holdsPartIn(
    start: Type,
    found: (t: Type) => boolean,
    throughRefs: boolean,
    skipEmptyFixed: boolean,
    seen: Mut<TypeSet<Type>>,
  ): boolean {
    let stack: Type[] = [start];
    while (stack.length > 0) {
      const t = stack.pop()!;
      if (found(t)) return true;
      if (typeof t === "string") continue;
      // A type that holds itself, through an array of itself, is looked into once.
      if (seen.has(t)) continue;
      seen.add(t);
      const r = this.recRef(t);
      // The last part goes on first, so the first is looked at next.
      if (r.kind === "ref") {
        if (throughRefs) stack.push(r.to);
      } else if (r.kind === "param") {
        if (r.concrete !== undefined) stack.push(r.concrete);
      } else if (r.kind === "union") {
        for (let i = r.members.length; i > 0; i--)
          stack.push(r.members[i - 1]!);
      } else if (r.kind === "array") stack.push(r.element);
      else if (r.kind === "fixed") {
        if (!skipEmptyFixed || r.size > 0) stack.push(r.element);
      } else if (r.kind === "map") {
        stack.push(r.value);
        stack.push(r.key);
      } else if (
        r.kind === "interior" ||
        r.kind === "recursive" ||
        (r.kind === "block" && r.which === "Held")
      )
        stack.push(r.of);
      else if (r.kind === "class") {
        if (r.base !== undefined) stack.push(r.base);
        for (let i = r.fields.length; i > 0; i--)
          stack.push(r.fields[i - 1]!.type);
      } else if (r.kind === "generator" || r.kind === "future") {
        for (let i = r.frame.length; i > 0; i--)
          stack.push(r.frame[i - 1]!.type);
        for (let i = r.params.length; i > 0; i--)
          stack.push(r.params[i - 1]!.type);
      } else if (
        r.kind === "object" ||
        r.kind === "closure" ||
        r.kind === "variant"
      )
        for (let i = r.fields.length; i > 0; i--)
          stack.push(r.fields[i - 1]!.type);
    }
    return false;
  }

  // Whether a value owns a JoinHandle, or with `throughRefs` borrows one: only one place may
  // await a task's result.
  holdsHandle(t: Type, throughRefs = false) {
    return this.holdsPart(t, (u) => this.kindOf(u) === "handle", throughRefs);
  }

  // Whether a value changes in place behind a shared reference: it holds an Atomic, a Lock, a
  // Cell, a shared value, or a Dyn, whose hidden value may hold them. Readers of a shared value
  // or an Rc borrow such fields without its lock. An Rc or a Weak is copied out instead, its
  // copy one more count, so an `update` may replace it.
  interiorMutable(t: Type): boolean {
    if (typeof t === "string") return false;
    return this.interiorKnown.of(t, () =>
      this.holdsPart(t, (u) => {
        if (typeof u === "string") return false;
        const r = this.recRef(u);
        return (
          (r.kind === "shared" && r.which === "shared") ||
          r.kind === "dyn" ||
          r.kind === "interior" ||
          (r.kind === "block" && r.which !== "Permit" && r.which !== "Held")
        );
      }),
    );
  }

  // The first Atomic, Lock or Cell a value holds, if any.
  holdsInterior(t: Type): InteriorType | undefined {
    let found: InteriorType | undefined = undefined;
    this.holdsPart(t, (u) => {
      if (this.kindOf(u) !== "interior") return false;
      found = u as InteriorType;
      return true;
    });
    return found;
  }

  // A tuple's element types, in order.
  elementsOf(t: ObjectType): Type[] {
    return tupleElements(this.rec(t).fields);
  }

  tailOf(t: ObjectType): Type[] {
    return tupleTail(this.rec(t).fields);
  }

  isTuple(t: Type): boolean {
    const r = this.recOf(t);
    return r?.kind === "object" && r.tuple === true;
  }

  // A type's own fields; a type parameter offers its bound's, and holds none of its own.
  fieldsOf(t: Exclude<Type, string>): Field[] {
    const r = this.rec(t);
    return r.kind === "param"
      ? r.bound !== undefined
        ? this.rec(r.bound).fields
        : []
      : r.fields;
  }

  // Every type a type's record names directly, its fields' types included.
  links(t: Type): Type[] {
    if (typeof t === "string") return [];
    const r = this.rec(t);
    const fields = r.fields.map((f) => f.type);
    const maybe = (u: Type | undefined): Type[] => (u === undefined ? [] : [u]);
    const methods = (ms: Method[]): Type[] => {
      let out: Type[] = [];
      for (const m of ms) {
        for (const p of m.params) out.push(p);
        out.push(m.returns);
        if (m.throws !== undefined) out.push(m.throws);
      }
      return out;
    };
    switch (r.kind) {
      case "object":
        return [...fields, ...maybe(r.rest)];
      case "class": {
        const args: Type[] = r.generic !== undefined ? r.generic.args : [];
        return [...fields, ...maybe(r.base), ...args];
      }
      case "interface": {
        const args: Type[] = r.generic !== undefined ? r.generic.args : [];
        return [...fields, ...methods(r.methods), ...args];
      }
      case "param":
        return [...maybe(r.bound), ...maybe(r.concrete)];
      case "literal":
        return maybe(r.owner?.of);
      case "union":
        return r.members;
      case "ref":
      case "pointer":
        return [r.to];
      case "closure":
        return [...r.params, r.returns, ...maybe(r.throws), ...fields];
      case "function": {
        const own: Type[] = r.generic !== undefined ? r.generic.own : [];
        return [...r.params, r.returns, ...maybe(r.throws), ...own];
      }
      case "array":
      case "fixed":
        return [r.element];
      case "map":
        return [r.key, r.value];
      case "variant":
        return [...fields, ...r.args, ...maybe(r.of)];
      case "generator":
        return [
          r.yields,
          ...maybe(r.returns),
          ...r.params.map((f) => f.type),
          ...r.frame.map((f) => f.type),
        ];
      case "future":
        return [
          r.gives,
          ...maybe(r.throws),
          ...r.params.map((f) => f.type),
          ...r.frame.map((f) => f.type),
        ];
      case "handle":
        return [
          r.gives,
          ...maybe(r.throws),
          ...maybe(r.joined?.base),
          ...maybe(r.joined?.panic),
        ];
      case "interior":
      case "shared":
      case "block":
      case "dyn":
        return [r.of];
      case "recursive":
        return [...r.args, r.of];
      case "brand":
        return [r.base, r.tag];
      case "pattern":
      case "regex":
      case "unknown":
      default:
        return [];
    }
  }

  // A field of an object, or of an instance or the bases it embeds.
  field(t: Exclude<Type, string>, name: string): Field | undefined {
    const r = this.recRef(t);
    if (r.kind === "param") {
      if (r.bound === undefined) return undefined;
      const u = this.unfold(r.bound);
      if (typeof u === "string") return undefined;
      const bound = this.recRef(u);
      for (const f of bound.fields) if (f.name === name) return { ...f };
      return undefined;
    }
    for (const f of r.fields) if (f.name === name) return { ...f };
    return r.kind === "class" && r.base !== undefined
      ? this.field(r.base, name)
      : undefined;
  }

  // Whether `r`'s own fields are eligible for layout reordering (size/alignment packing or
  // `--layout-seed` shuffling). `@c` structs, `@c union`s, over-aligned classes and Rust FFI
  // classes keep their declared order for ABI compatibility.
  private shouldReorder(r: Ref<TypeRecord>): boolean {
    return (
      (r.kind === "object" && r.fields.length > 1) ||
      (r.kind === "class" &&
        r.c !== true &&
        r.cUnion !== true &&
        r.align === undefined &&
        r.rust === undefined &&
        r.fields.length > 1 &&
        !r.fields.some((f) => f.align !== undefined))
    );
  }

  private layoutIsNonNullPointer(t: Type): boolean {
    if (typeof t === "string") return t === "string" || t === "bigint";
    const r = this.recRef(t);
    if (r.kind === "brand") return this.layoutIsNonNullPointer(r.base);
    if (r.kind === "param" && r.concrete !== undefined && r.within !== true)
      return this.layoutIsNonNullPointer(r.concrete);
    if (r.kind === "pattern") return true;
    if (r.kind === "pointer" || r.kind === "class") return false;
    if (
      r.kind === "ref" ||
      r.kind === "handle" ||
      r.kind === "shared" ||
      r.kind === "block" ||
      r.kind === "map" ||
      r.kind === "regex" ||
      r.kind === "recursive"
    )
      return true;
    return this.heldFrame(t);
  }

  private layoutNeedsDrop(t: Type, seen: Mut<TypeSet<Type>>): boolean {
    if (t === "string" || t === "bigint") return true;
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    if (r.kind === "class" && r.rust !== undefined) return true;
    if (r.kind === "handle" || r.kind === "pattern" || r.kind === "regex")
      return true;
    if (r.kind === "brand") return this.layoutNeedsDrop(r.base, seen);
    if (
      r.kind === "array" ||
      r.kind === "map" ||
      r.kind === "shared" ||
      r.kind === "block" ||
      r.kind === "dyn" ||
      r.kind === "recursive"
    )
      return true;
    if (r.kind === "fixed")
      return r.size > 0 && this.layoutNeedsDrop(r.element, seen);
    if (r.kind === "interior") return this.layoutNeedsDrop(r.of, seen);
    if (r.kind === "class" && r.disposes === true) return true;
    if (r.kind === "generator" && (r.async === true || r.finalizes === true))
      return true;
    if (seen.has(t)) return false;
    seen.add(t);
    let drop = false;
    if (r.kind === "union") {
      for (const m of r.members) {
        if (
          this.layoutNeedsDrop(m, seen) ||
          (r.unknown !== true && this.keptWhole(m))
        ) {
          drop = true;
          break;
        }
      }
    } else if (r.kind === "generator" || r.kind === "future") {
      for (const f of r.frame) {
        if (this.layoutNeedsDrop(f.type, seen)) {
          drop = true;
          break;
        }
      }
    } else if (
      r.kind === "object" ||
      r.kind === "class" ||
      r.kind === "closure" ||
      r.kind === "variant"
    ) {
      if (r.kind === "class" && r.base !== undefined) {
        if (this.layoutNeedsDrop(r.base, seen)) drop = true;
      }
      if (!drop) {
        for (const f of r.fields) {
          if (this.layoutNeedsDrop(f.type, seen)) {
            drop = true;
            break;
          }
        }
      }
    }
    seen.delete(t);
    return drop;
  }

  private layoutIsBoxedMember(
    m: Type,
    recursive: boolean,
    unknown: boolean,
    memo: Mut<TypeMap<Type, [usize, usize]>>,
    visiting: Mut<TypeSet<Type>>,
    cycle: Mut<{ hit: boolean }>,
  ): boolean {
    if (unknown) return false;
    const held = this.unboxed(m);
    if (this.keptWhole(held)) return true;
    if (!recursive || typeof held === "string") return false;
    const o = this.recRef(held);
    if (o.kind !== "object" || o.tuple === true || o.match === true)
      return false;
    return (
      this.layoutSizeAlign(held, memo, visiting, cycle)[0] > 56 &&
      this.layoutNeedsDrop(held, new TypeSet<Type>())
    );
  }

  private layoutSizeAlign(
    t: Type,
    memo: Mut<TypeMap<Type, [usize, usize]>>,
    visiting: Mut<TypeSet<Type>>,
    cycle: Mut<{ hit: boolean }>,
  ): [usize, usize] {
    const known = memo.get(t);
    if (known !== undefined) return known;
    let innerCycle = { hit: false };
    const found = this.measureLayoutSizeAlign(t, memo, visiting, innerCycle);
    if (innerCycle.hit) {
      cycle.hit = true;
    } else if (!visiting.has(t)) {
      memo.set(t, found);
    }
    return found;
  }

  private measureLayoutSizeAlign(
    t: Type,
    memo: Mut<TypeMap<Type, [usize, usize]>>,
    visiting: Mut<TypeSet<Type>>,
    cycle: Mut<{ hit: boolean }>,
  ): [usize, usize] {
    if (typeof t === "string") {
      if (isInteger(t)) {
        const b = integerInfo(t).bits / 8;
        return [b, b];
      }
      if (t === "f32") return [4, 4];
      if (t === "f64") return [8, 8];
      if (t === "boolean") return [1, 1];
      if (t === "null" || t === "never" || t === "void") return [0, 1];
      if (t === "string" || t === "bigint" || t === "symbol") return [8, 8];
      return [0, 1];
    }
    const r = this.recRef(t);
    if (r.kind === "brand")
      return this.layoutSizeAlign(r.base, memo, visiting, cycle);
    if (r.kind === "param" && r.concrete !== undefined && r.within !== true)
      return this.layoutSizeAlign(r.concrete, memo, visiting, cycle);
    if (r.kind === "pattern") return [8, 8];
    if (r.kind === "array") {
      let el: Type = r.element;
      while (typeof el !== "string") {
        const er = this.recRef(el);
        if (er.kind === "brand") {
          el = er.base;
          continue;
        }
        if (
          er.kind === "param" &&
          er.concrete !== undefined &&
          er.within !== true
        ) {
          el = er.concrete;
          continue;
        }
        if (er.kind === "class" && er.soa === true)
          return [24 * this.storedFields(el).length, 8];
        break;
      }
      return [24, 8];
    }
    if (r.kind === "fixed") {
      const [bytes, align] = this.layoutSizeAlign(
        r.element,
        memo,
        visiting,
        cycle,
      );
      return [
        (Math.ceil((bytes as f64) / (align as f64)) as usize) * align * r.size,
        align,
      ];
    }
    if (r.kind === "dyn") return [16, 8];
    if (
      r.kind === "ref" ||
      r.kind === "pointer" ||
      r.kind === "handle" ||
      r.kind === "shared" ||
      r.kind === "block" ||
      r.kind === "map" ||
      r.kind === "regex" ||
      r.kind === "recursive" ||
      this.heldFrame(t)
    )
      return [8, 8];
    if (r.kind === "class" && r.rust !== undefined) return [8, 8];
    if (r.kind === "union") {
      if (r.unknown !== true && r.members.length === 2) {
        const a = r.members[0]!;
        const b = r.members[1]!;
        const other = a === "null" ? b : b === "null" ? a : undefined;
        if (other !== undefined && this.layoutIsNonNullPointer(other))
          return [8, 8];
      }
      const knownWords = this.unionWords.get(t as UnionType);
      if (knownWords !== undefined) return [8 + 8 * knownWords, 8];
      if (visiting.has(t)) {
        cycle.hit = true;
        return [16, 8];
      }
      visiting.add(t);
      const unknown = r.unknown === true;
      const recursive = !unknown && this.holdsRecursive(t);
      if (
        !this.boxing &&
        !unknown &&
        r.members.length === 2 &&
        r.members.includes("null")
      ) {
        const other = r.members[0]! === "null" ? r.members[1]! : r.members[0]!;
        if (
          this.layoutIsBoxedMember(other, recursive, unknown, memo, visiting, cycle)
        ) {
          visiting.delete(t);
          return [8, 8];
        }
      }
      let max: usize = 0;
      for (const m of r.members) {
        const bytes: usize = this.layoutIsBoxedMember(
          m,
          recursive,
          unknown,
          memo,
          visiting,
          cycle,
        )
          ? 8
          : this.layoutSizeAlign(m, memo, visiting, cycle)[0];
        if (bytes > max) max = bytes;
      }
      visiting.delete(t);
      const w = Math.ceil((max as f64) / 8.0) as usize;
      return [8 + 8 * w, 8];
    }
    if (r.kind === "interior") {
      if (!isLock(r)) return this.layoutSizeAlign(r.of, memo, visiting, cycle);
      const [n, a] = this.layoutSizeAlign(r.of, memo, visiting, cycle);
      const align: usize = a > 4 ? a : 4;
      const at = (Math.ceil(4.0 / (a as f64)) as usize) * a + n;
      return [
        (Math.ceil((at as f64) / (align as f64)) as usize) * align,
        align,
      ];
    }
    if (r.kind === "class" && r.cUnion === true) {
      let align: usize = r.align ?? 1;
      let maxBytes: usize = 0;
      for (const f of r.fields) {
        const [n, a] = this.layoutSizeAlign(f.type, memo, visiting, cycle);
        const eff: usize = f.align !== undefined && f.align! > a ? f.align! : a;
        if (eff > align) align = eff;
        if (n > maxBytes) maxBytes = n;
      }
      return [
        (Math.ceil((maxBytes as f64) / (align as f64)) as usize) * align,
        align,
      ];
    }
    if (
      r.kind !== "object" &&
      r.kind !== "class" &&
      r.kind !== "variant" &&
      r.kind !== "closure" &&
      r.kind !== "generator" &&
      r.kind !== "future"
    )
      return [0, 1];
    if (visiting.has(t)) {
      cycle.hit = true;
      return [8, 8];
    }
    visiting.add(t);
    let align: usize = r.kind === "class" ? (r.align ?? 1) : 1;
    let bytes: usize = 0;
    if (r.kind === "class" && r.base !== undefined) {
      const [bn, ba] = this.layoutSizeAlign(r.base, memo, visiting, cycle);
      if (ba > align) align = ba;
      bytes = bn;
    }
    if (r.kind === "generator" || r.kind === "future") {
      for (const f of r.frame) {
        const [n, a] = this.layoutSizeAlign(f.type, memo, visiting, cycle);
        const eff: usize = f.align !== undefined && f.align! > a ? f.align! : a;
        if (eff > align) align = eff;
        bytes = (Math.ceil((bytes as f64) / (eff as f64)) as usize) * eff + n;
      }
    } else {
      const order = this.fieldOrderWith(t, memo, visiting, cycle);
      for (const idx of order) {
        const f: Ref<Field> = r.fields[idx]!;
        const [n, a] = this.layoutSizeAlign(f.type, memo, visiting, cycle);
        const eff: usize = f.align !== undefined && f.align! > a ? f.align! : a;
        if (eff > align) align = eff;
        bytes = (Math.ceil((bytes as f64) / (eff as f64)) as usize) * eff + n;
      }
    }
    if (r.kind === "closure") {
      if (8 > align) align = 8;
      bytes = (Math.ceil((bytes as f64) / 8.0) as usize) * 8 + 8;
    }
    visiting.delete(t);
    return [
      (Math.ceil((bytes as f64) / (align as f64)) as usize) * align,
      align,
    ];
  }

  // Optimal physical field order for `fields`: descending alignment, then descending size,
  // with original index in `fields` as deterministic tiebreaker.
  private optimalFieldOrder(
    fields: Ref<Field[]>,
    memo: Mut<TypeMap<Type, [usize, usize]>>,
    visiting: Mut<TypeSet<Type>>,
    cycle: Mut<{ hit: boolean }>,
  ): usize[] {
    const n = fields.length;
    let aligns: usize[] = [];
    let sizes: usize[] = [];
    let order: usize[] = [];
    for (let i: usize = 0; i < n; i++) {
      const f: Ref<Field> = fields[i]!;
      const [sz, al] = this.layoutSizeAlign(f.type, memo, visiting, cycle);
      const effAlign: usize =
        f.align !== undefined && f.align! > al ? f.align! : al;
      aligns.push(effAlign);
      sizes.push(sz);
      order.push(i);
    }
    order.sort((a, b) => {
      const aa = aligns[a]!;
      const ab = aligns[b]!;
      if (aa !== ab) return ab > aa ? 1 : -1;
      const sa = sizes[a]!;
      const sb = sizes[b]!;
      if (sa !== sb) return sb > sa ? 1 : -1;
      return a < b ? -1 : a > b ? 1 : 0;
    });
    return order;
  }

  private fieldOrderWith(
    t: Exclude<Type, string>,
    memo: Mut<TypeMap<Type, [usize, usize]>>,
    visiting: Mut<TypeSet<Type>>,
    cycle: Mut<{ hit: boolean }>,
  ): usize[] {
    const r = this.recRef(t);
    const n = r.fields.length;
    if (!this.shouldReorder(r)) {
      let id: usize[] = [];
      for (let i: usize = 0; i < n; i++) id.push(i);
      return id;
    }
    const seed = this.layoutSeed;
    if (seed !== undefined) return shuffledOrder(seed, r.fields);
    const cached = this.layoutOrders.getRef(t);
    if (cached !== undefined) return cached!.slice();
    return this.optimalFieldOrder(r.fields, memo, visiting, cycle);
  }

  // The physical-to-logical index mapping for `t`'s own fields (`order[slot] = logicalIndex`).
  fieldOrder(t: Exclude<Type, string>): usize[] {
    const r = this.recRef(t);
    const n = r.fields.length;
    if (!this.shouldReorder(r)) {
      let id: usize[] = [];
      for (let i: usize = 0; i < n; i++) id.push(i);
      return id;
    }
    const seed = this.layoutSeed;
    if (seed !== undefined) return shuffledOrder(seed, r.fields);
    const cached = this.layoutOrders.getRef(t);
    if (cached !== undefined) return cached!.slice();
    let memo = new TypeMap<Type, [usize, usize]>();
    let visiting = new TypeSet<Type>();
    let cycle = { hit: false };
    visiting.add(t);
    return this.optimalFieldOrder(r.fields, memo, visiting, cycle);
  }

  // Precomputes optimal physical field orders for all reorderable types before codegen.
  cacheFieldOrders(this: Mut<this>): void {
    this.layoutOrders.clear();
    if (this.layoutSeed !== undefined) return;
    let memo = new TypeMap<Type, [usize, usize]>();
    let visiting = new TypeSet<Type>();
    for (const t of this.typeIds()) {
      if (typeof t === "string") continue;
      const r = this.recRef(t);
      if (!this.shouldReorder(r)) continue;
      let cycle = { hit: false };
      visiting.add(t);
      const order = this.optimalFieldOrder(r.fields, memo, visiting, cycle);
      visiting.delete(t);
      this.layoutOrders.set(t, order);
    }
  }

  // The own fields of `t` in the order its LLVM struct stores them, after any embedded base.
  storedFields(t: Exclude<Type, string>): Field[] {
    const fields = this.fieldsOf(t);
    if (fields.length < 2) return fields;
    const r = this.recRef(t);
    if (!this.shouldReorder(r)) return fields;
    const order = this.fieldOrder(t);
    let out: Field[] = [];
    for (const i of order) out.push({ ...fields[i]! });
    return out;
  }

  // The slot index of own field `index` (in `fieldsOf(t)`) inside `t`'s LLVM struct.
  fieldSlot(t: Exclude<Type, string>, index: usize): usize {
    const r = this.recRef(t);
    if (r.kind === "class" && r.fieldSlots !== undefined)
      return r.fieldSlots[index]!;
    const baseOffset: usize =
      r.kind === "class" && r.base !== undefined ? 1 : 0;
    if (!this.shouldReorder(r)) return index + baseOffset;
    if (this.layoutSeed === undefined) {
      const cached = this.layoutOrders.getRef(t);
      if (cached !== undefined) {
        for (let slot: usize = 0; slot < cached!.length; slot++)
          if (cached![slot]! === index) return slot + baseOffset;
        return index + baseOffset;
      }
    }
    const order = this.fieldOrder(t);
    for (let slot: usize = 0; slot < order.length; slot++)
      if (order[slot]! === index) return slot + baseOffset;
    return index + baseOffset;
  }

  // Interns a name into this typing's name table and returns its compact NameId.
  internName(this: Mut<this>, name: string): NameId {
    return this.names.intern(name);
  }

  // Looks up the NameId of `name` without inserting it.
  lookupName(this: Ref<this>, name: string): NameId | undefined {
    return this.names.lookup(name);
  }

  // Resolves `id` back to its string in this typing's name table.
  nameOf(this: Ref<this>, id: NameId): string {
    return this.names.text(id);
  }

  // Interns and returns the NameId of own field `index` on `t`.
  fieldId(this: Mut<this>, t: Exclude<Type, string>, index: usize): NameId {
    const name = this.recRef(t).fields[index]!.name;
    return this.names.intern(name);
  }

  // Interns and returns the NameIds of all own fields of `t` in logical order.
  fieldIds(this: Mut<this>, t: Exclude<Type, string>): NameId[] {
    const fields = this.fieldsOf(t);
    let out: NameId[] = [];
    for (let i: usize = 0; i < fields.length; i++)
      out.push(this.names.intern(fields[i]!.name));
    return out;
  }

  // Populates the NameId -> logical field index cache for `t`.
  indexFields(this: Mut<this>, t: Exclude<Type, string>): void {
    const fields = this.fieldsOf(t);
    let map = new NameMap<usize>();
    for (let i: usize = 0; i < fields.length; i++) {
      const id = this.names.intern(fields[i]!.name);
      map.set(id, i);
    }
    this.fieldNameIndex.set(t, map);
  }

  // Returns the logical field index of own field `nameId` on `t`, or undefined if absent.
  fieldIndexById(
    this: Ref<this>,
    t: Exclude<Type, string>,
    nameId: NameId,
  ): usize | undefined {
    const cached = this.fieldNameIndex.getRef(t);
    if (cached !== undefined) return cached!.get(nameId);
    const target = this.names.tryText(nameId);
    if (target === undefined) return undefined;
    const fields: Ref<Field[]> = this.recRef(t).fields;
    for (let i: usize = 0; i < fields.length; i++) {
      if (fields[i]!.name === target) return i;
    }
    return undefined;
  }

  // Returns the physical LLVM struct slot of own field `nameId` on `t`, or undefined if absent.
  // Matches `fieldSlot(t, logicalIndex)` across both canonical and reordered struct layouts.
  fieldSlotById(
    this: Ref<this>,
    t: Exclude<Type, string>,
    nameId: NameId,
  ): usize | undefined {
    const index = this.fieldIndexById(t, nameId);
    if (index === undefined) return undefined;
    return this.fieldSlot(t, index!);
  }

  // Returns the physical GEP path to field `nameId` through any embedded base classes.
  fieldPathById(
    this: Ref<this>,
    t: Exclude<Type, string>,
    nameId: NameId,
  ): usize[] | undefined {
    const slot = this.fieldSlotById(t, nameId);
    if (slot !== undefined) return [slot!];
    const r = this.recRef(t);
    if (r.kind === "class" && r.base !== undefined) {
      const parent = this.fieldPathById(r.base, nameId);
      if (parent !== undefined) return [0, ...parent!];
    }
    return undefined;
  }

  // The indices that reach a field inside a value of `t`, through any embedded bases.
  fieldPath(t: Exclude<Type, string>, name: string): usize[] {
    const r = this.recRef(t);
    const base = r.kind === "class" ? r.base : undefined;
    const i = this.fieldsOf(t).findIndex((f) => f.name === name);
    if (i >= 0) return [this.fieldSlot(t, i as usize)];
    return [0, ...this.fieldPath(base!, name)];
  }

  // The names of each class's own methods, and of its accessors, none kept for a class without any.
  classMethods = new TypeMap<ClassType, string[]>();
  classAccessors = new TypeMap<ClassType, string[]>();

  // Whether a value has `name` as a method or accessor, which a copy down to an object type can't
  // carry over.
  private hasMember(t: Exclude<Type, string>, name: string): boolean {
    return this.hasMethod(t, name) || this.hasAccessor(t, name);
  }

  private hasAccessor(t: Exclude<Type, string>, name: string): boolean {
    const r = this.recRef(t);
    if (r.kind === "param")
      return (
        r.bound !== undefined &&
        typeof r.bound !== "string" &&
        this.hasAccessor(r.bound, name)
      );
    if (r.kind !== "class") return false;
    const own = this.classAccessors.get(t as ClassType);
    return (
      (own !== undefined && own.includes(name)) ||
      (r.base !== undefined && this.hasAccessor(r.base, name))
    );
  }

  private hasMethod(t: Exclude<Type, string>, name: string): boolean {
    const r = this.recRef(t);
    if (r.kind === "param")
      return (
        r.bound !== undefined &&
        typeof r.bound !== "string" &&
        this.hasMethod(r.bound, name)
      );
    if (r.kind === "interface") return r.methods.some((m) => m.name === name);
    if (r.kind !== "class") return false;
    const own = this.classMethods.get(t as ClassType);
    return (
      (own !== undefined && own.includes(name)) ||
      (r.base !== undefined && this.hasMethod(r.base, name))
    );
  }

  // Every field of an instance: its bases' first, then its own.
  allFields(t: ClassType): Field[] {
    const r = this.rec(t);
    const base: Field[] = r.base !== undefined ? this.allFields(r.base) : [];
    return [...base, ...r.fields];
  }

  // How the object type or class `written` spells its field `name` optional, which lowering an
  // object type forgets.
  optionalMark(written: Type, name: string): Field["optional"] {
    const r = this.recOf(written);
    if (r?.kind === "ref") return this.optionalMark(r.to, name);
    if (r?.kind === "recursive") return this.optionalMark(r.of, name);
    if (r?.kind === "brand") return this.optionalMark(r.base, name);
    if (r?.kind === "param" && r.concrete !== undefined)
      return this.optionalMark(r.concrete, name);
    if (r?.kind === "class")
      return this.allFields(written as ClassType).find((f) => f.name === name)
        ?.optional;
    return r?.kind === "object"
      ? r.fields.find((f) => f.name === name)?.optional
      : undefined;
  }

  // Whether `written` declares field `name` as optional (`name?: T`, as opposed to a required
  // field whose type happens to include `undefined`).
  isOptionalField(written: Type, name: string): boolean {
    const mark = this.optionalMark(written, name);
    return mark !== undefined && mark !== "undefined";
  }

  // Whether `t` embeds `base`, directly or through another base.
  derives(t: ClassType, base: ClassType): boolean {
    const r = this.rec(t);
    return (
      r.base !== undefined && (r.base === base || this.derives(r.base, base))
    );
  }

  // Function types whose error is a type parameter the call hasn't decided: an arrow given as one
  // infers what it throws, which then decides that parameter.
  openThrows = new TypeSet<FunctionType>();
  // The same for what one returns, shown as `void`: a type parameter the call hasn't decided.
  openReturns = new TypeSet<FunctionType>();

  private patterns = new Map<string, PatternType>();
  patternType(this: Mut<this>, quasis: string[], holes: Hole[]): Type {
    // `${string}` alone is every string.
    if (
      holes.length === 1 &&
      holes[0] === "string" &&
      quasis.every((q) => q === "")
    )
      return "string";
    const key = JSON.stringify([[...quasis], [...holes]]);
    let t = this.patterns.get(key);
    if (t === undefined) {
      t = this.made<PatternType>(
        { kind: "pattern", quasis, holes, fields: [] },
        `pattern ${key}`,
      );
      this.patterns.set(key, t);
    }
    return t;
  }

  // A unit over a numeric base, or the base alone when no unit is left, as `m / m` leaves none.
  unitType(this: Mut<this>, base: Type, powers: Record<string, i64>): Type {
    let names = Object.keys(powers).filter((n) => powers[n] !== 0);
    names.sort();
    if (names.length === 0) return base;
    let unit: Record<string, i64> = {};
    for (const n of names) unit[n] = powers[n]!;
    const tag = this.literalType(unitText(unit));
    return this.brandType(base, tag, { unit });
  }

  // A brand's base, or the type itself.
  unbranded(t: Type): Type {
    const r = this.recOf(t);
    if (r?.kind === "union") return this.brandsBase(r.members) ?? t;
    return r?.kind === "brand" ? r.base : t;
  }

  // Whether a cast to the number type `to` converts a union's member `m`, as a cast of that member
  // alone does, rather than stopping at it: a number, a numeric enum's member or a bigint does. A
  // boolean is told apart from a number instead, though one cast alone gives 0 or 1.
  castsTo(m: Type, to: Type): boolean {
    if (!isNumeric(to)) return false;
    const held = this.unbranded(this.unfold(m));
    if (isNumeric(held) || held === "bigint") return true;
    const r = this.recOf(held);
    return r?.kind === "literal" && typeof r.value === "bigint";
  }

  // Whether a cast of the union `from` to `to` converts what it holds, rather than only picking out
  // the member that is a `to`.
  castConverts(from: Type, to: Type): boolean {
    const r = this.recOf(from);
    return (
      r?.kind === "union" &&
      r.members.some((m) => m !== to && this.castsTo(m, to))
    );
  }

  // The number type a cast to `to` converts to: `to` itself, or the only one a union has.
  numberIn(to: Type): Type | undefined {
    const r = this.recOf(to);
    if (r?.kind !== "union") return isNumeric(to) ? to : undefined;
    let found: Type | undefined = undefined;
    for (const m of r.members) {
      const held = this.unbranded(this.unfold(m));
      if (!isNumeric(held) || held === found) continue;
      if (found !== undefined) return undefined;
      found = held;
    }
    return found;
  }

  // The base every one of a union's plain brands shares, as a union of kinds of id has, when
  // they share one: it works as that base, as each member would.
  private brandsBase(members: Type[]): Type | undefined {
    const bases = members.map((m) => {
      const b = this.recOf(m);
      return b?.kind === "brand" && b.unit === undefined ? b.base : undefined;
    });
    return bases.every((b) => b !== undefined && b === bases[0])
      ? bases[0]
      : undefined;
  }

  private brands = new Map<string, BrandType>();
  brandType(
    this: Mut<this>,
    base: Type,
    tag: Type,
    how: BrandHow = {},
  ): BrandType {
    const key = `brand ${this.part(base)} ${this.part(tag)} ${how.loose !== undefined ? "?" : ""}${how.field !== undefined ? this.quoted(how.field) : ""} ${how.unit !== undefined ? JSON.stringify(how.unit) : ""}${how.refine !== undefined ? " refined" : ""}`;
    let t = this.brands.get(key);
    if (t === undefined) {
      t = this.made<BrandType>(
        { kind: "brand", base, tag, ...how, fields: [] },
        key,
        true,
      );
      this.brands.set(key, t);
    }
    return t;
  }

  // Whether a pattern is anywhere in `t`, where lowering it to `string` would lose what it asks.
  holdsPattern(this: Mut<this>, t: Type): boolean {
    return this.holdsKind(t, "pattern");
  }

  // The members of `t`, each read through what refers to it, holds it or names it.
  heldParts(t: Type): Type[] {
    let out: Type[] = [];
    let seen: Type[] = [t];
    for (let at: usize = 0; at < seen.length; at++) {
      const r = this.recOf(seen[at]!);
      let inside: Type[] = [];
      if (r?.kind === "union") inside = r.members.slice();
      else if (r?.kind === "ref") inside.push(r.to);
      else if (r?.kind === "recursive") inside.push(r.of);
      else if (r?.kind === "param" && r.concrete !== undefined)
        inside.push(r.concrete);
      else out.push(seen[at]!);
      for (const m of inside) if (!seen.includes(m)) seen.push(m);
    }
    return out;
  }

  // What an array, a Map, a Set, a tuple or an object holds, for a type predicate asking about it.
  private insidesOf(t: Type): Type[] {
    const r = this.recOf(t);
    if (r?.kind === "array" || r?.kind === "fixed") return [r.element];
    if (r?.kind === "map") return [r.key, r.value];
    return r?.kind === "object" ? r.fields.map((f) => f.type) : [];
  }

  // Whether only its value, or that of something in it, tells whether a value is a `t`: by a
  // refinement or a template literal type.
  toldByValue(t: Type): boolean {
    let seen = this.heldParts(t);
    for (let at: usize = 0; at < seen.length; at++) {
      const r = this.recOf(seen[at]!);
      if (r?.kind === "pattern") return true;
      if (r?.kind === "brand" && r.refine !== undefined) return true;
      for (const inside of this.insidesOf(seen[at]!))
        for (const p of this.heldParts(inside))
          if (!seen.includes(p)) seen.push(p);
    }
    return false;
  }

  // Whether a literal, or an enum's member, is by its value one of a type's refinements or template
  // literal types.
  literalHolds(this: Mut<this>, m: Type, type: Type): boolean {
    const r = this.recOf(m);
    if (r?.kind !== "literal" || typeof r.value === "boolean") return false;
    const value = r.value;
    const plain = this.plainOf(m);
    return this.heldParts(type).some((p) => {
      const t = this.recOf(p);
      if (t?.kind === "pattern")
        return (
          typeof value === "string" && this.holesFit(value, t.quasis, t.holes)
        );
      return (
        t?.kind === "brand" &&
        t.refine !== undefined &&
        t.base === plain &&
        refinementHolds(t.refine, value)
      );
    });
  }

  // Whether one number or string may be both a refinement, brand or pattern `m` and one of `type`.
  mayBeBoth(this: Mut<this>, m: Type, type: Type): boolean {
    const a = this.recOf(m);
    if (a?.kind !== "brand" && a?.kind !== "pattern") return false;
    const base = this.lower(m);
    const refine = a.kind === "brand" ? a.refine : undefined;
    for (const p of this.heldParts(type)) {
      const low = this.lower(p);
      if (this.plainOf(low) !== base) continue;
      const b = this.recOf(p);
      if (b?.kind === "literal") {
        if (!this.toldByValue(m) || this.literalHolds(p, m)) return true;
        continue;
      }
      if (refine === undefined || b?.kind !== "brand" || b.refine === undefined)
        return true;
      const [one, other]: [Refinement, Refinement] = [
        { ...refine },
        { ...b.refine },
      ];
      const [from, to] = [one.minLength ?? 0n, other.minLength ?? 0n];
      if (
        one.range !== undefined && other.range !== undefined
          ? one.range.min <= other.range.max && other.range.min <= one.range.max
          : (one.maxLength === undefined || to <= one.maxLength) &&
            (other.maxLength === undefined || from <= other.maxLength)
      )
        return true;
    }
    return false;
  }

  // What tells whether a value held as `held` is one of a type's `parts`, written with their brands
  // and patterns: any of these. None where the type takes every such value, or has none held so.
  traitsOf(this: Mut<this>, held: Type, parts: Ref<Type[]>): Trait[] {
    const plain = this.plainOf(held);
    if (parts.includes(held)) return [];
    if (!isNumeric(plain) && plain !== "string") {
      if (this.insidesOf(held).length === 0) return [];
      let inside: Trait[] = [];
      for (const m of parts) {
        const low = this.lower(m);
        // An object may have more fields than its type asks for.
        const wider =
          this.kindOf(m) === "object" &&
          !this.isTuple(m) &&
          this.fits(held, low);
        if (low !== this.lower(held) && !wider) continue;
        if (!this.toldByValue(m)) return [];
        inside.push({ kind: "inside", type: m });
      }
      return inside;
    }
    let literals: Type[] = [];
    let alike: Type[] = [];
    let others: Type[] = [];
    for (const m of parts) {
      const low = this.lower(m);
      const base = this.plainOf(low);
      if (this.kindOf(m) === "literal") {
        if (base === plain || (isNumeric(base) && isNumeric(plain)))
          literals.push(m);
      } else if (low === plain) alike.push(m);
      else if (isNumeric(low) && isNumeric(plain)) others.push(m);
    }
    // A number of a kind the type hasn't is converted to one it has.
    if (alike.length === 0) alike = others;
    if (alike.length === 0) return [];
    let out: Trait[] = [];
    for (const m of alike) {
      const r = this.recOf(m);
      if (r?.kind === "pattern")
        out.push({
          kind: "pattern",
          quasis: r.quasis.slice(),
          holes: r.holes.slice(),
        });
      else if (r?.kind === "brand" && r.refine !== undefined)
        out.push({ kind: "refine", refine: { ...r.refine } });
      else return [];
    }
    for (const m of literals)
      out.push({ kind: "literal", type: m as LiteralType });
    return out;
  }

  // The parts of `type` with their brands and patterns, where a value read as `given` may be held as
  // one without being one, which `traitsOf` then tells; undefined where none may.
  toldApart(this: Mut<this>, given: Type, type: Type): Type[] | undefined {
    if (!this.holdsBrand(type) && !this.holdsPattern(type)) return undefined;
    if (!this.toldByValue(type)) return undefined;
    const wanted = this.lowerKeepingBrands(type, true);
    const parts = this.heldParts(wanted);
    const from = this.lowerKeepingBrands(given, true);
    for (const m of this.heldParts(from)) {
      if (parts.includes(m)) continue;
      if (this.insidesOf(m).length > 0 && parts.some((p) => this.fits(m, p)))
        continue;
      // An `unknown` may hold any of them as its base.
      const low = this.lower(m);
      const all = this.isUnknown(low) ? parts.map((p) => this.lower(p)) : [low];
      for (const x of all) if (this.traitsOf(x, parts).length > 0) return parts;
    }
    return undefined;
  }

  // Whether a brand is anywhere in `t`, which lowering would make its base.
  holdsBrand(this: Mut<this>, t: Type): boolean {
    return this.holdsKind(t, "brand");
  }
  private branded = new TypeMap<Exclude<Type, string>, boolean>();

  private holdsKind(
    this: Mut<this>,
    t: Type,
    kind: "pattern" | "brand",
  ): boolean {
    if (typeof t === "string") return false;
    let found =
      kind === "pattern" ? this.patterned.get(t) : this.branded.get(t);
    if (found === false && this.holdsOpen.has(t)) this.holdsLooped = true;
    if (found === undefined) {
      if (kind === "pattern") this.patterned.set(t, false);
      else this.branded.set(t, false);
      const outermost = this.holdsOpen.size === 0;
      const looped = this.holdsLooped;
      this.holdsLooped = false;
      this.holdsOpen.add(t);
      const r = this.rec(t);
      const throwsList: Type[] =
        r.kind === "handle" && r.throws !== undefined ? [r.throws] : [];
      const classArgs: Type[] =
        r.kind === "class" && r.generic !== undefined ? r.generic.args : [];
      let dynParts: Type[] = [];
      const carrier = this.carrierOf(t);
      if (carrier !== undefined) {
        dynParts.push(this.carries(carrier)!);
        const last = this.returned.get(carrier);
        if (last !== undefined) dynParts.push(last);
        const sent = this.sent.get(carrier);
        if (sent !== undefined) dynParts.push(sent);
      }
      if (r.kind === "dyn") {
        const iface = this.rec(r.of);
        for (const m of iface.methods) {
          for (const p of m.params) dynParts.push(p);
          dynParts.push(m.returns);
        }
        for (const f of iface.fields) dynParts.push(f.type);
      }
      const parts: Type[] =
        r.kind === "union"
          ? r.members
          : r.kind === "array" || r.kind === "fixed"
            ? [r.element]
            : r.kind === "map"
              ? [r.key, r.value]
              : r.kind === "ref" || r.kind === "pointer"
                ? [r.to]
                : r.kind === "object"
                  ? r.fields.map((f) => f.type)
                  : r.kind === "class"
                    ? classArgs
                    : r.kind === "param" && r.concrete !== undefined
                      ? [r.concrete]
                      : r.kind === "interior" ||
                          r.kind === "shared" ||
                          r.kind === "block"
                        ? [r.of]
                        : r.kind === "handle"
                          ? [r.gives, ...throwsList]
                          : r.kind === "variant"
                            ? [...r.args, ...r.fields.map((f) => f.type)]
                            : r.kind === "function" || r.kind === "closure"
                              ? [...r.params, r.returns]
                              : r.kind === "future"
                                ? [r.gives]
                                : r.kind === "generator"
                                  ? [r.yields]
                                  : r.kind === "dyn" || r.kind === "interface"
                                    ? dynParts
                                    : [];
      found = r.kind === kind || parts.some((p) => this.holdsKind(p, kind));
      if (kind === "pattern") this.patterned.set(t, found);
      else this.branded.set(t, found);
      this.holdsOpen.delete(t);
      // A no found while a type around it was still open is that type's to settle.
      if (!found && this.holdsLooped) this.holdsUnsure.push(t);
      this.holdsLooped = this.holdsLooped || looped;
      if (outermost) {
        if (found)
          for (const u of this.holdsUnsure) {
            if (kind === "pattern") this.patterned.delete(u);
            else this.branded.delete(u);
          }
        this.holdsUnsure = [];
        this.holdsLooped = false;
      }
    }
    return found;
  }
  private holdsOpen = new TypeSet<Exclude<Type, string>>();
  private holdsUnsure: Exclude<Type, string>[] = [];
  private holdsLooped = false;
  private patterned = new TypeMap<Exclude<Type, string>, boolean>();

  // Whether two types are one once lowered, except where `to` holds a pattern that lowering
  // would make a plain string: then fitting decides, part by part.
  sameLowered(this: Mut<this>, from: Type, to: Type): boolean {
    if (this.lower(from) !== this.lower(to)) return false;
    if (from !== to && this.writesReadonly(from, to)) return false;
    const carried = this.carriesAs(from, to);
    if (carried !== undefined) return carried;
    if (this.holdsPattern(to))
      return (
        this.holdsPattern(from) && this.shapeKey(from) === this.shapeKey(to)
      );
    // What goes in through `to` is read through `from`, so neither is a type written there one to
    // its base: `fits` compares those where they are.
    if (!this.holdsBrand(to)) return !this.writesKept(from);
    // Brands compare once type parameters stand for what they are, where that keeps them.
    const target = this.lowerKeepingBrands(to);
    if (this.holdsBrand(target))
      return this.lowerKeepingBrands(from) === target;
    return this.holdsBrand(from) && this.shapeKey(from) === this.shapeKey(to);
  }

  // Whether `from` holds a mutable reference, interior-mutable wrapper, shared wrapper or channel
  // whose inner type has a read-only field or container that `to` would expose as writable.
  private writesReadonly(this: Mut<this>, from: Type, to: Type): boolean {
    const hasMutableSlot = this.partsOf(from, true).some((u) => {
      const r = this.recOf(u);
      return (
        (r?.kind === "ref" && r.mutable) ||
        r?.kind === "interior" ||
        r?.kind === "shared" ||
        (r?.kind === "block" && r.which === "Channel")
      );
    });
    return hasMutableSlot && this.unlocks(from, to) !== undefined;
  }

  // Whether a value of `t` has a brand or a pattern where another holder of it can write: behind a
  // mutable reference, in an Atomic, a Lock or a Cell, in what its clones share, or in a Dyn's value.
  private writesKept(this: Mut<this>, t: Type): boolean {
    if (!this.holdsBrand(t) && !this.holdsPattern(t)) return false;
    return this.partsOf(t, true).some((u) => {
      const r = this.recOf(u);
      if (r?.kind === "dyn") return this.dynTakesKept(r.of);
      // A method giving a promise or a generator declares it unboxed.
      if (
        r?.kind === "interface" &&
        this.carries(u as InterfaceType) !== undefined
      )
        return this.dynTakesKept(u as InterfaceType);
      const into =
        r?.kind === "ref" && r.mutable
          ? r.to
          : r?.kind === "interior" ||
              r?.kind === "shared" ||
              (r?.kind === "block" && r.which === "Channel")
            ? r.of
            : undefined;
      return (
        into !== undefined && (this.holdsBrand(into) || this.holdsPattern(into))
      );
    });
  }

  // Whether a write or a call through a Dyn of this interface gives its value a brand or a pattern,
  // or gives out something that another holder can write one into.
  private dynTakesKept(this: Mut<this>, of: InterfaceType): boolean {
    if (this.takesAsked.has(of)) return false;
    let takes: Type[] = [];
    let gives: Type[] = [];
    const given = this.carries(of);
    const called = this.callableOf.get(of);
    if (given !== undefined) {
      gives.push(given);
      const last = this.returned.get(of);
      if (last !== undefined) gives.push(last);
      const sent = this.sent.get(of);
      if (sent !== undefined) takes.push(sent);
    } else if (called !== undefined) {
      const fn = this.rec(called);
      takes.push(...fn.params);
      gives.push(fn.returns);
    } else {
      const iface = this.rec(of);
      for (const f of iface.fields) {
        if (f.readonly === true) gives.push(f.type);
        else takes.push(f.type);
      }
      for (const m of iface.methods) {
        takes.push(...m.params);
        gives.push(m.returns);
      }
    }
    if (takes.some((p) => this.holdsBrand(p) || this.holdsPattern(p)))
      return true;
    // An interface whose methods give the interface itself is asked about once.
    this.takesAsked.add(of);
    const kept = gives.some((g) => this.writesKept(g));
    this.takesAsked.delete(of);
    return kept;
  }
  private takesAsked = new TypeSet<InterfaceType>();

  // Whether what a Dyn of one interface gives is what one of the same interface over another type
  // says, and what that one's methods take is what its own do. Writing a field is not asked about.
  readsWider(this: Mut<this>, from: DynType, to: DynType): boolean {
    if (this.lower(from) !== this.lower(to)) return false;
    const narrow = this.dynInterface(from);
    const wide = this.dynInterface(to);
    const [a, b] = [this.rec(narrow), this.rec(wide)];
    return (
      a.generic !== undefined &&
      b.generic !== undefined &&
      a.fields.every((f, i) => this.fits(f.type, b.fields[i as usize]!.type)) &&
      a.methods.every(
        (m, i) =>
          m.params.every((p, j) =>
            this.fits(b.methods[i as usize]!.params[j as usize]!, p),
          ) && this.fits(m.returns, b.methods[i as usize]!.returns),
      )
    );
  }

  // Whether a boxed promise or generator of one type is one of another laid out alike: what it
  // gives fits what the other gives, and what the other is sent fits what it is. Undefined when
  // either is neither.
  private carriesAs(
    this: Mut<this>,
    from: Type,
    to: Type,
  ): boolean | undefined {
    const a = this.carrierOf(from);
    const b = this.carrierOf(to);
    if (a === undefined || b === undefined) return undefined;
    const last = this.returned.get(a);
    const lastTo = this.returned.get(b);
    const sent = this.sent.get(a);
    const sentTo = this.sent.get(b);
    return (
      this.fits(this.carries(a)!, this.carries(b)!) &&
      (last === undefined || lastTo === undefined || this.fits(last, lastTo)) &&
      (sent === undefined || sentTo === undefined || this.fits(sentTo, sent))
    );
  }

  // The `Promise<T>` or generator interface `t` is, or is a Dyn of.
  private carrierOf(t: Type): InterfaceType | undefined {
    const r = this.recOf(t);
    const of =
      r?.kind === "dyn"
        ? r.of
        : r?.kind === "interface"
          ? (t as InterfaceType)
          : undefined;
    return of !== undefined && this.carries(of) !== undefined ? of : undefined;
  }

  // What a `Promise<T>` or a generator interface gives.
  private carries(of: InterfaceType): Type | undefined {
    return (
      this.promised.get(of) ??
      this.elements.get(of) ??
      this.asyncElements.get(of)
    );
  }

  private interiors = new Map<string, InteriorType>();

  interiorType(
    this: Mut<this>,
    which: InteriorRecord["which"],
    of: Type,
  ): InteriorType {
    const key = `${which} ${this.part(of)}`;
    let t = this.interiors.get(key);
    if (t === undefined) {
      t = this.made<InteriorType>(
        { kind: "interior", which, of, fields: [] },
        key,
        true,
      );
      this.interiors.set(key, t);
    }
    return t;
  }

  private shareds = new Map<string, SharedType>();

  sharedType(
    this: Mut<this>,
    of: Type,
    which: SharedRecord["which"] = "shared",
  ): SharedType {
    const key = `${which} ${this.part(of)}`;
    let t = this.shareds.get(key);
    if (t === undefined) {
      t = this.made<SharedType>(
        { kind: "shared", which, of, fields: [] },
        key,
        true,
      );
      this.shareds.set(key, t);
    }
    return t;
  }

  private dyns = new TypeMap<InterfaceType, DynType>();

  dynType(this: Mut<this>, of: InterfaceType): DynType {
    let t = this.dyns.get(of);
    if (t === undefined) {
      const key = `dyn ${this.part(of)}`;
      t = this.made<DynType>({ kind: "dyn", of, fields: [] }, key, true);
      this.dyns.set(of, t);
    }
    return t;
  }

  // A stored callable: a written function type in a field, an element, an annotated variable or
  // a return is a Dyn of an interface with one method, `call`, which a closure satisfies by its
  // signature. One per signature, parameter names aside; each spelling is shown as written.
  private callables = new Map<string, InterfaceType>();
  private spellings = new Map<string, DynType>();
  callableOf = new TypeMap<InterfaceType, FunctionType>();

  // Why a type can't cross between Fish and JS yet, when it can't: what crosses is strings,
  // booleans, numbers, null, literals, unions and Options of them, arrays and tuples of them,
  // copied across, and opaque JS values. With `given` the value goes from Fish to JS, which takes
  // over the callbacks and Promises anywhere in it; what a callback gives or a Promise settles
  // with is converted and then dropped, so it holds neither.
  uncrossable(t: Type, given = false): string | undefined {
    let within = new TypeSet<Type>();
    return this.uncrossableIn(t, within, given);
  }

  private uncrossableIn(
    t: Type,
    within: Mut<TypeSet<Type>>,
    given: boolean,
  ): string | undefined {
    // An empty array's element type, `never`, holds no value to cross.
    if (
      t === "string" ||
      t === "boolean" ||
      t === "null" ||
      t === "never" ||
      isNumeric(t)
    )
      return undefined;
    if (typeof t === "string")
      return t === "void"
        ? "'void' gives no value"
        : "Fish has no JS form for it";
    // A type holding itself has no JS form yet, as converting it would never end.
    if (within.has(t)) return "a type holding itself has no JS form yet";
    within.add(t);
    const why = this.crossing(t, within, given);
    within.delete(t);
    return why;
  }

  private crossing(
    t: Exclude<Type, string>,
    within: Mut<TypeSet<Type>>,
    given: boolean,
  ): string | undefined {
    // A callback or a stored Promise inside another value crosses only into JS, which keeps it.
    const kept = (u: Type) =>
      !given && this.kindOf(u) === "dyn" && this.keptByJs(u as DynType);
    const r = this.rec(t);
    switch (r.kind) {
      case "brand":
        return this.uncrossableIn(r.base, within, given);
      case "literal":
        return undefined;
      case "param":
        if (r.bound !== undefined && this.kindOf(r.bound) === "function")
          return "functions crossing between Fish and JS aren't supported yet";
        return r.concrete === undefined
          ? "a type parameter's value isn't known here"
          : this.uncrossableIn(r.concrete, within, given);
      case "union": {
        if (r.members.some((m) => kept(m)))
          return "a callback or a Promise in a union, as an optional parameter holds one, isn't supported yet";
        for (const m of r.members) {
          const w = this.uncrossableIn(m, within, given);
          if (w !== undefined) return w;
        }
        return undefined;
      }
      case "array":
      case "fixed":
        if (this.holdsPart(r.element, (u) => kept(u)))
          return "a callback or a Promise inside an array isn't supported yet; give it on its own";
        return this.uncrossableIn(r.element, within, given);
      case "object": {
        const parts =
          r.tuple === true
            ? this.elementsOf(t as ObjectType)
            : r.fields.map((f) => f.type);
        if (parts.some((u) => this.holdsPart(u, (v) => kept(v))))
          return "a callback or a Promise inside an object isn't supported yet; give it on its own";
        for (const p of parts) {
          const w = this.uncrossableIn(p, within, given);
          if (w !== undefined) return w;
        }
        return undefined;
      }
      case "block":
        return r.which === "JsValue"
          ? undefined
          : `a '${r.which}' is Fish's own`;
      case "function":
      case "closure":
        return "functions crossing between Fish and JS aren't supported yet";
      case "future":
      case "handle":
        if (
          r.kind === "future" &&
          this.leafOf.get(t as FutureType)?.method === "jsAwait"
        )
          return r.gives === "void"
            ? undefined
            : this.uncrossableIn(r.gives, within, false);
        return "Promises crossing between Fish and JS aren't supported yet";
      case "interface":
      case "dyn":
        // A callback crosses as a JS function when what it takes and gives do.
        if (r.kind === "dyn" && this.callableOf.has(r.of)) {
          const fn = this.rec(this.callableOf.get(r.of)!);
          // What JS gives a callback is read into Fish, which has no reading of a JS function or
          // promise as a Fish one.
          if (
            fn.params.some((p) =>
              this.holdsPart(p, (u) => {
                const v = this.recOf(u);
                return (
                  kept(u) ||
                  (v !== undefined &&
                    (v.kind === "function" ||
                      (v.kind === "interface" &&
                        this.promiseElement(u as InterfaceType) !== undefined)))
                );
              }),
            )
          ) {
            return "a callback that is given a function or a Promise isn't supported yet";
          }
          if (fn.throws !== undefined)
            return "a callback that throws isn't supported yet; catch inside it";
          const ret: Type[] = fn.returns === "void" ? [] : [fn.returns];
          for (const p of [...fn.params, ...ret]) {
            const w = this.uncrossableIn(p, within, false);
            if (w !== undefined) return w;
          }
          return undefined;
        }
        {
          // A Fish future given to JS is a promise of what it gives.
          const promised = this.promiseElement(r.kind === "dyn" ? r.of : t);
          if (promised === undefined) return "Fish has no JS form for it";
          if (this.promiseThrows(t) !== undefined)
            return "a Promise that throws isn't supported yet; catch inside the async function";
          return r.kind === "dyn"
            ? promised === "void"
              ? undefined
              : this.uncrossableIn(promised, within, false)
            : "Promises crossing between Fish and JS aren't supported yet";
        }
      default:
        return "Fish has no JS form for it";
    }
  }

  // The members of a package's shapes Fish can't type, each with why: refused only where used.
  // A plain Map by type id, whose reads share an error; TypeMap's clone what they give, which an
  // Error can't be.
  jsUntyped = new Map<usize, Map<string, CompileError>>();
  // The members held aside that are optional, which a value may leave out, by shape.
  jsOptional = new TypeMap<InterfaceType, Set<string>>();
  // The same for a package's function a program imports but doesn't call.
  jsUncalled = new NodeMap<Id, CompileError>();

  // The prelude's JsError, what awaiting a JS promise that rejects throws, once the prelude is read.
  private jsError: Type | undefined = undefined;
  setJsError(this: Mut<this>, t: Type | undefined) {
    this.jsError = t;
  }

  jsErrorType(): Type | undefined {
    return this.jsError;
  }

  // What a declared type is when JS gives it: an object, as a handle of its shape, inside unions,
  // arrays and tuples too, and a promise as a Fish future of what it fulfills with.
  jsView(this: Mut<this>, t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.rec(t);
    const promised = this.promiseElement(r.kind === "dyn" ? r.of : t);
    if (promised !== undefined && this.jsError !== undefined) {
      const gives = promised === "void" ? "void" : this.jsView(promised);
      return this.leafFuture("jsAwait", gives, this.jsError);
    }
    if (r.kind === "object" && r.tuple !== true)
      return this.blockType("JsValue", t);
    if (r.kind === "object") {
      const elements = this.elementsOf(t as ObjectType).map((u) =>
        this.jsView(u),
      );
      const rest = r.rest === undefined ? undefined : this.jsView(r.rest);
      const tail = this.tailOf(t as ObjectType).map((u) => this.jsView(u));
      return this.retuple(t as ObjectType, elements, rest, tail);
    }
    if (r.kind === "union") {
      const members = r.members.map((u) => this.jsView(u));
      return this.unionType(members);
    }
    if (r.kind === "array") {
      const element = this.jsView(r.element);
      return this.arrayType(element);
    }
    return t;
  }

  // What the timer task runs: each timer's callback, wrapped as an async function.
  timerCallback(this: Mut<this>): DynType {
    const returns = this.promiseInterface("void");
    const fn = this.functionType([], [], returns);
    return this.callableType(fn);
  }

  callableType(this: Mut<this>, fn: FunctionType): DynType {
    return this.callableFrom(this.rec(fn));
  }

  // The stored callable of a signature, which may be one no type has, spelled as a closure was.
  callableFrom(this: Mut<this>, f: FunctionRecord): DynType {
    const shown = this.showSignature(f);
    // In an instance, what its type parameters stand for decides the layout; brands stay, for
    // checking what is passed and given.
    const params = f.params.map((t) => this.lowerKeepingBrands(t, true));
    const returns = this.lowerKeepingBrands(f.returns, true);
    const throws = f.throws !== undefined ? this.lower(f.throws) : undefined;
    // Keyed by types alone, as parameter names don't make another function type, so
    // `Box<(n: i64) => i64>` and `Box<(m: i64) => i64>` are one class; the first spelling met is shown.
    const key = this.callableKey(f, params, returns, throws);
    let i = this.callables.get(key);
    if (i === undefined) {
      i = this.interfaceType(shown);
      let ir = this.rec(i);
      const method: Method =
        throws !== undefined
          ? { name: "call", params: [...params], returns, throws }
          : { name: "call", params: [...params], returns };
      ir.methods.push(method);
      this.setRec(i, ir);
      this.callables.set(key, i);
      const waits = this.signsUnfinished(params, returns);
      const madeFn = this.made<FunctionType>(
        { ...f, shown, params, returns, throws, fields: [] },
        `callable ${key}`,
        true,
      );
      this.callableOf.set(i, madeFn);
      if (waits) {
        this.awaiting.push(madeFn);
        this.awaiting.push(i);
      }
    }
    if (shown === this.rec(i).name) return this.dynType(i);
    let spelled = this.spellings.get(`${key} ${shown}`);
    if (spelled === undefined) {
      const dyn = this.dynType(i);
      spelled = this.made<DynType>(
        {
          kind: "dyn",
          of: i,
          fields: [],
          shown,
          least: leastArgs(f.names, f.params.length),
        },
        this.keyText(dyn),
        true,
      );
      this.spellings.set(`${key} ${shown}`, spelled);
    }
    return spelled;
  }

  private callableKey(
    f: Ref<FunctionRecord>,
    params: Ref<Type[]>,
    returns: Type,
    throws: Type | undefined,
  ): string {
    const least = leastArgs(f.names, f.params.length);
    const min = least < params.length ? `/${least}` : "";
    return `${f.rest === true ? "..." : ""}${params.map((t) => this.part(t)).join(", ")}${min} => ${this.part(returns)}${throws !== undefined ? ` throws ${this.part(throws)}` : ""}`;
  }

  // Whether two types are one once lowered, with the brands either holds the same.
  private sameKept(this: Mut<this>, a: Type, b: Type): boolean {
    return this.sameLowered(a, b) && this.sameLowered(b, a);
  }

  // Whether a value of t is a class named as a value, or of a constructor type, which `new` calls.
  constructs(t: Type): boolean {
    const r = this.recOf(t);
    if (r === undefined) return false;
    if (r.kind === "ref") return this.constructs(r.to);
    if (r.kind === "param") {
      const stands = r.concrete ?? r.bound;
      return stands !== undefined && this.constructs(stands);
    }
    if (r.kind === "dyn") {
      const fn = this.callableOf.get(r.of);
      return fn !== undefined && this.constructs(fn);
    }
    return (
      (r.kind === "function" || r.kind === "closure") && r.construct === true
    );
  }

  // Whether two stored callables take and give the same types, so either holds the other's value.
  sameCallable(this: Mut<this>, a: Type, b: Type): boolean {
    const fnOf = (t: Type): FunctionRecord | undefined => {
      if (typeof t === "string") return undefined;
      const r = this.recRef(t);
      const fn = r.kind === "dyn" ? this.callableOf.get(r.of) : undefined;
      return fn !== undefined ? this.rec(fn) : undefined;
    };
    const f = fnOf(a);
    const g = fnOf(b);
    return (
      f !== undefined &&
      g !== undefined &&
      f.params.length === g.params.length &&
      (f.rest === true) === (g.rest === true) &&
      (f.construct === true) === (g.construct === true) &&
      f.params.every((p, i) => this.sameKept(p, g.params[i as usize]!)) &&
      this.sameKept(f.returns, g.returns) &&
      (f.throws !== undefined ? this.lower(f.throws) : undefined) ===
        (g.throws !== undefined ? this.lower(g.throws) : undefined)
    );
  }

  // A function type, or a `Promise<T>`, where a value is stored becomes its boxed form, inside
  // arrays too.
  stored(this: Mut<this>, t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.rec(t);
    // A generic function type, like an interface, describes a value without being one.
    if (r.kind === "function" && r.generic !== undefined) return t;
    if (r.kind === "function") return this.callableType(t as FunctionType);
    // A `Promise<T>` stored holds a future, boxed.
    if (r.kind === "interface" && this.promised.has(t as InterfaceType))
      return this.dynType(t as InterfaceType);
    if (r.kind !== "array" && r.kind !== "fixed" && r.kind !== "map") return t;
    let seen = new TypeSet<Type>();
    return this.storedIn(t, seen);
  }

  private storedIn(this: Mut<this>, t: Type, seen: Mut<TypeSet<Type>>): Type {
    if (typeof t === "string" || seen.has(t)) return t;
    seen.add(t);
    const r = this.rec(t);
    if (r.kind === "function" && r.generic !== undefined) return t;
    if (r.kind === "function") return this.callableType(t as FunctionType);
    if (r.kind === "interface" && this.promised.has(t as InterfaceType))
      return this.dynType(t as InterfaceType);
    if (r.kind === "array") {
      const element = this.storedIn(r.element, seen);
      return element === r.element
        ? t
        : this.arrayType(element, r.typed, r.readonly);
    }
    if (r.kind === "fixed") {
      const element = this.storedIn(r.element, seen);
      return element === r.element
        ? t
        : this.fixedType(element, r.size, r.simd === true, r.readonly);
    }
    if (r.kind === "map") {
      const value = this.storedIn(r.value, seen);
      return value === r.value
        ? t
        : this.mapType(r.key, value, r.set, r.dict, r.readonly);
    }
    return t;
  }

  // A type argument holds its values, so a function type or a closure's type given as one is a
  // stored callable, as Rust's `Box<dyn Fn>` is.
  heldArgument(this: Mut<this>, t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.rec(t);
    if (
      (r.kind !== "function" && r.kind !== "closure") ||
      r.generic !== undefined
    )
      return t;
    if (r.kind === "function") return this.callableType(t as FunctionType);
    // An async closure gives a Promise, as a written `() => Promise<T> throws E` does.
    const gives = this.recOf(r.returns);
    const future = gives?.kind === "future" ? gives : undefined;
    // What it gives widens as a `let` would, so `() => "a"` and `() => "b"` meet as `() => string`.
    const returns =
      future !== undefined
        ? this.promiseInterface(future.gives, future.throws)
        : this.widenLet(r.returns);
    const fn = this.functionType(
      r.params.map((_, i) => `p${i}`),
      r.params,
      returns,
      r.throws,
      r.rest === true,
      r.construct === true,
    );
    // Shown as the closure was written, with its own parameter names, when that is still its type.
    return returns === r.returns
      ? this.callableFrom({ ...this.rec(fn), shown: this.show(t) })
      : this.callableType(fn);
  }

  private blocks = new Map<string, BlockType>();

  // Whether a value crosses between Fish and JS converted on the way: a string, a number, a
  // boolean, empty, a literal, a JS value or handle, and unions, arrays, tuples and objects of them.
  // A Fish type holding itself has no JS form yet, as converting it would never end: `within` is
  // the types the walk is inside.
  jsConverts(t: Type): boolean {
    let within = new TypeSet<Type>();
    return this.jsConvertsIn(t, within);
  }

  private jsConvertsIn(t: Type, within: Mut<TypeSet<Type>>): boolean {
    // An empty array's element type, `never`, holds no value to convert.
    if (
      t === "string" ||
      t === "boolean" ||
      t === "null" ||
      t === "never" ||
      isNumeric(t)
    )
      return true;
    if (typeof t === "string" || within.has(t)) return false;
    const r = this.rec(t);
    if (r.kind === "block") return r.which === "JsValue";
    if (r.kind === "dyn" && this.callableOf.has(r.of)) {
      const fn = this.rec(this.callableOf.get(r.of)!);
      if (fn.throws !== undefined) return false;
      const ret: Type[] = fn.returns === "void" ? [] : [fn.returns];
      for (const u of [...fn.params, ...ret])
        if (!this.jsConvertsIn(u, within)) return false;
      return true;
    }
    if (r.kind === "dyn" && this.promiseElement(r.of) !== undefined)
      return (
        this.promiseElement(r.of) === "void" ||
        this.jsConvertsIn(this.promiseElement(r.of)!, within)
      );
    if (r.kind === "future")
      return (
        this.leafOf.get(t as FutureType)?.method === "jsAwait" &&
        (r.gives === "void" || this.jsConvertsIn(r.gives, within))
      );
    const parts: Type[] | undefined =
      r.kind === "ref"
        ? [r.to]
        : r.kind === "param"
          ? r.concrete === undefined
            ? undefined
            : [r.concrete]
          : r.kind === "union"
            ? r.members
            : r.kind === "array" || r.kind === "fixed"
              ? [r.element]
              : r.kind === "object"
                ? r.fields.map((f) => f.type)
                : r.kind === "literal"
                  ? []
                  : undefined;
    if (parts === undefined) return false;
    within.add(t);
    let all = true;
    for (const u of parts)
      if (!this.jsConvertsIn(u, within)) {
        all = false;
        break;
      }
    within.delete(t);
    return all;
  }

  // A value JS keeps once it is given: a stored callable or a stored Promise, or what is stored as
  // one, a closure, a function or a future. Given to JS, it is handed over.
  keptByJs(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.rec(t);
    if (r.kind === "dyn")
      return (
        this.callableOf.has(r.of) || this.promiseElement(r.of) !== undefined
      );
    return (
      r.kind === "closure" ||
      r.kind === "function" ||
      r.kind === "future" ||
      r.kind === "handle"
    );
  }

  // What a package's parameter takes: a function type is a callback that JS may keep, so a stored
  // callable, owning what it uses; a `Promise<T>` is a stored one, as the task settling the JS
  // promise owns it; an object type is a handle of that shape, which a Fish value of it meets by
  // being made a new JS object.
  jsTakes(this: Mut<this>, t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.rec(t);
    if (r.kind === "union") {
      const members = r.members.map((u) => this.jsTakes(u));
      return this.unionType(members);
    }
    if (
      r.kind === "function" ||
      (r.kind === "interface" &&
        this.promiseElement(t as InterfaceType) !== undefined)
    )
      return this.stored(t);
    // An element already stored as a callback or a Promise is one JS keeps, as a parameter is.
    if (r.kind === "dyn" && this.keptByJs(t)) return t;
    if (r.kind === "array") {
      const element = this.jsTakes(r.element);
      return this.arrayType(element);
    }
    return this.jsView(t);
  }

  // What a variable of type `declared` holding a JsValue reads as where `typeof` narrowed it to
  // `read`: one kind of value, read out of JS, or several, which leave it the JsValue.
  jsRead(
    declared: Type,
    read: Type | undefined,
  ): "one" | "several" | undefined {
    if (read === undefined) return undefined;
    const ref = this.recOf(declared);
    const held = ref?.kind === "ref" ? ref.to : declared;
    const union = this.recOf(held);
    const members = union?.kind === "union" ? union.members : [held];
    if (!members.some((t) => this.isPlainJs(t))) return undefined;
    const kinds = (u: Type) =>
      (u === "string" || u === "f64" || u === "boolean") &&
      !members.includes(u);
    const readRec = this.recOf(read);
    const reads = (readRec?.kind === "union" ? readRec.members : [read]).filter(
      (u) => kinds(u),
    );
    if (reads.length === 0) return undefined;
    return reads.length === 1 && kinds(read) ? "one" : "several";
  }

  blockType(
    this: Mut<this>,
    which: BlockRecord["which"],
    of: Type = "void",
  ): BlockType {
    const key = `${which} ${this.part(of)}`;
    let t = this.blocks.get(key);
    if (t === undefined) {
      t = this.made<BlockType>(
        { kind: "block", which, of, fields: [] },
        key,
        true,
      );
      this.blocks.set(key, t);
    }
    return t;
  }
  private leaves = new Map<string, FutureType>();
  leafOf = new TypeMap<
    FutureType,
    { method: Leaf; of: Type; signal: boolean }
  >();

  // Each leaf's frame after its state: what it waits on, then what it carries.
  private leafFrame(this: Mut<this>, method: Leaf, of: Type): Field[] {
    switch (method) {
      case "sleep":
        return [{ name: "deadline", type: "i64" }];
      case "acquire":
        return [
          { name: "block", type: this.blockType("Semaphore") },
          { name: "slots", type: "i64" },
        ];
      case "send":
        return [
          { name: "block", type: this.blockType("Channel", of) },
          { name: "value", type: of },
        ];
      case "receive":
        return [{ name: "block", type: this.blockType("Channel", of) }];
      case "bind":
        return [
          { name: "host", type: "string" },
          { name: "port", type: "i64" },
        ];
      case "connect":
        return [
          { name: "socket", type: this.blockType("TcpStream") },
          { name: "host", type: "string" },
          { name: "port", type: "i64" },
        ];
      case "accept":
        return [{ name: "block", type: this.blockType("TcpListener") }];
      case "read":
        return [
          { name: "block", type: this.blockType("TcpStream") },
          { name: "max", type: "i64" },
        ];
      case "write":
        return [
          { name: "block", type: this.blockType("TcpStream") },
          { name: "bytes", type: this.arrayType("u8") },
          { name: "written", type: "i64" },
        ];
      // A UDP socket's waits; a send with no host goes to the connected peer.
      case "sendTo":
        return [
          { name: "block", type: this.blockType("UdpSocket") },
          { name: "bytes", type: this.arrayType("u8") },
          { name: "host", type: "string" },
          { name: "port", type: "i64" },
        ];
      case "receiveFrom":
        return [{ name: "block", type: this.blockType("UdpSocket") }];
      case "udpConnect":
        return [
          { name: "block", type: this.blockType("UdpSocket") },
          { name: "host", type: "string" },
          { name: "port", type: "i64" },
        ];
      case "readFile":
        return [
          { name: "path", type: "string" },
          { name: "job", type: this.blockType("FileJob") },
        ];
      case "writeFile":
        return [
          { name: "path", type: "string" },
          { name: "bytes", type: this.arrayType("u8") },
          { name: "job", type: this.blockType("FileJob") },
        ];
      case "timerNext":
        return [];
      // A JS promise, and whether the task already waits for it to settle.
      case "jsAwait":
        return [
          { name: "promise", type: this.blockType("JsValue") },
          { name: "waiting", type: "i32" },
        ];
      // An async generator's `next()`, which runs the generator where it lives, in the awaiting task.
      default:
        return [{ name: "generator", type: this.refType(of, true) }];
    }
  }

  // A leaf future: what it gives, what it may throw, and whether it was given an AbortSignal, whose
  // count and waiting flag end its frame.
  leafFuture(
    this: Mut<this>,
    method: Leaf,
    of: Type,
    given?: Type,
    signal = false,
  ): FutureType {
    // An async generator's `next()` throws what the generator does.
    const generator = method === "next" ? this.recOf(of) : undefined;
    const throws =
      given ?? (generator?.kind === "generator" ? generator.throws : undefined);
    const key = `${method} ${this.part(of)} ${throws !== undefined ? this.part(throws) : ""} ${signal}`;
    let t = this.leaves.get(key);
    if (t === undefined) {
      let frame: Field[] = [
        { name: "state", type: "i32" },
        ...this.leafFrame(method, of),
      ];
      if (signal) {
        frame.push({ name: "signal", type: this.blockType("AbortSignal") });
        frame.push({ name: "waiting", type: "i32" });
      }
      const gives: Type =
        method === "acquire"
          ? this.blockType("Permit")
          : method === "receive" || method === "timerNext"
            ? this.unionType([of, "null"])
            : method === "bind"
              ? of === "void"
                ? this.blockType("TcpListener")
                : of
              : method === "connect" || method === "accept"
                ? of === "void"
                  ? this.blockType("TcpStream")
                  : of
                : method === "read" || method === "readFile"
                  ? this.arrayType("u8")
                  : method === "jsAwait"
                    ? of
                    : method === "next"
                      ? this.nextResult(this.rec(of as GeneratorType).yields)
                      : method === "receiveFrom"
                        ? of === "void"
                          ? this.datagram()
                          : this.arrayType("u8")
                        : "void";
      t = this.made<FutureType>(
        {
          kind: "future",
          name: method,
          gives,
          throws,
          fields: [],
          params: [],
          frame,
          concrete: true,
        },
        `leaf ${key}`,
        true,
      );
      this.leaves.set(key, t);
      this.leafOf.set(t, { method, of, signal });
    }
    return t;
  }

  private handles = new Map<string, HandleType>();

  // Whether a type is `never`, directly or through concrete type-parameter bindings.
  isNever(t: Type): boolean {
    let cur = t;
    while (typeof cur !== "string") {
      const r = this.recRef(cur);
      if (r.kind !== "param" || r.concrete === undefined) return false;
      cur = r.concrete;
    }
    return cur === "never";
  }

  handleType(
    this: Mut<this>,
    gives: Type,
    throws: Type | undefined,
  ): HandleType {
    const err =
      throws === undefined || this.isNever(throws) ? undefined : throws;
    const key = `handle ${this.part(gives)} ${err !== undefined ? this.part(err) : ""}`;
    let t = this.handles.get(key);
    if (t === undefined) {
      t = this.made<HandleType>(
        { kind: "handle", gives, throws: err, fields: [] },
        key,
        true,
      );
      this.handles.set(key, t);
    }
    return t;
  }

  // What `handle.join()` gives: the task's handle, awaited as throwing a TaskPanic too.
  joinedType(this: Mut<this>, base: HandleType, panic: Type): HandleType {
    const key = `joined ${this.part(base)} ${this.part(panic)}`;
    let t = this.handles.get(key);
    if (t === undefined) {
      const { gives, throws } = this.rec(base);
      const allThrows =
        throws !== undefined ? this.unionType([throws, panic]) : panic;
      t = this.made<HandleType>(
        {
          kind: "handle",
          gives,
          throws: allThrows,
          fields: [],
          joined: { base, panic },
        },
        key,
        true,
      );
      this.handles.set(key, t);
    }
    return t;
  }

  futureType(
    this: Mut<this>,
    name: string,
    concrete: boolean,
    of: string = name,
  ): FutureType {
    const key = this.declaredKey("future", `${of} ${concrete}`);
    const t = this.made<FutureType>(
      {
        kind: "future",
        name,
        gives: "void",
        fields: [],
        params: [],
        frame: [],
        concrete,
      },
      key,
    );
    return t;
  }
  combinedOf = new TypeMap<FutureType, Combined>();

  // What a future in a combined one gives, null for nothing, and what it throws.
  givenBy(f: FutureType | HandleType | DynType): Type {
    const r = this.rec(f);
    const gives = r.kind === "dyn" ? this.promiseElement(r.of)! : r.gives;
    return gives === "void" ? "null" : gives;
  }

  // An `allSettled` outcome, as JavaScript gives it: fulfilled with the value, or, for a future that
  // can throw, rejected with what it threw.
  settledType(this: Mut<this>, gives: Type, thrown: Type | undefined): Type {
    const { fulfilled, rejected } = this.settledParts(gives, thrown);
    return rejected !== undefined
      ? this.unionType([fulfilled, rejected])
      : fulfilled;
  }

  settledParts(
    this: Mut<this>,
    gives: Type,
    thrown: Type | undefined,
  ): { fulfilled: ObjectType; rejected?: ObjectType } {
    const fulfilledTag = this.literalType("fulfilled");
    const fulfilled = this.objectType([
      { name: "status", type: fulfilledTag },
      { name: "value", type: gives },
    ]);
    if (thrown === undefined) return { fulfilled };
    const rejectedTag = this.literalType("rejected");
    const rejected = this.objectType([
      { name: "status", type: rejectedTag },
      { name: "reason", type: thrown },
    ]);
    return { fulfilled, rejected };
  }

  private makeCombinedFuture(
    this: Mut<this>,
    c: Combined,
    gives: Type,
    throws: Type | undefined,
    frame: Field[],
  ): FutureType {
    let params: Field[] = [];
    for (const f of c.futures) {
      const r = this.rec(f);
      if (r.kind === "future") for (const p of r.params) params.push({ ...p });
    }
    const signals =
      c.signals !== undefined
        ? ` ${c.signals.map((x) => (x ? "s" : "f")).join("")}`
        : "";
    const key = this.declaredKey(
      "future",
      `Promise.${c.kind} ${c.futures.map((f) => this.part(f)).join(",")}${signals}`,
      "",
      true,
    );
    const err =
      throws === undefined || this.isNever(throws) ? undefined : throws;
    const t = this.made<FutureType>(
      {
        kind: "future",
        name: `Promise.${c.kind}`,
        gives,
        throws: err,
        fields: [],
        params,
        frame,
        concrete: true,
      },
      key,
    );
    this.combinedOf.set(t, c);
    return t;
  }

  // What `select` gives: `{ index, value }` for each future in its list by its position there,
  // the AbortSignals' positions left out.
  selectedType(this: Mut<this>, combined: Ref<Combined>): Type {
    let members: Type[] = [];
    for (let i: usize = 0; i < combined.futures.length; i++) {
      if (combined.signals !== undefined && combined.signals[i] === true)
        continue;
      const [index, value] = [
        this.literalType(BigInt(i)),
        this.givenBy(combined.futures[i]!),
      ];
      members.push(
        this.objectType([
          { name: "index", type: index },
          { name: "value", type: value },
        ]),
      );
    }
    return this.unionType(members);
  }

  combinedFuture(this: Mut<this>, combined: Combined): FutureType {
    const { kind, aggregate } = combined;
    if (combined.array !== undefined) {
      const stored = this.givenBy(this.rec(combined.array).element as DynType);
      const settled = kind === "allSettled";
      const kept = settled ? this.settledType(stored, undefined) : stored;
      const written = combined.given ?? stored;
      const given = settled ? this.settledType(written, undefined) : written;
      const frame: Field[] = [
        { name: "state", type: "i32" },
        { name: "futures", type: combined.array },
        { name: "values", type: this.arrayType(kept) },
        { name: "flags", type: this.arrayType("u8") },
      ];
      const gives = kind === "all" || settled ? this.arrayType(given) : given;
      return this.makeCombinedFuture(
        combined,
        gives,
        kind === "any" ? aggregate : undefined,
        frame,
      );
    }
    // Each future's slot keeps its value, its outcome for `allSettled`, or its error for `any`.
    const kept = combined.futures.map((f) =>
      kind === "allSettled"
        ? this.settledType(this.givenBy(f), this.thrownBy(f))
        : kind === "any"
          ? (this.thrownBy(f) ?? "null")
          : this.givenBy(f),
    );
    let frame: Field[] = [{ name: "state", type: "i32" }];
    combined.futures.forEach((f, i) => {
      frame.push({ name: `future${i}`, type: f });
      frame.push({ name: `value${i}`, type: kept[i as usize]! });
      frame.push({ name: `done${i}`, type: "i32" });
    });
    let thrown: Type[] = [];
    for (const f of combined.futures) {
      const th = this.thrownBy(f);
      if (th !== undefined) thrown.push(th);
    }
    const allThrown = thrown.length > 0 ? this.unionType(thrown) : undefined;
    if (kind === "all") {
      const tuple = this.tupleType(kept);
      return this.makeCombinedFuture(combined, tuple, allThrown, frame);
    }
    if (kind === "allSettled") {
      const tuple = this.tupleType(kept);
      return this.makeCombinedFuture(combined, tuple, undefined, frame);
    }
    if (kind === "select") {
      const selected = this.selectedType(combined);
      return this.makeCombinedFuture(combined, selected, allThrown, frame);
    }
    const gives = this.unionType(combined.futures.map((t) => this.givenBy(t)));
    if (kind === "race")
      return this.makeCombinedFuture(combined, gives, allThrown, frame);
    return this.makeCombinedFuture(combined, gives, aggregate, frame);
  }

  // Each `taskGroup` future, by its closure's future; and for each, that future and where the
  // call is written.
  private groups = new TypeMap<FutureType, FutureType>();
  groupOf = new TypeMap<
    FutureType,
    { body: FutureType; at: { start: usize; end: usize } }
  >();

  // A `taskGroup` call's future: its closure's future, the awaiter's handle to the group, then
  // what the closure gave or threw, kept until every task of the group is done. It gives and
  // throws what the closure's future does, which a child's error is converted to.
  groupFuture(
    this: Mut<this>,
    body: FutureType,
    at: { start: usize; end: usize },
  ): FutureType {
    const known = this.groups.get(body);
    if (known !== undefined) return known;
    const r = this.rec(body);
    const { gives, throws, concrete } = r;
    let params: Field[] = [];
    for (const p of r.params) params.push({ ...p });
    const scope = this.blockType("TaskScope");
    const frame: Field[] = [
      { name: "state", type: "i32" },
      { name: "body", type: body },
      { name: "scope", type: scope },
      { name: "value", type: gives === "void" ? "null" : gives },
      { name: "error", type: throws ?? "null" },
    ];
    const key = this.declaredKey(
      "future",
      `taskGroup ${this.part(body)}`,
      "",
      true,
    );
    const t = this.made<FutureType>(
      {
        kind: "future",
        name: "taskGroup",
        gives,
        throws,
        fields: [],
        params,
        frame,
        concrete,
      },
      key,
    );
    this.groups.set(body, t);
    this.groupOf.set(t, { body, at });
    return t;
  }

  private promises = new Map<string, InterfaceType>();
  private promised = new TypeMap<InterfaceType, Type>();
  // What awaiting a `Promise<T> throws E` a function type gives can throw.
  private promiseErrors = new TypeMap<InterfaceType, Type>();

  // `Promise<T>`: any future giving a `T` once awaited, as TypeScript's type of an async result is.
  // With `throws`, one whose await may throw it, as a function type giving it writes.
  promiseInterface(this: Mut<this>, t: Type, throws?: Type): InterfaceType {
    const err =
      throws === undefined || this.isNever(throws) ? undefined : throws;
    const key =
      err === undefined
        ? this.part(t)
        : `${this.part(t)} throws ${this.part(err)}`;
    let found = this.promises.get(key);
    if (found === undefined) {
      const shown = this.show(t);
      found = this.interfaceType(
        err === undefined
          ? `Promise<${shown}>`
          : `Promise<${shown}> throws ${this.show(err)}`,
      );
      this.promises.set(key, found);
      this.promised.set(found, t);
      if (err !== undefined) this.promiseErrors.set(found, err);
    }
    return found;
  }

  // Whether an interface is a `Promise<T>`'s.
  isPromised(t: InterfaceType): boolean {
    return this.promised.has(t);
  }

  // What awaiting a `Promise<T>`, or a boxed one, can throw.
  promiseThrows(t: Type): Type | undefined {
    const r = this.recOf(t);
    const of = r?.kind === "dyn" ? r.of : t;
    return this.kindOf(of) === "interface"
      ? this.promiseErrors.get(of as InterfaceType)
      : undefined;
  }

  // The boxed future a Dyn's async method gives: a `Promise<T>` that borrows the Dyn's value, so
  // it holds a reference, which keeps it from outliving the Dyn or crossing threads.
  private lent = new Map<string, InterfaceType>();
  borrowing = new TypeSet<InterfaceType>();

  lentPromise(this: Mut<this>, t: Type): DynType {
    const key = this.part(t);
    let found = this.lent.get(key);
    if (found === undefined) {
      const shown = this.show(t);
      found = this.interfaceType(`Promise<${shown}>`);
      this.lent.set(key, found);
      this.promised.set(found, t);
      this.borrowing.add(found);
      this.refCache.forget();
    }
    return this.dynType(found);
  }

  // Whether copies of a Dyn share its one value, as Rust's `Arc<dyn Trait>` does: so they may when
  // nothing through its interface changes or takes over the value. A boxed future never does,
  // since polling changes it.
  sharesDyn(t: DynType): boolean {
    const { of } = this.rec(t);
    return (
      !this.promised.has(of) &&
      this.generatorElement(of, true) === undefined &&
      this.rec(of).methods.every((m) => m.mutable !== true && m.owned !== true)
    );
  }

  // What a `Promise<T>` gives, when the interface is one.
  promiseElement(t: Type): Type | undefined {
    return this.kindOf(t) === "interface"
      ? this.promised.get(t as InterfaceType)
      : undefined;
  }

  private regexes = new Map<string, RegexType>();

  regexType(
    this: Mut<this>,
    pattern: string,
    flags: string,
    captures: RegexRecord["captures"],
    source: string = pattern,
  ): RegexType {
    const key = `regex ${flags} ${pattern}`;
    let t = this.regexes.get(key);
    if (t === undefined) {
      t = this.made<RegexType>(
        { kind: "regex", source, pattern, flags, captures, fields: [] },
        key,
      );
      this.regexes.set(key, t);
    }
    return t;
  }

  // One per alias instance a program's types lead back to; the checker keeps them by instance.
  recursiveType(this: Mut<this>, name: string, args: Type[]): RecursiveType {
    const from = `${this.written(name)}<${args.map((a) => this.part(a)).join(",")}>`;
    const key = this.declaredKey("recursive", from, "", true);
    const t = this.made<RecursiveType>(
      { kind: "recursive", name, args, of: "never", fields: [] },
      key,
    );
    return t;
  }

  // The recursive type standing for a class or an enum instance, made once for it, so the one
  // made for another instance is found from the instance.
  private heldBlocks = new TypeMap<Exclude<Type, string>, RecursiveType>();
  blockFor(
    this: Mut<this>,
    t: ClassType | UnionType,
    args: Type[],
  ): RecursiveType {
    let back = this.heldBlocks.get(t);
    if (back === undefined) {
      const shown = this.show(t);
      back = this.recursiveType(shown, args);
      this.heldBlocks.set(t, back);
      this.standsFor(back, t);
    }
    return back;
  }
  holdsBlock(this: Mut<this>, t: UnionType, back: RecursiveType) {
    this.heldBlocks.set(t, back);
  }

  // The same recursive type made with other type arguments, registered as the resolver makes it.
  private recursiveInstances = new Map<string, RecursiveType>();
  private recursiveNames = new TypeMap<RecursiveType, string>();
  needed: NeededInstance[] = [];
  noteRecursiveInstance(
    this: Mut<this>,
    name: string,
    key: string,
    t: RecursiveType,
  ) {
    this.recursiveNames.set(t, name);
    this.recursiveInstances.set(key, t);
  }
  private instanceRecursive(
    this: Mut<this>,
    t: RecursiveType,
    args: Type[],
  ): RecursiveType {
    const name = this.recursiveNames.get(t);
    if (name === undefined) return t;
    const key = `${name}<${args.map((a) => this.keyId(a)).join(",")}>`;
    const found = this.recursiveInstances.get(key);
    if (found !== undefined) return found;
    this.needed.push({ kind: "recursive", t, args });
    return t;
  }

  // A recursive type for other type arguments: a class's or an enum's is found from its instance,
  // `of` made with them, which makes the instance without reading its fields; an alias's is
  // remade by the checker.
  private remade(
    this: Mut<this>,
    t: RecursiveType,
    makeOf: (self: Mut<this>) => Type,
    args: Type[],
  ): RecursiveType {
    const stands = this.rec(t).of;
    const kind = this.kindOf(stands);
    if (
      kind === "class" ||
      (kind === "union" && this.heldBlocks.get(stands as UnionType) === t)
    ) {
      const made = makeOf(this);
      const madeKind = this.kindOf(made);
      return madeKind === "class" || madeKind === "union"
        ? this.blockFor(made as ClassType | UnionType, args)
        : t;
    }
    return this.instanceRecursive(t, args);
  }

  // Whether a value of `type` lent where a type parameter is wanted is a part of a value whose type
  // holds itself, the parameter standing for that type: each instance checks it again.
  partOfItself(this: Mut<this>, type: Type, to: Type): boolean {
    const r = this.recOf(to);
    if (
      r?.kind !== "param" ||
      r.concrete !== undefined ||
      r.bound === undefined ||
      this.lower(type) !== this.lower(r.bound)
    )
      return false;
    const bound = r.bound;
    const lowered = this.lower(type);
    return (
      this.ties.has(bound) ||
      this.holdsPart(bound, (u) => {
        if (typeof u === "string") return false;
        const v = this.recRef(u);
        return v.kind === "recursive" && v.of === lowered;
      })
    );
  }

  // The part of a type that keeps `JSON.stringify` and `JSON.parse` from taking its values, or
  // undefined when every part is Json: booleans, numbers, strings and literals, and objects,
  // tuples, arrays, unions and string-keyed Maps of them, with the classes and data enums that
  // `json` says derive it (or, when writing, classes whose `toJSON()` returns a Json type). A
  // class's `#private` fields aren't written, as in JavaScript.
  /** @throws {CompileError} */
  unjson(
    this: Mut<this>,
    t: Type,
    json: TypePred,
    toJsons: Ref<TypeMap<ClassType, Type>>,
  ): Type | undefined {
    let seen = new TypeSet<Type>();
    return this.unjsonIn(t, json, seen, toJsons);
  }

  // Walked with a stack of what is left to look at, in the order a recursive walk would take,
  // so `json` is called rather than handed on: each closure handed on would make another
  // instance of this method where Fish checks it.
  /** @throws {CompileError} */
  private unjsonIn(
    this: Mut<this>,
    start: Type,
    json: TypePred,
    seen: Mut<TypeSet<Type>>,
    toJsons: Ref<TypeMap<ClassType, Type>>,
  ): Type | undefined {
    let onStack = new TypeMap<Type, usize>();
    let toJsonDepth: usize = 0;
    let stack: (
      | { kind: "check"; type: Type }
      | { kind: "leave"; type: Type; isToJson: boolean }
    )[] = [{ kind: "check", type: start }];
    while (stack.length > 0) {
      const step = stack.pop()!;
      if (step.kind === "leave") {
        if (step.isToJson) toJsonDepth--;
        onStack.delete(step.type);
        seen.add(step.type);
        continue;
      }
      const t = step.type;
      // JavaScript throws for a bigint, and JSON has no form for symbols.
      if (typeof t === "string") {
        if (t === "void" || t === "never" || t === "bigint" || t === "symbol")
          return t;
        continue;
      }
      if (onStack.has(t)) {
        if (toJsonDepth > onStack.get(t)!) return t;
        continue;
      }
      if (seen.has(t)) continue;
      const r = this.rec(t);
      if (
        r.kind === "class" &&
        r.raw !== true &&
        r.date !== true &&
        toJsons.has(t as ClassType)
      ) {
        onStack.set(t, toJsonDepth);
        toJsonDepth++;
        stack.push({ kind: "leave", type: t, isToJson: true });
        stack.push({ kind: "check", type: toJsons.get(t as ClassType)! });
        continue;
      }
      let parts: Type[] = [];
      switch (r.kind) {
        case "brand":
          parts = [r.base];
          break;
        case "literal":
        case "pattern":
        case "unknown":
          break;
        case "ref":
          parts = [r.to];
          break;
        case "recursive":
          parts = [r.of];
          break;
        case "param":
          if (r.concrete !== undefined) parts = [r.concrete];
          break;
        case "union":
          parts = r.members.slice();
          break;
        case "array": {
          let el: Type = r.element;
          while (typeof el !== "string") {
            const er = this.recRef(el);
            if (er.kind === "brand") {
              el = er.base;
              continue;
            }
            if (
              er.kind === "param" &&
              er.concrete !== undefined &&
              er.within !== true
            ) {
              el = er.concrete;
              continue;
            }
            if (er.kind === "class" && er.soa === true) return t;
            break;
          }
          parts = [r.element];
          break;
        }
        case "fixed":
          parts = [r.element];
          break;
        case "object":
          if (r.match === true) return t;
          parts = r.fields.map((f) => f.type);
          break;
        case "map":
          if (r.set || this.lower(r.key) !== "string") return t;
          parts = [r.value];
          break;
        case "class": {
          // std's RawJSON is written as its text, and std's Date as ISO 8601 text, so both are
          // Json without deriving it.
          if (r.raw !== true && r.date !== true && !json(t as ClassType))
            return t;
          if (r.raw === true || r.date === true) break;
          const base: Type[] = r.base !== undefined ? [r.base] : [];
          parts = [
            ...base,
            ...r.fields
              .filter(
                (f) =>
                  !f.name.startsWith("#") &&
                  jsonAttributes(r, f.name)?.skip !== true,
              )
              .map((f) => f.type),
          ];
          break;
        }
        case "variant": {
          if (!json(t as VariantType)) return t;
          const of = this.recOf(this.rec(t as VariantType).of);
          const members: Type[] = of?.kind === "union" ? of.members : [t];
          for (const v of members) {
            const w = this.recOf(v);
            if (w?.kind === "variant")
              for (const f of w.fields) parts.push(f.type);
          }
          break;
        }
        default:
          return t;
      }
      onStack.set(t, toJsonDepth);
      stack.push({ kind: "leave", type: t, isToJson: false });
      for (let i = parts.length; i > 0; i--)
        stack.push({ kind: "check", type: parts[i - 1]! });
    }
    return undefined;
  }

  // What reading a place of `t` gives: a recursive type, or a union's recursive members, as the
  // types they stand for, held in a value of their own rather than in a block.
  unfolded(this: Mut<this>, t: Type): Type {
    if (this.kindOf(t) !== "union") return this.unfold(t);
    if (!this.membersOf(t).some((m) => this.kindOf(m) === "recursive"))
      return t;
    const r = this.recOf(t);
    if (
      r?.kind === "union" &&
      r.members.some((m) => this.kindOf(m) === "recursive")
    )
      return this.unionType(
        r.members.map((t) => this.unfold(t)),
        r.name,
      );
    return this.unfold(t);
  }

  private pointers = new Map<string, PointerType>();

  pointerType(this: Mut<this>, to: Type, mutable: boolean): PointerType {
    const key = `${mutable ? "mutptr" : "ptr"} ${this.part(to)}`;
    let t = this.pointers.get(key);
    if (t === undefined) {
      t = this.made<PointerType>(
        { kind: "pointer", to, mutable, fields: [] },
        key,
        true,
      );
      this.pointers.set(key, t);
    }
    return t;
  }

  private interned = new Map<string, ObjectType>();
  private literals = new Map<string, LiteralType>();
  private unions = new Map<string, UnionType>();

  // Each union's payload words, filled in once before codegen; a union made after that is measured
  // when it is asked for.
  unionWords = new TypeMap<UnionType, usize>();
  // The named struct each class, object and union is held as in the IR, set before codegen.
  structNames = new TypeMap<Type, string>();
  // The colors those names come from, which a type made after them is colored from.
  structColors = new TypeMap<Type, [i64, i64]>();
  // The color of each cycle's type by what it holds, which a later type holding the same takes.
  structSignatures = new Map<string, [i64, i64]>();

  // Every union type made so far.
  unionTypes(): UnionType[] {
    let out: UnionType[] = [];
    for (const t of this.unions.values()) out.push(t);
    return out;
  }
  // A key spelled out holds the key of every type inside it, hundreds of kilobytes for a union of
  // the tree's nodes, and nearly every type holds one. So each distinct key has a number, from 1 in
  // the order they are made, and a key is kept with the number of each key inside it in that
  // key's place; `keyOf` spells it out when one is asked for. Two types may share a key and so a
  // number, as a type parameter made twice does.
  // The module constants' types have the first three, each starting with a '~' to sort last in a
  // union.
  private keyIds = new Map<string, usize>([
    ["~sleep", 1],
    ["~yieldNow", 2],
    ["~RegExp", 3],
  ]);
  private keyTexts: string[] = ["~sleep", "~yieldNow", "~RegExp"];
  // Whether each number's key holds numbers to spell out, which text taken as written never does.
  private keyParts: boolean[] = [false, false, false];
  private keyNumbers = constantNumbers();
  private memberOrders = new Map<string, Type[]>();
  private unionMemberSets = new TypeMap<UnionType, TypeSet<Type>>();
  private membersForCache = new Map<string, Type[]>();
  // How many types of each kind have been made from what a key's digest stands for.
  private declared = new Map<string, usize>();

  // The key of a type that is a type of its own each time one is made, as a class or a closure is:
  // a digest of what it is made from, numbered past the first made from the same. So the key, and
  // the order a union keeps its members in, follows what each member is rather than how many types
  // were made before it, which the order bodies are checked in decides. `first` goes before the
  // digest: a class's or an interface's name, so a union of classes is kept, and shown, in the order
  // of their names, and an enum variant's place.
  // `parts` says `from` was built with `part` and `written`, to be spelled out for the digest.
  private declaredKey(
    this: Mut<this>,
    kind: string,
    from: string,
    first = "",
    parts = false,
  ): string {
    const digest = parts ? this.digested(from) : fullDigest(from);
    const stem =
      first === "" ? `${kind} ${digest}` : `${kind} ${first} ${digest}`;
    const made = this.declared.get(stem) ?? 0;
    this.declared.set(stem, made + 1);
    return made === 0 ? stem : `${stem}.${made}`;
  }

  // The digest of text built of parts once spelled out, kept by the text as built: a function type
  // is made anew wherever its signature is written, and spelling a signature out reads the key of
  // every type in it.
  private digests = new Map<string, string>();
  private digested(this: Mut<this>, from: string): string {
    const known = this.digests.get(from);
    if (known !== undefined) return known;
    let out: string[] = [];
    this.spellParts(from, out);
    const digest = fullDigest(out.join(""));
    this.digests.set(from, digest);
    return digest;
  }

  // A new type: its record kept in the arena, and interned under `key`.
  // `parts` says the key was built with `part` and `quoted`, so it holds numbers to spell out.
  private made<T extends Exclude<Type, string>>(
    this: Mut<this>,
    record: RecordOf<T>,
    key: string,
    parts = false,
  ): T {
    const t = (this.arena.length + FIRST_ID) as T;
    this.arena.push(record);
    const n = this.numbered(key, parts);
    this.keyNumbers.set(t, n);
    return t;
  }

  // The number of a key, or of text a key holds in place of itself; 0 is the empty key, which the
  // object type of no fields has. Text taken as written that holds a mark is numbered apart from a key
  // built of parts that reads the same.
  private numbered(this: Mut<this>, key: string, parts: boolean): usize {
    if (key === "") return 0;
    const named = !parts && key.includes("\u0001") ? `\u0000${key}` : key;
    const known = this.keyIds.get(named);
    if (known !== undefined) return known;
    this.keyTexts.push(key);
    this.keyParts.push(parts);
    this.keyIds.set(named, this.keyTexts.length);
    return this.keyTexts.length;
  }

  // What a key holds in place of the key of `t`: its number between two marks no key part has,
  // since a field's name is quoted with its control characters escaped and the rest are words and
  // numbers. A primitive is its name.
  private part(t: Type): string {
    return typeof t === "string" ? t : `\u0001${this.keyNumbers.get(t)!}\u0002`;
  }

  // What a key holds in place of text that may hold anything, which is spelled out as it is.
  private quoted(this: Mut<this>, text: string): string {
    return `\u0001${this.numbered(text, false)}\u0003`;
  }

  // A name as text built of parts holds it: itself, or quoted when it holds a mark.
  private written(this: Mut<this>, text: string): string {
    return text.includes("\u0001") ? this.quoted(text) : text;
  }

  // A type's key as it is kept.
  private keyText(t: Exclude<Type, string>): string {
    const n = this.keyNumbers.get(t)!;
    return n === 0 ? "" : this.keyTexts[n - 1]!;
  }

  // Adds the key numbered `n` to `out` spelled out, each number in it replaced by its own key
  // spelled out, in braces where it stands for a type.
  private spell(n: usize, out: Mut<string[]>): void {
    if (n === 0) return;
    if (this.keyParts[n - 1]!) this.spellParts(this.keyTexts[n - 1]!, out);
    else out.push(this.keyTexts[n - 1]!);
  }

  // Adds text built with `part` and `quoted` to `out`, each number in it spelled out.
  private spellParts(key: string, out: Mut<string[]>): void {
    let from: i64 = 0;
    while (true) {
      const at = key.indexOf("\u0001", from);
      if (at < 0) {
        if (from < (key.length as i64)) out.push(key.slice(from));
        return;
      }
      if (at > from) out.push(key.slice(from, at));
      const [inner, end] = numberAt(key, at as usize);
      const type = key.charCodeAt(end) === 2;
      if (type) out.push("{");
      this.spell(inner, out);
      if (type) out.push("}");
      from = (end + 1) as i64;
    }
  }

  // The record of the type with id `id`, if this program has one.
  typeOf(id: usize): TypeRecord | undefined {
    return id >= FIRST_ID && id - FIRST_ID < this.arena.length
      ? copyRecord(this.arena[id - FIRST_ID]!)
      : undefined;
  }

  // A class's key is unique to its declaration, since two programs may reuse a class name.
  classType(
    this: Mut<this>,
    name: string,
    generic?: ClassRecord["generic"],
  ): ClassType {
    const from =
      generic === undefined
        ? name
        : `${this.written(name)} ${this.written(generic.name)}<${generic.args.map((a) => this.part(a)).join(",")}>`;
    const key = this.declaredKey(
      "class",
      from,
      generic === undefined ? name : generic.name,
      generic !== undefined,
    );
    const t = this.made<ClassType>(
      { kind: "class", name, fields: [], generic },
      key,
    );
    return t;
  }

  interfaceType(this: Mut<this>, name: string): InterfaceType {
    const key = this.declaredKey("interface", name, name.split("<")[0]!);
    const t = this.made<InterfaceType>(
      { kind: "interface", name, fields: [], methods: [] },
      key,
    );
    return t;
  }

  generatorType(
    this: Mut<this>,
    name: string,
    concrete: boolean,
    async = false,
    of: string = name,
  ): GeneratorType {
    const key = this.declaredKey("generator", `${of} ${concrete} ${async}`);
    const rec: GeneratorRecord = async
      ? {
          kind: "generator",
          name,
          yields: "never",
          fields: [],
          params: [],
          frame: [],
          concrete,
          async: true,
        }
      : {
          kind: "generator",
          name,
          yields: "never",
          fields: [],
          params: [],
          frame: [],
          concrete,
        };
    const t = this.made<GeneratorType>(rec, key);
    return t;
  }

  // What `receiveFrom()` gives: a datagram's bytes and its sender, named as `sendTo` takes them.
  datagram(this: Mut<this>): ObjectType {
    const bytes = this.arrayType("u8");
    return this.objectType([
      { name: "bytes", type: bytes },
      { name: "host", type: "string" },
      { name: "port", type: "i64" },
    ]);
  }

  // What a socket's `localAddr()` and `peerAddr()` give, named as `sendTo` takes an address.
  address(this: Mut<this>): ObjectType {
    return this.objectType([
      { name: "host", type: "string" },
      { name: "port", type: "i64" },
    ]);
  }

  // What `next()` gives: the next value, or that the generator has finished, with what it
  // returned when it declares that.
  nextResult(this: Mut<this>, t: Type, returns?: Type): Type {
    const falseType = this.literalType(false);
    const trueType = this.literalType(true);
    const next = this.objectType([
      { name: "done", type: falseType },
      { name: "value", type: t },
    ]);
    const done = this.objectType(
      returns === undefined
        ? [{ name: "done", type: trueType }]
        : [
            { name: "done", type: trueType },
            { name: "value", type: returns },
          ],
    );
    return this.unionType([next, done]);
  }

  private generators = new Map<string, InterfaceType>();
  private elements = new TypeMap<InterfaceType, Type>();
  private sent = new TypeMap<InterfaceType, Type>();
  private returned = new TypeMap<InterfaceType, Type>();
  private asyncElements = new TypeMap<InterfaceType, Type>();

  // `Generator<T>`: anything whose `next()` gives `T`s, as TypeScript's type of a generator is.
  // `Generator<T, void, N>` is one whose `next(x)` takes `N`s too, and `Generator<T, R>` one whose
  // last `next()` gives what it returned. `void`, as itself or what a type parameter stands for, has
  // no value: one sending or returning it sends or returns nothing, and one yielding it yields
  // `undefined`, as in JavaScript.
  generatorInterface(
    this: Mut<this>,
    yielded: Type,
    sending?: Type,
    returning?: Type,
  ): InterfaceType {
    const none = this.lower(yielded) === "void";
    const t: Type = none ? "null" : yielded;
    const sends = this.valued(sending);
    const returned = this.valued(returning);
    // One written to be sent `void` is resumed with nothing, which one taking values may not allow.
    const unsent = sending !== undefined && sends === undefined;
    const key = `${none ? "void" : this.part(t)}${unsent ? " sends void" : ""}${returned === undefined ? "" : ` returns ${this.part(returned)}`}${sends === undefined ? "" : ` sends ${this.part(sends)}`}`;
    let found = this.generators.get(key);
    if (found === undefined) {
      let args = [none ? "void" : this.show(t)];
      if (returned !== undefined || sending !== undefined)
        args.push(returned === undefined ? "void" : this.show(returned));
      if (sending !== undefined)
        args.push(sends === undefined ? "void" : this.show(sends));
      found = this.interfaceType(`Generator<${args.join(", ")}>`);
      const returns = this.nextResult(t, returned);
      let ir = this.rec(found);
      ir.methods.push({ name: "next", params: [], returns });
      this.setRec(found, ir);
      this.generators.set(key, found);
      this.elements.set(found, t);
      if (none) this.yieldsNone.add(found);
      if (unsent) this.unsent.add(found);
      if (sends !== undefined) this.sent.set(found, sends);
      if (returned !== undefined) this.returned.set(found, returned);
    }
    return found;
  }

  // The generator interfaces written to yield `void`, and those written to be sent it.
  private yieldsNone = new TypeSet<InterfaceType>();
  private unsent = new TypeSet<InterfaceType>();

  // Whether a generator interface was written as one that is sent `void`.
  sentVoid(t?: Type): boolean {
    return (
      t !== undefined &&
      this.kindOf(t) === "interface" &&
      this.unsent.has(t as InterfaceType)
    );
  }

  // Whether a generator interface was written as one that yields `void`.
  yieldsVoid(t?: Type): boolean {
    return (
      t !== undefined &&
      this.kindOf(t) === "interface" &&
      this.yieldsNone.has(t as InterfaceType)
    );
  }

  // Whether `undefined` is one of a type's values.
  hasUndefined(this: Mut<this>, t: Type): boolean {
    const low = this.lower(t);
    if (low === "null" || low === "void" || this.isUnknown(low)) return true;
    return (
      this.kindOf(low) === "union" &&
      this.recUnion(low as UnionType).members.includes("null")
    );
  }

  private valued(this: Mut<this>, t?: Type): Type | undefined {
    return t === undefined || this.lower(t) === "void" ? undefined : t;
  }

  private loweredAs(
    this: Mut<this>,
    t: Type,
    keep: boolean,
    patterns: boolean,
  ): Type {
    return keep ? this.lowerKeepingBrands(t, patterns) : this.lower(t);
  }

  // The generator or promise interface `of` stands for with what it yields or gives lowered, or
  // undefined when `of` is neither or lowering changes nothing. These are made from what they
  // carry rather than from type arguments, so lowering a generic one's arguments can't reach them.
  private generatorLowered(
    this: Mut<this>,
    of: InterfaceType,
    keep = false,
    patterns = false,
  ): InterfaceType | undefined {
    const gives = this.promised.get(of);
    if (gives !== undefined) {
      const lowered = this.loweredAs(gives, keep, patterns);
      const thrown = this.promiseErrors.get(of);
      const loweredThrown =
        thrown === undefined
          ? undefined
          : this.loweredAs(thrown, keep, patterns);
      if (lowered === gives && loweredThrown === thrown) return undefined;
      if (!this.borrowing.has(of))
        return this.promiseInterface(lowered, loweredThrown);
      const lent = this.lentPromise(lowered);
      return this.rec(lent).of;
    }
    const sends = this.sent.get(of);
    const sendsLowered =
      sends === undefined ? undefined : this.loweredAs(sends, keep, patterns);
    const sending: Type | undefined = this.unsent.has(of)
      ? "void"
      : sendsLowered;
    const none = this.yieldsNone.has(of);
    const yieldsAsync = this.asyncElements.get(of);
    if (yieldsAsync !== undefined) {
      const lowered = this.loweredAs(yieldsAsync, keep, patterns);
      return lowered === yieldsAsync && sendsLowered === sends
        ? undefined
        : this.asyncGeneratorInterface(none ? "void" : lowered, sending);
    }
    const yields = this.elements.get(of);
    if (yields === undefined) return undefined;
    const lowered = this.loweredAs(yields, keep, patterns);
    const returned = this.returned.get(of);
    const returnedLowered =
      returned === undefined
        ? undefined
        : this.loweredAs(returned, keep, patterns);
    if (
      lowered === yields &&
      sendsLowered === sends &&
      returnedLowered === returned
    )
      return undefined;
    return this.generatorInterface(
      none ? "void" : lowered,
      sending,
      returnedLowered,
    );
  }

  // `AsyncGenerator<T>`: anything whose awaited `next()` gives `T`s. `AsyncGenerator<T, void, N>`
  // is one whose `next(x)` takes `N`s too.
  asyncGeneratorInterface(
    this: Mut<this>,
    yielded: Type,
    sending?: Type,
  ): InterfaceType {
    const none = this.lower(yielded) === "void";
    const t: Type = none ? "null" : yielded;
    const sends = this.valued(sending);
    const unsent = sending !== undefined && sends === undefined;
    const key = `async ${none ? "void" : this.part(t)}${unsent ? " sends void" : ""}${sends === undefined ? "" : ` sends ${this.part(sends)}`}`;
    let found = this.generators.get(key);
    if (found === undefined) {
      const gives = none ? "void" : this.show(t);
      const shown =
        sending === undefined
          ? gives
          : `${gives}, void, ${sends === undefined ? "void" : this.show(sends)}`;
      found = this.interfaceType(`AsyncGenerator<${shown}>`);
      const next = this.nextResult(t);
      const returns = this.promiseInterface(next);
      let ir = this.rec(found);
      ir.methods.push({ name: "next", params: [], returns });
      this.setRec(found, ir);
      this.generators.set(key, found);
      this.asyncElements.set(found, t);
      if (none) this.yieldsNone.add(found);
      if (unsent) this.unsent.add(found);
      if (sends !== undefined) this.sent.set(found, sends);
    }
    return found;
  }

  // What a generator, or a type parameter standing for one or bounded by `Generator<T>`, yields.
  // `async` asks the same of an async generator and `AsyncGenerator<T>`.
  yieldsOf(t: Type, async = false): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.rec(t);
    if (r.kind === "generator")
      return (r.async === true) === async ? r.yields : undefined;
    if (r.kind === "dyn")
      return async ? this.generatorElement(r.of, true) : undefined;
    if (r.kind === "param")
      return r.concrete !== undefined
        ? this.yieldsOf(r.concrete, async)
        : r.bound !== undefined
          ? this.generatorElement(r.bound, async)
          : undefined;
    return this.generatorElement(t, async);
  }

  // What a generator's `next(x)` takes, or a type parameter's standing for one or bounded by
  // `Generator<T, void, N>`.
  generatorSends(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.rec(t);
    if (r.kind === "generator") return r.sends;
    if (r.kind === "param")
      return r.concrete !== undefined
        ? this.generatorSends(r.concrete)
        : r.bound !== undefined
          ? this.generatorSends(r.bound)
          : undefined;
    return r.kind === "interface"
      ? this.sent.get(t as InterfaceType)
      : undefined;
  }

  // What a generator's last `next()` gives, or a type parameter's standing for one or bounded by
  // `Generator<T, R>`.
  generatorReturns(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.rec(t);
    if (r.kind === "generator") return r.returns;
    if (r.kind === "param")
      return r.concrete !== undefined
        ? this.generatorReturns(r.concrete)
        : r.bound !== undefined
          ? this.generatorReturns(r.bound)
          : undefined;
    return r.kind === "interface"
      ? this.returned.get(t as InterfaceType)
      : undefined;
  }

  // What advancing a generator, or a type parameter standing for one, may throw.
  generatorThrows(t: Type): Type | undefined {
    if (typeof t === "string") return undefined;
    const r = this.rec(t);
    if (r.kind === "generator") return r.throws;
    return r.kind === "param" && r.concrete !== undefined
      ? this.generatorThrows(r.concrete)
      : undefined;
  }

  private iterables = new TypeMap<InterfaceType, Type>();

  // `Iterable<T>`: anything `for...of` reads `T`s from. Its one method is a class's way to be one;
  // an array, a Map, a Set, a string and a generator are ones too.
  iterableInterface(this: Mut<this>, t: Type): InterfaceType {
    const key = `iterable ${this.part(t)}`;
    let found = this.generators.get(key);
    if (found === undefined) {
      const shown = this.show(t);
      found = this.interfaceType(`Iterable<${shown}>`);
      const returns = this.generatorInterface(t);
      let ir = this.rec(found);
      ir.methods.push({ name: ITERATOR, params: [], returns });
      this.setRec(found, ir);
      this.generators.set(key, found);
      this.iterables.set(found, t);
    }
    return found;
  }

  // What an `Iterable<T>`, or a type parameter bounded by one, gives.
  iterableElement(t: Type): Type | undefined {
    const r = this.recOf(t);
    if (r?.kind === "param")
      return r.bound !== undefined ? this.iterableElement(r.bound) : undefined;
    return r?.kind === "interface"
      ? this.iterables.get(t as InterfaceType)
      : undefined;
  }

  // What `t` gives as an `Iterable<T>` without a method of its own: a generator's values, an array's
  // or a Set's members, a Map's `[key, value]` pairs, or a string's one-character strings.
  iteratedBy(this: Mut<this>, t: Type, keep = false): Type | undefined {
    const bounded = this.iterableElement(t);
    if (bounded !== undefined) return bounded;
    const kept = this.loweredAs(t, keep, true);
    const held = this.unbranded(kept);
    if (held === "string") return "string";
    const r = this.recOf(held);
    if (
      r?.kind === "pattern" ||
      (r?.kind === "literal" &&
        typeof r.value === "string" &&
        r.owner === undefined)
    )
      return "string";
    if (r?.kind === "generator")
      return r.async === true || r.throws !== undefined ? undefined : r.yields;
    if (r?.kind === "array" || r?.kind === "fixed") return r.element;
    if (r?.kind === "map" && r.dict !== true)
      return r.set ? r.key : this.tupleType([r.key, r.value]);
    return this.yieldsOf(held) ?? this.iterableElement(held);
  }

  // Whether an interface is a `Generator<T>`, an `AsyncGenerator<T>` or an `Iterable<T>`.
  generated(t: Type): boolean {
    return (
      this.generatorElement(t) !== undefined ||
      this.generatorElement(t, true) !== undefined ||
      this.iterableElement(t) !== undefined
    );
  }

  // What a `Generator<T>`, or with `async` an `AsyncGenerator<T>`, yields, when the interface is one.
  generatorElement(t: Type, async = false): Type | undefined {
    return this.kindOf(t) === "interface"
      ? (async ? this.asyncElements : this.elements).get(t as InterfaceType)
      : undefined;
  }

  functionType(
    this: Mut<this>,
    names: string[],
    params: Type[],
    returns: Type,
    throws?: Type,
    rest = false,
    construct = false,
  ): FunctionType {
    const err =
      throws === undefined || this.isNever(throws) ? undefined : throws;
    const from = this.signatureKey(
      names,
      params,
      returns,
      err,
      rest,
      construct,
    );
    const key = this.declaredKey("function", from, "", true);
    let rec: FunctionRecord =
      err !== undefined
        ? { kind: "function", names, params, returns, throws: err, fields: [] }
        : { kind: "function", names, params, returns, fields: [] };
    if (rest) rec.rest = true;
    if (construct) rec.construct = true;
    const waits = this.signsUnfinished(rec.params, returns);
    const t = this.made<FunctionType>(rec, key);
    if (waits) this.awaiting.push(t);
    return t;
  }

  // A signature as a key: how it is written, with its types as theirs.
  private signatureKey(
    this: Mut<this>,
    names: Ref<string[]>,
    params: Ref<Type[]>,
    returns: Type,
    throws: Type | undefined,
    rest: boolean,
    construct: boolean,
  ): string {
    return `${construct ? "new " : ""}(${this.written(names.join(","))}${rest ? "..." : ""}) ${params.map((p) => this.part(p)).join(",")} => ${this.part(returns)}${throws !== undefined ? ` throws ${this.part(throws)}` : ""}`;
  }

  // How a function's or a closure's type reads. Its parts are shown plainly even where what is
  // around it is being described.
  private showSignature(f: Ref<FunctionRecord | ClosureRecord>): string {
    const shown = f.shown;
    if (shown !== undefined) return shown;
    const own =
      f.kind === "function" && f.generic !== undefined
        ? `<${f.generic.names.join(", ")}>`
        : "";
    const throws = f.throws;
    return `${own}${f.construct === true ? "new " : ""}(${f.params.map((p, i) => `${f.rest === true && (i as usize) + 1 === f.params.length ? "..." : ""}${f.names[i as usize]}: ${this.show(p)}`).join(", ")}) => ${this.show(f.returns)}${throws !== undefined ? ` throws ${this.show(throws)}` : ""}`;
  }

  closureType(
    this: Mut<this>,
    names: string[],
    params: Type[],
    returns: Type,
    fields: Field[],
    once: string | undefined,
    concrete: boolean,
    throws?: Type,
    rest = false,
    construct = false,
  ): ClosureType {
    const err =
      throws === undefined || this.isNever(throws) ? undefined : throws;
    let captured: string[] = [];
    for (const f of fields)
      captured.push(`${this.written(f.name)}:${this.part(f.type)}`);
    const from = `${this.signatureKey(names, params, returns, err, rest, construct)} {${captured.join(",")}} ${this.written(once ?? "")} ${concrete}`;
    const key = this.declaredKey("closure", from, "", true);
    let rec: ClosureRecord =
      err !== undefined
        ? {
            kind: "closure",
            names,
            params,
            returns,
            throws: err,
            fields,
            once,
            concrete,
          }
        : { kind: "closure", names, params, returns, fields, once, concrete };
    if (rest) rec.rest = true;
    if (construct) rec.construct = true;
    const t = this.made<ClosureType>(rec, key);
    return t;
  }

  private genericValues = new Map<string, ClosureType>();

  // The one type of a generic function used as a value, by the function's name.
  genericFunctionType(
    this: Mut<this>,
    name: string,
    shown: string,
  ): ClosureType {
    let t = this.genericValues.get(name);
    if (t === undefined) {
      t = this.made<ClosureType>(
        {
          kind: "closure",
          names: [],
          shown,
          params: [],
          returns: "void",
          fields: [],
          concrete: true,
          generic: name,
        },
        `generic function ${name}`,
      );
      this.genericValues.set(name, t);
      this.functionLabels.set(t, `Function: ${name}`);
    }
    return t;
  }

  literalType(
    this: Mut<this>,
    value: string | bigint | boolean,
    owner?: LiteralRecord["owner"],
  ): LiteralType {
    const kind =
      typeof value === "string"
        ? "string"
        : typeof value === "bigint"
          ? "bigint"
          : "boolean";
    const key = `literal ${kind} ${literalText(value)}${owner !== undefined ? ` of ${owner.enum}.${owner.member} ${owner.id}` : ""}`;
    let t = this.literals.get(key);
    if (t === undefined) {
      t = this.made<LiteralType>(
        { kind: "literal", value, fields: [], owner },
        key,
      );
      this.literals.set(key, t);
    }
    return t;
  }

  // A literal standing for a comptime value that isn't a string, number or boolean, such as a
  // tag's strings: interned by `key`, and never equal to an ordinary literal.
  standInLiteral(this: Mut<this>, key: string): LiteralType {
    const at = `stand-in ${key}`;
    let t = this.literals.get(at);
    if (t === undefined) {
      t = this.made<LiteralType>(
        { kind: "literal", value: key, fields: [] },
        at,
      );
      this.literals.set(at, t);
    }
    return t;
  }

  // Members are flattened, deduplicated and kept in one order, so equal unions are one type,
  // and a literal whose base type is also a member adds nothing. A single member is itself.
  // An enum's union carries the enum's name, for messages.
  unionType(this: Mut<this>, parts: Type[], name?: string): Type {
    const poison = parts.find((p) => this.isPoison(p));
    if (poison !== undefined) return poison;
    // An `unknown` holds every other member already.
    const unknown = parts.find((p) => this.isUnknown(p));
    if (unknown !== undefined) return unknown;
    let flattened: Type[] = [];
    for (const p of parts) {
      const r = typeof p === "string" ? undefined : this.recRef(p);
      if (r !== undefined && r.kind === "union")
        for (const m of r.members) flattened.push(this.unboxed(m));
      else flattened.push(p === "void" ? "null" : this.unboxed(p));
    }
    const allNever = flattened.every((q) => q === "never");
    let flat: Type[] = flattened.filter((p) => p !== "never" || allNever);
    // Regexes of different patterns are one `RegExp`, as every regex is a pointer to a program.
    const isRegex = (p: Type) => this.kindOf(p) === "regex";
    if (new TypeSet<Type>(flat.filter((p) => isRegex(p))).size > 1)
      flat = flat.map((p): Type => (isRegex(p) ? ANY_REGEX : p));
    // Members of one value shape, like `{ a?: T }` and `{ a: T | null }`, are one member, spelled
    // as whichever sorts first.
    let seen = new Set<string>();
    const flatSet = new TypeSet<Type>(flat);
    const uniqueFlat = [...flatSet];
    let arrayCount: usize = 0;
    for (const u of uniqueFlat)
      if (typeof u !== "string" && this.kindOf(u) === "array") arrayCount++;
    const basePicked = uniqueFlat.filter((t) => {
      if (typeof t === "string") return true;
      const kind = this.kindOf(t);
      return (
        (kind !== "literal" || !flatSet.has(this.baseOf(t as LiteralType)!)) &&
        (kind !== "pattern" || !flatSet.has("string")) &&
        (kind !== "array" ||
          this.rec(t as ArrayType).element !== "never" ||
          arrayCount <= 1)
      );
    });
    // Collapse `T | (T & refinement)` (and arrays of them) to `T` only when every member of the
    // union subsumes into a single plain type, so wider unions like `i64 | Percent | string` keep
    // their refined member for explicit `as` casts.
    // A member that is neither a refined brand nor an array is never removed by `subsumedBy`, so
    // if at least two such members are present `collapsed.length` can never be 1.
    let subsumable = false;
    let fixedCount: usize = 0;
    for (const t of basePicked) {
      if (typeof t === "string") {
        fixedCount++;
        if (fixedCount >= 2) break;
        continue;
      }
      const r = this.recRef(t);
      if (
        (r.kind === "brand" && r.refine !== undefined) ||
        r.kind === "array"
      ) {
        subsumable = true;
      } else {
        fixedCount++;
        if (fixedCount >= 2) break;
      }
    }
    let picked = basePicked;
    if (subsumable && fixedCount < 2) {
      const collapsed = picked.filter((t) => {
        if (typeof t === "string") return true;
        const r = this.recRef(t);
        if (
          !(r.kind === "brand" && r.refine !== undefined) &&
          r.kind !== "array"
        )
          return true;
        return !picked.some((u) => u !== t && this.subsumedBy(t, u));
      });
      if (collapsed.length === 1) picked = collapsed;
    }
    // The order three or more members come to is kept by their ids as asked for: a narrowed
    // union of the tree's nodes is asked for again at every test of a node's kind.
    const asked =
      picked.length < 3 ? "" : picked.map((t) => `${idOf(t)}`).join(" ");
    let sorted = picked.length < 3 ? undefined : this.memberOrders.get(asked);
    if (sorted === undefined) {
      sorted = picked.toSorted((a, b) => this.keyOrder(a, b));
      if (picked.length >= 3) this.memberOrders.set(asked, [...sorted]);
    }
    let members: Type[] = [];
    for (const t of sorted) {
      const shape = this.shapeKey(t);
      if (seen.has(shape)) continue;
      seen.add(shape);
      members.push(t);
    }
    if (members.length === 0) return "never";
    if (members.length === 1) return members[0]!;
    const key = `union ${members.map((t) => this.part(t)).join("|")}`;
    let t = this.unions.get(key);
    if (t === undefined) {
      t = this.made<UnionType>(
        { kind: "union", members, fields: [], name },
        key,
        true,
      );
      this.unions.set(key, t);
      // One codegen makes holds each member as every other union does.
      if (this.boxing) {
        this.orderAsRead(t as UnionType);
        const recursive = this.holdsRecursive(t);
        let large: Type[] = [];
        for (const m of this.membersOf(t)) {
          const low = this.lower(m);
          if ((recursive && this.boxedLowered.has(low)) || this.keptWhole(m))
            large.push(m);
        }
        if (large.length > 0) this.boxIn(t as UnionType, large);
      }
    }
    return t;
  }

  // Narrows an already-canonicalized union to the subset of its members in `keep`, avoiding
  // re-flattening, re-sorting and shape deduplication when no brand or array could collapse.
  unionSubset(
    this: Mut<this>,
    union: UnionType,
    keep: Ref<TypeSet<Type>>,
  ): Type {
    const existing = this.recUnion(union).members.clone();
    let members: Type[] = [];
    let hasSubsumable = false;
    for (const m of existing) {
      if (!keep.has(m)) continue;
      members.push(m);
      if (!hasSubsumable && typeof m !== "string") {
        const k = this.kindOf(m);
        if (k === "brand" || k === "array") hasSubsumable = true;
      }
    }
    if (members.length === 0) return "never";
    if (members.length === 1) return members[0]!;
    if (hasSubsumable || this.boxing) return this.unionType(members);
    const key = `union ${members.map((t) => this.part(t)).join("|")}`;
    let t = this.unions.get(key);
    if (t === undefined) {
      t = this.made<UnionType>(
        { kind: "union", members, fields: [], name: undefined },
        key,
        true,
      );
      this.unions.set(key, t);
    }
    return t;
  }

  private unionHas(this: Mut<this>, union: UnionType, type: Type): boolean {
    const members = this.recUnion(union).members.clone();
    if (members.length <= 8) {
      for (const m of members) if (m === type) return true;
      return false;
    }
    const existing = this.unionMemberSets.getRef(union);
    if (existing !== undefined) return existing.has(type);
    const set = new TypeSet<Type>(members.slice());
    const found = set.has(type);
    this.unionMemberSets.set(union, set);
    return found;
  }
  // Whether a member of `union` other than `want` fits it, so what a cast reads out as a `want` may be
  // converted to one, and lives nowhere as one.
  othersFit(this: Mut<this>, union: Type, want: Type): boolean {
    const own = this.lower(this.unfold(want));
    return this.membersOf(this.unfold(union)).some((m) => {
      const inner = this.membersOf(this.unfold(m));
      if (inner.length > 0) return this.othersFit(m, want);
      const held = this.lower(this.unfold(m));
      return held !== own && !this.twinned(m, want) && this.fits(held, own);
    });
  }

  // The members of `union` a value of `type` can go into: the one it is, or else every one it
  // fits. The checker allows exactly one.
  membersFor(this: Mut<this>, type: Type, union: UnionType): Type[] {
    if (this.unionHas(union, type)) return [type];
    if (type === "void" && this.unionHas(union, "null")) return ["null"];
    const cacheable = this.unrunning === 0;
    const cacheKey = cacheable
      ? `${this.boxing ? "b" : "p"} ${idOf(type)} ${idOf(union)}`
      : "";
    if (cacheable) {
      const cached = this.membersForCache.get(cacheKey);
      if (cached !== undefined) return cached.slice();
    }
    const members = this.recUnion(union).members.slice();
    if (this.boxing) {
      const own = this.unboxed(type);
      const held = members.find((m) => this.unboxed(m) === own);
      if (held !== undefined) {
        if (cacheable) this.membersForCache.set(cacheKey, [held]);
        return [held];
      }
    }
    let fitting = members.filter((m) => this.fits(type, m));
    // In an instance, a member of the union a type parameter stands for goes in as that parameter.
    if (fitting.length === 0) {
      let taken: Type[] = [];
      fitting = members.filter((m) => {
        const stands = this.paramTarget(m);
        if (stands === m || this.kindOf(stands) !== "union") return false;
        const into = this.membersFor(type, stands as UnionType);
        taken.push(...into);
        return into.length > 0;
      });
      // Parameters that take it as the same member hold it alike, so any of them will do.
      if (fitting.length > 1 && taken.every((m) => m === taken[0]))
        fitting = fitting.slice(0, 1);
    }
    const whole = fitting.length > 0 ? this.unfold(type) : type;
    if (this.kindOf(whole) === "union") {
      if (this.goesApart(whole as UnionType, union, fitting.length > 1)) {
        if (cacheable) this.membersForCache.set(cacheKey, []);
        return [];
      }
    } else if (fitting.length > 1) {
      const exact = this.mostExact(type, fitting);
      if (exact !== undefined) {
        if (cacheable) this.membersForCache.set(cacheKey, [exact]);
        return [exact];
      }
    }
    // A JS value goes into the union's JS value, whichever declared shape each has.
    const js = (t: Type) => {
      if (typeof t === "string") return false;
      const r = this.recRef(t);
      return r.kind === "block" && r.which === "JsValue";
    };
    const result =
      fitting.length > 0 || !js(type) ? fitting : members.filter((m) => js(m));
    if (cacheable) this.membersForCache.set(cacheKey, result.slice());
    return result;
  }

  // Whether the members of `from` go into different members of `union`, so that which one a value
  // goes in as is told only by its tag. `unclear` is what one that could go into several says.
  private goesApart(
    this: Mut<this>,
    from: UnionType,
    union: UnionType,
    unclear: boolean,
  ): boolean {
    const r = this.recUnion(from);
    if (r.unknown === true) return false;
    let first: Type | undefined = undefined;
    let apart = false;
    for (const m of r.members.slice()) {
      const into = this.membersFor(m, union);
      if (into.length === 0) return true;
      if (into.length > 1) return unclear;
      if (first === undefined) first = into[0]!;
      else if (first !== into[0]!) apart = true;
    }
    return apart;
  }

  // Of several members a value of `type` fits, the one its type is, a recursive member being the type
  // it stands for. Failing that, the one object type keeping most of the value's fields, every one
  // that any of them keeps, and of those the one with fewest left to fill in with null.
  private mostExact(
    this: Mut<this>,
    type: Type,
    fitting: Ref<Type[]>,
  ): Type | undefined {
    const r = this.recOf(type);
    const own = this.unfold(
      r?.kind === "param" ? (r.concrete ?? r.bound ?? type) : type,
    );
    if (typeof own === "string" || this.kindOf(own) === "union")
      return undefined;
    // A member naming a union takes the value as the member of that union it goes in as.
    let parts: { part: Type; member: Type }[] = [];
    for (const m of fitting)
      for (const part of this.partsTaking(own, m))
        parts.push({ part, member: m });
    for (const p of parts) if (this.unfold(p.part) === own) return p.member;
    // Prefer a class member that `own` extends over a structural object type member.
    if (this.kindOf(own) === "class") {
      let base = this.recClass(own as ClassType).base;
      while (base !== undefined) {
        let hit: Type | undefined = undefined;
        let same = true;
        for (const p of parts) {
          if (this.unfold(p.part) !== base) continue;
          if (hit === undefined) hit = p.member;
          else if (hit !== p.member) same = false;
        }
        if (hit !== undefined) return same ? hit : undefined;
        base = this.recClass(base).base;
      }
    }
    let best: { part: Type; member: Type }[] = [];
    let most: usize = 0;
    let fewest: usize = 0;
    let all = new Set<string>();
    for (const p of parts) {
      const object = this.recOf(this.unfold(p.part));
      if (object?.kind !== "object") {
        best = parts.clone();
        break;
      }
      let kept: usize = 0;
      let filled: usize = 0;
      for (const f of object.fields) {
        if (this.field(own, f.name) === undefined) {
          filled += 1;
          continue;
        }
        kept += 1;
        all.add(f.name);
      }
      if (
        best.length > 0 &&
        (kept < most || (kept === most && filled > fewest))
      )
        continue;
      if (kept > most || filled < fewest) best = [];
      best.push(p.clone());
      most = kept;
      fewest = filled;
    }
    if (most < all.size) return undefined;
    // The same type written apart from the member, as one naming itself at another depth is.
    if (best.length > 1) best = best.filter((p) => this.fits(p.part, own));
    return best.length === 1 ? best[0]!.member : undefined;
  }

  // The types in `m` a value of `type` goes in as: `m`, or the members it fits of the union `m` names.
  private partsTaking(this: Mut<this>, type: Type, m: Type): Type[] {
    const whole = this.unfold(m);
    if (this.kindOf(whole) !== "union") return [m];
    let out: Type[] = [];
    for (const part of this.recUnion(whole as UnionType).members.slice())
      if (this.fits(type, part))
        for (const p of this.partsTaking(type, part)) out.push(p);
    return out;
  }

  // The one `unknown` type of this program.
  unknownType(this: Mut<this>): UnknownType {
    if (this.unknownId === undefined) {
      this.unknownId = this.made<UnknownType>(
        { kind: "unknown", name: "unknown", fields: [] },
        "unknown",
      );
    }
    return this.unknownId!;
  }

  // The sentinel type given to a binding whose type could not be determined after an error,
  // compatible with every later use so cascading errors are not emitted.
  poisonType(this: Mut<this>): UnknownType {
    if (this.poisonId === undefined) {
      this.poisonId = this.made<UnknownType>(
        { kind: "unknown", name: "unknown", fields: [], poison: true },
        "poison",
      );
    }
    return this.poisonId!;
  }

  isPoison(t: Type | undefined): boolean {
    return (
      t !== undefined && this.poisonId !== undefined && t === this.poisonId
    );
  }

  // Whether a place declared `t` read as `read` is read as a number it may hold as another kind, as
  // an `unknown` or a union of numbers may: what is read, and lent, is then a converted copy.
  readsNumber(
    this: Mut<this>,
    t: Type | undefined,
    read: Type | undefined,
  ): boolean {
    if (t === undefined || read === undefined || t === read) return false;
    if (this.isUnknown(t)) return isNumeric(read);
    const to = this.lower(read);
    if (!isNumeric(to)) return false;
    const from = this.lower(t);
    const r = this.recOf(from);
    const members = r?.kind === "union" ? r.members.slice() : [from];
    return members.some((m) => this.numberInto(m, to) !== undefined);
  }

  isUnknown(t: Type | undefined): boolean {
    if (t === undefined || typeof t === "string" || this.isPoison(t))
      return false;
    const r = this.recRef(t);
    return r.kind === "unknown" || (r.kind === "union" && r.unknown === true);
  }

  // Whether a value of `from` can be held by an `unknown`, noting the type it is held as. A type
  // parameter of a definition stands for nothing yet, and each instance checks its own argument.
  // A borrow, a function, a generator or a future can't be held, nor a value `console.log` can't
  // print, so that every unknown prints, nor a value holding an `unknown` in place, which would
  // make its layout hold itself.
  private storesUnknown(this: Mut<this>, from: Type): boolean {
    const r = this.recOf(from);
    if (r?.kind === "param")
      return (
        r.concrete === undefined ||
        r.within === true ||
        this.storesUnknown(r.concrete)
      );
    if (r?.kind === "union")
      return r.members.every((m) => this.storesUnknown(m));
    if (
      from === "void" ||
      r?.kind === "interface" ||
      r?.kind === "function" ||
      r?.kind === "closure" ||
      r?.kind === "generator" ||
      r?.kind === "future" ||
      r?.kind === "handle"
    )
      return false;
    if (
      this.holdsRef(from) ||
      this.holdsUnknownInPlace(from) ||
      this.uninspectable(from) !== undefined
    )
      return false;
    const held = this.lower(
      r?.kind === "literal"
        ? (r.owner?.of ?? this.baseOf(from as LiteralType))
        : r?.kind === "variant" && r.of !== undefined
          ? r.of
          : from,
    );
    const heldMembers: Type[] = this.isUnknown(held)
      ? []
      : this.kindOf(held) === "union"
        ? this.rec(held as UnionType).members
        : [held];
    // Once `unknown` is closed, what it holds is settled.
    if (this.kindOf(this.unknownId) === "unknown")
      for (const m of heldMembers)
        if (!this.holding.includes(m)) this.holding.push(m);
    return true;
  }

  private holdsUnknownInPlace(t: Type): boolean {
    if (this.isUnknown(t)) return true;
    const r = this.recOf(t);
    if (r === undefined) return false;
    if (r.kind === "union")
      return r.members.some((m) => this.holdsUnknownInPlace(m));
    if (r.kind === "fixed") return this.holdsUnknownInPlace(r.element);
    if (
      r.kind === "class" &&
      r.base !== undefined &&
      this.holdsUnknownInPlace(r.base)
    )
      return true;
    return (
      (r.kind === "object" || r.kind === "class" || r.kind === "variant") &&
      r.fields.some((f) => this.holdsUnknownInPlace(f.type))
    );
  }

  // Notes what `unknown`s hold from here on in `now`, giving back what was noted until here, so
  // that each body's check keeps its own.
  notesHeld(this: Mut<this>, now: Type[]): Type[] {
    const was = this.holding.splice(0);
    this.holding = now;
    return was;
  }

  // Once every body is checked, `unknown` becomes the union of every type the program stores in
  // one, and of `null`, which an optional or defaulted `unknown` parameter is given when left out.
  closeUnknown(this: Mut<this>, held: Type[]): void {
    if (this.unknownId === undefined) return;
    const id = this.unknownId as usize;
    const all = this.unionType([...held, "null"]);
    const members =
      this.kindOf(all) === "union" ? this.rec(all as UnionType).members : [all];
    this.arena[id - FIRST_ID] = {
      kind: "union",
      members,
      fields: [],
      name: "unknown",
      unknown: true,
    };
    this.recordsChanged();
  }

  // Has `unknown` be as it was while bodies were checked, for some to be checked again.
  openUnknown(this: Mut<this>): void {
    if (this.unknownId !== undefined)
      this.setRec(this.unknownId!, {
        kind: "unknown",
        name: "unknown",
        fields: [],
      });
  }

  // What an `unknown` holds, by its members' keys.
  unknownHolds(): string {
    const id = this.unknownId;
    if (id === undefined) return "";
    const r = this.recRef(id);
    if (r.kind !== "union") return "";
    return r.members.map((m) => this.keyId(this.unboxed(m))).join(" ");
  }

  // The string, number or boolean a literal or a template literal type's string is, or the type itself.
  plainOf(this: Ref<this>, t: Type): Type {
    const kind = this.kindOf(t);
    if (kind === "pattern") return "string";
    return kind === "literal" ? this.baseOf(t as LiteralType) : t;
  }

  // The kind of number of `to` a number held as `from` is converted to where a type predicate said
  // it is one, or undefined where `to` takes it as it is or has none.
  numberInto(this: Mut<this>, from: Type, to: Type): Type | undefined {
    const plain = this.plainOf(from);
    if (!isNumeric(plain)) return undefined;
    const r = this.recOf(to);
    const members = r?.kind === "union" ? r.members.slice() : [to];
    if (members.some((m) => m === plain || this.fits(from, m)))
      return undefined;
    const kinds = members.filter((m) => isNumeric(m));
    if (kinds.includes("f64")) return "f64";
    // Of several, the one with the most of its numbers: the widest that is an integer as it is.
    const alike = kinds.filter((m) => isInteger(m) === isInteger(plain));
    let into: Type | undefined = undefined;
    for (const m of alike.length > 0 ? alike : kinds)
      if (into === undefined || reach(m) > reach(into)) into = m;
    return into;
  }

  // Whether an `unknown` holding a `member` gives it where a `to` is read, after narrowing: as
  // itself, as a class it extends, or, for a number, as JavaScript's `number`, an f64. An enum's
  // member or a template literal type's string is what it is written with.
  unknownGives(this: Mut<this>, member: Type, to: Type): boolean {
    if (
      member === to ||
      this.isSubclass(member, to) ||
      (to === "f64" && isNumeric(member))
    )
      return true;
    const r = this.recOf(to);
    if (
      r?.kind === "union" &&
      r.members.some((m) => this.unknownGives(member, m))
    )
      return true;
    const plain = this.plainOf(member);
    return plain !== member && this.unknownGives(plain, to);
  }

  private unknownId?: UnknownType;
  private poisonId?: UnknownType;
  private holding: Type[] = [];

  typeParameter(
    this: Mut<this>,
    name: string,
    bound: Bound | undefined,
    within?: Type,
  ): ParamType {
    const from = `${this.written(name)} ${bound !== undefined ? this.part(bound) : ""} ${within !== undefined ? this.part(within) : ""}`;
    const key = this.declaredKey("param", from, "", true);
    const rec: ParamRecord =
      within === undefined
        ? { kind: "param", name, bound, fields: [] }
        : {
            kind: "param",
            name,
            bound,
            fields: [],
            concrete: within,
            within: true,
          };
    const t = this.made<ParamType>(rec, key);
    return t;
  }

  refType(this: Mut<this>, to: Type, mutable: boolean, life?: string): RefType {
    const key = `${mutable ? "mut" : "ref"} ${this.part(to)}${life !== undefined ? ` ${life}` : ""}`;
    let t = this.refs.get(key);
    if (t === undefined) {
      t = this.made<RefType>(
        { kind: "ref", to, mutable, fields: [], life },
        key,
        true,
      );
      this.refs.set(key, t);
    }
    return t;
  }

  private refs = new Map<string, RefType>();

  // The pointer a union's large member is laid out as, one per type pointed to.
  boxOf(this: Mut<this>, of: Exclude<Type, string>): RecursiveType {
    let t = this.boxes.get(of);
    if (t === undefined) {
      t = this.made<RecursiveType>(
        { kind: "recursive", name: "", args: [], of, fields: [], boxed: true },
        `box ${this.part(of)}`,
        true,
      );
      this.boxes.set(of, t);
    }
    return t;
  }

  private boxes = new TypeMap<Exclude<Type, string>, RecursiveType>();
  // Each type `boxIn` has made a pointer, lowered.
  private boxedLowered = new TypeSet<Type>();

  // What a union's member is: what a pointer codegen lays a large one out as points to, or itself.
  unboxed(m: Type): Type {
    if (typeof m === "string") return m;
    const r = this.recRef(m);
    return r.kind === "recursive" && r.boxed === true ? r.of : m;
  }

  // Whether unions hold their large members as `boxOf` gives them, as they do while codegen runs.
  boxing = false;

  // Has a union hold its members in the order the union it is read as does: what it lowers to, each
  // member that holds itself opened. Two types that lower to one are laid out alike, so a value of
  // either is read as the other, tag and all, and so is a value whose member is a pointer whether
  // the type is written with that member's name or with what it stands for. But members are sorted
  // by how they are written, which lowering and opening change. `unboxIn` puts them back, for the
  // next check of a program kept between builds.
  orderAsRead(this: Mut<this>, t: UnionType): void {
    const low = this.lower(t);
    if (this.kindOf(low) !== "union") {
      this.collapsed.add(t);
      return;
    }
    let r = this.rec(t);
    if (r.unknown === true) return;
    const opened = this.unfolded(low);
    const read = this.lower(opened);
    const members = this.readOrder(r.members, read);
    if (members === undefined && low === t) return;
    this.reordered.set(t, r.members.slice());
    const lowered = r.members.map((m) => this.lower(this.unboxed(m)));
    r.members =
      members ??
      this.recUnion(low as UnionType).members.map((m): Type => {
        const at = lowered.indexOf(this.unboxed(m));
        return at < 0 ? this.unboxed(m) : r.members[at as usize]!;
      });
    this.setRec(t, r);
  }

  // `members` in the order `read`, the union they are read as, holds them. One of them opening into
  // several makes a union of another shape, which gives undefined.
  private readOrder(
    this: Mut<this>,
    members: Ref<Type[]>,
    read: Type,
  ): Type[] | undefined {
    if (this.kindOf(read) !== "union") return undefined;
    const order = this.recUnion(read as UnionType).members.slice();
    if (order.length !== members.length) return undefined;
    const opened = members.map((m) => this.asRead(m));
    let out: Type[] = [];
    for (const m of order) {
      const at = opened.indexOf(this.asRead(m));
      if (at < 0) return undefined;
      out.push(members[at as usize]!);
    }
    return out;
  }

  // What a union's member is read as: what it lowers to, opened where it holds itself.
  private asRead(this: Mut<this>, m: Type): Type {
    const low = this.lower(this.unboxed(m));
    return this.lower(this.unfold(low));
  }

  // The unions codegen holds as something else, as `A | B`, two brands of one base, is held as that
  // base. A value of one has no tag, so laying one out as written is a fault in the compiler.
  collapsed = new TypeSet<UnionType>();
  // The members, as written, of each union `orderAsRead` changed.
  private reordered = new TypeMap<UnionType, Type[]>();

  // Has a union hold the members `large` as pointers to them.
  boxIn(this: Mut<this>, t: UnionType, large: Ref<Type[]>): void {
    let r = this.rec(t);
    let members: Type[] = [];
    for (const m of r.members) {
      if (
        typeof m === "string" ||
        !large.includes(m) ||
        this.unboxed(m) !== m
      ) {
        members.push(m);
        continue;
      }
      const low = this.lower(m);
      this.boxedLowered.add(low);
      members.push(this.boxOf(m));
    }
    r.members = members;
    this.setRec(t, r);
  }

  // Has a union hold its members as they are written again.
  unboxIn(this: Mut<this>, t: UnionType): void {
    const written = this.reordered.get(t);
    if (
      written === undefined &&
      !this.recUnion(t).members.some((m) => this.unboxed(m) !== m)
    )
      return;
    let r = this.rec(t);
    // One made while codegen ran may have been written with members already behind pointers.
    r.members = (written ?? r.members).map((m) => this.unboxed(m));
    this.setRec(t, r);
    this.reordered.delete(t);
  }

  // Whether two recursive types point at blocks holding the same type, so either's pointer is the
  // other's: a member codegen keeps behind a pointer, and one whose own name makes it one.
  sameBlock(this: Mut<this>, a: Type, b: Type): boolean {
    if (a === b) return true;
    const x = this.recOf(a);
    const y = this.recOf(b);
    return (
      x?.kind === "recursive" &&
      y?.kind === "recursive" &&
      (((x.boxed === true || y.boxed === true) &&
        this.lower(x.of) === this.lower(y.of)) ||
        this.twinned(a, b))
    );
  }

  // Whether two recursive types differ only in their names, as `type A = { v: i64; up: A | null }`
  // and a `B` written alike do: their blocks are laid out, copied and dropped alike, so either's
  // value is the other's as it is.
  twinned(this: Mut<this>, a: Type, b: Type): boolean {
    if (typeof a === "string" || typeof b === "string" || a === b) return false;
    if (this.kindOf(a) !== "recursive" || this.kindOf(b) !== "recursive")
      return false;
    if (!this.alikeOutside(a, b)) return false;
    return this.pairKnown(
      0,
      a,
      b,
      (self) =>
        self.alikeTwins(a, b, new Set<string>()) &&
        self.meetsAgain(a, b, false, new Map<string, boolean>()),
    );
  }

  // Whether two recursive types hold as many members or fields, as all alike do.
  private alikeOutside(
    a: Exclude<Type, string>,
    b: Exclude<Type, string>,
  ): boolean {
    const x = this.recRef(a);
    const y = this.recRef(b);
    if (x.kind !== "recursive" || y.kind !== "recursive") return false;
    const within = this.recOf(x.of);
    const other = this.recOf(y.of);
    if (within?.kind === "union" && other?.kind === "union")
      return within.members.length === other.members.length;
    if (within?.kind === "object" && other?.kind === "object")
      return within.fields.length === other.fields.length;
    return true;
  }

  // Whether converting a `from` to a `to` comes back to a pair of types it is converting, neither
  // of them the other's as it is. Written out in place that conversion would never end, so it is a
  // function of its own, which gives a copy made of new blocks.
  rebuilds(this: Mut<this>, from: Type, to: Type): boolean {
    if (typeof from === "string" || typeof to === "string") return false;
    if (from === to || this.takesWhole(from, to)) return false;
    // A type parameter is converted as what it stands for.
    const [a, b] = [this.lower(from), this.lower(to)];
    if (typeof a === "string" || typeof b === "string" || a === b) return false;
    return this.pairKnown(
      1,
      a,
      b,
      (self) =>
        self.holdsRecursive(a) &&
        self.holdsRecursive(b) &&
        self.meetsAgain(a, b, true, new Map<string, boolean>()),
    );
  }

  // Whether reading a place that holds a `from` as a `to` copies it into new blocks, as reading
  // `{ v: 1, next: null }` as a type parameter's recursive bound does. The place keeps its own
  // value, so the copy is dropped once it is used. What can't be copied is left out.
  remakes(this: Mut<this>, from: Type, to: Type): boolean {
    if (this.rebuilds(from, to)) return true;
    return (
      this.makesBlocks(from, to) &&
      !this.holdsMoveOnly(from) &&
      !this.holdsMoveOnly(to)
    );
  }

  // Whether reading a `from` as a `to` puts any of it in new blocks, whether or not it can be
  // copied into them: only those of a type `written` as recursive, or codegen's own as well.
  makesBlocks(this: Mut<this>, from: Type, to: Type, written = true): boolean {
    if (typeof from === "string" || typeof to === "string") return false;
    if (from === to) return false;
    if (this.rebuilds(from, to)) return true;
    if (this.kindOf(from) === "ref" || this.takesWhole(from, to)) return false;
    if (!this.holdsRecursive(to)) return false;
    const [a, b] = [this.lower(from), this.lower(to)];
    if (typeof a === "string" || typeof b === "string" || a === b) return false;
    // A union's own member is only read out of it.
    if (this.takesWhole(b, a)) return false;
    return this.pairKnown(written ? 2 : 3, a, b, (self) =>
      self.allocatesBlock(a, b, new Set<string>(), written),
    );
  }

  // Whether converting a value of `from` to `to` allocates any recursive type block, at the
  // top level or inside nested object/class/union conversions, or with `written`, one for a type the
  // program writes as recursive.
  allocatesBlock(
    this: Mut<this>,
    from: Type,
    to: Type,
    seen: Mut<Set<string>>,
    written = false,
  ): boolean {
    const lowFrom = this.lower(from);
    const lowTo = this.lower(to);
    if (from === to || lowFrom === lowTo || this.sameBlock(from, to))
      return false;
    const key = `${idOf(from)},${idOf(to)}`;
    if (seen.has(key)) return false;
    seen.add(key);
    const pointed = this.recOf(from);
    const refFrom = pointed?.kind === "ref" ? pointed.to : from;
    if (refFrom !== from)
      return this.allocatesBlock(refFrom, to, seen, written);
    if (this.kindOf(from) === "union") {
      const ur = this.rec(from as UnionType);
      const members = ur.members.slice();
      const isUnknown = ur.unknown === true;
      for (const m of members) {
        // One `to` can't hold isn't there when narrowing reads the union as that.
        const whole = this.unfold(m);
        if (!isUnknown && !this.fits(whole, to)) continue;
        if (this.allocatesBlock(m, to, seen, written)) return true;
        if (
          isUnknown &&
          isNumeric(m) &&
          m !== "f64" &&
          this.allocatesBlock("f64", to, seen, written)
        )
          return true;
      }
      return false;
    }
    if (this.kindOf(to) === "union") {
      const into = this.membersFor(from, to as UnionType);
      if (into.length > 0) {
        for (const t of into) {
          if (this.allocatesBlock(from, t, seen, written)) return true;
        }
        return false;
      }
      if (this.kindOf(from) === "recursive")
        return this.allocatesBlock(this.unfold(from), to, seen, written);
      return false;
    }
    if (this.kindOf(from) === "recursive")
      return this.allocatesBlock(this.unfold(from), to, seen, written);
    if (this.kindOf(to) === "recursive") {
      const held = this.unboxed(to);
      if (!written || held === to) return true;
      return this.allocatesBlock(from, held, seen, written);
    }
    const fk = this.kindOf(from);
    const tk = this.kindOf(to);
    if (
      ((fk === "object" || fk === "class") &&
        (tk === "object" || tk === "class")) ||
      (fk === "variant" && tk === "variant")
    ) {
      const tr = this.rec(to as ObjectType | ClassType | VariantType);
      const base = tr.kind === "class" ? tr.base : undefined;
      let fields: [string, Type][] = [];
      for (const f of tr.fields) fields.push([f.name, f.type]);
      if (base !== undefined && this.allocatesBlock(from, base, seen, written))
        return true;
      for (let i: usize = 0; i < fields.length; i++) {
        const name = fields[i]![0];
        const ftype = fields[i]![1];
        const given = this.field(from as ObjectType | ClassType, name);
        const givenType = given !== undefined ? given.type : "null";
        if (this.allocatesBlock(givenType, ftype, seen, written)) return true;
      }
    }
    return false;
  }

  // Whether a union holds each member of a type as it is, as most conversions find.
  takesWhole(from: Exclude<Type, string>, to: Exclude<Type, string>): boolean {
    const y = this.recRef(to);
    if (y.kind !== "union") return false;
    if (y.members.includes(from)) return true;
    const x = this.recRef(from);
    return x.kind === "union" && x.members.every((m) => y.members.includes(m));
  }

  private pairKnown(
    this: Mut<this>,
    question: usize,
    a: Exclude<Type, string>,
    b: Exclude<Type, string>,
    find: (self: Mut<Typing>) => boolean,
  ): boolean {
    // Two type ids of 31 bits each, and which question is asked of them.
    const key = (a as usize) * 8589934592 + (b as usize) * 4 + question;
    const known = this.pairsKnown.get(key);
    if (known !== undefined) return known;
    const found = find(this);
    this.pairsKnown.set(key, found);
    return found;
  }

  private pairsKnown = new Map<usize, boolean>();

  // A pair met again inside itself is taken as alike.
  private alikeTwins(
    this: Mut<this>,
    a: Type,
    b: Type,
    met: Mut<Set<string>>,
  ): boolean {
    if (a === b || this.lower(a) === this.lower(b)) return true;
    const x = this.recOf(a);
    const y = this.recOf(b);
    const pair = `${this.keyId(a)} ${this.keyId(b)}`;
    if (met.has(pair)) return true;
    met.add(pair);
    if (x?.kind === "recursive" && y?.kind === "recursive")
      return this.alikeTwins(x.of, y.of, met);
    if (x?.kind === "union" && y?.kind === "union") {
      if (x.unknown === true || y.unknown === true) return false;
      if (x.members.length !== y.members.length) return false;
      for (let i: usize = 0; i < x.members.length; i++)
        if (!this.alikeTwins(x.members[i]!, y.members[i]!, met)) return false;
      return true;
    }
    if (x?.kind !== "object" || y?.kind !== "object") return false;
    if (x.tuple !== y.tuple || x.fields.length !== y.fields.length)
      return false;
    for (let i: usize = 0; i < x.fields.length; i++) {
      if (x.fields[i]!.name !== y.fields[i]!.name) return false;
      if (!this.alikeTwins(x.fields[i]!.type, y.fields[i]!.type, met))
        return false;
    }
    return true;
  }

  // Follows a conversion as codegen writes it out. `met` holds each pair with a recursive type on
  // either side: true while it is being followed, false once it was found to end.
  private meetsAgain(
    this: Mut<this>,
    from: Type,
    to: Type,
    twins: boolean,
    met: Mut<Map<string, boolean>>,
  ): boolean {
    if (typeof from === "string" || typeof to === "string") return false;
    if (from === to || this.lower(from) === this.lower(to)) return false;
    if (twins && this.sameBlock(from, to)) return false;
    const [fk, tk] = [this.kindOf(from), this.kindOf(to)];
    if (fk === "recursive" || tk === "recursive") {
      const pair = `${this.keyId(from)} ${this.keyId(to)}`;
      const known = met.get(pair);
      if (known !== undefined) return known;
      met.set(pair, true);
      const again = this.partMeetsAgain(from, to, twins, met);
      met.set(pair, again);
      return again;
    }
    return this.partMeetsAgain(from, to, twins, met);
  }

  private partMeetsAgain(
    this: Mut<this>,
    from: Type,
    to: Type,
    twins: boolean,
    met: Mut<Map<string, boolean>>,
  ): boolean {
    const x = this.recOf(from);
    const y = this.recOf(to);
    if (x === undefined || y === undefined) return false;
    if (x.kind === "union") {
      if (x.unknown === true) return false;
      for (const m of x.members)
        if (m !== to && this.fits(m, to) && this.meetsAgain(m, to, twins, met))
          return true;
      return false;
    }
    if (y.kind === "union") {
      if (y.unknown === true) return false;
      const into = this.membersFor(from, to as UnionType);
      if (into.length > 0)
        return (
          !into.includes(from) &&
          into.some((t) => this.meetsAgain(from, t, twins, met))
        );
      return x.kind === "recursive" && this.meetsAgain(x.of, to, twins, met);
    }
    if (x.kind === "recursive") return this.meetsAgain(x.of, to, twins, met);
    if (y.kind === "recursive") return this.meetsAgain(from, y.of, twins, met);
    const variants = x.kind === "variant" && y.kind === "variant";
    if (
      !variants &&
      (y.kind !== "object" || (x.kind !== "object" && x.kind !== "class"))
    )
      return false;
    for (const f of y.fields) {
      const given = this.field(from as ObjectType | ClassType, f.name);
      if (
        given !== undefined &&
        this.meetsAgain(given.type, f.type, twins, met)
      )
        return true;
    }
    return false;
  }

  fixedType(
    this: Mut<this>,
    element: Type,
    size: usize,
    simd = false,
    readonly?: true,
  ): FixedType {
    const key = `${readonly === true ? "readonly " : ""}${simd ? "simd" : "fixed"} ${size} ${this.part(element)}`;
    let t = this.fixeds.get(key);
    if (t === undefined) {
      let rec: FixedRecord = simd
        ? { kind: "fixed", element, size, fields: [], simd: true }
        : { kind: "fixed", element, size, fields: [] };
      if (readonly === true) rec.readonly = true;
      t = this.made<FixedType>(rec, key, true);
      this.fixeds.set(key, t);
    }
    return t;
  }
  private fixeds = new Map<string, FixedType>();

  // A SIMD vector's or mask's lane type and count, or undefined for any other type.
  simd(t: Type | undefined): { element: Type; size: usize } | undefined {
    if (t === undefined || typeof t === "string") return undefined;
    const r = this.rec(t);
    return r.kind === "fixed" && r.simd === true
      ? { element: r.element, size: r.size }
      : undefined;
  }

  arrayType(
    this: Mut<this>,
    element: Type,
    typed?: TypedName,
    readonly?: true,
  ): ArrayType {
    // An element's key nests the keys of everything inside it, so building and hashing it on every
    // call is what made this slow natively; a plain array is found by its element's id instead.
    if (typed === undefined && readonly !== true) {
      const known = this.plainArrays.get(element);
      if (known !== undefined) return known;
    }
    const key = `${readonly === true ? "readonly " : ""}[${this.part(element)}]${typed !== undefined ? typed : ""}`;
    let t = this.arrays.get(key);
    if (t === undefined) {
      let rec: ArrayRecord =
        typed !== undefined
          ? { kind: "array", element, fields: [], typed }
          : { kind: "array", element, fields: [] };
      if (readonly === true) rec.readonly = true;
      t = this.made<ArrayType>(rec, key, true);
      this.arrays.set(key, t);
    }
    if (typed === undefined && readonly !== true)
      this.plainArrays.set(element, t);
    return t;
  }

  private arrays = new Map<string, ArrayType>();
  private plainArrays = new TypeMap<Type, ArrayType>();

  typedArray(this: Mut<this>, name: TypedName): ArrayType {
    return this.arrayType(typedElement(name), name);
  }

  // The name of the typed array a type is, if it is one.
  typedName(this: Mut<this>, t: Type): TypedName | undefined {
    const r = this.recOf(t);
    return r?.kind === "array" ? r.typed : undefined;
  }

  // Sets the type a recursive type stands for. An array is on the heap already, so where the
  // type reaches itself through one, that array holds the type itself rather than a block, and is
  // the array `Tree[]` means wherever it is written. The type then holds itself, a loop the walks
  // over types stop at by the recursive type kept for it.
  private inlineBack(
    this: Mut<this>,
    t: Type,
    back: RecursiveType,
    of: Type,
  ): Type {
    if (t === back) return of;
    if (typeof t === "string" || t === of || this.ties.has(t)) return t;
    const r = this.rec(t);
    if (r.kind === "union") {
      // Flattening a UnionType `of` into an outer union erases `of` from `this.ties`.
      if (this.kindOf(of) === "union") return t;
      let changed = false;
      const members = r.members.map((m) => {
        const next = this.inlineBack(m, back, of);
        if (next !== m) changed = true;
        return next;
      });
      return changed ? this.unionType(members) : t;
    }
    if (r.kind === "object" && r.tuple === true) {
      let changed = false;
      const elements = this.elementsOf(t as ObjectType).map((u) => {
        const next = this.inlineBack(u, back, of);
        if (next !== u) changed = true;
        return next;
      });
      const rest =
        r.rest === undefined ? undefined : this.inlineBack(r.rest, back, of);
      if (rest !== r.rest) changed = true;
      const tail = this.tailOf(t as ObjectType).map((u) => {
        const next = this.inlineBack(u, back, of);
        if (next !== u) changed = true;
        return next;
      });
      return changed ? this.retuple(t as ObjectType, elements, rest, tail) : t;
    }
    return t;
  }

  standsFor(this: Mut<this>, back: RecursiveType, of: Type) {
    let br = this.rec(back);
    br.of = of;
    this.setRec(back, br);
    this.settleSignatures(back, of);
    // A Map that leads back holds the type inline too, as an array does, so a Map written with
    // the type is the one the type holds.
    const r = this.recOf(of);
    let tied = false;
    if (typeof of !== "string" && r?.kind !== "map") {
      let seenMaps = new TypeSet<MapType>();
      for (const map of [...this.maps.values()]) {
        if (seenMaps.has(map)) continue;
        seenMaps.add(map);
        let m = this.rec(map);
        const next = this.inlineBack(m.value, back, of);
        if (next === m.value) continue;
        const mapKey = `${m.readonly === true ? "readonly " : ""}${m.set ? "Set" : m.dict === true ? "Dict" : "Map"}<${this.part(m.key)},${this.part(next)}>`;
        m.value = next;
        this.setRec(map, m);
        this.maps.set(mapKey, map);
        tied = true;
      }
    }
    // An Rc, a Weak or a shared value already points at a block, so one that leads back holds the
    // type inline too, and is the one written with the type.
    if (typeof of !== "string") {
      for (const which of ["shared", "Rc", "Weak"] as const) {
        const held = this.shareds.get(`${which} ${this.part(back)}`);
        if (held === undefined) continue;
        let hr = this.rec(held);
        hr.of = of;
        this.setRec(held, hr);
        this.shareds.set(`${which} ${this.part(of)}`, held);
        tied = true;
      }
    }
    // A type that is itself an array, as `type T = T[]`, has no other part to hold, so its
    // elements stay blocks.
    if (typeof of !== "string" && r?.kind !== "array") {
      let seenArrays = new TypeSet<ArrayType>();
      for (const array of [...this.arrays.values()]) {
        if (seenArrays.has(array)) continue;
        seenArrays.add(array);
        let ar = this.rec(array);
        const next = this.inlineBack(ar.element, back, of);
        if (next === ar.element) continue;
        const arrayKey = `${ar.readonly === true ? "readonly " : ""}[${this.part(next)}]${ar.typed !== undefined ? ar.typed : ""}`;
        ar.element = next;
        this.setRec(array, ar);
        this.arrays.set(arrayKey, array);
        tied = true;
      }
    }
    if (!tied || typeof of === "string") return;
    this.ties.set(of, back);
    // Its members stay as they are too, so one narrowed to is still a member of it.
    if (r?.kind === "union")
      for (const m of r.members)
        if (typeof m !== "string" && this.kindOf(m) === "object")
          this.members.set(m, back);
  }

  // The function types and stored callables taking or giving a type still being made.
  private awaiting: (FunctionType | InterfaceType)[] = [];

  private signsUnfinished(params: Ref<Type[]>, returns: Type): boolean {
    return [...params, returns].some((t) => {
      const r = this.recOf(t);
      const p = r?.kind === "ref" ? this.recOf(r.to) : r;
      return p?.kind === "recursive" && p.of === "never";
    });
  }

  // A signature is no part of the value holding it, so one made with the pointer takes and gives
  // the type itself, as one written outside it does.
  private settleSignatures(
    this: Mut<this>,
    back: RecursiveType,
    of: Type,
  ): void {
    let settled = false;
    const waiting = this.awaiting.splice(0);
    for (const t of waiting) {
      let r = this.rec(t);
      if (r.kind === "function") {
        let f = r;
        let params: Type[] = [];
        for (const p of f.params) params.push(this.finished(p, back, of));
        const returns = this.finished(f.returns, back, of);
        if (
          returns !== f.returns ||
          params.some((p, i) => p !== f.params[i as usize]!)
        )
          settled = true;
        if (this.signsUnfinished(params, returns)) this.awaiting.push(t);
        f.params = params;
        f.returns = returns;
        this.setRec(t, f);
      } else {
        const fn = this.rec(this.callableOf.get(t as InterfaceType)!);
        r.methods = r.methods.map((m): Method => ({
          ...m,
          params: fn.params.slice(),
          returns: fn.returns,
        }));
        this.setRec(t, r);
        const key = this.callableKey(fn, fn.params, fn.returns, fn.throws);
        if (!this.callables.has(key))
          this.callables.set(key, t as InterfaceType);
        if (this.signsUnfinished(fn.params, fn.returns)) this.awaiting.push(t);
      }
    }
    if (settled && typeof of !== "string") this.ties.set(of, back);
  }

  private finished(
    this: Mut<this>,
    t: Type,
    back: RecursiveType,
    of: Type,
  ): Type {
    if (t === back) return of;
    const r = this.recOf(t);
    return r?.kind === "ref" && r.to === back
      ? this.refType(of, r.mutable, r.life)
      : t;
  }

  // The type holding itself that each member of its union belongs to.
  private members = new TypeMap<Exclude<Type, string>, RecursiveType>();

  private ties = new TypeMap<Exclude<Type, string>, RecursiveType>();

  // The recursive type a type holding itself through an array was made with.
  tiedBy(t: Type): RecursiveType | undefined {
    return typeof t === "string" ? undefined : this.ties.get(t);
  }

  mapType(
    this: Mut<this>,
    key: Type,
    value: Type,
    set = false,
    dict?: true,
    readonly?: true,
  ): MapType {
    const id = `${readonly === true ? "readonly " : ""}${set ? "Set" : dict === true ? "Dict" : "Map"}<${this.part(key)},${this.part(value)}>`;
    let t = this.maps.get(id);
    if (t === undefined) {
      let rec: MapRecord =
        dict !== undefined
          ? { kind: "map", key, value, set, dict, fields: [] }
          : { kind: "map", key, value, set, fields: [] };
      if (readonly === true) rec.readonly = true;
      t = this.made<MapType>(rec, id, true);
      this.maps.set(id, t);
    }
    return t;
  }

  private maps = new Map<string, MapType>();

  // The variant `member` of an enum declaration (by its unique id) with these type arguments,
  // `position` its place among the enum's members.
  variantType(
    this: Mut<this>,
    enumName: string,
    id: usize,
    member: string,
    args: Type[],
    payload: Type[],
    position: usize,
  ): VariantType {
    const key = `variant ${id} ${member} <${args.map((t) => this.part(t)).join(",")}>`;
    let t = this.variants.get(key);
    if (t === undefined) {
      const shown =
        args.length > 0
          ? `${enumName}<${args.map((t) => this.show(t)).join(", ")}>`
          : enumName;
      // A short key of its own, so an enum nested in itself doesn't double its key each level. It
      // starts with the member's place, its digit count first, so an enum's union keeps its members
      // in the order they are written.
      const place = `${position}`;
      const from = `variant ${id} ${this.written(member)} <${args.map((t) => this.part(t)).join(",")}>`;
      const short = this.declaredKey(
        "variant",
        from,
        `${id} ${place.length}${place}`,
        true,
      );
      t = this.made<VariantType>(
        {
          kind: "variant",
          name: `${shown}.${member}`,
          member,
          enum: enumName,
          fields: payload.map((type, i): Field => ({ name: String(i), type })),
          args,
        },
        short,
      );
      this.variants.set(key, t);
      this.variantIds.set(t, id);
    }
    return t;
  }

  private variants = new Map<string, VariantType>();
  private variantIds = new TypeMap<VariantType, usize>();
  private hashedEnums = new Set<usize>();

  // Marks the enum declared with `id` as deriving Hash, which makes its values keys.
  hashEnum(this: Mut<this>, id: usize): void {
    this.hashedEnums.add(id);
  }

  // Whether two variants are one of an enum's, made with a type holding itself and with the pointer
  // standing for it inside that type.
  private sameVariant(
    this: Mut<this>,
    a: VariantType,
    b: VariantType,
  ): boolean {
    const x = this.rec(a);
    const y = this.rec(b);
    return (
      x.member === y.member &&
      // Lending one makes a copy, whose changes to a Cell the original would never see.
      !this.changesApart(a) &&
      this.variantIds.get(a) === this.variantIds.get(b) &&
      x.args.length === y.args.length &&
      x.args.every(
        (t, i) =>
          this.lower(this.unfold(t)) ===
          this.lower(this.unfold(y.args[i as usize]!)),
      ) &&
      x.fields.every((f, i) => this.fits(f.type, y.fields[i as usize]!.type))
    );
  }

  // Whether a variant's enum derives Hash.
  hashed(t: VariantType): boolean {
    const id = this.variantIds.get(t);
    return id !== undefined && this.hashedEnums.has(id);
  }

  // Whether a value of `t` holds a reference anywhere, which only lifetimes could keep valid. A
  // class met again inside itself adds nothing; one that contains itself is refused elsewhere.
  // Kept by id, and forgotten whenever a record changes or an interface is found to borrow.
  private refCache = new Answers();

  holdsRef(this: Ref<this>, t: Type): boolean {
    if (typeof t === "string") return false;
    return this.refCache.of(t, () => {
      let seen = new TypeSet<Type>();
      return this.holdsRefIn(t, seen);
    });
  }

  private holdsRefIn(t: Type, seen: Mut<TypeSet<Type>>): boolean {
    if (typeof t === "string" || seen.has(t)) return false;
    seen.add(t);
    const r = this.recRef(t);
    if (r.kind === "ref" || (r.kind === "dyn" && this.borrowing.has(r.of)))
      return true;
    // A type parameter holds references when what it stands for, or its bound, does.
    if (r.kind === "param")
      return r.concrete !== undefined
        ? this.holdsRefIn(r.concrete, seen)
        : r.bound !== undefined && this.holdsRefIn(r.bound, seen);
    if (r.kind === "union") {
      for (const m of r.members) if (this.holdsRefIn(m, seen)) return true;
      return false;
    }
    if (r.kind === "recursive") return this.holdsRefIn(r.of, seen);
    if (r.kind === "array" || r.kind === "fixed")
      return this.holdsRefIn(r.element, seen);
    if (r.kind === "map") return this.holdsRefIn(r.value, seen);
    if (r.kind === "variant") {
      for (const f of r.fields) if (this.holdsRefIn(f.type, seen)) return true;
      return false;
    }
    if (r.kind === "class") {
      for (const f of r.fields) if (this.holdsRefIn(f.type, seen)) return true;
      return r.base !== undefined && this.holdsRefIn(r.base, seen);
    }
    // A generator borrows what its parameters do; its frame's own references point into itself.
    if (r.kind === "generator" || r.kind === "future") {
      for (const f of r.params) if (this.holdsRefIn(f.type, seen)) return true;
      return false;
    }
    if (r.kind === "object" || r.kind === "closure") {
      for (const f of r.fields) if (this.holdsRefIn(f.type, seen)) return true;
    }
    return false;
  }

  // Whether each reference a value of `t` holds lies where a generator that moved finds it and
  // moves it too: among the value's own fields, a union's members and an array's elements. A Map,
  // another generator and a boxed or recursive value keep theirs out of its reach, and a closure
  // keeps the address of what it borrows whatever its captures' types say.
  shiftable(this: Ref<this>, t: Type): boolean {
    let within: Type[] = [];
    return this.shiftableIn(t, within);
  }

  private shiftableIn(t: Type, within: Mut<Type[]>): boolean {
    if (typeof t === "string") return true;
    if (within.includes(t)) return !this.holdsRef(t);
    const r = this.recRef(t);
    if (r.kind === "ref") return true;
    if (r.kind === "closure") return r.fields.length === 0;
    let parts: Type[];
    // Codegen boxes a union's large members when the union leads back to itself, and the walk
    // doesn't follow a box, so such a union keeps its references out of reach.
    if (
      r.kind === "union" &&
      this.holdsPart(t, (p) => this.kindOf(p) === "recursive")
    )
      return !this.holdsRef(t);
    if (r.kind === "union") parts = [...r.members];
    else if (r.kind === "array" || r.kind === "fixed") parts = [r.element];
    else if (r.kind === "object" || r.kind === "variant")
      parts = r.fields.map((f) => f.type);
    else if (r.kind === "class") {
      parts = r.fields.map((f) => f.type);
      if (r.base !== undefined) parts.push(r.base);
    } else return !this.holdsRef(t);
    within.push(t);
    let reached = true;
    for (const part of parts)
      if (!this.shiftableIn(part, within)) reached = false;
    within.pop();
    return reached;
  }

  // The signatures of callbacks that run while a lock is held, so their bodies can't await; and
  // of those changing a shared value, whose interior-mutable parts others borrow unlocked.
  lockCallbacks = new TypeMap<FunctionType, string>();
  sharedCallbacks = new TypeSet<FunctionType>();
  // Those of an Rc's `update` and `read`, which only this thread runs.
  rcCallbacks = new TypeSet<FunctionType>();
  // The signature a `taskGroup` closure is given as: its body may spawn children that throw.
  groupCallbacks = new TypeSet<FunctionType>();
  // The initial value expression id for a `reduce` or `reduceRight` callback whose accumulator
  // started from a whole-number literal and may still take the element's float type.
  reduceCallbacks = new TypeMap<FunctionType, usize>();

  // A type parameter as an instance sees it: standing for `concrete`, which has no type
  // parameter in it.
  wrapped(
    this: Mut<this>,
    name: string,
    bound: Bound | undefined,
    concrete: Type,
    among?: Type,
  ): ParamType {
    // The name is often a shown type as long as a key, the same text for every instance: the key
    // holds its number, and every record the one copy kept under that number.
    const shown = this.numbered(name, false);
    const key = `param \u0001${shown}\u0003 ${bound !== undefined ? this.part(bound) : ""} as ${this.part(concrete)}${among !== undefined ? ` among ${this.part(among)}` : ""}`;
    let t = this.wrappers.get(key);
    if (t === undefined) {
      t = this.made<ParamType>(
        {
          kind: "param",
          name: shown === 0 ? "" : this.keyTexts[shown - 1]!,
          bound,
          fields: [],
          concrete,
          among,
        },
        key,
        true,
      );
      this.wrappers.set(key, t);
    }
    return t;
  }

  private wrappers = new Map<string, ParamType>();

  // The types a definition's checks found a value of a type parameter to be, which it is still a
  // value of. Each instance is checked with its own argument, and reads so only code it never
  // runs, `unrunning` of whose parts are being checked.
  unrunning: usize = 0;
  // Whether such code, failing when read so, is being checked with a value the argument leaves
  // nothing of read as `never`.
  asNever = false;
  // Whether a predicate has narrowed an `unknown` that may also be read as another type, so that
  // the programs with none don't look for one at every value.
  readsOthers = false;
  private foundAs = new TypeMap<ParamType, Type[]>();

  takesAs(this: Mut<this>, param: ParamType, as: Type): void {
    const found = this.foundAs.get(param);
    if (found === undefined) {
      this.foundAs.set(param, [as]);
      if (this.membersForCache.size > 0) this.membersForCache.clear();
    } else if (!found.includes(as)) {
      this.foundAs.set(param, [...found, as]);
      if (this.membersForCache.size > 0) this.membersForCache.clear();
    }
  }

  // A type with each instance's type parameter replaced by the concrete type it stands for. A
  // generic class made from one becomes the class made from what it stands for.
  lower(this: Mut<this>, t: Type): Type {
    // A generic interface made from type parameters is the one made from what they stand for.
    if (typeof t === "string") return t;
    // A type lowered before is read from the cache below, past the branches that never cache; one
    // tied to a recursive type or a member of one takes those branches again.
    const known = this.lowered.get(t);
    if (
      known !== undefined &&
      !this.ties.has(t) &&
      !this.members.has(t) &&
      this.lowersCached(t)
    )
      return known;
    // These lower to themselves, whatever their records hold.
    const kind = this.kindOf(t);
    if (
      kind === "unknown" ||
      kind === "literal" ||
      kind === "closure" ||
      kind === "function" ||
      kind === "generator" ||
      kind === "future" ||
      kind === "regex"
    )
      return t;
    const r = this.rec(t);
    if (
      r.kind === "interface" &&
      r.generic !== undefined &&
      r.generic.args.some((a) => this.lower(a) !== a)
    ) {
      const args = r.generic.args.map((t) => this.lower(t));
      return this.instanceInterface(t as InterfaceType, args);
    }
    // A generator interface is made from what it yields rather than from type arguments, so one
    // made from a type parameter is made again from what the parameter stands for.
    if (r.kind === "interface") {
      const generated = this.generatorLowered(t as InterfaceType);
      if (generated !== undefined) return generated;
    }
    if (r.kind === "dyn") {
      const ir = this.rec(r.of);
      if (
        ir.generic !== undefined &&
        ir.generic.args.some((a) => this.lower(a) !== a)
      ) {
        const of = this.lower(r.of) as InterfaceType;
        return this.dynType(of);
      }
      const generated = this.generatorLowered(r.of);
      if (generated !== undefined) return this.dynType(generated);
      if (r.shown !== undefined) return this.dynType(r.of);
    }
    if (
      (r.kind === "union" && r.unknown === true) ||
      r.kind === "interface" ||
      r.kind === "dyn"
    )
      return t;
    if (r.kind === "param")
      return r.concrete !== undefined && r.within !== true
        ? this.lower(r.concrete)
        : t;
    if (r.kind === "pattern") return "string";
    if (r.kind === "brand") return r.base;
    if (r.kind === "pointer") {
      const to = this.lower(r.to);
      return this.pointerType(to, r.mutable);
    }
    if (r.kind === "handle") {
      if (r.joined !== undefined) {
        const base = this.lower(r.joined.base) as HandleType;
        return this.joinedType(base, r.joined.panic);
      }
      const gives = this.lower(r.gives);
      const throws = r.throws !== undefined ? this.lower(r.throws) : undefined;
      return this.handleType(gives, throws);
    }
    // A type holding itself through an array is remade from its type arguments, whatever
    // kind it is: what its own parts hold leads back to it.
    const tied = this.ties.get(t);
    if (tied !== undefined) {
      const { args } = this.rec(tied);
      if (this.heldBlocks.get(t) !== tied) {
        if (!args.some((a) => this.lower(a) !== a)) return t;
        const loweredArgs = args.map((t) => this.lower(t));
        const inst = this.instanceRecursive(tied, loweredArgs);
        return this.rec(inst).of;
      }
    }
    if (r.kind === "interior") {
      const of = this.lower(r.of);
      return this.interiorType(r.which, of);
    }
    if (r.kind === "shared") {
      const of = this.lower(r.of);
      return this.sharedType(of, r.which);
    }
    if (r.kind === "block") {
      const of = this.lower(r.of);
      return this.blockType(r.which, of);
    }
    if (r.kind === "map") {
      const key = this.lower(r.key);
      const value = this.lower(r.value);
      return this.mapType(key, value, r.set, r.dict);
    }
    if (r.kind === "recursive") {
      const orig = this.frozenRecursiveOrigin.get(t as RecursiveType);
      if (orig !== undefined) {
        const origOf = this.rec(orig).of;
        if (
          typeof origOf !== "string" &&
          this.ties.get(origOf) === orig &&
          this.heldBlocks.get(origOf) !== orig
        )
          return this.lower(origOf);
        return this.lower(orig);
      }
      if (!r.args.some((a) => this.lower(a) !== a)) return t;
      const args = r.args.map((t) => this.lower(t));
      return this.remade(t as RecursiveType, (self) => self.lower(r.of), args);
    }
    const loop = this.members.get(t);
    if (
      loop !== undefined &&
      !this.rec(loop).args.some((a) => this.lower(a) !== a)
    )
      return t;
    let found = this.lowered.get(t);
    if (found === undefined) {
      // A class keeps its brands, which a bound on its type parameters may ask for; its fields are
      // lowered where they are laid out.
      if (r.kind === "class") {
        if (
          r.generic !== undefined &&
          r.generic.args.some((a) => this.lowerKeepingBrands(a) !== a)
        ) {
          const keptArgs = r.generic.args.map((t) =>
            this.lowerKeepingBrands(t),
          );
          found = this.instanceClass(t as ClassType, keptArgs);
        } else {
          found = t;
        }
      } else if (r.kind === "ref") {
        const to = this.lower(r.to);
        found = this.refType(to, r.mutable, r.life);
      } else if (r.kind === "array") {
        const element = this.lower(r.element);
        found =
          r.typed === "Float16Array"
            ? this.arrayType(element, "Float16Array")
            : this.arrayType(element);
      } else if (r.kind === "fixed") {
        const element = this.lower(r.element);
        found = this.fixedType(element, r.size, r.simd === true);
      } else if (r.kind === "variant") {
        const loweredArgs = r.args.map((t) => this.lower(t));
        found = r.args.some((a, i) => loweredArgs[i as usize] !== a)
          ? this.instanceVariant(t as VariantType, loweredArgs)
          : t;
      } else if (r.kind === "object" && r.match === true) found = t;
      else if (r.kind === "object" && r.tuple === true) {
        const elements = this.elementsOf(t as ObjectType).map((u) =>
          this.lower(u),
        );
        const rest = r.rest === undefined ? undefined : this.lower(r.rest);
        const tail = this.tailOf(t as ObjectType).map((u) => this.lower(u));
        found = this.retuple(t as ObjectType, elements, rest, tail);
      } else if (r.kind === "union") {
        const members = r.members.map((t) => this.lower(this.unboxed(t)));
        found = this.unionType(members, r.name);
      } else {
        const fields = r.fields.map(({ optional: _, ...f }): Field => ({
          ...f,
          type: this.lower(f.type),
        }));
        const ordered = this.inDeclaredOrder(t, fields);
        found = this.objectType(ordered, this.orderLocked.has(t as ObjectType));
      }
      this.lowered.set(t, found);
    }
    return found;
  }

  private lowered = new TypeMap<Exclude<Type, string>, Type>();

  // Whether `lower` reaches its cache for a type of this record's kind rather than returning
  // before it.
  private lowersCached(t: Exclude<Type, string>): boolean {
    const r = this.recRef(t);
    return (
      r.kind === "class" ||
      r.kind === "ref" ||
      r.kind === "array" ||
      r.kind === "fixed" ||
      r.kind === "variant" ||
      r.kind === "object" ||
      (r.kind === "union" && r.unknown !== true)
    );
  }

  // Once every body is checked, what futures give, generators yield and take, and closures take
  // and give are laid out as codegen holds values, a brand as its base; the checker kept the
  // brands to check them.
  // Every type this program has a record for, in the order they were made.
  typeIds(): Type[] {
    let out: Type[] = [];
    // An id converts to one kind of type, not to their union; which kind it says doesn't matter
    // here, since callers read the record.
    for (let at: usize = 0; at < this.arena.length; at++)
      out.push((at + FIRST_ID) as ObjectType);
    return out;
  }

  // A class's, an object's, or a variant's fields as written, brands kept, for those whose layout lowered a brand.
  fieldsAsWritten(t: ClassType | ObjectType | VariantType): Field[] {
    return this.writtenFields.get(t) ?? this.recRef(t).fields.map(copyField);
  }
  private writtenFields = new TypeMap<Exclude<Type, string>, Field[]>();

  // The type of what a tuple's rest holds, as written.
  restAsWritten(t: ObjectType): Type | undefined {
    const held = this.fieldsAsWritten(t).find((f) => f.name === "...");
    const r = held === undefined ? undefined : this.recOf(held.type);
    return r?.kind === "array" ? r.element : undefined;
  }

  // A union's members as written, whatever its layout made of them.
  membersAsWritten(t: UnionType): Type[] {
    const members =
      this.writtenMembers.get(t) ??
      this.reordered.get(t) ??
      this.recUnion(t).members.slice();
    return members.map((m) => this.unboxed(m));
  }
  private writtenMembers = new TypeMap<UnionType, Type[]>();

  layOutForCodegen(this: Mut<this>): void {
    this.answered = [
      this.branded.size,
      this.patterned.size,
      this.shapeKeys.size,
      this.apart.size,
    ];
    for (let at: usize = 0; at < this.arena.length; at++) {
      let r = copyRecord(this.arena[at]!);
      if (r.kind === "future") {
        r.gives = this.lower(r.gives);
        const throws = r.throws;
        if (throws !== undefined) r.throws = this.lower(throws);
        r.frame = r.frame.map((f) => this.fieldForCodegen(f));
        this.layAs(at, r);
      } else if (r.kind === "generator") {
        r.yields = this.lower(r.yields);
        const sends = r.sends;
        if (sends !== undefined) r.sends = this.lower(sends);
        const returns = r.returns;
        if (returns !== undefined) r.returns = this.lower(returns);
        const throws = r.throws;
        if (throws !== undefined) r.throws = this.lower(throws);
        r.frame = r.frame.map((f) => this.fieldForCodegen(f));
        this.layAs(at, r);
      } else if (r.kind === "class") {
        // A class's fields holding brands or patterns too, so a union of them with one base is laid
        // out as that base, as the values written to it are. The others keep their optional markers,
        // which printing reads.
        if (r.fields.some((f) => this.losesLowered(f.type)))
          this.writtenFields.set(
            (at + FIRST_ID) as ClassType,
            r.fields.map(copyField),
          );
        r.fields = r.fields.map((f) => this.fieldForCodegen(f));
        this.layAs(at, r);
      } else if (r.kind === "variant") {
        // A variant's payload fields are laid out as their lowered types, so a union of brands
        // with one base is laid out as that base, as values placed into it are.
        if (r.fields.some((f) => this.losesLowered(f.type)))
          this.writtenFields.set(
            (at + FIRST_ID) as VariantType,
            r.fields.map(copyField),
          );
        r.fields = r.fields.map((f) => this.fieldForCodegen(f));
        this.layAs(at, r);
      } else if (r.kind === "interface") {
        // A Dyn's table is read and called by its interface's members, and filled from a class's
        // or a closure's, which are laid out here too.
        r.fields = r.fields.map((f) => this.fieldForCodegen(f));
        r.methods = r.methods.map((m): Method => {
          const params = m.params.map((t) => this.lower(t));
          const returns = this.lower(m.returns);
          let laid: Method = { ...m, params, returns };
          const throws = m.throws;
          if (throws !== undefined) laid.throws = this.lower(throws);
          return laid;
        });
        this.layAs(at, r);
      } else if (r.kind === "closure" && r.generic === undefined) {
        // So do a closure's parameters and result, which its body was compiled with lowered.
        r.params = r.params.map((t) => this.lower(t));
        r.returns = this.lower(r.returns);
        const throws = r.throws;
        if (throws !== undefined) r.throws = this.lower(throws);
        this.layAs(at, r);
      }
    }
    // What a combined future awaits: a stored Promise gives what the future boxed in it does.
    for (const [t, c] of [...this.combinedOf.entries()]) {
      const futures = c.futures.map(
        (f) => this.lower(f) as FutureType | HandleType | DynType,
      );
      const array =
        c.array === undefined ? undefined : (this.lower(c.array) as ArrayType);
      this.combinedChecked.set(t, c.clone());
      this.combinedOf.set(t, { ...c, futures, array });
    }
    // What a channel's `receive` reads out of it.
    for (const [t, l] of [...this.leafOf.entries()]) {
      const of = this.lower(l.of);
      this.leafChecked.set(t, l.clone());
      this.leafOf.set(t, { ...l, of });
    }
    this.recordsChanged();
    // A type holding itself keeps its records, since `lower` gives it back as it is: its objects'
    // fields and its union's members are lowered in place, so what goes into it fits. Optional
    // markers stay, for printing to leave an empty one out.
    let group = new TypeSet<Exclude<Type, string>>();
    for (const [m] of this.members) group.add(m);
    for (const [u] of this.ties) group.add(u);
    for (let at: usize = 0; at < this.arena.length; at++) {
      const r: Ref<TypeRecord> = this.arena[at]!;
      if (r.kind !== "recursive" || r.boxed === true) continue;
      if (typeof r.of === "string") continue;
      group.add(r.of);
      const of = this.rec(r.of);
      if (of.kind === "union")
        for (const m of of.members) if (typeof m !== "string") group.add(m);
    }
    for (const t of group) {
      let r = this.rec(t);
      if (r.kind === "object" && r.match !== true) {
        const fields = r.fields.map((f): Field => ({
          ...f,
          type: this.lower(f.type),
        }));
        if (fields.some((f, i) => f.type !== r.fields[i as usize]!.type))
          this.writtenFields.set(t, r.fields.map(copyField));
        r.fields = fields;
        // A tuple's elements are its fields; its rest, and the object of its fields, are lowered
        // with them, so a tuple held in the group stays the record its values are written as.
        const rest = r.rest;
        if (rest !== undefined) r.rest = this.lower(rest);
        const shape = r.shape;
        this.layAs((t as usize) - FIRST_ID, r);
        if (shape !== undefined) {
          let s = this.rec(shape);
          s.fields = s.fields.map((f): Field => ({
            ...f,
            type: this.lower(f.type),
          }));
          this.layAs((shape as usize) - FIRST_ID, s);
        }
      } else if (r.kind === "union" && r.unknown !== true) {
        // Objects and tuples stay the records they are. Two brands of one base become one
        // member, and a literal whose base is a member is that member, as `unionType` has it.
        let members: Type[] = [];
        if (r.members.some((m) => this.lower(m) !== m))
          this.writtenMembers.set(t as UnionType, r.members.slice());
        for (const m of r.members) {
          const b = this.recOf(m);
          const low = b?.kind === "object" ? m : this.lower(m);
          if (!members.includes(low)) members.push(low);
        }
        r.members = members.filter(
          (m) =>
            typeof m === "string" ||
            this.rec(m).kind !== "literal" ||
            !members.includes(this.baseOf(m as LiteralType)!),
        );
        this.layAs((t as usize) - FIRST_ID, r);
      }
    }
    // A recursive type whose body is a union that lowers to a single type (such as members
    // differing only by brands) is laid out as that lowered type.
    for (let at: usize = 0; at < this.arena.length; at++) {
      let r = copyRecord(this.arena[at]!);
      if (r.kind !== "recursive" || r.boxed === true) continue;
      if (typeof r.of === "string" || this.kindOf(r.of) !== "union") continue;
      const u = this.recUnion(r.of as UnionType);
      if (u.members.length === 1) {
        r.of = u.members[0]!;
        this.layAs(at, r);
        continue;
      }
      const low = this.lower(r.of);
      if (this.kindOf(low) !== "union") {
        r.of = low;
        this.layAs(at, r);
      }
    }
    this.recordsChanged();
  }

  // Whether lowering makes a brand or a pattern in `t` its base.
  private losesLowered(this: Mut<this>, t: Type): boolean {
    return this.holdsBrand(t) || this.holdsPattern(t);
  }

  // A field as codegen lays it out: lowered where its type holds a brand or a pattern.
  private fieldForCodegen(this: Mut<this>, f: Ref<Field>): Field {
    const type = this.losesLowered(f.type) ? this.lower(f.type) : f.type;
    return { ...f, type };
  }

  // The records `layOutForCodegen` changed, as the checker had them.
  private checked = new TypeMap<Exclude<Type, string>, TypeRecord>();
  // How many answers `branded`, `patterned`, `shapeKeys` and `apart` held before it, which are of
  // the records as they were.
  private answered: usize[] = [];

  // What `combinedOf` and `leafOf` held before it.
  private combinedChecked = new TypeMap<FutureType, Combined>();
  private leafChecked = new TypeMap<
    FutureType,
    { method: Leaf; of: Type; signal: boolean }
  >();

  // Lays the record at `at` out as `laid`, keeping the one it replaces if they differ: the only
  // way `layOutForCodegen` changes a record, so `asChecked` can undo each.
  private layAs(this: Mut<this>, at: usize, laid: TypeRecord): void {
    const t = (at + FIRST_ID) as ObjectType;
    const now = laidParts(laid);
    const held = laidParts(this.arena[at]!);
    if (
      held.length === now.length &&
      held.every((p, i) => p === now[i as usize])
    )
      return;
    if (!this.checked.has(t)) this.checked.set(t, copyRecord(this.arena[at]!));
    this.arena[at] = laid;
    this.settled.clear();
    this.recordsChanged();
  }

  // Undoes `layOutForCodegen`, for some bodies to be checked again: a check tells a brand from its
  // base, which the laid out records no longer do.
  asChecked(this: Mut<this>): void {
    for (const [t, r] of this.checked) this.arena[(t as usize) - FIRST_ID] = r;
    this.checked.clear();
    for (const [t, c] of this.combinedChecked)
      this.combinedOf.set(t, c.clone());
    this.combinedChecked.clear();
    for (const [t, l] of this.leafChecked) this.leafOf.set(t, l.clone());
    this.leafChecked.clear();
    this.writtenFields.clear();
    this.writtenMembers.clear();
    if (this.answered.length > 0) {
      this.branded.keep(this.answered[0]!);
      this.patterned.keep(this.answered[1]!);
      this.shapeKeys.keep(this.answered[2]!);
      this.apart.keep(this.answered[3]!);
    }
    this.settled.clear();
    this.recordsChanged();
  }

  private loweredBrands = new TypeMap<Exclude<Type, string>, Type>();
  private loweredBrandsPatterns = new TypeMap<Exclude<Type, string>, Type>();

  // A type lowered as `lower` does, except that its brands stay, through the forms that hold a
  // value directly: what a function type checks its arguments and result against. With
  // `patterns`, its pattern types stay too, for a place that checks what goes in against them.
  lowerKeepingBrands(
    this: Mut<this>,
    t: Type,
    patterns: boolean = false,
  ): Type {
    if (!this.holdsBrand(t) && !(patterns && this.holdsPattern(t)))
      return this.lower(t);
    const nonPrim = t as Exclude<Type, string>;
    const kind = this.kindOf(nonPrim);
    if (kind === "brand" || (patterns && kind === "pattern")) return t;
    const cacheable = !this.boxing && kind !== "param";
    if (cacheable) {
      const cached = patterns
        ? this.loweredBrandsPatterns.get(nonPrim)
        : this.loweredBrands.get(nonPrim);
      if (cached !== undefined) return cached;
    }
    const out = this.lowerKeepingBrandsCompute(nonPrim, patterns);
    if (cacheable) {
      if (patterns) this.loweredBrandsPatterns.set(nonPrim, out);
      else this.loweredBrands.set(nonPrim, out);
    }
    return out;
  }

  private lowerKeepingBrandsCompute(
    this: Mut<this>,
    nonPrim: Exclude<Type, string>,
    patterns: boolean,
  ): Type {
    const t: Type = nonPrim;
    const r = this.rec(nonPrim);
    const tied = this.ties.get(nonPrim);
    if (tied !== undefined) {
      const { args } = this.rec(tied);
      if (this.heldBlocks.get(nonPrim) !== tied) {
        if (!args.some((a) => this.lowerKeepingBrands(a, patterns) !== a))
          return t;
        const keptArgs = args.map((a) => this.lowerKeepingBrands(a, patterns));
        const inst = this.instanceRecursive(tied, keptArgs);
        return this.rec(inst).of;
      }
    }
    const loop = this.members.get(nonPrim);
    if (
      loop !== undefined &&
      !this.rec(loop).args.some(
        (a) => this.lowerKeepingBrands(a, patterns) !== a,
      )
    )
      return t;
    if (r.kind === "brand" || (patterns && r.kind === "pattern")) return t;
    if (r.kind === "recursive") {
      if (r.args.length === 0) return t;
      const keptArgs = r.args.map((a) => this.lowerKeepingBrands(a, patterns));
      if (keptArgs.every((a, i) => a === r.args[i as usize])) return t;
      return this.remade(
        nonPrim as RecursiveType,
        (self) => self.lowerKeepingBrands(r.of, patterns),
        keptArgs,
      );
    }
    if (r.kind === "param" && r.concrete !== undefined && r.within !== true)
      return this.lowerKeepingBrands(r.concrete, patterns);
    if (r.kind === "union") {
      const members = r.members.map((m) =>
        this.lowerKeepingBrands(m, patterns),
      );
      if (members.every((m, i) => m === r.members[i as usize])) return t;
      return this.unionType(members, r.name);
    }
    if (r.kind === "array") {
      const element = this.lowerKeepingBrands(r.element, patterns);
      return r.typed === "Float16Array"
        ? this.arrayType(element, "Float16Array")
        : this.arrayType(element);
    }
    if (r.kind === "fixed") {
      const element = this.lowerKeepingBrands(r.element, patterns);
      return this.fixedType(element, r.size, r.simd === true);
    }
    if (r.kind === "ref") {
      const to = this.lowerKeepingBrands(r.to, patterns);
      return this.refType(to, r.mutable, r.life);
    }
    if (r.kind === "map") {
      const key = this.lowerKeepingBrands(r.key, patterns);
      const value = this.lowerKeepingBrands(r.value, patterns);
      return this.mapType(key, value, r.set, r.dict);
    }
    if (r.kind === "object" && r.tuple === true && r.match !== true) {
      const elements = this.elementsOf(t as ObjectType).map((e) =>
        this.lowerKeepingBrands(e, patterns),
      );
      const rest =
        r.rest === undefined
          ? undefined
          : this.lowerKeepingBrands(r.rest, patterns);
      const tail = this.tailOf(t as ObjectType).map((u) =>
        this.lowerKeepingBrands(u, patterns),
      );
      return this.retuple(t as ObjectType, elements, rest, tail);
    }
    if (r.kind === "object" && r.match !== true) {
      const fields = r.fields.map(({ optional: _, ...f }): Field => ({
        ...f,
        type: this.lowerKeepingBrands(f.type, patterns),
      }));
      const ordered = this.inDeclaredOrder(t, fields);
      return this.objectType(ordered, this.orderLocked.has(t as ObjectType));
    }
    if (r.kind === "class" && r.generic !== undefined) {
      if (
        !r.generic.args.some((a) => this.lowerKeepingBrands(a, patterns) !== a)
      )
        return t;
      const keptArgs = r.generic.args.map((a) =>
        this.lowerKeepingBrands(a, patterns),
      );
      return this.instanceClass(t as ClassType, keptArgs);
    }
    if (r.kind === "block") {
      const of = this.lowerKeepingBrands(r.of, patterns);
      return this.blockType(r.which, of);
    }
    if (r.kind === "interior") {
      const of = this.lowerKeepingBrands(r.of, patterns);
      return this.interiorType(r.which, of);
    }
    if (r.kind === "shared") {
      const of = this.lowerKeepingBrands(r.of, patterns);
      return this.sharedType(of, r.which);
    }
    const carrier = this.carrierOf(t);
    if (carrier !== undefined) {
      const of = this.generatorLowered(carrier, true, patterns) ?? carrier;
      return r.kind === "dyn" ? this.dynType(of) : of;
    }
    if (r.kind === "dyn" && this.rec(r.of).generic !== undefined) {
      const of = this.dynInterface(t as DynType, patterns);
      return this.dynType(of);
    }
    return this.lower(t);
  }

  // Replaces instantiated type parameters with their concrete types while preserving how object
  // fields were written (including optional markers), brands and patterns.
  concreteKeepingSpelling(this: Mut<this>, t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.rec(t);
    const tied = this.ties.get(t);
    if (tied !== undefined && this.heldBlocks.get(t) !== tied) {
      const { args } = this.rec(tied);
      const nextArgs = args.map((a) => this.concreteKeepingSpelling(a));
      if (nextArgs.every((a, i) => a === args[i as usize])) return t;
      const inst = this.instanceRecursive(tied, nextArgs);
      return this.rec(inst).of;
    }
    const loop = this.members.get(t);
    if (
      loop !== undefined &&
      this.rec(loop).args.every((a) => this.concreteKeepingSpelling(a) === a)
    )
      return t;
    if (r.kind === "param" && r.concrete !== undefined && r.within !== true)
      return this.concreteKeepingSpelling(r.concrete);
    if (r.kind === "recursive") {
      if (r.args.length === 0) return t;
      const nextArgs = r.args.map((a) => this.concreteKeepingSpelling(a));
      if (nextArgs.every((a, i) => a === r.args[i as usize])) return t;
      return this.remade(
        t as RecursiveType,
        (self) => self.concreteKeepingSpelling(r.of),
        nextArgs,
      );
    }
    if (r.kind === "union") {
      const members = r.members.map((m) => this.concreteKeepingSpelling(m));
      if (members.every((m, i) => m === r.members[i as usize])) return t;
      return this.unionType(members, r.name);
    }
    if (r.kind === "array") {
      const element = this.concreteKeepingSpelling(r.element);
      return element === r.element
        ? t
        : this.arrayType(element, r.typed, r.readonly);
    }
    if (r.kind === "fixed") {
      const element = this.concreteKeepingSpelling(r.element);
      return element === r.element
        ? t
        : this.fixedType(element, r.size, r.simd === true, r.readonly);
    }
    if (r.kind === "ref") {
      const to = this.concreteKeepingSpelling(r.to);
      return to === r.to ? t : this.refType(to, r.mutable, r.life);
    }
    if (r.kind === "pointer") {
      const to = this.concreteKeepingSpelling(r.to);
      return to === r.to ? t : this.pointerType(to, r.mutable);
    }
    if (r.kind === "map") {
      const key = this.concreteKeepingSpelling(r.key);
      const value = this.concreteKeepingSpelling(r.value);
      return key === r.key && value === r.value
        ? t
        : this.mapType(key, value, r.set, r.dict, r.readonly);
    }
    if (r.kind === "object" && r.tuple === true && r.match !== true) {
      const oldElements = this.elementsOf(t as ObjectType);
      const elements = oldElements.map((e) => this.concreteKeepingSpelling(e));
      const rest =
        r.rest === undefined ? undefined : this.concreteKeepingSpelling(r.rest);
      const oldTail = this.tailOf(t as ObjectType);
      const tail = oldTail.map((u) => this.concreteKeepingSpelling(u));
      if (
        elements.every((e, i) => e === oldElements[i as usize]) &&
        rest === r.rest &&
        tail.every((u, i) => u === oldTail[i as usize])
      )
        return t;
      return this.retuple(t as ObjectType, elements, rest, tail);
    }
    if (r.kind === "object" && r.match !== true) {
      let changed = false;
      const fields = r.fields.map((f): Field => {
        const next = this.concreteKeepingSpelling(f.type);
        if (next !== f.type) changed = true;
        return { ...f, type: next };
      });
      if (!changed) return t;
      const ordered = this.inDeclaredOrder(t, fields);
      return this.objectType(ordered, this.orderLocked.has(t as ObjectType));
    }
    if (r.kind === "class" && r.generic !== undefined) {
      const nextArgs = r.generic.args.map((a) =>
        this.concreteKeepingSpelling(a),
      );
      if (nextArgs.every((a, i) => a === r.generic!.args[i as usize])) return t;
      return this.instanceClass(t as ClassType, nextArgs);
    }
    if (r.kind === "block") {
      const of = this.concreteKeepingSpelling(r.of);
      return of === r.of ? t : this.blockType(r.which, of);
    }
    if (r.kind === "interior") {
      const of = this.concreteKeepingSpelling(r.of);
      return of === r.of ? t : this.interiorType(r.which, of);
    }
    if (r.kind === "shared") {
      const of = this.concreteKeepingSpelling(r.of);
      return of === r.of ? t : this.sharedType(of, r.which);
    }
    return this.lowerKeepingBrands(t, true);
  }

  // An interface with its type arguments standing for what they are, brands kept, and
  // refinements and patterns too with `patterns`.
  lowerInterface(
    this: Mut<this>,
    of: InterfaceType,
    patterns: boolean = true,
  ): InterfaceType {
    const r = this.rec(of);
    if (r.generic === undefined)
      return this.generatorLowered(of, true, patterns) ?? of;
    const args = r.generic.args.map((a) =>
      this.lowerKeepingBrands(a, patterns),
    );
    return args.some((a, i) => a !== r.generic!.args[i as usize])
      ? this.instanceInterface(of, args)
      : of;
  }

  // The interface of a Dyn, its type arguments standing for what they are, brands kept, and
  // refinements and patterns too with `patterns`.
  dynInterface(
    this: Mut<this>,
    t: DynType,
    patterns: boolean = true,
  ): InterfaceType {
    return this.lowerInterface(this.rec(t).of, patterns);
  }

  // Whether `replaced` would give `t` back unchanged under any swap of type parameters alone: it
  // holds no type parameter, nothing tied, and nothing `heldArgument` would box. Kept by id, and
  // forgotten whenever a record changes, since a record filled in later may gain such a part.
  private settled = new TypeMap<Exclude<Type, string>, boolean>();
  private unswappable(this: Mut<this>, t: Type): boolean {
    if (typeof t === "string") return true;
    const known = this.settled.get(t);
    if (known !== undefined) return known;
    const r = this.rec(t);
    let found: boolean;
    if (this.ties.has(t)) found = false;
    else if (r.kind === "object")
      found =
        r.match === true ||
        (this.allUnswappable(
          r.fields.map((f) => f.type),
          false,
        ) &&
          (r.rest === undefined || this.unswappable(r.rest)));
    else if (r.kind === "union")
      found = r.unknown !== true && this.allUnswappable(r.members, false);
    else if (r.kind === "array" || r.kind === "fixed")
      found = this.unswappable(r.element);
    else if (r.kind === "ref") found = this.unswappable(r.to);
    else if (r.kind === "map")
      found = this.unswappable(r.key) && this.allUnswappable([r.value], true);
    else if (r.kind === "class")
      found =
        r.generic === undefined || this.allUnswappable(r.generic.args, true);
    else if (r.kind === "variant") found = this.allUnswappable(r.args, true);
    else if (r.kind === "recursive") found = this.allUnswappable(r.args, false);
    else
      found =
        r.kind === "literal" ||
        r.kind === "pattern" ||
        r.kind === "brand" ||
        r.kind === "regex" ||
        r.kind === "pointer" ||
        (r.kind === "block" && r.which !== "Channel" && r.which !== "Held");
    this.settled.set(t, found);
    return found;
  }

  // Whether every one of `ts` is unswappable; `held` when each is a type argument, which a
  // function or closure type never is unchanged, since `heldArgument` boxes it.
  private allUnswappable(this: Mut<this>, ts: Type[], held: boolean): boolean {
    for (const u of ts) {
      const kind = this.kindOf(u);
      if (held && (kind === "function" || kind === "closure")) return false;
      if (!this.unswappable(u)) return false;
    }
    return true;
  }

  // A type with some of its parts swapped for others, looking inside objects and unions.
  replaced(this: Mut<this>, t: Type, swap: Ref<TypeMap<Type, Type>>): Type {
    const found = swap.get(t);
    if (found !== undefined) return found;
    if (typeof t === "string") return t;
    // A future made of others, as `Promise.all` makes, is made again of theirs replaced, and an
    // async generator's `next()` of its generator replaced.
    const combined = this.combinedOf.get(t as FutureType);
    if (combined !== undefined) {
      const futures = combined.futures.map(
        (f) => this.replaced(f, swap) as FutureType | HandleType | DynType,
      );
      const array =
        combined.array === undefined
          ? undefined
          : (this.replaced(combined.array, swap) as ArrayType);
      const given =
        combined.given === undefined
          ? undefined
          : this.replaced(combined.given, swap);
      if (
        !futures.some((f, i) => f !== combined.futures[i as usize]) &&
        array === combined.array &&
        given === combined.given
      )
        return t;
      return this.combinedFuture({ ...combined, futures, array, given });
    }
    const leaf = this.leafOf.get(t as FutureType);
    if (leaf !== undefined && leaf.method === "next") {
      const of = this.replaced(leaf.of, swap);
      return of === leaf.of
        ? t
        : this.leafFuture("next", of, undefined, leaf.signal);
    }
    if (
      this.unswappable(t) &&
      [...swap.keys()].every((k) => this.kindOf(k) === "param")
    )
      return t;
    const r = this.rec(t);
    // Before any part is looked in, since a type tied to its own pointer is reached again from them.
    const tied = this.ties.get(t);
    if (tied !== undefined && this.heldBlocks.get(t as UnionType) !== tied) {
      const tiedArgs = this.rec(tied).args;
      const args = tiedArgs.map((a) => this.replaced(a, swap));
      if (!args.some((a, i) => a !== tiedArgs[i as usize])) return t;
      const inst = this.instanceRecursive(tied, args);
      return this.rec(inst).of;
    }
    if (r.kind === "class") {
      if (r.generic === undefined) return t;
      const args = r.generic.args.map((a) => {
        const rep = this.replaced(a, swap);
        return this.heldArgument(rep);
      });
      return args.some((a, i) => a !== r.generic!.args[i as usize])
        ? this.instanceClass(t as ClassType, args)
        : t;
    }
    if (r.kind === "ref") {
      const to = this.replaced(r.to, swap);
      return this.refType(to, r.mutable, r.life);
    }
    // `Promise<T>` is no generic interface: it is made again from what it gives, replaced.
    const gives =
      r.kind === "interface"
        ? this.promised.get(t as InterfaceType)
        : undefined;
    if (gives !== undefined) {
      const rep = this.replaced(gives, swap);
      const thrown = this.promiseErrors.get(t as InterfaceType);
      const repThrown =
        thrown === undefined ? undefined : this.replaced(thrown, swap);
      if (rep === gives && repThrown === thrown) return t;
      if (!this.borrowing.has(t as InterfaceType)) {
        const held = this.heldArgument(rep);
        return this.promiseInterface(held, repThrown);
      }
      this.lentPromise(rep);
      return this.lent.get(this.part(rep))!;
    }
    if (r.kind === "interface" && r.generic !== undefined) {
      const args = r.generic.args.map((a) => {
        const rep = this.replaced(a, swap);
        return this.heldArgument(rep);
      });
      return args.some((a, i) => a !== r.generic!.args[i as usize])
        ? this.instanceInterface(t as InterfaceType, args)
        : t;
    }
    if (r.kind === "function") {
      const params = r.params.map((p) => this.replaced(p, swap));
      const returns = this.replaced(r.returns, swap);
      const throws =
        r.throws !== undefined ? this.replaced(r.throws, swap) : undefined;
      const expanded = this.expandFunctionRest(
        r.names,
        params,
        r.rest === true,
      );
      if (
        expanded.params.length === r.params.length &&
        !expanded.params.some((p, i) => p !== r.params[i as usize]) &&
        expanded.rest === (r.rest === true) &&
        returns === r.returns &&
        throws === r.throws
      )
        return t;
      const made = this.functionType(
        expanded.names,
        expanded.params,
        returns,
        throws,
        expanded.rest,
        r.construct === true,
      );
      // A generic one stays generic, the types around it it was written among replaced too.
      if (r.generic !== undefined) {
        const scope = new Map<string, Type>(
          [...r.generic.scope].map(([n, x]): [string, Type] => [
            n,
            this.replaced(x, swap),
          ]),
        );
        let mr = this.rec(made);
        const own = r.generic.own.slice();
        const gen: Family = {
          names: r.generic.names.slice(),
          node: r.generic.node,
          scope,
          own,
        };
        mr.generic = gen;
        this.setRec(made, mr);
      }
      return made;
    }
    // A stored callable is remade from the function type it was written as.
    const fn = r.kind === "dyn" ? this.callableOf.get(r.of) : undefined;
    if (fn !== undefined) {
      const made = this.replaced(fn, swap);
      return made === fn ? t : this.callableType(made as FunctionType);
    }
    if (r.kind === "array") {
      const element = this.replaced(r.element, swap);
      return this.arrayType(element, r.typed, r.readonly);
    }
    if (r.kind === "fixed") {
      const element = this.replaced(r.element, swap);
      return this.fixedType(element, r.size, r.simd === true, r.readonly);
    }
    if (r.kind === "map") {
      const key = this.replaced(r.key, swap);
      const val = this.replaced(r.value, swap);
      const value = this.heldArgument(val);
      return this.mapType(key, value, r.set, r.dict, r.readonly);
    }
    // What a lock, a shared value or a channel holds is a type argument, boxed as one.
    if (
      r.kind === "interior" ||
      r.kind === "shared" ||
      (r.kind === "block" && (r.which === "Channel" || r.which === "Held"))
    ) {
      const rep = this.replaced(r.of, swap);
      const of = this.heldArgument(rep);
      if (of === r.of) return t;
      return r.kind === "interior"
        ? this.interiorType(r.which, of)
        : r.kind === "shared"
          ? this.sharedType(of, r.which)
          : this.blockType(r.which, of);
    }
    if (r.kind === "variant") {
      const args = r.args.map((a) => {
        const rep = this.replaced(a, swap);
        return this.heldArgument(rep);
      });
      return args.some((a, i) => a !== r.args[i as usize])
        ? this.instanceVariant(t as VariantType, args)
        : t;
    }
    if (r.kind === "recursive") {
      const args = r.args.map((a) => this.replaced(a, swap));
      return args.some((a, i) => a !== r.args[i as usize])
        ? this.remade(
            t as RecursiveType,
            (self) => self.replaced(r.of, swap),
            args,
          )
        : t;
    }
    if (r.kind !== "object" && r.kind !== "union") return t;
    if (r.kind === "object" && r.match === true) return t;
    if (r.kind === "object" && r.tuple === true) {
      const elements = this.elementsOf(t as ObjectType).map((e) =>
        this.replaced(e, swap),
      );
      const rest =
        r.rest === undefined ? undefined : this.replaced(r.rest, swap);
      const tail = this.tailOf(t as ObjectType).map((u) =>
        this.replaced(u, swap),
      );
      return this.retuple(t as ObjectType, elements, rest, tail);
    }
    if (r.kind === "union") {
      const members = r.members.map((m) => this.replaced(m, swap));
      return this.unionType(members, r.name);
    }
    const fields = r.fields.map((f) => ({
      ...f,
      type: this.replaced(f.type, swap),
    }));
    const ordered = this.inDeclaredOrder(t, fields);
    return this.objectType(ordered, this.orderLocked.has(t as ObjectType));
  }

  // The classes, interfaces and variants of generic enums lowering makes for other type
  // arguments, registered as the checker and resolver declare them.
  private classInstances = new Map<string, ClassType>();
  private interfaceInstances = new Map<string, InterfaceType>();
  noteClassInstance(this: Mut<this>, name: string, key: string, t: ClassType) {
    this.classInstances.set(`${name}<${key}>`, t);
  }
  noteInterfaceInstance(
    this: Mut<this>,
    name: string,
    key: string,
    t: InterfaceType,
  ) {
    this.interfaceInstances.set(`${name}<${key}>`, t);
  }
  private instanceClass(
    this: Mut<this>,
    c: ClassType,
    args: Type[],
  ): ClassType {
    const name = this.rec(c).generic!.name;
    const key = `${name}<${args.map((a) => this.keyId(a)).join(",")}>`;
    const found = this.classInstances.get(key);
    if (found !== undefined) return found;
    this.needed.push({ kind: "class", c, args });
    return c;
  }
  private instanceVariant(
    this: Mut<this>,
    v: VariantType,
    args: Type[],
  ): VariantType {
    const id = this.variantIds.get(v);
    if (id !== undefined) {
      const key = `variant ${id} ${this.rec(v).member} <${args.map((a) => this.part(a)).join(",")}>`;
      const found = this.variants.get(key);
      if (found !== undefined) return found;
    }
    this.needed.push({ kind: "variant", v, args });
    return v;
  }
  private instanceInterface(
    this: Mut<this>,
    t: InterfaceType,
    args: Type[],
  ): InterfaceType {
    const name = this.rec(t).generic!.name;
    const key = `${name}<${args.map((a) => this.keyId(a)).join(",")}>`;
    const found = this.interfaceInstances.get(key);
    if (found !== undefined) return found;
    this.needed.push({ kind: "interface", t, args });
    return t;
  }

  // Which of two types' keys sorts first once spelled out, -1 or 1, and 0 for two of one key: the
  // order a union keeps its members in. A primitive's key is its name and any other's starts with
  // a brace, which sorts after every name.
  private keyOrder(a: Type, b: Type): i64 {
    if (typeof a === "string") {
      if (typeof b !== "string") return -1;
      const named: string = a;
      const other: string = b;
      return named < other ? -1 : named > other ? 1 : 0;
    }
    if (typeof b === "string") return 1;
    const x = this.keyNumbers.get(a)!;
    const y = this.keyNumbers.get(b)!;
    if (x === y) return 0;
    const read = this.keptOrder(x, y, true);
    if (read !== 0) return read;
    const spelledA = this.keyOf(a);
    const spelledB = this.keyOf(b);
    return spelledA < spelledB ? -1 : spelledA > spelledB ? 1 : 0;
  }

  // Which of the keys numbered `a` and `b` sorts first once spelled out, read from the keys as
  // they are kept, or 0 where only spelling them out tells. Both are read while they hold the same
  // text and the same numbers, which spell alike, to the first place they differ: two characters
  // settle it, two numbers are settled by their own keys, and a type's number spells a brace
  // first. `closed` says a brace follows each, which settles a key ending where the other goes on.
  private keptOrder(a: usize, b: usize, closed: boolean): i64 {
    if (a === 0 || b === 0) return 0;
    const x = this.keyTexts[a - 1]!;
    const y = this.keyTexts[b - 1]!;
    const xParts = this.keyParts[a - 1]!;
    const yParts = this.keyParts[b - 1]!;
    const xLength = x.length;
    const yLength = y.length;
    let i: usize = 0;
    let j: usize = 0;
    while (i < xLength && j < yLength) {
      const c = x.charCodeAt(i);
      const d = y.charCodeAt(j);
      const cNumber = xParts && c === 1;
      const dNumber = yParts && d === 1;
      if (!cNumber && !dNumber) {
        if (c !== d) return c < d ? -1 : 1;
        i += 1;
        j += 1;
        continue;
      }
      if (cNumber && dNumber) {
        const [n, nEnd] = numberAt(x, i);
        const [m, mEnd] = numberAt(y, j);
        const type = x.charCodeAt(nEnd) === 2;
        if (type !== (y.charCodeAt(mEnd) === 2)) return 0;
        if (n !== m) return this.keptOrder(n, m, type);
        i = nEnd + 1;
        j = mEnd + 1;
        continue;
      }
      // A type's number against a character: the number spells a brace first.
      const end = cNumber ? numberAt(x, i)[1] : numberAt(y, j)[1];
      if ((cNumber ? x : y).charCodeAt(end) !== 2) return 0;
      const other = cNumber ? d : c;
      if (other === 123) return 0;
      return 123 < other === cNumber ? -1 : 1;
    }
    const xEnded = i === xLength;
    if (!closed || xEnded === (j === yLength)) return 0;
    // The brace closing the key that ended against what the other goes on with.
    const longer = xEnded ? y : x;
    const at = xEnded ? j : i;
    let next = longer.charCodeAt(at);
    if ((xEnded ? yParts : xParts) && next === 1) {
      if (longer.charCodeAt(numberAt(longer, at)[1]) !== 2) return 0;
      next = 123;
    }
    if (next === 125) return 0;
    return 125 < next === xEnded ? -1 : 1;
  }

  // A string that is the same exactly when two types are, spelled out afresh each time it is
  // asked for, tens of kilobytes for a union of objects: `keyId` is the one to key a table by, and
  // this the one for text that is emitted.
  keyOf(t: Type): string {
    if (typeof t === "string") return t;
    let out: string[] = ["{"];
    this.spell(this.keyNumbers.get(t)!, out);
    out.push("}");
    return out.join("");
  }

  // Every type, by the short key `keyId` gives it.
  typesByKey(): Map<string, Type> {
    let out = new Map<string, Type>();
    for (const [t, n] of this.keyNumbers) out.set(`#${n}`, t);
    return out;
  }

  // What each type lowers to, for those that aren't lowered already.
  loweredTypes(this: Mut<this>): TypeMap<Type, Type> {
    let all: Type[] = [];
    for (const t of this.keyNumbers.keys()) all.push(t);
    let out = new TypeMap<Type, Type>();
    for (const t of all) {
      const low = this.lower(t);
      if (low !== t) out.set(t, low);
    }
    return out;
  }

  // A short string that is the same exactly when `keyOf` is: the number of the type's key. It
  // follows the order types are made in, so it is never part of what is emitted.
  keyId(t: Type): string {
    return typeof t === "string" ? t : `#${this.keyNumbers.get(t)!}`;
  }

  // Expands a function type's tuple-typed rest parameter into its positional parameters,
  // preserving any trailing array rest element on the tuple.
  expandFunctionRest(
    this: Mut<this>,
    names: Ref<string[]>,
    params: Type[],
    rest: boolean,
  ): { names: string[]; params: Type[]; rest: boolean } {
    if (!rest || params.length === 0)
      return { names: names.slice(), params, rest };
    const last = params[params.length - 1]!;
    const lowered = this.lower(last);
    if (!this.isTuple(lowered)) return { names: names.slice(), params, rest };
    const tuple = lowered as ObjectType;
    if (this.tailOf(tuple).length > 0)
      return { names: names.slice(), params, rest };
    const tr = this.rec(tuple);
    let outNames: string[] = names.slice(0, -1);
    let outParams: Type[] = params.slice(0, -1);
    const baseName = names[names.length - 1]!;
    const elems = this.elementsOf(tuple);
    const req = tr.required ?? elems.length;
    for (let i: usize = 0; i < elems.length; i++) {
      outNames.push(i >= req ? `${baseName}${i}?` : `${baseName}${i}`);
      outParams.push(elems[i]!);
    }
    if (tr.rest !== undefined) {
      outNames.push(baseName);
      outParams.push(this.arrayType(tr.rest));
      return { names: outNames, params: outParams, rest: true };
    }
    return { names: outNames, params: outParams, rest: false };
  }

  // `[A, B]`: laid out as an object of fields `0` and `1`, but a type of its own.
  // A readonly one, `readonly [A, B]`, has every position a readonly field.
  tupleType(
    this: Mut<this>,
    elements: Type[],
    required: usize = elements.length,
    rest?: Type,
    readonly = false,
    tail: Type[] = [],
  ): ObjectType {
    const after =
      tail.length > 0 ? `|${tail.map((t) => this.part(t)).join(",")}` : "";
    const key = `${readonly ? "readonly " : ""}tuple ${elements.map((t) => this.part(t)).join(",")}${required < elements.length ? `?${required}` : ""}${rest === undefined ? "" : `...${this.part(rest)}`}${after}`;
    let t = this.interned.get(key);
    if (t === undefined) {
      let fields: Field[] = elements.map((type, i): Field =>
        readonly
          ? { name: String(i), type, readonly: true }
          : { name: String(i), type },
      );
      if (rest !== undefined)
        fields.push(
          readonly
            ? { name: "...", type: this.arrayType(rest), readonly: true }
            : { name: "...", type: this.arrayType(rest) },
        );
      for (let i: usize = 0; i < tail.length; i++) {
        const name = `-${tail.length - i}`;
        fields.push(
          readonly
            ? { name, type: tail[i]!, readonly: true }
            : { name, type: tail[i]! },
        );
      }
      const shape = this.objectType(fields);
      let rec: ObjectRecord = {
        kind: "object",
        fields: this.rec(shape).fields.map((f) => ({ ...f })),
        tuple: true,
        shape,
      };
      if (readonly) rec.readonly = true;
      t = this.made<ObjectType>(rec, key, true);
      if (required < elements.length || rest !== undefined) {
        let tr = this.rec(t);
        if (required < elements.length) tr.required = required;
        if (rest !== undefined) tr.rest = rest;
        this.setRec(t, tr);
      }
      this.interned.set(key, t);
    }
    return t;
  }

  readonlyTuple(t: ObjectType): boolean {
    const r = this.rec(t);
    return (
      r.readonly === true ||
      (r.fields.length > 0 && r.fields[0]!.readonly === true)
    );
  }

  // `t.length` as a type: the count of a tuple with neither optional nor rest elements, which
  // only then is known while compiling.
  tupleLength(this: Mut<this>, t: ObjectType): Type {
    const r = this.rec(t);
    return r.required === undefined && r.rest === undefined && r.match !== true
      ? this.literalType(BigInt(r.fields.length))
      : "usize";
  }

  // A readonly tuple's writable twin; any other type as it is.
  writable(this: Mut<this>, t: Type): Type {
    if (!this.isTuple(t) || !this.readonlyTuple(t as ObjectType)) return t;
    const { required, rest } = this.rec(t as ObjectType);
    const elements = this.elementsOf(t as ObjectType);
    const req = required ?? elements.length;
    const tail = this.tailOf(t as ObjectType);
    return this.tupleType(elements, req, rest, false, tail);
  }

  // `readonly [A, B]`: the tuple with its positions read-only.
  readonlyOf(this: Mut<this>, t: ObjectType): ObjectType {
    const { required, rest } = this.rec(t);
    const elements = this.elementsOf(t);
    const req = required ?? elements.length;
    const tail = this.tailOf(t);
    return this.tupleType(elements, req, rest, true, tail);
  }

  // The same tuple shape over mapped elements and rest.
  retuple(
    this: Mut<this>,
    t: ObjectType,
    elements: Type[],
    rest: Type | undefined,
    tail: Type[],
  ): ObjectType {
    const { required } = this.rec(t);
    const req = required ?? elements.length;
    return this.tupleType(elements, req, rest, this.readonlyTuple(t), tail);
  }

  // What `re.exec(s)` gives when it matches: the whole match and each capture, a capture that
  // may not take part being `string | null`, then where the match starts, the string matched, and,
  // when the pattern names groups, an object of them. Under the `d` flag `indices` holds the
  // same shape again with each part's UTF-16 `[start, end]` in place of its text.
  matchType(this: Mut<this>, t: RegexType): ObjectType {
    const key = `match ${this.keyText(t)}`;
    let found = this.interned.get(key);
    if (found === undefined) {
      if (this.rec(t).any === true) {
        const maybe = this.unionType(["string", "null"]);
        const fields: Field[] = [
          { name: "0", type: "string" },
          { name: "...", type: this.arrayType(maybe) },
          { name: "index", type: "i64" },
          { name: "input", type: "string" },
        ];
        const shape = this.objectType(fields);
        found = this.made<ObjectType>(
          {
            kind: "object",
            fields: this.rec(shape).fields.map((f) => ({ ...f })),
            tuple: true,
            match: true,
            rest: maybe,
            shape,
          },
          key,
        );
        this.interned.set(key, found);
        return found;
      }
      let fields: Field[] = [
        ...this.matchParts(t, "string"),
        { name: "index", type: "i64" },
        { name: "input", type: "string" },
      ];
      if (this.rec(t).flags.includes("d")) {
        const pair = this.tupleType(["i64", "i64"]);
        const parts = this.matchParts(t, pair);
        const indicesShape = this.objectType(parts);
        const indicesKey = `indices ${this.keyText(t)}`;
        const indices = this.made<ObjectType>(
          {
            kind: "object",
            fields: this.rec(indicesShape).fields.map((f) => ({ ...f })),
            tuple: true,
            match: true,
            shape: indicesShape,
          },
          indicesKey,
        );
        this.interned.set(indicesKey, indices);
        fields.push({ name: "indices", type: indices });
      }
      const shape = this.objectType(fields);
      found = this.made<ObjectType>(
        {
          kind: "object",
          fields: this.rec(shape).fields.map((f) => ({ ...f })),
          tuple: true,
          match: true,
          shape,
        },
        key,
      );
      this.interned.set(key, found);
    }
    return found;
  }

  // A match's numbered parts and, when the pattern names groups, its `groups`, each part a
  // `part`, or `part | null` where its group may not take part.
  private matchParts(this: Mut<this>, t: RegexType, part: Type): Field[] {
    const maybe = this.unionType([part, "null"]);
    const { captures } = this.rec(t);
    const names = [
      ...new Set(
        captures.flatMap((c): string[] =>
          c.name === undefined ? [] : [c.name],
        ),
      ),
    ];
    // A name shared by groups in different alternatives holds whichever took part.
    const named = names.map((name): Field => {
      const groups = captures.filter((c) => c.name === name);
      return {
        name,
        type: groups.length === 1 && !groups[0]!.optional ? part : maybe,
      };
    });
    const groupsField: Field[] =
      named.length > 0
        ? [{ name: "groups", type: this.objectType(named) }]
        : [];
    return [
      { name: "0", type: part },
      ...captures.map((c, i): Field => ({
        name: String(i + 1),
        type: c.optional ? maybe : part,
      })),
      ...groupsField,
    ];
  }

  objectType(
    this: Mut<this>,
    fields: Field[],
    declared = false,
    frozen = false,
    version?: string,
    strict = false,
  ): ObjectType {
    const sorted = fields.toSorted((a, b) =>
      a.name < b.name ? -1 : a.name > b.name ? 1 : 0,
    );
    // A nested key is braced, so `{ a: { x }; y }` and `{ a: { x; y } }` get different keys.
    const body = sorted
      .map(
        (f) =>
          `${f.readonly === true ? "readonly " : ""}${JSON.stringify(f.name)}${f.optional !== undefined ? `?${f.optional}` : ""}:${this.part(f.type)}`,
      )
      .join(",");
    const baseKey = frozen ? `frozen ${body}` : body;
    const strictKey = strict ? `strict ${baseKey}` : baseKey;
    const key =
      version !== undefined
        ? `version ${JSON.stringify(version)} ${strictKey}`
        : strictKey;
    let t = this.interned.get(key);
    if (t === undefined) {
      // Its fields are its own, so no other type holds one of them.
      let rec: ObjectRecord = {
        kind: "object",
        fields: sorted.map((f) => ({ ...f })),
      };
      if (frozen) rec.readonly = true;
      if (version !== undefined) rec.version = version;
      if (strict) rec.strict = true;
      t = this.made<ObjectType>(rec, key, true);
      this.interned.set(key, t);
    }
    if (!this.orderLocked.has(t) && (declared || !this.fieldOrders.has(t))) {
      if (fields.some((f, i) => f.name !== sorted[i as usize]!.name)) {
        this.fieldOrders.set(
          t,
          fields.map((f) => f.name),
        );
        let at = new Map<string, i64>();
        for (let i = 0; i < fields.length; i++)
          at.set(fields[i]!.name, i as i64);
        this.fieldIndexes.set(t, at);
      } else if (declared) {
        this.fieldOrders.delete(t);
        this.fieldIndexes.delete(t);
      }
    }
    if (declared) this.orderLocked.add(t);
    return t;
  }

  // An object type carrying a `@version` identity distinct from unversioned objects of the same
  // shape, preserving its declared field order and readonly flag while lowering to the plain shape.
  versionedObject(this: Mut<this>, t: ObjectType, version: string): ObjectType {
    const r = this.rec(t);
    const ordered = this.inDeclaredOrder(
      t,
      r.fields.map((f) => ({ ...f })),
    );
    return this.objectType(
      ordered,
      this.orderLocked.has(t),
      r.readonly === true,
      version,
      r.strict === true,
    );
  }

  // An object type marked `@json.strict`, distinct from non-strict objects of the same shape,
  // preserving its declared field order, readonly flag, and version while lowering to the plain shape.
  strictObject(this: Mut<this>, t: ObjectType): ObjectType {
    const r = this.rec(t);
    const ordered = this.inDeclaredOrder(
      t,
      r.fields.map((f) => ({ ...f })),
    );
    return this.objectType(
      ordered,
      this.orderLocked.has(t),
      r.readonly === true,
      r.version,
      true,
    );
  }

  // The order an object type's fields were declared in, where it isn't sorted by name as the
  // object is laid out; JSON writes keys in it, as JavaScript writes an object's.
  // ponytail: one order per interned shape, the first declared spelling; two declared types
  // spelling one shape in different orders both write the first's. Key orders by spelling if that
  // matters.
  private fieldOrders = new TypeMap<ObjectType, string[]>();
  // Each name's place in `fieldOrders`' order, so sorting by it doesn't search the order.
  private fieldIndexes = new TypeMap<ObjectType, Map<string, i64>>();
  // Object shapes whose field order came from a type declaration, so literals can't overwrite it.
  private orderLocked = new TypeSet<ObjectType>();

  declaredOrder(t: Type): string[] | undefined {
    if (this.kindOf(t) !== "object") return undefined;
    const order = this.fieldOrders.get(t as ObjectType);
    return order === undefined ? undefined : order.slice();
  }

  // Fields mapped from `t`'s, put in the order `t`'s were declared, so a type derived from it
  // keeps that order.
  inDeclaredOrder(t: Type, fields: Field[]): Field[] {
    if (this.kindOf(t) !== "object") return fields;
    const at = this.fieldIndexes.get(t as ObjectType);
    return at === undefined
      ? fields
      : fields.toSorted(
          (a, b) => (at.get(a.name) ?? -1) - (at.get(b.name) ?? -1),
        );
  }

  // A key that is the same exactly when two types' values have one shape: like `keyOf`, but
  // blind to which fields are marked optional, so `{ a?: T }` and `{ a: T | null }` share one.
  // It is kept short as keys are, a key's number standing where the key would be spelled, so it
  // is for comparing and for keying tables, and never shown. An object's shape reads as the key
  // of an object with those fields and none optional, so it is that key's number: a type holding
  // itself, whose shape is its key, has the shape of an object written like it.
  shapeKey(this: Mut<this>, t: Type): string {
    if (typeof t === "string") return t;
    if (this.ties.has(t)) return this.part(t);
    let found = this.shapeKeys.get(t);
    if (found === undefined) {
      const r = this.rec(t);
      if (r.kind === "object" && r.tuple === true)
        found = `${this.readonlyTuple(t as ObjectType) ? "readonly " : ""}[${this.elementsOf(
          t as ObjectType,
        )
          .map((t) => this.shapeKey(t))
          .join(
            ",",
          )}${r.required === undefined ? "" : `?${r.required}`}${r.rest === undefined ? "" : `...${this.shapeKey(r.rest)}`}${this.tailOf(
          t as ObjectType,
        )
          .map((u) => `,${this.shapeKey(u)}`)
          .join("")}]`;
      else if (r.kind === "object") {
        const fields = r.fields
          .map(
            (f) =>
              `${f.readonly === true ? "readonly " : ""}${JSON.stringify(f.name)}:${this.shapeKey(f.type)}`,
          )
          .join(",");
        found = `\u0001${this.numbered(fields, true)}\u0002`;
      } else if (r.kind === "array")
        found =
          r.typed === "Float16Array"
            ? "Float16Array"
            : `${this.shapeKey(r.element)}[]`;
      else if (r.kind === "fixed")
        found =
          r.simd === true
            ? simdName(r.element, r.size)
            : `FixedArray<${this.shapeKey(r.element)},${r.size}>`;
      else if (r.kind === "map")
        found = r.set
          ? `Set<${this.shapeKey(r.key)}>`
          : `${r.dict === true ? "Dict" : "Map"}<${this.shapeKey(r.key)},${this.shapeKey(r.value)}>`;
      else if (r.kind === "union")
        // Kept past codegen, so it is of the members as written.
        found = `(${(this.reordered.get(t as UnionType) ?? r.members).map((t) => this.shapeKey(this.unboxed(t))).join("|")})`;
      else if (r.kind === "ref")
        found = `${r.mutable ? "mut" : "ref"} ${this.shapeKey(r.to)}${r.life !== undefined ? ` ${r.life}` : ""}`;
      // A type parameter standing for a concrete type has that type's shape.
      else if (r.kind === "param" && r.concrete !== undefined)
        return this.shapeKey(r.concrete);
      else if (r.kind === "class" && r.generic !== undefined)
        found = `${r.generic.name}<${r.generic.args.map((t) => this.shapeKey(t)).join(",")}>`;
      else found = this.part(t);
      this.shapeKeys.set(t, found);
    }
    return found;
  }
  private shapeKeys = new TypeMap<Exclude<Type, string>, string>();

  // A type without the empty value an optional field adds.
  withoutNull(this: Mut<this>, t: Type): Type {
    const r = this.recOf(t);
    return r?.kind === "union"
      ? this.unionType(r.members.filter((m) => m !== "null"))
      : t;
  }

  // A field written `name?: T`: its type holds the empty value, and it remembers whether `?` added it.
  optionalField(this: Mut<this>, name: string, written: Type): Field {
    const r = this.recOf(written);
    const held =
      written === "null" || (r?.kind === "union" && r.members.includes("null"));
    const optional: "held" | "added" = held ? "held" : "added";
    const type = held ? written : this.unionType([written, "null"]);
    return { name, type, optional };
  }

  // Whether a function giving `from` may be called as one giving `to`.
  private givesAs(this: Mut<this>, from: Type, to: Type): boolean {
    return to === "void" || this.resultFits(from, to);
  }

  // Whether a method giving `from` may stand for one giving `to`. One giving nothing has no result
  // to read, so it isn't one giving `undefined`.
  resultFits(this: Mut<this>, from: Type, to: Type): boolean {
    return (
      this.fits(from, to) &&
      (this.lower(from) === "void") === (this.lower(to) === "void")
    );
  }

  // Whether a value of `from` fits where `to` is declared: the same type, or an object or
  // instance with at least the fields of the object type `to`, each fitting in turn.
  private assumed = new Set<string>();
  private fitSettled = new Map<string, boolean>();
  private fitTrue: string[] = [];

  // Whether every value of `a` is already a value of `b` with the same representation.
  private subsumedBy(a: Type, b: Type): boolean {
    if (a === b) return false;
    if (a === "never") return true;
    if (typeof a === "string") return false;
    const ra = this.recRef(a);
    if (ra.kind === "literal") return this.baseOf(a as LiteralType) === b;
    if (ra.kind === "pattern") return b === "string";
    if (ra.kind === "brand" && ra.refine !== undefined)
      return ra.base === b || this.subsumedBy(ra.base, b);
    if (ra.kind === "array" && typeof b !== "string") {
      const rb = this.recRef(b);
      return (
        rb.kind === "array" &&
        (ra.typed === "Float16Array") === (rb.typed === "Float16Array") &&
        this.subsumedBy(ra.element, rb.element)
      );
    }
    return false;
  }

  // Whether what points at a `from`, or gives one, may point at a `to` or give one: both are
  // stored alike, and each value of the first is one of the second, so an `i64` isn't read as a
  // refinement of one. A mutable one takes the reverse too, since what is written through it goes
  // back to the first.
  pointsAs(this: Mut<this>, from: Type, to: Type, mutable = false): boolean {
    return (
      this.lower(from) === this.lower(to) &&
      this.fits(from, to) &&
      (!mutable ||
        (this.fits(to, from) && this.unlocks(from, to) === undefined))
    );
  }

  // Whether what a place holds, `own`, is laid out as it is read, yet isn't any value of the type
  // it is read as: a refinement, a brand or a pattern read as its base.
  heldApart(this: Mut<this>, own: Type, read: Type): boolean {
    return (
      (this.holdsBrand(own) || this.holdsPattern(own)) &&
      this.lower(own) === this.lower(read) &&
      !this.fits(read, own)
    );
  }

  private apart = new TypeMap<ParamType, boolean>();

  // Whether a type parameter's argument holds a field with a refinement, a brand or a pattern the
  // parameter's bound reads without it.
  keepsApart(this: Mut<this>, t: Type): boolean {
    const r = this.recOf(t);
    if (r?.kind !== "param" || r.concrete === undefined) return false;
    const known = this.apart.get(t as ParamType);
    if (known !== undefined) return known;
    const own = this.unfold(r.concrete);
    const keeps = this.holdsBrand(own) || this.holdsPattern(own);
    const bound = r.bound === undefined ? undefined : this.recOf(r.bound);
    const found =
      typeof own === "string"
        ? false
        : bound?.kind !== "object" && bound?.kind !== "interface"
          ? keeps
          : bound.fields.some((f) => {
              const held = this.field(own, f.name)?.type;
              return (
                held !== undefined &&
                (this.holdsBrand(held) || this.holdsPattern(held)) &&
                !this.fits(f.type, held)
              );
            });
    this.apart.set(t as ParamType, found);
    return found;
  }

  // What a type parameter in an instance stands for, or any other type itself.
  paramTarget(t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.recRef(t);
    return r.kind === "param" && r.concrete !== undefined ? r.concrete : t;
  }

  // Whether `t` has a built-in `.length` property of type `usize`: strings (including string
  // literals and template patterns), growable arrays (including typed arrays), tuples (not regex
  // match results), and fixed arrays.
  hasBuiltinLength(this: Ref<this>, t: Type): boolean {
    if (t === "string") return true;
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    if (r.kind === "brand") return this.hasBuiltinLength(r.base);
    if (r.kind === "pattern") return true;
    if (r.kind === "literal")
      return typeof r.value === "string" && r.owner === undefined;
    if (r.kind === "array" || r.kind === "fixed") return true;
    return r.kind === "object" && r.tuple === true && r.match !== true;
  }

  // Whether a type with a built-in `.length: usize` satisfies a non-tuple object type `to`:
  // `to` must declare a `length` field that `usize` fits, and any other fields must be optional.
  private fitsBuiltinLength(this: Mut<this>, from: Type, to: Type): boolean {
    if (!this.hasBuiltinLength(from)) return false;
    if (this.kindOf(to) !== "object" || this.isTuple(to)) return false;
    const fields = this.rec(to as ObjectType).fields;
    let sawLength = false;
    for (const f of fields) {
      if (f.name === "length") {
        if (!this.fits("usize", f.type)) return false;
        sawLength = true;
        continue;
      }
      if (!(
        this.isOption(f.type) ||
        (f.optional !== undefined &&
          f.optional !== "undefined" &&
          (this.isUnknown(f.type) || this.lower(f.type) === "null"))
      ))
        return false;
    }
    return sawLength;
  }

  fits(this: Mut<this>, from: Type, to: Type): boolean {
    if (this.isPoison(from) || this.isPoison(to)) return true;
    if (from === to && this.kindOf(to) !== "param") return true;
    // A string literal fits a pattern it matches; a pattern is a string. Both are strings once
    // lowered, so this comes first.
    const source = this.paramTarget(from);
    const target = this.paramTarget(to);
    if (source !== target && this.kindOf(target) === "pattern") {
      const fr = this.recOf(source);
      if (fr?.kind === "union")
        return fr.members.every((m) => this.fits(m, target));
      return (
        fr?.kind === "literal" &&
        typeof fr.value === "string" &&
        fr.owner === undefined &&
        this.textFits(fr.value, target)
      );
    }
    // In an instance, a type parameter and the concrete type it stands for are one value.
    if (
      from === to ||
      this.sameLowered(from, to) ||
      from === "never" ||
      this.sameCallable(from, to)
    )
      return true;
    // `undefined` is the one value `void` has where a type parameter stands for it.
    if (from === "null" && target === "void") return true;
    if (from === "void" && target === "null") return true;
    if (this.kindOf(to) === "param") {
      const tr = this.recRef(to as ParamType);
      if (
        (this.unrunning > 0 || (tr.kind === "param" && tr.within === true)) &&
        this.foundAs.get(to as ParamType)?.includes(from) === true
      )
        return true;
    }
    // Each branch copies only the record it reads, and only once it knows the kind: every branch
    // calls back into `fits` or `lower`, so neither record can be read in place across it.
    const fk = this.kindOf(from);
    const tk = this.kindOf(to);
    if (this.isUnknown(target)) return this.storesUnknown(from);
    // So does a value of a type parameter fit as what it stands for, a literal as its base type.
    if (fk === "param") {
      const concrete = this.paramTarget(from);
      if (concrete !== from && this.fits(concrete, to)) return true;
    }
    // A future fits the `Promise<T>` describing it, as an async function's result.
    if (
      tk === "interface" &&
      this.promised.has(to as InterfaceType) &&
      fk === "future"
    ) {
      const fr = this.rec(from as FutureType);
      const thrown = this.promiseErrors.get(to as InterfaceType);
      return (
        (fr.throws === undefined ||
          (thrown !== undefined && this.fits(fr.throws, thrown))) &&
        this.pointsAs(fr.gives, this.promised.get(to as InterfaceType)!)
      );
    }
    // A `Promise<T>` fits a `Promise<T> throws E` whose error type covers what it throws.
    if (
      tk === "interface" &&
      fk === "interface" &&
      this.promised.has(to as InterfaceType) &&
      this.promised.has(from as InterfaceType)
    ) {
      const fromThrown = this.promiseErrors.get(from as InterfaceType);
      const toThrown = this.promiseErrors.get(to as InterfaceType);
      return (
        (fromThrown === undefined ||
          (toThrown !== undefined && this.fits(fromThrown, toThrown))) &&
        this.pointsAs(
          this.promised.get(from as InterfaceType)!,
          this.promised.get(to as InterfaceType)!,
        )
      );
    }
    // A reference reads the value where it lives, so it fits only a reference to the same type;
    // a mutable one also lends itself as shared. Lifetimes are checked on their own.
    // A reference into a recursive type's block is one to the type it stands for.
    if (tk === "ref") {
      if (fk !== "ref") return false;
      const fr = this.recRef(from as RefType);
      const tr = this.recRef(to as RefType);
      if (fr.kind !== "ref" || tr.kind !== "ref") return false;
      const fm = fr.mutable;
      const ft = fr.to;
      const tm = tr.mutable;
      const tt = tr.to;
      return (fm || !tm) && this.pointsAs(this.unfold(ft), tt, tm);
    }
    // Any regex is a `RegExp`; all of them are the same pointer to a program.
    if (to === ANY_REGEX) {
      if (fk === "regex") return true;
      if (fk !== "param") return false;
      const fr = this.recRef(from as ParamType);
      return fr.kind === "param" && this.kindOf(fr.bound) === "regex";
    }
    // A `MutPtr<T>` may be used as a `Ptr<T>`, as Rust's `*mut T` coerces to `*const T`.
    if (tk === "pointer") {
      if (fk !== "pointer") return false;
      const fr = this.recRef(from as PointerType);
      const tr = this.recRef(to as PointerType);
      if (fr.kind !== "pointer" || tr.kind !== "pointer") return false;
      const fm = fr.mutable;
      const ft = fr.to;
      const tm = tr.mutable;
      const tt = tr.to;
      return (fm || !tm) && this.pointsAs(ft, tt, tm);
    }
    // A recursive type is the type it stands for. Its type holds it again, so a pair being
    // compared is taken to fit while its parts are.
    // A union holding the recursive type itself takes it as it is.
    if (tk === "union" && this.unionHas(to as UnionType, from)) return true;
    if (fk === "recursive" || tk === "recursive") {
      const pair = `${this.keyId(from)} ${this.keyId(to)}`;
      if (this.assumed.has(pair)) return true;
      const known = this.fitSettled.get(pair);
      if (known !== undefined) return known;
      const tentative = this.fitTrue.length;
      this.assumed.add(pair);
      let ok = false;
      try {
        ok = this.fits(this.unfold(from), this.unfold(to));
      } finally {
        this.assumed.delete(pair);
        if (this.assumed.size === 0) {
          this.fitSettled.clear();
          this.fitTrue.length = 0;
        } else if (ok) {
          this.fitSettled.set(pair, true);
          this.fitTrue.push(pair);
        } else {
          while (this.fitTrue.length > tentative)
            this.fitSettled.delete(this.fitTrue.pop()!);
          this.fitSettled.set(pair, false);
        }
      }
      return ok;
    }
    // A brand fits one of the same kind whose tag its tag fits, as `Brand<usize, "A">` fits
    // `Brand<usize, string>`; its base fits only a loose one.
    if (tk === "brand") {
      const tr = this.recRef(to as BrandType);
      if (tr.kind !== "brand") return false;
      const trBase = tr.base;
      const trUnit = tr.unit === undefined;
      const trRefine = tr.refine === undefined;
      const trField = tr.field;
      const trLoose = tr.loose === true;
      const trTag = tr.tag;
      if (fk === "brand") {
        const fr = this.recRef(from as BrandType);
        if (fr.kind !== "brand") return false;
        const frBase = fr.base;
        const frUnit = fr.unit === undefined;
        const frRefine = fr.refine === undefined;
        const frField = fr.field;
        const frLoose = fr.loose === true;
        const frTag = fr.tag;
        return (
          frBase === trBase &&
          frUnit === trUnit &&
          frRefine === trRefine &&
          frField === trField &&
          (!frLoose || trLoose) &&
          this.fits(frTag, trTag)
        );
      }
      return (
        trLoose &&
        (from === trBase ||
          (fk === "literal" &&
            !this.enumMember(from) &&
            this.baseOf(from as LiteralType) === trBase))
      );
    }
    if (tk === "union") {
      if (fk === "union")
        return this.membersOf(from).every((m) => this.fits(m, to));
      return this.membersOf(to).some((m) => this.fits(from, m));
    }
    // A union fits where every member it may hold does, as an enum fits an i64.
    // One holding several callables has no call of its own, so it fits no function type.
    if (fk === "union")
      return (
        tk !== "function" && this.membersOf(from).every((m) => this.fits(m, to))
      );
    if (fk === "brand") {
      const fr = this.recRef(from as BrandType);
      const base = fr.kind === "brand" ? fr.base : from;
      return this.fits(base, to);
    }
    if (fk === "pattern")
      return to === "string" || this.fitsBuiltinLength(from, to);
    if (fk === "literal")
      return (
        this.baseOf(from as LiteralType) === to ||
        this.fitsBuiltinLength(from, to)
      );
    // A closure fits a function type taking the same parameters, or the first of them, and
    // returning what it returns, or anything when it returns nothing.
    // A parameter of a function type fits through its signature.
    if (tk === "function") {
      const tr = this.rec(to as FunctionType);
      const fp = fk === "param" ? this.rec(from as ParamType) : undefined;
      const given =
        fp !== undefined &&
        fp.bound !== undefined &&
        this.kindOf(fp.bound) === "function"
          ? (fp.concrete ?? fp.bound)
          : from;
      // A stored callable fits by the function type it was written as.
      const g = this.recOf(given);
      const fn = g?.kind === "dyn" ? this.callableOf.get(g.of) : undefined;
      const callable = fn !== undefined;
      const sig = this.recOf(fn !== undefined ? fn : given);
      // A stored callable's call passes all its parameters, so it takes exactly as many.
      if (
        callable &&
        sig?.kind === "function" &&
        sig.params.length !== tr.params.length
      )
        return false;
      // What it throws fits what the type throws, and one throwing nothing fits any.
      const throws =
        sig?.kind === "closure" || sig?.kind === "function"
          ? sig.throws
          : undefined;
      const caught =
        throws === undefined ||
        (tr.throws !== undefined && this.fits(throws, tr.throws));
      // A rest parameter is filled by the call, so one fits only another where both take every parameter.
      const gathers =
        (sig?.kind === "closure" || sig?.kind === "function") &&
        sig.rest === true;
      if (
        sig !== undefined &&
        (sig.kind === "closure" || sig.kind === "function") &&
        (gathers ||
          (sig.params.length === tr.params.length && tr.params.length > 0)) &&
        gathers !== (tr.rest === true)
      )
        return false;
      // Only a class named as a value fits a constructor type, and it fits nothing else.
      if (
        (sig?.kind === "closure" || sig?.kind === "function") &&
        (sig.construct === true) !== (tr.construct === true)
      )
        return false;
      return (
        (sig?.kind === "closure" || sig?.kind === "function") &&
        (gathers
          ? sig.params.length
          : leastArgs(sig.names, sig.params.length)) <= tr.params.length &&
        sig.params.every(
          (p, i) =>
            i >= (tr.params.length as i64) ||
            this.sameKept(p, tr.params[i as usize]!) ||
            this.sameCallable(p, tr.params[i as usize]!),
        ) &&
        this.givesAs(sig.returns, tr.returns) &&
        caught
      );
    }
    if (fk === "ref") return false;
    // A tuple fits only a tuple of its length, element by element, or an object type
    // satisfied by its built-in `length`.
    if (this.isTuple(from) || this.isTuple(to)) {
      if (!this.isTuple(from) || !this.isTuple(to))
        return this.fitsBuiltinLength(from, to);
      const a = this.rec(from as ObjectType);
      const b = this.rec(to as ObjectType);
      // A tuple fits one of its shape, giving at least the elements that one requires.
      const shaped =
        a.fields.length === b.fields.length &&
        (a.rest === undefined) === (b.rest === undefined) &&
        this.tailOf(from as ObjectType).length ===
          this.tailOf(to as ObjectType).length;
      return (
        shaped &&
        (a.required ?? a.fields.length) >= (b.required ?? b.fields.length) &&
        b.fields.every((f) =>
          this.fits(this.field(from as ObjectType, f.name)!.type, f.type),
        )
      );
    }
    if (fk === "variant" && tk === "variant")
      return this.sameVariant(from as VariantType, to as VariantType);
    if (this.fitsBuiltinLength(from, to)) return true;
    // An interface is satisfied by members, which only the checker can look up.
    if (typeof from === "string" || tk !== "object" || fk === "interface")
      return false;
    // A type parameter fits through its bound's fields, as any instance of it would.
    // A value may leave out a field whose type is an Option, unless it has a method or accessor of
    // that name, which would be lost without a word.
    return this.rec(to as ObjectType).fields.every((f) => {
      const found = this.field(from, f.name);
      // An optional `unknown` or `null` holds null when left out, as its `| null` is part of it.
      if (found === undefined)
        return (
          (this.isOption(f.type) ||
            (f.optional !== undefined &&
              f.optional !== "undefined" &&
              (this.isUnknown(f.type) || this.lower(f.type) === "null"))) &&
          !this.hasMember(from, f.name)
        );
      return (
        (found.access ?? "public") === "public" && this.fits(found.type, f.type)
      );
    });
  }

  private shedding = new Map<string, boolean>();

  // Whether a value of `from` made a `to` loses a field `to` doesn't have, at any depth. A type
  // parameter has its bound's fields, so an instance answers as its definition did.
  sheds(this: Mut<this>, from: Type, to: Type): boolean {
    if (from === to) return false;
    const a = this.declaredShape(from);
    const b = this.declaredShape(to);
    if (
      a === b ||
      typeof b === "string" ||
      (typeof a === "string" && !this.hasBuiltinLength(a))
    )
      return false;
    const pair = `${this.keyId(a)} ${this.keyId(b)}`;
    // A pair met again inside itself loses nothing more, and one answered keeps its answer until the
    // outermost call ends.
    const known = this.shedding.get(pair);
    if (known !== undefined) return known;
    const outermost = this.shedding.size === 0;
    this.shedding.set(pair, false);
    const lost = this.shedsPart(a, b);
    if (outermost) this.shedding.clear();
    else this.shedding.set(pair, lost);
    return lost;
  }

  private declaredShape(t: Type): Type {
    const r = this.recOf(t);
    if (r?.kind === "param")
      return r.bound !== undefined ? this.declaredShape(r.bound) : t;
    return r?.kind === "brand" ? this.declaredShape(r.base) : this.unfold(t);
  }

  private shedsPart(this: Mut<this>, from: Type, to: Type): boolean {
    const fk = this.kindOf(from);
    const tk = this.kindOf(to);
    if (fk === "union")
      return this.membersOf(from).some((m) => this.sheds(m, to));
    if (tk === "union") {
      const into = this.membersOf(to).filter((m) => this.fits(from, m));
      return into.length > 0 && into.every((m) => this.sheds(from, m));
    }
    if (fk === "array" && tk === "array")
      return this.sheds(
        this.rec(from as ArrayType).element,
        this.rec(to as ArrayType).element,
      );
    if (tk !== "object") return false;
    // An instance made an object loses its class, whatever fields it keeps.
    if (fk === "class" || fk === "interface") return true;
    if (this.hasBuiltinLength(from) && !this.isTuple(to)) return true;
    if (fk !== "object") return false;
    return this.rec(from as ObjectType)
      .fields.slice()
      .some((f) => {
        const held = this.field(to as ObjectType, f.name)?.type;
        return held === undefined || this.sheds(f.type, held);
      });
  }

  // Why `from` doesn't fit `to`: the parts `fits` turned on to say so, outermost first, each a
  // catalog key and its arguments. Run only once `fits` has said no, so the success path pays
  // nothing; `fits` reads only the types, so taking its branches again reaches the same part.
  // Empty when no one part is to blame.
  whyNot(this: Mut<this>, from: Type, to: Type): FitReason[] {
    let steps: FitReason[] = [];
    let a = from;
    let b = to;
    // Bounded, as a recursive type can lead back to a pair already walked.
    while (steps.length < 8) {
      const step = this.failedPart(a, b);
      if (step === undefined) break;
      steps.push({ key: step.key, args: step.args });
      if (step.from === undefined || step.to === undefined) break;
      a = step.from!;
      b = step.to!;
    }
    return steps;
  }

  // The part of `from` that keeps it from fitting `to`, in the order `fits` checks its branches,
  // with the pair to look into next when that part is itself a type that doesn't fit.
  private failedPart(
    this: Mut<this>,
    from: Type,
    to: Type,
  ): FitStep | undefined {
    if (this.fits(from, to)) return undefined;
    const target = this.paramTarget(to);
    const fk = this.kindOf(from);
    const tk = this.kindOf(to);
    if (this.kindOf(target) === "pattern")
      return fk === "union" ? this.failedMember(from, target) : undefined;
    if (
      fk === "param" ||
      tk === "ref" ||
      tk === "pointer" ||
      tk === "brand" ||
      to === ANY_REGEX ||
      this.isUnknown(target)
    )
      return undefined;
    if (tk === "interface" && fk === "future") return undefined;
    if (fk === "recursive" || tk === "recursive")
      return this.failedPart(this.unfold(from), this.unfold(to));
    if (tk === "union") {
      if (fk === "union") return this.failedMember(from, to);
      // A value of one kind goes into the one member of that kind, if the union has just one.
      const close: Type[] =
        fk === undefined || fk === "literal"
          ? []
          : this.membersOf(to).filter((m) => this.kindOf(m) === fk);
      const shapes = this.membersOf(to).filter(
        (m) => this.kindOf(m) === "object",
      );
      if (close.length === 0 && fk === "class" && shapes.length === 1)
        return {
          key: "fit.unionClosest",
          args: [this.show(to), this.show(from), this.show(shapes[0]!)],
          from,
          to: shapes[0]!,
        };
      if (close.length !== 1)
        return { key: "fit.unionNone", args: [this.show(to), this.show(from)] };
      return {
        key: "fit.unionClosest",
        args: [this.show(to), this.show(from), this.show(close[0]!)],
        from,
        to: close[0]!,
      };
    }
    if (fk === "union") return this.failedMember(from, to);
    if (fk === "brand" || fk === "pattern" || fk === "literal")
      return undefined;
    if (tk === "function") return this.failedCallable(from, to);
    // A callable a variable stores is held as a Dyn of its function type.
    if (tk === "dyn") {
      const fn = this.callableOf.get(this.rec(to as DynType).of);
      if (fn !== undefined) return this.failedCallable(from, fn);
    }
    if (this.isTuple(from) && this.isTuple(to)) {
      const a = this.rec(from as ObjectType);
      const b = this.rec(to as ObjectType);
      // A rest tuple's elements aren't its fields one for one, so no element is named.
      if (a.rest !== undefined || b.rest !== undefined) return undefined;
      if (a.fields.length !== b.fields.length)
        return {
          key: "fit.tupleLength",
          args: [
            this.show(from),
            `${a.fields.length}`,
            this.show(to),
            `${b.fields.length}`,
          ],
        };
      for (const f of b.fields) {
        const given = this.field(from as ObjectType, f.name)!.type;
        if (!this.fits(given, f.type))
          return {
            key: "fit.element",
            args: [f.name, this.show(given), this.show(to), this.show(f.type)],
            from: given,
            to: f.type,
          };
      }
      return undefined;
    }
    if (typeof from === "string") return undefined;
    if (tk === "object" && fk !== "interface") {
      const wanted = this.rec(to as ObjectType).fields;
      for (const f of wanted) {
        const found = this.field(from, f.name);
        if (found === undefined) {
          if (this.hasMember(from, f.name))
            return {
              key: this.hasMethod(from, f.name)
                ? "fit.fieldMethod"
                : "fit.fieldAccessor",
              args: [f.name, this.show(from), this.show(to)],
            };
          if (
            this.isOption(f.type) ||
            (f.optional !== undefined &&
              f.optional !== "undefined" &&
              (this.isUnknown(f.type) || this.lower(f.type) === "null"))
          )
            continue;
          return {
            key: "fit.fieldMissing",
            args: [this.show(from), f.name, this.show(to)],
          };
        }
        if ((found.access ?? "public") !== "public")
          return {
            key: "fit.fieldPrivate",
            args: [f.name, found.access!, this.show(to)],
          };
        if (!this.fits(found.type, f.type))
          return {
            key: "fit.field",
            args: [
              f.name,
              this.show(found.type),
              this.show(to),
              this.show(f.type),
            ],
            from: found.type,
            to: f.type,
          };
      }
      return undefined;
    }
    // Arrays, maps and a generic class's instances fit only one made of the same types.
    const fr = this.rec(from);
    const tr = this.recOf(to);
    if (
      fr.kind === "array" &&
      tr?.kind === "array" &&
      this.lower(fr.element) !== this.lower(tr.element)
    ) {
      if (
        (this.holdsRecursive(fr.element) || this.holdsRecursive(tr.element)) &&
        this.fits(fr.element, tr.element) &&
        this.fits(tr.element, fr.element)
      )
        return {
          key: "fit.recursiveContainer",
          args: [this.show(fr.element), this.show(to)],
          from: fr.element,
          to: tr.element,
        };
      return {
        key: "fit.arrayElements",
        args: [this.show(fr.element), this.show(to), this.show(tr.element)],
        from: fr.element,
        to: tr.element,
      };
    }
    if (fr.kind === "map" && tr?.kind === "map" && fr.set === tr.set) {
      if (this.lower(fr.key) !== this.lower(tr.key))
        return {
          key: "fit.mapKeys",
          args: [this.show(fr.key), this.show(to), this.show(tr.key)],
          from: fr.key,
          to: tr.key,
        };
      if (this.lower(fr.value) !== this.lower(tr.value)) {
        if (
          (this.holdsRecursive(fr.value) || this.holdsRecursive(tr.value)) &&
          this.fits(fr.value, tr.value) &&
          this.fits(tr.value, fr.value)
        )
          return {
            key: "fit.recursiveContainer",
            args: [this.show(fr.value), this.show(to)],
            from: fr.value,
            to: tr.value,
          };
        return {
          key: "fit.mapValues",
          args: [this.show(fr.value), this.show(to), this.show(tr.value)],
          from: fr.value,
          to: tr.value,
        };
      }
    }
    if (
      fr.kind === "class" &&
      tr?.kind === "class" &&
      fr.generic !== undefined &&
      tr.generic !== undefined &&
      fr.generic.name === tr.generic.name &&
      fr.generic.args.length === tr.generic.args.length
    ) {
      const ga = fr.generic.args;
      const gb = tr.generic.args;
      for (let i: usize = 0; i < ga.length; i++) {
        if (this.lower(ga[i]!) !== this.lower(gb[i]!)) {
          if (
            (this.holdsRecursive(ga[i]!) || this.holdsRecursive(gb[i]!)) &&
            this.fits(ga[i]!, gb[i]!) &&
            this.fits(gb[i]!, ga[i]!)
          )
            return {
              key: "fit.recursiveContainer",
              args: [this.show(ga[i]!), this.show(to)],
              from: ga[i]!,
              to: gb[i]!,
            };
          return {
            key: "fit.typeArgument",
            args: [
              `${i + 1}`,
              this.show(ga[i]!),
              this.show(to),
              this.show(gb[i]!),
            ],
            from: ga[i]!,
            to: gb[i]!,
          };
        }
      }
    }
    return undefined;
  }

  // The first member of the union `from` that doesn't fit `to`.
  private failedMember(
    this: Mut<this>,
    from: Type,
    to: Type,
  ): FitStep | undefined {
    const members = this.membersOf(from);
    for (const m of members)
      if (!this.fits(m, to))
        return {
          key: "fit.member",
          args: [this.show(m), this.show(to)],
          from: m,
          to,
        };
    return undefined;
  }

  // The parameter count, parameter, return or throws that keeps a callable from fitting the
  // function type `to`, read as `fits` reads the callable's signature.
  private failedCallable(
    this: Mut<this>,
    from: Type,
    to: Type,
  ): FitStep | undefined {
    const tr = this.rec(to as FunctionType);
    const fp =
      this.kindOf(from) === "param" ? this.rec(from as ParamType) : undefined;
    const given =
      fp !== undefined &&
      fp.bound !== undefined &&
      this.kindOf(fp.bound) === "function"
        ? (fp.concrete ?? fp.bound)
        : from;
    const g = this.recOf(given);
    const fn = g?.kind === "dyn" ? this.callableOf.get(g.of) : undefined;
    const sig = this.recOf(fn !== undefined ? fn : given);
    if (
      sig === undefined ||
      (sig.kind !== "closure" && sig.kind !== "function")
    )
      return undefined;
    if (sig.params.length > tr.params.length)
      return {
        key: "fit.paramCount",
        args: [`${sig.params.length}`, this.show(to), `${tr.params.length}`],
      };
    for (let i: usize = 0; i < sig.params.length; i++) {
      const p = sig.params[i]!;
      const q = tr.params[i]!;
      if (!this.sameKept(p, q) && !this.sameCallable(p, q))
        return {
          key: "fit.param",
          args: [`${i + 1}`, this.show(p), this.show(to), this.show(q)],
        };
    }
    if (!this.givesAs(sig.returns, tr.returns))
      return {
        key: "fit.returns",
        args: [this.show(sig.returns), this.show(to), this.show(tr.returns)],
        from: sig.returns,
        to: tr.returns,
      };
    const throws = sig.throws;
    if (throws === undefined) return undefined;
    if (tr.throws === undefined)
      return {
        key: "fit.throwsNothing",
        args: [this.show(throws!), this.show(to)],
      };
    if (!this.fits(throws!, tr.throws!))
      return {
        key: "fit.throws",
        args: [this.show(throws!), this.show(to), this.show(tr.throws!)],
        from: throws!,
        to: tr.throws!,
      };
    return undefined;
  }

  // A union's members, copied out of its record; none for any other type.
  private membersOf(t: Type): Type[] {
    if (typeof t === "string") return [];
    const r = this.recRef(t);
    return r.kind === "union" ? r.members.slice() : [];
  }

  refTo(t: RefType): Type {
    const r = this.recRef(t);
    return r.kind === "ref" ? r.to : "never";
  }

  refMutable(t: RefType): boolean {
    const r = this.recRef(t);
    return r.kind === "ref" && r.mutable;
  }

  // Whether a literal is an enum's member.
  private enumMember(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    return r.kind === "literal" && r.owner !== undefined;
  }

  // Whether a container type itself is marked read-only (as by `Object.freeze`).
  isReadonlyContainer(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.recRef(t);
    if (r.kind === "array" || r.kind === "fixed" || r.kind === "map")
      return r.readonly === true;
    if (r.kind === "object" && r.tuple === true)
      return (
        r.readonly === true ||
        (r.fields.length > 0 && r.fields[0]!.readonly === true)
      );
    return false;
  }

  private frozenRecursive = new TypeMap<RecursiveType, RecursiveType>();
  private frozenRecursiveOrigin = new TypeMap<RecursiveType, RecursiveType>();

  // `Object.freeze(x)`'s type: every object property, tuple element, array, fixed array and
  // map/set/dictionary marked read-only recursively, stopping on recursive cycles.
  deepReadonly(this: Mut<this>, t: Type): Type {
    let visiting = new TypeSet<Type>();
    return this.deepReadonlyOf(t, visiting);
  }

  private deepReadonlyOf(
    this: Mut<this>,
    t: Type,
    visiting: Mut<TypeSet<Type>>,
  ): Type {
    if (typeof t === "string") return t;
    const r = this.rec(t);
    if (r.kind === "recursive") {
      const rec = t as RecursiveType;
      if (this.frozenRecursiveOrigin.has(rec)) return t;
      const cached = this.frozenRecursive.get(rec);
      if (cached !== undefined) return cached;
      const back = this.recursiveType(`Readonly<${r.name}>`, r.args.slice());
      this.frozenRecursive.set(rec, back);
      this.frozenRecursiveOrigin.set(back, rec);
      let innerVisiting = new TypeSet<Type>();
      const of =
        typeof r.of === "string"
          ? r.of
          : this.deepReadonlyInner(r.of, innerVisiting);
      let br = this.rec(back);
      br.of = of;
      if (r.boxed === true) br.boxed = true;
      this.setRec(back, br);
      return back;
    }
    const tied = this.ties.get(t);
    if (tied !== undefined) {
      const existing = this.frozenRecursive.get(tied);
      if (existing !== undefined) return existing;
      if (!visiting.has(t)) {
        const tr = this.rec(tied);
        const back = this.recursiveType(
          `Readonly<${tr.name}>`,
          tr.args.slice(),
        );
        this.frozenRecursive.set(tied, back);
        this.frozenRecursiveOrigin.set(back, tied);
        const of = this.deepReadonlyInner(t, visiting);
        let br = this.rec(back);
        br.of = of;
        this.setRec(back, br);
        return of;
      }
    }
    if (visiting.has(t)) return t;
    return this.deepReadonlyInner(t, visiting);
  }

  private deepReadonlyInner(
    this: Mut<this>,
    t: Exclude<Type, string>,
    visiting: Mut<TypeSet<Type>>,
  ): Type {
    const r = this.rec(t);
    if (r.kind === "param")
      return r.concrete !== undefined
        ? this.deepReadonlyOf(r.concrete, visiting)
        : t;
    if (r.kind === "ref") {
      visiting.add(t);
      const to = this.deepReadonlyOf(r.to, visiting);
      visiting.delete(t);
      return !r.mutable && to === r.to ? t : this.refType(to, false, r.life);
    }
    if (r.kind === "array") {
      visiting.add(t);
      const element = this.deepReadonlyOf(r.element, visiting);
      visiting.delete(t);
      return r.readonly === true && element === r.element
        ? t
        : this.arrayType(element, r.typed, true);
    }
    if (r.kind === "fixed") {
      visiting.add(t);
      const element = this.deepReadonlyOf(r.element, visiting);
      visiting.delete(t);
      return r.readonly === true && element === r.element
        ? t
        : this.fixedType(element, r.size, r.simd === true, true);
    }
    if (r.kind === "map") {
      visiting.add(t);
      const key = this.deepReadonlyOf(r.key, visiting);
      const value = r.set ? r.value : this.deepReadonlyOf(r.value, visiting);
      visiting.delete(t);
      return r.readonly === true && key === r.key && value === r.value
        ? t
        : this.mapType(key, value, r.set, r.dict, true);
    }
    if (r.kind === "union") {
      visiting.add(t);
      const members = r.members.map((m) => this.deepReadonlyOf(m, visiting));
      visiting.delete(t);
      if (members.every((m, i) => m === r.members[i as usize])) return t;
      return this.unionType(members);
    }
    if (r.kind === "object" && r.match === true) return t;
    if (r.kind === "object" && r.tuple === true) {
      visiting.add(t);
      const elements = this.elementsOf(t as ObjectType).map((e) =>
        this.deepReadonlyOf(e, visiting),
      );
      const rest =
        r.rest === undefined
          ? undefined
          : this.deepReadonlyOf(r.rest, visiting);
      const tail = this.tailOf(t as ObjectType).map((e) =>
        this.deepReadonlyOf(e, visiting),
      );
      const req = r.required ?? elements.length;
      visiting.delete(t);
      return this.tupleType(elements, req, rest, true, tail);
    }
    if (r.kind === "object") {
      visiting.add(t);
      let fields: Field[] = [];
      for (const f of r.fields) {
        let kept = copyField(f);
        kept.readonly = true;
        kept.type = this.deepReadonlyOf(f.type, visiting);
        fields.push(kept);
      }
      visiting.delete(t);
      const ordered = this.inDeclaredOrder(t, fields);
      return this.objectType(
        ordered,
        this.orderLocked.has(t as ObjectType),
        true,
      );
    }
    if (r.kind === "class") {
      if (this.isFrozenType(t)) return t;
      visiting.add(t);
      let fields: Field[] = [];
      for (const f of this.fieldsOf(t)) {
        if (f.access !== undefined && f.access !== "public") continue;
        let kept = copyField(f);
        kept.readonly = true;
        kept.type = this.deepReadonlyOf(f.type, visiting);
        fields.push(kept);
      }
      visiting.delete(t);
      return this.objectType(fields, true, true);
    }
    return t;
  }

  // Whether `Object.isFrozen` is statically true for values of `t`: primitives and immutable
  // value kinds, or containers and objects whose structure is deeply read-only.
  isFrozenType(t: Type): boolean {
    let visiting = new TypeSet<Type>();
    return this.isFrozenTypeOf(t, visiting);
  }

  private isFrozenTypeOf(t: Type, visiting: Mut<TypeSet<Type>>): boolean {
    if (typeof t === "string") return true;
    if (visiting.has(t)) return true;
    const r = this.recRef(t);
    if (
      r.kind === "literal" ||
      r.kind === "pattern" ||
      r.kind === "brand" ||
      r.kind === "function" ||
      r.kind === "closure" ||
      r.kind === "regex"
    )
      return true;
    if (r.kind === "param") {
      if (r.concrete !== undefined)
        return this.isFrozenTypeOf(r.concrete, visiting);
      if (r.bound !== undefined) return this.isFrozenTypeOf(r.bound, visiting);
      return false;
    }
    if (r.kind === "ref")
      return !r.mutable && this.isFrozenTypeOf(r.to, visiting);
    if (r.kind === "recursive") {
      visiting.add(t);
      const ok = this.isFrozenTypeOf(r.of, visiting);
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "union") {
      visiting.add(t);
      const ok = r.members.every((m) => this.isFrozenTypeOf(m, visiting));
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "array" || r.kind === "fixed") {
      if (r.readonly !== true) return false;
      visiting.add(t);
      const ok = this.isFrozenTypeOf(r.element, visiting);
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "map") {
      if (r.readonly !== true) return false;
      visiting.add(t);
      const ok =
        this.isFrozenTypeOf(r.key, visiting) &&
        (r.set || this.isFrozenTypeOf(r.value, visiting));
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "object" && r.tuple === true) {
      const ro =
        r.readonly === true ||
        (r.fields.length > 0 && r.fields[0]!.readonly === true);
      if (!ro) return false;
      visiting.add(t);
      let ok = true;
      for (const f of r.fields) {
        if (!this.isFrozenTypeOf(f.type, visiting)) {
          ok = false;
          break;
        }
      }
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "object") {
      if (r.fields.length === 0) return r.readonly === true;
      visiting.add(t);
      let ok = true;
      for (const f of r.fields) {
        if (f.readonly !== true || !this.isFrozenTypeOf(f.type, visiting)) {
          ok = false;
          break;
        }
      }
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "class") {
      const fields = this.fieldsOf(t);
      if (fields.length === 0) return false;
      visiting.add(t);
      let ok = true;
      for (const f of fields) {
        if (f.readonly !== true || !this.isFrozenTypeOf(f.type, visiting)) {
          ok = false;
          break;
        }
      }
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "interface") {
      if (r.fields.length === 0) return false;
      visiting.add(t);
      let ok = true;
      for (const f of r.fields) {
        if (f.readonly !== true || !this.isFrozenTypeOf(f.type, visiting)) {
          ok = false;
          break;
        }
      }
      visiting.delete(t);
      return ok;
    }
    if (r.kind === "variant") {
      visiting.add(t);
      let ok = true;
      for (const f of r.fields) {
        if (!this.isFrozenTypeOf(f.type, visiting)) {
          ok = false;
          break;
        }
      }
      visiting.delete(t);
      return ok;
    }
    return false;
  }

  // A field, by its path, that a value of `from` holds read-only but `to` lets be written: lent
  // mutably as a `to`, it could be changed. A readonly field only fits a writable one by copy.
  unlocks(
    this: Mut<this>,
    from: Type,
    to: Type,
    path = "",
  ): string | undefined {
    from = this.paramTarget(from);
    to = this.paramTarget(to);
    if (from === to || typeof to === "string") return undefined;
    let seen = new Set<string>();
    return this.unlocksOf(from, to, path, seen);
  }

  private unlocksOf(
    this: Mut<this>,
    from: Type,
    to: Type,
    path: string,
    seen: Mut<Set<string>>,
  ): string | undefined {
    from = this.paramTarget(from);
    to = this.paramTarget(to);
    if (from === to || typeof to === "string") return undefined;
    if (
      this.hasBuiltinLength(from) &&
      this.kindOf(to) === "object" &&
      !this.isTuple(to)
    ) {
      const trObj = this.recRef(to as ObjectType);
      if (trObj.kind === "object") {
        for (const f of trObj.fields) {
          if (f.name === "length" && f.readonly !== true)
            return `${path}${f.name}`;
        }
      }
      return undefined;
    }
    if (typeof from === "string") return undefined;
    const pair = `${idOf(from)} ${idOf(to)}`;
    if (seen.has(pair)) return undefined;
    seen.add(pair);
    const fr = this.rec(from);
    const tr = this.rec(to);
    if (fr.kind === "recursive" || tr.kind === "recursive")
      return this.unlocksOf(this.unfold(from), this.unfold(to), path, seen);
    if (fr.kind === "ref" && tr.kind === "ref") {
      if (!fr.mutable && tr.mutable) return path === "" ? "value" : path;
      return this.unlocksOf(fr.to, tr.to, path, seen);
    }
    if (
      (fr.kind === "interior" && tr.kind === "interior") ||
      (fr.kind === "shared" && tr.kind === "shared") ||
      (fr.kind === "block" &&
        tr.kind === "block" &&
        fr.which === "Channel" &&
        tr.which === "Channel")
    )
      return this.unlocksOf(fr.of, tr.of, path, seen);
    if (fr.kind === "array" && tr.kind === "array") {
      if (fr.readonly === true && tr.readonly !== true)
        return path === "" ? "elements" : path;
      return this.unlocksOf(
        fr.element,
        tr.element,
        path === "" ? "elements." : `${path}elements.`,
        seen,
      );
    }
    if (fr.kind === "fixed" && tr.kind === "fixed") {
      if (fr.readonly === true && tr.readonly !== true)
        return path === "" ? "elements" : path;
      return this.unlocksOf(
        fr.element,
        tr.element,
        path === "" ? "elements." : `${path}elements.`,
        seen,
      );
    }
    if (fr.kind === "map" && tr.kind === "map" && fr.set === tr.set) {
      if (fr.readonly === true && tr.readonly !== true)
        return path === "" ? "entries" : path;
      const keyHit = this.unlocksOf(
        fr.key,
        tr.key,
        path === "" ? "keys." : `${path}keys.`,
        seen,
      );
      if (keyHit !== undefined) return keyHit;
      if (!fr.set)
        return this.unlocksOf(
          fr.value,
          tr.value,
          path === "" ? "values." : `${path}values.`,
          seen,
        );
      return undefined;
    }
    if (fr.kind === "union") {
      for (const m of fr.members) {
        if (tr.kind === "union") {
          if (this.unionHas(to as UnionType, m)) continue;
          for (const tm of tr.members) {
            if (!this.fits(m, tm)) continue;
            const hit = this.unlocksOf(m, tm, path, seen);
            if (hit !== undefined) return hit;
          }
        } else {
          const hit = this.unlocksOf(m, to, path, seen);
          if (hit !== undefined) return hit;
        }
      }
      return undefined;
    }
    if (tr.kind === "union") {
      for (const tm of tr.members) {
        if (!this.fits(from, tm)) continue;
        const hit = this.unlocksOf(from, tm, path, seen);
        if (hit !== undefined) return hit;
      }
      return undefined;
    }
    if (tr.kind !== "object" && tr.kind !== "interface") return undefined;
    for (const f of tr.fields) {
      const found = this.field(from, f.name);
      if (found === undefined) continue;
      if (found.readonly === true && f.readonly !== true)
        return `${path}${f.name}`;
      const deeper = this.unlocksOf(
        found.type,
        f.type,
        `${path}${f.name}.`,
        seen,
      );
      if (deeper !== undefined) return deeper;
    }
    if (
      fr.kind === "object" &&
      fr.tuple === true &&
      tr.kind === "object" &&
      tr.tuple === true &&
      this.readonlyTuple(from as ObjectType) &&
      !this.readonlyTuple(to as ObjectType)
    )
      return path === "" ? "elements" : path;
    return undefined;
  }

  // The instance each closure, future and generator type is made for: what tells it apart from
  // others of its signature, which show alike.
  madeFor = new TypeMap<Exclude<Type, string>, string>();
  // How `console.log` prints each closure, as Node does inside its brackets: `Function: f`.
  functionLabels = new TypeMap<ClosureType, string>();

  // `show`, but with closures, futures and generators anywhere in the type named by the instance
  // each is made for, for naming what is generated for a type the same way in every program.
  described(this: Mut<this>, t: Type): string {
    return this.showMode(t, true);
  }

  // How a type reads in a diagnostic, as TypeScript would print it.
  show(t: Type): string {
    return this.showMode(t, false);
  }

  private showMode(t: Type, describing: boolean): string {
    if (t === "f64") return "number";
    if (typeof t === "string") return t;
    if (describing && this.madeFor.has(t)) return this.madeFor.get(t)!;
    // A type holding itself is shown by its name.
    const tied = this.ties.get(t);
    if (tied !== undefined)
      return describing
        ? `part of ${this.rec(tied).name}`
        : this.rec(tied).name;
    const r = this.recRef(t);
    if (r.kind === "literal" && r.owner !== undefined)
      return `${r.owner.enum}.${r.owner.member}`;
    if (r.kind === "literal")
      return typeof r.value === "string"
        ? JSON.stringify(r.value)
        : literalText(r.value);
    if (r.kind === "pattern") {
      const text = (q: string) =>
        q
          .replaceAll("\\", "\\\\")
          .replaceAll("`", "\\`")
          .replaceAll("${", "\\${");
      return `\`${r.quasis.map((q, i) => (i === 0 ? text(q) : `\${${this.showMode(r.holes[(i - 1) as usize]!, describing)}}${text(q)}`)).join("")}\``;
    }
    if (r.kind === "union")
      return (
        r.name ??
        (this.reordered.get(t as UnionType) ?? r.members)
          .map((m) => this.showMode(m, describing))
          .join(" | ")
      );
    if (r.kind === "brand" && r.refine !== undefined)
      return `${this.showMode(r.base, describing)} & ${refinementText(r.refine)}`;
    if (r.kind === "brand")
      return r.field !== undefined
        ? `${this.showMode(r.base, describing)} & { ${r.field}${r.loose === true ? "?" : ""}: ${this.showMode(r.tag, describing)} }`
        : `${r.unit !== undefined ? "Unit" : "Brand"}<${this.showMode(r.base, describing)}, ${this.showMode(r.tag, describing)}>`;
    if (r.kind === "ref")
      return `${r.mutable ? "Mut" : "Ref"}<${this.showMode(r.to, describing)}>`;
    if (r.kind === "pointer")
      return `${r.mutable ? "MutPtr" : "Ptr"}<${this.showMode(r.to, describing)}>`;
    if (r.kind === "regex") return "RegExp";
    if (r.kind === "array" && r.typed !== undefined)
      return r.readonly === true ? `readonly ${r.typed}` : r.typed;
    if (r.kind === "array")
      return r.readonly === true
        ? `readonly ${this.showArray(r.element, describing)}`
        : this.showArray(r.element, describing);
    if (r.kind === "fixed") {
      const base =
        r.simd === true
          ? simdName(r.element, r.size)
          : `FixedArray<${this.showMode(r.element, describing)}, ${r.size}>`;
      return r.readonly === true ? `readonly ${base}` : base;
    }
    if (r.kind === "map")
      return r.set
        ? `${r.readonly === true ? "ReadonlySet" : "Set"}<${this.showMode(r.key, describing)}>`
        : r.dict === true
          ? `{ ${r.readonly === true ? "readonly " : ""}[key: string]: ${this.showMode(r.value, describing)} }`
          : `${r.readonly === true ? "ReadonlyMap" : "Map"}<${this.showMode(r.key, describing)}, ${this.showMode(r.value, describing)}>`;
    if (r.kind === "generator")
      return `${r.async === true ? "Async" : ""}Generator<${this.showMode(r.yields, describing)}${r.returns !== undefined ? `, ${this.showMode(r.returns, describing)}` : ""}>${r.throws !== undefined ? ` throws ${this.showMode(r.throws, describing)}` : ""}`;
    if (r.kind === "future")
      return `Promise<${this.showMode(r.gives, describing)}>${r.throws !== undefined ? ` throws ${this.showMode(r.throws, describing)}` : ""}${describing ? ` ${r.name}(${r.frame.map((f) => this.showMode(f.type, describing)).join(", ")})` : ""}`;
    if (r.kind === "interior")
      return `${r.which}<${this.showMode(r.of, describing)}>`;
    if (r.kind === "shared")
      return `${r.which}<${this.showMode(r.of, describing)}>`;
    // A JS handle shows the shape its declaration gives it.
    // A package's shape is shown by the name the package gives it, not the one linking gave it.
    if (r.kind === "block")
      return r.which === "Channel" || r.which === "Held"
        ? `${r.which}<${this.showMode(r.of, describing)}>`
        : r.which === "JsValue" && r.of !== "void"
          ? this.showMode(r.of, describing).replace(/-fsh\d+/g, "")
          : r.which;
    if (r.kind === "dyn")
      return !describing &&
        (this.callableOf.has(r.of) || this.promised.has(r.of))
        ? (r.shown ?? this.rec(r.of).name)
        : `Dyn<${this.rec(r.of).name}>`;
    if (r.kind === "recursive" && r.boxed === true)
      return `${describing ? "boxed " : ""}${this.showMode(r.of, describing)}`;
    if (r.kind === "recursive" && describing) return `recursive ${r.name}`;
    if (r.kind === "handle")
      return `${r.joined !== undefined ? "Promise" : "JoinHandle"}<${this.showMode(r.gives, describing)}>${r.throws !== undefined ? ` throws ${this.showMode(r.throws, describing)}` : ""}`;
    if (r.kind === "function" || r.kind === "closure")
      return this.showSignature(r);
    if (r.kind !== "object") return r.name;
    if (r.match === true && !describing)
      return r.fields.some((f) => f.name === "index")
        ? "RegExpExecArray"
        : "RegExpIndicesArray";
    if (r.tuple === true && r.match !== true) {
      const req = r.required ?? r.fields.length;
      const elems = this.elementsOf(t as ObjectType).map((e, i) => {
        if ((i as usize) < req) return this.showMode(e, describing);
        return `${this.showWithoutNull(e, describing)}?`;
      });
      let restPart: string[] = [];
      if (r.rest !== undefined)
        restPart = [
          `...${this.showArray(r.rest, describing)}`,
          ...this.tailOf(t as ObjectType).map((u) =>
            this.showMode(u, describing),
          ),
        ];
      return `${this.readonlyTuple(t as ObjectType) ? "readonly " : ""}[${[...elems, ...restPart].join(", ")}]`;
    }
    const verPrefix =
      describing && r.version !== undefined ? `@version(${r.version}) ` : "";
    const strictPrefix =
      describing && r.strict === true ? `@json.strict ` : "";
    const prefix = `${verPrefix}${strictPrefix}`;
    if (r.fields.length === 0)
      return `${prefix}${r.readonly === true ? "Readonly<{}>" : "{}"}`;
    const name = (n: string) => (plainName(n) ? n : JSON.stringify(n));
    return `${prefix}{ ${r.fields
      .map((f) => {
        const shown =
          f.optional === "added"
            ? this.showWithoutNull(f.type, describing)
            : this.showMode(f.type, describing);
        return `${f.readonly === true ? "readonly " : ""}${name(f.name)}${f.optional !== undefined && f.optional !== "undefined" ? "?" : ""}: ${shown}`;
      })
      .join("; ")} }`;
  }

  // How a type reads without its `null`, as showing `withoutNull(t)` would, making no type.
  private showWithoutNull(t: Type, describing: boolean): string {
    const r = this.recOf(t);
    if (r?.kind !== "union") return this.showMode(t, describing);
    let rest: Type[] = [];
    for (const m of r.members) if (m !== "null") rest.push(m);
    if (rest.length === 1) return this.showMode(rest[0]!, describing);
    const made = this.unions.get(
      `union ${rest.map((m) => this.part(m)).join("|")}`,
    );
    if (made !== undefined) return this.showMode(made, describing);
    return rest.map((m) => this.showMode(m, describing)).join(" | ");
  }

  // How an array of `e` reads, as showing `arrayType(e)` would, making no type.
  private showArray(e: Type, describing: boolean): string {
    const er = this.recOf(e);
    const wrap =
      er !== undefined &&
      ((er.kind === "union" && er.name === undefined) ||
        er.kind === "function" ||
        er.kind === "closure" ||
        (er.kind === "dyn" && this.callableOf.has(er.of)));
    return wrap
      ? `(${this.showMode(e, describing)})[]`
      : `${this.showMode(e, describing)}[]`;
  }

  // Highest `TypeId` currently interned in this typing arena (or `FIRST_ID - 1` when empty).
  typeCount(this: Ref<this>): usize {
    return this.arena.length + FIRST_ID - 1;
  }

  // Copies all type records interned strictly after `baseTypeId` (returned by `typeCount()`).
  recordsFrom(this: Ref<this>, baseTypeId: usize): TypeRecord[] {
    let out: TypeRecord[] = [];
    const start: usize = baseTypeId + 1 >= FIRST_ID ? baseTypeId + 1 - FIRST_ID : 0;
    for (let i: usize = start; i < this.arena.length; i++) {
      out.push(copyRecord(this.arena[i]!));
    }
    return out;
  }

  // Independent copy of the type tables for a move-check worker thread, leaving JS-interop error
  // maps empty since move checking never consults them.
  cloneForWorker(this: Ref<this>): Typing {
    let copy = new Typing();
    copy.names = this.names.clone();
    copy.fieldNameIndex = this.fieldNameIndex.clone();
    copy.layoutSeed = this.layoutSeed;
    copy.layoutOrders = this.layoutOrders.clone();
    copy.openWithin = this.openWithin;
    copy.arena = this.arena.clone();
    copy.copyKnown = this.copyKnown.clone();
    copy.mutKnown = this.mutKnown.clone();
    copy.moveKnown = this.moveKnown.clone();
    copy.lateKnown = this.lateKnown.clone();
    copy.changeKnown = this.changeKnown.clone();
    copy.homeKnown = this.homeKnown.clone();
    copy.interiorKnown = this.interiorKnown.clone();
    copy.recursiveKnown = this.recursiveKnown.clone();
    copy.splitKnown = this.splitKnown.clone();
    copy.apartKnown = this.apartKnown.clone();
    copy.classMethods = this.classMethods.clone();
    copy.classAccessors = this.classAccessors.clone();
    copy.openThrows = this.openThrows.clone();
    copy.openReturns = this.openReturns.clone();
    copy.patterns = this.patterns.clone();
    copy.brands = this.brands.clone();
    copy.branded = this.branded.clone();
    copy.holdsOpen = this.holdsOpen.clone();
    copy.holdsUnsure = this.holdsUnsure.clone();
    copy.holdsLooped = this.holdsLooped;
    copy.patterned = this.patterned.clone();
    copy.takesAsked = this.takesAsked.clone();
    copy.interiors = this.interiors.clone();
    copy.shareds = this.shareds.clone();
    copy.dyns = this.dyns.clone();
    copy.callables = this.callables.clone();
    copy.spellings = this.spellings.clone();
    copy.callableOf = this.callableOf.clone();
    copy.jsOptional = this.jsOptional.clone();
    copy.jsError = this.jsError;
    copy.blocks = this.blocks.clone();
    copy.leaves = this.leaves.clone();
    copy.leafOf = this.leafOf.clone();
    copy.handles = this.handles.clone();
    copy.combinedOf = this.combinedOf.clone();
    copy.groups = this.groups.clone();
    copy.groupOf = this.groupOf.clone();
    copy.promises = this.promises.clone();
    copy.promised = this.promised.clone();
    copy.promiseErrors = this.promiseErrors.clone();
    copy.lent = this.lent.clone();
    copy.borrowing = this.borrowing.clone();
    copy.regexes = this.regexes.clone();
    copy.heldBlocks = this.heldBlocks.clone();
    copy.recursiveInstances = this.recursiveInstances.clone();
    copy.recursiveNames = this.recursiveNames.clone();
    copy.needed = this.needed.clone();
    copy.pointers = this.pointers.clone();
    copy.interned = this.interned.clone();
    copy.literals = this.literals.clone();
    copy.unions = this.unions.clone();
    copy.unionWords = this.unionWords.clone();
    copy.structNames = this.structNames.clone();
    copy.structColors = this.structColors.clone();
    copy.structSignatures = this.structSignatures.clone();
    copy.keyIds = this.keyIds.clone();
    copy.keyTexts = this.keyTexts.clone();
    copy.keyParts = this.keyParts.clone();
    copy.keyNumbers = this.keyNumbers.clone();
    copy.memberOrders = this.memberOrders.clone();
    copy.unionMemberSets = this.unionMemberSets.clone();
    copy.membersForCache = this.membersForCache.clone();
    copy.declared = this.declared.clone();
    copy.digests = this.digests.clone();
    copy.generators = this.generators.clone();
    copy.elements = this.elements.clone();
    copy.sent = this.sent.clone();
    copy.returned = this.returned.clone();
    copy.asyncElements = this.asyncElements.clone();
    copy.yieldsNone = this.yieldsNone.clone();
    copy.unsent = this.unsent.clone();
    copy.iterables = this.iterables.clone();
    copy.genericValues = this.genericValues.clone();
    copy.unknownId = this.unknownId;
    copy.poisonId = this.poisonId;
    copy.holding = this.holding.clone();
    copy.refs = this.refs.clone();
    copy.boxes = this.boxes.clone();
    copy.boxedLowered = this.boxedLowered.clone();
    copy.boxing = this.boxing;
    copy.collapsed = this.collapsed.clone();
    copy.reordered = this.reordered.clone();
    copy.pairsKnown = this.pairsKnown.clone();
    copy.fixeds = this.fixeds.clone();
    copy.arrays = this.arrays.clone();
    copy.plainArrays = this.plainArrays.clone();
    copy.awaiting = this.awaiting.clone();
    copy.members = this.members.clone();
    copy.ties = this.ties.clone();
    copy.maps = this.maps.clone();
    copy.variants = this.variants.clone();
    copy.variantIds = this.variantIds.clone();
    copy.hashedEnums = this.hashedEnums.clone();
    copy.refCache = this.refCache.clone();
    copy.lockCallbacks = this.lockCallbacks.clone();
    copy.sharedCallbacks = this.sharedCallbacks.clone();
    copy.rcCallbacks = this.rcCallbacks.clone();
    copy.groupCallbacks = this.groupCallbacks.clone();
    copy.reduceCallbacks = this.reduceCallbacks.clone();
    copy.wrappers = this.wrappers.clone();
    copy.unrunning = this.unrunning;
    copy.asNever = this.asNever;
    copy.readsOthers = this.readsOthers;
    copy.foundAs = this.foundAs.clone();
    copy.lowered = this.lowered.clone();
    copy.writtenFields = this.writtenFields.clone();
    copy.writtenMembers = this.writtenMembers.clone();
    copy.checked = this.checked.clone();
    copy.answered = this.answered.clone();
    copy.combinedChecked = this.combinedChecked.clone();
    copy.leafChecked = this.leafChecked.clone();
    copy.loweredBrands = this.loweredBrands.clone();
    copy.loweredBrandsPatterns = this.loweredBrandsPatterns.clone();
    copy.settled = this.settled.clone();
    copy.classInstances = this.classInstances.clone();
    copy.interfaceInstances = this.interfaceInstances.clone();
    copy.fieldOrders = this.fieldOrders.clone();
    copy.fieldIndexes = this.fieldIndexes.clone();
    copy.orderLocked = this.orderLocked.clone();
    copy.shapeKeys = this.shapeKeys.clone();
    copy.assumed = this.assumed.clone();
    copy.fitSettled = this.fitSettled.clone();
    copy.fitTrue = this.fitTrue.clone();
    copy.apart = this.apart.clone();
    copy.shedding = this.shedding.clone();
    copy.frozenRecursive = this.frozenRecursive.clone();
    copy.frozenRecursiveOrigin = this.frozenRecursiveOrigin.clone();
    copy.madeFor = this.madeFor.clone();
    copy.functionLabels = this.functionLabels.clone();
    return copy;
  }
}

// An instance of a generic class, interface, enum variant or recursive alias that `replaced`
// needed before the checker or resolver had declared it.
export type NeededInstance =
  | { kind: "class"; c: ClassType; args: Type[] }
  | { kind: "interface"; t: InterfaceType; args: Type[] }
  | { kind: "variant"; v: VariantType; args: Type[] }
  | { kind: "recursive"; t: RecursiveType; args: Type[] };

// What `/^[A-Za-z_$][\w$]*$/` tests, by hand: it runs for every field of every object type shown,
// and natively the regex cost more than the rest of showing the type.
function plainName(n: string): boolean {
  if (n.length === 0) return false;
  for (let i: usize = 0; i < n.length; i++) {
    const c = n[i]!;
    const letter =
      (c >= "a" && c <= "z") ||
      (c >= "A" && c <= "Z") ||
      c === "_" ||
      c === "$";
    if (!letter && !(i > 0 && c >= "0" && c <= "9")) return false;
  }
  return true;
}

// The types a record holds that `layOutForCodegen` may lower, in one order.
function laidParts(r: Ref<TypeRecord>): Type[] {
  let out: Type[] = [];
  if (r.kind === "future") {
    out.push(r.gives);
    if (r.throws !== undefined) out.push(r.throws);
    for (const f of r.frame) out.push(f.type);
  } else if (r.kind === "generator") {
    out.push(r.yields);
    if (r.sends !== undefined) out.push(r.sends);
    if (r.returns !== undefined) out.push(r.returns);
    if (r.throws !== undefined) out.push(r.throws);
    for (const f of r.frame) out.push(f.type);
  } else if (r.kind === "closure") {
    out.push(r.returns, ...r.params);
    if (r.throws !== undefined) out.push(r.throws);
  } else if (r.kind === "class") {
    for (const f of r.fields) out.push(f.type);
  } else if (r.kind === "variant") {
    for (const f of r.fields) out.push(f.type);
  } else if (r.kind === "recursive") {
    out.push(r.of);
  } else if (r.kind === "object") {
    for (const f of r.fields) out.push(f.type);
    if (r.rest !== undefined) out.push(r.rest);
  } else if (r.kind === "interface") {
    for (const f of r.fields) out.push(f.type);
    for (const m of r.methods) {
      out.push(m.returns, ...m.params);
      if (m.throws !== undefined) out.push(m.throws);
    }
  } else if (r.kind === "union") out.push(...r.members);
  return out;
}

// An owned copy of a record lent from the arena. A record can only be spread once its kind is
// known, so each kind is spread on its own; the last left is `unknown`'s.
function copyRecord(r: Ref<TypeRecord>): TypeRecord {
  if (r.kind === "object") return { ...r };
  if (r.kind === "class") return { ...r };
  if (r.kind === "interface") return { ...r };
  if (r.kind === "param") return { ...r };
  if (r.kind === "literal") return { ...r };
  if (r.kind === "pattern") return { ...r };
  if (r.kind === "brand") return { ...r };
  if (r.kind === "union") return { ...r };
  if (r.kind === "ref") return { ...r };
  if (r.kind === "closure") return { ...r };
  if (r.kind === "function") return { ...r };
  if (r.kind === "array") return { ...r };
  if (r.kind === "fixed") return { ...r };
  if (r.kind === "map") return { ...r };
  if (r.kind === "variant") return { ...r };
  if (r.kind === "generator") return { ...r };
  if (r.kind === "pointer") return { ...r };
  if (r.kind === "future") return { ...r };
  if (r.kind === "handle") return { ...r };
  if (r.kind === "interior") return { ...r };
  if (r.kind === "shared") return { ...r };
  if (r.kind === "block") return { ...r };
  if (r.kind === "dyn") return { ...r };
  if (r.kind === "regex") return { ...r };
  if (r.kind === "recursive") return { ...r };
  return { ...r };
}

// A Rust type a class names: its crate and its path from the crate's root. Fish moves its values
// between threads, so it must be Send, which the shim asserts, unless it is `local`: declared
// `@rust.local`, it stays in the task that made it, which the runtime keeps on one thread.
export type RustClass = {
  crate: string;
  path: string;
  name: string;
  local: boolean;
};

// The members of a C-like enum whose values all fit C's `int`, as its union holds them, so a
// member's index there is its tag; undefined for any other type. A library's exports take and give
// such an enum as a C enum.
export function cEnumMembers(
  typing: Ref<Typing>,
  t: Type,
): LiteralType[] | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.rec(t);
  if (r.kind !== "union") return undefined;
  let out: LiteralType[] = [];
  for (const m of r.members) {
    if (typeof m === "string") return undefined;
    const l = typing.rec(m);
    if (l.kind !== "literal" || l.owner === undefined || l.owner.of !== t)
      return undefined;
    const v = l.value;
    if (typeof v !== "bigint" || v < -2147483648n || v > 2147483647n)
      return undefined;
    out.push(m as LiteralType);
  }
  return out.length > 0 ? out : undefined;
}
