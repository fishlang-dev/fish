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
// case: oidc_id_tokens
// expect: true true
// expect: u1 a@b.c n1
// expect: gold
// expect: u2 1
// expect: u3 1
// expect: idToken the ID token was refused: the token isn't for the audience 'other'
// expect: idToken the ID token's nonce isn't the one sent with the request
// expect: idToken the ID token was refused: the token wasn't issued by '<issuer>'
// A provider found by discovery, and ID tokens signed with RS256, ES256 and EdDSA verified
// against its JWKS, fetched once, as the standard claims or a program's own type; a token for
// another audience, with another nonce or from another issuer is refused.
import { OAuthClient, OAuthError, discover, verifyIdToken, type IdTokenClaims } from "std:oauth";
import { signJwt, JwtError } from "std:auth";
import { generateKeyPairSync } from "std:crypto";
const RSA_PRIVATE = `-----BEGIN PRIVATE KEY-----
MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQC4MFGGf25RyVVi
/LQvKCoBO+VtWFYpVjJt0rhQCBPeLEHUkQypDrk8dotJc8NNEaWUceWGK0IIZDPr
gzPYoUMlDTQHNZ6r82+usznGap6EtuCSvsIhBBBgmT0W1LDuRLpa3nCoZ4+VwYwN
/RCMxIt8IKjucRA3hStcVvYkJEQNFVd7q++owiCrt8DXLh/w3Q+rAbGVAj5k1DHt
Nq7b+j2yLdnkEkaFa9tNFeJ6cd4h9G5l44NJ9kARIhYBbr7uguNTI2BomoJ0ybgs
qtiyUb55M9r4hB+ehmdtPvNvzYWqovcwexdzG/uaOb9nTaxLM1xfwhpBiI3hoSxS
ROpW7cqFAgMBAAECggEAFqmtUkr6KDqJVM9qnTXIK1QzF8frfBUUyeIIVyKTTT4t
UGoTgHalEJ02aLCDeodeE/yKpP5MFuu7XrJLTg+TiyrLeMqebiJbHsgDJxiFzicR
TUUG7liJalVYiKddaMfQlS8y9emeJ2tD4BG/+E4Tqo97MbF8MRSj3+38RbinneNJ
K2CaG4MV0nlWtppjZPLHO/wEid4W7tJIManhP6aKsxRGBauoF/cYi1dysGON7JtX
HYPxERxrorMdbryG9ZICcajbqP6o7c92EtjlH40M43Yty/u3hPWo1tMDTZkNxUnU
B6ig+tOrX7FT5b5PzFXqTHveHOHQyINaY/onWkvToQKBgQD48jtZm8X3rhPMMOZE
hKzM9VrU5JNTwlM7gDMd2gGNE5v98bISpNC9Hq5JuD7mVthpLJhR4agLw66xzO5H
Okch4a02ttkKx1b3zzIMk5AmtzVu7ThRwsDxVZ1nHvIlsuEJkKbgpskfrMRbO+Kj
JbOPUQRG2COSw39EKtUdOliLpQKBgQC9aFvU/lXoALT1S1SIPiBFKWCnHqejkGCY
lVieliY8W6XdUE01pLWMByZU8bd2TNXSGY2GmVC6chxQJ1P94zxh1vJ7YlSV6Nmz
5w52LsRfYfT8J5D/JeciqWLkLh1HJYqhdKnyShvJmyHUjUF6QaTkpBD101IWEYRB
FTRgTuuNYQKBgQChjYEae86TFzLd1fX5DSiesbLKabN6LaeZ+24wtyM+jDU1LT5k
fvS/ZkOwr5KSJFW4myoWKRzG1axu0hDnxFgZEr03vp1HM2mq05klNDXeChLw850S
4hIYC3lkTF7UPCtx65+ANnxaw+GBW3GOco7+OJNP7j/XpGrYr/sxRoXjyQKBgHUN
56LsQ78LoMnvciB49IyJk9f0U/n7ohbqRUhM1vh6UzlBBVZfomsViBT7BTyxI3ui
mxpR6dgv6VuH0pqXMpvssRKbpFa4/sH1y7QyFt4ztamX8j4c+IktUZZfAW0UwGYj
qVu5fQ7NNs0bNxoNM5Cx7GFf5d0Jmkh2iFX0sBJBAoGBAJInvYB3c1cWtBtrgyaW
gXV5szYFUicEhUn+wI/1F60IOdbZw7JMf5CLjhi7c4zcRVeRL/uIU5XQVLFWI+L9
PuLrgGIA6w4GDvL2Tr9bc9bEgXpnn0IGQ2flNm5ml5KxLvqiM5sB1erQ/sdo3A2s
tQT+KN3Od8nSPVYb5bQePz1l
-----END PRIVATE KEY-----
`;
type Mine = { sub: string; email: string; tier: string };
async function main(): Promise<void> throws OAuthError | JwtError {
  const found = shared({ port: new Atomic(0), jwks: new Atomic(0) });
  const seen = found.clone();
  const counted = found.clone();
  const told = found.clone();
  const ec = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const ecJwk = ec.publicKey.export({ format: "jwk" });
  const ecPem = ec.privateKey.export({ format: "pem" });
  const ed = generateKeyPairSync("ed25519");
  const edJwk = ed.publicKey.export({ format: "jwk" });
  const edPem = ed.privateKey.export({ format: "pem" });
  const ex = edJwk.x.clone();
  const x = ecJwk.x.clone();
  const y = ecJwk.y!.clone();
  let app = new Router();
  app.get("/.well-known/openid-configuration", async (req) => {
    const base = "http://127.0.0.1:" + String(told.port.load());
    return Response.json({ issuer: base, authorization_endpoint: base + "/authorize", token_endpoint: base + "/token", jwks_uri: base + "/jwks" });
  });
  app.get("/jwks", async (req) => {
    counted.jwks.add(1);
    return Response.json({ keys: [{ kty: "RSA", kid: "r1", use: "sig", n: "uDBRhn9uUclVYvy0LygqATvlbVhWKVYybdK4UAgT3ixB1JEMqQ65PHaLSXPDTRGllHHlhitCCGQz64Mz2KFDJQ00BzWeq_NvrrM5xmqehLbgkr7CIQQQYJk9FtSw7kS6Wt5wqGePlcGMDf0QjMSLfCCo7nEQN4UrXFb2JCREDRVXe6vvqMIgq7fA1y4f8N0PqwGxlQI-ZNQx7Tau2_o9si3Z5BJGhWvbTRXienHeIfRuZeODSfZAESIWAW6-7oLjUyNgaJqCdMm4LKrYslG-eTPa-IQfnoZnbT7zb82FqqL3MHsXcxv7mjm_Z02sSzNcX8IaQYiN4aEsUkTqVu3KhQ", e: "AQAB" }, { kty: "EC", kid: "e1", crv: "P-256", x: x.clone(), y: y.clone() }, { kty: "OKP", kid: "d1", crv: "Ed25519", x: ex.clone() }] });
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  const provider = await discover(base);
  console.log(provider.issuer === base, provider.jwksUri === base + "/jwks");
  const token = signJwt({ iss: base, sub: "u1", aud: "client1", email: "a@b.c", tier: "gold", nonce: "n1" }, RSA_PRIVATE, { alg: "RS256", expiresIn: 60 });
  const claims = await verifyIdToken<IdTokenClaims>(token, provider, { audience: "client1", nonce: "n1" });
  console.log(claims.sub, claims.email, claims.nonce);
  const mine = await verifyIdToken<Mine>(token, provider, { audience: "client1" });
  console.log(mine.tier);
  const esToken = signJwt({ iss: base, sub: "u2", aud: "client1" }, ecPem, { alg: "ES256", expiresIn: 60 });
  console.log((await verifyIdToken<IdTokenClaims>(esToken, provider, { audience: "client1" })).sub, found.jwks.load());
  const edToken = signJwt({ iss: base, sub: "u3", aud: "client1" }, edPem, { alg: "EdDSA", expiresIn: 60 });
  console.log((await verifyIdToken<IdTokenClaims>(edToken, provider, { audience: "client1" })).sub, found.jwks.load());
  const cases: [string, string, string][] = [[token.clone(), "other", ""], [token.clone(), "client1", "n2"], [signJwt({ iss: "http://evil", sub: "u1", aud: "client1" }, RSA_PRIVATE, { alg: "RS256" }), "client1", ""]];
  for (const [t, aud, nonce] of cases) {
    try {
      if (nonce.length > 0) await verifyIdToken<IdTokenClaims>(t, provider, { audience: aud, nonce: nonce });
      else await verifyIdToken<IdTokenClaims>(t, provider, { audience: aud });
    } catch (e) {
      console.log(e.code, e.message.replace(base, "<issuer>"));
    }
  }
}

// case: oidc_discovery_and_jwks_negative
// expect: bad issuer discovery
// expect: enc use idToken
// expect: unknown kid idToken true
// Negative OIDC checks: discovery issuer mismatch, JWKS key with use="enc" ignored, and
// validly signed token with unknown kid in JWT header refused.
import { OAuthError, discover, verifyIdToken, type IdTokenClaims } from "std:oauth";
import { signJwt, JwtError } from "std:auth";
import { generateKeyPairSync, sign } from "std:crypto";

async function main(): Promise<void> throws OAuthError | JwtError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const told1 = found.clone();
  const told2 = found.clone();
  const told3 = found.clone();
  const ec = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const ecJwk = ec.publicKey.export({ format: "jwk" });
  const ecPem = ec.privateKey.export({ format: "pem" });
  const x = ecJwk.x.clone();
  const y = ecJwk.y!.clone();
  const ed = generateKeyPairSync("ed25519");
  const edJwk = ed.publicKey.export({ format: "jwk" });
  const edX = edJwk.x.clone();

  let app = new Router();
  app.get("/bad/.well-known/openid-configuration", async (_req) => {
    const base = "http://127.0.0.1:" + String(told1.port.load());
    return Response.json({
      issuer: "http://wrong-issuer.example",
      authorization_endpoint: base + "/authorize",
      token_endpoint: base + "/token",
      jwks_uri: base + "/jwks-enc",
    });
  });
  app.get("/enc/.well-known/openid-configuration", async (_req) => {
    const base = "http://127.0.0.1:" + String(told2.port.load());
    return Response.json({
      issuer: base + "/enc",
      authorization_endpoint: base + "/authorize",
      token_endpoint: base + "/token",
      jwks_uri: base + "/jwks-enc",
    });
  });
  app.get("/jwks-enc", async (_req) => {
    return Response.json({
      keys: [{ kty: "EC", kid: "e1", use: "enc", crv: "P-256", x: x.clone(), y: y.clone() }],
    });
  });
  app.get("/kid/.well-known/openid-configuration", async (_req) => {
    const base = "http://127.0.0.1:" + String(told3.port.load());
    return Response.json({
      issuer: base + "/kid",
      authorization_endpoint: base + "/authorize",
      token_endpoint: base + "/token",
      jwks_uri: base + "/jwks-kid",
    });
  });
  app.get("/jwks-kid", async (_req) => {
    return Response.json({
      keys: [{ kty: "OKP", kid: "k1", use: "sig", crv: "Ed25519", x: edX.clone() }],
    });
  });

  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());

  try {
    await discover(base + "/bad");
    console.log("bad issuer accepted");
  } catch (e) {
    console.log("bad issuer", e.code);
  }

  const encProv = await discover(base + "/enc");
  const encTok = signJwt({ iss: base + "/enc", sub: "u1", aud: "c1" }, ecPem.clone(), { alg: "ES256", expiresIn: 60 });
  try {
    await verifyIdToken<IdTokenClaims>(encTok, encProv, { audience: "c1" });
    console.log("enc use accepted");
  } catch (e) {
    console.log("enc use", e.code);
  }

  // Construct a validly signed EdDSA token carrying kid="missing" so it only fails on kid lookup.
  const kidProv = await discover(base + "/kid");
  const head = Buffer.from('{"alg":"EdDSA","typ":"JWT","kid":"missing"}').toString("base64url");
  const exp = Date.now() / 1000 + 60;
  const body = Buffer.from(JSON.stringify({ iss: base + "/kid", sub: "u1", aud: "c1", exp })).toString("base64url");
  const input = head + "." + body;
  const sig = sign(null, Buffer.from(input), ed.privateKey).toString("base64url");
  const kidTok = input + "." + sig;
  try {
    await verifyIdToken<IdTokenClaims>(kidTok, kidProv, { audience: "c1" });
    console.log("unknown kid accepted");
  } catch (e) {
    console.log("unknown kid", e.code, e.message.includes("with kid 'missing'"));
  }
}
