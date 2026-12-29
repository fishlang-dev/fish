import { createHash } from "crypto";

// How long a stored response is replayed, in milliseconds; whether a duplicate arriving while the
// first is still running waits for its response rather than getting 409; and the scope a key
// belongs to, such as the caller's account, so two clients sending the same key never see each
// other's responses. With no scope every client shares one key space.
export type IdempotencyOptions = {
  ttlMs?: i64;
  wait?: boolean;
  scope?: (req: Ref<Request>) => string;
};

// A response as stored: a Response holds locks, so it can't be kept and cloned as it is.
type StoredResponse = {
  status: i64;
  statusText: string;
  headers: Headers;
  cookies: CookieMap;
  body: u8[];
};
// A key's request fingerprint, and its response once the first request has one.
type IdempotencyEntry = {
  fingerprint: string;
  at: i64;
  response: StoredResponse | null;
};
type IdempotencyEntries = {
  entries: Map<string, IdempotencyEntry>;
  sweepAt: usize;
};

// What claim found: "run" for a new key, now held until finish or release; "busy" while the first
// request runs; "mismatch" for the key on a different request; "done" with the stored response.
export type IdempotencyClaim = { state: string; response: Response | null };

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
    return this.state.update((s): IdempotencyClaim => {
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
      let res = new Response(stored.body.clone(), {
        status: stored.status,
        statusText: stored.statusText.clone(),
        headers: stored.headers.clone(),
      });
      res.cookies = stored.cookies.clone();
      return { state: "done", response: res };
    });
  }

  // Stores the response a claimed key's request gave, which mustn't be streamed, replayed until ttlMs
  // after now. Given the time of the claim, does nothing once a later claim has taken the key.
  finish(key: string, response: Ref<Response>, now: i64, claimed?: i64): void {
    const copy: StoredResponse = {
      status: response.status,
      statusText: response.statusText.clone(),
      headers: response.headers.clone(),
      cookies: response.cookies.clone(),
      body: response.__bytes().clone(),
    };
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

// Forgets a claimed key when its request ends with no response stored: a 5xx or a streamed one, or a
// handler that panicked or was dropped.
class IdempotencyHold {
  private state: shared<{ store: IdempotencyStore }>;
  private key: string;
  private claimed: i64;
  stored: boolean = false;
  constructor(
    state: shared<{ store: IdempotencyStore }>,
    key: string,
    claimed: i64,
  ) {
    this.state = state;
    this.key = key;
    this.claimed = claimed;
  }
  [Symbol.dispose](): void {
    if (!this.stored) this.state.store.release(this.key.clone(), this.claimed);
  }
}

// A Router middleware running each POST or PATCH that carries an Idempotency-Key once, as the IETF
// httpapi Idempotency-Key draft and Stripe do: the first response is stored and replayed, marked
// Idempotent-Replayed: true, to every later request with that key until ttlMs (a day by default)
// has passed. A duplicate while the first still runs gets 409, or with wait its response once
// there is one; the key on another method, path or body gets 422; an empty key, or one over 255
// characters, gets 400. A 5xx or a streamed response isn't stored, and a handler that panics or is
// dropped frees its key, so a retry runs again.
// ponytail: a waiting duplicate polls every 10 ms; wake it from finish if many wait at once.
export function idempotency(
  options: IdempotencyOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const state = shared({
    store: new IdempotencyStore(options.ttlMs ?? 86400000),
  });
  const wait = options.wait ?? false;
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
    let claim = state.store.claim(key, fingerprint, claimed);
    while (wait && claim.state === "busy") {
      await sleep(10);
      claimed = Date.now();
      claim = state.store.claim(key, fingerprint, claimed);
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
      state.store.finish(key, res, Date.now(), claimed);
      hold.stored = true;
    }
    return res;
  };
}
