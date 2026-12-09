
type JsonValue = null | boolean | number | string | JsonValue[] | Map<string, JsonValue>;

// `JSON.parse(text, reviver)`'s walk: each value revived after its children and handed to the
// reviver with its key, an array element's its index, the root's "". A stack of frames rather
// than recursion, so the reviver isn't handed on and nesting can't overflow the stack.
type __jsonFrame = { key: string; leaf: boolean; array: boolean; value: JsonValue; keys: string[]; items: JsonValue[]; index: i64; current: string; list: JsonValue[]; map: Map<string, JsonValue> };
// A frame for `value`, its children held last first, to be popped in order.
function __jsonReviveFrame(key: string, value: JsonValue): __jsonFrame {
  let f: __jsonFrame = { key, leaf: false, array: false, value: null, keys: [], items: [], index: 0, current: "", list: [], map: new Map<string, JsonValue>() };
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
function __jsonRevive(value: JsonValue, reviver: (key: string, value: JsonValue) => JsonValue): JsonValue {
  let stack: __jsonFrame[] = [__jsonReviveFrame("", value)];
  while (stack.length > 0) {
    const n = stack.length - 1;
    if (stack[n].items.length > 0) {
      // A null element pops as nothing, since null and undefined are one value.
      const child = stack[n].items.pop() ?? null;
      const key = stack[n].array ? `${stack[n].index}` : stack[n].keys.pop() ?? "";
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
