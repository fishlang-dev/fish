import { defineScript, RedisClient, RedisScript } from "std:redis";

// What a shared rate-limit store does while its server cannot be reached: "allow" lets requests
// through, "deny" refuses them.
export type RateLimitErrorPolicy = "allow" | "deny";

// Where rate-limit buckets live between requests. Any class implementing take() can be passed as
// RateLimitOptions.store (as Dyn<RateLimitStore>), beside MemoryRateLimitStore and
// RedisRateLimitStore. Returns 0 when allowed, whole seconds to wait (>= 1) when limited, or an
// Error when the store failed and the policy refuses the request.
export interface RateLimitStore {
  take(key: string, limit: i64, windowMs: i64, now: i64): Promise<i64 | Error>;
}

// How many requests a key may make at once and the milliseconds over which a spent allowance
// refills, evenly; which bucket a request draws from, the client's address by default; and where
// buckets are stored, in process memory by default.
export type RateLimitOptions = {
  limit?: i64;
  windowMs?: i64;
  key?: (req: Ref<Request>) => string;
  store?: Dyn<RateLimitStore>;
};

// A bucket's level is counted in limit-per-ms units, so refilling and spending stay in integers: a
// full bucket holds limit * windowMs and a request spends windowMs.
type RateBucket = { level: i64; at: i64 };
type RateBuckets = { buckets: Map<string, RateBucket>; sweepAt: usize };

function refillLevel(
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

function takeFromBuckets(
  s: Mut<RateBuckets>,
  key: string,
  limit: i64,
  windowMs: i64,
  now: i64,
): i64 {
  const safeLimit = limit < 1 ? 1 : limit;
  const safeWindowMs = windowMs < 1 ? 1 : windowMs;
  const full = safeLimit * safeWindowMs;
  if (s.buckets.size >= s.sweepAt) {
    let idle: string[] = [];
    for (const [k, b] of s.buckets) {
      if (refillLevel(b, now, safeLimit, safeWindowMs) === full)
        idle.push(k.clone());
    }
    for (const k of idle) s.buckets.delete(k);
    s.sweepAt = s.buckets.size * 2 < 1024 ? 1024 : s.buckets.size * 2;
  }
  const had = s.buckets.get(key);
  const level =
    had === undefined ? full : refillLevel(had, now, safeLimit, safeWindowMs);
  if (level >= safeWindowMs) {
    s.buckets.set(key, { level: level - safeWindowMs, at: now });
    return 0;
  }
  s.buckets.set(key, { level, at: now });
  const ms = (safeWindowMs - level + safeLimit - 1) / safeLimit;
  return (ms + 999) / 1000;
}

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
    return this.state.update((s): i64 =>
      takeFromBuckets(s, key, limit, windowMs, now),
    );
  }
}

// In-process RateLimitStore, used by rateLimit() when no store is given.
export class MemoryRateLimitStore {
  private state: Lock<RateBuckets> = new Lock<RateBuckets>({
    buckets: new Map<string, RateBucket>(),
    sweepAt: 1024,
  });

  async take(
    this: Ref<this>,
    key: string,
    limit: i64,
    windowMs: i64,
    now: i64,
  ): Promise<i64 | Error> {
    return this.state.update((s): i64 =>
      takeFromBuckets(s, key, limit, windowMs, now),
    );
  }
}

// Options for RedisRateLimitStore. onError is required so the caller explicitly decides whether
// unreachable Redis lets requests through ("allow") or refuses them ("deny").
export type RedisRateLimitStoreOptions = {
  onError: RateLimitErrorPolicy;
  prefix?: string;
};

// Atomic server-side token bucket check and spend. KEYS[1] is the bucket key; ARGV[1..3] are
// limit, windowMs, and now (ms). Clamps now to the stored timestamp so clock skew cannot move
// the bucket backward, and avoids writing to Redis when the request is rejected. Returns 0 when
// allowed or whole seconds (>= 1) to wait.
const RATE_LIMIT_LUA =
  "local key = KEYS[1]\n" +
  "local limit = tonumber(ARGV[1])\n" +
  "local windowMs = tonumber(ARGV[2])\n" +
  "local now = tonumber(ARGV[3])\n" +
  "if limit < 1 then limit = 1 end\n" +
  "if windowMs < 1 then windowMs = 1 end\n" +
  "local full = limit * windowMs\n" +
  "local vals = redis.call('HMGET', key, 'level', 'at')\n" +
  "local level = tonumber(vals[1])\n" +
  "local at = tonumber(vals[2])\n" +
  "if level == nil or at == nil then\n" +
  "  level = full\n" +
  "else\n" +
  "  if now < at then now = at end\n" +
  "  local elapsed = now - at\n" +
  "  if elapsed > windowMs then elapsed = windowMs end\n" +
  "  level = level + elapsed * limit\n" +
  "  if level > full then level = full end\n" +
  "end\n" +
  "if level >= windowMs then\n" +
  "  level = level - windowMs\n" +
  "  redis.call('HSET', key, 'level', tostring(level), 'at', tostring(now))\n" +
  "  redis.call('PEXPIRE', key, windowMs)\n" +
  "  return 0\n" +
  "end\n" +
  "local ms = math.floor((windowMs - level + limit - 1) / limit)\n" +
  "return math.floor((ms + 999) / 1000)";

// Rate-limit buckets shared across service instances in Redis under prefix + key ("rl:" by
// default). Each take() runs one atomic Lua script via EVALSHA (falling back to EVAL on
// NOSCRIPT) so concurrent instances enforce a single limit without races.
export class RedisRateLimitStore {
  readonly client: RedisClient;
  readonly prefix: string;
  readonly onError: RateLimitErrorPolicy;
  private script: RedisScript;

  constructor(client: RedisClient, options: RedisRateLimitStoreOptions) {
    this.client = client;
    this.onError = options.onError;
    this.prefix = options.prefix ?? "rl:";
    this.script = defineScript(RATE_LIMIT_LUA);
  }

  private handleError(this: Ref<this>, message: string): i64 | Error {
    if (this.onError === "allow") return 0;
    return new Error(message);
  }

  async take(
    this: Ref<this>,
    key: string,
    limit: i64,
    windowMs: i64,
    now: i64,
  ): Promise<i64 | Error> {
    const safeLimit = limit < 1 ? 1 : limit;
    const safeWindowMs = windowMs < 1 ? 1 : windowMs;
    try {
      const reply = await this.script.run(
        this.client,
        [this.prefix + key],
        [String(safeLimit), String(safeWindowMs), String(now)],
      );
      if (typeof reply === "number") return reply;
      if (typeof reply === "string") {
        const parsed = parseInt(reply);
        if (parsed !== null) return parsed;
      }
      return this.handleError("unexpected Redis reply for rate limit");
    } catch (e) {
      return this.handleError(e.message);
    }
  }
}

type RateLimitState = {
  store: Dyn<RateLimitStore>;
  limit: i64;
  windowMs: i64;
};

// A Router middleware answering 429 with Retry-After once a key has spent its allowance, without
// running the route, as express-rate-limit's rateLimit({ limit, windowMs, keyGenerator }) does.
// When a store returns an Error (for instance RedisRateLimitStore with onError: "deny" while
// Redis cannot be reached), the middleware refuses the request with 503 Service Unavailable.
export function rateLimit(
  options: RateLimitOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  let store: Dyn<RateLimitStore> = new MemoryRateLimitStore();
  if (options.store !== undefined) store = options.store;
  const limit = options.limit ?? 5;
  const windowMs = options.windowMs ?? 60000;
  const state = shared<RateLimitState>({
    store,
    limit: limit < 1 ? 1 : limit,
    windowMs: windowMs < 1 ? 1 : windowMs,
  });
  const key = options.key;
  return async (req, next) => {
    const k = key !== null ? key(req) : req.remoteAddr.clone();
    const wait = await state.store.take(
      k,
      state.limit,
      state.windowMs,
      Date.now(),
    );
    if (wait instanceof Error) {
      return new Response("Service Unavailable", { status: 503 });
    }
    if (wait === 0) return await next(req);
    let res = new Response("Too Many Requests", { status: 429 });
    res.headers.set("retry-after", wait.toString());
    return res;
  };
}
