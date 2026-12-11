type JsonValue =
  null | boolean | number | string | JsonValue[] | Map<string, JsonValue>;

// `v.a` on a dynamic Json value: a clone of the object's field, or null where v is no object or
// has no such field.
function __jsonField(v: Ref<JsonValue | null>, key: string): JsonValue {
  if (v instanceof Map) return v.get(key);
  return null;
}

// `v.at(pointer)`: a clone of the value a JSON Pointer (RFC 6901) names, or null where it names
// nothing. An array's index is written in decimal with no leading zero, and `-`, the place past
// its end, names nothing.
function __jsonAt(v: Ref<JsonValue | null>, pointer: string): JsonValue {
  if (pointer === "") return v.clone();
  if (!pointer.startsWith("/")) return null;
  return __jsonStep(v, pointer.slice(1).split("/"), 0);
}

function __jsonStep(
  v: Ref<JsonValue | null>,
  tokens: Ref<string[]>,
  i: usize,
): JsonValue {
  if (i === tokens.length) return v.clone();
  const token = tokens[i]!.replaceAll("~1", "/").replaceAll("~0", "~");
  if (v instanceof Map) return __jsonStep(v.get(token), tokens, i + 1);
  if (Array.isArray(v)) {
    const n = parseInt(token);
    if (n === null || n < 0 || String(n) !== token || n >= (v.length as i64))
      return null;
    return __jsonStep(v[n as usize]!, tokens, i + 1);
  }
  return null;
}
