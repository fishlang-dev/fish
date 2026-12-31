// Multi-server reverse proxy handler (`proxyTo`) with round-robin and least-busy load balancing,
// unhealthy backend tracking (connection-refusal cooldown and health-check probes), all-unhealthy
// fallback, and safe-method retry when no request body is lost.

export type ProxyStrategy = "round-robin" | "least-busy";

export type ProxyHealthCheck = {
  // Path probed on each backend with HTTP GET (defaults to "/healthz").
  path?: string;
  // Minimum interval in milliseconds between health probes per backend (defaults to 5000).
  intervalMs?: i64;
  // Timeout in milliseconds for each health probe (defaults to 1000).
  timeoutMs?: i64;
  // Custom health probe function; when set, overrides the HTTP GET probe.
  check?: (url: string) => Promise<boolean> throws Error;
};

export type ProxyOptions = {
  // Load-balancing strategy across multiple targets: "round-robin" (default) or "least-busy".
  strategy?: ProxyStrategy;
  // Cooldown in milliseconds before a failed backend is tried again (defaults to 5000, or
  // healthCheck.intervalMs when healthCheck is configured without an explicit cooldownMs).
  cooldownMs?: i64;
  // Health check probe configuration: a path string (e.g. "/healthz") or a ProxyHealthCheck object.
  healthCheck?: string | ProxyHealthCheck;
  // Maximum retries on other backends for safe methods when a backend fails before answering.
  // Defaults to up to (targets.length - 1) retries.
  maxRetries?: i64;
};

type ProxyBackend = {
  url: string;
  inFlight: Atomic<i64>;
  unhealthyUntil: Atomic<i64>;
  healthFailed: Atomic<i64>;
  lastProbeAt: Atomic<i64>;
  probing: Atomic<i64>;
};

type ProxyHealthConfig = {
  enabled: boolean;
  path: string;
  intervalMs: i64;
  timeoutMs: i64;
  customCheck: boolean;
  check: (url: string) => Promise<boolean> throws Error;
};

type ProxyPool = {
  backends: ProxyBackend[];
  strategy: ProxyStrategy;
  cooldownMs: i64;
  maxRetries: i64;
  cursor: Atomic<i64>;
  health: ProxyHealthConfig;
};

// Hop-by-hop headers (RFC 9110) and framing headers that fetch manages itself.
function proxyDroppedHeader(name: string): boolean {
  return [
    "connection",
    "keep-alive",
    "proxy-connection",
    "proxy-authenticate",
    "proxy-authentication-info",
    "proxy-authorization",
    "transfer-encoding",
    "upgrade",
    "te",
    "trailer",
    "host",
    "content-length",
    "content-encoding",
  ].includes(name);
}

function proxyFilterHeaders(given: Ref<Headers>): Headers {
  let listed: string[] = [];
  const conn = given.get("connection");
  if (conn !== null) {
    for (const part of conn.split(",")) {
      const name = part.trim().toLowerCase();
      if (name.length > 0 && !listed.includes(name)) listed.push(name);
    }
  }
  let out = new Headers();
  for (const [rawName, value] of given.entries()) {
    const name = rawName.toLowerCase();
    if (!proxyDroppedHeader(name) && !listed.includes(name)) {
      out.append(name, value);
    }
  }
  return out;
}

function proxyExtractTarget(url: string): string {
  const scheme = url.indexOf("://");
  const at = url.indexOf("/", scheme < 0 ? 0 : scheme + 3);
  return at < 0 ? "/" : url.slice(at);
}

function proxyNormalizeBase(url: string): string {
  return url.endsWith("/") ? url.slice(0, -1) : url;
}

// RFC 9110 safe methods that have no side effects and can be retried on another backend.
function proxySafeMethod(method: string): boolean {
  const upper = method.toUpperCase();
  return (
    upper === "GET" ||
    upper === "HEAD" ||
    upper === "OPTIONS" ||
    upper === "TRACE"
  );
}

async function proxyDefaultHealthCheck(
  _url: string,
): Promise<boolean> throws Error {
  return true;
}

async function proxyRunCustomCheck(
  fn: (url: string) => Promise<boolean> throws Error,
  url: string,
): Promise<boolean> {
  try {
    return await fn(url);
  } catch (_e) {
    return false;
  }
}

async function proxyRunHttpProbe(
  probeUrl: string,
  signal: AbortSignal,
): Promise<boolean> {
  try {
    const res = await fetch(probeUrl, {
      method: "GET",
      redirect: "manual",
      signal,
    });
    const ok = res.status >= 200 && res.status < 300;
    await res.bytes();
    return ok;
  } catch (_e) {
    return false;
  }
}

async function proxyProbeBackend(
  baseUrl: string,
  health: Ref<ProxyHealthConfig>,
): Promise<boolean> {
  const timeoutMs = health.timeoutMs > 0 ? health.timeoutMs : 1000;
  if (health.customCheck) {
    const raced = await Promise.race([
      proxyRunCustomCheck(health.check.clone(), baseUrl.clone()),
      sleep(timeoutMs),
    ]);
    return raced !== null && raced!;
  }
  const path = health.path.startsWith("/") ? health.path : "/" + health.path;
  const probeUrl = baseUrl + path;
  const ctrl = new AbortController();
  const raced = await Promise.race([
    proxyRunHttpProbe(probeUrl, ctrl.signal.clone()),
    sleep(timeoutMs),
  ]);
  if (raced === null) {
    ctrl.abort();
    return false;
  }
  return raced!;
}

async function proxyProbeOne(
  pool: shared<ProxyPool>,
  index: usize,
): Promise<void> {
  try {
    const ok = await proxyProbeBackend(
      pool.backends[index].url.clone(),
      pool.health,
    );
    const doneAt = Date.now();
    pool.backends[index].lastProbeAt.store(doneAt);
    if (ok) {
      pool.backends[index].healthFailed.store(0);
      pool.backends[index].unhealthyUntil.store(0);
    } else {
      pool.backends[index].healthFailed.store(1);
      pool.backends[index].unhealthyUntil.store(doneAt + pool.cooldownMs);
    }
  } finally {
    pool.backends[index].probing.store(0);
  }
}

async function proxyRefreshHealth(pool: shared<ProxyPool>): Promise<void> {
  if (!pool.health.enabled) return;
  const now = Date.now();
  const intervalMs = pool.health.intervalMs;
  let probes: Promise<void>[] = [];
  for (let i: usize = 0; i < pool.backends.length; i++) {
    const last = pool.backends[i].lastProbeAt.load();
    const due = last === 0 || now - last >= intervalMs;
    if (due && pool.backends[i].probing.compareExchange(0, 1) === 0) {
      probes.push(proxyProbeOne(pool.clone(), i));
    }
  }
  if (probes.length > 0) {
    await Promise.all(probes);
  }
}

function proxyIsAvailable(
  pool: shared<ProxyPool>,
  index: usize,
  now: i64,
): boolean {
  const until = pool.backends[index].unhealthyUntil.load();
  if (until === 0) return true;
  if (now < until) return false;
  // When health checks are enabled, a backend stays out of rotation until a probe clears it.
  if (pool.health.enabled && pool.backends[index].healthFailed.load() !== 0) {
    return false;
  }
  return true;
}

function proxyPickBackend(
  pool: shared<ProxyPool>,
  tried: Ref<boolean[]>,
  now: i64,
): i64 {
  const n = pool.backends.length;
  if (n === 0) return -1;
  const start = (pool.cursor.add(1) as usize) % n;

  if (pool.strategy === "least-busy") {
    let best: i64 = -1;
    let bestLoad: i64 = 0;
    for (let offset: usize = 0; offset < n; offset++) {
      const idx = (start + offset) % n;
      if (tried[idx]) continue;
      if (!proxyIsAvailable(pool.clone(), idx, now)) continue;
      const load = pool.backends[idx].inFlight.load();
      if (best < 0 || load < bestLoad) {
        best = idx as i64;
        bestLoad = load;
      }
    }
    if (best >= 0) return best;
  } else {
    for (let offset: usize = 0; offset < n; offset++) {
      const idx = (start + offset) % n;
      if (tried[idx]) continue;
      if (proxyIsAvailable(pool.clone(), idx, now)) return idx as i64;
    }
  }

  // Fallback when every untried backend is currently marked unhealthy: pick the one whose
  // cooldown expires earliest (breaking ties by strategy order) rather than hanging.
  let fallback: i64 = -1;
  let earliestUntil: i64 = 0;
  for (let offset: usize = 0; offset < n; offset++) {
    const idx = (start + offset) % n;
    if (tried[idx]) continue;
    const until = pool.backends[idx].unhealthyUntil.load();
    if (fallback < 0 || until < earliestUntil) {
      fallback = idx as i64;
      earliestUntil = until;
    }
  }
  return fallback;
}

function proxyBuildRequestHeaders(req: Ref<Request>): Headers {
  let headers = proxyFilterHeaders(req.headers);
  const host = req.headers.get("host");
  if (host !== null) headers.set("x-forwarded-host", host);
  if (req.remoteAddr !== "")
    headers.append("x-forwarded-for", req.remoteAddr.clone());
  headers.set(
    "x-forwarded-proto",
    req.url.startsWith("https:") ? "https" : "http",
  );
  return headers;
}

async function proxyForwardSingle(
  base: string,
  req: Request,
): Promise<Response> {
  const headers = proxyBuildRequestHeaders(req);
  const method = req.method.clone();
  const upperMethod = method.toUpperCase();
  let body: u8[] | null = null;
  if (upperMethod !== "GET" && upperMethod !== "HEAD" && !req.bodyUsed) {
    body = await req.bytes();
  }
  try {
    const url = proxyNormalizeBase(base) + proxyExtractTarget(req.url);
    let init: RequestInit = { method, headers, redirect: "manual" };
    if (body !== null) init.body = body!;
    const res = await fetch(url, init);
    const kept = proxyFilterHeaders(res.headers);
    const status = res.status;
    const bytes = await res.bytes();
    return new Response(bytes.length === 0 ? null : bytes, {
      status,
      headers: kept,
    });
  } catch (e) {
    return new Response("Bad Gateway: " + e.message + "\n", { status: 502 });
  }
}

async function proxyForwardPool(
  pool: shared<ProxyPool>,
  req: Request,
): Promise<Response> {
  const n = pool.backends.length;
  if (n === 0) {
    return new Response("Bad Gateway: no upstream targets configured\n", {
      status: 502,
    });
  }

  const headers = proxyBuildRequestHeaders(req);
  const targetPath = proxyExtractTarget(req.url);
  const method = req.method.clone();
  const upperMethod = method.toUpperCase();
  const bodyAlreadyUsed = req.bodyUsed;

  // For safe methods without a body, retries never lose data. If a body stream is present
  // on a non-GET/HEAD request, streaming it to an upstream consumes it and cannot be replayed
  // without losing data, so retries are disabled.
  let bodyStream: ReadableStream<u8[]> | null = null;
  let bodyBytes: u8[] | null = null;
  let hasBody = false;
  if (upperMethod !== "GET" && upperMethod !== "HEAD" && !bodyAlreadyUsed) {
    if (proxySafeMethod(upperMethod)) {
      bodyStream = req.body;
      hasBody = bodyStream !== null;
    } else {
      bodyBytes = await req.bytes();
      hasBody = bodyBytes.length > 0;
    }
  }

  const canRetry =
    proxySafeMethod(upperMethod) && !bodyAlreadyUsed && !hasBody;

  if (pool.health.enabled) {
    await proxyRefreshHealth(pool.clone());
  }

  let maxAttempts: i64 = 1;
  if (canRetry && n > 1) {
    const allowedRetries =
      pool.maxRetries < (n as i64) - 1 ? pool.maxRetries : (n as i64) - 1;
    maxAttempts = 1 + (allowedRetries > 0 ? allowedRetries : 0);
  }

  let tried: boolean[] = [];
  for (let i: usize = 0; i < n; i++) tried.push(false);
  let lastError = "no healthy upstream";

  for (let attempt: i64 = 0; attempt < maxAttempts; attempt++) {
    const picked = proxyPickBackend(pool.clone(), tried, Date.now());
    if (picked < 0) break;
    const idx = picked as usize;
    tried[idx] = true;

    pool.backends[idx].inFlight.add(1);
    try {
      const url = pool.backends[idx].url.clone() + targetPath.clone();
      let init: RequestInit = {
        method: method.clone(),
        headers: headers.clone(),
        redirect: "manual",
      };
      if (bodyStream !== null) {
        init.body = bodyStream!;
        bodyStream = null;
      } else if (bodyBytes !== null) {
        init.body = bodyBytes!.clone();
      }
      const res = await fetch(url, init);
      const kept = proxyFilterHeaders(res.headers);
      const status = res.status;
      const resBytes = await res.bytes();
      if (!pool.health.enabled) {
        pool.backends[idx].healthFailed.store(0);
        pool.backends[idx].unhealthyUntil.store(0);
      }
      return new Response(resBytes.length === 0 ? null : resBytes, {
        status,
        headers: kept,
      });
    } catch (e) {
      const failAt = Date.now();
      pool.backends[idx].healthFailed.store(1);
      pool.backends[idx].unhealthyUntil.store(failAt + pool.cooldownMs);
      pool.backends[idx].lastProbeAt.store(failAt);
      lastError = e.message;
    } finally {
      pool.backends[idx].inFlight.sub(1);
    }
  }

  return new Response("Bad Gateway: " + lastError + "\n", { status: 502 });
}

// A handler forwarding each request to the service at `target` (or across a pool of services when
// given a list of addresses), preserving path, query, method, headers and body, adding
// X-Forwarded-For, -Host and -Proto, and returning its answer, redirects included; 502 when no
// service can be reached. With multiple addresses, requests are distributed round-robin (default)
// or to the least-busy backend, refusing or unhealthy backends are skipped until they recover, and
// failed requests are retried on another backend only when the method is safe and no body is lost.
export function proxyTo(
  target: string | string[],
  options?: ProxyOptions,
): ServeHandler {
  if (typeof target === "string") {
    const url = target.clone();
    return async (req: Request) => {
      const res = await proxyForwardSingle(url.clone(), req);
      return res;
    };
  }

  const strategy: ProxyStrategy = options?.strategy ?? "round-robin";
  let healthEnabled = false;
  let healthPath = "/healthz";
  let healthIntervalMs: i64 = 5000;
  let healthTimeoutMs: i64 = 1000;
  let healthCustomCheck = false;
  let healthCheckFn: (url: string) => Promise<boolean> throws Error =
    proxyDefaultHealthCheck;

  if (options !== undefined && options!.healthCheck !== undefined) {
    healthEnabled = true;
    const hc = options!.healthCheck!;
    if (typeof hc === "string") {
      healthPath = hc.clone();
    } else {
      if (hc.path !== undefined) healthPath = hc.path!.clone();
      if (hc.intervalMs !== undefined) healthIntervalMs = hc.intervalMs!;
      if (hc.timeoutMs !== undefined) healthTimeoutMs = hc.timeoutMs!;
      if (hc.check !== undefined) {
        healthCustomCheck = true;
        healthCheckFn = hc.check!.clone();
      }
    }
  }

  const defaultCooldown: i64 = healthEnabled ? healthIntervalMs : 5000;
  const cooldownMs: i64 = options?.cooldownMs ?? defaultCooldown;
  const maxRetries: i64 =
    options?.maxRetries ??
    (target.length > 0 ? (target.length as i64) - 1 : 0);

  let backends: ProxyBackend[] = [];
  for (const addr of target) {
    backends.push({
      url: proxyNormalizeBase(addr),
      inFlight: new Atomic<i64>(0),
      unhealthyUntil: new Atomic<i64>(0),
      healthFailed: new Atomic<i64>(0),
      lastProbeAt: new Atomic<i64>(0),
      probing: new Atomic<i64>(0),
    });
  }

  const pool = shared<ProxyPool>({
    backends,
    strategy,
    cooldownMs,
    maxRetries,
    cursor: new Atomic<i64>(0),
    health: {
      enabled: healthEnabled,
      path: healthPath,
      intervalMs: healthIntervalMs,
      timeoutMs: healthTimeoutMs,
      customCheck: healthCustomCheck,
      check: healthCheckFn,
    },
  });

  return async (req: Request) => {
    const res = await proxyForwardPool(pool.clone(), req);
    return res;
  };
}
