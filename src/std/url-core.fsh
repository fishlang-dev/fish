// The URL Standard's URL record, as the parser builds it. A part that may be missing has a flag
// saying whether it is there; a port of -1 is none.
type __urlRecord = {
  scheme: string;
  username: string;
  password: string;
  host: string;
  hasHost: boolean;
  port: i64;
  path: string[];
  opaque: boolean;
  query: string;
  hasQuery: boolean;
  fragment: string;
  hasFragment: boolean;
};

function __urlEmpty(): __urlRecord {
  const path: string[] = [];
  return {
    scheme: "",
    username: "",
    password: "",
    host: "",
    hasHost: false,
    port: -1,
    path: path,
    opaque: false,
    query: "",
    hasQuery: false,
    fragment: "",
    hasFragment: false,
  };
}

// A string's code points, read from its bytes in one pass, a lone surrogate as U+FFFD, as a URL
// reads its input.
function __urlPoints(s: string): i64[] {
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

function __urlAt(points: Ref<i64[]>, i: i64): i64 {
  return i >= 0 && i < (points.length as i64) ? points[i as usize] : -1;
}

function __urlDefaultPort(scheme: string): i64 {
  if (scheme === "http" || scheme === "ws") return 80;
  if (scheme === "https" || scheme === "wss") return 443;
  if (scheme === "ftp") return 21;
  return -1;
}

function __urlAlpha(c: i64): boolean {
  return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

function __urlDigit(c: i64): boolean {
  return c >= 48 && c <= 57;
}

function __urlHexValue(c: i64): i64 {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return c - 87;
  if (c >= 65 && c <= 70) return c - 55;
  return -1;
}

// Whether a percent-encode set of the URL Standard holds a code point.
function __urlInSet(c: i64, set: string): boolean {
  if (set === "none") return false;
  if (set === "form") return true;
  if (c < 32 || c > 126) return true;
  if (set === "c0") return false;
  if (set === "fragment")
    return c === 32 || c === 34 || c === 60 || c === 62 || c === 96;
  // The query set, then those adding to it.
  if (c === 32 || c === 34 || c === 35 || c === 60 || c === 62) return true;
  if (set === "query") return false;
  if (set === "specialQuery") return c === 39;
  if (c === 63 || c === 94 || c === 96 || c === 123 || c === 125) return true;
  if (set === "path") return false;
  // The component set, encodeURIComponent's, adds $ % & + , to the userinfo set.
  if (
    set === "component" &&
    (c === 36 || c === 37 || c === 38 || c === 43 || c === 44)
  )
    return true;
  return (
    c === 47 ||
    c === 58 ||
    c === 59 ||
    c === 61 ||
    c === 64 ||
    (c >= 91 && c <= 93) ||
    c === 124
  );
}

// Appends a code point to UTF-8 bytes, percent-encoded when the set holds it. Output is built
// as bytes and made a string once, so a URL is read in linear time.
function __urlPut(out: Mut<u8[]>, c: i64, set: string) {
  const escape = __urlInSet(c, set);
  if (c < 0x80) __urlPutByte(out, c, escape);
  else if (c < 0x800) {
    __urlPutByte(out, 0xc0 | (c >> 6), escape);
    __urlPutByte(out, 0x80 | (c & 63), escape);
  } else if (c < 0x10000) {
    __urlPutByte(out, 0xe0 | (c >> 12), escape);
    __urlPutByte(out, 0x80 | ((c >> 6) & 63), escape);
    __urlPutByte(out, 0x80 | (c & 63), escape);
  } else {
    __urlPutByte(out, 0xf0 | (c >> 18), escape);
    __urlPutByte(out, 0x80 | ((c >> 12) & 63), escape);
    __urlPutByte(out, 0x80 | ((c >> 6) & 63), escape);
    __urlPutByte(out, 0x80 | (c & 63), escape);
  }
}

function __urlPutByte(out: Mut<u8[]>, b: i64, escape: boolean) {
  if (!escape) {
    out.push(b as u8);
    return;
  }
  const high = b >> 4;
  const low = b & 15;
  out.push(37);
  out.push((high < 10 ? 48 + high : 55 + high) as u8);
  out.push((low < 10 ? 48 + low : 55 + low) as u8);
}

// Bytes with each '%' and two hex digits read as the byte they name.
function __urlPercentDecode(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    const b = bytes[i];
    if (
      b === 37 &&
      i + 2 < bytes.length + 0 &&
      __urlHexValue(bytes[i + 1] as i64) >= 0 &&
      __urlHexValue(bytes[i + 2] as i64) >= 0
    ) {
      out.push(
        (__urlHexValue(bytes[i + 1] as i64) * 16 +
          __urlHexValue(bytes[i + 2] as i64)) as u8,
      );
      i += 3;
    } else {
      out.push(b);
      i += 1;
    }
  }
  return out;
}

// UTF-8 bytes as text, each malformed sequence as U+FFFD, and a leading byte order mark kept.
function __urlText(bytes: Ref<u8[]>): string {
  const bom =
    bytes.length >= 3 &&
    bytes[0] === 0xef &&
    bytes[1] === 0xbb &&
    bytes[2] === 0xbf;
  const text = new TextDecoder().decode(bytes);
  return bom ? "\u{FEFF}" + text : text;
}

// Whether a string is a Windows drive letter: a letter, then ':' or, unless normalized, '|'.
function __urlDrive(s: string, normalized: boolean): boolean {
  if (s.length !== 2 || !__urlAlpha(s.charCodeAt(0) as i64)) return false;
  const c = s.charCodeAt(1) as i64;
  return c === 58 || (!normalized && c === 124);
}

// Drops a path's last segment, except a file URL's drive letter.
function __urlShorten(url: Mut<__urlRecord>) {
  if (
    url.scheme === "file" &&
    url.path.length === 1 &&
    __urlDrive(url.path[0], true)
  )
    return;
  url.path.pop();
}

function __urlSingleDot(s: string): boolean {
  return s === "." || s.toLowerCase() === "%2e";
}

function __urlDoubleDot(s: string): boolean {
  const l = s.toLowerCase();
  return l === ".." || l === ".%2e" || l === "%2e." || l === "%2e%2e";
}

// A host as the parser makes it, or an error saying why there is none.
type __urlHost = { host: string; error: string };

function __urlHostOf(points: Ref<i64[]>, special: boolean): __urlHost {
  const failed = { host: "", error: "Invalid URL" };
  const n = points.length as i64;
  if (n > 0 && points[0] === 91) {
    if (points[(n - 1) as usize] !== 93) return failed;
    const address = __urlIpv6(points.slice(1, n - 1));
    if (address.length === 0) return failed;
    return { host: "[" + __urlIpv6Text(address) + "]", error: "" };
  }
  let raw: u8[] = [];
  for (const c of points) {
    if (!special && __urlForbiddenHost(c)) return failed;
    __urlPut(raw, c, special ? "none" : "c0");
  }
  if (!special) return { host: __urlText(raw), error: "" };
  const decoded = __urlPercentDecode(raw);
  const idna = __urlDomainToAscii(__urlText(decoded));
  if (idna === null || idna.length === 0) return failed;
  const ascii = idna;
  for (const c of __urlPoints(ascii)) {
    if (__urlForbiddenHost(c) || c <= 31 || c === 37 || c === 127)
      return failed;
  }
  if (__urlEndsInNumber(ascii)) {
    const v4 = __urlIpv4(ascii);
    if (v4 < 0) return failed;
    return { host: __urlIpv4Text(v4), error: "" };
  }
  return { host: ascii, error: "" };
}

// A domain as UTS #46 processing gives it to ASCII for a URL host, or null when a label isn't
// valid: each label mapped, then written as Punycode behind "xn--" unless already ASCII. The
// mapping is approximated by NFKC and lowercasing, with UTS #46's ignored characters dropped
// and its full stops read as '.'; its bidi and joiner rules aren't applied.
function __urlDomainToAscii(domain: string): string | null {
  let ascii = true;
  for (const c of __urlPoints(domain)) if (c > 127) ascii = false;
  const lower = domain.toLowerCase();
  if (ascii && !lower.startsWith("xn--") && !lower.includes(".xn--"))
    return lower;
  for (const c of __urlPoints(domain)) if (__urlIdnaDisallowed(c)) return null;
  const mapped = __urlIdnaMap(domain);
  for (const c of __urlPoints(mapped))
    if (__urlIdnaDisallowed(c) || __urlForbiddenHost(c)) return null;
  let out: string[] = [];
  for (const label of mapped.split(".")) {
    let plain = true;
    const points = __urlPoints(label);
    for (const c of points) if (c > 127) plain = false;
    if (!plain) {
      if (label.startsWith("xn--")) return null;
      out.push("xn--" + __urlPunycode(points));
      continue;
    }
    if (label.startsWith("xn--")) {
      const decoded = __urlUnpunycode(label.slice(4));
      if (decoded === null) return null;
      // A label must already be as mapping leaves it, and need its Punycode.
      const text = __urlPointsText(decoded);
      let wide = false;
      for (const c of decoded) if (c > 127) wide = true;
      if (!wide || __urlIdnaMap(text) !== text) return null;
    }
    out.push(label);
  }
  return out.join(".");
}

// Code points UTS #46 disallows: controls, the no-break space it maps to a space, U+FFFD and
// noncharacters.
function __urlIdnaDisallowed(c: i64): boolean {
  return (
    c < 0x20 ||
    (c >= 0x7f && c <= 0xa0) ||
    c === 0xfffd ||
    (c >= 0xfdd0 && c <= 0xfdef) ||
    (c & 0xfffe) === 0xfffe
  );
}

function __urlIdnaMap(domain: string): string {
  let kept: u8[] = [];
  for (const c of __urlPoints(domain)) {
    if (
      c === 0xad ||
      c === 0x34f ||
      c === 0x200b ||
      c === 0x2060 ||
      c === 0xfeff ||
      (c >= 0x180b && c <= 0x180d) ||
      (c >= 0xfe00 && c <= 0xfe0f)
    )
      continue;
    __urlPut(
      kept,
      c === 0x3002 || c === 0xff0e || c === 0xff61 ? 46 : c,
      "none",
    );
  }
  return __urlText(kept).normalize("NFKC").toLowerCase().normalize("NFC");
}

function __urlPointsText(points: Ref<i64[]>): string {
  let out: u8[] = [];
  for (const c of points) __urlPut(out, c, "none");
  return __urlText(out);
}

// RFC 3492's bias adaptation, with its parameters for IDNA: base 36, tmin 1, tmax 26, skew 38,
// damp 700.
function __urlPunyAdapt(delta: i64, count: i64, first: boolean): i64 {
  let d = first ? delta / 700 : delta / 2;
  d += d / count;
  let k = 0;
  while (d > 455) {
    d = d / 35;
    k += 36;
  }
  return k + (36 * d) / (d + 38);
}

function __urlPunyThreshold(k: i64, bias: i64): i64 {
  return k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias;
}

// A label's code points as Punycode, without its "xn--".
function __urlPunycode(input: Ref<i64[]>): string {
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
        const t = __urlPunyThreshold(k, bias);
        if (q < t) break;
        const digit = t + ((q - t) % (36 - t));
        out.push((digit < 26 ? digit + 97 : digit + 22) as u8);
        q = (q - t) / (36 - t);
        k += 36;
      }
      out.push((q < 26 ? q + 97 : q + 22) as u8);
      bias = __urlPunyAdapt(delta, h + 1, h === basic);
      delta = 0;
      h += 1;
    }
    delta += 1;
    n += 1;
  }
  return __urlText(out);
}

// Punycode as code points, or null when it isn't valid Punycode.
function __urlUnpunycode(input: string): i64[] | null {
  const points = __urlPoints(input);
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
      const t = __urlPunyThreshold(k, bias);
      if (digit < t) break;
      w *= 36 - t;
      k += 36;
    }
    const count = (out.length as i64) + 1;
    bias = __urlPunyAdapt(i - old, count, old === 0);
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

// node:url's domainToASCII: a domain as a URL's host would hold it, or "" when it can't be one.
function __idnToAscii(domain: string): string {
  const host = __urlHostOf(__urlPoints(domain), true);
  return host.error.length > 0 || host.host.startsWith("[") ? "" : host.host;
}

// node:url's domainToUnicode: the same domain with each "xn--" label decoded.
function __idnToUnicode(domain: string): string {
  const ascii = __idnToAscii(domain);
  let out: string[] = [];
  for (const label of ascii.split(".")) {
    const decoded = label.startsWith("xn--")
      ? __urlUnpunycode(label.slice(4))
      : null;
    out.push(decoded === null ? label : __urlPointsText(decoded));
  }
  return out.join(".");
}

function __urlForbiddenHost(c: i64): boolean {
  return (
    c === 0 ||
    c === 9 ||
    c === 10 ||
    c === 13 ||
    c === 32 ||
    c === 35 ||
    c === 47 ||
    c === 58 ||
    c === 60 ||
    c === 62 ||
    c === 63 ||
    c === 64 ||
    c === 91 ||
    c === 92 ||
    c === 93 ||
    c === 94 ||
    c === 124
  );
}

// Whether a domain's last label is a number, which makes the domain an IPv4 address.
function __urlEndsInNumber(domain: string): boolean {
  let parts = domain.split(".");
  if (parts[parts.length - 1].length === 0) {
    if (parts.length === 1) return false;
    parts.pop();
  }
  const last = parts[parts.length - 1];
  if (last.length === 0) return false;
  let digits = true;
  for (let i = 0; i < last.length; i++) {
    if (!__urlDigit(last.charCodeAt(i) as i64)) digits = false;
  }
  return digits || __urlIpv4Number(last) >= 0;
}

// A part of an IPv4 address in decimal, octal after '0' or hexadecimal after '0x', or -1.
// Values past 2^40 stay there, as any of them is too large.
function __urlIpv4Number(text: string): i64 {
  if (text.length === 0) return -1;
  let radix: i64 = 10;
  let digits = text;
  if (text.startsWith("0x") || text.startsWith("0X")) {
    radix = 16;
    digits = text.slice(2);
  } else if (text.length >= 2 && text.startsWith("0")) {
    radix = 8;
    digits = text.slice(1);
  }
  let n: i64 = 0;
  for (let i = 0; i < digits.length; i++) {
    const d = __urlHexValue(digits.charCodeAt(i) as i64);
    if (d < 0 || d >= radix) return -1;
    if (n < 1099511627776) n = n * radix + d;
  }
  return n;
}

// An IPv4 address as a number, or -1.
function __urlIpv4(text: string): i64 {
  let parts = text.split(".");
  if (parts[parts.length - 1].length === 0 && parts.length > 1) parts.pop();
  if (parts.length > 4) return -1;
  let numbers: i64[] = [];
  for (const part of parts) {
    const n = __urlIpv4Number(part);
    if (n < 0) return -1;
    numbers.push(n);
  }
  const count = numbers.length as i64;
  for (let i: i64 = 0; i + 1 < count; i++) {
    if (numbers[i as usize] > 255) return -1;
  }
  const last = numbers[(count - 1) as usize];
  let limit: i64 = 1;
  for (let i: i64 = 0; i < 5 - count; i++) limit = limit * 256;
  if (last >= limit) return -1;
  let address = last;
  let scale: i64 = 16777216;
  for (let i: i64 = 0; i + 1 < count; i++) {
    address = address + numbers[i as usize] * scale;
    scale = scale / 256;
  }
  return address;
}

function __urlIpv4Text(address: i64): string {
  return (
    String(address >> 24) +
    "." +
    String((address >> 16) & 255) +
    "." +
    String((address >> 8) & 255) +
    "." +
    String(address & 255)
  );
}

// An IPv6 address's eight pieces, or none when the text isn't one.
function __urlIpv6(input: Ref<i64[]>): i64[] {
  const none: i64[] = [];
  let address: i64[] = [0, 0, 0, 0, 0, 0, 0, 0];
  let piece: i64 = 0;
  let compress: i64 = -1;
  let p: i64 = 0;
  if (__urlAt(input, p) === 58) {
    if (__urlAt(input, p + 1) !== 58) return none;
    p += 2;
    piece++;
    compress = piece;
  }
  while (__urlAt(input, p) !== -1) {
    if (piece === 8) return none;
    if (__urlAt(input, p) === 58) {
      if (compress !== -1) return none;
      p++;
      piece++;
      compress = piece;
      continue;
    }
    let value: i64 = 0;
    let length: i64 = 0;
    while (length < 4 && __urlHexValue(__urlAt(input, p)) >= 0) {
      value = value * 16 + __urlHexValue(__urlAt(input, p));
      p++;
      length++;
    }
    if (__urlAt(input, p) === 46) {
      if (length === 0) return none;
      p -= length;
      if (piece > 6) return none;
      let seen: i64 = 0;
      while (__urlAt(input, p) !== -1) {
        let v4: i64 = -1;
        if (seen > 0) {
          if (__urlAt(input, p) === 46 && seen < 4) p++;
          else return none;
        }
        if (!__urlDigit(__urlAt(input, p))) return none;
        while (__urlDigit(__urlAt(input, p))) {
          const d = __urlAt(input, p) - 48;
          if (v4 === -1) v4 = d;
          else if (v4 === 0) return none;
          else v4 = v4 * 10 + d;
          if (v4 > 255) return none;
          p++;
        }
        address[piece as usize] = address[piece as usize] * 256 + v4;
        seen++;
        if (seen === 2 || seen === 4) piece++;
      }
      if (seen !== 4) return none;
      break;
    } else if (__urlAt(input, p) === 58) {
      p++;
      if (__urlAt(input, p) === -1) return none;
    } else if (__urlAt(input, p) !== -1) return none;
    address[piece as usize] = value;
    piece++;
  }
  if (compress !== -1) {
    let swaps = piece - compress;
    piece = 7;
    while (piece !== 0 && swaps > 0) {
      const held = address[piece as usize];
      address[piece as usize] = address[(compress + swaps - 1) as usize];
      address[(compress + swaps - 1) as usize] = held;
      piece--;
      swaps--;
    }
  } else if (piece !== 8) return none;
  return address;
}

// An IPv6 address written with its longest run of zero pieces, if two or more, as '::'.
function __urlIpv6Text(address: Ref<i64[]>): string {
  let compress: i64 = -1;
  let best: i64 = 1;
  let i: i64 = 0;
  while (i < 8) {
    let j = i;
    while (j < 8 && address[j as usize] === 0) j++;
    if (j - i > best) {
      best = j - i;
      compress = i;
    }
    i = j > i ? j : i + 1;
  }
  const digits = "0123456789abcdef";
  let out = "";
  let skipping = false;
  for (let k: i64 = 0; k < 8; k++) {
    const v = address[k as usize];
    if (skipping && v === 0) continue;
    skipping = false;
    if (compress === k) {
      out = out + (k === 0 ? "::" : ":");
      skipping = true;
      continue;
    }
    let hex = "";
    let n = v;
    while (true) {
      hex = digits.charAt(n & 15) + hex;
      n = n >> 4;
      if (n === 0) break;
    }
    out = out + hex;
    if (k !== 7) out = out + ":";
  }
  return out;
}

// Percent-encoded UTF-8 decoded, as decodeURIComponent does, or null for a '%' without two hex
// digits after it or bytes that aren't UTF-8.
function __urlDecodeStrict(text: string): string | null {
  const bytes = new TextEncoder().encode(text);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    if (bytes[i] !== 37) {
      out.push(bytes[i]);
      i += 1;
      continue;
    }
    if (
      i + 2 >= bytes.length + 0 ||
      __urlHexValue(bytes[i + 1] as i64) < 0 ||
      __urlHexValue(bytes[i + 2] as i64) < 0
    )
      return null;
    out.push(
      (__urlHexValue(bytes[i + 1] as i64) * 16 +
        __urlHexValue(bytes[i + 2] as i64)) as u8,
    );
    i += 3;
  }
  if (!__urlUtf8Valid(out)) return null;
  return new TextDecoder().decode(out);
}

// Whether bytes are well-formed UTF-8: no overlong forms, surrogates or code points past U+10FFFF.
function __urlUtf8Valid(bytes: Ref<u8[]>): boolean {
  const n = bytes.length as i64;
  let i: i64 = 0;
  while (i < n) {
    const b = bytes[i as usize] as i64;
    let need: i64 = 0;
    let low: i64 = 0x80;
    let high: i64 = 0xbf;
    if (b < 0x80) need = 0;
    else if (b >= 0xc2 && b <= 0xdf) need = 1;
    else if (b === 0xe0) {
      need = 2;
      low = 0xa0;
    } else if (b === 0xed) {
      need = 2;
      high = 0x9f;
    } else if (b >= 0xe1 && b <= 0xef) need = 2;
    else if (b === 0xf0) {
      need = 3;
      low = 0x90;
    } else if (b === 0xf4) {
      need = 3;
      high = 0x8f;
    } else if (b >= 0xf1 && b <= 0xf3) need = 3;
    else return false;
    if (i + need >= n) return false;
    for (let k: i64 = 1; k <= need; k++) {
      const c = bytes[(i + k) as usize] as i64;
      if (c < (k === 1 ? low : 0x80) || c > (k === 1 ? high : 0xbf))
        return false;
    }
    i += need + 1;
  }
  return true;
}

// A URL's path as its pathname gives it.
function __urlPathText(url: Ref<__urlRecord>): string {
  if (url.opaque) return url.path[0];
  if (url.path.length === 0) return "";
  return "/" + url.path.join("/");
}

// The code points a URL is parsed from: its leading and trailing C0 controls and spaces gone,
// then every tab and newline.
function __urlInput(raw: string): i64[] {
  const all = __urlPoints(raw);
  let first: i64 = 0;
  let end = all.length as i64;
  while (first < end && all[first as usize] <= 32) first++;
  while (end > first && all[(end - 1) as usize] <= 32) end--;
  let input: i64[] = [];
  input.reserve(end - first);
  for (let i = first; i < end; i++) {
    const c = all[i as usize];
    if (c !== 9 && c !== 10 && c !== 13) input.push(c);
  }
  return input;
}

// The parser's path state: reads segments into url from p, the first begun in segment, up to the
// '?', '#' or end that ends the path, and gives where that is.
function __urlReadPath(
  input: Ref<i64[]>,
  start: i64,
  url: Mut<__urlRecord>,
  begun: u8[],
  special: boolean,
): i64 {
  let segment = begun;
  let p = start;
  while (true) {
    const c = __urlAt(input, p);
    // '/', or '\' in a special URL, which the parser takes for one.
    const slash = c === 47 || (special && c === 92);
    if (c === -1 || slash || c === 63 || c === 35) {
      let text = __urlText(segment);
      segment = [];
      if (__urlDoubleDot(text)) {
        __urlShorten(url);
        if (!slash) url.path.push("");
      } else if (__urlSingleDot(text) && !slash) url.path.push("");
      else if (!__urlSingleDot(text)) {
        if (
          url.scheme === "file" &&
          url.path.length === 0 &&
          __urlDrive(text, false)
        )
          text = text.slice(0, 1) + ":";
        url.path.push(text);
      }
      if (!slash) return p;
    } else __urlPut(segment, c, "path");
    p++;
  }
}

// The parser's host and port states over the code points between an authority's user info and
// its end: the URL's host and port set, or the message of the failure.
function __urlHostPort(
  points: Ref<i64[]>,
  url: Mut<__urlRecord>,
  special: boolean,
): string {
  const failure = "Invalid URL";
  const n = points.length as i64;
  // The host ends at the first ':' outside brackets.
  let end = n;
  let brackets = false;
  for (let i: i64 = 0; i < n && end === n; i++) {
    const c = points[i as usize];
    if (c === 58 && !brackets) end = i;
    else if (c === 91) brackets = true;
    else if (c === 93) brackets = false;
  }
  if (end === 0 && (end < n || special)) return failure;
  const host = __urlHostOf(points.slice(0, end), special);
  if (host.error.length > 0) return host.error;
  url.host = host.host;
  url.hasHost = true;
  if (end + 1 >= n) return "";
  let port: i64 = 0;
  for (let i = end + 1; i < n; i++) {
    const d = points[i as usize];
    if (!__urlDigit(d)) return failure;
    port = port * 10 + (d - 48);
    if (port > 65535) return failure;
  }
  url.port = port === __urlDefaultPort(url.scheme) ? -1 : port;
  return "";
}

// A form-urlencoded name or value read back: '+' as a space, then percent escapes as UTF-8.
function __urlFormDecode(text: string): string {
  const bytes = new TextEncoder().encode(text.replaceAll("+", " "));
  return __urlText(__urlPercentDecode(bytes));
}

// An application/x-www-form-urlencoded string's names and values, each name then its value.
function __urlFormPairs(text: string): string[] {
  let pairs: string[] = [];
  for (const pair of text.split("&")) {
    if (pair.length === 0) continue;
    const eq = pair.indexOf("=");
    pairs.push(__urlFormDecode(eq >= 0 ? pair.slice(0, eq) : pair));
    pairs.push(eq >= 0 ? __urlFormDecode(pair.slice(eq + 1)) : "");
  }
  return pairs;
}

// Appends text as application/x-www-form-urlencoded writes a name or value.
function __urlFormPut(out: Mut<u8[]>, text: string) {
  for (const c of __urlPoints(text)) {
    if (c === 32) out.push(43);
    else
      __urlPut(
        out,
        c,
        __urlAlpha(c) ||
          __urlDigit(c) ||
          c === 42 ||
          c === 45 ||
          c === 46 ||
          c === 95
          ? "none"
          : "form",
      );
  }
}

// Whether a sorts before b by UTF-16 code units, as JavaScript compares strings.
function __urlBefore(a: string, b: string): boolean {
  const n = a.length < b.length ? a.length : b.length;
  for (let i = 0; i < n; i++) {
    const x = a.charCodeAt(i);
    const y = b.charCodeAt(i);
    if (x !== y) return x < y;
  }
  return a.length < b.length;
}

// A URL's query as name and value pairs, or form data on its own. The pairs sit in a Cell, so
// a URL's searchParams change in place while the URL keeps them read-only.
class URLSearchParams {
  // Each name, then its value.
  private pairs: Cell<string[]> = new Cell<string[]>([]);
  // Whether the pairs have changed, which makes them the query of the URL they belong to.
  __urlChanged: Cell<boolean> = new Cell<boolean>(false);

  constructor(
    init?:
      string | [string, string][] | URLSearchParams | Record<string, string>,
  ) {
    let pairs: string[] = [];
    if (init !== null) {
      if (typeof init === "string")
        pairs = __urlFormPairs(init.startsWith("?") ? init.slice(1) : init);
      else if (init instanceof URLSearchParams) {
        for (const [name, value] of init.entries()) {
          pairs.push(name);
          pairs.push(value);
        }
      } else if (Array.isArray(init)) {
        for (const [name, value] of init) {
          pairs.push(name);
          pairs.push(value);
        }
      } else {
        for (const [name, value] of Object.entries(init)) {
          pairs.push(name);
          pairs.push(value);
        }
      }
    }
    this.pairs.set(pairs);
  }

  *[Symbol.iterator](): Generator<[string, string]> {
    for (const [name, value] of this.entries()) yield [name, value];
  }

  // Takes the pairs of a query set on the URL these belong to, which stand until they change.
  __urlReset(query: string) {
    this.pairs.set(__urlFormPairs(query));
    this.__urlChanged.set(false);
  }

  get size(): i64 {
    const pairs = this.pairs.replace([]);
    const n = (pairs.length / 2) as i64;
    this.pairs.set(pairs);
    return n;
  }

  append(name: string, value: string) {
    let pairs = this.pairs.replace([]);
    pairs.push(name);
    pairs.push(value);
    this.changed(pairs);
  }

  // Drops every pair with the name, or only those also holding the value given.
  delete(name: string, value?: string) {
    const pairs = this.pairs.replace([]);
    let kept: string[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name && (value === null || pairs[i + 1] === value))
        continue;
      kept.push(pairs[i]);
      kept.push(pairs[i + 1]);
    }
    this.changed(kept);
  }

  get(name: string): string | null {
    const pairs = this.pairs.replace([]);
    let found: string | null = null;
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name) {
        found = pairs[i + 1];
        break;
      }
    }
    this.pairs.set(pairs);
    return found;
  }

  getAll(name: string): string[] {
    const pairs = this.pairs.replace([]);
    let out: string[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name) out.push(pairs[i + 1]);
    }
    this.pairs.set(pairs);
    return out;
  }

  has(name: string, value?: string): boolean {
    const pairs = this.pairs.replace([]);
    let found = false;
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] === name && (value === null || pairs[i + 1] === value))
        found = true;
    }
    this.pairs.set(pairs);
    return found;
  }

  // The first pair with the name takes the value, and the rest with it go.
  set(name: string, value: string) {
    const pairs = this.pairs.replace([]);
    let kept: string[] = [];
    let found = false;
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (pairs[i] !== name) {
        kept.push(pairs[i]);
        kept.push(pairs[i + 1]);
      } else if (!found) {
        found = true;
        kept.push(name.clone());
        kept.push(value.clone());
      }
    }
    if (!found) {
      kept.push(name);
      kept.push(value);
    }
    this.changed(kept);
  }

  // Orders the pairs by name, by UTF-16 code units, keeping pairs of one name in their order.
  sort() {
    const pairs = this.pairs.replace([]);
    const count = (pairs.length / 2) as i64;
    let order: i64[] = [];
    for (let i: i64 = 0; i < count; i++) {
      let j = i;
      while (
        j > 0 &&
        __urlBefore(
          pairs[(2 * i) as usize],
          pairs[(2 * order[(j - 1) as usize]) as usize],
        )
      )
        j--;
      order.splice(j, 0, i);
    }
    let sorted: string[] = [];
    for (const i of order) {
      sorted.push(pairs[(2 * i) as usize]);
      sorted.push(pairs[(2 * i + 1) as usize]);
    }
    this.changed(sorted);
  }

  toString(): string {
    const pairs = this.pairs.replace([]);
    let out: u8[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      if (i > 0) out.push(38);
      __urlFormPut(out, pairs[i]);
      out.push(61);
      __urlFormPut(out, pairs[i + 1]);
    }
    this.pairs.set(pairs);
    return __urlText(out);
  }

  // Over the live list, as WHATWG URL iterates: the pairs are back in place while the callback
  // runs, so it reads and changes them, and a pair it appends is visited.
  forEach(callback: (value: string, name: string) => void) {
    for (let i: usize = 0; ; i += 2) {
      const pairs = this.pairs.replace([]);
      if (i + 1 >= pairs.length) {
        this.pairs.set(pairs);
        return;
      }
      const name = pairs[i];
      const value = pairs[i + 1];
      this.pairs.set(pairs);
      callback(value, name);
    }
  }

  entries(): [string, string][] {
    const pairs = this.pairs.replace([]);
    let out: [string, string][] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2)
      out.push([pairs[i], pairs[i + 1]]);
    this.pairs.set(pairs);
    return out;
  }

  keys(): string[] {
    return this.every(0);
  }
  values(): string[] {
    return this.every(1);
  }

  // Every name, or every value.
  private every(at: usize): string[] {
    const pairs = this.pairs.replace([]);
    let out: string[] = [];
    for (let i: usize = at; i < pairs.length; i += 2) out.push(pairs[i]);
    this.pairs.set(pairs);
    return out;
  }

  // A copy whose pairs change apart from these.
  clone(): URLSearchParams {
    const pairs = this.pairs.replace([]);
    const copy = new URLSearchParams();
    copy.pairs.set(pairs.clone());
    copy.__urlChanged.set(this.__urlChanged.get());
    this.pairs.set(pairs);
    return copy;
  }

  private changed(pairs: string[]) {
    this.pairs.set(pairs);
    this.__urlChanged.set(true);
  }
}

// An option's value as an error about a database's or broker's URL shows it. One holding '@' may be
// the end of a password with a '?' in it, which the URL takes for the start of its query.
function __shown(value: string): string {
  return value.includes("@")
    ? "a value with '@' in it, which isn't shown as it may be part of a password"
    : "'" + value + "'";
}

// Refuses such a URL about to be connected to in plain text when its query has an option about TLS
// that turned nothing on, as a misspelled one does. The client reads `known`, or no such option when
// it is empty; one written there as off is taken at its word. The option's value isn't repeated.
function __plainText(
  params: Ref<URLSearchParams>,
  known: string,
  instead: string,
): void throws TypeError {
  const said = known.length > 0 && params.has(known);
  for (const [name, value] of params.entries()) {
    const lower = name.toLowerCase();
    if (!lower.includes("tls") && !lower.includes("ssl")) continue;
    if (
      [
        "false",
        "0",
        "no",
        "off",
        "disable",
        "disabled",
        "none",
        "f",
        "n",
      ].includes(value.toLowerCase())
    )
      continue;
    // Beside the option that says plain text, only another spelling of it asks for TLS.
    if (
      said &&
      !/^(use|require)?(ssl|tls)(mode)?$/.test(lower.replace(/[-_]/g, ""))
    )
      continue;
    if (name.includes("@"))
      throw new TypeError(
        "an option in the URL has '@' in its name, so it may be the end of a password with a '?' in it, which is written %3F there",
      );
    throw new TypeError(
      "'" +
        name +
        "' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write " +
        instead +
        ", or take '" +
        name +
        "' out",
    );
  }
}
