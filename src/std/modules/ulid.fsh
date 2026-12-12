// ULIDs, imported as std:ulid, as github.com/ulid/spec gives them: 26 characters of Crockford's
// base32, a 48-bit Unix time in milliseconds then 80 random bits, so they sort by when they were
// made. ulid() and decodeTime(id) are npm ulid's, so a port changes only the specifier.
import { randomBytes } from "std:crypto";

export class UlidError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "UlidError";
  }
}

const ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const MAX40 = 1099511627775;

// The last ULID's millisecond and its 80 random bits as two 40-bit halves, shared by every thread.
type Last = { ms: i64; hi: i64; lo: i64 };
const last = new Lock<Last>({ ms: -1, hi: 0, lo: 0 });

function half(bytes: Ref<u8[]>, from: usize): i64 {
  let n = 0;
  for (let i = from; i < from + 5; i++) n = (n << 8) | (bytes[i] as i64);
  return n;
}

function base32(value: i64, count: i64): string {
  let out = "";
  for (let i = count - 1; i >= 0; i--)
    out += ALPHABET.charAt((value >> (5 * i)) & 31);
  return out;
}

// A new ULID. Within one millisecond, or when the clock goes back, the random bits are the last
// ULID's plus one, as the spec's monotonic factory makes them, so ULIDs sort in the order they
// were made on any thread. Running out of the 80 bits moves to the next millisecond rather than
// failing.
export function ulid(): string {
  const fresh = randomBytes(10);
  const now = Date.now();
  const t = last.update((l): Last => {
    if (now > l.ms) {
      l.ms = now;
      l.hi = half(fresh, 0);
      l.lo = half(fresh, 5);
    } else if (l.lo < MAX40) {
      l.lo += 1;
    } else {
      l.lo = 0;
      if (l.hi < MAX40) l.hi += 1;
      else {
        l.hi = 0;
        l.ms += 1;
      }
    }
    return { ms: l.ms, hi: l.hi, lo: l.lo };
  });
  return base32(t.ms, 10) + base32(t.hi, 8) + base32(t.lo, 8);
}

// The Unix time in milliseconds a ULID was made at. Lowercase reads as uppercase, as the spec
// allows; anything else outside the alphabet, or a length other than 26, throws.
export function decodeTime(id: string): i64 throws UlidError {
  if (id.length !== 26)
    throw new UlidError(
      `a ULID is 26 characters, not ${id.length}: ${JSON.stringify(id)}`,
    );
  const upper = id.toUpperCase();
  let ms = 0;
  for (let i = 0; i < 26; i++) {
    const digit = ALPHABET.indexOf(upper.charAt(i));
    if (digit < 0)
      throw new UlidError(
        `${JSON.stringify(id.charAt(i))} isn't a ULID character, in ${JSON.stringify(id)}`,
      );
    if (i === 0 && digit > 7)
      throw new UlidError(
        `${JSON.stringify(id)} has a time past the largest a ULID holds, 7ZZZZZZZZZ`,
      );
    if (i < 10) ms = ms * 32 + digit;
  }
  return ms;
}
