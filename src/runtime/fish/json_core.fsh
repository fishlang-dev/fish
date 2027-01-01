// Pure Fish implementation of RFC 8259 JSON parsing, validation, string escaping/unescaping,
// serialization, pretty-printing, field suggestion, and ISO 8601 date parsing/formatting.

// Fixed nesting limit matching src/runtime/json.c so hostile input cannot overflow the stack.
export const FSH_JSON_DEPTH: i64 = 512;

// Cost unit for lost values when weighing union members.
export const FSH_JSON_LOST: i64 = 4294967296;

// Value-start kind bitmasks matching Rendering.jsonStarts and src/runtime/json.c.
export const FSH_JSON_OBJECT: i32 = 1;
export const FSH_JSON_ARRAY: i32 = 2;
export const FSH_JSON_STRING: i32 = 4;
export const FSH_JSON_NUMBER: i32 = 8;
export const FSH_JSON_BOOL: i32 = 16;
export const FSH_JSON_NULL: i32 = 32;
export const FSH_JSON_NEEDED: i32 = 64;
export const FSH_JSON_OMIT: i32 = 128;
export const FSH_JSON_ABSENT: i32 = 256;

// ECMAScript Date valid range in milliseconds from epoch (+/- 100,000,000 days).
export const JSON_DATE_MAX_MS: i64 = 8640000000000000;
export const JSON_DATE_MIN_MS: i64 = -8640000000000000;

export function jsonIsBlank(c: i32): boolean {
  return c === 32 || c === 9 || c === 10 || c === 13;
}

export function jsonIsDigit(c: i32): boolean {
  return c >= 48 && c <= 57;
}

export function jsonHexDigit(c: i32): i32 {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return c - 97 + 10;
  if (c >= 65 && c <= 70) return c - 65 + 10;
  return -1;
}

export function jsonKindOfByte(c: i32): i32 {
  if (c === 45 || (c >= 48 && c <= 57)) return FSH_JSON_NUMBER;
  if (c === 123) return FSH_JSON_OBJECT;
  if (c === 91) return FSH_JSON_ARRAY;
  if (c === 34) return FSH_JSON_STRING;
  if (c === 116 || c === 102) return FSH_JSON_BOOL;
  if (c === 110) return FSH_JSON_NULL;
  return 0;
}

export function jsonIsValueStart(c: i32): boolean {
  return jsonKindOfByte(c) !== 0;
}

export function jsonUtf8LeadWidth(c: i32): i64 {
  if (c < 0x80) return 1;
  if (c < 0xe0) return 2;
  if (c < 0xf0) return 3;
  return 4;
}

// Encodes a Unicode scalar value or lone UTF-16 surrogate into UTF-8 / WTF-8 bytes at `out`,
// returning the number of bytes written (1..4). Matches `fsh_put` in the C runtime.
export function jsonEncodeCodePoint(code: u32, out: MutPtr<u8>): i64 {
  unsafe {
    if (code < 0x80) {
      out.write(code as u8);
      return 1;
    }
    if (code < 0x800) {
      out.write((0xc0 | (code >> 6)) as u8);
      out.offset(1).write((0x80 | (code & 0x3f)) as u8);
      return 2;
    }
    if (code < 0x10000) {
      out.write((0xe0 | (code >> 12)) as u8);
      out.offset(1).write((0x80 | ((code >> 6) & 0x3f)) as u8);
      out.offset(2).write((0x80 | (code & 0x3f)) as u8);
      return 3;
    }
    out.write((0xf0 | (code >> 18)) as u8);
    out.offset(1).write((0x80 | ((code >> 12) & 0x3f)) as u8);
    out.offset(2).write((0x80 | ((code >> 6) & 0x3f)) as u8);
    out.offset(3).write((0x80 | (code & 0x3f)) as u8);
    return 4;
  }
}

export function jsonStripPath(path: string): string {
  if (path === "" || path === "$") return "";
  if (path.startsWith("$.")) return path.slice(2);
  if (path.startsWith("$[")) return path.slice(1);
  return path;
}

// Lowercase hex digit character for 0..15.
function charCodeAtI64(s: string, at: i64): i32 {
  return s.charCodeAt(at as usize) as i32;
}

function hexChar(n: i32): string {
  const digits = "0123456789abcdef";
  return digits.slice(n as i64, (n + 1) as i64);
}

// Formats a 16-bit code unit as `\uXXXX` with lowercase hex digits.
export function jsonUnicodeEscape(code: i32): string {
  const d0 = hexChar((code >> 12) & 0xf);
  const d1 = hexChar((code >> 8) & 0xf);
  const d2 = hexChar((code >> 4) & 0xf);
  const d3 = hexChar(code & 0xf);
  return `\\u${d0}${d1}${d2}${d3}`;
}

// Escapes a string as a JSON string literal (including surrounding quotes).
// Escapes quotes, backslashes, control characters < 0x20, and lone UTF-16 surrogates,
// matching `fsh_rt_json_string`.
export function jsonEscapeString(s: string): string {
  let out = '"';
  const len = s.length as i64;
  let from: i64 = 0;
  let i: i64 = 0;
  while (i < len) {
    const c = charCodeAtI64(s, i);
    let esc = "";
    let step: i64 = 1;
    if (c === 34) {
      esc = '\\"';
    } else if (c === 92) {
      esc = "\\\\";
    } else if (c === 8) {
      esc = "\\b";
    } else if (c === 12) {
      esc = "\\f";
    } else if (c === 10) {
      esc = "\\n";
    } else if (c === 13) {
      esc = "\\r";
    } else if (c === 9) {
      esc = "\\t";
    } else if (c < 0x20) {
      esc = jsonUnicodeEscape(c);
    } else if (c >= 0xd800 && c <= 0xdbff) {
      if (i + 1 < len) {
        const next = charCodeAtI64(s, i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) {
          i += 2;
          continue;
        }
      }
      esc = jsonUnicodeEscape(c);
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      esc = jsonUnicodeEscape(c);
    }
    if (esc === "") {
      i += step;
      continue;
    }
    if (i > from) out += s.slice(from, i);
    out += esc;
    i += step;
    from = i;
  }
  if (len > from) out += s.slice(from, len);
  out += '"';
  return out;
}

export type JsonStringDecodeResult =
  | { ok: true; value: string; next: i64 }
  | { ok: false; error: string; position: i64 };

function parseHex4(s: string, at: i64): i32 {
  const len = s.length as i64;
  if (at + 4 > len) return -1;
  let v: i32 = 0;
  for (let k: i64 = 0; k < 4; k++) {
    const d = jsonHexDigit(charCodeAtI64(s, at + k));
    if (d < 0) return -1;
    v = (v << 4) | d;
  }
  return v;
}

function syntaxErrorAt(s: string, at: i64): string {
  const len = s.length as i64;
  if (at >= len) return "Unexpected end of JSON input";
  const tok = s.slice(at, at + 1);
  return `Unexpected token ${tok} in JSON at position ${at}`;
}

// Decodes a JSON string starting at `start` (which must point to `"`).
// Rejects unescaped control characters 0x00..0x1F and invalid escapes.
// Combines UTF-16 surrogate pairs `\uD800..\uDBFF` + `\uDC00..\uDFFF` into one scalar value,
// and preserves lone surrogates matching `fsh_rt_json_text`.
export function jsonDecodeStringAt(
  s: string,
  start: i64,
): JsonStringDecodeResult {
  const len = s.length as i64;
  if (start >= len || charCodeAtI64(s, start) !== 34) {
    return { ok: false, error: syntaxErrorAt(s, start), position: start };
  }
  let i = start + 1;
  let plainStart = i;
  let out = "";
  let hasEscape = false;
  while (i < len) {
    const c = charCodeAtI64(s, i);
    if (c === 34) {
      if (!hasEscape) {
        return { ok: true, value: s.slice(plainStart, i), next: i + 1 };
      }
      if (i > plainStart) out += s.slice(plainStart, i);
      return { ok: true, value: out, next: i + 1 };
    }
    if (c < 0x20) {
      return { ok: false, error: syntaxErrorAt(s, i), position: i };
    }
    if (c !== 92) {
      i += 1;
      continue;
    }
    hasEscape = true;
    if (i > plainStart) out += s.slice(plainStart, i);
    if (i + 1 >= len) {
      return { ok: false, error: syntaxErrorAt(s, i + 1), position: i + 1 };
    }
    const e = charCodeAtI64(s, i + 1);
    if (e === 34) {
      out += '"';
      i += 2;
    } else if (e === 92) {
      out += "\\";
      i += 2;
    } else if (e === 47) {
      out += "/";
      i += 2;
    } else if (e === 98) {
      out += "\b";
      i += 2;
    } else if (e === 102) {
      out += "\f";
      i += 2;
    } else if (e === 110) {
      out += "\n";
      i += 2;
    } else if (e === 114) {
      out += "\r";
      i += 2;
    } else if (e === 116) {
      out += "\t";
      i += 2;
    } else if (e === 117) {
      const code = parseHex4(s, i + 2);
      if (code < 0) {
        return { ok: false, error: syntaxErrorAt(s, i + 1), position: i + 1 };
      }
      i += 6;
      if (
        code >= 0xd800 &&
        code <= 0xdbff &&
        i + 5 < len &&
        charCodeAtI64(s, i) === 92 &&
        charCodeAtI64(s, i + 1) === 117
      ) {
        const low = parseHex4(s, i + 2);
        if (low >= 0xdc00 && low <= 0xdfff) {
          const cp = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
          out += String.fromCodePoint(cp as u32);
          i += 6;
          plainStart = i;
          continue;
        }
      }
      out += String.fromCharCode(code as u16);
    } else {
      return { ok: false, error: syntaxErrorAt(s, i + 1), position: i + 1 };
    }
    plainStart = i;
  }
  return { ok: false, error: syntaxErrorAt(s, len), position: len };
}

export function jsonUnescapeString(
  raw: string,
): { ok: true; value: string } | { ok: false; error: string; position: i64 } {
  const res = jsonDecodeStringAt(raw, 0);
  if (!res.ok) return res;
  if (res.next !== (raw.length as i64)) {
    return {
      ok: false,
      error: `Unexpected non-whitespace character after JSON at position ${res.next}`,
      position: res.next,
    };
  }
  return { ok: true, value: res.value };
}

export type JsonNumberScanResult = {
  ok: boolean;
  length: i64;
  whole: boolean;
  bad: i64;
};

// Scans an RFC 8259 number starting at `start` in `s`.
export function jsonScanNumber(s: string, start: i64): JsonNumberScanResult {
  const len = s.length as i64;
  let i = start;
  let whole = true;
  if (i < len && charCodeAtI64(s, i) === 45) i += 1;
  if (i >= len || !jsonIsDigit(charCodeAtI64(s, i))) {
    return { ok: false, length: 0, whole, bad: i };
  }
  if (charCodeAtI64(s, i) === 48) {
    i += 1;
  } else {
    while (i < len && jsonIsDigit(charCodeAtI64(s, i))) i += 1;
  }
  if (i < len && charCodeAtI64(s, i) === 46) {
    i += 1;
    whole = false;
    if (i >= len || !jsonIsDigit(charCodeAtI64(s, i))) {
      return { ok: false, length: 0, whole, bad: i };
    }
    while (i < len && jsonIsDigit(charCodeAtI64(s, i))) i += 1;
  }
  if (i < len) {
    const ec = charCodeAtI64(s, i);
    if (ec === 101 || ec === 69) {
      i += 1;
      whole = false;
      if (i < len) {
        const sc = charCodeAtI64(s, i);
        if (sc === 43 || sc === 45) i += 1;
      }
      if (i >= len || !jsonIsDigit(charCodeAtI64(s, i))) {
        return { ok: false, length: 0, whole, bad: i };
      }
      while (i < len && jsonIsDigit(charCodeAtI64(s, i))) i += 1;
    }
  }
  return { ok: true, length: i - start, whole, bad: i };
}

export type JsonNode =
  | { kind: "null" }
  | { kind: "bool"; value: boolean }
  | { kind: "number"; value: f64; raw: string }
  | { kind: "string"; value: string }
  | { kind: "array"; items: JsonNode[] }
  | { kind: "object"; keys: string[]; values: JsonNode[] };

export type JsonParseResult =
  { ok: true; value: JsonNode } | { ok: false; error: string; position: i64 };

export type JsonValidateResult =
  { ok: true } | { ok: false; error: string; position: i64 };

type ParseFrame = {
  isObject: boolean;
  items: JsonNode[];
  keys: string[];
  values: JsonNode[];
  pendingKey: string;
};

function skipWhitespace(s: string, at: i64): i64 {
  const len = s.length as i64;
  let i = at;
  while (i < len && jsonIsBlank(charCodeAtI64(s, i))) i += 1;
  return i;
}

// Iterative RFC 8259 JSON parser with strict nesting limit `maxDepth` (default FSH_JSON_DEPTH = 512).
// Uses an explicit stack so deeply nested input never overflows the call stack.
export function jsonParse(
  input: string,
  maxDepth: i64 = FSH_JSON_DEPTH,
): JsonParseResult {
  const len = input.length as i64;
  let at = skipWhitespace(input, 0);
  if (at >= len) {
    return { ok: false, error: "Unexpected end of JSON input", position: at };
  }

  let stack: ParseFrame[] = [];
  let rootValue: JsonNode = { kind: "null" };
  let haveRoot = false;
  // state: 0 = expect value, 1 = after value (expect comma or close)
  let state: i32 = 0;

  while (true) {
    if (state === 0) {
      at = skipWhitespace(input, at);
      if (at >= len) {
        return {
          ok: false,
          error: "Unexpected end of JSON input",
          position: at,
        };
      }
      const c = charCodeAtI64(input, at);
      if (c === 91 || c === 123) {
        if ((stack.length as i64) >= maxDepth) {
          return {
            ok: false,
            error: `JSON nested more than ${maxDepth} deep at position ${at}`,
            position: at,
          };
        }
        const isObject = c === 123;
        const closeChar = isObject ? 125 : 93;
        at += 1;
        at = skipWhitespace(input, at);
        if (at < len && charCodeAtI64(input, at) === closeChar) {
          at += 1;
          const emptyNode: JsonNode = isObject
            ? { kind: "object", keys: [], values: [] }
            : { kind: "array", items: [] };
          if (stack.length === 0) {
            rootValue = emptyNode;
            haveRoot = true;
            break;
          }
          const top = stack.length - 1;
          if (stack[top]!.isObject) {
            stack[top]!.keys.push(stack[top]!.pendingKey.clone());
            stack[top]!.values.push(emptyNode);
          } else {
            stack[top]!.items.push(emptyNode);
          }
          state = 1;
          continue;
        }
        if (isObject) {
          const keyRes = jsonDecodeStringAt(input, at);
          if (!keyRes.ok) {
            return {
              ok: false,
              error: keyRes.error,
              position: keyRes.position,
            };
          }
          at = skipWhitespace(input, keyRes.next);
          if (at >= len || charCodeAtI64(input, at) !== 58) {
            return {
              ok: false,
              error: syntaxErrorAt(input, at),
              position: at,
            };
          }
          at += 1;
          stack.push({
            isObject: true,
            items: [],
            keys: [],
            values: [],
            pendingKey: keyRes.value,
          });
        } else {
          stack.push({
            isObject: false,
            items: [],
            keys: [],
            values: [],
            pendingKey: "",
          });
        }
        state = 0;
        continue;
      }

      let leaf: JsonNode = { kind: "null" };
      if (c === 34) {
        const strRes = jsonDecodeStringAt(input, at);
        if (!strRes.ok) {
          return {
            ok: false,
            error: strRes.error,
            position: strRes.position,
          };
        }
        at = strRes.next;
        leaf = { kind: "string", value: strRes.value };
      } else if (c === 116) {
        if (at + 4 > len || input.slice(at, at + 4) !== "true") {
          return { ok: false, error: syntaxErrorAt(input, at), position: at };
        }
        at += 4;
        leaf = { kind: "bool", value: true };
      } else if (c === 102) {
        if (at + 5 > len || input.slice(at, at + 5) !== "false") {
          return { ok: false, error: syntaxErrorAt(input, at), position: at };
        }
        at += 5;
        leaf = { kind: "bool", value: false };
      } else if (c === 110) {
        if (at + 4 > len || input.slice(at, at + 4) !== "null") {
          return { ok: false, error: syntaxErrorAt(input, at), position: at };
        }
        at += 4;
        leaf = { kind: "null" };
      } else if (c === 45 || jsonIsDigit(c)) {
        const num = jsonScanNumber(input, at);
        if (!num.ok) {
          return {
            ok: false,
            error: syntaxErrorAt(input, num.bad),
            position: num.bad,
          };
        }
        const raw = input.slice(at, at + num.length);
        at += num.length;
        leaf = { kind: "number", value: Number(raw) ?? 0.0, raw };
      } else {
        return { ok: false, error: syntaxErrorAt(input, at), position: at };
      }

      if (stack.length === 0) {
        rootValue = leaf;
        haveRoot = true;
        break;
      }
      const top = stack.length - 1;
      if (stack[top]!.isObject) {
        stack[top]!.keys.push(stack[top]!.pendingKey.clone());
        stack[top]!.values.push(leaf);
      } else {
        stack[top]!.items.push(leaf);
      }
      state = 1;
      continue;
    }

    // state === 1: after a container element/property value
    at = skipWhitespace(input, at);
    if (at >= len) {
      return { ok: false, error: "Unexpected end of JSON input", position: at };
    }
    const topIdx = stack.length - 1;
    const isObj = stack[topIdx]!.isObject;
    const closeChar = isObj ? 125 : 93;
    const ch = charCodeAtI64(input, at);
    if (ch === closeChar) {
      at += 1;
      const frame = stack.pop()!;
      const doneNode: JsonNode = frame.isObject
        ? { kind: "object", keys: frame.keys, values: frame.values }
        : { kind: "array", items: frame.items };
      if (stack.length === 0) {
        rootValue = doneNode;
        haveRoot = true;
        break;
      }
      const parent = stack.length - 1;
      if (stack[parent]!.isObject) {
        stack[parent]!.keys.push(stack[parent]!.pendingKey.clone());
        stack[parent]!.values.push(doneNode);
      } else {
        stack[parent]!.items.push(doneNode);
      }
      state = 1;
      continue;
    }
    if (ch !== 44) {
      return { ok: false, error: syntaxErrorAt(input, at), position: at };
    }
    at += 1;
    at = skipWhitespace(input, at);
    if (at >= len) {
      return { ok: false, error: "Unexpected end of JSON input", position: at };
    }
    // Reject trailing comma before closing bracket.
    if (charCodeAtI64(input, at) === closeChar) {
      return { ok: false, error: syntaxErrorAt(input, at), position: at };
    }
    if (isObj) {
      const keyRes = jsonDecodeStringAt(input, at);
      if (!keyRes.ok) {
        return {
          ok: false,
          error: keyRes.error,
          position: keyRes.position,
        };
      }
      at = skipWhitespace(input, keyRes.next);
      if (at >= len || charCodeAtI64(input, at) !== 58) {
        return { ok: false, error: syntaxErrorAt(input, at), position: at };
      }
      at += 1;
      stack[topIdx]!.pendingKey = keyRes.value;
    }
    state = 0;
  }

  at = skipWhitespace(input, at);
  if (at < len) {
    return {
      ok: false,
      error: `Unexpected non-whitespace character after JSON at position ${at}`,
      position: at,
    };
  }
  if (!haveRoot) {
    return { ok: false, error: "Unexpected end of JSON input", position: at };
  }
  return { ok: true, value: rootValue };
}

export function jsonValidate(
  input: string,
  maxDepth: i64 = FSH_JSON_DEPTH,
): JsonValidateResult {
  const res = jsonParse(input, maxDepth);
  if (!res.ok) return { ok: false, error: res.error, position: res.position };
  return { ok: true };
}

// Clamps an indent string to at most 10 UTF-16 code units, matching ECMAScript and fsh_rt_json_shape.
export function jsonClampIndent(gap: string): string {
  if ((gap.length as i64) <= 10) return gap;
  return gap.slice(0, 10);
}

// Converts a numeric space count to an indent string of 0..10 spaces, matching fsh_rt_json_shape_spaces.
export function jsonSpacesIndent(n: f64): string {
  if (!(n >= 1.0)) return "";
  const count: i64 = n >= 10.0 ? 10 : (n as i64);
  return "          ".slice(0, count);
}

function repeatIndent(gap: string, depth: i64): string {
  if (gap === "" || depth <= 0) return "";
  let out = "";
  for (let i: i64 = 0; i < depth; i++) out += gap;
  return out;
}

function formatNumber(x: f64): string {
  if (!Number.isFinite(x)) return "null";
  if (x === 0.0) return "0";
  return String(x);
}

function stringifyInner(node: Ref<JsonNode>, gap: string, depth: i64): string {
  if (node.kind === "null") return "null";
  if (node.kind === "bool") return node.value ? "true" : "false";
  if (node.kind === "number") return formatNumber(node.value);
  if (node.kind === "string") return jsonEscapeString(node.value);
  if (node.kind === "array") {
    const n = node.items.length;
    if (n === 0) return "[]";
    if (gap === "") {
      let out = "[";
      for (let i: usize = 0; i < n; i++) {
        if (i > 0) out += ",";
        out += stringifyInner(node.items[i]!, "", depth + 1);
      }
      out += "]";
      return out;
    }
    const innerPad = repeatIndent(gap, depth + 1);
    const outerPad = repeatIndent(gap, depth);
    let out = "[\n";
    for (let i: usize = 0; i < n; i++) {
      if (i > 0) out += ",\n";
      out += innerPad;
      out += stringifyInner(node.items[i]!, gap, depth + 1);
    }
    out += "\n";
    out += outerPad;
    out += "]";
    return out;
  }
  const n = node.keys.length;
  if (n === 0) return "{}";
  if (gap === "") {
    let out = "{";
    for (let i: usize = 0; i < n; i++) {
      if (i > 0) out += ",";
      out += jsonEscapeString(node.keys[i]!);
      out += ":";
      out += stringifyInner(node.values[i]!, "", depth + 1);
    }
    out += "}";
    return out;
  }
  const innerPad = repeatIndent(gap, depth + 1);
  const outerPad = repeatIndent(gap, depth);
  let out = "{\n";
  for (let i: usize = 0; i < n; i++) {
    if (i > 0) out += ",\n";
    out += innerPad;
    out += jsonEscapeString(node.keys[i]!);
    out += ": ";
    out += stringifyInner(node.values[i]!, gap, depth + 1);
  }
  out += "\n";
  out += outerPad;
  out += "}";
  return out;
}

export function jsonStringifyCompact(node: Ref<JsonNode>): string {
  return stringifyInner(node, "", 0);
}

export function jsonStringifyPretty(node: Ref<JsonNode>, gap: string): string {
  return stringifyInner(node, jsonClampIndent(gap), 0);
}

export function jsonStringify(
  node: Ref<JsonNode>,
  space?: string | i64,
): string {
  if (space === undefined) return stringifyInner(node, "", 0);
  if (typeof space === "string") {
    return stringifyInner(node, jsonClampIndent(space), 0);
  }
  return stringifyInner(node, jsonSpacesIndent(space as f64), 0);
}

// Re-formats compact JSON text with optional key whitelist filtering and indentation,
// matching `fsh_rt_json_shape`.
export function jsonFormatShape(
  compact: string,
  keys: Ref<string[]>,
  filter: boolean,
  gap: string,
): string {
  const parsed = jsonParse(compact);
  if (!parsed.ok) return "";
  const clamped = jsonClampIndent(gap);
  if (!filter) return stringifyInner(parsed.value, clamped, 0);
  let uniqueKeys: string[] = [];
  for (const k of keys) {
    let seen = false;
    for (const prev of uniqueKeys) {
      if (prev === k) {
        seen = true;
        break;
      }
    }
    if (!seen) uniqueKeys.push(k.clone());
  }
  return stringifyFiltered(parsed.value, uniqueKeys, clamped, 0);
}

function stringifyFiltered(
  node: Ref<JsonNode>,
  allowed: Ref<string[]>,
  gap: string,
  depth: i64,
): string {
  if (node.kind === "array") {
    const n = node.items.length;
    if (n === 0) return "[]";
    if (gap === "") {
      let out = "[";
      for (let i: usize = 0; i < n; i++) {
        if (i > 0) out += ",";
        out += stringifyFiltered(node.items[i]!, allowed, "", depth + 1);
      }
      out += "]";
      return out;
    }
    const innerPad = repeatIndent(gap, depth + 1);
    const outerPad = repeatIndent(gap, depth);
    let out = "[\n";
    for (let i: usize = 0; i < n; i++) {
      if (i > 0) out += ",\n";
      out += innerPad;
      out += stringifyFiltered(node.items[i]!, allowed, gap, depth + 1);
    }
    out += "\n";
    out += outerPad;
    out += "]";
    return out;
  }
  if (node.kind === "object") {
    let order: usize[] = [];
    for (const want of allowed) {
      for (let m: usize = 0; m < node.keys.length; m++) {
        if (node.keys[m]! === want) {
          order.push(m);
          break;
        }
      }
    }
    if (order.length === 0) return "{}";
    if (gap === "") {
      let out = "{";
      for (let c: usize = 0; c < order.length; c++) {
        const m = order[c]!;
        if (c > 0) out += ",";
        out += jsonEscapeString(node.keys[m]!);
        out += ":";
        out += stringifyFiltered(node.values[m]!, allowed, "", depth + 1);
      }
      out += "}";
      return out;
    }
    const innerPad = repeatIndent(gap, depth + 1);
    const outerPad = repeatIndent(gap, depth);
    let out = "{\n";
    for (let c: usize = 0; c < order.length; c++) {
      const m = order[c]!;
      if (c > 0) out += ",\n";
      out += innerPad;
      out += jsonEscapeString(node.keys[m]!);
      out += ": ";
      out += stringifyFiltered(node.values[m]!, allowed, gap, depth + 1);
    }
    out += "\n";
    out += outerPad;
    out += "}";
    return out;
  }
  return stringifyInner(node, gap, depth);
}

function asciiLower(c: i32): i32 {
  return c >= 65 && c <= 90 ? c + 32 : c;
}

// Damerau-Levenshtein edit distance with case-insensitive shortcut, matching `fsh_json_edit_distance`.
export function jsonEditDistance(a: string, b: string, limit: i64): i64 {
  const an = a.length as i64;
  const bn = b.length as i64;
  const diff = an > bn ? an - bn : bn - an;
  if (diff > limit) return limit + 1;
  if (an === bn) {
    let sameCi = true;
    for (let i: i64 = 0; i < an; i++) {
      if (asciiLower(charCodeAtI64(a, i)) !== asciiLower(charCodeAtI64(b, i))) {
        sameCi = false;
        break;
      }
    }
    if (sameCi) return 1;
  }
  if (bn > 128) return limit + 1;
  let prev2: i64[] = [];
  let prev: i64[] = [];
  let curr: i64[] = [];
  for (let j: i64 = 0; j <= bn; j++) {
    prev2.push(0);
    prev.push(j);
    curr.push(0);
  }
  for (let i: i64 = 1; i <= an; i++) {
    curr[0] = i;
    let rowMin = i;
    const ac = charCodeAtI64(a, i - 1);
    const acPrev = i > 1 ? charCodeAtI64(a, i - 2) : 0;
    for (let j: i64 = 1; j <= bn; j++) {
      const bc = charCodeAtI64(b, j - 1);
      const cost: i64 = ac === bc ? 0 : 1;
      let d = prev[j as usize]! + 1;
      if (curr[(j - 1) as usize]! + 1 < d) d = curr[(j - 1) as usize]! + 1;
      if (prev[(j - 1) as usize]! + cost < d)
        d = prev[(j - 1) as usize]! + cost;
      if (i > 1 && j > 1 && ac === charCodeAtI64(b, j - 2) && acPrev === bc) {
        if (prev2[(j - 2) as usize]! + 1 < d) d = prev2[(j - 2) as usize]! + 1;
      }
      curr[j as usize] = d;
      if (d < rowMin) rowMin = d;
    }
    if (rowMin > limit) return limit + 1;
    for (let j: i64 = 0; j <= bn; j++) {
      prev2[j as usize] = prev[j as usize]!;
      prev[j as usize] = curr[j as usize]!;
    }
  }
  return prev[bn as usize]!;
}

// Suggests the closest known field name for a misspelled key, matching `fsh_rt_json_unexpected`.
export function jsonSuggestField(
  key: string,
  known: Ref<string[]>,
): string | null {
  let best: string | null = null;
  let bestDist: i64 = 3;
  const keyLen = key.length as i64;
  for (const cand of known) {
    const n = cand.length as i64;
    const maxLen = keyLen > n ? keyLen : n;
    let limit: i64 = maxLen <= 1 ? 0 : maxLen <= 3 ? 1 : 2;
    if (limit > 0 && bestDist - 1 < limit) limit = bestDist - 1;
    if (limit > 0 || (keyLen === 1 && n === 1)) {
      const checkLimit = limit > 0 ? limit : 1;
      let d = jsonEditDistance(key, cand, checkLimit);
      if (
        maxLen === 1 &&
        asciiLower(charCodeAtI64(key, 0)) !== asciiLower(charCodeAtI64(cand, 0))
      ) {
        d = checkLimit + 1;
      }
      if (d <= checkLimit && d < bestDist) {
        bestDist = d;
        best = cand.clone();
      }
    }
  }
  return best;
}

function dateDigits(s: string, at: i64, count: i64): i64 {
  const len = s.length as i64;
  if (at < 0 || at + count > len) return -1;
  let n: i64 = 0;
  for (let i = at; i < at + count; i++) {
    const c = charCodeAtI64(s, i);
    if (c < 48 || c > 57) return -1;
    n = n * 10 + ((c - 48) as i64);
  }
  return n;
}

function dateMonthDays(year: i64, month: i64): i64 {
  if (month === 2) {
    return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0) ? 29 : 28;
  }
  return month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31;
}

export function jsonDateMake(
  year: i64,
  month0: i64,
  day: i64,
  hours: i64,
  minutes: i64,
  seconds: i64,
  ms: i64,
): i64 {
  const m = ((month0 % 12) + 12) % 12;
  let y = year + (month0 - m) / 12;
  if (m < 2) y -= 1;
  const era = (y >= 0 ? y : y - 399) / 400;
  const yoe = y - era * 400;
  const doy = (153 * (m >= 2 ? m - 2 : m + 10) + 2) / 5;
  const days =
    era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 + day - 1;
  return (
    days * 86400000 + hours * 3600000 + minutes * 60000 + seconds * 1000 + ms
  );
}

// Parses an ECMAScript ISO 8601 date-time string into epoch milliseconds.
// For date-time strings without an explicit timezone suffix, `localOffsetSeconds`
// (if provided) supplies the local UTC offset in seconds; otherwise UTC (0) is used.
export function jsonParseIsoDate(s: string): i64 | null {
  const len = s.length as i64;
  if (len < 4) return null;
  const c0 = charCodeAtI64(s, 0);
  const wide = c0 === 43 || c0 === 45;
  let at: i64 = wide ? 7 : 4;
  let year = dateDigits(s, wide ? 1 : 0, wide ? 6 : 4);
  if (year < 0 || (c0 === 45 && year === 0)) return null;
  if (c0 === 45) year = -year;
  let month: i64 = 1;
  let day: i64 = 1;
  if (at < len && charCodeAtI64(s, at) === 45) {
    month = dateDigits(s, at + 1, 2);
    at += 3;
    if (at < len && charCodeAtI64(s, at) === 45) {
      day = dateDigits(s, at + 1, 2);
      at += 3;
    }
  }
  if (month < 1 || month > 12 || day < 1 || day > dateMonthDays(year, month)) {
    return null;
  }
  const date = jsonDateMake(year, month - 1, day, 0, 0, 0, 0);
  if (at === len) {
    if (date < JSON_DATE_MIN_MS || date > JSON_DATE_MAX_MS) return null;
    return date;
  }
  if (
    at + 6 > len ||
    charCodeAtI64(s, at) !== 84 ||
    charCodeAtI64(s, at + 3) !== 58
  ) {
    return null;
  }
  const hour = dateDigits(s, at + 1, 2);
  const minute = dateDigits(s, at + 4, 2);
  at += 6;
  let second: i64 = 0;
  let ms: i64 = 0;
  if (at < len && charCodeAtI64(s, at) === 58) {
    second = dateDigits(s, at + 1, 2);
    at += 3;
    if (at < len && charCodeAtI64(s, at) === 46) {
      const start = at + 1;
      let scale: i64 = 100;
      at = start;
      while (at < len && at - start < 9) {
        const d = dateDigits(s, at, 1);
        if (d < 0) break;
        ms += d * scale;
        scale = scale / 10;
        at += 1;
      }
      if (at === start) return null;
    }
  }
  if (
    hour < 0 ||
    hour > 24 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 59 ||
    (hour === 24 && minute + second + ms > 0)
  ) {
    return null;
  }
  const wall = date + hour * 3600000 + minute * 60000 + second * 1000 + ms;
  const zoneLen = len - at;
  let result: i64 = 0;
  if (zoneLen === 0) {
    result = wall;
  } else if (zoneLen === 1 && charCodeAtI64(s, at) === 90) {
    result = wall;
  } else if (
    zoneLen === 6 &&
    (charCodeAtI64(s, at) === 43 || charCodeAtI64(s, at) === 45) &&
    charCodeAtI64(s, at + 3) === 58
  ) {
    const zh = dateDigits(s, at + 1, 2);
    const zm = dateDigits(s, at + 4, 2);
    if (zh < 0 || zh > 23 || zm < 0 || zm > 59) return null;
    const offset = (zh * 60 + zm) * 60000;
    result = charCodeAtI64(s, at) === 43 ? wall - offset : wall + offset;
  } else {
    return null;
  }
  if (result < JSON_DATE_MIN_MS || result > JSON_DATE_MAX_MS) return null;
  return result;
}

function padDigits(n: i64, width: i64): string {
  const s = `${n}`;
  if ((s.length as i64) >= width) return s;
  let pad = "";
  const need = width - (s.length as i64);
  for (let i: i64 = 0; i < need; i++) pad += "0";
  return `${pad}${s}`;
}

// Formats epoch milliseconds as an ISO 8601 JSON string (quoted), or `"null"` if out of range.
// Matches `fsh_rt_json_date`.
export function jsonFormatIsoDate(ms: i64): string {
  if (ms < JSON_DATE_MIN_MS || ms > JSON_DATE_MAX_MS) return "null";
  let days = ms / 86400000;
  let rest = ms % 86400000;
  if (rest < 0) {
    days -= 1;
    rest += 86400000;
  }
  const z = days + 719468;
  const era = (z >= 0 ? z : z - 146096) / 146097;
  const doe = z - era * 146097;
  const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const mp = (5 * doy + 2) / 153;
  const day = doy - (153 * mp + 2) / 5 + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  const year = yoe + era * 400 + (month <= 2 ? 1 : 0);
  const seconds = rest / 1000;
  const hour = seconds / 3600;
  const minute = (seconds / 60) % 60;
  const second = seconds % 60;
  const millis = rest % 1000;
  const yearText =
    year >= 0 && year <= 9999
      ? padDigits(year, 4)
      : `${year < 0 ? "-" : "+"}${padDigits(year < 0 ? -year : year, 6)}`;
  return `"${yearText}-${padDigits(month, 2)}-${padDigits(day, 2)}T${padDigits(hour, 2)}:${padDigits(minute, 2)}:${padDigits(second, 2)}.${padDigits(millis, 3)}Z"`;
}
