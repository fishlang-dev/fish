// std:toml: TOML 1.0 read into a typed object. parseToml<T>(text) reads each field of T from the
// key of its name: strings, booleans, integers and floats, arrays, Maps keyed by string, tables as
// object types, and their Options, which a missing key leaves null. Keys T doesn't name are
// ignored. The parser is fishc's own, whose source comes before this in the module, and text
// known while compiling, a literal or std:comptime's readText of a file, is read then.

// The document parseToml<T>(text) is rewritten to read: each read is of the value at a path,
// checked against the type of the field it goes into.
export class TomlDoc {
  root: SpannedValue;

  constructor(root: SpannedValue) {
    this.root = root;
  }

  // The value at `at`, or null when a key on the way is missing. A step into something that isn't
  // a table or an array is an error naming it.
  find(at: Ref<TomlStep[]>): SpannedValue | null throws TomlError {
    return found(this.root, at, 0);
  }

  // The value at `at`, null when it is missing and may be.
  present(
    at: Ref<TomlStep[]>,
    optional: boolean,
  ): SpannedValue | null throws TomlError {
    const v = this.find(at);
    if (v === null && !optional)
      throw new TomlError(`${shownPath(at)}: missing`, 0);
    return v;
  }

  text(at: Ref<TomlStep[]>, optional: boolean): string | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (typeof held === "string") return held;
    if (held instanceof TomlDatetime) return held.text;
    throw mismatch(at, "a string", held);
  }

  integer(
    at: Ref<TomlStep[]>,
    optional: boolean,
    min: i64,
    max: i64,
  ): i64 | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (typeof held === "number" && held >= min && held <= max) return held;
    throw mismatch(at, `an integer from ${min} to ${max}`, held);
  }

  float(at: Ref<TomlStep[]>, optional: boolean): f64 | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (held instanceof TomlFloat) return held.value;
    if (typeof held === "number") return held as f64;
    throw mismatch(at, "a number", held);
  }

  flag(
    at: Ref<TomlStep[]>,
    optional: boolean,
  ): boolean | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (typeof held === "boolean") return held;
    throw mismatch(at, "true or false", held);
  }

  date(at: Ref<TomlStep[]>, optional: boolean): Date | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (held instanceof TomlDatetime) {
      const norm = held.text
        .replace(" ", "T")
        .replace("t", "T")
        .replace("z", "Z");
      const ms = Date.parse(norm);
      if (ms !== undefined) return new Date(ms!);
    }
    throw mismatch(at, "a date-time", held);
  }

  // A table read by `read`, given the table's path.
  table<X>(
    at: Ref<TomlStep[]>,
    optional: boolean,
    read: (v: Ref<TomlDoc>, at: Ref<TomlStep[]>) => X throws TomlError,
  ): X | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (!(held instanceof Map)) throw mismatch(at, "a table", held);
    return read(this, at);
  }

  // An array, each element read by `read`, given the element's path.
  each<X>(
    at: Ref<TomlStep[]>,
    optional: boolean,
    read: (v: Ref<TomlDoc>, at: Ref<TomlStep[]>) => X throws TomlError,
  ): X[] | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (!Array.isArray(held)) throw mismatch(at, "an array", held);
    let out: X[] = [];
    for (let i: i64 = 0; i < (held.length as i64); i++)
      out.push(read(this, [...at, i]));
    return out;
  }

  // A table as a Map, each value read by `read`, given its key's path, in the order written.
  entries<X>(
    at: Ref<TomlStep[]>,
    optional: boolean,
    read: (v: Ref<TomlDoc>, at: Ref<TomlStep[]>) => X throws TomlError,
  ): Map<string, X> | null throws TomlError {
    const v = this.present(at, optional);
    if (v === null) return null;
    const held: Ref<TomlValue> = v!.value;
    if (!(held instanceof Map)) throw mismatch(at, "a table", held);
    let out = new Map<string, X>();
    for (const k of held.keys()) out.set(k, read(this, [...at, k]));
    return out;
  }
}

function found(
  v: Ref<SpannedValue>,
  at: Ref<TomlStep[]>,
  i: usize,
): SpannedValue | null throws TomlError {
  if (i === at.length) return v.clone();
  const step = at[i]!;
  const held: Ref<TomlValue> = v.value;
  if (typeof step === "string") {
    if (!(held instanceof Map))
      throw mismatch(at.slice(0, i as i64), "a table", held);
    const e = held.get(step);
    return e === undefined ? null : found(e.value, at, i + 1);
  }
  if (!Array.isArray(held))
    throw mismatch(at.slice(0, i as i64), "an array", held);
  return step < (held.length as i64)
    ? found(held[step as usize]!, at, i + 1)
    : null;
}

// What parseToml<T>(text) is rewritten to when the text is known only as the program runs: the
// document parsed, then T built from it, a syntax error naming its line and column.
function __parseToml<R>(
  text: string,
  build: (v: Ref<TomlDoc>, at: Ref<TomlStep[]>) => R throws TomlError,
): R throws TomlError {
  let root: Entries = new Map();
  try {
    root = tomlDocument(text);
  } catch (e) {
    throw new TomlError(located(text, e), e.start, e.end);
  }
  const doc = new TomlDoc({ value: root, start: 0, end: text.length });
  return build(doc, []);
}

// T read from TOML text. The checker rewrites each call, so this body never runs.
export function parseToml<T>(text: string): T throws TomlError {
  assert(false, "parseToml<T>(text) is rewritten while compiling");
  while (true) {}
}

// Builder used by the checker's rewrite of toToml(value) so call sites never need TomlOut in scope.
export class TomlBuilder {
  none(): TomlOut {
    return { kind: "null" };
  }

  bool(value: boolean): TomlOut {
    return { kind: "bool", value };
  }

  integer(value: i64): TomlOut {
    return { kind: "number", text: String(value), float: false };
  }

  float(value: f64): TomlOut {
    return { kind: "number", text: tomlFloatText(value), float: true };
  }

  text(value: string): TomlOut {
    return { kind: "string", value };
  }

  date(value: Ref<Date>): TomlOut {
    return { kind: "datetime", text: value.toISOString() };
  }

  datetime(text: string): TomlOut {
    return { kind: "datetime", text };
  }

  list(items: TomlOut[]): TomlOut {
    return { kind: "list", items };
  }

  entry(key: string, value: TomlOut): TomlOutEntry {
    return { key, value };
  }

  table(entries: TomlOutEntry[]): TomlOut {
    return { kind: "table", entries };
  }

  each<X>(items: Ref<X[]>, build: (x: Ref<X>) => TomlOut): TomlOut {
    let out: TomlOut[] = [];
    for (const x of items) out.push(build(x));
    return { kind: "list", items: out };
  }

  entries<X>(
    map: Ref<Map<string, X>>,
    build: (x: Ref<X>) => TomlOut,
  ): TomlOut {
    let out: TomlOutEntry[] = [];
    for (const [k, x] of map.entries()) out.push({ key: k, value: build(x) });
    return { kind: "table", entries: out };
  }

  set<X>(items: Ref<Set<X>>, build: (x: Ref<X>) => TomlOut): TomlOut {
    let out: TomlOut[] = [];
    for (const x of items) out.push(build(x));
    return { kind: "list", items: out };
  }
}

// What toToml(value) is rewritten to: the value converted into a TomlOut tree and formatted by the
// shared TOML 1.0 writer.
function __toToml<T>(
  value: Ref<T>,
  build: (w: Ref<TomlBuilder>, v: Ref<T>) => TomlOut,
): string throws TomlError {
  const w = new TomlBuilder();
  const data = build(w, value);
  return writeToml(data);
}

// A value written as TOML 1.0 text. The checker rewrites each call, so this body never runs.
export function toToml<T>(value: Ref<T>): string throws TomlError {
  assert(false, "toToml(value) is rewritten while compiling");
  while (true) {}
}
