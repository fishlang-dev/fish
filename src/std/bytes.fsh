// bytes.toBase64(options) and bytes.toHex(), as TC39's Uint8Array methods. Text is built as bytes
// and decoded once, since appending to a string copies it.
function __arrayToBase64(
  bytes: Ref<u8[]>,
  options?: { alphabet?: "base64" | "base64url"; omitPadding?: boolean },
): string {
  return __arrayBase64Text(
    bytes,
    options?.alphabet === "base64url",
    options?.omitPadding !== true,
  );
}
function __arrayBase64Text(
  bytes: Ref<u8[]>,
  url: boolean,
  pad: boolean,
): string {
  const table = new TextEncoder().encode(
    url
      ? "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
      : "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/",
  );
  const n = bytes.length;
  let out: u8[] = [];
  out.reserve((((n + 2) / 3) * 4) as i64);
  let i: usize = 0;
  while (i + 3 <= n) {
    const v =
      ((bytes[i] as i64) << 16) |
      ((bytes[i + 1] as i64) << 8) |
      (bytes[i + 2] as i64);
    out.push(table[(v >> 18) as usize]);
    out.push(table[((v >> 12) & 63) as usize]);
    out.push(table[((v >> 6) & 63) as usize]);
    out.push(table[(v & 63) as usize]);
    i += 3;
  }
  const left = n - i;
  if (left > 0) {
    const v =
      ((bytes[i] as i64) << 16) | (left === 2 ? (bytes[i + 1] as i64) << 8 : 0);
    out.push(table[(v >> 18) as usize]);
    out.push(table[((v >> 12) & 63) as usize]);
    if (left === 2) out.push(table[((v >> 6) & 63) as usize]);
    if (pad) {
      if (left === 1) out.push(61);
      out.push(61);
    }
  }
  return new TextDecoder().decode(out);
}
function __arrayToHex(bytes: Ref<u8[]>): string {
  const digits = new TextEncoder().encode("0123456789abcdef");
  let out: u8[] = [];
  out.reserve((bytes.length * 2) as i64);
  for (const b of bytes) {
    out.push(digits[(b >> 4) as usize]);
    out.push(digits[(b & 15) as usize]);
  }
  return new TextDecoder().decode(out);
}
// A base64 character's value, or -1 for one outside the alphabet.
function __arrayBase64Value(c: i64, url: boolean): i64 {
  if (c >= 65 && c <= 90) return c - 65;
  if (c >= 97 && c <= 122) return c - 71;
  if (c >= 48 && c <= 57) return c + 4;
  if (c === (url ? 45 : 43)) return 62;
  if (c === (url ? 95 : 47)) return 63;
  return -1;
}
// ASCII whitespace, as the HTML spec and TC39 skip it.
function __arrayBase64Space(c: i64): boolean {
  return c === 32 || c === 9 || c === 10 || c === 12 || c === 13;
}
// A chunk of 2, 3 or 4 characters' values as its bytes. A short chunk's bits past its last byte are
// dropped, or refused when they must be zero.
function __arrayBase64Chunk(
  out: Mut<u8[]>,
  v: i64,
  count: i64,
  strict: boolean,
): void throws TypeError {
  const bits = v << ((4 - count) * 6);
  if (strict && (bits & (count === 2 ? 0xffff : count === 3 ? 0xff : 0)) !== 0)
    throw new TypeError(
      'base64 input has bits set past its last byte; fix its last character, or decode with lastChunkHandling: "loose"',
    );
  out.push((bits >> 16) as u8);
  if (count > 2) out.push(((bits >> 8) & 255) as u8);
  if (count > 3) out.push((bits & 255) as u8);
}
// u8.fromBase64(s, options), TC39's FromBase64 with no length limit.
function __arrayFromBase64(
  s: string,
  options?: {
    alphabet?: "base64" | "base64url";
    lastChunkHandling?: "loose" | "strict" | "stop-before-partial";
  },
): u8[] throws TypeError {
  let out: u8[] = [];
  out.reserve(((s.length as i64) / 4) * 3);
  __arrayBase64Into(out, s, options, -1);
  return out;
}
// TC39's FromBase64 into out, at most max bytes when max isn't -1: whole chunks only, stopping
// before one that wouldn't fit. Gives how much of s it read.
function __arrayBase64Into(
  out: Mut<u8[]>,
  s: string,
  options: {
    alphabet?: "base64" | "base64url";
    lastChunkHandling?: "loose" | "strict" | "stop-before-partial";
  } | null,
  max: i64,
): i64 throws TypeError {
  const url = options?.alphabet === "base64url";
  const handling = options?.lastChunkHandling ?? "loose";
  if (max === 0) return 0;
  const text = new TextEncoder().encode(s);
  const n = text.length as i64;
  let v: i64 = 0;
  let count: i64 = 0;
  let i: i64 = 0;
  let read: i64 = 0;
  while (true) {
    while (i < n && __arrayBase64Space(text[i as usize] as i64)) i++;
    if (i === n) {
      if (count === 0) return n;
      if (handling === "stop-before-partial") return read;
      if (handling === "strict")
        throw new TypeError(
          "base64 input ends in a chunk without its padding; pad it with '=', or decode with lastChunkHandling: \"loose\"",
        );
      if (count === 1)
        throw new TypeError(
          "base64 input ends in a lone character, which holds no whole byte; check it isn't cut short",
        );
      __arrayBase64Chunk(out, v, count, false);
      return n;
    }
    const c = text[i as usize] as i64;
    i++;
    if (c === 61) {
      if (count < 2)
        throw new TypeError(
          "base64 padding '=' goes after the second or third character of a chunk of four",
        );
      while (i < n && __arrayBase64Space(text[i as usize] as i64)) i++;
      if (count === 2) {
        if (i === n) {
          if (handling === "stop-before-partial") return read;
          throw new TypeError(
            "base64 padding after two characters is '=='; add the second '='",
          );
        }
        if (text[i as usize] === 61) {
          i++;
          while (i < n && __arrayBase64Space(text[i as usize] as i64)) i++;
        }
      }
      if (i < n)
        throw new TypeError(
          "base64 input goes on after its padding; '=' only ends it",
        );
      __arrayBase64Chunk(out, v, count, handling === "strict");
      return n;
    }
    const d = __arrayBase64Value(c, url);
    if (d < 0)
      throw new TypeError(
        url
          ? "base64url input holds a character outside A-Z, a-z, 0-9, '-' and '_'; decode standard base64 without alphabet: \"base64url\""
          : "base64 input holds a character outside A-Z, a-z, 0-9, '+' and '/'; decode base64url with alphabet: \"base64url\"",
      );
    // A chunk that would end past max isn't started: its bytes couldn't all be written.
    const room = max - (out.length as i64);
    if (
      max >= 0 &&
      ((room === 1 && count === 2) || (room === 2 && count === 3))
    )
      return read;
    v = (v << 6) | d;
    count++;
    if (count === 4) {
      __arrayBase64Chunk(out, v, 4, false);
      v = 0;
      count = 0;
      read = i;
      if (max >= 0 && (out.length as i64) === max) return read;
    }
  }
}
// bytes.setFromBase64(s, options): TC39's SetFromBase64, the bytes decoded before an error kept.
function __arraySetFromBase64(
  target: Mut<u8[]>,
  s: string,
  options?: {
    alphabet?: "base64" | "base64url";
    lastChunkHandling?: "loose" | "strict" | "stop-before-partial";
  },
): { read: i64; written: i64 } throws TypeError {
  let out: u8[] = [];
  let read: i64 = 0;
  try {
    read = __arrayBase64Into(out, s, options, target.length as i64);
  } catch (e) {
    for (let i: usize = 0; i < out.length; i++) target[i] = out[i];
    throw e;
  }
  for (let i: usize = 0; i < out.length; i++) target[i] = out[i];
  return { read, written: out.length as i64 };
}
function __arrayHexValue(c: i64): i64 {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return c - 87;
  if (c >= 65 && c <= 70) return c - 55;
  return -1;
}
// bytes.setFromHex(s): TC39's SetFromHex, as many whole bytes as fit, those before an error kept.
function __arraySetFromHex(
  target: Mut<u8[]>,
  s: string,
): { read: i64; written: i64 } throws TypeError {
  if (s.length % 2 !== 0)
    throw new TypeError(
      "hex input has an odd number of digits; each byte is two",
    );
  const text = new TextEncoder().encode(s);
  let read: usize = 0;
  let written: usize = 0;
  // A character past ASCII is never a digit, so the error comes before a pair runs off the end.
  while (read < text.length && written < target.length) {
    const high = __arrayHexValue(text[read] as i64);
    const low = __arrayHexValue(text[read + 1] as i64);
    if (high < 0 || low < 0)
      throw new TypeError(
        "hex input holds a character outside 0-9, a-f and A-F",
      );
    target[written] = (high * 16 + low) as u8;
    written += 1;
    read += 2;
  }
  return { read: read as i64, written: written as i64 };
}
// u8.fromHex(s): two digits a byte, in either case.
function __arrayFromHex(s: string): u8[] throws TypeError {
  const text = new TextEncoder().encode(s);
  if (text.length % 2 !== 0)
    throw new TypeError(
      "hex input has an odd number of digits; each byte is two",
    );
  let out: u8[] = [];
  out.reserve((text.length / 2) as i64);
  let i: usize = 0;
  while (i < text.length) {
    const high = __arrayHexValue(text[i] as i64);
    const low = __arrayHexValue(text[i + 1] as i64);
    if (high < 0 || low < 0)
      throw new TypeError(
        "hex input holds a character outside 0-9, a-f and A-F",
      );
    out.push((high * 16 + low) as u8);
    i += 2;
  }
  return out;
}
