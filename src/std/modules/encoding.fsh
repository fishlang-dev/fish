// Bytes as base32 and base58 text and back, imported as std:encoding: RFC 4648's base32 and
// base32hex alphabets, Crockford's base32, and Bitcoin's base58. Named and shaped like TC39's
// toBase64 and fromBase64.

export class EncodingError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "EncodingError";
  }
}

type Base32Alphabet = "base32" | "base32hex" | "crockford";

const BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
const BASE32HEX = "0123456789ABCDEFGHIJKLMNOPQRSTUV";
const CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const BASE58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

function alphabetOf(alphabet: Base32Alphabet): string {
  return alphabet === "base32hex"
    ? BASE32HEX
    : alphabet === "crockford"
      ? CROCKFORD
      : BASE32;
}

// Bytes as base32, five bits a character. RFC 4648's alphabets pad to a multiple of 8 characters
// unless omitPadding is set; Crockford's never pads.
export function toBase32(
  bytes: Ref<u8[]>,
  options?: { alphabet?: Base32Alphabet; omitPadding?: boolean },
): string {
  const alphabet = options?.alphabet ?? "base32";
  const table = new TextEncoder().encode(alphabetOf(alphabet));
  let out: u8[] = [];
  out.reserve((((bytes.length + 4) / 5) * 8) as i64);
  let bits = 0;
  let count = 0;
  for (const b of bytes) {
    bits = ((bits << 8) | (b as i64)) & 0xffff;
    count += 8;
    while (count >= 5) {
      count -= 5;
      out.push(table[((bits >> count) & 31) as usize]);
    }
  }
  if (count > 0) out.push(table[((bits << (5 - count)) & 31) as usize]);
  if (alphabet !== "crockford" && options?.omitPadding !== true)
    while (out.length % 8 !== 0) out.push(61);
  return new TextDecoder().decode(out);
}

// A base32 character's value, or -1 for one outside the alphabet. Either case reads; Crockford's
// also reads I and L as 1 and O as 0.
function base32Value(c: string, alphabet: Base32Alphabet): i64 {
  const upper = c.toUpperCase();
  if (alphabet === "crockford") {
    if (upper === "I" || upper === "L") return 1;
    if (upper === "O") return 0;
  }
  return alphabetOf(alphabet).indexOf(upper) as i64;
}

// Base32 text as bytes. Padding is optional, but padding that is there must be whole; Crockford's
// hyphens are skipped. Bits past the last whole byte are dropped.
export function fromBase32(
  text: string,
  options?: { alphabet?: Base32Alphabet },
): u8[] throws EncodingError {
  const alphabet = options?.alphabet ?? "base32";
  let out: u8[] = [];
  let bits = 0;
  let count = 0;
  let chars = 0;
  let padded = 0;
  const n = text.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const c = text.charAt(i);
    if (alphabet === "crockford" && c === "-") continue;
    if (alphabet !== "crockford" && c === "=") {
      padded += 1;
      continue;
    }
    if (padded > 0)
      throw new EncodingError(
        `base32 text goes on after its padding, at ${i}: ${JSON.stringify(text)}`,
      );
    const v = base32Value(c, alphabet);
    if (v < 0)
      throw new EncodingError(
        `${JSON.stringify(c)} at ${i} isn't a ${alphabet} character`,
      );
    chars += 1;
    bits = ((bits << 5) | v) & 0xffff;
    count += 5;
    if (count >= 8) {
      count -= 8;
      out.push(((bits >> count) & 255) as u8);
    }
  }
  const tail = chars % 8;
  if (tail === 1 || tail === 3 || tail === 6)
    throw new EncodingError(
      `base32 text of ${chars} characters doesn't end on a whole byte: ${JSON.stringify(text)}`,
    );
  if (padded > 0 && (chars + padded) % 8 !== 0)
    throw new EncodingError(
      `base32 padding must make the text a multiple of 8 characters: ${JSON.stringify(text)}`,
    );
  return out;
}

// Bytes as base58 in Bitcoin's alphabet, each leading zero byte a leading "1".
export function toBase58(bytes: Ref<u8[]>): string {
  let zeros: usize = 0;
  while (zeros < bytes.length && bytes[zeros] === 0) zeros += 1;
  // The number's base-58 digits, least significant first.
  let digits: i64[] = [];
  for (let i = zeros; i < bytes.length; i++) {
    let carry = bytes[i] as i64;
    for (let j: usize = 0; j < digits.length; j++) {
      carry += digits[j] * 256;
      digits[j] = carry % 58;
      carry = carry / 58;
    }
    while (carry > 0) {
      digits.push(carry % 58);
      carry = carry / 58;
    }
  }
  const table = new TextEncoder().encode(BASE58);
  let out: u8[] = [];
  for (let i: usize = 0; i < zeros; i++) out.push(49);
  for (let j = digits.length; j > 0; j--)
    out.push(table[digits[j - 1] as usize]);
  return new TextDecoder().decode(out);
}

// Base58 text in Bitcoin's alphabet as bytes, each leading "1" a leading zero byte.
export function fromBase58(text: string): u8[] throws EncodingError {
  const n = text.length as i64;
  let ones = 0;
  while (ones < n && text.charAt(ones) === "1") ones += 1;
  // The number's bytes, least significant first.
  let bytes: i64[] = [];
  for (let i = ones; i < n; i++) {
    const c = text.charAt(i);
    let carry = BASE58.indexOf(c) as i64;
    if (carry < 0)
      throw new EncodingError(
        `${JSON.stringify(c)} at ${i} isn't a base58 character`,
      );
    for (let j: usize = 0; j < bytes.length; j++) {
      carry += bytes[j] * 58;
      bytes[j] = carry & 255;
      carry = carry >> 8;
    }
    while (carry > 0) {
      bytes.push(carry & 255);
      carry = carry >> 8;
    }
  }
  let out: u8[] = [];
  for (let i = 0; i < ones; i++) out.push(0);
  for (let j = bytes.length; j > 0; j--) out.push(bytes[j - 1] as u8);
  return out;
}
