// How many requests a key may make at once and the milliseconds over which a spent allowance
// refills, evenly; and which bucket a request draws from, the client's address by default.
export type RateLimitOptions = {
  limit?: i64;
  windowMs?: i64;
  key?: (req: Ref<Request>) => string;
};

// A bucket's level is counted in limit-per-ms units, so refilling and spending stay in integers: a
// full bucket holds limit * windowMs and a request spends windowMs.
type RateBucket = { level: i64; at: i64 };
type RateBuckets = { buckets: Map<string, RateBucket>; sweepAt: usize };

// Token buckets per key, held in process memory. A bucket left long enough to refill is the same
// as no bucket, so those are dropped whenever the table has doubled since the last sweep.
export class TokenBuckets {
  private state: Lock<RateBuckets> = new Lock<RateBuckets>({
    buckets: new Map<string, RateBucket>(),
    sweepAt: 1024,
  });
  readonly limit: i64;
  readonly windowMs: i64;
  constructor(limit: i64, windowMs: i64) {
    this.limit = limit < 1 ? 1 : limit;
    this.windowMs = windowMs < 1 ? 1 : windowMs;
  }

  // Spends one request of key's allowance at now, in milliseconds: 0 when it was there, or the
  // whole seconds until it will be, at least 1, when the bucket is empty.
  take(key: string, now: i64): i64 {
    const limit = this.limit;
    const windowMs = this.windowMs;
    const full = limit * windowMs;
    return this.state.update((s): i64 => {
      if (s.buckets.size >= s.sweepAt) {
        let idle: string[] = [];
        for (const [k, b] of s.buckets) {
          if (TokenBuckets.refilled(b, now, limit, windowMs) === full)
            idle.push(k.clone());
        }
        for (const k of idle) s.buckets.delete(k);
        s.sweepAt = s.buckets.size * 2 < 1024 ? 1024 : s.buckets.size * 2;
      }
      const had = s.buckets.get(key);
      const level =
        had === undefined
          ? full
          : TokenBuckets.refilled(had, now, limit, windowMs);
      if (level >= windowMs) {
        s.buckets.set(key, { level: level - windowMs, at: now });
        return 0;
      }
      s.buckets.set(key, { level, at: now });
      const ms = (windowMs - level + limit - 1) / limit;
      return (ms + 999) / 1000;
    });
  }

  private static refilled(
    b: Ref<RateBucket>,
    now: i64,
    limit: i64,
    windowMs: i64,
  ): i64 {
    // Past a whole window the bucket is full, which also keeps elapsed * limit from overflowing; a
    // clock that went back refills nothing.
    const elapsed =
      now - b.at < 0 ? 0 : now - b.at > windowMs ? windowMs : now - b.at;
    const level = b.level + elapsed * limit;
    return level > limit * windowMs ? limit * windowMs : level;
  }
}

// A Router middleware answering 429 with Retry-After once a key has spent its allowance, without
// running the route, as express-rate-limit's rateLimit({ limit, windowMs, keyGenerator }) does.
export function rateLimit(
  options: RateLimitOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const state = shared({
    buckets: new TokenBuckets(options.limit ?? 5, options.windowMs ?? 60000),
  });
  const key = options.key;
  return async (req, next) => {
    const k = key !== null ? key(req) : req.remoteAddr.clone();
    const wait = state.buckets.take(k, Date.now());
    if (wait === 0) return await next(req);
    let res = new Response("Too Many Requests", { status: 429 });
    res.headers.set("retry-after", wait.toString());
    return res;
  };
}
