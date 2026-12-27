// Seeded random numbers, imported as std:random: the same seed gives the same sequence on every
// platform and build. Not for secrets, keys or tokens: anyone who sees a few outputs can predict
// the rest. Use crypto.getRandomValues or crypto.randomBytes for those.

// SplitMix64, the generator property tests draw from. Changing it changes every seeded sequence.
export class Random {
  source: PropRandom;
  constructor(seed: i64) {
    this.source = new PropRandom(seed as u64);
  }
  // The next 64 random bits.
  next(this: Mut<this>): u64 {
    return this.source.next();
  }
  // A float in [0, 1), from the top 53 bits.
  random(this: Mut<this>): f64 {
    return ((this.next() >> 11) as f64) / 9007199254740992.0;
  }
  // An integer in [min, max), as crypto.randomInt takes them, without modulo bias.
  randomInt(this: Mut<this>, min: i64, max: i64): i64 {
    if (max <= min)
      panic(`randomInt: max (${max}) must be greater than min (${min})`);
    const span = (max as u64).wrappingSub(min as u64);
    // The largest multiple of span that fits, so every remainder is equally likely.
    const limit = 18446744073709551615 - (18446744073709551615 % span);
    let x = this.next();
    while (x >= limit) x = this.next();
    return (min as u64).wrappingAdd(x % span) as i64;
  }
  // Puts items in a random order in place, each order equally likely: Fisher-Yates, drawing the
  // element for each place from those not yet placed. Elements are moved by pop and splice, since
  // one can't be moved out of its array by index.
  shuffle<T>(this: Mut<this>, items: Mut<T[]>): void {
    let placed: T[] = [];
    while (items.length > 0) {
      const j = this.randomInt(0, items.length as i64);
      const last = items.pop() as T;
      if (j === (items.length as i64)) placed.push(last);
      else {
        let taken = items.splice(j, 1, last);
        placed.push(taken.pop() as T);
      }
    }
    while (placed.length > 0) items.push(placed.pop() as T);
  }
}
