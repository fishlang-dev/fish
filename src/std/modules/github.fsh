import { signJwt } from "std:auth";

// A GitHub App client: RS256 App JWTs via signJwt, cached installation access tokens with
// single-flight deduplication and automatic renewal, typed JSON requests with rate-limit
// handling, and RFC 5988 Link-header pagination.

const __GH_DEFAULT_API_URL = "https://api.github.com";
const __GH_DEFAULT_USER_AGENT = "fish-std-github";
const __GH_DEFAULT_API_VERSION = "2022-11-28";
const __GH_DEFAULT_RENEW_MARGIN_MS: i64 = 60_000;
const __GH_DEFAULT_MAX_RATE_LIMIT_RETRIES: i64 = 2;
const __GH_DEFAULT_MAX_RETRY_DELAY_MS: i64 = 60_000;
const __GH_DEFAULT_MAX_PAGES: i64 = 1000;
const __GH_MAX_REDIRECTS: i64 = 5;

// Rate-limit headers parsed from a GitHub API response.
export type GitHubRateLimit = {
  limit: i64 | null;
  remaining: i64 | null;
  reset: i64 | null;
  used: i64 | null;
  retryAfter: i64 | null;
};

// A typed GitHub API response with parsed rate-limit metadata and optional Link rel="next" URL.
export type GitHubResponse<T> = {
  status: i64;
  headers: Headers;
  data: T;
  rateLimit: GitHubRateLimit;
  requestId: string | null;
  nextUrl: string | null;
};

// An error returned or raised by the GitHub App client.
// Never contains the private key, App JWT, or installation access token.
export class GitHubError extends Error {
  code: string;
  status: i64;
  documentationUrl: string | null;
  rateLimit: GitHubRateLimit | null;
  requestId: string | null;

  constructor(
    code: string,
    message: string,
    status: i64 = 0,
    documentationUrl: string | null = null,
    rateLimit: GitHubRateLimit | null = null,
    requestId: string | null = null,
  ) {
    super(message);
    this.name = "GitHubError";
    this.code = code;
    this.status = status;
    this.documentationUrl = documentationUrl;
    this.rateLimit = rateLimit;
    this.requestId = requestId;
  }
}

// Configuration for a GitHubApp instance.
export type GitHubAppOptions = {
  appId: string | i64;
  privateKeyPem: string;
  apiUrl?: string;
  userAgent?: string;
  apiVersion?: string;
  renewMarginMs?: i64;
  maxRateLimitRetries?: i64;
  maxRetryDelayMs?: i64;
};

// Options for fetching an installation access token.
export type GitHubTokenOptions = {
  forceRefresh?: boolean;
  signal?: AbortSignal;
};

// A cached or freshly minted GitHub App installation access token.
export type GitHubInstallationToken = {
  token: string;
  expiresAt: i64;
  expiresAtIso: string;
};

// Options for a typed GitHub API request.
export type GitHubRequestOptions<TBody = Json> = {
  body?: TBody;
  query?: Record<string, string>;
  headers?: Record<string, string>;
  signal?: AbortSignal;
  timeoutMs?: i64;
};

// Options for paginated GitHub API requests.
export type GitHubPaginateOptions = {
  query?: Record<string, string>;
  headers?: Record<string, string>;
  signal?: AbortSignal;
  timeoutMs?: i64;
  maxPages?: i64;
};

type __ghCachedToken = {
  token: string;
  expiresAt: i64;
  expiresAtIso: string;
};

type __ghFlightResult = {
  token: __ghCachedToken | null;
  errorCode: string | null;
  errorMessage: string | null;
  errorStatus: i64;
  errorDocUrl: string | null;
  errorRateLimit: GitHubRateLimit | null;
  errorRequestId: string | null;
};

type __ghInFlight = shared<{
  gen: i64;
  clearGen: i64;
  done: Channel<boolean>;
  result: Lock<__ghFlightResult[]>;
}>;

type __ghTokenCache = {
  gen: i64;
  clearGen: i64;
  entries: Map<string, __ghCachedToken>;
  inflight: Map<string, __ghInFlight>;
};

type __ghCacheStore = shared<{
  state: Lock<__ghTokenCache>;
}>;

type __ghRawResponse = {
  status: i64;
  headers: Headers;
  text: string;
  rateLimit: GitHubRateLimit;
  requestId: string | null;
  nextUrl: string | null;
};

type __ghErrorBody = {
  message?: string;
  documentation_url?: string;
};

type __ghTokenReply = {
  token?: string;
  expires_at?: string;
};

// Cleans up an in-flight installation token fetch when the leader exits or panics.
class __ghFlightGuard {
  #store: __ghCacheStore;
  #key: string;
  #gen: i64;
  #done: Channel<boolean>;

  constructor(
    store: __ghCacheStore,
    key: string,
    gen: i64,
    done: Channel<boolean>,
  ) {
    this.#store = store;
    this.#key = key;
    this.#gen = gen;
    this.#done = done;
  }

  [Symbol.dispose](this: Mut<this>): void {
    const key = this.#key.clone();
    const gen = this.#gen;
    this.#store.state.update((c) => {
      const running = c.inflight.get(key.clone());
      if (running !== undefined && running.gen === gen) {
        c.inflight.delete(key);
      }
    });
    this.#done.close();
  }
}

function __ghHasCrlfOrControl(s: Ref<string>): boolean {
  for (let i: i64 = 0; i < (s.length as i64); i++) {
    const code = s.charCodeAt(i as usize);
    if (code === 0 || code === 10 || code === 13) return true;
  }
  return false;
}

function __ghHasAnyControl(s: Ref<string>): boolean {
  for (let i: i64 = 0; i < (s.length as i64); i++) {
    const code = s.charCodeAt(i as usize);
    if (code <= 31 || code === 127) return true;
  }
  return false;
}

function __ghValidateHeaderPair(
  name: Ref<string>,
  value: Ref<string>,
): void throws GitHubError {
  if (name.length === 0)
    throw new GitHubError("invalid_request", "header name must not be empty");
  for (let i: i64 = 0; i < (name.length as i64); i++) {
    const code = name.charCodeAt(i as usize);
    if (code <= 32 || code === 127 || code === 58)
      throw new GitHubError(
        "invalid_request",
        "header name contains invalid characters",
      );
  }
  if (__ghHasCrlfOrControl(value))
    throw new GitHubError(
      "invalid_request",
      "header value must not contain CR, LF, or NUL",
    );
}

function __ghNormalizeId(
  id: string | i64,
  label: string,
): string throws GitHubError {
  if (typeof id === "string") {
    const trimmed = id.trim();
    if (trimmed.length === 0 || !/^[A-Za-z0-9_-]+$/.test(trimmed))
      throw new GitHubError(
        "config",
        label + " must be a non-empty identifier",
      );
    return trimmed;
  }
  if (id <= 0)
    throw new GitHubError("config", label + " must be a positive integer");
  return String(id);
}

function __ghNormalizeInstallationId(
  id: i64 | string,
): string throws GitHubError {
  if (typeof id === "string") {
    const trimmed = id.trim();
    if (trimmed.length === 0 || !/^[0-9]+$/.test(trimmed))
      throw new GitHubError(
        "invalid_request",
        "installationId must be a positive numeric ID",
      );
    return trimmed;
  }
  if (id <= 0)
    throw new GitHubError(
      "invalid_request",
      "installationId must be a positive integer",
    );
  return String(id);
}

function __ghParseApiUrl(raw: string): {
  origin: string;
  protocol: string;
  basePath: string;
  href: string;
} throws GitHubError {
  if (__ghHasAnyControl(raw))
    throw new GitHubError(
      "config",
      "apiUrl must not contain control characters",
    );
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch (_e) {
    throw new GitHubError("config", "apiUrl is not a valid URL");
  }
  const u = parsed;
  const proto = u.protocol.toLowerCase();
  if (proto !== "http:" && proto !== "https:")
    throw new GitHubError("config", "apiUrl must use http: or https:");
  let basePath = u.pathname;
  while (basePath.endsWith("/") && basePath.length > 1) {
    basePath = basePath.slice(0, (basePath.length as i64) - 1);
  }
  if (basePath === "/") basePath = "";
  const origin = u.origin;
  return {
    origin: origin.clone(),
    protocol: proto,
    basePath: basePath.clone(),
    href: origin + basePath,
  };
}

function __ghContainsTraversal(pathOnly: Ref<string>): boolean {
  const segments = pathOnly.split("/");
  for (const seg of segments) {
    const lower = seg.toLowerCase();
    if (
      lower === ".." ||
      lower === "%2e%2e" ||
      lower === ".%2e" ||
      lower === "%2e."
    )
      return true;
  }
  return false;
}

function __ghResolveUrl(
  apiOrigin: Ref<string>,
  apiProtocol: Ref<string>,
  apiBasePath: Ref<string>,
  apiHref: Ref<string>,
  pathOrUrl: Ref<string>,
  query: Ref<Record<string, string> | undefined>,
  allowSameOriginAbsolute: boolean,
): string throws GitHubError {
  if (pathOrUrl.length === 0)
    throw new GitHubError("invalid_request", "request path must not be empty");
  if (__ghHasAnyControl(pathOrUrl) || pathOrUrl.includes("\\"))
    throw new GitHubError(
      "invalid_request",
      "request path contains invalid characters",
    );

  let resolved: URL;
  if (pathOrUrl.startsWith("/")) {
    if (pathOrUrl.startsWith("//"))
      throw new GitHubError(
        "invalid_request",
        "protocol-relative request paths are not allowed",
      );
    const qAt = pathOrUrl.indexOf("?");
    const hAt = pathOrUrl.indexOf("#");
    let endAt: i64 = pathOrUrl.length as i64;
    if (qAt >= 0 && qAt < endAt) endAt = qAt;
    if (hAt >= 0 && hAt < endAt) endAt = hAt;
    const pathPart = pathOrUrl.slice(0, endAt);
    if (__ghContainsTraversal(pathPart))
      throw new GitHubError(
        "invalid_request",
        "request path must not contain path traversal segments",
      );
    try {
      resolved = new URL(apiOrigin + apiBasePath + pathOrUrl);
    } catch (_e) {
      throw new GitHubError(
        "invalid_request",
        "request path is not a valid URL",
      );
    }
  } else if (allowSameOriginAbsolute) {
    try {
      resolved = new URL(pathOrUrl.clone());
    } catch (_e) {
      throw new GitHubError("invalid_request", "request URL is not valid");
    }
  } else {
    throw new GitHubError(
      "invalid_request",
      "request path must start with '/'",
    );
  }

  let u = resolved;
  if (u.protocol.toLowerCase() !== apiProtocol || u.origin !== apiOrigin)
    throw new GitHubError(
      "invalid_request",
      "refusing request to cross-origin URL",
    );
  if (__ghContainsTraversal(u.pathname))
    throw new GitHubError(
      "invalid_request",
      "request URL must not contain path traversal segments",
    );
  if (query !== undefined) {
    for (const key of Object.keys(query!)) {
      u.searchParams.set(key, query![key]!);
    }
  }
  const _href = apiHref;
  return u.href;
}

function __ghParseIntHeader(val: string | null): i64 | null {
  if (val === null) return null;
  const trimmed = val.trim();
  if (!/^[0-9]{1,15}$/.test(trimmed)) return null;
  return parseInt(trimmed);
}

function __ghParseRetryAfter(val: string | null): i64 | null {
  if (val === null) return null;
  const trimmed = val.trim();
  if (/^[0-9]{1,10}$/.test(trimmed)) return parseInt(trimmed);
  const parsed = Date.parse(trimmed);
  if (parsed === undefined) return null;
  const diffSec = (parsed - Date.now() + 999) / 1000;
  return diffSec > 0 ? diffSec : 0;
}

function __ghParseRateLimit(headers: Ref<Headers>): GitHubRateLimit {
  return {
    limit: __ghParseIntHeader(headers.get("x-ratelimit-limit")),
    remaining: __ghParseIntHeader(headers.get("x-ratelimit-remaining")),
    reset: __ghParseIntHeader(headers.get("x-ratelimit-reset")),
    used: __ghParseIntHeader(headers.get("x-ratelimit-used")),
    retryAfter: __ghParseRetryAfter(headers.get("retry-after")),
  };
}

// Extracts the URL for rel="next" from an RFC 5988 Link header, or null if absent.
function __ghParseNextLink(header: string | null): string | null {
  if (header === null || header.length === 0) return null;
  const len = header.length as i64;
  let i: i64 = 0;
  while (i < len) {
    while (
      i < len &&
      (header.charCodeAt(i as usize) === 32 ||
        header.charCodeAt(i as usize) === 9 ||
        header.charCodeAt(i as usize) === 44)
    ) {
      i++;
    }
    if (i >= len) break;
    if (header.charCodeAt(i as usize) !== 60) {
      // Skip until next comma outside quotes
      while (i < len && header.charCodeAt(i as usize) !== 44) i++;
      continue;
    }
    const gt = header.indexOf(">", i + 1);
    if (gt < 0) break;
    const url = header.slice(i + 1, gt).trim();
    i = gt + 1;
    let isNext = false;
    while (i < len) {
      while (
        i < len &&
        (header.charCodeAt(i as usize) === 32 ||
          header.charCodeAt(i as usize) === 9)
      ) {
        i++;
      }
      if (i >= len || header.charCodeAt(i as usize) === 44) {
        if (i < len) i++;
        break;
      }
      if (header.charCodeAt(i as usize) !== 59) {
        while (i < len && header.charCodeAt(i as usize) !== 44) i++;
        if (i < len) i++;
        break;
      }
      i++; // skip ';'
      while (
        i < len &&
        (header.charCodeAt(i as usize) === 32 ||
          header.charCodeAt(i as usize) === 9)
      ) {
        i++;
      }
      const keyStart = i;
      while (
        i < len &&
        header.charCodeAt(i as usize) !== 61 &&
        header.charCodeAt(i as usize) !== 59 &&
        header.charCodeAt(i as usize) !== 44
      ) {
        i++;
      }
      const paramName = header.slice(keyStart, i).trim().toLowerCase();
      let paramVal = "";
      if (i < len && header.charCodeAt(i as usize) === 61) {
        i++; // skip '='
        while (
          i < len &&
          (header.charCodeAt(i as usize) === 32 ||
            header.charCodeAt(i as usize) === 9)
        ) {
          i++;
        }
        if (i < len && header.charCodeAt(i as usize) === 34) {
          i++; // skip opening '"'
          const valStart = i;
          while (i < len && header.charCodeAt(i as usize) !== 34) {
            if (header.charCodeAt(i as usize) === 92 && i + 1 < len) i += 2;
            else i++;
          }
          paramVal = header.slice(valStart, i);
          if (i < len && header.charCodeAt(i as usize) === 34) i++;
        } else {
          const valStart = i;
          while (
            i < len &&
            header.charCodeAt(i as usize) !== 59 &&
            header.charCodeAt(i as usize) !== 44
          ) {
            i++;
          }
          paramVal = header.slice(valStart, i).trim();
        }
      }
      if (paramName === "rel") {
        for (const relTok of paramVal.toLowerCase().split(" ")) {
          if (relTok === "next") isNext = true;
        }
      }
    }
    if (isNext && url.length > 0) return url;
  }
  return null;
}

function __ghScrubSecrets(msg: string, secrets: Ref<string[]>): string {
  let out = msg;
  for (const s of secrets) {
    if (s.length > 0 && out.includes(s)) {
      out = out.replaceAll(s, "[redacted]");
    }
  }
  return out;
}

function __ghParseErrorBody(
  text: Ref<string>,
  secrets: Ref<string[]>,
): { message: string | null; documentationUrl: string | null } {
  if (text.length === 0) return { message: null, documentationUrl: null };
  try {
    const parsed = JSON.parse<__ghErrorBody>(text.clone());
    const msg =
      parsed.message !== undefined && parsed.message!.length > 0
        ? __ghScrubSecrets(parsed.message!.clone(), secrets)
        : null;
    const doc =
      parsed.documentation_url !== undefined &&
      parsed.documentation_url!.length > 0
        ? __ghScrubSecrets(parsed.documentation_url!.clone(), secrets)
        : null;
    return { message: msg, documentationUrl: doc };
  } catch (_e) {
    return { message: null, documentationUrl: null };
  }
}

function __ghIsRateLimited(
  status: i64,
  rateLimit: Ref<GitHubRateLimit>,
  errMessage: string | null,
): boolean {
  if (status === 429) return true;
  if (status !== 403) return false;
  if (rateLimit.remaining !== null && rateLimit.remaining! === 0) return true;
  if (rateLimit.retryAfter !== null) return true;
  if (errMessage !== null) {
    const lower = errMessage!.toLowerCase();
    if (lower.includes("rate limit")) return true;
  }
  return false;
}

function __ghComputeRetryDelayMs(
  rateLimit: Ref<GitHubRateLimit>,
  attempt: i64,
): i64 {
  if (rateLimit.retryAfter !== null) {
    const ms = rateLimit.retryAfter! * 1000;
    return ms > 0 ? ms : 0;
  }
  if (rateLimit.reset !== null) {
    const diff = rateLimit.reset! * 1000 - Date.now();
    return diff > 0 ? diff + 50 : 0;
  }
  let backoff: i64 = 1000;
  for (let i: i64 = 0; i < attempt && backoff < 60_000; i++) {
    backoff = backoff * 2;
  }
  return backoff;
}

async function __ghWaitChannel(ch: Channel<boolean>): Promise<boolean> {
  await ch.receive();
  return true;
}

async function __ghWaitAbort(signal: AbortSignal): Promise<boolean> {
  if (signal.aborted) return false;
  while (!signal.aborted) {
    try {
      await sleep(60_000, signal.clone());
    } catch (_e) {
      return false;
    }
  }
  return false;
}

async function __ghSleepAbortable(
  delayMs: i64,
  signal: Ref<AbortSignal | null>,
): Promise<void> throws GitHubError {
  if (signal !== null && signal!.aborted)
    throw new GitHubError("aborted", "the GitHub request was cancelled");
  if (delayMs <= 0) return;
  try {
    if (signal !== null) {
      await sleep(delayMs, signal!.clone());
    } else {
      await sleep(delayMs);
    }
  } catch (_e) {
    throw new GitHubError("aborted", "the GitHub request was cancelled");
  }
}

function __ghCombineSignal(
  signal: Ref<AbortSignal | undefined>,
  timeoutMs: i64 | undefined,
): AbortSignal | null throws GitHubError {
  if (timeoutMs !== undefined && timeoutMs! <= 0)
    throw new GitHubError("invalid_request", "timeoutMs must be positive");
  if (signal !== undefined && timeoutMs !== undefined)
    return AbortSignal.any([signal!.clone(), AbortSignal.timeout(timeoutMs!)]);
  if (signal !== undefined) return signal!.clone();
  if (timeoutMs !== undefined) return AbortSignal.timeout(timeoutMs!);
  return null;
}

// A GitHub App client holding the app credentials and a shared per-installation token cache.
export class GitHubApp {
  #appId: string;
  #privateKeyPem: string;
  #apiUrl: string;
  #apiOrigin: string;
  #apiProtocol: string;
  #apiBasePath: string;
  #userAgent: string;
  #apiVersion: string;
  #renewMarginMs: i64;
  #maxRateLimitRetries: i64;
  #maxRetryDelayMs: i64;
  #cache: __ghCacheStore;

  constructor(options: GitHubAppOptions) throws GitHubError {
    const appId = __ghNormalizeId(options.appId, "appId");
    if (options.privateKeyPem.trim().length === 0)
      throw new GitHubError("config", "privateKeyPem must not be empty");
    const api = __ghParseApiUrl(options.apiUrl ?? __GH_DEFAULT_API_URL);
    const userAgent = options.userAgent ?? __GH_DEFAULT_USER_AGENT;
    const apiVersion = options.apiVersion ?? __GH_DEFAULT_API_VERSION;
    if (userAgent.length === 0 || __ghHasCrlfOrControl(userAgent))
      throw new GitHubError(
        "config",
        "userAgent must be non-empty and contain no CR, LF, or NUL",
      );
    if (apiVersion.length === 0 || __ghHasCrlfOrControl(apiVersion))
      throw new GitHubError(
        "config",
        "apiVersion must be non-empty and contain no CR, LF, or NUL",
      );
    const renewMarginMs = options.renewMarginMs ?? __GH_DEFAULT_RENEW_MARGIN_MS;
    const maxRateLimitRetries =
      options.maxRateLimitRetries ?? __GH_DEFAULT_MAX_RATE_LIMIT_RETRIES;
    const maxRetryDelayMs =
      options.maxRetryDelayMs ?? __GH_DEFAULT_MAX_RETRY_DELAY_MS;
    if (renewMarginMs < 0)
      throw new GitHubError("config", "renewMarginMs must not be negative");
    if (maxRateLimitRetries < 0)
      throw new GitHubError(
        "config",
        "maxRateLimitRetries must not be negative",
      );
    if (maxRetryDelayMs < 0)
      throw new GitHubError("config", "maxRetryDelayMs must not be negative");

    this.#appId = appId;
    this.#privateKeyPem = options.privateKeyPem.clone();
    this.#apiUrl = api.href;
    this.#apiOrigin = api.origin;
    this.#apiProtocol = api.protocol;
    this.#apiBasePath = api.basePath;
    this.#userAgent = userAgent;
    this.#apiVersion = apiVersion;
    this.#renewMarginMs = renewMarginMs;
    this.#maxRateLimitRetries = maxRateLimitRetries;
    this.#maxRetryDelayMs = maxRetryDelayMs;
    this.#cache = shared({
      state: new Lock<__ghTokenCache>({
        gen: 0,
        clearGen: 0,
        entries: new Map<string, __ghCachedToken>(),
        inflight: new Map<string, __ghInFlight>(),
      }),
    });
  }

  private static __fromParts(
    appId: string,
    privateKeyPem: string,
    apiUrl: string,
    apiOrigin: string,
    apiProtocol: string,
    apiBasePath: string,
    userAgent: string,
    apiVersion: string,
    renewMarginMs: i64,
    maxRateLimitRetries: i64,
    maxRetryDelayMs: i64,
    cache: __ghCacheStore,
  ): GitHubApp throws GitHubError {
    let app = new GitHubApp({
      appId: appId,
      privateKeyPem: privateKeyPem,
      apiUrl: apiUrl,
      userAgent: userAgent,
      apiVersion: apiVersion,
      renewMarginMs: renewMarginMs,
      maxRateLimitRetries: maxRateLimitRetries,
      maxRetryDelayMs: maxRetryDelayMs,
    });
    app.#apiOrigin = apiOrigin;
    app.#apiProtocol = apiProtocol;
    app.#apiBasePath = apiBasePath;
    app.#cache = cache;
    return app;
  }

  clone(this: Ref<this>): GitHubApp {
    try {
      return GitHubApp.__fromParts(
        this.#appId.clone(),
        this.#privateKeyPem.clone(),
        this.#apiUrl.clone(),
        this.#apiOrigin.clone(),
        this.#apiProtocol.clone(),
        this.#apiBasePath.clone(),
        this.#userAgent.clone(),
        this.#apiVersion.clone(),
        this.#renewMarginMs,
        this.#maxRateLimitRetries,
        this.#maxRetryDelayMs,
        this.#cache.clone(),
      );
    } catch (_e) {
      unreachable("validated GitHubApp fields failed to clone");
    }
  }

  toString(this: Ref<this>): string {
    return "GitHubApp(" + this.#appId + ")";
  }

  __inspect(this: Ref<this>): string {
    return "GitHubApp(" + this.#appId + ")";
  }

  // Signs a short-lived RS256 GitHub App JWT (iat = now - 60s, exp = now + 540s, iss = appId).
  signAppJwt(this: Ref<this>): string throws GitHubError {
    const nowSec = Date.now() / 1000;
    const claims = {
      iss: this.#appId.clone(),
      iat: nowSec - 60,
      exp: nowSec + 540,
    };
    try {
      return signJwt(claims, this.#privateKeyPem.clone(), { alg: "RS256" });
    } catch (e) {
      const safeMsg = __ghScrubSecrets(e.message, [
        this.#privateKeyPem.clone(),
      ]);
      throw new GitHubError(
        "auth",
        "failed to sign GitHub App JWT: " + safeMsg,
      );
    }
  }

  // Returns an authenticated client scoped to a specific GitHub App installation.
  installation(
    this: Ref<this>,
    installationId: i64 | string,
  ): GitHubInstallationClient throws GitHubError {
    const normalized = __ghNormalizeInstallationId(installationId);
    return new GitHubInstallationClient(this.clone(), normalized);
  }

  // Drops cached installation tokens for one installation or all installations.
  clearTokenCache(this: Ref<this>, installationId?: i64 | string): void {
    if (installationId !== undefined) {
      const key =
        typeof installationId === "string"
          ? installationId.trim()
          : String(installationId);
      this.#cache.state.update((c) => {
        c.entries.delete(key.clone());
        c.inflight.delete(key);
      });
      return;
    }
    this.#cache.state.update((c) => {
      c.clearGen += 1;
      c.entries = new Map<string, __ghCachedToken>();
      c.inflight = new Map<string, __ghInFlight>();
    });
  }

  // Evicts a cached installation token only if it matches the token that just failed with 401.
  __invalidateTokenIf(
    this: Ref<this>,
    installationId: string,
    failedToken: string,
  ): void {
    this.#cache.state.update((c) => {
      const entry = c.entries.get(installationId.clone());
      if (entry !== undefined && entry.token === failedToken) {
        c.entries.delete(installationId);
      }
    });
  }

  // Returns a valid installation access token, reusing the cache until within renewMarginMs of
  // expiry and deduplicating concurrent refreshes for the same installationId.
  async getInstallationToken(
    this: Ref<this>,
    installationId: i64 | string,
    options?: GitHubTokenOptions,
  ): Promise<GitHubInstallationToken> throws GitHubError {
    const key = __ghNormalizeInstallationId(installationId);
    const forceRefresh = options?.forceRefresh ?? false;
    const signal: AbortSignal | null =
      options !== undefined && options.signal !== undefined
        ? options.signal!.clone()
        : null;

    const cache = this.#cache.clone();

    while (true) {
      if (signal !== null && signal!.aborted)
        throw new GitHubError(
          "aborted",
          "the GitHub token request was cancelled",
        );
      const now = Date.now();
      const margin = this.#renewMarginMs;
      const decision = cache.state.update(
        (
          c,
        ): {
          hit: __ghCachedToken | null;
          flight: __ghInFlight | null;
          leads: boolean;
        } => {
          if (!forceRefresh) {
            const entry = c.entries.get(key.clone());
            if (entry !== undefined && entry.expiresAt - now > margin) {
              return { hit: entry.clone(), flight: null, leads: false };
            }
          }
          const running = c.inflight.get(key.clone());
          if (running !== undefined) {
            return { hit: null, flight: running.clone(), leads: false };
          }
          c.gen += 1;
          const flight: __ghInFlight = shared({
            gen: c.gen,
            clearGen: c.clearGen,
            done: new Channel<boolean>(1),
            result: new Lock<__ghFlightResult[]>([]),
          });
          c.inflight.set(key.clone(), flight.clone());
          return { hit: null, flight: flight, leads: true };
        },
      );

      if (decision.hit !== null) {
        const hit = decision.hit!;
        return {
          token: hit.token,
          expiresAt: hit.expiresAt,
          expiresAtIso: hit.expiresAtIso,
        };
      }

      const flight = decision.flight!;
      if (decision.leads) {
        using _guard = new __ghFlightGuard(
          cache.clone(),
          key.clone(),
          flight.gen,
          flight.done.clone(),
        );
        try {
          const fetched = await this.__fetchInstallationToken(key, signal);
          const flightClearGen = flight.clearGen;
          cache.state.update((c) => {
            if (c.clearGen !== flightClearGen) return;
            c.entries.set(key.clone(), fetched.clone());
          });
          flight.result.update((r) => {
            r.push({
              token: fetched.clone(),
              errorCode: null,
              errorMessage: null,
              errorStatus: 0,
              errorDocUrl: null,
              errorRateLimit: null,
              errorRequestId: null,
            });
          });
          return {
            token: fetched.token,
            expiresAt: fetched.expiresAt,
            expiresAtIso: fetched.expiresAtIso,
          };
        } catch (e) {
          if (e.code !== "aborted") {
            const code = e.code.clone();
            const msg = e.message.clone();
            const status = e.status;
            const docUrl =
              e.documentationUrl !== null ? e.documentationUrl!.clone() : null;
            const rl = e.rateLimit !== null ? e.rateLimit!.clone() : null;
            const reqId = e.requestId !== null ? e.requestId!.clone() : null;
            flight.result.update((r) => {
              r.push({
                token: null,
                errorCode: code,
                errorMessage: msg,
                errorStatus: status,
                errorDocUrl: docUrl,
                errorRateLimit: rl,
                errorRequestId: reqId,
              });
            });
          }
          throw e;
        }
      }

      if (signal !== null) {
        const woke = await Promise.race([
          __ghWaitChannel(flight.done.clone()),
          __ghWaitAbort(signal!.clone()),
        ]);
        if (!woke)
          throw new GitHubError(
            "aborted",
            "the GitHub token request was cancelled",
          );
      } else {
        await flight.done.receive();
      }

      const settled = flight.result.update((r): __ghFlightResult | null =>
        r.length > 0 ? r[0].clone() : null,
      );
      if (settled !== null) {
        if (settled.token !== null) {
          const tok = settled.token!;
          return {
            token: tok.token,
            expiresAt: tok.expiresAt,
            expiresAtIso: tok.expiresAtIso,
          };
        }
        throw new GitHubError(
          settled.errorCode ?? "auth",
          settled.errorMessage ?? "failed to obtain installation access token",
          settled.errorStatus,
          settled.errorDocUrl,
          settled.errorRateLimit,
          settled.errorRequestId,
        );
      }
      // Leader was aborted or dropped before settling; retry.
    }
  }

  async __fetchInstallationToken(
    this: Ref<this>,
    installationId: string,
    signal: Ref<AbortSignal | null>,
  ): Promise<__ghCachedToken> throws GitHubError {
    const jwt = this.signAppJwt();
    const path = "/app/installations/" + installationId + "/access_tokens";
    const noQuery: Record<string, string> | undefined = undefined;
    const noHeaders: Record<string, string> | undefined = undefined;
    const raw = await this.__executeRaw(
      "POST",
      path,
      jwt,
      null,
      noQuery,
      noHeaders,
      signal,
      false,
    );
    let reply: __ghTokenReply;
    try {
      reply = JSON.parse<__ghTokenReply>(raw.text);
    } catch (_e) {
      throw new GitHubError(
        "parse",
        "GitHub installation token response was not valid JSON",
        raw.status,
        null,
        raw.rateLimit,
        raw.requestId,
      );
    }
    const r = reply;
    if (
      r.token === undefined ||
      r.token!.length === 0 ||
      r.expires_at === undefined ||
      r.expires_at!.length === 0
    ) {
      throw new GitHubError(
        "auth",
        "GitHub installation token response missed token or expires_at",
        raw.status,
        null,
        raw.rateLimit,
        raw.requestId,
      );
    }
    const parsedExp = Date.parse(r.expires_at!);
    if (parsedExp === undefined) {
      throw new GitHubError(
        "parse",
        "GitHub installation token response had invalid expires_at timestamp",
        raw.status,
        null,
        raw.rateLimit,
        raw.requestId,
      );
    }
    return {
      token: r.token!.clone(),
      expiresAt: parsedExp!,
      expiresAtIso: r.expires_at!.clone(),
    };
  }

  // Executes an authenticated HTTP request against the GitHub API with rate-limit retries and
  // same-origin redirect enforcement.
  async __executeRaw(
    this: Ref<this>,
    method: string,
    pathOrUrl: string,
    bearerToken: string,
    bodyJson: string | null,
    query: Ref<Record<string, string> | undefined>,
    customHeaders: Ref<Record<string, string> | undefined>,
    signal: Ref<AbortSignal | null>,
    allowSameOriginAbsolute: boolean,
  ): Promise<__ghRawResponse> throws GitHubError {
    const cleanMethod = method.trim().toUpperCase();
    if (cleanMethod.length === 0 || !/^[A-Z]+$/.test(cleanMethod))
      throw new GitHubError("invalid_request", "invalid HTTP method");

    const url = __ghResolveUrl(
      this.#apiOrigin,
      this.#apiProtocol,
      this.#apiBasePath,
      this.#apiUrl,
      pathOrUrl,
      query,
      allowSameOriginAbsolute,
    );

    if (customHeaders !== undefined) {
      for (const name of Object.keys(customHeaders!)) {
        __ghValidateHeaderPair(name, customHeaders![name]!);
      }
    }

    const secrets = [this.#privateKeyPem.clone(), bearerToken.clone()];
    let attempt: i64 = 0;

    while (true) {
      if (signal !== null && signal!.aborted)
        throw new GitHubError("aborted", "the GitHub request was cancelled");

      const res = await this.__fetchSameOrigin(
        cleanMethod,
        url,
        bearerToken,
        bodyJson,
        customHeaders,
        signal,
        secrets,
      );

      const status = res.status;
      const rateLimit = __ghParseRateLimit(res.headers);
      const requestId = res.headers.get("x-github-request-id");
      const nextUrl = __ghParseNextLink(res.headers.get("link"));
      const text = await res.text();

      if (status >= 200 && status < 300) {
        return {
          status: status,
          headers: res.headers,
          text: text,
          rateLimit: rateLimit,
          requestId: requestId,
          nextUrl: nextUrl,
        };
      }

      const errInfo = __ghParseErrorBody(text, secrets);
      if (__ghIsRateLimited(status, rateLimit, errInfo.message)) {
        const delayMs = __ghComputeRetryDelayMs(rateLimit, attempt);
        if (
          attempt < this.#maxRateLimitRetries &&
          delayMs <= this.#maxRetryDelayMs
        ) {
          attempt += 1;
          await __ghSleepAbortable(delayMs, signal);
          continue;
        }
        const msg =
          errInfo.message ??
          "GitHub API rate limit exceeded (status " + String(status) + ")";
        throw new GitHubError(
          "rate_limit",
          msg,
          status,
          errInfo.documentationUrl,
          rateLimit,
          requestId,
        );
      }

      const msg =
        errInfo.message ??
        "GitHub API request failed with status " + String(status);
      throw new GitHubError(
        status === 401 ? "auth" : "http",
        msg,
        status,
        errInfo.documentationUrl,
        rateLimit,
        requestId,
      );
    }
  }

  async __fetchSameOrigin(
    this: Ref<this>,
    method: string,
    initialUrl: string,
    bearerToken: string,
    bodyJson: string | null,
    customHeaders: Ref<Record<string, string> | undefined>,
    signal: Ref<AbortSignal | null>,
    secrets: Ref<string[]>,
  ): Promise<Response> throws GitHubError {
    let curUrl = initialUrl.clone();
    let curMethod = method.clone();
    let curBody = bodyJson !== null ? bodyJson!.clone() : null;
    let hops: i64 = 0;

    while (true) {
      let headers = new Headers();
      headers.set("accept", "application/vnd.github+json");
      headers.set("x-github-api-version", this.#apiVersion.clone());
      headers.set("user-agent", this.#userAgent.clone());
      if (customHeaders !== undefined) {
        for (const name of Object.keys(customHeaders!)) {
          if (name.toLowerCase() === "authorization") continue;
          headers.set(name, customHeaders![name]!);
        }
      }
      if (curBody !== null && !headers.has("content-type")) {
        headers.set("content-type", "application/json");
      }
      headers.set("authorization", "Bearer " + bearerToken);

      let res: Response;
      try {
        if (signal !== null) {
          if (curBody !== null) {
            res = await fetch(curUrl.clone(), {
              method: curMethod.clone(),
              headers: headers,
              body: curBody!.clone(),
              redirect: "manual",
              signal: signal!.clone(),
            });
          } else {
            res = await fetch(curUrl.clone(), {
              method: curMethod.clone(),
              headers: headers,
              redirect: "manual",
              signal: signal!.clone(),
            });
          }
        } else if (curBody !== null) {
          res = await fetch(curUrl.clone(), {
            method: curMethod.clone(),
            headers: headers,
            body: curBody!.clone(),
            redirect: "manual",
          });
        } else {
          res = await fetch(curUrl.clone(), {
            method: curMethod.clone(),
            headers: headers,
            redirect: "manual",
          });
        }
      } catch (e) {
        if (signal !== null && signal!.aborted)
          throw new GitHubError("aborted", "the GitHub request was cancelled");
        throw new GitHubError(
          "network",
          "GitHub API request failed: " + __ghScrubSecrets(e.message, secrets),
        );
      }

      const r = res;
      const st = r.status;
      const loc = r.headers.get("location");
      if (
        loc !== null &&
        (st === 301 || st === 302 || st === 303 || st === 307 || st === 308)
      ) {
        if (hops >= __GH_MAX_REDIRECTS) {
          throw new GitHubError(
            "invalid_request",
            "GitHub API request exceeded maximum redirects",
            st,
          );
        }
        let nextParsed: URL;
        try {
          nextParsed = new URL(loc, curUrl);
        } catch (_e) {
          throw new GitHubError(
            "invalid_request",
            "GitHub API returned an invalid redirect location",
            st,
          );
        }
        const target = nextParsed;
        if (
          target.protocol.toLowerCase() !== this.#apiProtocol ||
          target.origin !== this.#apiOrigin
        ) {
          throw new GitHubError(
            "invalid_request",
            "refusing cross-origin redirect from GitHub API",
            st,
          );
        }
        curUrl = target.href;
        if (
          st === 303 ||
          ((st === 301 || st === 302) && curMethod === "POST")
        ) {
          curMethod = "GET";
          curBody = null;
        }
        hops += 1;
        continue;
      }
      return r;
    }
  }

  // Sends a typed request authenticated with the GitHub App's RS256 JWT.
  async request<TRes, TBody = Json>(
    this: Ref<this>,
    method: string,
    path: string,
    options?: GitHubRequestOptions<TBody>,
  ): Promise<GitHubResponse<TRes>> throws GitHubError {
    const jwt = this.signAppJwt();
    const signal = __ghCombineSignal(options?.signal, options?.timeoutMs);
    const bodyJson: string | null =
      options !== undefined && options.body !== undefined
        ? JSON.stringify(options.body!)
        : null;
    const raw = await this.__executeRaw(
      method,
      path,
      jwt,
      bodyJson,
      options?.query,
      options?.headers,
      signal,
      false,
    );
    return __ghDecodeResponse<TRes>(raw);
  }

  // Paginates a GitHub App-authenticated endpoint following same-origin Link rel="next" headers.
  async *paginate<TItem>(
    this: Ref<this>,
    path: string,
    options?: GitHubPaginateOptions,
  ): AsyncGenerator<TItem[]> throws GitHubError {
    const maxPages = options?.maxPages ?? __GH_DEFAULT_MAX_PAGES;
    if (maxPages <= 0)
      throw new GitHubError("invalid_request", "maxPages must be positive");
    const signal = __ghCombineSignal(options?.signal, options?.timeoutMs);
    let nextTarget: string | null = path.clone();
    let isFirst = true;
    let pages: i64 = 0;

    while (nextTarget !== null) {
      if (pages >= maxPages) {
        throw new GitHubError(
          "invalid_request",
          "pagination exceeded maxPages limit (" + String(maxPages) + ")",
        );
      }
      const jwt = this.signAppJwt();
      const noQuery: Record<string, string> | undefined = undefined;
      const raw = await this.__executeRaw(
        "GET",
        nextTarget!,
        jwt,
        null,
        isFirst ? options?.query : noQuery,
        options?.headers,
        signal,
        !isFirst,
      );
      const decoded = __ghDecodeResponse<TItem[]>(raw);
      pages += 1;
      isFirst = false;
      nextTarget = decoded.nextUrl;
      yield decoded.data;
    }
  }

  // Convenience wrapper yielding each item across all pages of a GitHub App-authenticated endpoint.
  async *paginateItems<TItem>(
    this: Ref<this>,
    path: string,
    options?: GitHubPaginateOptions,
  ): AsyncGenerator<TItem> throws GitHubError {
    for await (const page of this.paginate<TItem>(path, options)) {
      let items = page;
      items.reverse();
      while (items.length > 0) yield items.pop()!;
    }
  }
}

// An authenticated GitHub REST client scoped to a single GitHub App installation.
export class GitHubInstallationClient {
  #app: GitHubApp;
  #installationId: string;

  constructor(app: GitHubApp, installationId: string) {
    this.#app = app;
    this.#installationId = installationId;
  }

  clone(this: Ref<this>): GitHubInstallationClient {
    return new GitHubInstallationClient(
      this.#app.clone(),
      this.#installationId.clone(),
    );
  }

  toString(this: Ref<this>): string {
    return "GitHubInstallationClient(" + this.#installationId + ")";
  }

  __inspect(this: Ref<this>): string {
    return "GitHubInstallationClient(" + this.#installationId + ")";
  }

  // Returns the current cached installation token, renewing it if near expiry.
  async getToken(
    this: Ref<this>,
    options?: GitHubTokenOptions,
  ): Promise<GitHubInstallationToken> throws GitHubError {
    return await this.#app.getInstallationToken(
      this.#installationId.clone(),
      options,
    );
  }

  async __executeWithInstallationToken(
    this: Ref<this>,
    method: string,
    pathOrUrl: string,
    bodyJson: string | null,
    query: Ref<Record<string, string> | undefined>,
    headers: Ref<Record<string, string> | undefined>,
    signal: Ref<AbortSignal | null>,
    allowSameOriginAbsolute: boolean,
  ): Promise<__ghRawResponse> throws GitHubError {
    const tokOpts: GitHubTokenOptions =
      signal !== null ? { signal: signal!.clone() } : {};
    const firstTok = await this.#app.getInstallationToken(
      this.#installationId.clone(),
      tokOpts,
    );
    try {
      return await this.#app.__executeRaw(
        method.clone(),
        pathOrUrl.clone(),
        firstTok.token.clone(),
        bodyJson !== null ? bodyJson!.clone() : null,
        query,
        headers,
        signal,
        allowSameOriginAbsolute,
      );
    } catch (e) {
      if (e.status !== 401) throw e;
      this.#app.__invalidateTokenIf(
        this.#installationId.clone(),
        firstTok.token,
      );
      const retryOpts: GitHubTokenOptions =
        signal !== null
          ? { forceRefresh: true, signal: signal!.clone() }
          : { forceRefresh: true };
      const freshTok = await this.#app.getInstallationToken(
        this.#installationId.clone(),
        retryOpts,
      );
      return await this.#app.__executeRaw(
        method,
        pathOrUrl,
        freshTok.token,
        bodyJson,
        query,
        headers,
        signal,
        allowSameOriginAbsolute,
      );
    }
  }

  // Sends a typed request authenticated with the installation's cached access token.
  // Automatically refreshes the installation token and retries once on 401 Unauthorized.
  async request<TRes, TBody = Json>(
    this: Ref<this>,
    method: string,
    path: string,
    options?: GitHubRequestOptions<TBody>,
  ): Promise<GitHubResponse<TRes>> throws GitHubError {
    const signal = __ghCombineSignal(options?.signal, options?.timeoutMs);
    const bodyJson: string | null =
      options !== undefined && options.body !== undefined
        ? JSON.stringify(options.body!)
        : null;
    const raw = await this.__executeWithInstallationToken(
      method,
      path,
      bodyJson,
      options?.query,
      options?.headers,
      signal,
      false,
    );
    return __ghDecodeResponse<TRes>(raw);
  }

  // Paginates an installation-authenticated endpoint following same-origin Link rel="next" headers.
  async *paginate<TItem>(
    this: Ref<this>,
    path: string,
    options?: GitHubPaginateOptions,
  ): AsyncGenerator<TItem[]> throws GitHubError {
    const maxPages = options?.maxPages ?? __GH_DEFAULT_MAX_PAGES;
    if (maxPages <= 0)
      throw new GitHubError("invalid_request", "maxPages must be positive");
    const signal = __ghCombineSignal(options?.signal, options?.timeoutMs);
    let nextTarget: string | null = path.clone();
    let isFirst = true;
    let pages: i64 = 0;

    while (nextTarget !== null) {
      if (pages >= maxPages) {
        throw new GitHubError(
          "invalid_request",
          "pagination exceeded maxPages limit (" + String(maxPages) + ")",
        );
      }
      const noQuery: Record<string, string> | undefined = undefined;
      const raw = await this.__executeWithInstallationToken(
        "GET",
        nextTarget!,
        null,
        isFirst ? options?.query : noQuery,
        options?.headers,
        signal,
        !isFirst,
      );
      const decoded = __ghDecodeResponse<TItem[]>(raw);
      pages += 1;
      isFirst = false;
      nextTarget = decoded.nextUrl;
      yield decoded.data;
    }
  }

  // Convenience wrapper yielding each item across all pages of an installation endpoint.
  async *paginateItems<TItem>(
    this: Ref<this>,
    path: string,
    options?: GitHubPaginateOptions,
  ): AsyncGenerator<TItem> throws GitHubError {
    for await (const page of this.paginate<TItem>(path, options)) {
      let items = page;
      items.reverse();
      while (items.length > 0) yield items.pop()!;
    }
  }
}

function __ghDecodeResponse<TRes>(
  raw: __ghRawResponse,
): GitHubResponse<TRes> throws GitHubError {
  try {
    const data = JSON.parse<TRes>(raw.text);
    return {
      status: raw.status,
      headers: raw.headers,
      data: data,
      rateLimit: raw.rateLimit,
      requestId: raw.requestId,
      nextUrl: raw.nextUrl,
    };
  } catch (e) {
    throw new GitHubError(
      "parse",
      "failed to parse GitHub JSON response: " + e.message,
      raw.status,
      null,
      raw.rateLimit,
      raw.requestId,
    );
  }
}
