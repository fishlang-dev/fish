import { randomBytes, sha256 } from "std:crypto";
import { verifyJwt, jwkToPem, type Jwk, type JwtAlgorithm } from "std:auth";

// An OAuth 2.0 client for the authorization code flow, as RFC 6749 has it with RFC 7636's PKCE
// (S256) and a state value checked on the way back, plus refreshing an access token; and OpenID
// Connect's discovery and ID tokens over it.

// An authorization server's endpoints, and the scopes asked for when none are given.
export type OAuthProvider = {
  authorizationEndpoint: string;
  tokenEndpoint: string;
  scopes?: string[];
};

// GitHub's and Google's endpoints. GitHub's tokens don't expire unless the app opts in, and
// Google gives a refresh token only to a request with accessType "offline".
export const github: OAuthProvider = {
  authorizationEndpoint: "https://github.com/login/oauth/authorize",
  tokenEndpoint: "https://github.com/login/oauth/access_token",
  scopes: ["read:user"],
};
export const google: OAuthProvider = {
  authorizationEndpoint: "https://accounts.google.com/o/oauth2/v2/auth",
  tokenEndpoint: "https://oauth2.googleapis.com/token",
  scopes: ["openid", "email", "profile"],
};

// clientSecret is left out for a public client, such as a CLI, which PKCE alone protects.
export type OAuthClientOptions = {
  provider: OAuthProvider;
  clientId: string;
  clientSecret?: string;
  redirectUri: string;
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

// Why a step of the flow failed, with a code: "state" for a callback whose state doesn't match,
// "denied" for an error the server sent back in the callback, "callback" for one with no code,
// "token" for a token request the server refused, with its error, "network" for one that
// couldn't be made, "discovery" for a discovery document or JWKS that isn't usable, or "idToken"
// for an ID token that doesn't verify.
export class OAuthError {
  name: string = "OAuthError";
  message: string;
  code: string;
  constructor(code: string, message: string) {
    this.code = code;
    this.message = message;
  }
}

export class OAuthClient {
  #options: OAuthClientOptions;

  constructor(options: OAuthClientOptions) {
    this.#options = options;
  }

  // The URL to send the user to, with a fresh state and PKCE verifier to keep until they return.
  authorize(options?: AuthorizeOptions): AuthorizationRequest {
    const state = __oauthRandom();
    const verifier = __oauthRandom();
    const challenge = sha256(verifier).toBase64({
      alphabet: "base64url",
      omitPadding: true,
    });
    let query = new URLSearchParams();
    query.set("response_type", "code");
    query.set("client_id", this.#options.clientId.clone());
    query.set("redirect_uri", this.#options.redirectUri.clone());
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
    const base = this.#options.provider.authorizationEndpoint;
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
    form.set("redirect_uri", this.#options.redirectUri.clone());
    form.set("code_verifier", pending.codeVerifier.clone());
    return await this.__oauthToken(form);
  }

  // New tokens for a refresh token. A server that sends no new refresh token keeps the old one
  // good, so the result carries it on.
  async refresh(refreshToken: string): Promise<OAuthTokens> throws OAuthError {
    let form = new URLSearchParams();
    form.set("grant_type", "refresh_token");
    form.set("refresh_token", refreshToken.clone());
    let tokens = await this.__oauthToken(form);
    if (tokens.refreshToken === null) tokens.refreshToken = refreshToken;
    return tokens;
  }

  // A request to the token endpoint, the client authenticating with its secret in the form, as
  // GitHub and Google both take it, or only by its ID for a public client.
  async __oauthToken(
    form: URLSearchParams,
  ): Promise<OAuthTokens> throws OAuthError {
    let body = form;
    body.set("client_id", this.#options.clientId.clone());
    const secret = this.#options.clientSecret;
    if (secret !== null) body.set("client_secret", secret.clone());
    let headers = new Headers();
    headers.set("accept", "application/json");
    const url = this.#options.provider.tokenEndpoint.clone();
    const text = await __oauthPost(url, headers, body);
    return __oauthTokens(text);
  }
}

async function __oauthPost(
  url: string,
  headers: Headers,
  body: URLSearchParams,
): Promise<[i64, string]> throws OAuthError {
  try {
    const res = await fetch(url, {
      method: "POST",
      headers: headers,
      body: body,
    });
    const status = res.status;
    const text = await res.text();
    return [status, text];
  } catch (e) {
    throw new OAuthError("network", "the token request failed: " + e.message);
  }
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

// The token endpoint's answer, a JSON object, as tokens or the error it gives.
function __oauthTokens(answer: [i64, string]): OAuthTokens throws OAuthError {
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
  return {
    accessToken: access,
    tokenType: r.token_type ?? "bearer",
    expiresAt: expires !== null ? Date.now() + expires * 1000 : null,
    refreshToken: r.refresh_token,
    scope: r.scope,
    idToken: r.id_token,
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
