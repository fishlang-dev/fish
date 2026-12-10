// What the URI functions throw for a lone surrogate to encode or a malformed escape to decode.
class URIError {
  name: string = "URIError";
  message: string;
  cause: Dyn<ErrorLike> | null = null;
  #frames: u64[] = __stackCapture();
  constructor(message?: string, options?: ErrorOptions) {
    this.message = message ?? "";
    this.cause = options?.cause ?? null;
  }
  get stack(): string { return __stackText(this.name, this.message, this.#frames); }
}

function encodeURIComponent(text: string): string throws URIError { return __uriEncode(text, false); }
function encodeURI(text: string): string throws URIError { return __uriEncode(text, true); }
function decodeURIComponent(text: string): string throws URIError { return __uriDecode(text, false); }
function decodeURI(text: string): string throws URIError { return __uriDecode(text, true); }

// The characters decodeURI leaves escaped and encodeURI leaves alone: ; / ? : @ & = + $ , #
function __uriReserved(c: i64): boolean {
  return c === 59 || c === 47 || c === 63 || c === 58 || c === 64 || c === 38 || c === 61 || c === 43 || c === 36 || c === 44 || c === 35;
}

// Letters, digits and - _ . ! ~ * ' ( ), which no URI function escapes.
function __uriUnreserved(c: i64): boolean {
  return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c === 45 || c === 95 || c === 46 || c === 33 || c === 126 || c === 42 || c === 39 || c === 40 || c === 41;
}

// Text as UTF-8, each byte escaped as %XX unless it is a character the function keeps.
function __uriEncode(text: string, uri: boolean): string throws URIError {
  if (!text.isWellFormed()) throw new URIError("URI malformed");
  let out: u8[] = [];
  for (const b of new TextEncoder().encode(text)) {
    const c = b as i64;
    if (__uriUnreserved(c) || (uri && __uriReserved(c))) {
      out.push(b);
      continue;
    }
    const high = c >> 4;
    const low = c & 15;
    out.push(37);
    out.push((high < 10 ? 48 + high : 55 + high) as u8);
    out.push((low < 10 ? 48 + low : 55 + low) as u8);
  }
  return new TextDecoder().decode(out);
}

function __uriHex(c: i64): i64 {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return c - 87;
  if (c >= 65 && c <= 70) return c - 55;
  return -1;
}

// The byte the escape at i writes, '%' and two hex digits.
function __uriByte(text: string, i: usize): i64 throws URIError {
  if (i + 2 >= text.length || text.charCodeAt(i) !== 37) throw new URIError("URI malformed");
  const high = __uriHex(text.charCodeAt(i + 1) as i64);
  const low = __uriHex(text.charCodeAt(i + 2) as i64);
  if (high < 0 || low < 0) throw new URIError("URI malformed");
  return high * 16 + low;
}

// Each run of escapes decoded as UTF-8, as ECMAScript's Decode does: a sequence that isn't one
// well-formed character throws, and decodeURI keeps an escaped reserved character as written.
function __uriDecode(text: string, uri: boolean): string throws URIError {
  if (!text.includes("%")) return text;
  let parts: string[] = [];
  const n = text.length;
  let from: usize = 0;
  let i: usize = 0;
  while (i < n) {
    if (text.charCodeAt(i) !== 37) {
      i++;
      continue;
    }
    const start = i;
    const lead = __uriByte(text, i);
    i += 3;
    if (lead < 0x80 && uri && __uriReserved(lead)) continue;
    // How many bytes the character takes, and the range its second byte must fall in so it is
    // neither overlong, a surrogate nor past U+10FFFF.
    let need: usize = 0;
    let low: i64 = 0x80;
    let high: i64 = 0xBF;
    if (lead < 0x80) need = 1;
    else if (lead >= 0xC2 && lead <= 0xDF) need = 2;
    else if (lead === 0xE0) { need = 3; low = 0xA0; }
    else if (lead === 0xED) { need = 3; high = 0x9F; }
    else if (lead >= 0xE1 && lead <= 0xEF) need = 3;
    else if (lead === 0xF0) { need = 4; low = 0x90; }
    else if (lead === 0xF4) { need = 4; high = 0x8F; }
    else if (lead >= 0xF1 && lead <= 0xF3) need = 4;
    else throw new URIError("URI malformed");
    let bytes: u8[] = [lead as u8];
    for (let k: usize = 1; k < need; k++) {
      const b = __uriByte(text, i);
      if (k === 1 ? b < low || b > high : (b & 0xC0) !== 0x80) throw new URIError("URI malformed");
      bytes.push(b as u8);
      i += 3;
    }
    parts.push(text.slice(from as i64, start as i64));
    parts.push(new TextDecoder().decode(bytes));
    from = i;
  }
  parts.push(text.slice(from as i64));
  return parts.join("");
}
