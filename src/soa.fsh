import {
  type ArrayType,
  type ClassType,
  type Field,
  type Type,
  type Typing,
} from "./typing.fsh";

// Helpers for `@soa` (struct-of-arrays) classes and their columnar array layout.
// An array `T[]` where `T` is a `@soa` class stores one contiguous typed `{ ptr, i64, i64 }`
// column array per stored field of `T`, rather than one contiguous array of `T` structs.

// Unwraps brands and settled type parameters without mutating `typing`.
function unwrapSoaType(typing: Ref<Typing>, t: Type): Type {
  let cur: Type = t;
  while (typeof cur !== "string") {
    const r = typing.recRef(cur);
    if (r.kind === "brand") {
      cur = r.base;
      continue;
    }
    if (r.kind === "param" && r.concrete !== undefined && r.within !== true) {
      cur = r.concrete;
      continue;
    }
    break;
  }
  return cur;
}

// Returns the `@soa` element `ClassType` when `t` is an array of a `@soa` class,
// or `undefined` for all other types.
export function soaElementClass(
  typing: Ref<Typing>,
  t: Type,
): ClassType | undefined {
  const arr = unwrapSoaType(typing, t);
  if (typeof arr === "string") return undefined;
  const ar = typing.recRef(arr);
  if (ar.kind !== "array") return undefined;
  const el = unwrapSoaType(typing, ar.element);
  if (typeof el === "string") return undefined;
  const er = typing.recRef(el);
  if (er.kind === "class" && er.soa === true) return el as ClassType;
  return undefined;
}

// The stored fields of a `@soa` class, in the exact order its columns are laid out.
export function soaFields(typing: Ref<Typing>, cls: ClassType): Field[] {
  return typing.storedFields(cls);
}

// The column index of field `name` in a `@soa` class, or `undefined` if not a field.
export function soaFieldIndex(
  typing: Ref<Typing>,
  cls: ClassType,
  name: string,
): usize | undefined {
  const fields = typing.storedFields(cls);
  for (let i: usize = 0; i < fields.length; i++) {
    if (fields[i]!.name === name) return i;
  }
  return undefined;
}

// LLVM IR struct type for a `@soa` array: one `{ ptr, i64, i64 }` column per stored field.
export function soaLlvm(
  typing: Ref<Typing>,
  cls: ClassType,
  arrayLlvm: string,
): string {
  const n = typing.storedFields(cls).length;
  let cols: string[] = [];
  for (let i: usize = 0; i < n; i++) cols.push(arrayLlvm);
  return `{ ${cols.join(", ")} }`;
}

// The `FieldType[]` array type for column `index` of a `@soa` class.
export function soaColumnType(
  typing: Mut<Typing>,
  cls: ClassType,
  index: usize,
): ArrayType {
  const fields = typing.storedFields(cls);
  return typing.arrayType(fields[index]!.type);
}

// Array methods supported natively on `@soa` arrays.
export const SOA_ARRAY_METHODS = new Set<string>([
  "push",
  "pop",
  "col",
  "reserve",
  "shrinkToFit",
  "reverse",
  "at",
]);
