// Fixed-point decimals for money, imported as std:decimal: an i128 mantissa and a scale of 0 to 28
// digits after the point, as Rust's rust_decimal keeps them, so 0.1 + 0.2 is exactly 0.3.

// How a result with more digits than it can keep is rounded, as Java's RoundingMode names them:
// toward or away from zero, toward positive or negative infinity, or to the nearest with a tie
// going away from zero, toward zero or to the even neighbour (banker's rounding).
export type Rounding =
  "down" | "up" | "ceiling" | "floor" | "halfUp" | "halfDown" | "halfEven";

// Text that isn't a decimal: not digits with an optional sign and point, more than 28 digits after
// the point, or too large to hold.
export class DecimalError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "DecimalError";
  }
}

const MAX_SCALE: i64 = 28;
const LIMIT: u128 = 170141183460469231731687303715884105727;
const MIN: i128 = -170141183460469231731687303715884105727 - 1;
const LOW: u128 = 18446744073709551615;

function pow10(n: i64): u128 {
  let p: u128 = 1;
  for (let i = 0; i < n; i++) p = p * 10;
  return p;
}

function magnitude(m: i128): u128 {
  return m < 0 ? (-(m + 1) as u128) + 1 : (m as u128);
}

// Whether a quotient q is rounded up, given how its dropped part compares with half a unit (-1
// below, 0 exactly, 1 above), whether anything was dropped, and the sign of the result.
function roundsUp(
  q: u128,
  half: i64,
  inexact: boolean,
  negative: boolean,
  mode: Rounding,
): boolean {
  if (!inexact) return false;
  switch (mode) {
    case "down":
      return false;
    case "up":
      return true;
    case "ceiling":
      return !negative;
    case "floor":
      return negative;
    case "halfUp":
      return half >= 0;
    case "halfDown":
      return half > 0;
    default:
      return half > 0 || (half === 0 && q % 2 === 1);
  }
}

// n / p rounded by mode; sticky says the true dividend is a little more than n.
function divRound(
  n: u128,
  p: u128,
  sticky: boolean,
  negative: boolean,
  mode: Rounding,
): u128 {
  const q = n / p;
  const rem = n % p;
  const twice = rem * 2;
  const half = twice > p || (twice === p && sticky) ? 1 : twice === p ? 0 : -1;
  return roundsUp(q, half, rem !== 0 || sticky, negative, mode) ? q + 1 : q;
}

function signed(mag: u128, negative: boolean, op: string): i128 {
  if (mag > LIMIT) panic("attempt to " + op + " decimals with overflow");
  return negative ? -(mag as i128) : (mag as i128);
}

// The 256-bit product of two magnitudes, as its high and low halves.
type Wide = { hi: u128; lo: u128 };

function wideMul(a: u128, b: u128): Wide {
  const a0 = a & LOW;
  const a1 = a >> 64;
  const b0 = b & LOW;
  const b1 = b >> 64;
  const mid1 = a0 * b1;
  const mid2 = a1 * b0;
  const lo1 = (a0 * b0).wrappingAdd((mid1 & LOW) << 64);
  const lo2 = lo1.wrappingAdd((mid2 & LOW) << 64);
  const carries = ((lo1 < a0 * b0 ? 1 : 0) + (lo2 < lo1 ? 1 : 0)) as u128;
  return { hi: a1 * b1 + (mid1 >> 64) + (mid2 >> 64) + carries, lo: lo2 };
}

function wideDiv10(w: Wide): { q: Wide; digit: u128 } {
  const top = ((w.hi % 10) << 64) | (w.lo >> 64);
  const bottom = ((top % 10) << 64) | (w.lo & LOW);
  return {
    q: { hi: w.hi / 10, lo: ((top / 10) << 64) | (bottom / 10) },
    digit: bottom % 10,
  };
}

export class Decimal {
  readonly mantissa: i128;
  readonly scale: i64;

  // mantissa / 10^scale; a scale outside 0 to 28 panics.
  constructor(mantissa: i128, scale: i64 = 0) {
    if (scale < 0 || scale > MAX_SCALE)
      panic("a decimal's scale is 0 to 28, not " + scale);
    this.mantissa = mantissa;
    this.scale = scale;
  }

  // Exactly the decimal text says: an optional sign, digits, and an optional point with up to 28
  // digits after it. Trailing zeros are kept as scale, so "1.50" prints as 1.50.
  static parse(text: string): Decimal throws DecimalError {
    let i: usize = 0;
    const negative = text.startsWith("-");
    if (negative || text.startsWith("+")) i = 1;
    let mag: u128 = 0;
    let digits = 0;
    let scale: i64 = -1;
    for (; i < text.length; i++) {
      const c = text.charCodeAt(i) as i64;
      if (c === 46 && scale < 0) {
        scale = 0;
        continue;
      }
      if (c < 48 || c > 57)
        throw new DecimalError("'" + text + "' isn't a decimal number");
      const next = mag * 10 + ((c - 48) as u128);
      if (mag > LIMIT / 10 || next > LIMIT)
        throw new DecimalError("'" + text + "' is too large for a decimal");
      mag = next;
      digits++;
      if (scale >= 0) scale++;
    }
    if (digits === 0)
      throw new DecimalError("'" + text + "' isn't a decimal number");
    if (scale > MAX_SCALE)
      throw new DecimalError(
        "'" + text + "' has more than 28 digits after the point",
      );
    return new Decimal(
      negative ? -(mag as i128) : (mag as i128),
      scale < 0 ? 0 : scale,
    );
  }

  // Every digit, with as many after the point as the scale.
  toString(): string {
    let digits = String(magnitude(this.mantissa)).padStart(
      (this.scale + 1) as usize,
      "0",
    );
    if (this.scale > 0) {
      const at = (digits.length as i64) - this.scale;
      digits = digits.slice(0, at) + "." + digits.slice(at);
    }
    return this.mantissa < 0 ? "-" + digits : digits;
  }

  // Rounded or padded with zeros to exactly digits after the point.
  toFixed(digits: i64, mode: Rounding = "halfEven"): string {
    const r = this.round(digits, mode);
    return r.scale === digits ? r.toString() : r.rescaled(digits).toString();
  }

  toJSON(): string {
    return this.toString();
  }

  // Rounded to at most digits after the point; one already that short is unchanged.
  round(digits: i64, mode: Rounding = "halfEven"): Decimal {
    const to = digits < 0 ? 0 : digits;
    if (to >= this.scale) return new Decimal(this.mantissa, this.scale);
    const negative = this.mantissa < 0;
    const mag = divRound(
      magnitude(this.mantissa),
      pow10(this.scale - to),
      false,
      negative,
      mode,
    );
    return new Decimal(signed(mag, negative, "round"), to);
  }

  // The same value with scale digits after the point, which must not be fewer than it has.
  private rescaled(scale: i64): Decimal {
    const m =
      this.mantissa.checkedMul(pow10(scale - this.scale) as i128) ??
      panic("attempt to rescale decimals with overflow");
    return new Decimal(m, scale);
  }

  add(other: Ref<Decimal>): Decimal {
    const scale = this.scale > other.scale ? this.scale : other.scale;
    const m =
      this.rescaled(scale).mantissa.checkedAdd(
        other.rescaled(scale).mantissa,
      ) ?? panic("attempt to add decimals with overflow");
    return new Decimal(m, scale);
  }

  sub(other: Ref<Decimal>): Decimal {
    return this.add(other.neg());
  }

  // The exact product, keeping as many digits after the point as fit, at most 28, rounded half
  // to even past that.
  mul(other: Ref<Decimal>): Decimal {
    const negative = this.mantissa < 0 !== other.mantissa < 0;
    let w = wideMul(magnitude(this.mantissa), magnitude(other.mantissa));
    let scale = this.scale + other.scale;
    let last: u128 = 0;
    let sticky = false;
    while (scale > MAX_SCALE || w.hi !== 0 || w.lo > LIMIT) {
      if (scale === 0) panic("attempt to multiply decimals with overflow");
      sticky = sticky || last !== 0;
      const d = wideDiv10(w);
      w = d.q;
      last = d.digit;
      scale--;
    }
    const half = last > 5 || (last === 5 && sticky) ? 1 : last === 5 ? 0 : -1;
    const mag = roundsUp(w.lo, half, last !== 0 || sticky, negative, "halfEven")
      ? w.lo + 1
      : w.lo;
    return new Decimal(signed(mag, negative, "multiply"), scale);
  }

  // The quotient to scale digits after the point, rounded by mode. With no scale it keeps as many
  // digits as fit, at most 28, rounded half to even, then drops trailing zeros. Dividing by zero
  // panics.
  div(
    other: Ref<Decimal>,
    scale: i64 = -1,
    mode: Rounding = "halfEven",
  ): Decimal {
    if (other.mantissa === 0) panic("attempt to divide a decimal by zero");
    const exact = scale < 0;
    const to = exact ? MAX_SCALE : scale > MAX_SCALE ? MAX_SCALE : scale;
    const negative = this.mantissa < 0 !== other.mantissa < 0;
    const a = magnitude(this.mantissa);
    const b = magnitude(other.mantissa);
    // The quotient's digits are a / b's, shifted by the scales: n more digits after its point.
    const n = to - this.scale + other.scale;
    if (n < 0) {
      const mag = divRound(a / b, pow10(-n), a % b !== 0, negative, mode);
      return new Decimal(signed(mag, negative, "divide"), to);
    }
    let q = a / b;
    let r = a % b;
    let taken = 0;
    while (taken < n) {
      let digit: u128 = 0;
      let next: u128 = 0;
      for (let k = 0; k < 10; k++) {
        if (next >= b - r) {
          next = next - (b - r);
          digit++;
        } else {
          next = next + r;
        }
      }
      if (q > LIMIT / 10) break;
      const grown = q * 10 + digit;
      if (grown > LIMIT) break;
      q = grown;
      r = next;
      taken++;
    }
    const dropped = n - taken;
    if (dropped > (exact ? to : 0))
      panic("attempt to divide decimals with overflow");
    const twice = r * 2;
    const half = twice > b ? 1 : twice === b ? 0 : -1;
    let mag = roundsUp(q, half, r !== 0, negative, mode) ? q + 1 : q;
    let s = to - dropped;
    while (exact && s > 0 && mag % 10 === 0) {
      mag = mag / 10;
      s--;
    }
    return new Decimal(signed(mag, negative, "divide"), s);
  }

  neg(): Decimal {
    if (this.mantissa === MIN)
      panic("attempt to negate a decimal with overflow");
    return new Decimal(-this.mantissa, this.scale);
  }

  abs(): Decimal {
    return this.mantissa < 0
      ? this.neg()
      : new Decimal(this.mantissa, this.scale);
  }

  // -1, 0 or 1 as this is less than, equal to or greater than other, whatever their scales.
  compare(other: Ref<Decimal>): i64 {
    const scale = this.scale > other.scale ? this.scale : other.scale;
    const a = this.mantissa.checkedMul(pow10(scale - this.scale) as i128);
    const b = other.mantissa.checkedMul(pow10(scale - other.scale) as i128);
    // A mantissa too large to rescale is further from zero than any the other scale holds.
    if (a === null) return this.mantissa < 0 ? -1 : 1;
    if (b === null) return other.mantissa < 0 ? 1 : -1;
    return a < b ? -1 : a > b ? 1 : 0;
  }

  // Equal in value: 1.50 equals 1.5.
  equals(other: Ref<this>): boolean {
    return this.compare(other) === 0;
  }
}
