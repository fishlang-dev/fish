// case: oauth_code_flow
// expect: /authorize 43 43 true true
// expect: token authorization_code id1 s1 true application/json
// expect: at1 rt1 a b true
// expect: token refresh_token id1 s1 false application/json
// expect: at2 rt1
// expect: state the callback's state doesn't match the one sent, so it may not come from this user's request
// expect: denied the authorization server refused: access_denied
// expect: token authorization_code id1 s1 true application/json
// expect: token the token endpoint refused: invalid_grant: bad code
// expect: https://github.com/login/oauth/access_token https://accounts.google.com/o/oauth2/v2/auth
// The authorization code flow with PKCE against a fake authorization server: the URL to send the
// user to, the callback's code exchanged for tokens, a refresh, and each way a callback fails.
import { OAuthClient, OAuthError, github, google } from "std:oauth";
async function main(): Promise<void> throws OAuthError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.post("/token", async (req) => {
    const form = new URLSearchParams(await req.text());
    console.log("token", form.get("grant_type"), form.get("client_id"), form.get("client_secret"), form.has("code_verifier"), req.headers.get("accept"));
    if (form.get("grant_type") === "refresh_token") return Response.json({ access_token: "at2", token_type: "Bearer", expires_in: 60 });
    if (form.get("code") !== "good") return Response.json({ error: "invalid_grant", error_description: "bad code" }, { status: 400 });
    return Response.json({ access_token: "at1", token_type: "Bearer", expires_in: 3600, refresh_token: "rt1", scope: "a b" });
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  let client = new OAuthClient({ provider: { authorizationEndpoint: base + "/authorize", tokenEndpoint: base + "/token" }, clientId: "id1", clientSecret: "s1", redirectUri: "http://app/cb" });
  const req = client.authorize({ scopes: ["a", "b"] });
  console.log(req.url.split("?")[0].replace(base, ""), req.state.length, req.codeVerifier.length, req.url.includes("code_challenge_method=S256"), req.url.includes("scope=a+b"));
  const tokens = await client.callback("http://app/cb?code=good&state=" + req.state, req);
  console.log(tokens.accessToken, tokens.refreshToken, tokens.scope, tokens.expiresAt !== null);
  const again = await client.refresh("rt1");
  console.log(again.accessToken, again.refreshToken);
  for (const url of ["http://app/cb?code=good&state=wrong", "http://app/cb?error=access_denied&state=" + req.state, "http://app/cb?code=bad&state=" + req.state]) {
    try {
      await client.callback(url, req);
    } catch (e) {
      console.log(e.code, e.message);
    }
  }
  console.log(github.tokenEndpoint, google.authorizationEndpoint);
}
