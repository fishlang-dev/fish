import { randomBytes, sha256 } from "std:crypto";

// An OAuth 2.0 client for the authorization code flow, as RFC 6749 has it with RFC 7636's PKCE
// (S256) and a state value checked on the way back, plus refreshing an access token.

// An authorization server's endpoints, and the scopes asked for when none are given.
export type OAuthProvider = { authorizationEndpoint: string; tokenEndpoint: string; scopes?: string[] };

// GitHub's and Google's endpoints. GitHub's tokens don't expire unless the app opts in, and
// Google gives a refresh token only to a request with accessType "offline".
export const github: OAuthProvider = { authorizationEndpoint: "https://github.com/login/oauth/authorize", tokenEndpoint: "https://github.com/login/oauth/access_token", scopes: ["read:user"] };
export const google: OAuthProvider = { authorizationEndpoint: "https://accounts.google.com/o/oauth2/v2/auth", tokenEndpoint: "https://oauth2.googleapis.com/token", scopes: ["openid", "email", "profile"] };

// clientSecret is left out for a public client, such as a CLI, which PKCE alone protects.
export type OAuthClientOptions = { provider: OAuthProvider; clientId: string; clientSecret?: string; redirectUri: string };
// scopes replace the provider's; params are added to the URL as given, such as
// { access_type: "offline", prompt: "consent" } for Google.
export type AuthorizeOptions = { scopes?: string[]; params?: Record<string, string> };
// What to send the user to, and what to keep, in their session, until they come back: the state
// the callback must carry, and the PKCE verifier the code is exchanged with.
export type AuthorizationRequest = { url: string; state: string; codeVerifier: string };
// expiresAt is when the access token expires, in milliseconds since the epoch, or null when the
// server didn't say; refreshToken, scope and idToken are null when the server sent none.
export type OAuthTokens = { accessToken: string; tokenType: string; expiresAt: i64 | null; refreshToken: string | null; scope: string | null; idToken: string | null };

// Why a step of the flow failed, with a code: "state" for a callback whose state doesn't match,
// "denied" for an error the server sent back in the callback, "callback" for one with no code,
// "token" for a token request the server refused, with its error, or "network" for one that
// couldn't be made.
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
    const challenge = sha256(verifier).toBase64({ alphabet: "base64url", omitPadding: true });
    let query = new URLSearchParams();
    query.set("response_type", "code");
    query.set("client_id", this.#options.clientId.clone());
    query.set("redirect_uri", this.#options.redirectUri.clone());
    let scopes: string[] = [];
    if (options !== null && options.scopes !== null) scopes = options.scopes!.clone();
    else if (this.#options.provider.scopes !== null) scopes = this.#options.provider.scopes!.clone();
    if (scopes.length > 0) query.set("scope", scopes.join(" "));
    query.set("state", state.clone());
    query.set("code_challenge", challenge);
    query.set("code_challenge_method", "S256");
    const params = options?.params;
    if (params !== null) for (const name of Object.keys(params)) query.set(name, params[name]!);
    const base = this.#options.provider.authorizationEndpoint;
    return { url: base + (base.includes("?") ? "&" : "?") + query.toString(), state: state, codeVerifier: verifier };
  }

  // The tokens for the redirect URL the user came back to, once its state matches the one kept
  // with the request: its code exchanged with the kept verifier.
  async callback(url: string, pending: Ref<AuthorizationRequest>): Promise<OAuthTokens> throws OAuthError {
    let back: URL | null = null;
    try {
      back = new URL(url);
    } catch (e) {
      throw new OAuthError("callback", "the callback '" + url + "' isn't a URL");
    }
    const query = back!.searchParams;
    const state = query.get("state") ?? "";
    if (!__oauthSame(state, pending.state)) throw new OAuthError("state", "the callback's state doesn't match the one sent, so it may not come from this user's request");
    const error = query.get("error");
    if (error !== null) throw new OAuthError("denied", "the authorization server refused: " + error + (query.has("error_description") ? ": " + query.get("error_description")! : ""));
    const code = query.get("code");
    if (code === null) throw new OAuthError("callback", "the callback has no code");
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
  async __oauthToken(form: URLSearchParams): Promise<OAuthTokens> throws OAuthError {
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

async function __oauthPost(url: string, headers: Headers, body: URLSearchParams): Promise<[i64, string]> throws OAuthError {
  try {
    const res = await fetch(url, { method: "POST", headers: headers, body: body });
    const status = res.status;
    const text = await res.text();
    return [status, text];
  } catch (e) {
    throw new OAuthError("network", "the token request failed: " + e.message);
  }
}

type __oauthReply = { access_token?: string; token_type?: string; expires_in?: i64; refresh_token?: string; scope?: string; id_token?: string; error?: string; error_description?: string };

// The token endpoint's answer, a JSON object, as tokens or the error it gives.
function __oauthTokens(answer: [i64, string]): OAuthTokens throws OAuthError {
  const [status, text] = answer;
  let reply: __oauthReply | null = null;
  try {
    reply = JSON.parse<__oauthReply>(text);
  } catch (e) {
    throw new OAuthError("token", "the token endpoint answered " + String(status) + " with something that isn't a JSON object");
  }
  const r = reply!;
  const error = r.error;
  if (error !== null) throw new OAuthError("token", "the token endpoint refused: " + error + (r.error_description !== null ? ": " + r.error_description! : ""));
  const access = r.access_token;
  if (status !== 200 || access === null) throw new OAuthError("token", "the token endpoint answered " + String(status) + " with no access token");
  const expires = r.expires_in;
  return { accessToken: access, tokenType: r.token_type ?? "bearer", expiresAt: expires !== null ? Date.now() + expires * 1000 : null, refreshToken: r.refresh_token, scope: r.scope, idToken: r.id_token };
}

// 32 random bytes in base64url: 43 characters, as RFC 7636 asks of a verifier.
function __oauthRandom(): string {
  return randomBytes(32).toBase64({ alphabet: "base64url", omitPadding: true });
}

// Whether two strings are equal, every character compared.
function __oauthSame(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let differ: i64 = 0;
  for (let i = 0; i < a.length; i++) differ = differ | ((a.charCodeAt(i) as i64) ^ (b.charCodeAt(i) as i64));
  return differ === 0;
}
