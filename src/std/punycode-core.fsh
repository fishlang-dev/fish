// Shared RFC 3492 Punycode encoder/decoder and UTF-8 scalar-value helpers used by both
// std:url (URL_CORE) and node:punycode.

// A string's Unicode scalar values read from its UTF-8 bytes in one pass, a lone surrogate
// replaced with U+FFFD.
export function __punycodePoints(s: string): i64[] {
  const bytes = new TextEncoder().encode(s);
  const n = bytes.length;
  let out: i64[] = [];
  out.reserve(n as i64);
  let i: usize = 0;
  while (i < n) {
    const b = bytes[i] as i64;
    let c = b;
    let k: usize = 1;
    if (b >= 0xf0 && i + 3 < n) {
      c =
        ((b & 7) << 18) |
        (((bytes[i + 1] as i64) & 63) << 12) |
        (((bytes[i + 2] as i64) & 63) << 6) |
        ((bytes[i + 3] as i64) & 63);
      k = 4;
    } else if (b >= 0xe0 && i + 2 < n) {
      c =
        ((b & 15) << 12) |
        (((bytes[i + 1] as i64) & 63) << 6) |
        ((bytes[i + 2] as i64) & 63);
      k = 3;
    } else if (b >= 0xc0 && i + 1 < n) {
      c = ((b & 31) << 6) | ((bytes[i + 1] as i64) & 63);
      k = 2;
    }
    out.push(c >= 0xd800 && c <= 0xdfff ? 0xfffd : c);
    i += k;
  }
  return out;
}

// Encodes Unicode scalar values as UTF-8 text, preserving any leading U+FEFF BOM.
export function __punycodePointsText(points: Ref<i64[]>): string {
  let out: u8[] = [];
  out.reserve(points.length as i64);
  for (const c of points) {
    if (c < 0x80) {
      out.push(c as u8);
    } else if (c < 0x800) {
      out.push((0xc0 | (c >> 6)) as u8);
      out.push((0x80 | (c & 63)) as u8);
    } else if (c < 0x10000) {
      out.push((0xe0 | (c >> 12)) as u8);
      out.push((0x80 | ((c >> 6) & 63)) as u8);
      out.push((0x80 | (c & 63)) as u8);
    } else {
      out.push((0xf0 | (c >> 18)) as u8);
      out.push((0x80 | ((c >> 12) & 63)) as u8);
      out.push((0x80 | ((c >> 6) & 63)) as u8);
      out.push((0x80 | (c & 63)) as u8);
    }
  }
  const bom =
    out.length >= 3 && out[0] === 0xef && out[1] === 0xbb && out[2] === 0xbf;
  const text = new TextDecoder().decode(out);
  return bom ? "\u{FEFF}" + text : text;
}

// RFC 3492 bias adaptation with IDNA parameters: base 36, tmin 1, tmax 26, skew 38, damp 700.
export function __punycodeAdapt(delta: i64, count: i64, first: boolean): i64 {
  let d = first ? delta / 700 : delta / 2;
  d += d / count;
  let k = 0;
  while (d > 455) {
    d = d / 35;
    k += 36;
  }
  return k + (36 * d) / (d + 38);
}

export function __punycodeThreshold(k: i64, bias: i64): i64 {
  return k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias;
}

// Encodes Unicode code points as RFC 3492 Punycode, without any "xn--" prefix.
export function __punycodeEncode(input: Ref<i64[]>): string {
  let out: u8[] = [];
  for (const c of input) if (c < 128) out.push(c as u8);
  const basic = out.length as i64;
  if (basic > 0) out.push(45);
  const total = input.length as i64;
  let h = basic;
  let n = 128;
  let delta = 0;
  let bias = 72;
  while (h < total) {
    let m = 0x10ffff + 1;
    for (const c of input) if (c >= n && c < m) m = c;
    delta += (m - n) * (h + 1);
    n = m;
    for (const c of input) {
      if (c < n) delta += 1;
      if (c !== n) continue;
      let q = delta;
      let k = 36;
      while (true) {
        const t = __punycodeThreshold(k, bias);
        if (q < t) break;
        const digit = t + ((q - t) % (36 - t));
        out.push((digit < 26 ? digit + 97 : digit + 22) as u8);
        q = (q - t) / (36 - t);
        k += 36;
      }
      out.push((q < 26 ? q + 97 : q + 22) as u8);
      bias = __punycodeAdapt(delta, h + 1, h === basic);
      delta = 0;
      h += 1;
    }
    delta += 1;
    n += 1;
  }
  return new TextDecoder().decode(out);
}

// Decodes RFC 3492 Punycode to Unicode code points, or null when the input is invalid or overflows.
export function __punycodeDecode(input: string): i64[] | null {
  const points = __punycodePoints(input);
  const len = points.length as i64;
  let end = -1;
  for (let j = 0; j < len; j++) if (points[j as usize] === 45) end = j;
  let out: i64[] = [];
  for (let j = 0; j < end; j++) {
    if (points[j as usize] >= 128) return null;
    out.push(points[j as usize]);
  }
  let pos = end > 0 ? end + 1 : 0;
  let i = 0;
  let n = 128;
  let bias = 72;
  while (pos < len) {
    const old = i;
    let w = 1;
    let k = 36;
    while (true) {
      if (pos >= len) return null;
      const c = points[pos as usize];
      pos += 1;
      const digit =
        c >= 48 && c <= 57
          ? c - 22
          : c >= 65 && c <= 90
            ? c - 65
            : c >= 97 && c <= 122
              ? c - 97
              : -1;
      if (digit < 0) return null;
      i += digit * w;
      // Far past the largest code point, so the arithmetic can't overflow.
      if (i > 0xffffffff || w > 0xffffffff) return null;
      const t = __punycodeThreshold(k, bias);
      if (digit < t) break;
      w *= 36 - t;
      k += 36;
    }
    const count = (out.length as i64) + 1;
    bias = __punycodeAdapt(i - old, count, old === 0);
    n += i / count;
    i = i % count;
    if (n > 0x10ffff || (n >= 0xd800 && n <= 0xdfff)) return null;
    out.push(0);
    for (let j = (out.length as i64) - 1; j > i; j--)
      out[j as usize] = out[(j - 1) as usize];
    out[i as usize] = n;
    i += 1;
  }
  return out;
}
