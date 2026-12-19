type JsonValue =
  null | boolean | number | string | JsonValue[] | Map<string, JsonValue>;
// What `JSON.rawJSON` makes: JSON text `JSON.stringify` writes as it is. As ES2025 has it, the
// text is one number, string, boolean or null with no space around it.
class RawJSON {
  readonly rawJSON: string;
  constructor(text: string) throws JsonError {
    if (
      text === "" ||
      text.startsWith("{") ||
      text.startsWith("[") ||
      text.trim() !== text
    )
      throw new JsonError("Invalid value for JSON.rawJSON");
    JSON.parse(text);
    this.rawJSON = text;
  }
}
function __jsonRawJson(text: string): RawJSON throws JsonError {
  return new RawJSON(text);
}

// `JSON.parse(text, reviver)`'s walk: each value revived after its children and handed to the
// reviver with its key, an array element's its index, the root's "". A stack of frames rather
// than recursion, so the reviver isn't handed on and nesting can't overflow the stack.
type __jsonFrame = {
  key: string;
  leaf: boolean;
  array: boolean;
  value: JsonValue;
  keys: string[];
  items: JsonValue[];
  index: i64;
  current: string;
  list: JsonValue[];
  map: Map<string, JsonValue>;
};
// A frame for `value`, its children held last first, to be popped in order.
function __jsonReviveFrame(key: string, value: JsonValue): __jsonFrame {
  let f: __jsonFrame = {
    key,
    leaf: false,
    array: false,
    value: null,
    keys: [],
    items: [],
    index: 0,
    current: "",
    list: [],
    map: new Map<string, JsonValue>(),
  };
  if (value instanceof Map) {
    let entries = [...value];
    while (entries.length > 0) {
      const [k, x] = entries.pop()!;
      f.keys.push(k);
      f.items.push(x);
    }
  } else if (Array.isArray(value)) {
    f.array = true;
    f.items = value;
    f.items.reverse();
  } else {
    f.leaf = true;
    f.value = value;
  }
  return f;
}
function __jsonRevive(
  value: JsonValue,
  reviver: (key: string, value: JsonValue) => JsonValue,
): JsonValue {
  let stack: __jsonFrame[] = [__jsonReviveFrame("", value)];
  while (stack.length > 0) {
    const n = stack.length - 1;
    if (stack[n].items.length > 0) {
      // A null element pops as nothing, since null and undefined are one value.
      const child = stack[n].items.pop() ?? null;
      const key = stack[n].array
        ? `${stack[n].index}`
        : (stack[n].keys.pop() ?? "");
      stack[n].index += 1;
      stack[n].current = key.clone();
      stack.push(__jsonReviveFrame(key, child));
      continue;
    }
    const f = stack.pop()!;
    const revived = reviver(f.key, f.leaf ? f.value : f.array ? f.list : f.map);
    if (stack.length === 0) return revived;
    const p = stack.length - 1;
    if (stack[p].array) stack[p].list.push(revived);
    else stack[p].map.set(stack[p].current.clone(), revived);
  }
  return null;
}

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
