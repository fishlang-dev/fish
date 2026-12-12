export type ParsedUrlQuery = Record<string, string | string[]>;
export type QueryValue =
  | string
  | i64
  | f64
  | boolean
  | bigint
  | null
  | string[]
  | i64[]
  | f64[]
  | boolean[];
export type ParsedUrlQueryInput = Record<string, QueryValue>;
export type ParseOptions = { maxKeys?: i64 };

// Percent escapes read as bytes, a malformed one kept as written, then the bytes as UTF-8 with
// each malformed sequence as U+FFFD: what Node's decodeURIComponent and its fallback give together.
export function unescape(str: string): string {
  const bytes = new TextEncoder().encode(str);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    const high = i + 2 < bytes.length ? hexValue(bytes[i + 1]) : -1;
    const low = i + 2 < bytes.length ? hexValue(bytes[i + 2]) : -1;
    if (bytes[i] === 37 && high >= 0 && low >= 0) {
      out.push((high * 16 + low) as u8);
      i += 3;
    } else {
      out.push(bytes[i]);
      i += 1;
    }
  }
  return new TextDecoder().decode(out);
}

function hexValue(b: u8): i64 {
  const c = b as i64;
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return c - 87;
  if (c >= 65 && c <= 70) return c - 55;
  return -1;
}

// UTF-8 percent-encoded except letters, digits and !'()*-._~, as encodeURIComponent writes it.
export function escape(str: string): string {
  const hex = "0123456789ABCDEF";
  let out = "";
  for (const b of new TextEncoder().encode(str)) {
    const c = b as i64;
    const kept =
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c === 33 ||
      (c >= 39 && c <= 42) ||
      c === 45 ||
      c === 46 ||
      c === 95 ||
      c === 126;
    out = kept
      ? out + String.fromCharCode(c as u16)
      : out + "%" + hex[(c >> 4) as usize] + hex[(c & 15) as usize];
  }
  return out;
}

// Each piece between separators is a key, then a value after the first eq; '+' is a space. A
// piece with neither is skipped, and still counts toward maxKeys, as Node counts it.
export function parse(
  str: string,
  sep: string = "&",
  eq: string = "=",
  options: ParseOptions = {},
): ParsedUrlQuery {
  let obj: ParsedUrlQuery = {};
  if (str.length === 0) return obj;
  const max = options.maxKeys ?? 1000;
  let left = max > 0 ? max : -1;
  for (const piece of str.split(sep.length === 0 ? "&" : sep)) {
    const at = eq.length === 0 ? piece.indexOf("=") : piece.indexOf(eq);
    const width = eq.length === 0 ? 1 : (eq.length as i64);
    const key = unescape(
      (at < 0 ? piece : piece.slice(0, at)).replaceAll("+", " "),
    );
    const value =
      at < 0 ? "" : unescape(piece.slice(at + width).replaceAll("+", " "));
    if (key.length > 0 || value.length > 0) {
      const had = obj[key];
      if (had === null) obj[key] = value;
      else if (typeof had === "string") obj[key] = [had, value];
      else {
        let all = had;
        all.push(value);
        obj[key] = all;
      }
    }
    left -= 1;
    if (left === 0) break;
  }
  return obj;
}

// One pair per key, or per element of an array, an empty array giving none. A value that isn't
// a string, finite number, bigint or boolean is written empty.
export function stringify(
  obj: ParsedUrlQueryInput,
  sep: string = "&",
  eq: string = "=",
): string {
  const ks = eq.length === 0 ? "=" : eq;
  let fields: string[] = [];
  for (const [k, v] of Object.entries(obj)) {
    const key = escape(k) + ks;
    for (const w of written(v.clone())) fields.push(key + w);
  }
  return fields.join(sep.length === 0 ? "&" : sep);
}

function written(v: QueryValue): string[] {
  return match (v) {
    case s: string => [escape(s)],
    case b: boolean => [b ? "true" : "false"],
    case i: i64 => [String(i)],
    case n: f64 => [numeral(n)],
    case n: bigint => [String(n)],
    case null => [""],
    case xs: string[] => xs.map((x) => escape(x)),
    case xs: i64[] => xs.map((x) => String(x)),
    case xs: f64[] => xs.map((x) => numeral(x)),
    case xs: boolean[] => xs.map((x) => (x ? "true" : "false")),
  };
}

// As Node writes a number: empty when not finite, and escaped from 1e21 up, where JS writes '+'.
function numeral(v: f64): string {
  if (!Number.isFinite(v)) return "";
  return Math.abs(v) < 1e21 ? String(v) : escape(String(v));
}

export function decode(
  str: string,
  sep: string = "&",
  eq: string = "=",
  options: ParseOptions = {},
): ParsedUrlQuery {
  return parse(str, sep, eq, options);
}

export function encode(
  obj: ParsedUrlQueryInput,
  sep: string = "&",
  eq: string = "=",
): string {
  return stringify(obj, sep, eq);
}
