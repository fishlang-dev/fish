// Node's node:perf_hooks: performance timing, PerformanceObserver, HDR histograms
// (createHistogram) and per-worker event-loop delay monitoring (monitorEventLoopDelay).
//
// Event-loop delay across Fish's multi-worker scheduler:
// Unlike Node.js (which runs a single libuv event loop on one thread), Fish's async runtime
// runs a pool of worker threads pulling tasks from per-worker queues and a shared queue,
// alongside dedicated timer and I/O reactor threads. When monitorEventLoopDelay() is enabled,
// each worker thread independently measures two scheduler delays for every task poll it runs:
//   1. Queue wait: monotonic nanoseconds elapsed between a task being scheduled and a worker
//      starting to poll it.
//   2. Poll duration: monotonic nanoseconds the worker spent inside a single poll before
//      yielding back to the scheduler.
// Each worker takes max(queue_wait, poll_duration) per poll, tracks the peak delay across its
// sampling window (bounded by the monitor's resolution in milliseconds), and publishes that
// nanosecond peak to a shared runtime ring buffer (flushing before parking so idle wait time
// is never counted as delay).
//
// Across workers, a monitor's IntervalHistogram aggregates the samples published by all active
// worker threads. That means:
//   - A stall or long synchronous computation on any worker shows up in `max` and upper
//     percentiles (e.g. p99), even while other workers remain responsive.
//   - Idle workers that are parked waiting for work emit no samples and do not dilute `mean`
//     or percentiles with zeros.
//   - Multiple monitors can be enabled concurrently with independent `reset()`, `enable()`,
//     and `disable()` lifecycles.

declare function fsh_rt_eld_enable(resolution_ns: i64): i64;
declare function fsh_rt_eld_disable(): void;
declare function fsh_rt_eld_seq(): i64;
declare function fsh_rt_eld_drain(
  cursor: MutPtr<i64>,
  out: MutPtr<i64>,
  cap: i64,
): i64;
declare function fsh_rt_eld_now_ns(): i64;

// Stateless handle backed by the same process-wide marks, measures and observers as the
// global `performance`.
const perfHooksPerformance = new Performance();
export {
  perfHooksPerformance as performance,
  Performance,
  PerformanceEntry,
  PerformanceMark,
  PerformanceMeasure,
  PerformanceObserver,
  PerformanceObserverEntryList,
};

const MAX_SAFE_INT: i64 = 9007199254740991;
const INT64_MAX: i64 = 9223372036854775807;
const ONE_HOUR_NS: i64 = 3600000000000;

export type CreateHistogramOptions = {
  lowest?: i64;
  highest?: i64;
  figures?: i64;
};

export type EventLoopMonitorOptions = {
  resolution?: i64;
};

function pow10(n: i64): i64 {
  let out: i64 = 1;
  for (let i: i64 = 0; i < n; i++) out *= 10;
  return out;
}

function zeroFilled(len: i64): i64[] {
  let out: i64[] = [];
  for (let i: i64 = 0; i < len; i++) out.push(0);
  return out;
}

type HistogramState = {
  lowestVal: i64;
  highestVal: i64;
  subBucketCount: i64;
  subBucketHalfCount: i64;
  bucketCount: i64;
  buckets: i64[][];
  totalCount: i64;
  exceedsCount: i64;
  minVal: i64;
  maxVal: i64;
  meanVal: f64;
  m2Val: f64;
  lastDeltaNs: i64;
};

function newHistogramState(
  lowest: i64,
  highest: i64,
  figures: i64,
): HistogramState {
  const largestSingle = 2 * pow10(figures);
  let sub: i64 = 2;
  while (sub < largestSingle) sub = sub << 1;
  const half = sub >> 1;
  let buckets: i64 = 1;
  let limit: i64 = sub;
  while (limit <= highest && limit <= INT64_MAX >> 1) {
    limit = limit << 1;
    buckets += 1;
  }
  let arr: i64[][] = [];
  for (let i: i64 = 0; i <= buckets; i++) arr.push([]);
  return {
    lowestVal: lowest,
    highestVal: highest,
    subBucketCount: sub,
    subBucketHalfCount: half,
    bucketCount: buckets,
    buckets: arr,
    totalCount: 0,
    exceedsCount: 0,
    minVal: INT64_MAX,
    maxVal: 0,
    meanVal: 0.0,
    m2Val: 0.0,
    lastDeltaNs: 0,
  };
}

function bucketLen(s: Ref<HistogramState>, b: i64): i64 {
  return b === 0 ? s.subBucketCount : s.subBucketHalfCount;
}

function bucketValue(s: Ref<HistogramState>, b: i64, idx: i64): i64 {
  if (b === 0) return idx;
  return (idx + s.subBucketHalfCount) << b;
}

function stateRecordBucket(s: Mut<HistogramState>, val: i64, count: i64): void {
  let b: i64 = 0;
  let idx: i64 = val;
  if (val >= s.subBucketCount) {
    let shifted = val;
    while (shifted >= s.subBucketCount) {
      shifted = shifted >> 1;
      b += 1;
    }
    idx = shifted - s.subBucketHalfCount;
  }
  if (b > s.bucketCount) b = s.bucketCount;
  const bi = b as usize;
  if (s.buckets[bi].length === 0) {
    s.buckets[bi] = zeroFilled(bucketLen(s, b));
  }
  s.buckets[bi][idx as usize] += count;
}

function stateRecord(s: Mut<HistogramState>, val: i64): void {
  if (val > s.highestVal) {
    s.exceedsCount += 1;
    return;
  }
  const clamped = val < s.lowestVal ? s.lowestVal : val;
  stateRecordBucket(s, clamped, 1);
  s.totalCount += 1;
  if (clamped < s.minVal) s.minVal = clamped;
  if (clamped > s.maxVal) s.maxVal = clamped;
  const x = clamped as f64;
  const delta = x - s.meanVal;
  s.meanVal += delta / (s.totalCount as f64);
  const delta2 = x - s.meanVal;
  s.m2Val += delta * delta2;
}

function stateReset(s: Mut<HistogramState>): void {
  for (let i: usize = 0; i < s.buckets.length; i++) {
    if (s.buckets[i].length > 0) s.buckets[i] = [];
  }
  s.totalCount = 0;
  s.exceedsCount = 0;
  s.minVal = INT64_MAX;
  s.maxVal = 0;
  s.meanVal = 0.0;
  s.m2Val = 0.0;
  s.lastDeltaNs = 0;
}

function statePercentile(s: Ref<HistogramState>, p: f64): i64 {
  if (s.totalCount === 0) return 0;
  let target = Math.ceil((p / 100.0) * (s.totalCount as f64)) as i64;
  if (target < 1) target = 1;
  if (target > s.totalCount) target = s.totalCount;
  let running: i64 = 0;
  for (let bi: usize = 0; bi < s.buckets.length; bi++) {
    const bucket: Ref<i64[]> = s.buckets[bi];
    if (bucket.length === 0) continue;
    for (let idx: usize = 0; idx < bucket.length; idx++) {
      const c = bucket[idx];
      if (c === 0) continue;
      running += c;
      if (running >= target) {
        let v = bucketValue(s, bi as i64, idx as i64);
        if (v < s.minVal) v = s.minVal;
        if (v > s.maxVal) v = s.maxVal;
        return v;
      }
    }
  }
  return s.maxVal;
}

function statePercentiles(s: Ref<HistogramState>): Map<f64, i64> {
  let out = new Map<f64, i64>();
  if (s.totalCount === 0) return out;
  out.set(0.0, s.minVal);
  let running: i64 = 0;
  const total = s.totalCount as f64;
  for (let bi: usize = 0; bi < s.buckets.length; bi++) {
    const bucket: Ref<i64[]> = s.buckets[bi];
    if (bucket.length === 0) continue;
    for (let idx: usize = 0; idx < bucket.length; idx++) {
      const c = bucket[idx];
      if (c === 0) continue;
      running += c;
      const pct = ((running as f64) / total) * 100.0;
      let v = bucketValue(s, bi as i64, idx as i64);
      if (v < s.minVal) v = s.minVal;
      if (v > s.maxVal) v = s.maxVal;
      out.set(pct, v);
    }
  }
  out.set(100.0, s.maxVal);
  return out;
}

type HistogramSnapshot = {
  cells: [i64, i64][];
  totalCount: i64;
  exceedsCount: i64;
  minVal: i64;
  maxVal: i64;
  meanVal: f64;
  m2Val: f64;
};

// High-dynamic-range (HDR) histogram with lazy per-bucket storage.
// Values in [0, subBucketCount - 1] are stored with exact unit resolution; larger values
// double their bucket width at each power of two, preserving at least `figures` significant
// decimal digits of precision across [lowest, highest].
export class RecordableHistogram {
  private state: Lock<HistogramState>;

  constructor(lowest: i64, highest: i64, figures: i64) {
    this.state = new Lock<HistogramState>(
      newHistogramState(lowest, highest, figures),
    );
  }

  record(val: i64): void throws RangeError {
    if (val < 1) {
      throw new RangeError(
        `The value of "val" is out of range. It must be >= 1. Received ${val}`,
      );
    }
    this.state.update((s) => {
      stateRecord(s, val);
    });
  }

  recordDelta(): i64 {
    const now = unsafe { fsh_rt_eld_now_ns() };
    return this.state.update((s): i64 => {
      const prev = s.lastDeltaNs;
      s.lastDeltaNs = now;
      if (prev === 0) return 0;
      const delta = now > prev ? now - prev : 1;
      stateRecord(s, delta);
      return delta;
    });
  }

  reset(): void {
    this.state.update((s) => {
      stateReset(s);
    });
  }

  get count(): i64 {
    return this.state.update((s): i64 => s.totalCount);
  }

  get exceeds(): i64 {
    return this.state.update((s): i64 => s.exceedsCount);
  }

  get min(): i64 {
    return this.state.update((s): i64 => s.minVal);
  }

  get max(): i64 {
    return this.state.update((s): i64 => s.maxVal);
  }

  get mean(): f64 {
    return this.state.update((s): f64 =>
      s.totalCount === 0 ? 0.0 / 0.0 : s.meanVal,
    );
  }

  get stddev(): f64 {
    return this.state.update((s): f64 => {
      if (s.totalCount === 0) return 0.0 / 0.0;
      const variance = s.m2Val / (s.totalCount as f64);
      return variance > 0.0 ? Math.sqrt(variance) : 0.0;
    });
  }

  percentile(p: f64): i64 throws RangeError {
    if (Number.isNaN(p) || p <= 0.0 || p > 100.0) {
      throw new RangeError(
        `The value of "percentile" is out of range. It must be > 0 and <= 100. Received ${p}`,
      );
    }
    return this.state.update((s): i64 => statePercentile(s, p));
  }

  get percentiles(): Map<f64, i64> {
    return this.state.update((s): Map<f64, i64> => statePercentiles(s));
  }

  private snapshot(): HistogramSnapshot {
    return this.state.update((s): HistogramSnapshot => {
      let cells: [i64, i64][] = [];
      for (let bi: usize = 0; bi < s.buckets.length; bi++) {
        const bucket: Ref<i64[]> = s.buckets[bi];
        if (bucket.length === 0) continue;
        for (let idx: usize = 0; idx < bucket.length; idx++) {
          const c = bucket[idx];
          if (c > 0) cells.push([bucketValue(s, bi as i64, idx as i64), c]);
        }
      }
      return {
        cells,
        totalCount: s.totalCount,
        exceedsCount: s.exceedsCount,
        minVal: s.minVal,
        maxVal: s.maxVal,
        meanVal: s.meanVal,
        m2Val: s.m2Val,
      };
    });
  }

  add(other: Ref<RecordableHistogram>): f64 {
    const snap = other.snapshot();
    return this.state.update((s): f64 => {
      let discarded: i64 = 0;
      let addedCount: i64 = 0;
      let addedMean: f64 = 0.0;
      let addedM2: f64 = 0.0;
      const canCombineExact =
        snap.totalCount > 0 &&
        snap.minVal >= s.lowestVal &&
        snap.maxVal <= s.highestVal;

      for (const cell of snap.cells) {
        const v = cell[0];
        const c = cell[1];
        if (v > s.highestVal) {
          discarded += c;
          continue;
        }
        const clamped = v < s.lowestVal ? s.lowestVal : v;
        stateRecordBucket(s, clamped, c);
        if (!canCombineExact) {
          if (clamped < s.minVal) s.minVal = clamped;
          if (clamped > s.maxVal) s.maxVal = clamped;
          const cf = c as f64;
          const x = clamped as f64;
          const nextCount = addedCount + c;
          const delta = x - addedMean;
          addedMean += (delta * cf) / (nextCount as f64);
          addedM2 += delta * (x - addedMean) * cf;
          addedCount = nextCount;
        }
      }

      s.exceedsCount += snap.exceedsCount + discarded;

      if (canCombineExact) {
        if (snap.minVal < s.minVal) s.minVal = snap.minVal;
        if (snap.maxVal > s.maxVal) s.maxVal = snap.maxVal;
        const nA = s.totalCount as f64;
        const nB = snap.totalCount as f64;
        const nTotal = nA + nB;
        const delta = snap.meanVal - s.meanVal;
        s.meanVal = (s.meanVal * nA + snap.meanVal * nB) / nTotal;
        s.m2Val = s.m2Val + snap.m2Val + (delta * delta * nA * nB) / nTotal;
        s.totalCount += snap.totalCount;
      } else if (addedCount > 0) {
        const nA = s.totalCount as f64;
        const nB = addedCount as f64;
        const nTotal = nA + nB;
        const delta = addedMean - s.meanVal;
        s.meanVal = (s.meanVal * nA + addedMean * nB) / nTotal;
        s.m2Val = s.m2Val + addedM2 + (delta * delta * nA * nB) / nTotal;
        s.totalCount += addedCount;
      }

      return discarded as f64;
    });
  }
}

export function createHistogram(
  options?: CreateHistogramOptions,
): RecordableHistogram throws RangeError {
  const lowest = options?.lowest ?? 1;
  const highest = options?.highest ?? MAX_SAFE_INT;
  const figures = options?.figures ?? 3;
  if (lowest < 1) {
    throw new RangeError(
      `The value of "options.lowest" is out of range. It must be >= 1. Received ${lowest}`,
    );
  }
  if (lowest > 4611686018427387903 || highest < lowest * 2) {
    throw new RangeError(
      `The value of "options.highest" is out of range. It must be >= 2 * lowest. Received ${highest}`,
    );
  }
  if (figures < 1 || figures > 5) {
    throw new RangeError(
      `The value of "options.figures" is out of range. It must be >= 1 and <= 5. Received ${figures}`,
    );
  }
  return new RecordableHistogram(lowest, highest, figures);
}

type MonitorState = {
  hist: HistogramState;
  resolutionNs: i64;
  enabled: boolean;
  cursor: i64;
};

function monitorDrain(m: Mut<MonitorState>): void {
  if (!m.enabled) return;
  let cursorBox: i64[] = [m.cursor];
  let buf: i64[] = zeroFilled(256);
  for (;;) {
    const n = unsafe {
      fsh_rt_eld_drain(mutPtrOf(cursorBox[0]), mutPtrOf(buf[0]), 256)
    };
    if (n <= 0) break;
    for (let i: i64 = 0; i < n; i++) {
      const sample = buf[i as usize];
      stateRecord(m.hist, sample < 1 ? 1 : sample);
    }
    if (n < 256) break;
  }
  m.cursor = cursorBox[0];
}

// Histogram populated by Fish's per-worker runtime scheduler instrumentation.
// Delays are recorded in nanoseconds, matching Node.js's monitorEventLoopDelay().
export class IntervalHistogram {
  private state: Lock<MonitorState>;

  constructor(resolutionMs: i64) {
    this.state = new Lock<MonitorState>({
      hist: newHistogramState(1, ONE_HOUR_NS, 3),
      resolutionNs: resolutionMs * 1000000,
      enabled: false,
      cursor: 0,
    });
  }

  enable(): boolean {
    return this.state.update((m): boolean => {
      if (m.enabled) return false;
      m.cursor = unsafe { fsh_rt_eld_enable(m.resolutionNs) };
      m.enabled = true;
      return true;
    });
  }

  disable(): boolean {
    return this.state.update((m): boolean => {
      if (!m.enabled) return false;
      monitorDrain(m);
      m.enabled = false;
      unsafe {
        fsh_rt_eld_disable();
      }
      return true;
    });
  }

  reset(): void {
    this.state.update((m) => {
      stateReset(m.hist);
      if (m.enabled) {
        m.cursor = unsafe { fsh_rt_eld_seq() };
      }
    });
  }

  get count(): i64 {
    return this.state.update((m): i64 => {
      monitorDrain(m);
      return m.hist.totalCount;
    });
  }

  get exceeds(): i64 {
    return this.state.update((m): i64 => {
      monitorDrain(m);
      return m.hist.exceedsCount;
    });
  }

  get min(): i64 {
    return this.state.update((m): i64 => {
      monitorDrain(m);
      return m.hist.minVal;
    });
  }

  get max(): i64 {
    return this.state.update((m): i64 => {
      monitorDrain(m);
      return m.hist.maxVal;
    });
  }

  get mean(): f64 {
    return this.state.update((m): f64 => {
      monitorDrain(m);
      return m.hist.totalCount === 0 ? 0.0 / 0.0 : m.hist.meanVal;
    });
  }

  get stddev(): f64 {
    return this.state.update((m): f64 => {
      monitorDrain(m);
      if (m.hist.totalCount === 0) return 0.0 / 0.0;
      const variance = m.hist.m2Val / (m.hist.totalCount as f64);
      return variance > 0.0 ? Math.sqrt(variance) : 0.0;
    });
  }

  percentile(p: f64): i64 throws RangeError {
    if (Number.isNaN(p) || p <= 0.0 || p > 100.0) {
      throw new RangeError(
        `The value of "percentile" is out of range. It must be > 0 and <= 100. Received ${p}`,
      );
    }
    return this.state.update((m): i64 => {
      monitorDrain(m);
      return statePercentile(m.hist, p);
    });
  }

  get percentiles(): Map<f64, i64> {
    return this.state.update((m): Map<f64, i64> => {
      monitorDrain(m);
      return statePercentiles(m.hist);
    });
  }
}

export function monitorEventLoopDelay(
  options?: EventLoopMonitorOptions,
): IntervalHistogram throws RangeError {
  const resolution = options?.resolution ?? 10;
  if (resolution < 1 || resolution > 2147483647) {
    throw new RangeError(
      `The value of "options.resolution" is out of range. It must be >= 1 and <= 2147483647. Received ${resolution}`,
    );
  }
  return new IntervalHistogram(resolution);
}
