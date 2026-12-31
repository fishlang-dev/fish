import { randomBytes, sha256 } from "std:crypto";
import { verifyJwt, jwkToPem, type Jwk, type JwtAlgorithm } from "std:auth";

// An OAuth 2.0 client for the authorization code flow (RFC 6749 with RFC 7636 PKCE),
// client credentials grant with cached single-flight renewal, device authorization grant
// (RFC 8628), token refresh, and OpenID Connect discovery and ID token verification.

// An authorization server's endpoints, and the scopes asked for when none are given.
export type OAuthProvider = {
  authorizationEndpoint?: string;
  tokenEndpoint: string;
  deviceAuthorizationEndpoint?: string;
  scopes?: string[];
};

// GitHub's and Google's endpoints. GitHub's tokens don't expire unless the app opts in, and
// Google gives a refresh token only to a request with accessType "offline".
export const github: OAuthProvider = {
  authorizationEndpoint: "https://github.com/login/oauth/authorize",
  tokenEndpoint: "https://github.com/login/oauth/access_token",
  deviceAuthorizationEndpoint: "https://github.com/login/device/code",
  scopes: ["read:user"],
};
export const google: OAuthProvider = {
  authorizationEndpoint: "https://accounts.google.com/o/oauth2/v2/auth",
  tokenEndpoint: "https://oauth2.googleapis.com/token",
  deviceAuthorizationEndpoint: "https://oauth2.googleapis.com/device/code",
  scopes: ["openid", "email", "profile"],
};

// clientSecret is left out for a public client, such as a CLI, which PKCE alone protects.
// redirectUri is only needed for the authorization code flow.
// clientAuth defaults to "body" (client_id and client_secret in the form body); set "basic"
// for HTTP Basic authentication when clientSecret is present.
export type OAuthClientOptions = {
  provider: OAuthProvider;
  clientId: string;
  clientSecret?: string;
  redirectUri?: string;
  clientAuth?: "body" | "basic";
};
// scopes replace the provider's; params are added to the URL as given, such as
// { access_type: "offline", prompt: "consent" } for Google.
export type AuthorizeOptions = {
  scopes?: string[];
  params?: Record<string, string>;
};
// What to send the user to, and what to keep, in their session, until they come back: the state
// the callback must carry, and the PKCE verifier the code is exchanged with.
export type AuthorizationRequest = {
  url: string;
  state: string;
  codeVerifier: string;
};
// expiresAt is when the access token expires, in milliseconds since the epoch, or null when the
// server didn't say; refreshToken, scope and idToken are null when the server sent none.
export type OAuthTokens = {
  accessToken: string;
  tokenType: string;
  expiresAt: i64 | null;
  refreshToken: string | null;
  scope: string | null;
  idToken: string | null;
};

// Options for the OAuth 2.0 client credentials grant.
// leewayMs sets how many milliseconds before expiresAt a cached token is proactively renewed
// (defaults to 30_000, capped at half the token's lifetime when expires_in is short).
export type ClientCredentialsOptions = {
  scopes?: string[];
  audience?: string;
  params?: Record<string, string>;
  leewayMs?: i64;
  forceRefresh?: boolean;
  signal?: AbortSignal;
};

// Options for initiating an RFC 8628 device authorization request.
export type DeviceAuthorizationOptions = {
  scopes?: string[];
  params?: Record<string, string>;
  endpoint?: string;
  signal?: AbortSignal;
};

// The authorization server's response to a device authorization request (RFC 8628 §3.2).
// interval is the minimum polling interval in seconds (defaults to 5 when omitted by the server).
export type DeviceAuthorization = {
  deviceCode: string;
  userCode: string;
  verificationUri: string;
  verificationUriComplete: string | null;
  expiresIn: i64;
  expiresAt: i64;
  interval: i64;
};

// Options for polling the token endpoint during a device authorization flow.
export type PollDeviceTokenOptions = {
  signal?: AbortSignal;
  intervalMs?: i64;
  slowDownStepMs?: i64;
};

// Combined options for the start-and-poll deviceAuthorize convenience method.
export type DeviceAuthorizeOptions = {
  scopes?: string[];
  params?: Record<string, string>;
  endpoint?: string;
  signal?: AbortSignal;
  intervalMs?: i64;
  slowDownStepMs?: i64;
};

// Why a step of the flow failed, with a code: "state" for a callback whose state doesn't match,
// "denied" for an error the server sent back in the callback, "callback" for one with no code,
// "token" for a token request the server refused, with its error, "network" for one that
// couldn't be made, "discovery" for a discovery document or JWKS that isn't usable, "idToken"
// for an ID token that doesn't verify, "device" for a device authorization request that failed,
// "access_denied" or "expired_token" for device grant refusals, or "aborted" when cancelled.
export class OAuthError extends Error {
  code: string;
  constructor(code: string, message: string) {
    super(message);
    this.name = "OAuthError";
    this.code = code;
  }
}

type __oauthTokenWithTtl = {
  tokens: OAuthTokens;
  ttlMs: i64 | null;
};

type __oauthCachedToken = {
  key: string;
  tokens: OAuthTokens;
  ttlMs: i64 | null;
};

type __oauthFlightResult = {
  tokens: OAuthTokens | null;
  errorCode: string | null;
  errorMessage: string | null;
};

type __oauthInFlight = shared<{
  gen: i64;
  clearGen: i64;
  done: Channel<boolean>;
  result: Lock<__oauthFlightResult[]>;
}>;

type __oauthTokenCache = {
  gen: i64;
  clearGen: i64;
  entries: __oauthCachedToken[];
  inflight: Map<string, __oauthInFlight>;
};

type __oauthCacheStore = shared<{
  state: Lock<__oauthTokenCache>;
}>;

// Removes an in-flight entry and closes its completion channel when the leader ends,
// whether normally, by throwing, or by being dropped.
class __oauthFlightGuard {
  #store: __oauthCacheStore;
  #key: string;
  #gen: i64;
  #done: Channel<boolean>;

  constructor(
    store: __oauthCacheStore,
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

export class OAuthClient {
  #options: OAuthClientOptions;
  #cache: __oauthCacheStore;

  constructor(options: OAuthClientOptions) {
    this.#options = options;
    this.#cache = shared({
      state: new Lock<__oauthTokenCache>({
        gen: 0,
        clearGen: 0,
        entries: [],
        inflight: new Map<string, __oauthInFlight>(),
      }),
    });
  }

  // The URL to send the user to, with a fresh state and PKCE verifier to keep until they return.
  authorize(options?: AuthorizeOptions): AuthorizationRequest throws OAuthError {
    const base = this.#options.provider.authorizationEndpoint;
    if (base === null || base.length === 0)
      throw new OAuthError(
        "authorize",
        "the provider has no authorizationEndpoint",
      );
    const state = __oauthRandom();
    const verifier = __oauthRandom();
    const challenge = sha256(verifier).toBase64({
      alphabet: "base64url",
      omitPadding: true,
    });
    let query = new URLSearchParams();
    query.set("response_type", "code");
    query.set("client_id", this.#options.clientId.clone());
    const redirectUri = this.#options.redirectUri;
    if (redirectUri !== null) query.set("redirect_uri", redirectUri.clone());
    let scopes: string[] = [];
    if (options !== null && options.scopes !== null)
      scopes = options.scopes!.clone();
    else if (this.#options.provider.scopes !== null)
      scopes = this.#options.provider.scopes!.clone();
    if (scopes.length > 0) query.set("scope", scopes.join(" "));
    query.set("state", state.clone());
    query.set("code_challenge", challenge);
    query.set("code_challenge_method", "S256");
    const params = options?.params;
    if (params !== null)
      for (const name of Object.keys(params)) query.set(name, params[name]!);
    return {
      url: base + (base.includes("?") ? "&" : "?") + query.toString(),
      state: state,
      codeVerifier: verifier,
    };
  }

  // The tokens for the redirect URL the user came back to, once its state matches the one kept
  // with the request: its code exchanged with the kept verifier.
  async callback(
    url: string,
    pending: Ref<AuthorizationRequest>,
  ): Promise<OAuthTokens> throws OAuthError {
    let back: URL | null = null;
    try {
      back = new URL(url);
    } catch (e) {
      throw new OAuthError(
        "callback",
        "the callback '" + url + "' isn't a URL",
      );
    }
    const query = back!.searchParams;
    const state = query.get("state") ?? "";
    if (!__oauthSame(state, pending.state))
      throw new OAuthError(
        "state",
        "the callback's state doesn't match the one sent, so it may not come from this user's request",
      );
    const error = query.get("error");
    if (error !== null)
      throw new OAuthError(
        "denied",
        "the authorization server refused: " +
          error +
          (query.has("error_description")
            ? ": " + query.get("error_description")!
            : ""),
      );
    const code = query.get("code");
    if (code === null)
      throw new OAuthError("callback", "the callback has no code");
    let form = new URLSearchParams();
    form.set("grant_type", "authorization_code");
    form.set("code", code);
    const redirectUri = this.#options.redirectUri;
    if (redirectUri !== null) form.set("redirect_uri", redirectUri.clone());
    form.set("code_verifier", pending.codeVerifier.clone());
    const noSignal: AbortSignal | null = null;
    return await this.__oauthToken(form, noSignal);
  }

  // New tokens for a refresh token. A server that sends no new refresh token keeps the old one
  // good, so the result carries it on.
  async refresh(refreshToken: string): Promise<OAuthTokens> throws OAuthError {
    let form = new URLSearchParams();
    form.set("grant_type", "refresh_token");
    form.set("refresh_token", refreshToken.clone());
    const noSignal: AbortSignal | null = null;
    let tokens = await this.__oauthToken(form, noSignal);
    if (tokens.refreshToken === null) tokens.refreshToken = refreshToken;
    return tokens;
  }

  // Service tokens via the OAuth 2.0 client credentials grant (RFC 6749 §4.4).
  // Cached per scope/audience/params key and proactively renewed before expiry.
  // Concurrent callers for the same cold or expiring key share a single token request.
  async clientCredentials(
    options?: ClientCredentialsOptions,
  ): Promise<OAuthTokens> throws OAuthError {
    let scopes: string[] = [];
    if (options !== null && options.scopes !== null)
      scopes = options.scopes!.clone();
    else if (this.#options.provider.scopes !== null)
      scopes = this.#options.provider.scopes!.clone();
    const scopeStr = scopes.join(" ");
    const audience = options?.audience;
    const params = options?.params;
    const key = __oauthCacheKey(scopeStr, audience, params);
    const explicitLeeway = options?.leewayMs;
    const forceRefresh = options?.forceRefresh ?? false;
    const signal = options?.signal;

    while (true) {
      if (signal !== null && signal!.aborted)
        throw new OAuthError("aborted", "the OAuth request was cancelled");
      const now = Date.now();
      const decision = this.#cache.state.update(
        (
          c,
        ): {
          hit: OAuthTokens | null;
          flight: __oauthInFlight | null;
          leads: boolean;
        } => {
          if (!forceRefresh) {
            for (const entry of c.entries) {
              if (entry.key === key) {
                if (__oauthIsFresh(entry, now, explicitLeeway)) {
                  return {
                    hit: entry.tokens.clone(),
                    flight: null,
                    leads: false,
                  };
                }
                break;
              }
            }
          }
          const running = c.inflight.get(key.clone());
          if (running !== undefined) {
            return { hit: null, flight: running.clone(), leads: false };
          }
          c.gen += 1;
          const flight: __oauthInFlight = shared({
            gen: c.gen,
            clearGen: c.clearGen,
            done: new Channel<boolean>(1),
            result: new Lock<__oauthFlightResult[]>([]),
          });
          c.inflight.set(key.clone(), flight.clone());
          return { hit: null, flight: flight, leads: true };
        },
      );

      if (decision.hit !== null) return decision.hit!;

      const flight = decision.flight!;
      if (decision.leads) {
        using _guard = new __oauthFlightGuard(
          this.#cache.clone(),
          key.clone(),
          flight.gen,
          flight.done.clone(),
        );
        let form = new URLSearchParams();
        form.set("grant_type", "client_credentials");
        if (scopeStr.length > 0) form.set("scope", scopeStr.clone());
        if (audience !== null) form.set("audience", audience!.clone());
        if (params !== null)
          for (const name of Object.keys(params))
            form.set(name, params[name]!);
        try {
          const fetched = await this.__oauthTokenWithTtl(form, signal);
          const kept = fetched.tokens.clone();
          const ttlMs = fetched.ttlMs;
          const flightClearGen = flight.clearGen;
          this.#cache.state.update((c) => {
            if (c.clearGen !== flightClearGen) return;
            for (let i = (c.entries.length as i64) - 1; i >= 0; i--)
              if (c.entries[i as usize].key === key) c.entries.splice(i, 1);
            c.entries.push({
              key: key.clone(),
              tokens: kept.clone(),
              ttlMs: ttlMs,
            });
          });
          flight.result.update((r) => {
            r.push({
              tokens: kept.clone(),
              errorCode: null,
              errorMessage: null,
            });
          });
          return fetched.tokens;
        } catch (e) {
          // Do not poison unrelated non-aborted waiters if this leader was cancelled via its own signal.
          if (e.code !== "aborted") {
            const code = e.code.clone();
            const msg = e.message.clone();
            flight.result.update((r) => {
              r.push({
                tokens: null,
                errorCode: code.clone(),
                errorMessage: msg.clone(),
              });
            });
          }
          throw e;
        }
      }

      if (signal !== null) {
        const woke = await Promise.race([
          __oauthWaitChannel(flight.done.clone()),
          __oauthWaitAbort(signal!.clone()),
        ]);
        if (!woke)
          throw new OAuthError("aborted", "the OAuth request was cancelled");
      } else {
        await flight.done.receive();
      }
      const settled = flight.result.update(
        (r): __oauthFlightResult | null =>
          r.length > 0 ? r[0].clone() : null,
      );
      if (settled !== null) {
        if (settled.tokens !== null) return settled.tokens!;
        throw new OAuthError(
          settled.errorCode ?? "token",
          settled.errorMessage ?? "the token request failed",
        );
      }
      // The leader was aborted or dropped before settling; loop to check cache or become the new leader.
    }
  }

  // Drops all cached client credentials tokens and detaches any pre-clear in-flight requests
  // so stale tokens cannot repopulate the cache.
  clearTokenCache(): void {
    this.#cache.state.update((c) => {
      c.clearGen += 1;
      c.entries = [];
      c.inflight = new Map<string, __oauthInFlight>();
    });
  }

  // Starts an RFC 8628 device authorization flow by requesting a device code and user code
  // from the authorization server's device authorization endpoint.
  async startDeviceAuthorization(
    options?: DeviceAuthorizationOptions,
  ): Promise<DeviceAuthorization> throws OAuthError {
    const endpoint =
      options?.endpoint ?? this.#options.provider.deviceAuthorizationEndpoint;
    if (endpoint === null)
      throw new OAuthError(
        "device",
        "the provider has no deviceAuthorizationEndpoint",
      );
    let form = new URLSearchParams();
    let scopes: string[] = [];
    if (options !== null && options.scopes !== null)
      scopes = options.scopes!.clone();
    else if (this.#options.provider.scopes !== null)
      scopes = this.#options.provider.scopes!.clone();
    if (scopes.length > 0) form.set("scope", scopes.join(" "));
    const params = options?.params;
    if (params !== null)
      for (const name of Object.keys(params)) form.set(name, params[name]!);
    let headers = new Headers();
    headers.set("accept", "application/json");
    this.__oauthApplyClientAuth(form, headers);
    const answer = await __oauthPost(
      endpoint.clone(),
      headers,
      form,
      options?.signal,
    );
    return __oauthDeviceAuthorization(answer);
  }

  // Polls the token endpoint for an RFC 8628 device authorization until the user approves,
  // denies, the code expires, or the signal aborts. Respects authorization_pending and
  // increases the polling interval by 5 seconds (per RFC 8628 §3.5) on slow_down.
  async pollDeviceToken(
    device: Ref<DeviceAuthorization>,
    options?: PollDeviceTokenOptions,
  ): Promise<OAuthTokens> throws OAuthError {
    const deadline = device.expiresAt;
    let intervalMs: i64 =
      options?.intervalMs ??
      (device.interval > 0 ? device.interval : 5) * 1000;
    if (intervalMs < 1) intervalMs = 1;
    const slowDownStepMs: i64 = options?.slowDownStepMs ?? 5000;
    const signal = options?.signal;

    while (true) {
      if (signal !== null && signal!.aborted)
        throw new OAuthError("aborted", "device authorization was cancelled");
      if (Date.now() >= deadline)
        throw new OAuthError(
          "expired_token",
          "the device code expired before authorization completed",
        );

      let form = new URLSearchParams();
      form.set("grant_type", "urn:ietf:params:oauth:grant-type:device_code");
      form.set("device_code", device.deviceCode.clone());
      let headers = new Headers();
      headers.set("accept", "application/json");
      this.__oauthApplyClientAuth(form, headers);
      const url = this.#options.provider.tokenEndpoint.clone();
      const answer = await __oauthPost(url, headers, form, signal);
      const [status, text] = answer;

      let reply: __oauthReply | null = null;
      try {
        reply = JSON.parse<__oauthReply>(text);
      } catch (e) {
        throw new OAuthError(
          "token",
          "the token endpoint answered " +
            String(status) +
            " with something that isn't a JSON object",
        );
      }
      const r = reply!;
      const err = r.error;
      if (err !== null) {
        const desc =
          r.error_description !== null ? ": " + r.error_description! : "";
        if (err === "authorization_pending") {
          await __oauthSleep(intervalMs, deadline, signal);
          continue;
        }
        if (err === "slow_down") {
          intervalMs += slowDownStepMs;
          await __oauthSleep(intervalMs, deadline, signal);
          continue;
        }
        if (err === "access_denied")
          throw new OAuthError(
            "access_denied",
            "the user denied device authorization" + desc,
          );
        if (err === "expired_token")
          throw new OAuthError(
            "expired_token",
            "the device code expired" + desc,
          );
        throw new OAuthError("token", "the token endpoint refused: " + err + desc);
      }
      const fetched = __oauthTokensWithTtl(answer);
      return fetched.tokens;
    }
  }

  // Runs the full device authorization flow: starts authorization, invokes onPrompt so the
  // CLI can display the user code and verification URI, then polls until tokens arrive.
  async deviceAuthorize(
    onPrompt: (device: Ref<DeviceAuthorization>) => void,
    options?: DeviceAuthorizeOptions,
  ): Promise<OAuthTokens> throws OAuthError {
    const sig = options?.signal;
    const startOpts: DeviceAuthorizationOptions = {
      scopes: options?.scopes,
      params: options?.params,
      endpoint: options?.endpoint,
      signal: sig !== null ? sig!.clone() : null,
    };
    const device = await this.startDeviceAuthorization(startOpts);
    onPrompt(device);
    const pollOpts: PollDeviceTokenOptions = {
      signal: sig,
      intervalMs: options?.intervalMs,
      slowDownStepMs: options?.slowDownStepMs,
    };
    return await this.pollDeviceToken(device, pollOpts);
  }

  // Applies client authentication to a form request: HTTP Basic header when clientAuth is
  // "basic" and clientSecret is set, otherwise client_id (and client_secret) in the form body.
  __oauthApplyClientAuth(form: Mut<URLSearchParams>, headers: Mut<Headers>): void {
    const secret = this.#options.clientSecret;
    if (this.#options.clientAuth === "basic" && secret !== null) {
      const creds =
        __oauthFormEncode(this.#options.clientId) +
        ":" +
        __oauthFormEncode(secret);
      const encoded = new TextEncoder().encode(creds).toBase64();
      headers.set("authorization", "Basic " + encoded);
    } else {
      form.set("client_id", this.#options.clientId.clone());
      if (secret !== null) form.set("client_secret", secret.clone());
    }
  }

  // A request to the token endpoint, the client authenticating with its secret in the form, as
  // GitHub and Google both take it, or only by its ID for a public client.
  async __oauthToken(
    form: URLSearchParams,
    signal: Ref<AbortSignal | null>,
  ): Promise<OAuthTokens> throws OAuthError {
    const fetched = await this.__oauthTokenWithTtl(form, signal);
    return fetched.tokens;
  }

  async __oauthTokenWithTtl(
    form: URLSearchParams,
    signal: Ref<AbortSignal | null>,
  ): Promise<__oauthTokenWithTtl> throws OAuthError {
    let body = form;
    let headers = new Headers();
    headers.set("accept", "application/json");
    this.__oauthApplyClientAuth(body, headers);
    const url = this.#options.provider.tokenEndpoint.clone();
    const answer = await __oauthPost(url, headers, body, signal);
    return __oauthTokensWithTtl(answer);
  }
}

function __oauthCacheKey(
  scopeStr: string,
  audience: Ref<string | null>,
  params: Ref<Record<string, string> | null>,
): string {
  let parts: string[] = [scopeStr.clone(), audience !== null ? audience!.clone() : ""];
  if (params !== null) {
    let keys = Object.keys(params);
    keys.sort();
    for (const k of keys) parts.push(k + "=" + params[k]!);
  }
  return parts.join("\u0000");
}

function __oauthIsFresh(
  entry: Ref<__oauthCachedToken>,
  now: i64,
  explicitLeeway: i64 | null,
): boolean {
  const expiresAt = entry.tokens.expiresAt;
  if (expiresAt === null) return true;
  let leeway: i64 = 30000;
  if (explicitLeeway !== null) {
    leeway = explicitLeeway! < 0 ? 0 : explicitLeeway!;
  } else if (entry.ttlMs !== null && entry.ttlMs! > 0) {
    const half = entry.ttlMs! / 2;
    if (half < leeway) leeway = half;
  }
  return now + leeway < expiresAt!;
}

async function __oauthSleep(
  ms: i64,
  deadline: i64,
  signal: Ref<AbortSignal | null>,
): Promise<void> throws OAuthError {
  if (signal !== null && signal!.aborted)
    throw new OAuthError("aborted", "device authorization was cancelled");
  const left = deadline - Date.now();
  if (left <= 0)
    throw new OAuthError(
      "expired_token",
      "the device code expired before authorization completed",
    );
  const wait = ms < left ? ms : left;
  try {
    if (signal !== null) await sleep(wait, signal!.clone());
    else await sleep(wait);
  } catch (_e) {
    throw new OAuthError("aborted", "device authorization was cancelled");
  }
  if (signal !== null && signal!.aborted)
    throw new OAuthError("aborted", "device authorization was cancelled");
  if (Date.now() >= deadline)
    throw new OAuthError(
      "expired_token",
      "the device code expired before authorization completed",
    );
}

function __oauthFormEncode(value: string): string {
  let p = new URLSearchParams();
  p.set("v", value.clone());
  return p.toString().slice(2);
}

async function __oauthWaitChannel(ch: Channel<boolean>): Promise<boolean> {
  await ch.receive();
  return true;
}

async function __oauthWaitAbort(signal: AbortSignal): Promise<boolean> {
  if (signal.aborted) return false;
  while (!signal.aborted) {
    try {
      await sleep(60000, signal.clone());
    } catch (_e) {
      return false;
    }
  }
  return false;
}

async function __oauthPost(
  url: string,
  headers: Headers,
  body: URLSearchParams,
  signal: Ref<AbortSignal | null>,
): Promise<[i64, string]> throws OAuthError {
  if (signal !== null && signal!.aborted)
    throw new OAuthError("aborted", "the OAuth request was cancelled");
  try {
    if (signal !== null) {
      const res = await fetch(url, {
        method: "POST",
        headers: headers,
        body: body,
        signal: signal!.clone(),
      });
      const status = res.status;
      const text = await res.text();
      return [status, text];
    }
    const res = await fetch(url, {
      method: "POST",
      headers: headers,
      body: body,
    });
    const status = res.status;
    const text = await res.text();
    return [status, text];
  } catch (e) {
    if (signal !== null && signal!.aborted)
      throw new OAuthError("aborted", "the OAuth request was cancelled");
    throw new OAuthError("network", "the token request failed: " + e.message);
  }
}

type __oauthDeviceReply = {
  device_code?: string;
  user_code?: string;
  verification_uri?: string;
  verification_url?: string;
  verification_uri_complete?: string;
  expires_in?: i64;
  interval?: i64;
  error?: string;
  error_description?: string;
};

function __oauthDeviceAuthorization(
  answer: [i64, string],
): DeviceAuthorization throws OAuthError {
  const [status, text] = answer;
  let reply: __oauthDeviceReply | null = null;
  try {
    reply = JSON.parse<__oauthDeviceReply>(text);
  } catch (e) {
    throw new OAuthError(
      "device",
      "the device authorization endpoint answered " +
        String(status) +
        " with something that isn't a JSON object",
    );
  }
  const r = reply!;
  const err = r.error;
  if (err !== null)
    throw new OAuthError(
      "device",
      "the device authorization endpoint refused: " +
        err +
        (r.error_description !== null ? ": " + r.error_description! : ""),
    );
  const deviceCode = r.device_code;
  const userCode = r.user_code;
  const verificationUri = r.verification_uri ?? r.verification_url;
  const expiresIn = r.expires_in;
  if (
    status !== 200 ||
    deviceCode === null ||
    userCode === null ||
    verificationUri === null ||
    expiresIn === null
  )
    throw new OAuthError(
      "device",
      "the device authorization endpoint answered " +
        String(status) +
        " without required device authorization fields",
    );
  const interval: i64 = r.interval !== null && r.interval! > 0 ? r.interval! : 5;
  return {
    deviceCode: deviceCode,
    userCode: userCode,
    verificationUri: verificationUri,
    verificationUriComplete: r.verification_uri_complete,
    expiresIn: expiresIn,
    expiresAt: Date.now() + expiresIn * 1000,
    interval: interval,
  };
}

type __oauthReply = {
  access_token?: string;
  token_type?: string;
  expires_in?: i64;
  refresh_token?: string;
  scope?: string;
  id_token?: string;
  error?: string;
  error_description?: string;
};

// The token endpoint's answer, a JSON object, as tokens (with lifetime) or the error it gives.
function __oauthTokensWithTtl(
  answer: [i64, string],
): __oauthTokenWithTtl throws OAuthError {
  const [status, text] = answer;
  let reply: __oauthReply | null = null;
  try {
    reply = JSON.parse<__oauthReply>(text);
  } catch (e) {
    throw new OAuthError(
      "token",
      "the token endpoint answered " +
        String(status) +
        " with something that isn't a JSON object",
    );
  }
  const r = reply!;
  const error = r.error;
  if (error !== null)
    throw new OAuthError(
      "token",
      "the token endpoint refused: " +
        error +
        (r.error_description !== null ? ": " + r.error_description! : ""),
    );
  const access = r.access_token;
  if (status !== 200 || access === null)
    throw new OAuthError(
      "token",
      "the token endpoint answered " + String(status) + " with no access token",
    );
  const expires = r.expires_in;
  const ttlMs: i64 | null = expires !== null ? expires * 1000 : null;
  return {
    tokens: {
      accessToken: access,
      tokenType: r.token_type ?? "bearer",
      expiresAt: ttlMs !== null ? Date.now() + ttlMs! : null,
      refreshToken: r.refresh_token,
      scope: r.scope,
      idToken: r.id_token,
    },
    ttlMs: ttlMs,
  };
}

// 32 random bytes in base64url: 43 characters, as RFC 7636 asks of a verifier.
function __oauthRandom(): string {
  return randomBytes(32).toBase64({ alphabet: "base64url", omitPadding: true });
}

// Whether two strings are equal, every character compared.
function __oauthSame(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let differ: i64 = 0;
  for (let i = 0; i < a.length; i++)
    differ = differ | ((a.charCodeAt(i) as i64) ^ (b.charCodeAt(i) as i64));
  return differ === 0;
}

// OpenID Connect over the OAuth client: a provider found by discovery, and ID tokens verified
// against its JWKS keys, fetched once and kept until a token names a key they don't hold.

// An OpenID provider as its discovery document describes it; it is an OAuthProvider too.
export type OidcProvider = {
  issuer: string;
  authorizationEndpoint: string;
  tokenEndpoint: string;
  deviceAuthorizationEndpoint?: string;
  jwksUri: string;
  userinfoEndpoint: string | null;
  scopes?: string[];
};
// The claims every ID token carries, and the profile ones commonly given; a program wanting
// others gives verifyIdToken a type of its own.
export type IdTokenClaims = {
  iss: string;
  sub: string;
  exp: i64;
  iat: i64;
  nonce?: string;
  email?: string;
  email_verified?: boolean;
  name?: string;
  picture?: string;
};
// audience is the client ID the token must be for; nonce the one sent with the request, when one
// was; clockTolerance the seconds of clock difference allowed, 0 by default.
export type VerifyIdTokenOptions = {
  audience: string;
  nonce?: string;
  clockTolerance?: i64;
};

type __oidcDocument = {
  issuer: string;
  authorization_endpoint: string;
  token_endpoint: string;
  device_authorization_endpoint?: string;
  jwks_uri: string;
  userinfo_endpoint?: string;
};

// The provider at an issuer URL, from its /.well-known/openid-configuration, whose issuer must be
// the one asked for, as OpenID Connect Discovery requires.
export async function discover(
  issuer: string,
): Promise<OidcProvider> throws OAuthError {
  const base = issuer.endsWith("/")
    ? issuer.slice(0, (issuer.length as i64) - 1)
    : issuer.clone();
  const text = await __oidcGet(base + "/.well-known/openid-configuration");
  let doc: __oidcDocument | null = null;
  try {
    doc = JSON.parse<__oidcDocument>(text);
  } catch (e) {
    throw new OAuthError(
      "discovery",
      "the discovery document at '" + base + "' isn't one: " + e.message,
    );
  }
  const d = doc!;
  if (d.issuer !== issuer && d.issuer !== base)
    throw new OAuthError(
      "discovery",
      "the discovery document names the issuer '" +
        d.issuer +
        "', not '" +
        issuer +
        "'",
    );
  return {
    issuer: d.issuer,
    authorizationEndpoint: d.authorization_endpoint,
    tokenEndpoint: d.token_endpoint,
    deviceAuthorizationEndpoint: d.device_authorization_endpoint,
    jwksUri: d.jwks_uri,
    userinfoEndpoint: d.userinfo_endpoint,
    scopes: ["openid", "email", "profile"],
  };
}

// The ID token's claims as T, once it is signed with RS256, ES256 or EdDSA by a key in the
// provider's JWKS, comes from its issuer for the audience, hasn't expired, and carries the nonce,
// when one is given.
export async function verifyIdToken<T>(
  token: string,
  provider: Ref<OidcProvider>,
  options: VerifyIdTokenOptions,
): Promise<T> throws OAuthError {
  const parts = token.split(".");
  if (parts.length !== 3)
    throw new OAuthError("idToken", "an ID token is a JWT of three parts");
  const header = __oidcHeader(parts[0]);
  const alg = header.alg ?? "";
  if (alg !== "RS256" && alg !== "ES256" && alg !== "EdDSA")
    throw new OAuthError(
      "idToken",
      "the ID token is signed with '" +
        alg +
        "'; RS256, ES256 and EdDSA are taken",
    );
  const kid = header.kid ?? "";
  let pem = await __oidcKey(
    provider.jwksUri.clone(),
    kid.clone(),
    alg.clone(),
    false,
  );
  if (pem === null)
    pem = await __oidcKey(
      provider.jwksUri.clone(),
      kid.clone(),
      alg.clone(),
      true,
    );
  if (pem === null)
    throw new OAuthError(
      "idToken",
      "the provider's JWKS has no " +
        alg +
        " key" +
        (kid.length > 0 ? " with kid '" + kid + "'" : ""),
    );
  const algorithms: JwtAlgorithm[] =
    alg === "RS256" ? ["RS256"] : alg === "ES256" ? ["ES256"] : ["EdDSA"];
  let claims: T | null = null;
  try {
    claims = verifyJwt<T>(token, pem!, {
      algorithms: algorithms,
      audience: options.audience.clone(),
      issuer: provider.issuer.clone(),
      clockTolerance: options.clockTolerance ?? 0,
    });
  } catch (e) {
    throw new OAuthError("idToken", "the ID token was refused: " + e.message);
  }
  const wanted = options.nonce;
  if (wanted !== null) {
    const said = __oidcNonce(parts[1]);
    if (said === null || said !== wanted)
      throw new OAuthError(
        "idToken",
        "the ID token's nonce isn't the one sent with the request",
      );
  }
  return claims!;
}

type __oidcJose = { alg?: string; kid?: string };
type __oidcNonced = { nonce?: string };

function __oidcHeader(part: string): __oidcJose throws OAuthError {
  try {
    return JSON.parse<__oidcJose>(
      new TextDecoder().decode(u8.fromBase64(part, { alphabet: "base64url" })),
    );
  } catch (e) {
    throw new OAuthError(
      "idToken",
      "the ID token's header isn't base64url JSON",
    );
  }
}

function __oidcNonce(part: string): string | null {
  try {
    return JSON.parse<__oidcNonced>(
      new TextDecoder().decode(u8.fromBase64(part, { alphabet: "base64url" })),
    ).nonce;
  } catch (e) {
    return null;
  }
}

type __oidcKeys = { keys: Jwk[] };
type __oidcCached = { uri: string; keys: Jwk[] };
// Each JWKS fetched, by its URI. Lazy, since a top-level const is otherwise computed while
// compiling, and a Lock can't be.
const __oidcCache = lazy(() => new Lock<__oidcCached[]>([]));

// The PEM of the key the token names, by kid when it names one, else the only key for the
// algorithm; null when there is none. The JWKS is fetched when it isn't kept yet, or when fresh is
// set, as for a key the kept set doesn't hold, which a provider rotating its keys brings about.
async function __oidcKey(
  uri: string,
  kid: string,
  alg: string,
  fresh: boolean,
): Promise<string | null> throws OAuthError {
  const kept = __oidcCache.update((c) => c.some((k) => k.uri === uri));
  if (fresh || !kept) {
    const text = await __oidcGet(uri.clone());
    let set: __oidcKeys | null = null;
    try {
      set = JSON.parse<__oidcKeys>(text);
    } catch (e) {
      throw new OAuthError(
        "discovery",
        "the JWKS at '" + uri + "' isn't one: " + e.message,
      );
    }
    const keys = set!.keys;
    __oidcCache.update((c) => {
      for (let i = (c.length as i64) - 1; i >= 0; i--)
        if (c[i as usize].uri === uri) c.splice(i, 1);
      c.push({ uri: uri.clone(), keys: keys.clone() });
    });
  }
  const kty = alg === "RS256" ? "RSA" : alg === "ES256" ? "EC" : "OKP";
  const found = __oidcCache.update((c): Jwk[] => {
    let out: Jwk[] = [];
    for (const k of c)
      if (k.uri === uri)
        for (const j of k.keys)
          if (
            j.kty === kty &&
            (kid.length === 0 || j.kid === kid) &&
            (j.use === null || j.use === "sig")
          )
            out.push(j.clone());
    return out;
  });
  if (found.length !== 1) return null;
  try {
    return jwkToPem(found[0].clone());
  } catch (e) {
    throw new OAuthError("idToken", "the JWKS key isn't usable: " + e.message);
  }
}

async function __oidcGet(url: string): Promise<string> throws OAuthError {
  try {
    const res = await fetch(url.clone());
    if (res.status !== 200)
      throw new OAuthError(
        "discovery",
        "'" + url + "' answered " + String(res.status),
      );
    return await res.text();
  } catch (e) {
    if (e instanceof OAuthError) throw e;
    throw new OAuthError("network", "can't fetch '" + url + "': " + e.message);
  }
}
