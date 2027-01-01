// Pure Fish implementation of Node-style util.inspect, util.format, console.table,
// power-assert layout, and string well-formedness helpers matching src/runtime/format.c.

export const FSH_INSP_TEXT: i32 = 0;
export const FSH_INSP_STRING: i32 = 1;
export const FSH_INSP_OBJECT: i32 = 2;
export const FSH_INSP_ARRAY: i32 = 3;
export const FSH_INSP_MAP: i32 = 4;
export const FSH_INSP_SET: i32 = 5;
export const FSH_INSP_VARIANT: i32 = 6;

export const FSH_FARG_STRING: i32 = 0;
export const FSH_FARG_INT: i32 = 1;
export const FSH_FARG_UINT: i32 = 2;
export const FSH_FARG_FLOAT: i32 = 3;
export const FSH_FARG_BOOL: i32 = 4;
export const FSH_FARG_NULL: i32 = 5;
export const FSH_FARG_PARTS: i32 = 6;
export const FSH_FARG_DIGITS: i32 = 7;
export const FSH_FARG_BIGINT: i32 = 8;

export const INSP_COLOR_NONE: i32 = 0;
export const INSP_COLOR_STRING: i32 = 1;
export const INSP_COLOR_NUMBER: i32 = 2;
export const INSP_COLOR_BOOL: i32 = 3;
export const INSP_COLOR_NULL: i32 = 4;
export const INSP_COLOR_UNDEFINED: i32 = 5;
export const INSP_COLOR_SPECIAL: i32 = 6;
export const INSP_COLOR_DATE: i32 = 7;

export type InspectNode = {
  kind: i32;
  numeric: boolean;
  text: string;
  // Raw UTF-8 / WTF-8 bytes when text may hold NUL bytes or lone surrogates.
  rawBytes: u8[];
  hasRawBytes: boolean;
  keys: string[];
  hasKey: boolean[];
  items: InspectNode[];
  size: i64;
  error: boolean;
  shown: boolean;
  cut: string;
  // Optional object identity for circular reference detection (> 0 enables tracking).
  refId: i64;
  // Color category for ANSI styling when options.colors is enabled.
  colorStyle: i32;
};

export type InspectOptions = {
  depth: f64;
  compact: f64;
  compactWhole: boolean;
  breakLength: f64;
  showHidden: boolean;
  colors: boolean;
  flat: boolean;
};

export type FormatArg = {
  kind: i32;
  whole: i64;
  number: f64;
  text: string;
  tree: InspectNode | undefined;
  json: string | undefined;
};

export type FormatResult = {
  ok: boolean;
  output: string;
  error: string;
};

export function defaultInspectOptions(): InspectOptions {
  return {
    depth: 2.0,
    compact: 3.0,
    compactWhole: false,
    breakLength: 80.0,
    showHidden: false,
    colors: false,
    flat: false,
  };
}

function makeEmptyNode(kind: i32, text: string): InspectNode {
  return {
    kind,
    numeric: false,
    text,
    rawBytes: [],
    hasRawBytes: false,
    keys: [],
    hasKey: [],
    items: [],
    size: 0,
    error: false,
    shown: false,
    cut: "",
    refId: 0,
    colorStyle: INSP_COLOR_NONE,
  };
}

export function inspectText(
  text: string,
  numeric = false,
  colorStyle: i32 = INSP_COLOR_NONE,
): InspectNode {
  let node = makeEmptyNode(FSH_INSP_TEXT, text);
  node.numeric = numeric;
  node.colorStyle = colorStyle;
  return node;
}

export function inspectString(text: string): InspectNode {
  let node = makeEmptyNode(FSH_INSP_STRING, text);
  node.colorStyle = INSP_COLOR_STRING;
  return node;
}

export function inspectStringBytes(bytes: Ref<u8[]>): InspectNode {
  let node = makeEmptyNode(FSH_INSP_STRING, decodeWtf8ToString(bytes));
  node.rawBytes = copyBytes(bytes);
  node.hasRawBytes = true;
  node.colorStyle = INSP_COLOR_STRING;
  return node;
}

export function inspectNumber(x: f64): InspectNode {
  return inspectText(formatF64(x), true, INSP_COLOR_NUMBER);
}

export function inspectFloat32(x: f32): InspectNode {
  return inspectText(formatF32(x), true, INSP_COLOR_NUMBER);
}

export function inspectInt(n: i64): InspectNode {
  return inspectText(`${n}`, true, INSP_COLOR_NUMBER);
}

export function inspectUint(n: u64): InspectNode {
  return inspectText(`${n}`, true, INSP_COLOR_NUMBER);
}

export function inspectBool(b: boolean): InspectNode {
  return inspectText(b ? "true" : "false", false, INSP_COLOR_BOOL);
}

export function inspectNull(): InspectNode {
  return inspectText("null", false, INSP_COLOR_NULL);
}

export function inspectUndefined(): InspectNode {
  return inspectText("undefined", false, INSP_COLOR_UNDEFINED);
}

export function inspectBigInt(digits: string): InspectNode {
  return inspectText(`${digits}n`, true, INSP_COLOR_NUMBER);
}

export function inspectDate(isoText: string): InspectNode {
  return inspectText(isoText, false, INSP_COLOR_DATE);
}

export function inspectVariant(
  name: string,
  items: InspectNode[],
): InspectNode {
  let node = makeEmptyNode(FSH_INSP_VARIANT, name);
  node.items = items;
  return node;
}

export function inspectObject(
  name: string,
  keys: string[],
  items: InspectNode[],
  refId: i64 = 0,
): InspectNode {
  let node = makeEmptyNode(FSH_INSP_OBJECT, name);
  node.keys = keys;
  let flags: boolean[] = [];
  for (let i: usize = 0; i < items.length; i++) flags.push(true);
  node.hasKey = flags;
  node.items = items;
  node.refId = refId;
  return node;
}

export function inspectArray(
  items: InspectNode[],
  totalSize: i64 = -1,
  typedName = "",
  refId: i64 = 0,
): InspectNode {
  let node = makeEmptyNode(FSH_INSP_ARRAY, typedName);
  let kept: InspectNode[] = [];
  let keys: string[] = [];
  let flags: boolean[] = [];
  const count = items.length;
  for (let i: usize = 0; i < count && i < 100; i++) {
    kept.push(items[i]!.clone());
    keys.push("");
    flags.push(false);
  }
  node.items = kept;
  node.keys = keys;
  node.hasKey = flags;
  node.size = totalSize >= 0 ? totalSize : (count as i64);
  node.refId = refId;
  return node;
}

export function inspectMap(
  entries: InspectNode[],
  totalSize: i64 = -1,
  className = "",
  fieldKeys: string[] = [],
  fieldValues: InspectNode[] = [],
  refId: i64 = 0,
): InspectNode {
  let node = makeEmptyNode(FSH_INSP_MAP, className);
  let items: InspectNode[] = [];
  let keys: string[] = [];
  let flags: boolean[] = [];
  const limit: usize = entries.length < 200 ? entries.length : 200;
  for (let i: usize = 0; i < limit; i++) {
    items.push(entries[i]!.clone());
    keys.push("");
    flags.push(false);
  }
  for (let i: usize = 0; i < fieldKeys.length && i < fieldValues.length; i++) {
    items.push(fieldValues[i]!.clone());
    keys.push(fieldKeys[i]!);
    flags.push(true);
  }
  node.items = items;
  node.keys = keys;
  node.hasKey = flags;
  node.size = totalSize >= 0 ? totalSize : ((entries.length / 2) as i64);
  node.refId = refId;
  return node;
}

export function inspectSet(
  members: InspectNode[],
  totalSize: i64 = -1,
  className = "",
  fieldKeys: string[] = [],
  fieldValues: InspectNode[] = [],
  refId: i64 = 0,
): InspectNode {
  let node = makeEmptyNode(FSH_INSP_SET, className);
  let items: InspectNode[] = [];
  let keys: string[] = [];
  let flags: boolean[] = [];
  const limit: usize = members.length < 100 ? members.length : 100;
  for (let i: usize = 0; i < limit; i++) {
    items.push(members[i]!.clone());
    keys.push("");
    flags.push(false);
  }
  for (let i: usize = 0; i < fieldKeys.length && i < fieldValues.length; i++) {
    items.push(fieldValues[i]!.clone());
    keys.push(fieldKeys[i]!);
    flags.push(true);
  }
  node.items = items;
  node.keys = keys;
  node.hasKey = flags;
  node.size = totalSize >= 0 ? totalSize : (members.length as i64);
  node.refId = refId;
  return node;
}

function hexByteLower(b: u8): string {
  const digits = "0123456789abcdef";
  const hi = ((b >> 4) & 0x0f) as i64;
  const lo = (b & 0x0f) as i64;
  return `${digits.slice(hi, hi + 1)}${digits.slice(lo, lo + 1)}`;
}

function hexByteUpper(b: u8): string {
  const digits = "0123456789ABCDEF";
  const hi = ((b >> 4) & 0x0f) as i64;
  const lo = (b & 0x0f) as i64;
  return `${digits.slice(hi, hi + 1)}${digits.slice(lo, lo + 1)}`;
}

function hexU32Lower(v: u32): string {
  const digits = "0123456789abcdef";
  if (v === 0) return "0";
  let chars: string[] = [];
  let n = v;
  while (n > 0) {
    const d = (n & 0x0f) as i64;
    chars.push(digits.slice(d, d + 1));
    n = n >> 4;
  }
  let out = "";
  for (let i: usize = chars.length; i > 0; i--) {
    out += chars[i - 1]!;
  }
  return out;
}

// An ArrayBuffer: its first 100 bytes in hex, then its length.
export function inspectBuffer(
  data: Ref<u8[]>,
  totalLength: i64 = -1,
): InspectNode {
  const length = totalLength >= 0 ? totalLength : (data.length as i64);
  const shownCount =
    length < 100
      ? length < (data.length as i64)
        ? length
        : (data.length as i64)
      : data.length < 100
        ? (data.length as i64)
        : 100;
  let contents = "<";
  for (let i: i64 = 0; i < shownCount; i++) {
    if (i > 0) contents += " ";
    contents += hexByteLower(data[i as usize]!);
  }
  if (length > 100) {
    const more = length - 100;
    const suffix = more > 1 ? "s" : "";
    contents += ` ... ${more} more byte${suffix}`;
  }
  contents += ">";
  let node = makeEmptyNode(FSH_INSP_OBJECT, "ArrayBuffer");
  node.shown = true;
  node.keys = ["[Uint8Contents]", "byteLength"];
  node.hasKey = [true, true];
  node.items = [inspectText(contents), inspectInt(length)];
  return node;
}

// A Buffer at any depth: its first 50 bytes in hex, then how many more.
export function inspectNodeBuffer(
  data: Ref<u8[]>,
  totalLength: i64 = -1,
): InspectNode {
  const length = totalLength >= 0 ? totalLength : (data.length as i64);
  const shownCount =
    length < 50
      ? length < (data.length as i64)
        ? length
        : (data.length as i64)
      : data.length < 50
        ? (data.length as i64)
        : 50;
  let text = "<Buffer ";
  for (let i: i64 = 0; i < shownCount; i++) {
    if (i > 0) text += " ";
    text += hexByteLower(data[i as usize]!);
  }
  if (length > 50) {
    const more = length - 50;
    const suffix = more > 1 ? "s" : "";
    text += ` ... ${more} more byte${suffix}`;
  }
  text += ">";
  return inspectText(text);
}

// An Error with no stack lines: its name and message, the class's name when it differs
// and the error's name ends in Error, bracketed.
export function inspectError(
  cls: string,
  name: string,
  message: string,
  keys: string[] = [],
  items: InspectNode[] = [],
): InspectNode {
  let header = "[";
  const differs = cls.length > 0 && cls !== name;
  const named = name.length >= 5 && name.endsWith("Error");
  if (differs && named) {
    header += cls;
    if (!cls.includes(name)) {
      header += ` [${name}]`;
    }
  } else {
    header += name;
  }
  if (message.length > 0) {
    if (header.length > 1) header += ": ";
    header += message;
  }
  header += "]";
  let node = makeEmptyNode(FSH_INSP_OBJECT, header);
  node.error = true;
  node.cut = cls.length > 0 ? `[${cls}]` : `[${name}]`;
  node.keys = keys;
  let flags: boolean[] = [];
  for (let i: usize = 0; i < items.length; i++) flags.push(true);
  node.hasKey = flags;
  node.items = items;
  return node;
}

export function formatArgString(text: string): FormatArg {
  return {
    kind: FSH_FARG_STRING,
    whole: 0,
    number: 0.0,
    text,
    tree: undefined,
    json: undefined,
  };
}

export function formatArgInt(n: i64): FormatArg {
  return {
    kind: FSH_FARG_INT,
    whole: n,
    number: 0.0,
    text: "",
    tree: undefined,
    json: undefined,
  };
}

export function formatArgUint(n: u64): FormatArg {
  return {
    kind: FSH_FARG_UINT,
    whole: n as i64,
    number: 0.0,
    text: "",
    tree: undefined,
    json: undefined,
  };
}

export function formatArgFloat(x: f64, isF32 = false): FormatArg {
  return {
    kind: FSH_FARG_FLOAT,
    whole: isF32 ? 1 : 0,
    number: x,
    text: "",
    tree: undefined,
    json: undefined,
  };
}

export function formatArgBool(b: boolean): FormatArg {
  return {
    kind: FSH_FARG_BOOL,
    whole: b ? 1 : 0,
    number: 0.0,
    text: "",
    tree: undefined,
    json: undefined,
  };
}

export function formatArgNull(): FormatArg {
  return {
    kind: FSH_FARG_NULL,
    whole: 0,
    number: 0.0,
    text: "",
    tree: undefined,
    json: undefined,
  };
}

export function formatArgDigits(digits: string): FormatArg {
  return {
    kind: FSH_FARG_DIGITS,
    whole: 0,
    number: 0.0,
    text: digits,
    tree: undefined,
    json: undefined,
  };
}

export function formatArgBigInt(digits: string): FormatArg {
  return {
    kind: FSH_FARG_BIGINT,
    whole: 0,
    number: 0.0,
    text: digits,
    tree: undefined,
    json: undefined,
  };
}

export function formatArgParts(
  stringValue: string,
  tree: InspectNode,
  json?: string,
): FormatArg {
  return {
    kind: FSH_FARG_PARTS,
    whole: 0,
    number: 0.0,
    text: stringValue,
    tree,
    json,
  };
}

// Formats an f64 as Node's util.inspect / util.format writes it, preserving -0.
export function formatF64(x: f64): string {
  if (x === 0.0 && 1.0 / x < 0.0) return "-0";
  return `${x}`;
}

export function formatF32(x: f32): string {
  if (x === 0.0 && 1.0 / (x as f64) < 0.0) return "-0";
  return `${x}`;
}

function copyBytes(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < bytes.length; i++) out.push(bytes[i]!);
  return out;
}

export function stringToUtf8Bytes(s: string): u8[] {
  return new TextEncoder().encode(s);
}

// Decodes UTF-8 / WTF-8 bytes into code points (preserving lone surrogates 0xD800..0xDFFF).
export function decodeWtf8Points(bytes: Ref<u8[]>): u32[] {
  let out: u32[] = [];
  const n = bytes.length;
  let i: usize = 0;
  while (i < n) {
    const b0 = bytes[i]! as u32;
    let step: usize = 1;
    if (b0 < 0x80) step = 1;
    else if (b0 < 0xe0) step = 2;
    else if (b0 < 0xf0) step = 3;
    else step = 4;
    if (i + step > n) step = n - i;
    let cp = b0;
    if (step === 2) {
      cp = ((b0 & 0x1f) << 6) | ((bytes[i + 1]! as u32) & 0x3f);
    } else if (step === 3) {
      cp =
        ((b0 & 0x0f) << 12) |
        (((bytes[i + 1]! as u32) & 0x3f) << 6) |
        ((bytes[i + 2]! as u32) & 0x3f);
    } else if (step === 4) {
      cp =
        ((b0 & 0x07) << 18) |
        (((bytes[i + 1]! as u32) & 0x3f) << 12) |
        (((bytes[i + 2]! as u32) & 0x3f) << 6) |
        ((bytes[i + 3]! as u32) & 0x3f);
    }
    out.push(cp);
    i += step;
  }
  return out;
}

export function decodeWtf8ToString(bytes: Ref<u8[]>): string {
  const pts = decodeWtf8Points(bytes);
  let valid: u8[] = [];
  for (let i: usize = 0; i < pts.length; i++) {
    const cp = pts[i]!;
    if (cp >= 0xd800 && cp <= 0xdfff) {
      valid.push(0xef);
      valid.push(0xbf);
      valid.push(0xbd);
    } else if (cp < 0x80) {
      valid.push(cp as u8);
    } else if (cp < 0x800) {
      valid.push((0xc0 | (cp >> 6)) as u8);
      valid.push((0x80 | (cp & 0x3f)) as u8);
    } else if (cp < 0x10000) {
      valid.push((0xe0 | (cp >> 12)) as u8);
      valid.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
      valid.push((0x80 | (cp & 0x3f)) as u8);
    } else {
      valid.push((0xf0 | (cp >> 18)) as u8);
      valid.push((0x80 | ((cp >> 12) & 0x3f)) as u8);
      valid.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
      valid.push((0x80 | (cp & 0x3f)) as u8);
    }
  }
  return new TextDecoder().decode(valid);
}

// Whether a WTF-8 byte buffer holds any lone surrogate (0xED 0xA0..0xBF 0x80..0xBF).
export function hasLoneSurrogateBytes(bytes: Ref<u8[]>): boolean {
  const n = bytes.length;
  for (let i: usize = 0; i + 2 < n; i++) {
    if (bytes[i]! === 0xed && bytes[i + 1]! >= 0xa0) return true;
  }
  return false;
}

// Replaces each lone surrogate in WTF-8 bytes with UTF-8 U+FFFD (EF BF BD).
export function toWellFormedBytes(bytes: Ref<u8[]>): u8[] {
  const n = bytes.length;
  let out: u8[] = [];
  for (let i: usize = 0; i < n; i++) {
    if (bytes[i]! === 0xed && i + 2 < n && bytes[i + 1]! >= 0xa0) {
      out.push(0xef);
      out.push(0xbf);
      out.push(0xbd);
      i += 2;
    } else {
      out.push(bytes[i]!);
    }
  }
  return out;
}

// Validates String.prototype.normalize form: 0 NFC, 1 NFD, 2 NFKC, 3 NFKD, -1 invalid.
export function parseNormalizationForm(form: string): i32 {
  if (form === "NFC") return 0;
  if (form === "NFD") return 1;
  if (form === "NFKC") return 2;
  if (form === "NFKD") return 3;
  return -1;
}

function isLoneSurrogateAt(bytes: Ref<u8[]>, i: usize): boolean {
  if (i + 2 >= bytes.length) return false;
  if (bytes[i]! !== 0xed) return false;
  const b1 = bytes[i + 1]!;
  return b1 >= 0xa0 && b1 <= 0xbf;
}

function decodeThreeByte(bytes: Ref<u8[]>, i: usize): u32 {
  return (
    (((bytes[i]! as u32) & 0x0f) << 12) |
    (((bytes[i + 1]! as u32) & 0x3f) << 6) |
    ((bytes[i + 2]! as u32) & 0x3f)
  );
}

// Length of a UTF-8/WTF-8 byte sequence in UTF-16 code units.
export function utf16UnitsBytes(bytes: Ref<u8[]>): i64 {
  let units: i64 = 0;
  for (let i: usize = 0; i < bytes.length; i++) {
    const c = bytes[i]!;
    if ((c & 0xc0) !== 0x80) {
      units += c >= 0xf0 ? 2 : 1;
    }
  }
  return units;
}

export function utf16Units(text: string): i64 {
  const bytes = stringToUtf8Bytes(text);
  return utf16UnitsBytes(bytes);
}

// Columns a text takes, by Node's fallback East Asian width table (skipping ANSI SGR codes).
export function displayWidth(text: string): i64 {
  const bytes = stringToUtf8Bytes(text);
  const n = bytes.length;
  let i: usize = 0;
  let width: i64 = 0;
  while (i < n) {
    if (bytes[i]! === 0x1b && i + 1 < n && bytes[i + 1]! === 0x5b) {
      i += 2;
      while (i < n && bytes[i]! !== 0x6d) i++;
      if (i < n) i++;
      continue;
    }
    const b0 = bytes[i]! as u32;
    let step: usize = 1;
    if (b0 < 0x80) step = 1;
    else if (b0 < 0xe0) step = 2;
    else if (b0 < 0xf0) step = 3;
    else step = 4;
    if (i + step > n) step = n - i;
    let c = b0;
    if (step === 2) {
      c = ((b0 & 0x1f) << 6) | ((bytes[i + 1]! as u32) & 0x3f);
    } else if (step === 3) {
      c =
        ((b0 & 0x0f) << 12) |
        (((bytes[i + 1]! as u32) & 0x3f) << 6) |
        ((bytes[i + 2]! as u32) & 0x3f);
    } else if (step === 4) {
      c =
        ((b0 & 0x07) << 18) |
        (((bytes[i + 1]! as u32) & 0x3f) << 12) |
        (((bytes[i + 2]! as u32) & 0x3f) << 6) |
        ((bytes[i + 3]! as u32) & 0x3f);
    }
    i += step;
    const full =
      c >= 0x1100 &&
      (c <= 0x115f ||
        c === 0x2329 ||
        c === 0x232a ||
        (c >= 0x2e80 && c <= 0x3247 && c !== 0x303f) ||
        (c >= 0x3250 && c <= 0x4dbf) ||
        (c >= 0x4e00 && c <= 0xa4c6) ||
        (c >= 0xa960 && c <= 0xa97c) ||
        (c >= 0xac00 && c <= 0xd7a3) ||
        (c >= 0xf900 && c <= 0xfaff) ||
        (c >= 0xfe10 && c <= 0xfe19) ||
        (c >= 0xfe30 && c <= 0xfe6b) ||
        (c >= 0xff01 && c <= 0xff60) ||
        (c >= 0xffe0 && c <= 0xffe6) ||
        (c >= 0x1b000 && c <= 0x1b001) ||
        (c >= 0x1f200 && c <= 0x1f251) ||
        (c >= 0x1f300 && c <= 0x1f64f) ||
        (c >= 0x20000 && c <= 0x3fffd));
    const zero =
      c <= 0x1f ||
      (c >= 0x7f && c <= 0x9f) ||
      (c >= 0x300 && c <= 0x36f) ||
      (c >= 0x200b && c <= 0x200f) ||
      (c >= 0x20d0 && c <= 0x20ff) ||
      (c >= 0xfe00 && c <= 0xfe0f) ||
      (c >= 0xfe20 && c <= 0xfe2f) ||
      (c >= 0xe0100 && c <= 0xe01ef);
    width += full ? 2 : zero ? 0 : 1;
  }
  return width;
}

// Node's strEscape on raw UTF-8/WTF-8 bytes: single quotes unless the text holds one,
// then double quotes, then backticks (unless it holds backticks or `${`); escapes control
// characters, the quote, backslashes, C1 controls, and lone surrogates.
export function quoteBytesRange(
  bytes: Ref<u8[]>,
  start: usize,
  end: usize,
): string {
  let hasSingle = false;
  let hasDouble = false;
  let hasTick = false;
  let hasSplice = false;
  for (let i = start; i < end; i++) {
    const c = bytes[i]!;
    if (c === 39) hasSingle = true;
    else if (c === 34) hasDouble = true;
    else if (c === 96) hasTick = true;
    else if (c === 36 && i + 1 < end && bytes[i + 1]! === 123) hasSplice = true;
  }
  let quote: u8 = 39;
  if (hasSingle) {
    if (!hasDouble) quote = 34;
    else if (!hasTick && !hasSplice) quote = 96;
  }
  let outBytes: u8[] = [];
  outBytes.push(quote);
  let i = start;
  while (i < end) {
    const c = bytes[i]!;
    if (c === quote && quote === 39) {
      outBytes.push(92);
      outBytes.push(39);
      i++;
      continue;
    }
    if (c === 92) {
      outBytes.push(92);
      outBytes.push(92);
      i++;
      continue;
    }
    if (c < 0x20 || c === 0x7f) {
      if (c === 8) {
        outBytes.push(92);
        outBytes.push(98);
      } else if (c === 9) {
        outBytes.push(92);
        outBytes.push(116);
      } else if (c === 10) {
        outBytes.push(92);
        outBytes.push(110);
      } else if (c === 12) {
        outBytes.push(92);
        outBytes.push(102);
      } else if (c === 13) {
        outBytes.push(92);
        outBytes.push(114);
      } else {
        const hex = hexByteUpper(c);
        const esc = stringToUtf8Bytes(`\\x${hex}`);
        for (let k: usize = 0; k < esc.length; k++) outBytes.push(esc[k]!);
      }
      i++;
      continue;
    }
    // C1 controls U+0080..U+009F are C2 80..C2 9F in UTF-8.
    if (
      c === 0xc2 &&
      i + 1 < end &&
      bytes[i + 1]! >= 0x80 &&
      bytes[i + 1]! <= 0x9f
    ) {
      const hex = hexByteUpper(bytes[i + 1]!);
      const esc = stringToUtf8Bytes(`\\x${hex}`);
      for (let k: usize = 0; k < esc.length; k++) outBytes.push(esc[k]!);
      i += 2;
      continue;
    }
    if (i + 2 < end && isLoneSurrogateAt(bytes, i)) {
      const cp = decodeThreeByte(bytes, i);
      const esc = stringToUtf8Bytes(`\\u${hexU32Lower(cp)}`);
      for (let k: usize = 0; k < esc.length; k++) outBytes.push(esc[k]!);
      i += 3;
      continue;
    }
    outBytes.push(c);
    i++;
  }
  outBytes.push(quote);
  return new TextDecoder().decode(outBytes);
}

export function quoteString(s: string): string {
  const bytes = stringToUtf8Bytes(s);
  return quoteBytesRange(bytes, 0, bytes.length);
}

function makeSpaces(n: i64): string {
  if (n <= 0) return "";
  let out = "";
  for (let i: i64 = 0; i < n; i++) out += " ";
  return out;
}

function stylize(text: string, style: i32, colors: boolean): string {
  if (!colors || style === INSP_COLOR_NONE) return text;
  if (style === INSP_COLOR_STRING) return `\x1b[32m${text}\x1b[39m`;
  if (style === INSP_COLOR_NUMBER || style === INSP_COLOR_BOOL)
    return `\x1b[33m${text}\x1b[39m`;
  if (style === INSP_COLOR_NULL) return `\x1b[1m${text}\x1b[22m`;
  if (style === INSP_COLOR_UNDEFINED) return `\x1b[90m${text}\x1b[39m`;
  if (style === INSP_COLOR_SPECIAL) return `\x1b[36m${text}\x1b[39m`;
  if (style === INSP_COLOR_DATE) return `\x1b[35m${text}\x1b[39m`;
  return text;
}

function isIdentifierKey(key: string): boolean {
  const bytes = stringToUtf8Bytes(key);
  if (bytes.length === 0) return false;
  const b0 = bytes[0]!;
  if (!((b0 >= 97 && b0 <= 122) || (b0 >= 65 && b0 <= 90) || b0 === 95))
    return false;
  for (let i: usize = 1; i < bytes.length; i++) {
    const b = bytes[i]!;
    if (!(
      (b >= 97 && b <= 122) ||
      (b >= 65 && b <= 90) ||
      (b >= 48 && b <= 57) ||
      b === 95
    ))
      return false;
  }
  return true;
}

function indentLines(text: string, indent: i64): string {
  if (indent <= 0 || !text.includes("\n")) return text;
  const pad = makeSpaces(indent);
  const parts = text.split("\n");
  return parts.join(`\n${pad}`);
}

// Inspect start depth from Node's depth option: default 2 starts at 0.
export function inspectStartDepth(depth: f64): i64 {
  let d = depth;
  if (d !== d || d > 1e12) d = 1e12;
  if (d < -1e12) d = -1e12;
  return 2 - (Math.floor(d) as i64);
}

type InspectState = {
  indent: i64;
  depth: i64;
  hidden: boolean;
  compact: f64;
  whole: boolean;
  width: f64;
  flat: boolean;
  colors: boolean;
  circularIds: Set<i64>;
  seenRefs: Map<i64, i64>;
  activeRefs: Set<i64>;
  nextRefNum: i64;
};

function collectCircularIds(
  node: Ref<InspectNode>,
  ancestors: Mut<Set<i64>>,
  circular: Mut<Set<i64>>,
): void {
  if (node.refId > 0) {
    if (ancestors.has(node.refId)) {
      circular.add(node.refId);
      return;
    }
    ancestors.add(node.refId);
    for (let i: usize = 0; i < node.items.length; i++) {
      collectCircularIds(node.items[i]!, ancestors, circular);
    }
    ancestors.delete(node.refId);
    return;
  }
  for (let i: usize = 0; i < node.items.length; i++) {
    collectCircularIds(node.items[i]!, ancestors, circular);
  }
}

function inspectStringNode(
  state: Ref<InspectState>,
  node: Ref<InspectNode>,
): string {
  const bytes = node.hasRawBytes
    ? copyBytes(node.rawBytes)
    : stringToUtf8Bytes(node.text);
  let units = utf16UnitsBytes(bytes);
  let n = bytes.length;
  let remaining: i64 = 0;
  if (units > 10000) {
    remaining = units - 10000;
    let seen: i64 = 0;
    let i: usize = 0;
    while (i < bytes.length && seen < 10000) {
      const ch = bytes[i]!;
      if ((ch & 0xc0) !== 0x80) seen += ch >= 0xf0 ? 2 : 1;
      i++;
    }
    while (i < bytes.length && (bytes[i]! & 0xc0) === 0x80) i++;
    n = i;
    units = 10000;
  }
  let out = "";
  if (
    !state.flat &&
    !state.whole &&
    units > 16 &&
    (units as f64) > state.width - (state.indent as f64) - 4.0
  ) {
    let from: usize = 0;
    for (let i: usize = 0; i < n; i++) {
      if (bytes[i]! !== 10 && i !== n - 1) continue;
      if (from > 0) {
        out += ` +\n${makeSpaces(state.indent + 2)}`;
      }
      out += stylize(
        quoteBytesRange(bytes, from, i + 1),
        INSP_COLOR_STRING,
        state.colors,
      );
      from = i + 1;
    }
  } else {
    out += stylize(
      quoteBytesRange(bytes, 0, n),
      INSP_COLOR_STRING,
      state.colors,
    );
  }
  if (remaining > 0) {
    const suffix = remaining > 1 ? "s" : "";
    out += `... ${remaining} more character${suffix}`;
  }
  return out;
}

function inspBelow(
  state: Ref<InspectState>,
  output: Ref<string[]>,
  start: i64,
): boolean {
  const n = output.length as i64;
  let total = n + start;
  if (((total + n) as f64) > state.width) return false;
  for (let i: usize = 0; i < output.length; i++) {
    total += utf16Units(output[i]!);
    if ((total as f64) > state.width) return false;
  }
  return true;
}

function inspGroup(
  state: Ref<InspectState>,
  output: Ref<string[]>,
  more: boolean,
  numeric: boolean,
): string[] {
  const n = output.length;
  const length = more ? n - 1 : n;
  let widths: i64[] = [];
  let total: i64 = 0;
  let max: i64 = 0;
  for (let i: usize = 0; i < length; i++) {
    const w = displayWidth(output[i]!);
    widths.push(w);
    total += w + 2;
    if (max < w) max = w;
  }
  const actual = max + 2;
  let grouped: string[] = [];
  if (
    ((actual * 3 + state.indent) as f64) < state.width &&
    ((total as f64) / (actual as f64) > 5.0 || max <= 6)
  ) {
    const bias = Math.sqrt((actual as f64) - (total as f64) / (n as f64));
    const biased = Math.max((actual as f64) - 3.0 - bias, 1.0);
    const ideal = Math.floor(
      Math.sqrt(2.5 * biased * (length as f64)) / biased + 0.5,
    );
    const most = Math.min(
      Math.min(
        ideal,
        Math.floor((state.width - (state.indent as f64)) / (actual as f64)),
      ),
      Math.min(state.compact * 4.0, 15.0),
    );
    const columns: usize = most > 1.0 ? (most as usize) : 0;
    if (columns > 1) {
      let widest: i64[] = [];
      for (let i: usize = 0; i < columns; i++) {
        let line: i64 = 0;
        let j = i;
        while (j < length) {
          if (widths[j]! > line) line = widths[j]!;
          j += columns;
        }
        widest.push(line + 2);
      }
      let i: usize = 0;
      while (i < length) {
        const end = i + columns < length ? i + columns : length;
        let row = "";
        let j = i;
        while (j + 1 < end) {
          const item = output[j]!;
          const pad = widest[j - i]! - widths[j]! - 2;
          if (numeric) row += makeSpaces(pad);
          row += item;
          row += ", ";
          if (!numeric) row += makeSpaces(pad);
          j++;
        }
        if (numeric) {
          const pad = widest[j - i]! - widths[j]! - 2;
          row += makeSpaces(pad);
        }
        row += output[j]!;
        grouped.push(row);
        i += columns;
      }
      if (more) {
        grouped.push(output[n - 1]!);
      }
    }
  }
  return grouped;
}

function inspReduce(
  state: Ref<InspectState>,
  output: Ref<string[]>,
  open: string,
  close: string,
  isArray: boolean,
  more: boolean,
  numeric: boolean,
  recurse: i64,
): string {
  const entries = output.length;
  if (state.whole) {
    const one = !open.includes("\n") && inspBelow(state, output, 0);
    let out = open;
    if (one || open.length === 1) out += " ";
    else out += `\n${makeSpaces(state.indent + 2)}`;
    for (let i: usize = 0; i < output.length; i++) {
      if (i > 0 && one) out += ", ";
      else if (i > 0) out += `,\n${makeSpaces(state.indent + 2)}`;
      out += output[i]!;
    }
    out += ` ${close}`;
    return out;
  }
  let lines: string[] = [];
  let useGrouped = false;
  if (isArray && entries > 6 && state.compact >= 1.0 && !state.flat) {
    const grouped = inspGroup(state, output, more, numeric);
    if (grouped.length > 0) {
      lines = grouped;
      useGrouped = true;
    }
  }
  const activeCount = useGrouped ? lines.length : entries;
  if (
    state.flat ||
    (state.compact >= 1.0 &&
      ((state.depth - recurse) as f64) < state.compact &&
      entries === activeCount &&
      !open.includes("\n"))
  ) {
    const start = (activeCount as i64) + state.indent + utf16Units(open) + 10;
    const fits = useGrouped
      ? inspBelow(state, lines, start)
      : inspBelow(state, output, start);
    if (state.flat || fits) {
      let joined = "";
      for (let i: usize = 0; i < activeCount; i++) {
        if (i > 0) joined += ", ";
        joined += useGrouped ? lines[i]! : output[i]!;
      }
      if (!joined.includes("\n")) {
        return `${open} ${joined} ${close}`;
      }
    }
  }
  let out = open;
  const innerPad = makeSpaces(state.indent + 2);
  for (let i: usize = 0; i < activeCount; i++) {
    if (i > 0) out += ",";
    out += `\n${innerPad}${useGrouped ? lines[i]! : output[i]!}`;
  }
  out += `\n${makeSpaces(state.indent)}${close}`;
  return out;
}

function inspColon(state: Ref<InspectState>, valText: string): string {
  if (!state.whole || (displayWidth(valText) as f64) <= state.width) {
    return ": ";
  }
  return `:\n${makeSpaces(state.indent + 1)}`;
}

function inspectNodeRec(
  state: Mut<InspectState>,
  node: Ref<InspectNode>,
  recurse: i64,
): string {
  if (node.kind === FSH_INSP_TEXT) {
    return stylize(node.text, node.colorStyle, state.colors);
  }
  if (node.kind === FSH_INSP_STRING) {
    return inspectStringNode(state, node);
  }
  if (node.kind === FSH_INSP_VARIANT) {
    let out = node.text;
    if (node.items.length > 0) {
      out += "(";
      state.indent += 2;
      for (let i: usize = 0; i < node.items.length; i++) {
        if (i > 0) out += ", ";
        out += inspectNodeRec(state, node.items[i]!, recurse);
      }
      state.indent -= 2;
      out += ")";
    }
    return out;
  }

  // Circular reference handling when refId > 0.
  let refPrefix = "";
  let pushedRef = false;
  if (node.refId > 0 && state.circularIds.has(node.refId)) {
    const existing = state.seenRefs.get(node.refId);
    if (state.activeRefs.has(node.refId) && existing !== undefined) {
      return stylize(
        `[Circular *${existing!}]`,
        INSP_COLOR_SPECIAL,
        state.colors,
      );
    }
    let assigned: i64 = 0;
    if (existing !== undefined) {
      assigned = existing!;
    } else {
      assigned = state.nextRefNum;
      state.nextRefNum += 1;
      state.seenRefs.set(node.refId, assigned);
    }
    refPrefix = stylize(
      `<ref *${assigned}> `,
      INSP_COLOR_SPECIAL,
      state.colors,
    );
    state.activeRefs.add(node.refId);
    pushedRef = true;
  }

  const close = node.kind === FSH_INSP_ARRAY ? "]" : "}";
  const count = node.items.length as i64;
  const size = node.kind === FSH_INSP_OBJECT ? count : node.size;
  let fields: i64 = 0;
  if (node.kind === FSH_INSP_MAP || node.kind === FSH_INSP_SET) {
    while (fields < count && node.hasKey[(count - 1 - fields) as usize]!) {
      fields++;
    }
  }

  if (node.error && size === 0) {
    if (pushedRef) state.activeRefs.delete(node.refId);
    return `${refPrefix}${indentLines(node.text, state.indent)}`;
  }
  if (node.error && recurse > 2) {
    if (pushedRef) state.activeRefs.delete(node.refId);
    return `${refPrefix}${stylize(node.cut, INSP_COLOR_SPECIAL, state.colors)}`;
  }

  const text = node.error ? indentLines(node.text, state.indent) : node.text;
  let open = "";
  let cut = "";
  if (node.kind === FSH_INSP_ARRAY && node.text.length > 0) {
    open = `${text}(${size}) [`;
    cut = `[${text}]`;
  } else if (node.kind === FSH_INSP_ARRAY) {
    open = "[";
    cut = "[Array]";
  } else if (node.kind === FSH_INSP_OBJECT) {
    open = node.text.length > 0 ? `${text} {` : "{";
    cut = node.text.length > 0 ? `[${text}]` : "[Object]";
  } else {
    const kindName = node.kind === FSH_INSP_MAP ? "Map" : "Set";
    if (node.text.length > 0) {
      open = `${text}(${size}) [${kindName}] {`;
      cut = `[${text} [${kindName}]]`;
    } else {
      open = `${kindName}(${size}) {`;
      cut = `[${kindName}]`;
    }
  }

  const hidden = state.hidden && node.kind === FSH_INSP_ARRAY;
  if ((size === 0 && fields === 0 && !hidden) || recurse > 2) {
    if (pushedRef) state.activeRefs.delete(node.refId);
    if (recurse > 2 && !(size === 0 && fields === 0 && !hidden)) {
      return `${refPrefix}${stylize(cut, INSP_COLOR_SPECIAL, state.colors)}`;
    }
    return `${refPrefix}${open}${close}`;
  }

  const nextRecurse = recurse + 1;
  state.depth = nextRecurse;
  let kept = node.kind === FSH_INSP_MAP ? (count - fields) / 2 : count - fields;
  if (state.flat && node.kind !== FSH_INSP_OBJECT && kept > 3) kept = 3;
  const rest = size - kept;
  let output: string[] = [];
  let numeric = true;
  state.indent += 2;

  for (let i: i64 = 0; i < kept; i++) {
    if (node.kind === FSH_INSP_MAP) {
      const k = inspectNodeRec(
        state,
        node.items[(2 * i) as usize]!,
        nextRecurse,
      );
      const x = inspectNodeRec(
        state,
        node.items[(2 * i + 1) as usize]!,
        nextRecurse,
      );
      output.push(`${k} => ${x}`);
      continue;
    }
    const three: i64 = state.whole && node.kind === FSH_INSP_OBJECT ? 1 : 0;
    state.indent += three;
    const x = inspectNodeRec(state, node.items[i as usize]!, nextRecurse);
    state.indent -= three;
    if (!node.items[i as usize]!.numeric) numeric = false;
    if (node.kind !== FSH_INSP_OBJECT) {
      output.push(x);
      continue;
    }
    const key = node.keys[i as usize]!;
    let entry = "";
    if (key === "__proto__") {
      entry = "['__proto__']";
    } else if (
      isIdentifierKey(key) ||
      ((node.error || node.shown) && key.startsWith("["))
    ) {
      entry = key;
    } else {
      entry = quoteString(key);
    }
    entry += inspColon(state, x);
    entry += x;
    output.push(entry);
  }
  state.indent -= 2;

  if (rest > 0) {
    const suffix = rest > 1 ? "s" : "";
    output.push(
      stylize(
        `... ${rest} more item${suffix}`,
        INSP_COLOR_SPECIAL,
        state.colors,
      ),
    );
  }

  state.indent += 2;
  for (let i: i64 = count - fields; i < count; i++) {
    const key = node.keys[i as usize]!;
    let entry = isIdentifierKey(key) ? key : quoteString(key);
    const bump: i64 = state.whole ? 1 : 0;
    state.indent += bump;
    const x = inspectNodeRec(state, node.items[i as usize]!, nextRecurse);
    state.indent -= bump;
    entry += inspColon(state, x);
    entry += x;
    output.push(entry);
  }
  state.indent -= 2;

  if (hidden) {
    output.push(`[length]: ${size}`);
    if (size < (output.length as i64)) numeric = false;
  }

  const body = inspReduce(
    state,
    output,
    `${refPrefix}${open}`,
    close,
    node.kind === FSH_INSP_ARRAY,
    output.length > 100,
    numeric,
    nextRecurse,
  );
  if (pushedRef) state.activeRefs.delete(node.refId);
  return body;
}

export function inspectNodeWithOptions(
  node: Ref<InspectNode>,
  options: Ref<InspectOptions>,
): string {
  let ancestors = new Set<i64>();
  let circularIds = new Set<i64>();
  collectCircularIds(node, ancestors, circularIds);
  let state: InspectState = {
    indent: 0,
    depth: 0,
    hidden: options.showHidden,
    compact: options.compact,
    whole: options.compactWhole,
    width: options.breakLength,
    flat: options.flat,
    colors: options.colors,
    circularIds,
    seenRefs: new Map<i64, i64>(),
    activeRefs: new Set<i64>(),
    nextRefNum: 1,
  };
  const start = inspectStartDepth(options.depth);
  return inspectNodeRec(state, node, start);
}

export function inspectNodeAt(
  node: Ref<InspectNode>,
  start: i64,
  compact: f64,
  compactWhole: boolean,
  width: f64,
  hidden = false,
  flat = false,
  colors = false,
): string {
  let ancestors = new Set<i64>();
  let circularIds = new Set<i64>();
  collectCircularIds(node, ancestors, circularIds);
  let state: InspectState = {
    indent: 0,
    depth: 0,
    hidden,
    compact,
    whole: compactWhole,
    width,
    flat,
    colors,
    circularIds,
    seenRefs: new Map<i64, i64>(),
    activeRefs: new Set<i64>(),
    nextRefNum: 1,
  };
  return inspectNodeRec(state, node, start);
}

export function inspectNode(node: Ref<InspectNode>): string {
  const opts = defaultInspectOptions();
  return inspectNodeWithOptions(node, opts);
}

// The value as console.log prints it: a string on its own unquoted, anything else inspected.
export function inspectDone(node: Ref<InspectNode>): string {
  if (node.kind === FSH_INSP_STRING) {
    return node.hasRawBytes ? decodeWtf8ToString(node.rawBytes) : node.text;
  }
  return inspectNode(node);
}

// Power-assert diagram formatter matching fsh_rt_panic_power.
export function formatPowerAssert(
  header: string,
  columns: Ref<i64[]>,
  trees: Ref<(InspectNode | undefined)[]>,
): string {
  const n = columns.length < trees.length ? columns.length : trees.length;
  let shown: (string | undefined)[] = [];
  for (let i: usize = 0; i < n; i++) {
    if (trees[i] === undefined) {
      shown.push(undefined);
      continue;
    }
    const raw = inspectNode(trees[i]!);
    const bytes = stringToUtf8Bytes(raw);
    let outBytes: u8[] = [];
    for (let j: usize = 0; j < bytes.length; j++) {
      if (bytes[j]! !== 10) {
        outBytes.push(bytes[j]!);
      } else {
        outBytes.push(32);
        while (j + 1 < bytes.length && bytes[j + 1]! === 32) j++;
      }
    }
    shown.push(new TextDecoder().decode(outBytes));
  }

  let out = `${header}\n`;
  let at: i64 = 0;
  for (let i: usize = 0; i < n; i++) {
    if (shown[i] === undefined) continue;
    out += makeSpaces(columns[i]! - at);
    out += "|";
    at = columns[i]! + 1;
  }
  for (let rev: usize = n; rev > 0; rev--) {
    const i = rev - 1;
    if (shown[i] === undefined) continue;
    out += "\n";
    let reached: i64 = 0;
    for (let j: usize = 0; j < n && columns[j]! < columns[i]!; j++) {
      if (shown[j] === undefined) continue;
      out += makeSpaces(columns[j]! - reached);
      out += "|";
      reached = columns[j]! + 1;
    }
    out += makeSpaces(columns[i]! - reached);
    out += shown[i]!;
  }
  return out;
}

function tableCell(node: Ref<InspectNode>): string {
  const start: i64 =
    node.kind === FSH_INSP_OBJECT && !node.error && node.items.length > 2
      ? 3
      : 2;
  return inspectNodeAt(node, start, 3.0, false, 80.0, false, true, false);
}

function tableArrayIndex(key: string): i64 {
  const bytes = stringToUtf8Bytes(key);
  if (bytes.length === 0) return -1;
  if (bytes[0]! === 48 && bytes.length > 1) return -1;
  let val: i64 = 0;
  for (let i: usize = 0; i < bytes.length; i++) {
    const b = bytes[i]!;
    if (b < 48 || b > 57 || val > 429496729) return -1;
    val = val * 10 + ((b - 48) as i64);
  }
  return val < 4294967295 ? val : -1;
}

function tableRule(
  widths: Ref<i64[]>,
  left: string,
  middle: string,
  right: string,
): string {
  let out = left;
  for (let i: usize = 0; i < widths.length; i++) {
    if (i > 0) out += middle;
    const count = widths[i]! + 2;
    for (let j: i64 = 0; j < count; j++) out += "─";
  }
  out += right;
  return out;
}

function tableGetOrAddCol(
  colNames: Mut<string[]>,
  colCells: Mut<string[][]>,
  rows: i64,
  name: string,
): usize {
  for (let i: usize = 0; i < colNames.length; i++) {
    if (colNames[i]! === name) return i;
  }
  colNames.push(name);
  let cells: string[] = [];
  for (let r: i64 = 0; r < rows; r++) cells.push("");
  colCells.push(cells);
  return colNames.length - 1;
}

// console.table layout matching fsh_rt_console_table.
export function formatConsoleTable(node: Ref<InspectNode>): string {
  const collection = node.kind === FSH_INSP_MAP || node.kind === FSH_INSP_SET;
  if (
    !collection &&
    node.kind !== FSH_INSP_ARRAY &&
    !(node.kind === FSH_INSP_OBJECT && !node.error)
  ) {
    return inspectDone(node);
  }
  const count = node.items.length as i64;
  let fields: i64 = 0;
  if (collection) {
    while (fields < count && node.hasKey[(count - 1 - fields) as usize]!) {
      fields++;
    }
  }
  const rows =
    node.kind === FSH_INSP_MAP ? (count - fields) / 2 : count - fields;

  let colNames: string[] = [];
  let colCells: string[][] = [];

  const indexCol = tableGetOrAddCol(
    colNames,
    colCells,
    rows,
    collection ? "(iteration index)" : "(index)",
  );
  for (let i: i64 = 0; i < rows; i++) {
    colCells[indexCol]![i as usize] =
      node.kind === FSH_INSP_OBJECT ? node.keys[i as usize]! : `${i}`;
  }

  if (node.kind === FSH_INSP_MAP) {
    const keyCol = tableGetOrAddCol(colNames, colCells, rows, "Key");
    const valCol = tableGetOrAddCol(colNames, colCells, rows, "Values");
    for (let i: i64 = 0; i < rows; i++) {
      colCells[keyCol]![i as usize] = tableCell(node.items[(2 * i) as usize]!);
      colCells[valCol]![i as usize] = tableCell(
        node.items[(2 * i + 1) as usize]!,
      );
    }
  } else if (node.kind === FSH_INSP_SET) {
    const valCol = tableGetOrAddCol(colNames, colCells, rows, "Values");
    for (let i: i64 = 0; i < rows; i++) {
      colCells[valCol]![i as usize] = tableCell(node.items[i as usize]!);
    }
  } else {
    let hasValues = false;
    let valueCells: string[] = [];
    for (let r: i64 = 0; r < rows; r++) valueCells.push("");
    for (let i: i64 = 0; i < rows; i++) {
      const idx = i as usize;
      const rowKind = node.items[idx]!.kind;
      if (
        rowKind === FSH_INSP_TEXT ||
        rowKind === FSH_INSP_STRING ||
        rowKind === FSH_INSP_VARIANT
      ) {
        hasValues = true;
        valueCells[idx] = tableCell(node.items[idx]!);
        continue;
      }
      if (rowKind === FSH_INSP_MAP || rowKind === FSH_INSP_SET) continue;
      for (let j: usize = 0; j < node.items[idx]!.items.length; j++) {
        const colName =
          rowKind === FSH_INSP_ARRAY ? `${j}` : node.items[idx]!.keys[j]!;
        const col = tableGetOrAddCol(colNames, colCells, rows, colName);
        colCells[col]![idx] = tableCell(node.items[idx]!.items[j]!);
      }
    }
    // Array-index keys come first, in numeric order.
    for (let i: usize = 2; i < colNames.length; i++) {
      const at = tableArrayIndex(colNames[i]!);
      if (at < 0) continue;
      let j = i;
      while (j > 1) {
        const before = tableArrayIndex(colNames[j - 1]!);
        if (before >= 0 && before <= at) break;
        const tmpName = colNames[j]!;
        colNames[j] = colNames[j - 1]!;
        colNames[j - 1] = tmpName;
        const tmpCells = colCells[j]!.clone();
        colCells[j] = colCells[j - 1]!.clone();
        colCells[j - 1] = tmpCells;
        j--;
      }
    }
    if (hasValues) {
      colNames.push("Values");
      colCells.push(valueCells);
    }
  }

  let widths: i64[] = [];
  for (let i: usize = 0; i < colNames.length; i++) {
    let w = displayWidth(colNames[i]!);
    for (let r: i64 = 0; r < rows; r++) {
      const cw = displayWidth(colCells[i]![r as usize]!);
      if (cw > w) w = cw;
    }
    widths.push(w);
  }

  let out = tableRule(widths, "┌", "┬", "┐");
  // Header row
  out += "\n│ ";
  for (let i: usize = 0; i < colNames.length; i++) {
    if (i > 0) out += " │ ";
    const cell = colNames[i]!;
    out += cell;
    out += makeSpaces(widths[i]! - displayWidth(cell));
  }
  out += " │\n";
  out += tableRule(widths, "├", "┼", "┤");
  for (let r: i64 = 0; r < rows; r++) {
    out += "\n│ ";
    for (let i: usize = 0; i < colNames.length; i++) {
      if (i > 0) out += " │ ";
      const cell = colCells[i]![r as usize]!;
      out += cell;
      out += makeSpaces(widths[i]! - displayWidth(cell));
    }
    out += " │";
  }
  out += "\n";
  out += tableRule(widths, "└", "┴", "┘");
  return out;
}

// Skips JavaScript whitespace (ASCII + NBSP, BOM, line/paragraph separators, etc.).
function jsSkipWhitespace(bytes: Ref<u8[]>, start: usize): usize {
  let i = start;
  const n = bytes.length;
  while (i < n) {
    const b = bytes[i]!;
    if (b === 32 || (b >= 9 && b <= 13)) {
      i++;
      continue;
    }
    // U+00A0 NBSP: C2 A0
    if (b === 0xc2 && i + 1 < n && bytes[i + 1]! === 0xa0) {
      i += 2;
      continue;
    }
    // U+FEFF BOM: EF BB BF
    if (
      b === 0xef &&
      i + 2 < n &&
      bytes[i + 1]! === 0xbb &&
      bytes[i + 2]! === 0xbf
    ) {
      i += 3;
      continue;
    }
    // U+2000..U+200A, U+2028, U+2029, U+202F, U+205F: E2 80 xx / E2 81 9F
    if (b === 0xe2 && i + 2 < n) {
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      if (
        b1 === 0x80 &&
        ((b2 >= 0x80 && b2 <= 0x8a) ||
          b2 === 0xa8 ||
          b2 === 0xa9 ||
          b2 === 0xaf)
      ) {
        i += 3;
        continue;
      }
      if (b1 === 0x81 && b2 === 0x9f) {
        i += 3;
        continue;
      }
    }
    // U+3000 IDEOGRAPHIC SPACE: E3 80 80
    if (
      b === 0xe3 &&
      i + 2 < n &&
      bytes[i + 1]! === 0x80 &&
      bytes[i + 2]! === 0x80
    ) {
      i += 3;
      continue;
    }
    // U+1680: E1 9A 80
    if (
      b === 0xe1 &&
      i + 2 < n &&
      bytes[i + 1]! === 0x9a &&
      bytes[i + 2]! === 0x80
    ) {
      i += 3;
      continue;
    }
    break;
  }
  return i;
}

function hexDigitVal(b: u8): i32 {
  if (b >= 48 && b <= 57) return (b - 48) as i32;
  if (b >= 65 && b <= 70) return (b - 55) as i32;
  if (b >= 97 && b <= 102) return (b - 87) as i32;
  return 16;
}

// JavaScript parseInt(s) with no radix, returning f64 (preserving -0 and NaN).
export function jsParseInt(s: string): f64 {
  const bytes = stringToUtf8Bytes(s);
  const n = bytes.length;
  let i = jsSkipWhitespace(bytes, 0);
  const negative = i < n && bytes[i]! === 45;
  if (i < n && (bytes[i]! === 45 || bytes[i]! === 43)) i++;
  const isHex =
    i + 1 < n &&
    bytes[i]! === 48 &&
    (bytes[i + 1]! === 120 || bytes[i + 1]! === 88);
  if (isHex) i += 2;
  const start = i;
  let v: f64 = 0.0;
  if (isHex) {
    while (i < n && hexDigitVal(bytes[i]!) < 16) {
      v = v * 16.0 + (hexDigitVal(bytes[i]!) as f64);
      i++;
    }
  } else {
    while (i < n && bytes[i]! >= 48 && bytes[i]! <= 57) i++;
    if (i > start) {
      const sub = new TextDecoder().decode(bytes.slice(start as i64, i as i64));
      v = parseFloat(sub) ?? Number.NaN;
    }
  }
  if (i === start) return Number.NaN;
  return negative ? -v : v;
}

// JavaScript parseFloat(s), preserving -0 and NaN.
export function jsParseFloat(s: string): f64 {
  const bytes = stringToUtf8Bytes(s);
  const n = bytes.length;
  let i = jsSkipWhitespace(bytes, 0);
  if (i >= n) return Number.NaN;
  const start = i;
  if (bytes[i]! === 45 || bytes[i]! === 43) i++;
  if (i + 8 <= n) {
    const rest = new TextDecoder().decode(
      bytes.slice(i as i64, (i + 8) as i64),
    );
    if (rest === "Infinity") {
      return bytes[start]! === 45
        ? -Number.POSITIVE_INFINITY
        : Number.POSITIVE_INFINITY;
    }
  }
  let hasDigits = false;
  while (i < n && bytes[i]! >= 48 && bytes[i]! <= 57) {
    hasDigits = true;
    i++;
  }
  if (i < n && bytes[i]! === 46) {
    i++;
    while (i < n && bytes[i]! >= 48 && bytes[i]! <= 57) {
      hasDigits = true;
      i++;
    }
  }
  if (!hasDigits) return Number.NaN;
  if (i < n && (bytes[i]! === 101 || bytes[i]! === 69)) {
    let e = i + 1;
    if (e < n && (bytes[e]! === 45 || bytes[e]! === 43)) e++;
    let expDigits = false;
    while (e < n && bytes[e]! >= 48 && bytes[e]! <= 57) {
      expDigits = true;
      e++;
    }
    if (expDigits) i = e;
  }
  const sub = new TextDecoder().decode(bytes.slice(start as i64, i as i64));
  return parseFloat(sub) ?? Number.NaN;
}

// JavaScript Number(s): empty/whitespace -> 0, 0x/0b/0o, Infinity, decimal, NaN on trailing junk.
export function jsToNumber(s: string): f64 {
  const bytes = stringToUtf8Bytes(s);
  const n = bytes.length;
  let i = jsSkipWhitespace(bytes, 0);
  if (i >= n) return 0.0;
  // Find end before trailing ASCII or multi-byte Unicode whitespace.
  let end = n;
  while (end > i) {
    if (jsSkipWhitespace(bytes, end - 1) === end) {
      end -= 1;
    } else if (end >= i + 2 && jsSkipWhitespace(bytes, end - 2) === end) {
      end -= 2;
    } else if (end >= i + 3 && jsSkipWhitespace(bytes, end - 3) === end) {
      end -= 3;
    } else {
      break;
    }
  }
  const sub = new TextDecoder().decode(bytes.slice(i as i64, end as i64));
  if (sub === "Infinity" || sub === "+Infinity")
    return Number.POSITIVE_INFINITY;
  if (sub === "-Infinity") return -Number.POSITIVE_INFINITY;
  if (sub.length >= 2 && sub.startsWith("0")) {
    const c1 = sub.slice(1, 2);
    if (c1 === "x" || c1 === "X") {
      if (sub.length === 2) return Number.NaN;
      let v: f64 = 0.0;
      const b = stringToUtf8Bytes(sub);
      for (let k: usize = 2; k < b.length; k++) {
        const d = hexDigitVal(b[k]!);
        if (d >= 16) return Number.NaN;
        v = v * 16.0 + (d as f64);
      }
      return v;
    }
    if (c1 === "b" || c1 === "B") {
      if (sub.length === 2) return Number.NaN;
      let v: f64 = 0.0;
      const b = stringToUtf8Bytes(sub);
      for (let k: usize = 2; k < b.length; k++) {
        if (b[k]! !== 48 && b[k]! !== 49) return Number.NaN;
        v = v * 2.0 + ((b[k]! - 48) as f64);
      }
      return v;
    }
    if (c1 === "o" || c1 === "O") {
      if (sub.length === 2) return Number.NaN;
      let v: f64 = 0.0;
      const b = stringToUtf8Bytes(sub);
      for (let k: usize = 2; k < b.length; k++) {
        if (b[k]! < 48 || b[k]! > 55) return Number.NaN;
        v = v * 8.0 + ((b[k]! - 48) as f64);
      }
      return v;
    }
  }
  const b = stringToUtf8Bytes(sub);
  let k: usize = 0;
  if (k < b.length && (b[k]! === 45 || b[k]! === 43)) k++;
  let hasDigits = false;
  while (k < b.length && b[k]! >= 48 && b[k]! <= 57) {
    hasDigits = true;
    k++;
  }
  if (k < b.length && b[k]! === 46) {
    k++;
    while (k < b.length && b[k]! >= 48 && b[k]! <= 57) {
      hasDigits = true;
      k++;
    }
  }
  if (!hasDigits) return Number.NaN;
  if (k < b.length && (b[k]! === 101 || b[k]! === 69)) {
    k++;
    if (k < b.length && (b[k]! === 45 || b[k]! === 43)) k++;
    let expDigits = false;
    while (k < b.length && b[k]! >= 48 && b[k]! <= 57) {
      expDigits = true;
      k++;
    }
    if (!expDigits) return Number.NaN;
  }
  if (k !== b.length) return Number.NaN;
  return parseFloat(sub) ?? Number.NaN;
}

// JSON string escaping for %j on string arguments.
export function jsonEscapeString(s: string): string {
  const bytes = stringToUtf8Bytes(s);
  let outBytes: u8[] = [];
  outBytes.push(34);
  for (let i: usize = 0; i < bytes.length; i++) {
    const c = bytes[i]!;
    if (c === 34) {
      outBytes.push(92);
      outBytes.push(34);
    } else if (c === 92) {
      outBytes.push(92);
      outBytes.push(92);
    } else if (c === 8) {
      outBytes.push(92);
      outBytes.push(98);
    } else if (c === 9) {
      outBytes.push(92);
      outBytes.push(116);
    } else if (c === 10) {
      outBytes.push(92);
      outBytes.push(110);
    } else if (c === 12) {
      outBytes.push(92);
      outBytes.push(102);
    } else if (c === 13) {
      outBytes.push(92);
      outBytes.push(114);
    } else if (c < 0x20) {
      const esc = stringToUtf8Bytes(`\\u00${hexByteLower(c)}`);
      for (let k: usize = 0; k < esc.length; k++) outBytes.push(esc[k]!);
    } else {
      outBytes.push(c);
    }
  }
  outBytes.push(34);
  return new TextDecoder().decode(outBytes);
}

function fargPlain(a: Ref<FormatArg>): string {
  if (a.kind === FSH_FARG_STRING) return a.text;
  if (a.kind === FSH_FARG_INT) return `${a.whole}`;
  if (a.kind === FSH_FARG_UINT) return `${a.whole as u64}`;
  if (a.kind === FSH_FARG_FLOAT) {
    if (a.whole !== 0) return formatF32(a.number as f32);
    return formatF64(a.number);
  }
  if (a.kind === FSH_FARG_BOOL) return a.whole !== 0 ? "true" : "false";
  if (a.kind === FSH_FARG_DIGITS) return a.text;
  if (a.kind === FSH_FARG_BIGINT) return `${a.text}n`;
  return "null";
}

function fargInspect(a: Ref<FormatArg>, depth: i64, hidden: boolean): string {
  if (a.kind !== FSH_FARG_STRING && a.kind !== FSH_FARG_PARTS) {
    return fargPlain(a);
  }
  if (a.kind === FSH_FARG_STRING) {
    const quoted = inspectString(a.text);
    return inspectNodeAt(
      quoted,
      2 - depth,
      3.0,
      false,
      80.0,
      hidden,
      false,
      false,
    );
  }
  if (a.tree !== undefined) {
    return inspectNodeAt(
      a.tree!,
      2 - depth,
      3.0,
      false,
      80.0,
      hidden,
      false,
      false,
    );
  }
  return a.text;
}

function fargString(a: Ref<FormatArg>): string {
  if (a.kind === FSH_FARG_STRING || a.kind === FSH_FARG_PARTS) return a.text;
  if (a.kind === FSH_FARG_FLOAT) {
    if (a.whole !== 0) {
      const f = a.number as f32;
      return `${f}`;
    }
    return `${a.number}`;
  }
  return fargPlain(a);
}

function fargNumeric(a: Ref<FormatArg>, spec: u8): string {
  if (
    a.kind === FSH_FARG_INT ||
    a.kind === FSH_FARG_UINT ||
    a.kind === FSH_FARG_DIGITS ||
    (a.kind === FSH_FARG_BIGINT && spec !== 102)
  ) {
    return fargPlain(a);
  }
  if (spec === 100 && a.kind === FSH_FARG_FLOAT) {
    return fargPlain(a);
  }
  let x = Number.NaN;
  if (spec === 100 && a.kind !== FSH_FARG_STRING && a.kind !== FSH_FARG_PARTS) {
    x = a.kind === FSH_FARG_BOOL ? (a.whole as f64) : 0.0;
  } else {
    const text = a.kind === FSH_FARG_BIGINT ? a.text : fargString(a);
    if (spec === 100) x = jsToNumber(text);
    else if (spec === 102) x = jsParseFloat(text);
    else x = jsParseInt(text);
  }
  return formatF64(x);
}

function fargJson(a: Ref<FormatArg>): { ok: boolean; text: string } {
  if (a.kind === FSH_FARG_BIGINT) return { ok: false, text: "" };
  if (a.kind === FSH_FARG_PARTS) {
    if (a.json === undefined) return { ok: false, text: "" };
    return { ok: true, text: a.json! };
  }
  if (a.kind === FSH_FARG_STRING) {
    return { ok: true, text: jsonEscapeString(a.text) };
  }
  if (a.kind === FSH_FARG_FLOAT) {
    const x = a.number;
    if (
      x !== x ||
      x === Number.POSITIVE_INFINITY ||
      x === -Number.POSITIVE_INFINITY
    ) {
      return { ok: true, text: "null" };
    }
    return { ok: true, text: fargPlain(a) };
  }
  return { ok: true, text: fargPlain(a) };
}

function isFormatSpecifier(b: u8): boolean {
  // 's', 'd', 'i', 'f', 'o', 'O', 'c', 'j'
  return (
    b === 115 ||
    b === 100 ||
    b === 105 ||
    b === 102 ||
    b === 111 ||
    b === 79 ||
    b === 99 ||
    b === 106
  );
}

// Node's util.format (formatWithOptionsInternal) matching fsh_rt_format.
export function formatUtil(args: Ref<FormatArg[]>): FormatResult {
  const n = args.length;
  let out = "";
  let a: usize = 0;
  let join = "";

  if (n > 1 && args[0]!.kind === FSH_FARG_STRING) {
    const fmtBytes = stringToUtf8Bytes(args[0]!.text);
    const length = fmtBytes.length;
    let last: usize = 0;
    let i: usize = 0;
    while (i + 1 < length) {
      if (fmtBytes[i]! !== 37) {
        i++;
        continue;
      }
      i++;
      const next = fmtBytes[i]!;
      if (next === 37) {
        out += new TextDecoder().decode(fmtBytes.slice(last as i64, i as i64));
        last = i + 1;
        i++;
        continue;
      }
      if (a + 1 === n || !isFormatSpecifier(next)) {
        i++;
        continue;
      }
      a++;
      if (last !== i - 1) {
        out += new TextDecoder().decode(
          fmtBytes.slice(last as i64, (i - 1) as i64),
        );
      }
      if (next === 106) {
        // %j
        const jres = fargJson(args[a]!);
        if (!jres.ok) {
          const msg =
            args[a]!.kind === FSH_FARG_BIGINT
              ? "'%j' was given a bigint, which JSON has no number for"
              : "'%j' was given a value JSON can't write; give it '@derive(Json)' or format it with '%o'";
          return { ok: false, output: "", error: msg };
        }
        out += jres.text;
      } else if (next === 115) {
        // %s
        if (args[a]!.kind === FSH_FARG_PARTS)
          out += fargInspect(args[a]!, 0, false);
        else out += fargPlain(args[a]!);
      } else if (next === 111) {
        // %o
        out += fargInspect(args[a]!, 4, true);
      } else if (next === 79) {
        // %O
        out += fargInspect(args[a]!, 2, false);
      } else if (next !== 99) {
        // %d, %i, %f (ignore %c)
        out += fargNumeric(args[a]!, next);
      }
      last = i + 1;
      i++;
    }
    if (last !== 0) {
      a++;
      join = " ";
      if (last < length) {
        out += new TextDecoder().decode(
          fmtBytes.slice(last as i64, length as i64),
        );
      }
    }
  }

  while (a < n) {
    out += join;
    join = " ";
    if (args[a]!.kind === FSH_FARG_STRING) out += fargPlain(args[a]!);
    else out += fargInspect(args[a]!, 2, false);
    a++;
  }

  return { ok: true, output: out, error: "" };
}

export function inspectWithArg(
  a: Ref<FormatArg>,
  start: i64,
  compact: f64,
  whole: boolean,
  width: f64,
): string {
  if (a.kind !== FSH_FARG_STRING && a.kind !== FSH_FARG_PARTS) {
    return fargPlain(a);
  }
  if (a.kind === FSH_FARG_STRING) {
    const quoted = inspectString(a.text);
    return inspectNodeAt(
      quoted,
      start,
      compact,
      whole,
      width,
      false,
      false,
      false,
    );
  }
  if (a.tree !== undefined) {
    return inspectNodeAt(
      a.tree!,
      start,
      compact,
      whole,
      width,
      false,
      false,
      false,
    );
  }
  return a.text;
}
