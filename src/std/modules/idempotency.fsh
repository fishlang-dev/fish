import { createHash } from "crypto";
import { defineScript, RedisClient, RedisScript } from "std:redis";

// What a shared idempotency store does while its server cannot be reached: "allow" lets requests
// run without persistence, "deny" refuses them.
export type IdempotencyErrorPolicy = "allow" | "deny";

// A response as stored: a Response holds locks, so it can't be kept and cloned as it is.
export type StoredIdempotencyResponse = {
  status: i64;
  statusText: string;
  headers: Headers;
  cookies: CookieMap;
  body: u8[];
};

// What claim found: "run" for a new key, now held until finish or release; "busy" while the first
// request runs; "mismatch" for the key on a different request; "done" with the stored response.
export type IdempotencyClaim = { state: string; response: Response | null };

// Where idempotency keys and their responses live between requests. Any class implementing these
// methods can be passed as IdempotencyOptions.store (as Dyn<IdempotencyKeyStore>), beside
// MemoryIdempotencyStore and RedisIdempotencyStore. Methods return an Error value on failure when
// the store refuses requests on outage.
export interface IdempotencyKeyStore {
  claim(
    key: string,
    fingerprint: string,
    now: i64,
    ttlMs: i64,
  ): Promise<IdempotencyClaim | Error>;
  finish(
    key: string,
    response: StoredIdempotencyResponse,
    now: i64,
    ttlMs: i64,
    claimed: i64,
  ): Promise<null | Error>;
  release(key: string, claimed: i64): Promise<null | Error>;
  releaseOnDrop(key: string, claimed: i64): void;
}

// How long a stored response is replayed, in milliseconds; whether a duplicate arriving while the
// first is still running waits for its response rather than getting 409; how long a waiting
// duplicate polls before returning 409 (30 seconds by default); the scope a key belongs to, such
// as the caller's account, so two clients sending the same key never see each other's responses;
// and where keys are stored, in process memory by default. With no scope every client shares one
// key space.
export type IdempotencyOptions = {
  ttlMs?: i64;
  wait?: boolean;
  waitTimeoutMs?: i64;
  scope?: (req: Ref<Request>) => string;
  store?: Dyn<IdempotencyKeyStore>;
};

// A key's request fingerprint, and its response once the first request has one.
type IdempotencyEntry = {
  fingerprint: string;
  at: i64;
  response: StoredIdempotencyResponse | null;
};
type IdempotencyEntries = {
  entries: Map<string, IdempotencyEntry>;
  sweepAt: usize;
};

function snapshotResponse(response: Ref<Response>): StoredIdempotencyResponse {
  return {
    status: response.status,
    statusText: response.statusText.clone(),
    headers: response.headers.clone(),
    cookies: response.cookies.clone(),
    body: response.__bytes().clone(),
  };
}

function rebuildResponse(stored: Ref<StoredIdempotencyResponse>): Response {
  let res = new Response(stored.body.clone(), {
    status: stored.status,
    statusText: stored.statusText.clone(),
    headers: stored.headers.clone(),
  });
  res.cookies = stored.cookies.clone();
  return res;
}

function claimInMemory(
  s: Mut<IdempotencyEntries>,
  key: string,
  fingerprint: string,
  now: i64,
  ttlMs: i64,
): IdempotencyClaim {
  const ttl = ttlMs < 1 ? 1 : ttlMs;
  if (s.entries.size >= s.sweepAt) {
    let stale: string[] = [];
    for (const [k, e] of s.entries) {
      if (now - e.at >= ttl) stale.push(k.clone());
    }
    for (const k of stale) s.entries.delete(k);
    s.sweepAt = s.entries.size * 2 < 1024 ? 1024 : s.entries.size * 2;
  }
  const had = s.entries.get(key);
  if (had === undefined || now - had.at >= ttl) {
    s.entries.set(key, { fingerprint, at: now, response: null });
    return { state: "run", response: null };
  }
  if (had.fingerprint !== fingerprint)
    return { state: "mismatch", response: null };
  const stored = had.response;
  if (stored === null) return { state: "busy", response: null };
  return { state: "done", response: rebuildResponse(stored) };
}

// Responses per key, held in process memory. An entry older than ttlMs is the same as none, so
// those are dropped whenever the table has doubled since the last sweep.
export class IdempotencyStore {
  private state: Lock<IdempotencyEntries> = new Lock<IdempotencyEntries>({
    entries: new Map<string, IdempotencyEntry>(),
    sweepAt: 1024,
  });
  readonly ttlMs: i64;
  constructor(ttlMs: i64) {
    this.ttlMs = ttlMs < 1 ? 1 : ttlMs;
  }

  claim(key: string, fingerprint: string, now: i64): IdempotencyClaim {
    const ttl = this.ttlMs;
    return this.state.update((s): IdempotencyClaim =>
      claimInMemory(s, key, fingerprint, now, ttl),
    );
  }

  // Stores the response a claimed key's request gave, which mustn't be streamed, replayed until ttlMs
  // after now. Given the time of the claim, does nothing once a later claim has taken the key.
  finish(key: string, response: Ref<Response>, now: i64, claimed?: i64): void {
    const copy = snapshotResponse(response);
    this.state.update((s) => {
      const had = s.entries.get(key);
      if (had !== undefined && had.at === (claimed ?? had.at))
        s.entries.set(key, {
          fingerprint: had.fingerprint.clone(),
          at: now,
          response: copy,
        });
    });
  }

  // Forgets a claimed key, so its next request runs again. Given the time of the claim, does nothing
  // once a later claim has taken the key.
  release(key: string, claimed?: i64): void {
    this.state.update((s) => {
      const had = s.entries.get(key);
      if (had !== undefined && had.at === (claimed ?? had.at))
        s.entries.delete(key);
    });
  }
}

// In-process IdempotencyKeyStore, used by idempotency() when no store is given.
export class MemoryIdempotencyStore {
  private state: Lock<IdempotencyEntries> = new Lock<IdempotencyEntries>({
    entries: new Map<string, IdempotencyEntry>(),
    sweepAt: 1024,
  });

  async claim(
    this: Ref<this>,
    key: string,
    fingerprint: string,
    now: i64,
    ttlMs: i64,
  ): Promise<IdempotencyClaim | Error> {
    return this.state.update((s): IdempotencyClaim =>
      claimInMemory(s, key, fingerprint, now, ttlMs),
    );
  }

  async finish(
    this: Ref<this>,
    key: string,
    response: StoredIdempotencyResponse,
    now: i64,
    _ttlMs: i64,
    claimed: i64,
  ): Promise<null | Error> {
    this.state.update((s) => {
      const had = s.entries.get(key);
      if (had !== undefined && had.at === claimed)
        s.entries.set(key, {
          fingerprint: had.fingerprint.clone(),
          at: now,
          response,
        });
    });
    return null;
  }

  private releaseSync(this: Ref<this>, key: string, claimed: i64): void {
    this.state.update((s) => {
      const had = s.entries.get(key);
      if (had !== undefined && had.at === claimed) s.entries.delete(key);
    });
  }

  async release(
    this: Ref<this>,
    key: string,
    claimed: i64,
  ): Promise<null | Error> {
    this.releaseSync(key, claimed);
    return null;
  }

  releaseOnDrop(this: Ref<this>, key: string, claimed: i64): void {
    this.releaseSync(key, claimed);
  }
}

type SerializedIdempotencyResponse = {
  status: i64;
  statusText: string;
  headers: string[];
  cookies: string[];
  body: string;
};

function encodeStoredResponse(stored: Ref<StoredIdempotencyResponse>): string {
  let headers: string[] = [];
  for (const [k, v] of stored.headers) {
    headers.push(k);
    headers.push(v);
  }
  let cookies: string[] = [];
  for (const [k, v] of stored.cookies) {
    cookies.push(k);
    cookies.push(v);
  }
  const payload: SerializedIdempotencyResponse = {
    status: stored.status,
    statusText: stored.statusText.clone(),
    headers,
    cookies,
    body: stored.body.toBase64(),
  };
  return JSON.stringify(payload);
}

function decodeStoredResponse(text: Ref<string>): Response | null {
  let parsed: SerializedIdempotencyResponse;
  try {
    parsed = JSON.parse<SerializedIdempotencyResponse>(text);
  } catch (_e) {
    return null;
  }
  let body: u8[];
  try {
    body = u8.fromBase64(parsed.body);
  } catch (_e) {
    return null;
  }
  let headers = new Headers();
  for (let i: usize = 0; i + 1 < parsed.headers.length; i += 2) {
    headers.append(parsed.headers[i].clone(), parsed.headers[i + 1].clone());
  }
  let res = new Response(body, {
    status: parsed.status,
    statusText: parsed.statusText,
    headers,
  });
  for (let i: usize = 0; i + 1 < parsed.cookies.length; i += 2) {
    res.cookies.set(parsed.cookies[i].clone(), parsed.cookies[i + 1].clone());
  }
  return res;
}

// Options for RedisIdempotencyStore. onError is required so the caller explicitly decides whether
// unreachable Redis lets requests run ("allow") or refuses them ("deny").
export type RedisIdempotencyStoreOptions = {
  onError: IdempotencyErrorPolicy;
  prefix?: string;
};

// Atomic server-side claim. KEYS[1] is the entry key; ARGV[1..3] are fingerprint, claimed token,
// and ttlMs. Returns {"run"}, {"busy"}, {"mismatch"}, or {"done", responseJson}.
const IDEMPOTENCY_CLAIM_LUA =
  "local key = KEYS[1]\n" +
  "local fp = ARGV[1]\n" +
  "local claimed = ARGV[2]\n" +
  "local ttlMs = tonumber(ARGV[3])\n" +
  "if ttlMs < 1 then ttlMs = 1 end\n" +
  "local vals = redis.call('HMGET', key, 'state', 'fp', 'res')\n" +
  "local st = vals[1]\n" +
  "if st == false or st == nil then\n" +
  "  redis.call('HSET', key, 'state', 'pending', 'fp', fp, 'claimed', claimed)\n" +
  "  redis.call('PEXPIRE', key, ttlMs)\n" +
  "  return {'run'}\n" +
  "end\n" +
  "local existingFp = vals[2]\n" +
  "if existingFp ~= fp then\n" +
  "  return {'mismatch'}\n" +
  "end\n" +
  "if st == 'pending' then\n" +
  "  return {'busy'}\n" +
  "end\n" +
  "return {'done', vals[3] or ''}";

// Atomic server-side finish. Updates the entry only if the stored claimed token still matches.
const IDEMPOTENCY_FINISH_LUA =
  "local key = KEYS[1]\n" +
  "local claimed = ARGV[1]\n" +
  "local res = ARGV[2]\n" +
  "local ttlMs = tonumber(ARGV[3])\n" +
  "if ttlMs < 1 then ttlMs = 1 end\n" +
  "local cur = redis.call('HGET', key, 'claimed')\n" +
  "if cur == claimed then\n" +
  "  redis.call('HSET', key, 'state', 'done', 'res', res)\n" +
  "  redis.call('PEXPIRE', key, ttlMs)\n" +
  "  return 1\n" +
  "end\n" +
  "return 0";

// Atomic server-side release. Deletes the entry only if the stored claimed token still matches.
const IDEMPOTENCY_RELEASE_LUA =
  "local key = KEYS[1]\n" +
  "local claimed = ARGV[1]\n" +
  "local cur = redis.call('HGET', key, 'claimed')\n" +
  "if cur == claimed then\n" +
  "  return redis.call('DEL', key)\n" +
  "end\n" +
  "return 0";

type PendingRelease = { key: string; claimed: i64 };
type PendingReleaseQueue = {
  lock: Lock<PendingRelease[]>;
  stopped: Atomic<i64>;
};

// Idempotency keys and responses shared across service instances in Redis under prefix + key
// ("idem:" by default). Claim, finish, and release each execute as one atomic Lua script via
// EVALSHA (with NOSCRIPT fallback to EVAL).
export class RedisIdempotencyStore {
  readonly client: RedisClient;
  readonly prefix: string;
  readonly onError: IdempotencyErrorPolicy;
  private claimScript: RedisScript;
  private finishScript: RedisScript;
  private releaseScript: RedisScript;
  private pendingReleases: shared<PendingReleaseQueue>;
  private releaseNotify: Notify;
  private releaserStarted: Atomic<i64> = new Atomic(0);

  constructor(client: RedisClient, options: RedisIdempotencyStoreOptions) {
    this.client = client;
    this.onError = options.onError;
    this.prefix = options.prefix ?? "idem:";
    this.claimScript = defineScript(IDEMPOTENCY_CLAIM_LUA);
    this.finishScript = defineScript(IDEMPOTENCY_FINISH_LUA);
    this.releaseScript = defineScript(IDEMPOTENCY_RELEASE_LUA);
    this.pendingReleases = shared<PendingReleaseQueue>({
      lock: new Lock<PendingRelease[]>([]),
      stopped: new Atomic(0),
    });
    this.releaseNotify = new Notify();
  }

  // Stops the background release worker after draining any queued releases.
  close(this: Ref<this>): void {
    this.pendingReleases.stopped.store(1);
    this.releaseNotify.notifyOne();
  }

  private async drainPendingReleases(this: Ref<this>): Promise<void> {
    const items = this.pendingReleases.lock.update((q): PendingRelease[] => {
      if (q.length === 0) return [];
      const out = q.slice(0);
      q.splice(0);
      return out;
    });
    for (const item of items) {
      try {
        await this.releaseScript.run(
          this.client,
          [this.prefix + item.key],
          [String(item.claimed)],
        );
      } catch (_e) {
        // Best-effort cleanup for dropped/panicked handlers; key also expires via PEXPIRE.
      }
    }
  }

  private handleClaimError(
    this: Ref<this>,
    message: string,
  ): IdempotencyClaim | Error {
    if (this.onError === "allow") return { state: "run", response: null };
    return new Error(message);
  }

  private handleWriteError(this: Ref<this>, message: string): null | Error {
    if (this.onError === "allow") return null;
    return new Error(message);
  }

  async claim(
    this: Ref<this>,
    key: string,
    fingerprint: string,
    now: i64,
    ttlMs: i64,
  ): Promise<IdempotencyClaim | Error> {
    if (
      this.pendingReleases.stopped.load() === 0 &&
      this.releaserStarted.compareExchange(0, 1) === 0
    ) {
      const client = this.client.clone();
      const prefix = this.prefix.clone();
      const source = this.releaseScript.source.clone();
      const sha = this.releaseScript.sha.clone();
      const notify = this.releaseNotify.clone();
      const pending = this.pendingReleases.clone();
      spawn(async () => {
        while (true) {
          if (pending.stopped.load() === 0) await notify.notified();
          const batch = pending.lock.update((q): PendingRelease[] => {
            if (q.length === 0) return [];
            const out = q.slice(0);
            q.splice(0);
            return out;
          });
          let failed: PendingRelease[] = [];
          for (const item of batch) {
            try {
              await client.evalScriptWithSha(
                source.clone(),
                sha.clone(),
                [prefix + item.key],
                [String(item.claimed)],
              );
            } catch (_e) {
              failed.push(item.clone());
            }
          }
          if (failed.length > 0) {
            pending.lock.update((q) => {
              for (const item of failed) q.push(item.clone());
            });
          }
          if (pending.stopped.load() !== 0) break;
        }
      });
    }
    await this.drainPendingReleases();
    const safeTtl = ttlMs < 1 ? 1 : ttlMs;
    try {
      const reply = await this.claimScript.run(
        this.client,
        [this.prefix + key],
        [fingerprint, String(now), String(safeTtl)],
      );
      if (!Array.isArray(reply) || reply.length === 0) {
        return this.handleClaimError(
          "unexpected Redis reply for idempotency claim",
        );
      }
      const first = reply[0].clone();
      if (typeof first !== "string") {
        return this.handleClaimError(
          "unexpected Redis state for idempotency claim",
        );
      }
      if (first === "run" || first === "busy" || first === "mismatch") {
        return { state: first, response: null };
      }
      if (first === "done" && reply.length >= 2) {
        const raw = reply[1].clone();
        if (typeof raw === "string") {
          const decoded = decodeStoredResponse(raw);
          if (decoded !== null) return { state: "done", response: decoded };
        }
        return this.handleClaimError(
          "stored idempotency response in Redis could not be decoded",
        );
      }
      return this.handleClaimError(
        "unexpected Redis reply state for idempotency claim",
      );
    } catch (e) {
      return this.handleClaimError(e.message);
    }
  }

  async finish(
    this: Ref<this>,
    key: string,
    response: StoredIdempotencyResponse,
    _now: i64,
    ttlMs: i64,
    claimed: i64,
  ): Promise<null | Error> {
    const safeTtl = ttlMs < 1 ? 1 : ttlMs;
    const encoded = encodeStoredResponse(response);
    try {
      await this.finishScript.run(
        this.client,
        [this.prefix + key],
        [String(claimed), encoded, String(safeTtl)],
      );
      return null;
    } catch (e) {
      return this.handleWriteError(e.message);
    }
  }

  async release(
    this: Ref<this>,
    key: string,
    claimed: i64,
  ): Promise<null | Error> {
    try {
      await this.releaseScript.run(
        this.client,
        [this.prefix + key],
        [String(claimed)],
      );
      return null;
    } catch (e) {
      return this.handleWriteError(e.message);
    }
  }

  releaseOnDrop(this: Ref<this>, key: string, claimed: i64): void {
    this.pendingReleases.lock.update((q) => {
      q.push({ key, claimed });
    });
    this.releaseNotify.notifyOne();
  }
}

type IdempotencyState = {
  store: Dyn<IdempotencyKeyStore>;
  ttlMs: i64;
};

// Forgets a claimed key when its request ends with no response stored: a handler that panics or is
// dropped frees its key.
class IdempotencyHold {
  private state: shared<IdempotencyState>;
  private key: string;
  private claimed: i64;
  stored: boolean = false;
  constructor(state: shared<IdempotencyState>, key: string, claimed: i64) {
    this.state = state;
    this.key = key;
    this.claimed = claimed;
  }
  [Symbol.dispose](): void {
    if (!this.stored)
      this.state.store.releaseOnDrop(this.key.clone(), this.claimed);
  }
}

// A Router middleware running each POST or PATCH that carries an Idempotency-Key once, as the IETF
// httpapi Idempotency-Key draft and Stripe do: the first response is stored and replayed, marked
// Idempotent-Replayed: true, to every later request with that key until ttlMs (a day by default)
// has passed. A duplicate while the first still runs gets 409, or with wait its response once
// there is one; the key on another method, path or body gets 422; an empty key, or one over 255
// characters, gets 400. A 5xx or a streamed response isn't stored, and a handler that panics or is
// dropped frees its key, so a retry runs again. When a store returns an Error (for instance
// RedisIdempotencyStore with onError: "deny" while Redis cannot be reached), the middleware
// refuses the request with 503 Service Unavailable.
// ponytail: a waiting duplicate polls every 10 ms; wake it from finish if many wait at once.
export function idempotency(
  options: IdempotencyOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  let store: Dyn<IdempotencyKeyStore> = new MemoryIdempotencyStore();
  if (options.store !== undefined) store = options.store;
  const ttlMs = options.ttlMs ?? 86400000;
  const state = shared<IdempotencyState>({
    store,
    ttlMs: ttlMs < 1 ? 1 : ttlMs,
  });
  const wait = options.wait ?? false;
  const waitTimeoutMs = options.waitTimeoutMs ?? 30000;
  const scope = options.scope;
  return async (req, next) => {
    const given = req.headers.get("idempotency-key");
    if (given === null || (req.method !== "POST" && req.method !== "PATCH"))
      return await next(req);
    if (given.length === 0 || given.length > 255)
      return new Response(
        "Bad Request: Idempotency-Key must be 1 to 255 characters",
        { status: 400 },
      );
    const key = (scope !== null ? scope(req) : req.remoteAddr) + "\n" + given;
    const copy = req.clone();
    const body = await copy.bytes();
    const fingerprint = createHash("sha256")
      .update(req.method + " " + req.url + "\n")
      .update(body)
      .digest("hex");
    let claimed = Date.now();
    const waitStart = claimed;
    let claim = await state.store.claim(
      key.clone(),
      fingerprint.clone(),
      claimed,
      state.ttlMs,
    );
    while (
      wait &&
      !(claim instanceof Error) &&
      claim.state === "busy" &&
      Date.now() - waitStart < waitTimeoutMs
    ) {
      await sleep(10);
      claimed = Date.now();
      claim = await state.store.claim(
        key.clone(),
        fingerprint.clone(),
        claimed,
        state.ttlMs,
      );
    }
    if (claim instanceof Error) {
      return new Response("Service Unavailable", { status: 503 });
    }
    if (claim.state === "busy")
      return new Response(
        "Conflict: a request with this Idempotency-Key is still being processed",
        { status: 409 },
      );
    if (claim.state === "mismatch")
      return new Response(
        "Unprocessable Content: this Idempotency-Key was used with a different request",
        { status: 422 },
      );
    const stored = claim.response;
    if (stored !== null) {
      let replay = stored;
      replay.headers.set("idempotent-replayed", "true");
      return replay;
    }
    using hold = new IdempotencyHold(state.clone(), key.clone(), claimed);
    const res = await next(req);
    if (res.status < 500 && !res.__streamed()) {
      const snap = snapshotResponse(res);
      const fin = await state.store.finish(
        key.clone(),
        snap,
        Date.now(),
        state.ttlMs,
        claimed,
      );
      hold.stored = true;
      if (fin instanceof Error) {
        return new Response("Service Unavailable", { status: 503 });
      }
    } else {
      hold.stored = true;
      await state.store.release(key.clone(), claimed);
    }
    return res;
  };
}
