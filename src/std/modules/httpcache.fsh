import { Cache } from "std:cache";

// How many milliseconds a response is fresh when its Cache-Control gives no max-age or s-maxage,
// and the most URLs kept, past which the least recently used goes; 0 means no limit.
export type ResponseCacheOptions = { ttl: i64; max?: i64 };

// One stored response for a URL: the request header values its Vary names, and until when, in
// milliseconds, it is fresh and then may be served stale while it is fetched again.
type CachedResponse = {
  vary: string[];
  values: string[];
  status: i64;
  statusText: string;
  headers: Headers;
  body: u8[];
  at: i64;
  fresh: i64;
  stale: i64;
};
type ResponseCacheState = {
  entries: Cache<string, CachedResponse[]>;
  flights: Lock<Map<string, Channel<boolean>>>;
};

// Ends a URL's fetch, finished or dropped: forgets it and wakes the requests waiting on it.
class ResponseFlight {
  private state: shared<ResponseCacheState>;
  private key: string;
  private done: Channel<boolean>;
  constructor(
    state: shared<ResponseCacheState>,
    key: string,
    done: Channel<boolean>,
  ) {
    this.state = state;
    this.key = key;
    this.done = done;
  }
  [Symbol.dispose](): void {
    const key = this.key.clone();
    this.state.flights.update((f) => {
      f.delete(key);
    });
    this.done.close();
  }
}

// Cache-Control's directives by lowercase name, a value's quotes dropped; "" for one with none.
function directives(header: string | null): Map<string, string> {
  let out = new Map<string, string>();
  if (header === null) return out;
  for (const part of header.split(",")) {
    const eq = part.indexOf("=");
    const name = (eq < 0 ? part : part.slice(0, eq)).trim().toLowerCase();
    if (name.length === 0) continue;
    let value = eq < 0 ? "" : part.slice(eq + 1).trim();
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2)
      value = value.slice(1, -1);
    out.set(name, value);
  }
  return out;
}

// A directive's whole seconds, or -1 when it is absent or not a number.
function seconds(cc: Ref<Map<string, string>>, name: string): i64 {
  const value = cc.get(name);
  if (value === undefined || !/^[0-9]{1,12}$/.test(value)) return -1;
  return parseInt(value) ?? -1;
}

// Vary's header names, lowercase.
function varyNames(header: string | null): string[] {
  let names: string[] = [];
  if (header === null) return names;
  for (const part of header.split(",")) {
    const name = part.trim().toLowerCase();
    if (name.length > 0) names.push(name);
  }
  return names;
}

function varyValues(req: Ref<Request>, names: Ref<string[]>): string[] {
  let values: string[] = [];
  for (const name of names) values.push(req.headers.get(name) ?? "");
  return values;
}

// Whether a response carries a CSP nonce in Content-Security-Policy or
// Content-Security-Policy-Report-Only. Such a response is single-request and must never be cached.
function hasCspNonce(res: Ref<Response>): boolean {
  const csp = res.headers.get("content-security-policy");
  if (csp !== null && csp.toLowerCase().includes("'nonce-")) return true;
  const ro = res.headers.get("content-security-policy-report-only");
  if (ro !== null && ro.toLowerCase().includes("'nonce-")) return true;
  return false;
}

// The response as stored, or null when a shared cache mustn't keep it: not a whole 2xx body, one
// setting a cookie, carrying a CSP nonce, marked private, no-store or no-cache, varying on * or on
// who is asking, or with no freshness and no stale window. A shared cache reads s-maxage before
// max-age.
function storable(
  req: Ref<Request>,
  res: Ref<Response>,
  ttl: i64,
  now: i64,
): CachedResponse | null {
  if (
    res.status < 200 ||
    res.status >= 300 ||
    res.status === 206 ||
    res.__streamed()
  )
    return null;
  if (
    res.headers.get("set-cookie") !== null ||
    res.cookies.toSetCookieHeaders().length > 0
  )
    return null;
  if (req.__cspNonce() !== null || hasCspNonce(res)) return null;
  const cc = directives(res.headers.get("cache-control"));
  if (cc.has("private") || cc.has("no-store") || cc.has("no-cache"))
    return null;
  const vary = varyNames(res.headers.get("vary"));
  for (const name of vary)
    if (name === "*" || name === "cookie" || name === "authorization")
      return null;
  const shared = seconds(cc, "s-maxage");
  const own = seconds(cc, "max-age");
  const fresh = shared >= 0 ? shared * 1000 : own >= 0 ? own * 1000 : ttl;
  const window = seconds(cc, "stale-while-revalidate");
  const stale = window > 0 ? window * 1000 : 0;
  if (fresh <= 0 && stale <= 0) return null;
  const values = varyValues(req, vary);
  return {
    vary,
    values,
    status: res.status,
    statusText: res.statusText.clone(),
    headers: res.headers.clone(),
    body: res.__bytes().clone(),
    at: now,
    fresh: now + fresh,
    stale: now + fresh + stale,
  };
}

// Keeps a response for its URL in place of the one stored for the same Vary values.
function keep(
  state: Ref<shared<ResponseCacheState>>,
  key: string,
  stored: CachedResponse,
  now: i64,
): void {
  // ponytail: read then write, so two stores of one URL at once may lose one variant; it is only fetched again.
  let variants: CachedResponse[] = [];
  const had = state.entries.get(key.clone());
  if (had !== undefined) {
    for (const v of had) {
      if (
        v.stale > now &&
        (v.vary.join("\n") !== stored.vary.join("\n") ||
          v.values.join("\n") !== stored.values.join("\n"))
      )
        variants.push(v.clone());
    }
  }
  let until = stored.stale;
  for (const v of variants) if (v.stale > until) until = v.stale;
  variants.push(stored);
  state.entries.set(key, variants, { ttl: until - now });
}

// The stored response for the request's Vary values that may still be served, if any.
function lookup(
  state: Ref<shared<ResponseCacheState>>,
  key: string,
  req: Ref<Request>,
  now: i64,
): CachedResponse | undefined {
  // ponytail: a hit clones every variant of its URL; keep them apart if a URL varies widely.
  const variants = state.entries.get(key);
  if (variants === undefined) return undefined;
  for (const v of variants) {
    if (
      v.stale > now &&
      varyValues(req, v.vary).join("\n") === v.values.join("\n")
    )
      return v.clone();
  }
  return undefined;
}

function replay(stored: CachedResponse, now: i64): Response {
  let headers = stored.headers;
  const age = (now - stored.at) / 1000;
  headers.set("age", (age < 0 ? 0 : age).toString());
  return new Response(stored.body, {
    status: stored.status,
    statusText: stored.statusText,
    headers,
  });
}

// Starts the URL's fetch, unless one is running: the flight to hold until it ends, or null.
function lead(
  state: Ref<shared<ResponseCacheState>>,
  key: string,
): ResponseFlight | null {
  const owner = state.clone();
  const k = key.clone();
  return state.flights.update((f): ResponseFlight | null => {
    if (f.has(key.clone())) return null;
    const done = new Channel<boolean>(1);
    f.set(key, done.clone());
    return new ResponseFlight(owner, k, done);
  });
}

// The channel closing when the URL's running fetch ends, or null when none runs.
function running(
  state: Ref<shared<ResponseCacheState>>,
  key: string,
): Channel<boolean> | null {
  return state.flights.update((f): Channel<boolean> | null => {
    const done = f.get(key);
    return done === undefined ? null : done.clone();
  });
}

// The route's response, kept for its URL when a shared cache may keep it.
async function fetchKeep(
  state: shared<ResponseCacheState>,
  req: Request,
  next: (req: Request) => Promise<Response>,
  ttl: i64,
): Promise<Response> {
  const copy = req.clone();
  const res = await next(req);
  const now = Date.now();
  const stored = storable(copy, res, ttl, now);
  if (stored !== null) keep(state, copy.url.clone(), stored, now);
  return res;
}

async function revalidate(
  state: shared<ResponseCacheState>,
  flight: ResponseFlight,
  req: Request,
  next: (req: Request) => Promise<Response>,
  ttl: i64,
): Promise<void> {
  using _flight = flight;
  await fetchKeep(state, req, next, ttl);
}

// A Router middleware keeping GET responses in process memory and answering later GET and HEAD
// requests for the same URL from them, with an Age header, as a shared HTTP cache does. A response
// is fresh for its Cache-Control's s-maxage or max-age, or ttl milliseconds without one; its
// stale-while-revalidate seconds after that it is still served while one request fetches it again
// in the background. Vary picks the stored response by the request's headers. Requests for a URL
// arriving while it is fetched wait for that response rather than run the route again. Requests
// with Authorization or Cache-Control: no-store pass straight through, no-cache or max-age=0 skips
// the stored response, and a response setting a cookie, marked private, no-store or no-cache, or
// varying on Cookie or Authorization is never kept, so nothing one user is sent reaches another.
export function cache(
  options: ResponseCacheOptions,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const state = shared<ResponseCacheState>({
    entries: new Cache<string, CachedResponse[]>({ max: options.max ?? 0 }),
    flights: new Lock<Map<string, Channel<boolean>>>(
      new Map<string, Channel<boolean>>(),
    ),
  });
  const ttl = options.ttl < 0 ? 0 : options.ttl;
  return async (req, next) => {
    const method = req.method.clone();
    if (
      (method !== "GET" && method !== "HEAD") ||
      req.headers.get("authorization") !== null ||
      req.__cspNonce() !== null
    )
      return await next(req);
    const asked = directives(req.headers.get("cache-control"));
    if (asked.has("no-store")) return await next(req);
    const key = req.url.clone();
    const reuse = !asked.has("no-cache") && seconds(asked, "max-age") !== 0;
    if (reuse) {
      const now = Date.now();
      const hit = lookup(state, key.clone(), req, now);
      if (hit !== undefined) {
        if (hit.fresh <= now) {
          const flight = lead(state, key.clone());
          if (flight !== null)
            spawn(revalidate(state.clone(), flight, req.clone(), next, ttl));
        }
        return replay(hit, now);
      }
      const done = running(state, key.clone());
      if (done !== null) {
        await done.receive();
        const later = Date.now();
        const shared = lookup(state, key.clone(), req, later);
        if (shared !== undefined) return replay(shared, later);
      }
    }
    if (method !== "GET") return await next(req);
    const flight = lead(state, key);
    if (flight === null) return await fetchKeep(state.clone(), req, next, ttl);
    using _flight = flight;
    return await fetchKeep(state.clone(), req, next, ttl);
  };
}
