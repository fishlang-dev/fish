
// The file at the path, relative to the directory holding fish.toml, as UTF-8 text.
export function readText(path: string): string {
  assert(false, "readText runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return path;
}

// The file at the path, relative to the directory holding fish.toml, as its bytes.
export function readBytes(path: string): u8[] {
  assert(false, "readBytes runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return [];
}

// A public field of an object or class type: its name, and its type as a diagnostic shows it.
export type FieldInfo = { name: string; type: string };

// The type's name, as a diagnostic shows it.
export function typeName<T>(): string {
  assert(false, "typeName runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return "";
}

// The public fields of an object or class type: an object's by name, a class's bases' first,
// then its own as declared.
export function fieldsOf<T>(): FieldInfo[] {
  assert(false, "fieldsOf runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return [];
}

// The names of an enum's members, as declared.
export function variantsOf<E>(): string[] {
  assert(false, "variantsOf runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return [];
}
