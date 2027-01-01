// Unicode normalization (NFC, NFD, NFKC, NFKD) and UAX #29 extended grapheme cluster
// segmentation in Fish, over the generated tables in src/unicode.fsh.
import { UNICODE_TABLES, UNICODE_VERSION } from "../../unicode.fsh";

export { UNICODE_VERSION };

// Runtime allocation, string, and array helpers imported from the core runtime for the C ABI.
declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_str_points(s: MutPtr<u8>, n: MutPtr<i64>): MutPtr<u32>;
declare function fsh_rt_str_from_points(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8>;
declare function fsh_rt_array_reserve(a: MutPtr<u8>, size: i64): void;

export const UNICODE_FORM_NFC: i32 = 0;
export const UNICODE_FORM_NFD: i32 = 1;
export const UNICODE_FORM_NFKC: i32 = 2;
export const UNICODE_FORM_NFKD: i32 = 3;

export type NormalizationForm = "NFC" | "NFD" | "NFKC" | "NFKD";

// Hangul syllable algorithmic decomposition and composition constants (Unicode Chapter 3).
const HANGUL_S: u32 = 0xac00;
const HANGUL_L: u32 = 0x1100;
const HANGUL_V: u32 = 0x1161;
const HANGUL_T: u32 = 0x11a7;
const HANGUL_LN: u32 = 19;
const HANGUL_VN: u32 = 21;
const HANGUL_TN: u32 = 28;
const HANGUL_SN: u32 = 19 * 21 * 28;

// Grapheme_Cluster_Break values stored in the low 4 bits of fsh_uni_breaks rows.
// Bit 4 is Extended_Pictographic; bits 5..6 hold Indic_Conjunct_Break
// (1 = Consonant, 2 = Extend, 3 = Linker).
const G_CR: u32 = 1;
const G_LF: u32 = 2;
const G_CONTROL: u32 = 3;
const G_EXTEND: u32 = 4;
const G_ZWJ: u32 = 5;
const G_RI: u32 = 6;
const G_PREPEND: u32 = 7;
const G_SPACING: u32 = 8;
const G_L: u32 = 9;
const G_V: u32 = 10;
const G_T: u32 = 11;
const G_LV: u32 = 12;
const G_LVT: u32 = 13;

const PROP_EXTENDED_PICTOGRAPHIC: u32 = 16;
const INCB_CONSONANT: u32 = 1;
const INCB_EXTEND: u32 = 2;
const INCB_LINKER: u32 = 3;

const REPLACEMENT_CHAR: u32 = 0xfffd;

type UnicodeTables = {
  ccc: u32[];
  nfd: u32[];
  nfkd: u32[];
  compose: u32[];
  breaks: u32[];
  pool: u32[];
};

type GraphemeRun = {
  ri: i64;
  emoji: i32;
  conjunct: i32;
};

function hexDigit(b: u8): i32 {
  if (b >= 48 && b <= 57) return (b - 48) as i32;
  if (b >= 97 && b <= 102) return (b - 87) as i32;
  if (b >= 65 && b <= 70) return (b - 55) as i32;
  return -1;
}

// Parses one C array initializer (`= { ... };`) of 0x-prefixed hex u32 values starting at `pos`.
// Returns the byte index immediately after `;`.
function parseHexArray(
  bytes: Ref<Buffer>,
  startPos: usize,
  out: Mut<u32[]>,
): usize {
  const n = bytes.length as usize;
  let i = startPos;
  while (i < n && bytes[i]! !== 61) i += 1; // '='
  while (i < n && bytes[i]! !== 123) i += 1; // '{'
  if (i < n) i += 1;
  while (i < n) {
    const b = bytes[i]!;
    if (b === 59) return i + 1; // ';'
    if (
      b === 48 &&
      i + 1 < n &&
      (bytes[i + 1]! === 120 || bytes[i + 1]! === 88)
    ) {
      i += 2;
      let v: u32 = 0;
      while (i < n) {
        const d = hexDigit(bytes[i]!);
        if (d < 0) break;
        v = (v << 4) | (d as u32);
        i += 1;
      }
      out.push(v);
      continue;
    }
    i += 1;
  }
  return i;
}

// Parses the six sorted C tables emitted by scripts/unicode.fsh in src/unicode.fsh:
// fsh_uni_ccc, fsh_uni_nfd, fsh_uni_nfkd, fsh_uni_compose, fsh_uni_breaks, fsh_uni_pool.
function parseUnicodeTables(src: string): UnicodeTables {
  const bytes = Buffer.from(src, "utf8");
  let ccc: u32[] = [];
  let nfd: u32[] = [];
  let nfkd: u32[] = [];
  let compose: u32[] = [];
  let breaks: u32[] = [];
  let pool: u32[] = [];
  let pos: usize = 0;
  pos = parseHexArray(bytes, pos, ccc);
  pos = parseHexArray(bytes, pos, nfd);
  pos = parseHexArray(bytes, pos, nfkd);
  pos = parseHexArray(bytes, pos, compose);
  pos = parseHexArray(bytes, pos, breaks);
  parseHexArray(bytes, pos, pool);
  return { ccc, nfd, nfkd, compose, breaks, pool };
}

const UNICODE_DATA = lazy(() => parseUnicodeTables(UNICODE_TABLES));

// Binary search over a flat 3-column range table `[lo, hi, value]`, returning `value` or 0.
function findRange3(rows: Ref<u32[]>, c: u32): u32 {
  const count = (rows.length / 3) as i64;
  let lo: i64 = 0;
  let hi: i64 = count - 1;
  while (lo <= hi) {
    const mid = (lo + hi) / 2;
    const base = (mid * 3) as usize;
    const first = rows[base]!;
    if (c < first) {
      hi = mid - 1;
    } else if (c > rows[base + 1]!) {
      lo = mid + 1;
    } else {
      return rows[base + 2]!;
    }
  }
  return 0;
}

// Binary search over a flat 2-column exact table `[cp, packed]`, returning `packed` or 0.
function findExact2(rows: Ref<u32[]>, c: u32): u32 {
  const count = (rows.length / 2) as i64;
  let lo: i64 = 0;
  let hi: i64 = count - 1;
  while (lo <= hi) {
    const mid = (lo + hi) / 2;
    const base = (mid * 2) as usize;
    const key = rows[base]!;
    if (c < key) {
      hi = mid - 1;
    } else if (c > key) {
      lo = mid + 1;
    } else {
      return rows[base + 1]!;
    }
  }
  return 0;
}

// Canonical combining class for a code point (0 for starters).
function lookupClass(tables: Ref<UnicodeTables>, c: u32): u32 {
  if (c < 0x300) return 0;
  return findRange3(tables.ccc, c);
}

// Returns the Canonical Combining Class of a Unicode code point (0 for starters).
export function combiningClassFish(cp: u32): u32 {
  if (cp < 0x300) return 0;
  return lookupClass(UNICODE_DATA, cp);
}

// Decomposes a single code point into `out` (canonical only unless `compat` is true).
function decomposePoint(
  tables: Ref<UnicodeTables>,
  out: Mut<u32[]>,
  c: u32,
  compat: boolean,
): void {
  if (c >= HANGUL_S && c < HANGUL_S + HANGUL_SN) {
    const s = c - HANGUL_S;
    out.push(HANGUL_L + s / (HANGUL_VN * HANGUL_TN));
    out.push(HANGUL_V + (s % (HANGUL_VN * HANGUL_TN)) / HANGUL_TN);
    if (s % HANGUL_TN !== 0) out.push(HANGUL_T + (s % HANGUL_TN));
    return;
  }
  const packed = compat
    ? findExact2(tables.nfkd, c)
    : findExact2(tables.nfd, c);
  if (packed === 0) {
    out.push(c);
    return;
  }
  const len = (packed >> 24) as usize;
  const off = (packed & 0xffffff) as usize;
  for (let i: usize = 0; i < len; i++) out.push(tables.pool[off + i]!);
}

// Primary composite of `(a, b)`, or 0 when no canonical composition exists.
function composePair(tables: Ref<UnicodeTables>, a: u32, b: u32): u32 {
  if (
    a >= HANGUL_L &&
    a < HANGUL_L + HANGUL_LN &&
    b >= HANGUL_V &&
    b < HANGUL_V + HANGUL_VN
  ) {
    return HANGUL_S + ((a - HANGUL_L) * HANGUL_VN + (b - HANGUL_V)) * HANGUL_TN;
  }
  if (
    a >= HANGUL_S &&
    a < HANGUL_S + HANGUL_SN &&
    (a - HANGUL_S) % HANGUL_TN === 0 &&
    b > HANGUL_T &&
    b < HANGUL_T + HANGUL_TN
  ) {
    return a + (b - HANGUL_T);
  }
  const count = (tables.compose.length / 3) as i64;
  let lo: i64 = 0;
  let hi: i64 = count - 1;
  while (lo <= hi) {
    const mid = (lo + hi) / 2;
    const base = (mid * 3) as usize;
    const r0 = tables.compose[base]!;
    const r1 = tables.compose[base + 1]!;
    if (a < r0 || (a === r0 && b < r1)) {
      hi = mid - 1;
    } else if (a > r0 || b > r1) {
      lo = mid + 1;
    } else {
      return tables.compose[base + 2]!;
    }
  }
  return 0;
}

// Sorts each contiguous run of non-starters stably by canonical combining class.
function canonicalOrder(tables: Ref<UnicodeTables>, out: Mut<u32[]>): void {
  const n = out.length;
  let i: usize = 0;
  while (i < n) {
    if (lookupClass(tables, out[i]!) === 0) {
      i += 1;
      continue;
    }
    const start = i;
    while (i < n && lookupClass(tables, out[i]!) !== 0) i += 1;
    const len = i - start;
    if (len <= 1) continue;
    if (len <= 16) {
      for (let a = start + 1; a < i; a++) {
        const c = out[a]!;
        const k = lookupClass(tables, c);
        let j = a;
        while (j > start) {
          const before = lookupClass(tables, out[j - 1]!);
          if (before <= k) break;
          out[j] = out[j - 1]!;
          j -= 1;
        }
        out[j] = c;
      }
    } else {
      let counts: usize[] = new Array(256).fill(0 as usize);
      let cls: u8[] = [];
      for (let a: usize = 0; a < len; a++) {
        const k = lookupClass(tables, out[start + a]!) as u8;
        cls.push(k);
        counts[k as usize] = counts[k as usize]! + 1;
      }
      let offsets: usize[] = new Array(256).fill(0 as usize);
      let sum: usize = 0;
      for (let c: usize = 0; c < 256; c++) {
        offsets[c] = sum;
        sum += counts[c]!;
      }
      let tmp: u32[] = new Array(len).fill(0 as u32);
      for (let a: usize = 0; a < len; a++) {
        const k = cls[a]! as usize;
        const dst = offsets[k]!;
        offsets[k] = dst + 1;
        tmp[dst] = out[start + a]!;
      }
      for (let a: usize = 0; a < len; a++) out[start + a] = tmp[a]!;
    }
  }
}

function allAsciiPoints(points: Ref<u32[]>): boolean {
  for (let i: usize = 0; i < points.length; i++) {
    if (points[i]! >= 0x80) return false;
  }
  return true;
}

// Normalizes a sequence of Unicode code points in `form` (0 NFC, 1 NFD, 2 NFKC, 3 NFKD).
export function normalizeCodePointsFish(points: Ref<u32[]>, form: i32): u32[] {
  const n = points.length;
  if (n === 0) return [];
  if (allAsciiPoints(points)) {
    let copy: u32[] = [];
    for (let i: usize = 0; i < n; i++) copy.push(points[i]!);
    return copy;
  }
  const tables = UNICODE_DATA;
  const compat = form >= 2;
  const compose = form % 2 === 0;
  let out: u32[] = [];
  for (let i: usize = 0; i < n; i++)
    decomposePoint(tables, out, points[i]!, compat);
  canonicalOrder(tables, out);
  if (!compose || out.length === 0) return out;

  let starter: usize = 0;
  let kept: usize = 1;
  let last: u32 = lookupClass(tables, out[0]!) !== 0 ? 256 : 0;
  for (let i: usize = 1; i < out.length; i++) {
    const c = out[i]!;
    const k = lookupClass(tables, c);
    const made = composePair(tables, out[starter]!, c);
    if (made !== 0 && (last < k || last === 0)) {
      out[starter] = made;
      continue;
    }
    if (k === 0) starter = kept;
    last = k;
    out[kept] = c;
    kept += 1;
  }
  if (kept < out.length) {
    let trimmed: u32[] = [];
    for (let i: usize = 0; i < kept; i++) trimmed.push(out[i]!);
    return trimmed;
  }
  return out;
}

function formToCode(form: NormalizationForm): i32 {
  if (form === "NFD") return UNICODE_FORM_NFD;
  if (form === "NFKC") return UNICODE_FORM_NFKC;
  if (form === "NFKD") return UNICODE_FORM_NFKD;
  return UNICODE_FORM_NFC;
}

// Converts a Fish string into its sequence of Unicode code points.
export function stringToCodePoints(s: string): u32[] {
  let out: u32[] = [];
  for (const ch of s) out.push(ch.codePointAt(0)!);
  return out;
}

// Builds a Fish string from a sequence of Unicode code points.
export function codePointsToString(points: Ref<u32[]>): string {
  if (points.length === 0) return "";
  let parts: string[] = [];
  for (let i: usize = 0; i < points.length; i++)
    parts.push(String.fromCodePoint(points[i]!));
  return parts.join("");
}

// Decodes UTF-8 bytes into Unicode scalar values, replacing ill-formed byte subsequences
// (overlong encodings, surrogates, > U+10FFFF, truncated sequences, unexpected continuations)
// with U+FFFD per the Unicode Standard maximal-subpart rule.
export function decodeUtf8Points(bytes: Ref<u8[]>): u32[] {
  const n = bytes.length;
  let out: u32[] = [];
  let i: usize = 0;
  while (i < n) {
    const b0 = bytes[i]!;
    if (b0 < 0x80) {
      out.push(b0 as u32);
      i += 1;
      continue;
    }
    if (b0 >= 0xc2 && b0 <= 0xdf) {
      if (i + 1 < n) {
        const b1 = bytes[i + 1]!;
        if ((b1 & 0xc0) === 0x80) {
          out.push((((b0 & 0x1f) as u32) << 6) | ((b1 & 0x3f) as u32));
          i += 2;
          continue;
        }
      }
      out.push(REPLACEMENT_CHAR);
      i += 1;
      continue;
    }
    if (b0 >= 0xe0 && b0 <= 0xef) {
      const b1Min: u8 = b0 === 0xe0 ? 0xa0 : 0x80;
      const b1Max: u8 = b0 === 0xed ? 0x9f : 0xbf;
      if (i + 1 < n) {
        const b1 = bytes[i + 1]!;
        if (b1 >= b1Min && b1 <= b1Max) {
          if (i + 2 < n) {
            const b2 = bytes[i + 2]!;
            if ((b2 & 0xc0) === 0x80) {
              out.push(
                (((b0 & 0x0f) as u32) << 12) |
                  (((b1 & 0x3f) as u32) << 6) |
                  ((b2 & 0x3f) as u32),
              );
              i += 3;
              continue;
            }
          }
          out.push(REPLACEMENT_CHAR);
          i += 2;
          continue;
        }
      }
      out.push(REPLACEMENT_CHAR);
      i += 1;
      continue;
    }
    if (b0 >= 0xf0 && b0 <= 0xf4) {
      const b1Min: u8 = b0 === 0xf0 ? 0x90 : 0x80;
      const b1Max: u8 = b0 === 0xf4 ? 0x8f : 0xbf;
      if (i + 1 < n) {
        const b1 = bytes[i + 1]!;
        if (b1 >= b1Min && b1 <= b1Max) {
          if (i + 2 < n) {
            const b2 = bytes[i + 2]!;
            if ((b2 & 0xc0) === 0x80) {
              if (i + 3 < n) {
                const b3 = bytes[i + 3]!;
                if ((b3 & 0xc0) === 0x80) {
                  out.push(
                    (((b0 & 0x07) as u32) << 18) |
                      (((b1 & 0x3f) as u32) << 12) |
                      (((b2 & 0x3f) as u32) << 6) |
                      ((b3 & 0x3f) as u32),
                  );
                  i += 4;
                  continue;
                }
              }
              out.push(REPLACEMENT_CHAR);
              i += 3;
              continue;
            }
          }
          out.push(REPLACEMENT_CHAR);
          i += 2;
          continue;
        }
      }
      out.push(REPLACEMENT_CHAR);
      i += 1;
      continue;
    }
    out.push(REPLACEMENT_CHAR);
    i += 1;
  }
  return out;
}

// Encodes Unicode scalar values as UTF-8 bytes (invalid scalars are replaced with U+FFFD).
export function encodeUtf8Points(points: Ref<u32[]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < points.length; i++) {
    let cp = points[i]!;
    if (cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) cp = REPLACEMENT_CHAR;
    if (cp < 0x80) {
      out.push(cp as u8);
    } else if (cp < 0x800) {
      out.push((0xc0 | (cp >> 6)) as u8);
      out.push((0x80 | (cp & 0x3f)) as u8);
    } else if (cp < 0x10000) {
      out.push((0xe0 | (cp >> 12)) as u8);
      out.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
      out.push((0x80 | (cp & 0x3f)) as u8);
    } else {
      out.push((0xf0 | (cp >> 18)) as u8);
      out.push((0x80 | ((cp >> 12) & 0x3f)) as u8);
      out.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
      out.push((0x80 | (cp & 0x3f)) as u8);
    }
  }
  return out;
}

// Normalizes a Fish string in NFC, NFD, NFKC, or NFKD.
export function normalizeFish(
  s: string,
  form: NormalizationForm = "NFC",
): string {
  if (s.length === 0) return "";
  const points = stringToCodePoints(s);
  if (allAsciiPoints(points)) return s;
  const normalized = normalizeCodePointsFish(points, formToCode(form));
  return codePointsToString(normalized);
}

// Normalizes UTF-8 bytes in NFC, NFD, NFKC, or NFKD (replacing invalid UTF-8 with U+FFFD).
export function normalizeUtf8Fish(
  bytes: Ref<u8[]>,
  form: NormalizationForm = "NFC",
): u8[] {
  const points = decodeUtf8Points(bytes);
  const normalized = normalizeCodePointsFish(points, formToCode(form));
  return encodeUtf8Points(normalized);
}

// Grapheme break properties packed as in fsh_uni_breaks.
function lookupBreak(tables: Ref<UnicodeTables>, c: u32): u32 {
  if (c >= 0x20 && c <= 0x7e) return 0;
  return findRange3(tables.breaks, c);
}

// Returns the packed UAX #29 grapheme break properties for a code point.
export function graphemeBreakPropsFish(cp: u32): u32 {
  if (cp >= 0x20 && cp <= 0x7e) return 0;
  return lookupBreak(UNICODE_DATA, cp);
}

function advanceRun(r: Mut<GraphemeRun>, p: u32): void {
  const g = p & 15;
  const incb = (p >> 5) & 3;
  r.ri = g === G_RI ? r.ri + 1 : 0;
  r.emoji =
    (p & PROP_EXTENDED_PICTOGRAPHIC) !== 0
      ? 1
      : g === G_EXTEND && r.emoji === 1
        ? 1
        : g === G_ZWJ && r.emoji === 1
          ? 2
          : 0;
  r.conjunct =
    incb === INCB_CONSONANT
      ? 1
      : incb === INCB_LINKER && r.conjunct !== 0
        ? 2
        : incb === INCB_EXTEND && r.conjunct !== 0
          ? r.conjunct
          : 0;
}

// Whether an extended grapheme cluster boundary falls between code points with properties `a` and `b`.
function isGraphemeBoundary(a: u32, b: u32, r: Ref<GraphemeRun>): boolean {
  const x = a & 15;
  const y = b & 15;
  if (x === G_CR && y === G_LF) return false;
  if (
    x === G_CR ||
    x === G_LF ||
    x === G_CONTROL ||
    y === G_CR ||
    y === G_LF ||
    y === G_CONTROL
  ) {
    return true;
  }
  if (x === G_L && (y === G_L || y === G_V || y === G_LV || y === G_LVT))
    return false;
  if ((x === G_LV || x === G_V) && (y === G_V || y === G_T)) return false;
  if ((x === G_LVT || x === G_T) && y === G_T) return false;
  if (y === G_EXTEND || y === G_ZWJ || y === G_SPACING || x === G_PREPEND)
    return false;
  if (((b >> 5) & 3) === INCB_CONSONANT && r.conjunct === 2) return false;
  if ((b & PROP_EXTENDED_PICTOGRAPHIC) !== 0 && r.emoji === 2) return false;
  if (x === G_RI && y === G_RI && r.ri % 2 === 1) return false;
  return true;
}

// Returns the code-point start index of each UAX #29 extended grapheme cluster in `points`.
export function graphemeBoundariesPointsFish(points: Ref<u32[]>): usize[] {
  const n = points.length;
  let starts: usize[] = [];
  if (n === 0) return starts;
  const tables = UNICODE_DATA;
  let run: GraphemeRun = { ri: 0, emoji: 0, conjunct: 0 };
  let before: u32 = 0;
  for (let i: usize = 0; i < n; i++) {
    const p = lookupBreak(tables, points[i]!);
    if (i === 0 || isGraphemeBoundary(before, p, run)) starts.push(i);
    advanceRun(run, p);
    before = p;
  }
  return starts;
}

// Returns the code-point start index of each extended grapheme cluster in `s`.
export function graphemeBoundariesFish(s: string): usize[] {
  if (s.length === 0) return [];
  const points = stringToCodePoints(s);
  return graphemeBoundariesPointsFish(points);
}

// Returns the number of extended grapheme clusters in `s`.
export function graphemeCountFish(s: string): usize {
  return graphemeBoundariesFish(s).length;
}

// Splits `s` into its UAX #29 extended grapheme clusters.
export function graphemesFish(s: string): string[] {
  if (s.length === 0) return [];
  const points = stringToCodePoints(s);
  const starts = graphemeBoundariesPointsFish(points);
  const k = starts.length;
  let out: string[] = [];
  for (let i: usize = 0; i < k; i++) {
    const start = starts[i]!;
    const end = i + 1 < k ? starts[i + 1]! : points.length;
    let slice: u32[] = [];
    for (let j = start; j < end; j++) slice.push(points[j]!);
    out.push(codePointsToString(slice));
  }
  return out;
}

// Splits UTF-8 bytes into extended grapheme clusters, replacing invalid UTF-8 with U+FFFD.
export function graphemesUtf8Fish(bytes: Ref<u8[]>): string[] {
  const points = decodeUtf8Points(bytes);
  const starts = graphemeBoundariesPointsFish(points);
  const k = starts.length;
  let out: string[] = [];
  for (let i: usize = 0; i < k; i++) {
    const start = starts[i]!;
    const end = i + 1 < k ? starts[i + 1]! : points.length;
    let slice: u32[] = [];
    for (let j = start; j < end; j++) slice.push(points[j]!);
    out.push(codePointsToString(slice));
  }
  return out;
}

// --- Exported C ABI (matches src/runtime/unicode.c) ---

// String.prototype.normalize in the form the runtime has already validated (0..3).
export function fsh_uni_normalize(s: MutPtr<u8>, form: i32): MutPtr<u8> {
  let n: i64 = 0;
  const rawIn = unsafe { fsh_rt_str_points(s, mutPtrOf(n)) };
  let points: u32[] = [];
  let isAscii = true;
  for (let i: i64 = 0; i < n; i++) {
    const cp = unsafe { rawIn.offset(i).read() };
    if (cp >= 0x80) isAscii = false;
    points.push(cp);
  }
  let emptyWhere: u8 = 0;
  if (isAscii) {
    const made = unsafe {
      fsh_rt_str_from_points(rawIn as Ptr<u32>, n, ptrOf(emptyWhere))
    };
    unsafe {
      fsh_rt_free(rawIn as MutPtr<u8>);
    }
    return made;
  }
  const out = normalizeCodePointsFish(points, form);
  const outLen = out.length as i64;
  let rawOut: MutPtr<u32> = unsafe { nullPtr<u32>() };
  if (outLen > 0) {
    rawOut = unsafe { fsh_rt_alloc(outLen * 4) as MutPtr<u32> };
    for (let i: i64 = 0; i < outLen; i++) {
      unsafe {
        rawOut.offset(i).write(out[i as usize]!);
      }
    }
  }
  const made = unsafe {
    fsh_rt_str_from_points(rawOut as Ptr<u32>, outLen, ptrOf(emptyWhere))
  };
  unsafe {
    if (outLen > 0) fsh_rt_free(rawOut as MutPtr<u8>);
    fsh_rt_free(rawIn as MutPtr<u8>);
  }
  return made;
}

// graphemes(): writes the string's extended grapheme clusters as fsh_str* elements into `out`.
export function fsh_uni_graphemes(out: MutPtr<u8>, s: MutPtr<u8>): void {
  const fields = unsafe { out as MutPtr<i64> };
  unsafe {
    fields.offset(0).write(0);
    fields.offset(1).write(0);
    fields.offset(2).write(0);
  }
  let n: i64 = 0;
  const rawPoints = unsafe { fsh_rt_str_points(s, mutPtrOf(n)) };
  let points: u32[] = [];
  for (let i: i64 = 0; i < n; i++) {
    points.push(unsafe { rawPoints.offset(i).read() });
  }
  const starts = graphemeBoundariesPointsFish(points);
  const k = starts.length;
  const nullWhere = unsafe { nullPtr<u8>() as Ptr<u8> };
  for (let i: usize = 0; i < k; i++) {
    const start = starts[i]! as i64;
    const end = i + 1 < k ? (starts[i + 1]! as i64) : n;
    unsafe {
      fsh_rt_array_reserve(out, 8);
      const dataPtr = (out as MutPtr<MutPtr<u8>>).offset(0).read() as MutPtr<
        MutPtr<u8>
      >;
      const len = fields.offset(1).read();
      const cluster = fsh_rt_str_from_points(
        rawPoints.offset(start) as Ptr<u32>,
        end - start,
        nullWhere,
      );
      dataPtr.offset(len).write(cluster);
      fields.offset(1).write(len + 1);
    }
  }
  unsafe {
    fsh_rt_free(rawPoints as MutPtr<u8>);
  }
}
