// The HTML spec's forgiving-base64 decode: whitespace is dropped, then up to two '=' that end a
// whole chunk, and what is left must be a whole number of bytes in the standard alphabet.
function atob(data: string): string throws TypeError {
  const text = new TextEncoder().encode(data);
  let chars: u8[] = [];
  chars.reserve(text.length as i64);
  for (const c of text) {
    if (!__arrayBase64Space(c as i64)) chars.push(c);
  }
  let n = chars.length;
  if (n % 4 === 0 && n > 0 && chars[n - 1] === 61)
    n -= chars[n - 2] === 61 ? 2 : 1;
  const bad =
    "atob takes base64 in A-Z, a-z, 0-9, '+' and '/', with '=' only as padding; decode base64url with u8.fromBase64(s, { alphabet: \"base64url\" })";
  if (n % 4 === 1) throw new TypeError(bad);
  let bytes: u8[] = [];
  bytes.reserve(((n / 4) * 3) as i64);
  let v: i64 = 0;
  let count: i64 = 0;
  for (let i: usize = 0; i < n; i++) {
    const d = __arrayBase64Value(chars[i] as i64, false);
    if (d < 0) throw new TypeError(bad);
    v = (v << 6) | d;
    count++;
    if (count === 4) {
      __arrayBase64Chunk(bytes, v, 4, false);
      v = 0;
      count = 0;
    }
  }
  if (count > 0) __arrayBase64Chunk(bytes, v, count, false);
  // Each byte as the code point of the same number, in UTF-8.
  let out: u8[] = [];
  out.reserve((bytes.length * 2) as i64);
  for (const b of bytes) {
    if (b < 0x80) out.push(b);
    else {
      out.push(0xc0 | (b >> 6));
      out.push(0x80 | (b & 63));
    }
  }
  return new TextDecoder().decode(out);
}
