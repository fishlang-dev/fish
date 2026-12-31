type TemplateStringsArray = string[];
// The checker writes a Cell's 'cell.update(f)' as 'cell.set(__cellUpdate(cell.get(), f))'.
function __cellUpdate<T>(value: T, update: (value: T) => T): T {
  return update(value);
}
// The checker writes a debug build's 'dbg(x)' as '__dbgShow(x, header)'.
function __dbgShow<T>(value: T, header: string): T {
  console.error("%s %O", header, value);
  return value;
}
function* __arrayEntries<T>(xs: Ref<T[]>): Generator<[i64, T]> {
  let i = 0;
  for (const x of xs) {
    yield [i, x.clone()];
    i++;
  }
}
function* __arrayKeys<T>(xs: Ref<T[]>): Generator<i64> {
  for (let i = 0; i < (xs.length as i64); i++) yield i;
}
function* __arrayValues<T>(xs: Ref<T[]>): Generator<T> {
  for (const x of xs) yield x.clone();
}
// Over an array of mutable references, each element lent on, which keeps the array mutably
// borrowed while the generator or anything it gave lives: a clone would be a second copy.
function* __arrayEntriesMut<T>(xs: Mut<Mut<T>[]>): Generator<[i64, Mut<T>]> {
  for (let i: usize = 0; i < xs.length; i++) yield [i as i64, xs[i]];
}
function* __arrayValuesMut<T>(xs: Mut<Mut<T>[]>): Generator<Mut<T>> {
  for (let i: usize = 0; i < xs.length; i++) yield xs[i];
}
// Number.isNaN and its siblings, given the number as an f64. They leave Math alone, which a
// program may declare a Math of its own over.
function __numberIsNan(x: f64): boolean {
  return x !== x;
}

function __numberIsFinite(x: f64): boolean {
  return x - x === 0.0;
}

function __numberIsInteger(x: f64): boolean {
  return __numberIsFinite(x) && x % 1.0 === 0.0;
}

function __numberIsSafeInteger(x: f64): boolean {
  return (
    __numberIsInteger(x) && x <= 9007199254740991.0 && x >= -9007199254740991.0
  );
}

function __absolute(x: f64): f64 {
  return x < 0.0 ? -x : x;
}
// Math.sumPrecise: the exact sum, rounded once, kept as Shewchuk's non-overlapping partials. A sum
// past f64's range is carried as a count of 2**1024 beside them, as the proposal's reference does.
function __mathSumPrecise(xs: Iterable<f64>): f64 {
  const big = 8.98846567431158e307;
  const halfUlp = 9.9792015476736e291;
  let partials: f64[] = [];
  let count: usize = 0;
  let overflow = 0.0;
  let special = 0.0;
  let nonFinite = false;
  let negativeZeros = true;
  for (const value of xs) {
    if (value - value !== 0.0) {
      special = !nonFinite || value === special ? value : 0.0 / 0.0;
      nonFinite = true;
      continue;
    }
    if (nonFinite) continue;
    if (negativeZeros) {
      if (value === 0.0 && 1.0 / value < 0.0) continue;
      negativeZeros = false;
    }
    let x = value;
    let used: usize = 0;
    for (let i: usize = 0; i < count; i++) {
      let y = partials[i]!;
      if (__absolute(x) < __absolute(y)) {
        const t = x;
        x = y;
        y = t;
      }
      let hi = x + y;
      let lo = y - (hi - x);
      if (hi - hi !== 0.0) {
        const sign = hi > 0.0 ? 1.0 : -1.0;
        overflow += sign;
        x = x - sign * big - sign * big;
        if (__absolute(x) < __absolute(y)) {
          const t = x;
          x = y;
          y = t;
        }
        hi = x + y;
        lo = y - (hi - x);
      }
      if (lo !== 0.0) {
        partials[used] = lo;
        used++;
      }
      x = hi;
    }
    count = used;
    if (x !== 0.0) {
      if (count < partials.length) partials[count] = x;
      else partials.push(x);
      count++;
    }
  }
  if (nonFinite) return special;
  if (negativeZeros) return -0.0;
  let m = count;
  let hi = 0.0;
  let lo = 0.0;
  if (overflow !== 0.0) {
    const next = m > 0 ? partials[m - 1]! : 0.0;
    if (m > 0) m--;
    if (
      overflow > 1.0 ||
      overflow < -1.0 ||
      (overflow > 0.0 && next > 0.0) ||
      (overflow < 0.0 && next < 0.0)
    )
      return overflow > 0.0 ? 1.0 / 0.0 : -1.0 / 0.0;
    const x = overflow * big;
    const y = next / 2.0;
    hi = x + y;
    lo = (y - (hi - x)) * 2.0;
    // Half an ulp below 2**1024 rounds to infinity unless a smaller partial pulls it back down.
    if (2.0 * hi - 2.0 * hi !== 0.0) {
      if (hi > 0.0)
        return hi === big && lo === -halfUlp && m > 0 && partials[m - 1]! < 0.0
          ? 1.7976931348623157e308
          : 1.0 / 0.0;
      return hi === -big && lo === halfUlp && m > 0 && partials[m - 1]! > 0.0
        ? -1.7976931348623157e308
        : -1.0 / 0.0;
    }
    if (lo !== 0.0) {
      if (m < partials.length) partials[m] = lo;
      else partials.push(lo);
      m++;
      lo = 0.0;
    }
    hi *= 2.0;
  }
  while (m > 0) {
    const x = hi;
    const y = partials[m - 1]!;
    m--;
    hi = x + y;
    lo = y - (hi - x);
    if (lo !== 0.0) break;
  }
  // A remainder of exactly half an ulp rounds by the sign of the next partial down.
  if (
    m > 0 &&
    ((lo < 0.0 && partials[m - 1]! < 0.0) ||
      (lo > 0.0 && partials[m - 1]! > 0.0))
  ) {
    const y = lo * 2.0;
    const x = hi + y;
    if (y === x - hi) hi = x;
  }
  return hi;
}

// RegExp.escape(s) where s isn't a literal; the checker folds a literal's with src/regex.fsh's
// regexEscape, which this matches.
function __regexpEscape(s: string): string {
  let out = "";
  for (const c of s) {
    const p = c.codePointAt(0)!;
    const alnum =
      (p >= 0x30 && p <= 0x39) ||
      (p >= 0x41 && p <= 0x5a) ||
      (p >= 0x61 && p <= 0x7a);
    const space =
      p === 0x20 ||
      p === 0xa0 ||
      p === 0x1680 ||
      (p >= 0x2000 && p <= 0x200a) ||
      p === 0x2028 ||
      p === 0x2029 ||
      p === 0x202f ||
      p === 0x205f ||
      p === 0x3000 ||
      p === 0xfeff;
    if (out.length === 0 && alnum) out += `\\x${p.toString(16)}`;
    else if ("^$\\.*+?()[]{}|/".includes(c)) out += `\\${c}`;
    else if (p >= 0x09 && p <= 0x0d)
      out += `\\${["t", "n", "v", "f", "r"][(p - 0x09) as usize]!}`;
    else if (",-=<>#&!%:;@~'`\"".includes(c) || space)
      out +=
        p <= 0xff
          ? `\\x${p.toString(16).padStart(2, "0")}`
          : `\\u${p.toString(16).padStart(4, "0")}`;
    else out += c;
  }
  return out;
}

function __arrayChars(s: string): string[] {
  let out: string[] = [];
  for (const c of s) out.push(c);
  return out;
}
// Where v first is from an index on, or last with `back`, compared by value; -1 when it isn't there.
function __arrayEqualAt<T>(
  xs: Ref<T[]>,
  v: Ref<T>,
  from: i64,
  back: boolean,
): i64 {
  const n = xs.length as i64;
  let i = from < 0 ? n + from : from;
  if (back) {
    if (i >= n) i = n - 1;
    for (; i >= 0; i--) if (xs[i as usize] === v) return i;
    return -1;
  }
  if (i < 0) i = 0;
  for (; i < n; i++) if (xs[i as usize] === v) return i;
  return -1;
}
// Whether v is in xs from an index on, compared by value, with NaN equal to itself.
function __arrayIncludes<T>(xs: Ref<T[]>, v: Ref<T>, from: i64): boolean {
  const n = xs.length as i64;
  let i = from < 0 ? n + from : from;
  if (i < 0) i = 0;
  for (; i < n; i++) if (__sameValueZero(xs[i as usize], v)) return true;
  return false;
}
function __arrayCollect<T>(g: Generator<T>): T[] {
  let out: T[] = [];
  for (const x of g) out.push(x);
  return out;
}
async function __arrayCollectAsync<T>(g: AsyncGenerator<T>): Promise<T[]> {
  let out: T[] = [];
  for await (const x of g) out.push(x);
  return out;
}
// What 'Array.from' and a spread make of an 'Iterable' parameter, looped over as 'for...of' loops
// over it: the parameter itself, or through a reference to it, each value cloned.
function __arrayFromIterable<T>(xs: Iterable<T>): T[] {
  let out: T[] = [];
  for (const x of xs) out.push(x);
  return out;
}
function __arrayFromIterableRef<T>(xs: Ref<Iterable<T>>): T[] {
  let out: T[] = [];
  for (const x of xs) out.push(x.clone());
  return out;
}
// Iterator.from(xs): what 'for...of' reads from xs, one value at a time.
function* __iteratorFrom<T>(xs: Iterable<T>): Generator<T> {
  for (const x of xs) yield x;
}
function* __iteratorFromRef<T>(xs: Ref<Iterable<T>>): Generator<T> {
  for (const x of xs) yield x.clone();
}
function* __iterMap<T, U>(
  g: Generator<T>,
  f: (value: T, index: i64) => U,
): Generator<U> {
  let i = 0;
  for (const x of g) {
    yield f(x, i);
    i++;
  }
}
function* __iterFilter<T>(
  g: Generator<T>,
  f: (value: Ref<T>, index: i64) => boolean,
): Generator<T> {
  let i = 0;
  for (const x of g) {
    if (f(x, i)) yield x;
    i++;
  }
}
function* __iterTake<T>(g: Generator<T>, n: i64): Generator<T> {
  if (n === 0) return;
  let i = 0;
  for (const x of g) {
    yield x;
    i++;
    if (i === n) return;
  }
}
function* __iterDrop<T>(g: Generator<T>, n: i64): Generator<T> {
  let i = 0;
  for (const x of g) {
    if (i < n) i++;
    else yield x;
  }
}
function* __iterFlatMap<T, U>(
  g: Generator<T>,
  f: (value: T, index: i64) => U[],
): Generator<U> {
  let i = 0;
  for (const x of g) {
    // ponytail: each element is cloned, since a loop over an array lends them; moving them out
    // needs an owning loop over arrays.
    const ys = f(x, i);
    for (const y of ys) yield y.clone();
    i++;
  }
}
function* __iterFlatMapGenerator<T, U, G extends Generator<U>>(
  g: Generator<T>,
  f: (value: T, index: i64) => G,
): Generator<U> {
  let i = 0;
  for (const x of g) {
    const ys = f(x, i);
    yield* ys;
    i++;
  }
}
function __iterReduce<T, A>(
  g: Generator<T>,
  f: (accumulator: A, value: T, index: i64) => A,
  init: A,
): A {
  let acc = init;
  let i = 0;
  for (const x of g) {
    acc = f(acc, x, i);
    i++;
  }
  return acc;
}
// The fold in a one-element tuple, so a 'T' that may itself be null isn't taken for empty.
function __iterReduceFirst<T>(
  g: Generator<T>,
  f: (accumulator: T, value: T, index: i64) => T,
): [T] | null {
  let it = g;
  const first = it.next();
  if (first.done === true) return null;
  let acc = first.value;
  let i = 1;
  for (const x of it) {
    acc = f(acc, x, i);
    i++;
  }
  return [acc];
}
function __iterForEach<T>(g: Generator<T>, f: (value: T, index: i64) => void) {
  let i = 0;
  for (const x of g) {
    f(x, i);
    i++;
  }
}
function __iterSome<T>(
  g: Generator<T>,
  f: (value: Ref<T>, index: i64) => boolean,
): boolean {
  let i = 0;
  for (const x of g) {
    if (f(x, i)) return true;
    i++;
  }
  return false;
}
function __iterEvery<T>(
  g: Generator<T>,
  f: (value: Ref<T>, index: i64) => boolean,
): boolean {
  let i = 0;
  for (const x of g) {
    if (!f(x, i)) return false;
    i++;
  }
  return true;
}
function __iterFind<T>(
  g: Generator<T>,
  f: (value: Ref<T>, index: i64) => boolean,
): T | null {
  let i = 0;
  for (const x of g) {
    if (f(x, i)) return x;
    i++;
  }
  return null;
}
// The count 'take' or 'drop' was given, or nothing when it is negative, which panics at the call.
function __iterCount(n: i64): i64 | null {
  if (n < 0) return null;
  return n;
}
// The size 'chunk' was given, or nothing when it is below 1, which panics at the call.
function __iterSize(n: i64): i64 | null {
  if (n < 1) return null;
  return n;
}
function* __iterWithIndex<T>(g: Generator<T>): Generator<[i64, T]> {
  let i = 0;
  for (const x of g) {
    yield [i, x];
    i++;
  }
}
// Ends as soon as either ends; 'b' isn't pulled once 'a' has ended.
function* __iterZip<T, U>(a: Generator<T>, b: Generator<U>): Generator<[T, U]> {
  let other = b;
  for (const x of a) {
    const y = other.next();
    if (y.done === true) return;
    yield [x, y.value];
  }
}
function* __iterChunk<T>(g: Generator<T>, n: i64): Generator<T[]> {
  let out: T[] = [];
  let k = 0;
  for (const x of g) {
    out.push(x);
    k++;
    if (k === n) {
      yield out;
      out = [];
      k = 0;
    }
  }
  if (k > 0) yield out;
}
function __arrayRange(n: i64): i64[] {
  let out: i64[] = [];
  for (let i = 0; i < n; i++) out.push(i);
  return out;
}
// 'xs.length = n' drops the elements past n. A longer length would leave holes, which a Fish
// array has no value for, so growing one panics, as a negative length throws in JavaScript.
function __arrayTruncate<T>(xs: Mut<T[]>, n: i64): void {
  assert(
    n >= 0 && n <= (xs.length as i64),
    "RangeError: an array's length can only shrink, and " +
      String(n) +
      " is not between 0 and its length " +
      String(xs.length),
  );
  xs.splice(n);
}
function __arrayFilled<T>(n: i64, x: T): T[] {
  let out: T[] = [];
  if (n === 0) return out;
  out.reserve(n);
  for (let i = 1; i < n; i++) out.push(x.clone());
  out.push(x);
  return out;
}
// ES2025's Set methods, which the checker writes 'a.union(b)' and so on as calls of. Each borrows
// both Sets and walks them in the order the spec's algorithms do, so members come out in
// JavaScript's order.
function __collectionUnion<T>(a: Ref<Set<T>>, b: Ref<Set<T>>): Set<T> {
  let out = new Set<T>();
  for (const x of a) out.add(x.clone());
  for (const x of b) out.add(x.clone());
  return out;
}
function __collectionIntersection<T>(a: Ref<Set<T>>, b: Ref<Set<T>>): Set<T> {
  let out = new Set<T>();
  if (a.size <= b.size) {
    for (const x of a) if (b.has(x.clone())) out.add(x.clone());
  } else {
    for (const x of b) if (a.has(x.clone())) out.add(x.clone());
  }
  return out;
}
function __collectionDifference<T>(a: Ref<Set<T>>, b: Ref<Set<T>>): Set<T> {
  let out = new Set<T>();
  for (const x of a) if (!b.has(x.clone())) out.add(x.clone());
  return out;
}
function __collectionSymmetricDifference<T>(
  a: Ref<Set<T>>,
  b: Ref<Set<T>>,
): Set<T> {
  let out = new Set<T>();
  for (const x of a) out.add(x.clone());
  for (const x of b) {
    if (a.has(x.clone())) out.delete(x.clone());
    else out.add(x.clone());
  }
  return out;
}
function __collectionIsSubsetOf<T>(a: Ref<Set<T>>, b: Ref<Set<T>>): boolean {
  if (a.size > b.size) return false;
  for (const x of a) if (!b.has(x.clone())) return false;
  return true;
}
function __collectionIsSupersetOf<T>(a: Ref<Set<T>>, b: Ref<Set<T>>): boolean {
  return __collectionIsSubsetOf(b, a);
}
function __collectionIsDisjointFrom<T>(
  a: Ref<Set<T>>,
  b: Ref<Set<T>>,
): boolean {
  if (a.size <= b.size) {
    for (const x of a) if (b.has(x.clone())) return false;
  } else {
    for (const x of b) if (a.has(x.clone())) return false;
  }
  return true;
}
// 'Map.groupBy(xs, f)' and 'Object.groupBy(xs, f)': the array is borrowed, as JavaScript's caller
// keeps it, so the groups hold clones.
function __collectionGroupBy<T, K>(
  xs: Ref<T[]>,
  f: (value: Ref<T>, index: i64) => K,
): Map<K, T[]> {
  let out = new Map<K, T[]>();
  let i = 0;
  for (const x of xs) {
    const k = f(x, i);
    i++;
    if (
      !out.update(k.clone(), (group) => {
        group.push(x.clone());
      })
    )
      out.set(k, [x.clone()]);
  }
  return out;
}
// A dictionary's element can't be pushed to where it is, so the groups are made in a Map first.
function __collectionGroupByObject<T>(
  xs: Ref<T[]>,
  f: (value: Ref<T>, index: i64) => string,
): Record<string, T[]> {
  const groups = __collectionGroupBy<T, string>(xs, f);
  let out: Record<string, T[]> = {};
  for (const [k, v] of groups) out[k] = v.clone();
  return out;
}
// 'xs.partitionPoint(f)' and 'xs.binarySearch(x, compare)' on a sorted array, as Rust's
// partition_point and binary_search: a miss gives where x would be inserted.
function __arrayPartitionPoint<T>(
  xs: Ref<T[]>,
  before: (value: Ref<T>) => boolean,
): i64 {
  let low: usize = 0;
  let high = xs.length;
  while (low < high) {
    const mid = low + (high - low) / 2;
    if (before(xs[mid])) low = mid + 1;
    else high = mid;
  }
  return low as i64;
}
function __arrayBinarySearch<T>(
  xs: Ref<T[]>,
  x: Ref<T>,
  compare: (a: Ref<T>, b: Ref<T>) => i64,
): { found: boolean; index: i64 } {
  let low: usize = 0;
  let high = xs.length;
  while (low < high) {
    const mid = low + (high - low) / 2;
    const order = compare(xs[mid], x);
    if (order === 0) return { found: true, index: mid as i64 };
    if (order < 0) low = mid + 1;
    else high = mid;
  }
  return { found: false, index: low as i64 };
}
// What a property test draws its inputs from: SplitMix64, seeded by FISH_PROP_SEED when a run
// replays one, else by the clock, so each run tries inputs the last didn't.
class PropRandom {
  state: u64;
  constructor(seed: u64) {
    this.state = seed;
  }
  next(this: Mut<this>): u64 {
    this.state = this.state.wrappingAdd(0x9e3779b97f4a7c15);
    let z = this.state;
    z = (z ^ (z >> 30)).wrappingMul(0xbf58476d1ce4e5b9);
    z = (z ^ (z >> 27)).wrappingMul(0x94d049bb133111eb);
    return z ^ (z >> 31);
  }
  below(this: Mut<this>, n: i64): i64 {
    return n <= 0 ? 0 : ((this.next() % (n as u64)) as i64);
  }
}
declare function fsh_rt_getenv(name: Ptr<u8>): Ptr<u8>;
function __propSeed(): u64 {
  let given = "";
  unsafe {
    const p = fsh_rt_getenv(cString("FISH_PROP_SEED"));
    if (!p.isNull()) given = fromCString(p);
  }
  const parsed = given === "" ? null : parseInt(given);
  return parsed !== null ? (parsed as u64) : (Date.now() as u64);
}
// The values a property's integers start from, which a wide or narrow type reads as its own. A
// switch rather than a constant array, which every program would fill from the heap before main.
function __propEdge(k: i64): i64 {
  switch (k) {
    case 1:
      return 1;
    case 2:
      return -1;
    case 3:
      return 2;
    case 4:
      return 127;
    case 5:
      return -128;
    case 6:
      return 255;
    case 7:
      return 256;
    case 8:
      return 32767;
    case 9:
      return -32768;
    case 10:
      return 65535;
    case 11:
      return 2147483647;
    case 12:
      return -2147483648;
    case 13:
      return 4294967295;
    case 14:
      return 9223372036854775807;
    case 15:
      return -9223372036854775807 - 1;
  }
  return 0;
}
function __propInteger(r: Mut<PropRandom>, size: i64): i64 {
  if (r.below(8) === 0) return __propEdge(r.below(16));
  const bound = size + 1;
  return r.below(2 * bound + 1) - bound;
}
function __propShrinkInteger(v: i64): i64[] {
  let out: i64[] = [];
  if (v === 0) return out;
  out.push(0);
  if (v < 0 && v > -9223372036854775807) out.push(-v);
  let step = v / 2;
  while (step !== 0 && out.length < 24) {
    out.push(v - step);
    step = step / 2;
  }
  return out;
}
function __propFloatEdge(k: i64): f64 {
  switch (k) {
    case 1:
      return -0.0;
    case 2:
      return 1.0;
    case 3:
      return -1.0;
    case 4:
      return 0.5;
    case 5:
      return 1e300;
    case 6:
      return -1e-300;
    case 7:
      return 1.0 / 0.0;
    case 8:
      return -1.0 / 0.0;
    case 9:
      return 0.0 / 0.0;
  }
  return 0.0;
}
function __propFloat(r: Mut<PropRandom>, size: i64): f64 {
  if (r.below(8) === 0) return __propFloatEdge(r.below(10));
  return (
    (((r.below(2000001) - 1000000) as f64) / 1000000.0) * ((size + 1) as f64)
  );
}
function __propShrinkFloat(v: f64): f64[] {
  let out: f64[] = [];
  if (v === 0.0 || v !== v) return out;
  out.push(0.0);
  // Truncated by hand, since a program may declare its own Math; a value this large is already whole.
  const whole = v > -9.0e18 && v < 9.0e18 ? (v as i64 as f64) : v;
  if (whole !== v && whole - whole === 0.0) out.push(whole);
  if (v - v === 0.0 && v / 2.0 !== v) out.push(v / 2.0);
  return out;
}
function __propBoolean(r: Mut<PropRandom>): boolean {
  return r.below(2) === 1;
}
function __propPick(r: Mut<PropRandom>, n: i64): i64 {
  return r.below(n);
}
function __propLength(r: Mut<PropRandom>, size: i64): i64 {
  return r.below(size / 4 + 2);
}
// The tables are local: a function reading a top-level const has it baked in, and is emitted again
// on every incremental build, which every program would pay for this prelude function.
function __propString(r: Mut<PropRandom>, size: i64): string {
  const pieces: string[] = [
    "a",
    "b",
    "z",
    "A",
    "Z",
    "0",
    "9",
    " ",
    "-",
    "_",
    ".",
    "/",
    "%",
    "é",
    "ß",
    "中",
    "😀",
    "\u0000",
    "\n",
  ];
  // Printable ASCII, 32 to 126, sliced rather than built with String.fromCharCode, which a
  // program may shadow with a String of its own.
  const ascii =
    " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~";
  const n = __propLength(r, size);
  let s = "";
  for (let i = 0; i < n; i++) {
    if (r.below(3) === 0) s += pieces[r.below(pieces.length as i64) as usize];
    else {
      const k = r.below(95);
      s += ascii.slice(k, k + 1);
    }
  }
  return s;
}
function __propShrinkString(v: Ref<string>): string[] {
  let out: string[] = [];
  const n = v.length as i64;
  if (n === 0) return out;
  out.push("");
  if (n > 1) {
    out.push(v.slice(0, n / 2));
    out.push(v.slice(n / 2));
  }
  for (let i: i64 = 0; i < n && i < 16; i++)
    out.push(v.slice(0, i) + v.slice(i + 1));
  return out;
}
interface ErrorLike {
  name: string;
  message: string;
}
type ErrorOptions = { cause?: Dyn<ErrorLike> };
declare function fsh_rt_stack_depth(): i64;
declare function fsh_rt_stack_fill(out: MutPtr<u64>, count: i64): void;
declare function fsh_rt_stack_depth_from(skip: Ptr<u8>): i64;
declare function fsh_rt_stack_fill_from(
  skip: Ptr<u8>,
  out: MutPtr<u64>,
  count: i64,
): void;
declare function fsh_rt_stack_limit_get(): i64;
declare function fsh_rt_stack_limit_set(limit: i64): void;
declare function fsh_rt_stack_text(
  frames: Ptr<u64>,
  count: i64,
  out: MutPtr<u8>,
  room: i64,
): i64;
// Where an Error is made: the program's innermost frames, capped at Error.stackTraceLimit (10 by
// default), each a pair of the runtime's static site and name, so nothing is formatted until stack
// is read. A release build keeps no frames, and comptime and a js build, which can't call C, are
// given none.
function __stackCapture(): u64[] {
  const count = unsafe { fsh_rt_stack_depth() };
  if (count === 0) return [];
  let out: u64[] = new Array(count * 2).fill(0 as u64);
  unsafe {
    fsh_rt_stack_fill(mutPtrOf(out[0]), count);
  }
  return out;
}
function __stackCaptureFrom(skip: Ref<string>): u64[] {
  if (skip.length === 0) return __stackCapture();
  const count = unsafe { fsh_rt_stack_depth_from(cString(skip)) };
  if (count === 0) return [];
  let out: u64[] = new Array(count * 2).fill(0 as u64);
  unsafe {
    fsh_rt_stack_fill_from(cString(skip), mutPtrOf(out[0]), count);
  }
  return out;
}
declare function fsh_rt_stack_short(): i32;
// Whether little of this thread's stack is left, which std's readers of nested input ask before going
// a level deeper. Comptime counts its calls and a JS engine throws by itself, so there it is false.
function __stackShort(): boolean {
  return unsafe { fsh_rt_stack_short() } !== 0;
}
// An Error's stack as V8 writes one: its name and message, then a line per frame.
function __stackText(
  name: Ref<string>,
  message: Ref<string>,
  frames: Ref<u64[]>,
): string {
  const head = message.length === 0 ? name.clone() : name + ": " + message;
  const count = (frames.length / 2) as i64;
  if (count === 0) return head;
  let text: u8[] = [0 as u8];
  const size = unsafe {
    fsh_rt_stack_text(ptrOf(frames[0]), count, mutPtrOf(text[0]), 0)
  };
  text = new Array(size + 1).fill(0 as u8);
  unsafe {
    fsh_rt_stack_text(ptrOf(frames[0]), count, mutPtrOf(text[0]), size + 1);
  }
  return head + unsafe { fromCString(ptrOf(text[0])) };
}
class Error {
  name: string = "Error";
  message: string;
  cause: Dyn<ErrorLike> | null = null;
  #frames: u64[] = __stackCapture();
  static get stackTraceLimit(): i64 {
    return unsafe { fsh_rt_stack_limit_get() };
  }
  static set stackTraceLimit(limit: i64) {
    unsafe { fsh_rt_stack_limit_set(limit) };
  }
  constructor(message?: string, options?: ErrorOptions) {
    this.message = message ?? "";
    this.cause = options?.cause ?? null;
  }
  get stack(): string {
    return __stackText(this.name, this.message, this.#frames);
  }
  __captureStack(this: Mut<this>, skip: string): void {
    this.#frames = __stackCaptureFrom(skip);
  }
}
class AbortError extends Error {
  constructor(message?: string) {
    super(message ?? "This operation was aborted");
    this.name = "AbortError";
  }
}
// What awaiting 'handle.join()' throws when the task panicked: its panic's reason.
class TaskPanic extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TaskPanic";
  }
}
class IoError extends Error {
  code: string = "";
  syscall: string = "";
  path: string | null = null;
  constructor(message: string) {
    super(message);
    this.name = "IoError";
  }
}
// Rewords a listener bind/listen IoError to name the address and port while keeping its code,
// syscall, and path unchanged.
function __listenBindError(host: string, port: i64, err: IoError): IoError {
  const addr =
    host.length === 0
      ? "0.0.0.0:" + String(port)
      : host.includes(":") && !host.startsWith("[")
        ? "[" + host + "]:" + String(port)
        : host + ":" + String(port);
  let out = err;
  if (out.code === "EADDRINUSE") {
    out.message =
      "cannot listen on " +
      addr +
      ": port " +
      String(port) +
      " is already in use";
  } else if (out.code === "EACCES" || out.code === "EPERM") {
    out.message =
      "cannot listen on " +
      addr +
      ": port " +
      String(port) +
      " requires elevated privileges (permission denied)";
  } else if (out.code !== "EINVAL") {
    const colon = out.message.indexOf(": ");
    const reason =
      colon >= 0 ? out.message.slice(colon + 2) : out.message.clone();
    out.message = "cannot listen on " + addr + ": " + reason;
  }
  return out;
}
declare function fsh_rt_last_error(
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): i64;
// The errno the program's last C call left on this thread, kept as that call returned: strerror's
// words, and its name as Node gives it.
function lastError(): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_last_error(mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  let e = new IoError(unsafe { fromCString(ptrOf(text[0])) });
  e.code = unsafe { fromCString(ptrOf(code[0])) };
  return e;
}
class JsonError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "JsonError";
  }
}
// What JavaScript throws for a value of the wrong kind, as 'new URL' does for one that isn't a URL.
class TypeError extends Error {
  constructor(message?: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "TypeError";
  }
}
class AggregateError<E> extends Error {
  errors: E[];
  constructor(errors: E[]) {
    super("All promises were rejected");
    this.name = "AggregateError";
    this.errors = errors;
  }
}
// new Promise(executor): the executor runs now, given callables that settle a one-value cell,
// which the promise awaits. The first settle closes the cell, so a later one is dropped. A cell
// never settled is never closed, so its promise waits forever, as JavaScript's does.
function __promiseCell<T, E>(
  executor: (resolve: (value: T) => void, reject: (reason: E) => void) => void,
): Channel<{ ok: true; value: T } | { ok: false; reason: E }> {
  const cell = new Channel<{ ok: true; value: T } | { ok: false; reason: E }>(
    1,
  );
  const resolved = cell.clone();
  const rejected = cell.clone();
  executor(
    (value) => {
      resolved.settle({ ok: true, value });
    },
    (reason) => {
      rejected.settle({ ok: false, reason });
    },
  );
  return cell;
}
async function __promiseAwait<T, E>(
  cell: Channel<{ ok: true; value: T } | { ok: false; reason: E }>,
): Promise<T> throws E {
  // Never empty: the cell closes holding its value.
  while (true) {
    const got = await cell.receive();
    if (got !== null) {
      if (got.ok === true) return got.value;
      throw got.reason;
    }
  }
}
function __promiseCellVoid<E>(
  executor: (resolve: () => void, reject: (reason: E) => void) => void,
): Channel<{ ok: true } | { ok: false; reason: E }> {
  const cell = new Channel<{ ok: true } | { ok: false; reason: E }>(1);
  const resolved = cell.clone();
  const rejected = cell.clone();
  executor(
    () => {
      resolved.settle({ ok: true });
    },
    (reason) => {
      rejected.settle({ ok: false, reason });
    },
  );
  return cell;
}
async function __promiseAwaitVoid<E>(
  cell: Channel<{ ok: true } | { ok: false; reason: E }>,
): Promise<void> throws E {
  while (true) {
    const got = await cell.receive();
    if (got !== null) {
      if (got.ok === true) return;
      throw got.reason;
    }
  }
}
// One whose executor takes no reject can't fail, so it may be stored as a Promise<T>.
// The value is wrapped, as a Channel can't carry an Option.
function __promiseCellResolve<T>(
  executor: (resolve: (value: T) => void) => void,
): Channel<{ value: T }> {
  const cell = new Channel<{ value: T }>(1);
  const resolved = cell.clone();
  executor((value) => {
    resolved.settle({ value });
  });
  return cell;
}
async function __promiseAwaitResolve<T>(
  cell: Channel<{ value: T }>,
): Promise<T> {
  while (true) {
    const got = await cell.receive();
    if (got !== null) return got.value;
  }
}
function __promiseCellResolveVoid(
  executor: (resolve: () => void) => void,
): Channel<boolean> {
  const cell = new Channel<boolean>(1);
  const resolved = cell.clone();
  executor(() => {
    resolved.settle(true);
  });
  return cell;
}
async function __promiseAwaitResolveVoid(
  cell: Channel<boolean>,
): Promise<void> {
  while (true) {
    const got = await cell.receive();
    if (got !== null) return;
  }
}
// Promise.withResolvers(): the cell, the promise awaiting it and the closures settling it.
function __promiseWithResolvers<T, E>() {
  const cell = new Channel<{ ok: true; value: T } | { ok: false; reason: E }>(
    1,
  );
  const resolved = cell.clone();
  const rejected = cell.clone();
  return {
    promise: __promiseAwait<T, E>(cell),
    resolve: (value: T) => {
      resolved.settle({ ok: true, value });
    },
    reject: (reason: E) => {
      rejected.settle({ ok: false, reason });
    },
  };
}
function __promiseWithResolversVoid<E>() {
  const cell = new Channel<{ ok: true } | { ok: false; reason: E }>(1);
  const resolved = cell.clone();
  const rejected = cell.clone();
  return {
    promise: __promiseAwaitVoid<E>(cell),
    resolve: () => {
      resolved.settle({ ok: true });
    },
    reject: (reason: E) => {
      rejected.settle({ ok: false, reason });
    },
  };
}
// A timer's id, which setTimeout and setInterval give and clearTimeout and clearInterval take.
type Timeout = i64;
// The runtime keeps the timers, earliest first, and this one task runs each callback in turn. It
// ends once main has returned and no timer is left.
async function __timerLoop(): Promise<void> {
  while (true) {
    const next = await timerNext();
    if (next !== null) {
      await next();
    } else {
      // An async callback still running may set another timer, so the program waits for it.
      // ponytail: polled every millisecond; wake the loop from the callback's end if that shows up
      if (unsafe { fsh_rt_started() } === 0) return;
      await sleep(1);
    }
  }
}
// An async callback runs as a task of its own, as JavaScript's runs on while later timers fire,
// so one awaiting another timer doesn't stop the timer task that would fire it. Its first part
// runs at once, so timers due together still run in the order they were set.
declare function fsh_rt_started(): i64;
function __timerDetached(callback: () => Promise<void>): () => Promise<void> {
  return async () => {
    __timerSpawn(__timerRun(callback()));
  };
}
async function __timerRun(running: Promise<void>): Promise<void> {
  await running;
}
function __timeoutClear(id: Timeout | null): void {
  if (id !== null) timerClear(id);
}
// A timer's unref(), ref() and hasRef(), as Node's Timeout has them: an unref'd timer still runs
// while the program does, but doesn't keep it running.
declare function fsh_rt_timeout_unref(id: i64): void;
declare function fsh_rt_timeout_ref(id: i64): void;
declare function fsh_rt_timeout_has_ref(id: i64): i32;
function __timeoutUnref(id: Timeout): Timeout {
  unsafe {
    fsh_rt_timeout_unref(id);
  }
  return id;
}
function __timeoutRef(id: Timeout): Timeout {
  unsafe {
    fsh_rt_timeout_ref(id);
  }
  return id;
}
function __timeoutHasRef(id: Timeout): boolean {
  return unsafe { fsh_rt_timeout_has_ref(id) } !== 0;
}
// Promise.resolve(v) and Promise.reject(e).
async function __promiseResolve<T>(value: T): Promise<T> {
  return value;
}
async function __promiseResolveVoid(): Promise<void> {}
async function __promiseReject<T, E>(reason: E): Promise<T> throws E {
  throw reason;
}
async function __promiseRejectVoid<E>(reason: E): Promise<void> throws E {
  throw reason;
}
// Promise.try(f): f runs now, and its promise gives what it gave or throws what it threw.
function __promiseTry<T, E>(f: () => T throws E) {
  let outcome: { ok: true; value: T } | { ok: false; reason: E };
  try {
    outcome = { ok: true, value: f() };
  } catch (reason) {
    outcome = { ok: false, reason };
  }
  return __promiseOutcome<T, E>(outcome);
}
async function __promiseOutcome<T, E>(
  outcome: { ok: true; value: T } | { ok: false; reason: E },
): Promise<T> throws E {
  if (outcome.ok === true) return outcome.value;
  throw outcome.reason;
}
function __promiseTryVoid<E>(f: () => void throws E) {
  let outcome: { ok: true } | { ok: false; reason: E };
  try {
    f();
    outcome = { ok: true };
  } catch (reason) {
    outcome = { ok: false, reason };
  }
  return __promiseOutcomeVoid<E>(outcome);
}
async function __promiseOutcomeVoid<E>(
  outcome: { ok: true } | { ok: false; reason: E },
): Promise<void> throws E {
  if (outcome.ok === false) throw outcome.reason;
}
function __promiseTrySafe<T>(f: () => T) {
  return __promiseResolve<T>(f());
}
function __promiseTrySafeVoid(f: () => void) {
  f();
  return __promiseResolveVoid();
}
class ParseArgsError extends Error {
  code: string;
  constructor(code: string, message: string) {
    super(message);
    this.name = "ParseArgsError";
    this.code = code;
  }
}
class TextEncoder {
  encode(input: string): u8[] {
    return utf8Encode(input);
  }
  // Writes as many whole characters of input's UTF-8 as fit into destination from its start, and
  // says how many UTF-16 units it read and bytes it wrote; a lone surrogate is U+FFFD, one unit
  // read for its three bytes, as a four-byte character is two read.
  encodeInto(
    input: string,
    destination: Mut<u8[]>,
  ): { read: i64; written: i64 } {
    const bytes = utf8Encode(input);
    const room = destination.length;
    let i: usize = 0;
    let read: i64 = 0;
    while (i < bytes.length) {
      const lead = bytes[i];
      const size: usize =
        lead < 0x80 ? 1 : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
      if (i + size > room) break;
      for (let k: usize = 0; k < size; k++) destination[i + k] = bytes[i + k];
      i += size;
      read += size === 4 ? 2 : 1;
    }
    return { read, written: i as i64 };
  }
}
// A streaming decode's state: the bytes of a character the last chunk stopped inside, whether the
// last call streamed, and whether the stream has given a character yet, after which a BOM is text.
type __DecodeState = { held: u8[]; streaming: boolean; started: boolean };
// How many bytes at the end begin a character the input stops inside, as WHATWG's decoder waits
// for: a lead byte and the continuations its range allows so far.
function __utf8Held(bytes: Ref<u8[]>): usize {
  const n = bytes.length;
  for (let back: usize = 1; back <= 3 && back <= n; back++) {
    const lead = bytes[n - back];
    if ((lead & 0xc0) === 0x80) continue;
    const need: usize =
      lead >= 0xc2 && lead <= 0xdf
        ? 2
        : lead >= 0xe0 && lead <= 0xef
          ? 3
          : lead >= 0xf0 && lead <= 0xf4
            ? 4
            : 0;
    if (need <= back) return 0;
    if (back >= 2) {
      const second = bytes[n - back + 1];
      const low: u8 = lead === 0xe0 ? 0xa0 : lead === 0xf0 ? 0x90 : 0x80;
      const high: u8 = lead === 0xed ? 0x9f : lead === 0xf4 ? 0x8f : 0xbf;
      if (second < low || second > high) return 0;
    }
    return back;
  }
  return 0;
}
// The WHATWG labels of the encodings a TextDecoder reads: latin1 and ascii name windows-1252, as
// the Encoding Standard has them, and utf-16 names UTF-16LE.
type __DecoderLabel =
  | "utf-8"
  | "utf8"
  | "utf-16le"
  | "utf-16"
  | "latin1"
  | "iso-8859-1"
  | "ascii"
  | "us-ascii"
  | "windows-1252";
function __encodingOf(label: __DecoderLabel | null): string {
  if (label === "utf-16le" || label === "utf-16") return "utf-16le";
  if (
    label === "latin1" ||
    label === "iso-8859-1" ||
    label === "ascii" ||
    label === "us-ascii" ||
    label === "windows-1252"
  )
    return "windows-1252";
  return "utf-8";
}
// A code point's UTF-8 bytes.
function __pushUtf8(out: Mut<u8[]>, cp: i64): void {
  if (cp < 0x80) out.push(cp as u8);
  else if (cp < 0x800) {
    out.push((0xc0 | (cp >> 6)) as u8);
    out.push((0x80 | (cp & 63)) as u8);
  } else if (cp < 0x10000) {
    out.push((0xe0 | (cp >> 12)) as u8);
    out.push((0x80 | ((cp >> 6) & 63)) as u8);
    out.push((0x80 | (cp & 63)) as u8);
  } else {
    out.push((0xf0 | (cp >> 18)) as u8);
    out.push((0x80 | ((cp >> 12) & 63)) as u8);
    out.push((0x80 | ((cp >> 6) & 63)) as u8);
    out.push((0x80 | (cp & 63)) as u8);
  }
}
// UTF-16LE as UTF-8, whose decode drops a leading BOM as UTF-8's; a lone surrogate or an odd last
// byte is U+FFFD, or null when fatal.
function __utf16leToUtf8(bytes: Ref<u8[]>, fatal: boolean): u8[] | null {
  let out: u8[] = [];
  const n = bytes.length;
  let i: usize = 0;
  while (i < n) {
    if (i + 1 >= n) {
      if (fatal) return null;
      __pushUtf8(out, 0xfffd);
      break;
    }
    const unit = (bytes[i] as i64) | ((bytes[i + 1] as i64) << 8);
    i += 2;
    if (unit >= 0xd800 && unit <= 0xdbff && i + 1 < n) {
      const next = (bytes[i] as i64) | ((bytes[i + 1] as i64) << 8);
      if (next >= 0xdc00 && next <= 0xdfff) {
        __pushUtf8(out, 0x10000 + ((unit - 0xd800) << 10) + (next - 0xdc00));
        i += 2;
        continue;
      }
    }
    if (unit >= 0xd800 && unit <= 0xdfff) {
      if (fatal) return null;
      __pushUtf8(out, 0xfffd);
    } else __pushUtf8(out, unit);
  }
  return out;
}
// What windows-1252 gives bytes 0x80 to 0x9F; every other byte is the code point of its value.
const __WINDOWS_1252: i64[] = [
  0x20ac, 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021, 0x2c6, 0x2030,
  0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f, 0x90, 0x2018, 0x2019, 0x201c, 0x201d,
  0x2022, 0x2013, 0x2014, 0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e,
  0x178,
];
function __windows1252ToUtf8(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (const b of bytes)
    __pushUtf8(
      out,
      b >= 0x80 && b <= 0x9f ? __WINDOWS_1252[(b - 0x80) as usize] : (b as i64),
    );
  return out;
}
// How many bytes at the end of UTF-16LE a stream holds for its next chunk: an odd byte, and a high
// surrogate whose low half hasn't come.
function __utf16leHeld(bytes: Ref<u8[]>): usize {
  const odd: usize = bytes.length % 2;
  const n = bytes.length - odd;
  if (n >= 2 && bytes[n - 1] >= 0xd8 && bytes[n - 1] <= 0xdb) return odd + 2;
  return odd;
}
class TextDecoder {
  #encoding: string;
  #ignoreBOM: boolean;
  // A Lock, since decode changes it while the decoder is lent read-only, as a const one is.
  #stream: Lock<__DecodeState>;
  constructor(
    label?: __DecoderLabel,
    options?: { fatal?: false; ignoreBOM?: boolean },
  ) {
    this.#encoding = __encodingOf(label);
    this.#ignoreBOM = options === null ? false : (options.ignoreBOM ?? false);
    const start: __DecodeState = { held: [], streaming: false, started: false };
    this.#stream = new Lock(start);
  }
  get encoding(): string {
    return this.#encoding;
  }
  get fatal(): boolean {
    return false;
  }
  get ignoreBOM(): boolean {
    return this.#ignoreBOM;
  }
  decode(input: Ref<u8[]>, options?: { stream?: boolean }): string {
    return (
      this.__decodeIn(
        input,
        options === null ? false : (options.stream ?? false),
        false,
      ) ?? ""
    );
  }
  // The text of the held bytes and the input, or null when fatal and they aren't UTF-8.
  __decodeIn(input: Ref<u8[]>, stream: boolean, fatal: boolean): string | null {
    const prior = this.#stream.update((s): __DecodeState => {
      const was: __DecodeState = s.streaming
        ? { held: s.held.clone(), streaming: true, started: s.started }
        : { held: [], streaming: false, started: false };
      s.held = [];
      s.streaming = stream;
      return was;
    });
    const utf8 = this.#encoding === "utf-8";
    if (
      utf8 &&
      !stream &&
      prior.held.length === 0 &&
      !prior.started &&
      !this.#ignoreBOM &&
      !fatal
    )
      return utf8Decode(input);
    let bytes = prior.held.clone();
    for (const b of input) bytes.push(b);
    const held = !stream
      ? 0
      : utf8
        ? __utf8Held(bytes)
        : this.#encoding === "utf-16le"
          ? __utf16leHeld(bytes)
          : 0;
    let rest: u8[] = [];
    for (let i = bytes.length - held; i < bytes.length; i++)
      rest.push(bytes[i]);
    for (let i: usize = 0; i < held; i++) bytes.pop();
    const started = prior.started || bytes.length > 0;
    this.#stream.update((s) => {
      for (const b of rest) s.held.push(b);
      s.started = started;
    });
    if (!utf8) {
      // Only UTF-16 has a BOM to drop; windows-1252 reads every byte as a character.
      const bom16 =
        this.#encoding === "utf-16le" &&
        bytes.length >= 2 &&
        bytes[0] === 0xff &&
        bytes[1] === 0xfe;
      const utf =
        this.#encoding === "utf-16le"
          ? __utf16leToUtf8(bytes, fatal)
          : __windows1252ToUtf8(bytes);
      if (utf === null) return null;
      const other = this.__utf8(utf);
      return bom16 && (this.#ignoreBOM || prior.started)
        ? "\uFEFF" + other
        : other;
    }
    const bom =
      bytes.length >= 3 &&
      bytes[0] === 0xef &&
      bytes[1] === 0xbb &&
      bytes[2] === 0xbf;
    const text = this.__utf8(bytes);
    // Only input that isn't UTF-8 changes on its way back to bytes.
    if (fatal) {
      const back = new TextEncoder().encode(text);
      const skip: usize = bom ? 3 : 0;
      let same = back.length + skip === bytes.length;
      for (let i: usize = 0; same && i < back.length; i++)
        same = back[i] === bytes[i + skip];
      if (!same) return null;
    }
    return bom && (this.#ignoreBOM || prior.started) ? "\uFEFF" + text : text;
  }

  // The intrinsic reads its bytes through a reference, as decode's own input arrives.
  __utf8(bytes: Ref<u8[]>): string {
    return utf8Decode(bytes);
  }
}
// What the loader makes 'new TextDecoder(label, { fatal: true })', whose decode throws rather than
// give U+FFFD.
class __FatalTextDecoder {
  #inner: TextDecoder;
  constructor(
    label?: __DecoderLabel,
    options?: { fatal: true; ignoreBOM?: boolean },
  ) {
    this.#inner = new TextDecoder(label ?? "utf-8", {
      ignoreBOM: options === null ? false : (options.ignoreBOM ?? false),
    });
  }
  get encoding(): string {
    return this.#inner.encoding;
  }
  get fatal(): boolean {
    return true;
  }
  get ignoreBOM(): boolean {
    return this.#inner.ignoreBOM;
  }
  decode(
    input: Ref<u8[]>,
    options?: { stream?: boolean },
  ): string throws TypeError {
    const text = this.#inner.__decodeIn(
      input,
      options === null ? false : (options.stream ?? false),
      true,
    );
    if (text === null)
      throw new TypeError(
        `The encoded data was not valid for encoding ${this.#inner.encoding}`,
      );
    return text;
  }
}
