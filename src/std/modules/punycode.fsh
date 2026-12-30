// RFC 3492 Punycode encoding and decoding, matching node:punycode, sharing the Punycode
// core with std:url.
import {
  __punycodeDecode,
  __punycodeEncode,
  __punycodePoints,
  __punycodePointsText,
} from "../punycode-core.fsh";

class PunycodeUcs2 {
  // Decodes a string into an array of Unicode scalar values (0..0x10FFFF).
  decode(str: string): i64[] {
    return __punycodePoints(str);
  }

  // Encodes an array of Unicode scalar values (0..0x10FFFF, excluding surrogates) into a string.
  encode(codePoints: Ref<i64[]>): string throws RangeError {
    for (const c of codePoints) {
      if (c < 0 || c > 0x10ffff || (c >= 0xd800 && c <= 0xdfff))
        throw new RangeError("Invalid code point: " + String(c));
    }
    return __punycodePointsText(codePoints);
  }
}

export const ucs2 = new PunycodeUcs2();

// Encodes a Unicode string to its RFC 3492 Punycode ASCII representation.
export function encode(input: string): string {
  return __punycodeEncode(__punycodePoints(input));
}

// Decodes an RFC 3492 Punycode ASCII string back to Unicode.
export function decode(input: string): string throws RangeError {
  const decoded = __punycodeDecode(input);
  if (decoded === null) throw new RangeError("Invalid Punycode input");
  return __punycodePointsText(decoded);
}

function isLabelSeparator(c: i64): boolean {
  return c === 0x2e || c === 0x3002 || c === 0xff0e || c === 0xff61;
}

function splitDomain(domain: string): string[] {
  let labels: string[] = [];
  let current: i64[] = [];
  for (const c of __punycodePoints(domain)) {
    if (isLabelSeparator(c)) {
      labels.push(__punycodePointsText(current));
      current = [];
    } else {
      current.push(c);
    }
  }
  labels.push(__punycodePointsText(current));
  return labels;
}

function hasNonAscii(points: Ref<i64[]>): boolean {
  for (const c of points) if (c >= 128) return true;
  return false;
}

// Converts a Unicode domain name or email address to its ASCII Punycode form.
// Preserves the email local-part before '@' and leaves pure-ASCII labels unchanged.
export function toASCII(input: string): string {
  const at = input.indexOf("@");
  const prefix = at >= 0 ? input.slice(0, at + 1) : "";
  const domain = at >= 0 ? input.slice(at + 1) : input;
  let out: string[] = [];
  for (const label of splitDomain(domain)) {
    const points = __punycodePoints(label);
    if (hasNonAscii(points)) {
      const lower = label.toLowerCase();
      out.push("xn--" + __punycodeEncode(__punycodePoints(lower)));
    } else {
      out.push(label);
    }
  }
  return prefix + out.join(".");
}

// Converts a Punycode ASCII domain name or email address back to Unicode.
// Decodes "xn--" labels (case-insensitive) and leaves other labels and email local-parts intact.
export function toUnicode(input: string): string throws RangeError {
  const at = input.indexOf("@");
  const prefix = at >= 0 ? input.slice(0, at + 1) : "";
  const domain = at >= 0 ? input.slice(at + 1) : input;
  let out: string[] = [];
  for (const label of splitDomain(domain)) {
    if (label.length >= 4 && label.slice(0, 4).toLowerCase() === "xn--") {
      out.push(decode(label.slice(4).toLowerCase()));
    } else {
      out.push(label);
    }
  }
  return prefix + out.join(".");
}
