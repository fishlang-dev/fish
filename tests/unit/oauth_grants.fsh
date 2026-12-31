// Unit tests for OAuth 2.0 client credentials grant (with caching, proactive renewal,
// and single-flight deduplication) and RFC 8628 device authorization grant in std:oauth.
import {
  OAuthClient,
  OAuthError,
  github,
  google,
  type DeviceAuthorization,
} from "../../src/std/modules/oauth.fsh";
import { same } from "./support.fsh";

type StrBox = { val: string };

async function attemptClientCredentials(
  c: Ref<OAuthClient>,
): Promise<string> {
  try {
    await c.clientCredentials();
    return "ok";
  } catch (e) {
    return e.code;
  }
}

async function attemptClientCredentialsToken(
  c: Ref<OAuthClient>,
): Promise<string> {
  try {
    const t = await c.clientCredentials();
    return t.accessToken;
  } catch (e) {
    return "ERR:" + e.code;
  }
}

async function attemptClientCredentialsWithSignal(
  c: Ref<OAuthClient>,
  sig: AbortSignal,
): Promise<string> {
  try {
    const t = await c.clientCredentials({ signal: sig });
    return t.accessToken;
  } catch (e) {
    return "ERR:" + e.code;
  }
}

async function delayedClientCredentialsToken(
  c: Ref<OAuthClient>,
  delayMs: i64,
): Promise<string> {
  await sleep(delayMs);
  return await attemptClientCredentialsToken(c);
}

async function delayedClearTokenCache(
  c: Ref<OAuthClient>,
  gate: Channel<boolean>,
  delayMs: i64,
): Promise<string> {
  await sleep(delayMs);
  c.clearTokenCache();
  gate.close();
  return "cleared";
}

async function startServer(app: Router): Promise<HttpServer> {
  try {
    return await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  } catch (e) {
    assert(false, e.message);
    unreachable();
  }
}

async function stopServer(srv: Mut<HttpServer>): Promise<void> {
  srv.stop();
  await srv.finished;
}

test("client credentials fetches, caches, separates scopes/audiences, and supports basic auth", async () => {
  const state = shared({
    calls: new Atomic(0),
    lastGrant: new Lock<StrBox>({ val: "" }),
    lastScope: new Lock<StrBox>({ val: "" }),
    lastAudience: new Lock<StrBox>({ val: "" }),
    lastAuth: new Lock<StrBox>({ val: "" }),
  });
  const srvState = state.clone();
  let app = new Router();
  app.post("/token", async (req) => {
    const n = srvState.calls.add(1) + 1;
    const form = new URLSearchParams(await req.text());
    const grant = form.get("grant_type") ?? "";
    const scope = form.get("scope") ?? "";
    const aud = form.get("audience") ?? "";
    const auth = req.headers.get("authorization") ?? "";
    srvState.lastGrant.update((b) => {
      b.val = grant.clone();
    });
    srvState.lastScope.update((b) => {
      b.val = scope.clone();
    });
    srvState.lastAudience.update((b) => {
      b.val = aud.clone();
    });
    srvState.lastAuth.update((b) => {
      b.val = auth.clone();
    });
    return Response.json({
      access_token: "tok-" + String(n) + "-" + scope + "-" + aud,
      token_type: "Bearer",
      expires_in: 3600,
      scope: scope,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);

  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "svc-1",
    clientSecret: "sec-1",
  });

  try {
    // First call fetches from server.
    const t1 = await client.clientCredentials({
      scopes: ["read", "write"],
      audience: "https://api.example",
    });
    same(t1.accessToken, "tok-1-read write-https://api.example", "first token");
    assert(state.calls.load() === 1, "one request made");
    same(
      state.lastGrant.update((b) => b.val.clone()),
      "client_credentials",
      "grant_type",
    );
    same(
      state.lastScope.update((b) => b.val.clone()),
      "read write",
      "scope sent",
    );
    same(
      state.lastAudience.update((b) => b.val.clone()),
      "https://api.example",
      "audience sent",
    );

    // Second call with same scope and audience hits cache.
    const t2 = await client.clientCredentials({
      scopes: ["read", "write"],
      audience: "https://api.example",
    });
    same(t2.accessToken, t1.accessToken, "cached token returned");
    assert(state.calls.load() === 1, "no second request for cached key");

    // Distinct scope is cached separately.
    const t3 = await client.clientCredentials({
      scopes: ["admin"],
      audience: "https://api.example",
    });
    same(t3.accessToken, "tok-2-admin-https://api.example", "admin scope token");
    assert(state.calls.load() === 2, "second request for distinct scope");

    // Distinct audience is cached separately.
    const t4 = await client.clientCredentials({
      scopes: ["read", "write"],
      audience: "https://other.example",
    });
    same(
      t4.accessToken,
      "tok-3-read write-https://other.example",
      "other audience token",
    );
    assert(state.calls.load() === 3, "third request for distinct audience");

    // Original key is still cached.
    const t5 = await client.clientCredentials({
      scopes: ["read", "write"],
      audience: "https://api.example",
    });
    same(t5.accessToken, t1.accessToken, "original key still cached");
    assert(state.calls.load() === 3, "still 3 requests");

    // forceRefresh fetches a new token.
    const t6 = await client.clientCredentials({
      scopes: ["read", "write"],
      audience: "https://api.example",
      forceRefresh: true,
    });
    same(
      t6.accessToken,
      "tok-4-read write-https://api.example",
      "forceRefresh fetches fresh token",
    );
    assert(state.calls.load() === 4, "forceRefresh made a request");

    // Basic auth mode sends Authorization: Basic header.
    const basicClient = new OAuthClient({
      provider: { tokenEndpoint: base + "/token" },
      clientId: "svc-basic",
      clientSecret: "sec-basic",
      clientAuth: "basic",
    });
    await basicClient.clientCredentials({ scopes: ["ping"] });
    const expectedAuth =
      "Basic " + new TextEncoder().encode("svc-basic:sec-basic").toBase64();
    same(
      state.lastAuth.update((b) => b.val.clone()),
      expectedAuth,
      "HTTP Basic header sent",
    );
  } catch (e) {
    await stopServer(srv);
    throw new Error(e.code + ": " + e.message);
  }

  await stopServer(srv);
}, { leaks: false });

test("client credentials single-flight deduplicates 10 concurrent callers to 1 request", async () => {
  const calls = shared({ count: new Atomic(0) });
  const srvCalls = calls.clone();
  let app = new Router();
  app.post("/token", async (_req) => {
    const n = srvCalls.count.add(1) + 1;
    // Hold the request open briefly so all 10 concurrent callers pile onto the in-flight slot.
    await sleep(60);
    return Response.json({
      access_token: "sf-token-" + String(n),
      token_type: "Bearer",
      expires_in: 3600,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);

  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "sf-client",
    clientSecret: "sf-secret",
  });

  const fetchOne = async (): Promise<string> => {
    try {
      const t = await client.clientCredentials({ scopes: ["read"] });
      return t.accessToken;
    } catch (e) {
      return "ERR:" + e.code;
    }
  };

  let pending: Promise<string>[] = [];
  for (let i = 0; i < 10; i++) {
    pending.push(fetchOne());
  }
  const results = await Promise.all(pending);

  assert(results.length === 10, "all 10 callers resolved");
  assert(
    calls.count.load() === 1,
    "only 1 HTTP request sent for 10 concurrent callers",
  );
  for (const tok of results) {
    same(tok, "sf-token-1", "every caller received the same token");
  }

  await stopServer(srv);
}, { leaks: false });

test("client credentials proactively renews before expiry and retries cleanly after failure", async () => {
  const state = shared({
    calls: new Atomic(0),
    failNext: new Atomic(0),
  });
  const srvState = state.clone();
  let app = new Router();
  app.post("/token", async (_req) => {
    const n = srvState.calls.add(1) + 1;
    if (srvState.failNext.exchange(0) === 1) {
      await sleep(30);
      return Response.json(
        { error: "temporarily_unavailable", error_description: "try again" },
        { status: 503 },
      );
    }
    return Response.json({
      access_token: "renew-" + String(n),
      token_type: "Bearer",
      expires_in: 1,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);

  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "renew-client",
    clientSecret: "renew-secret",
  });

  try {
    // Initial fetch (expires_in = 1s -> default leeway capped at 500ms).
    const first = await client.clientCredentials();
    same(first.accessToken, "renew-1", "initial token");
    assert(state.calls.load() === 1, "1 call so far");

    // Immediately calling again within 500ms returns cached token.
    const cached = await client.clientCredentials();
    same(cached.accessToken, "renew-1", "cached within half-TTL leeway");
    assert(state.calls.load() === 1, "still 1 call");

    // Wait 600ms (> 500ms half-TTL leeway, < 1000ms actual expiry): triggers proactive renewal!
    await sleep(600);

    // Make the renewal fail first while 3 concurrent callers wait; all 3 must get the error
    // and NOT leave a stuck in-flight slot.
    state.failNext.store(1);
    const failResults = await Promise.all([
      attemptClientCredentials(client),
      attemptClientCredentials(client),
      attemptClientCredentials(client),
    ]);
    assert(state.calls.load() === 2, "failed renewal coalesced to 1 request");
    for (const code of failResults) {
      same(code, "token", "all waiting callers received OAuthError");
    }

    // Subsequent call after failure retries cleanly and succeeds.
    const recovered = await client.clientCredentials();
    same(recovered.accessToken, "renew-3", "retry succeeded after failed refresh");
    assert(state.calls.load() === 3, "retry sent fresh request");
  } catch (e) {
    await stopServer(srv);
    throw new Error(e.code + ": " + e.message);
  }

  await stopServer(srv);
}, { leaks: false });

test("device authorization parses RFC 8628 response and polls pending -> slow_down -> success", async () => {
  const state = shared({
    pollCount: new Atomic(0),
    pollTimes: new Lock<i64[]>([]),
    deviceScope: new Lock<StrBox>({ val: "" }),
    lastDeviceCode: new Lock<StrBox>({ val: "" }),
    lastGrantType: new Lock<StrBox>({ val: "" }),
  });
  const devSrvState = state.clone();
  const tokSrvState = state.clone();
  let app = new Router();

  app.post("/device", async (req) => {
    const form = new URLSearchParams(await req.text());
    const scope = form.get("scope") ?? "";
    devSrvState.deviceScope.update((b) => {
      b.val = scope.clone();
    });
    return Response.json({
      device_code: "dev-code-xyz",
      user_code: "WDJB-MJHT",
      verification_uri: "https://auth.example/device",
      verification_uri_complete: "https://auth.example/device?user_code=WDJB-MJHT",
      expires_in: 300,
    });
  });

  app.post("/token", async (req) => {
    const form = new URLSearchParams(await req.text());
    const gt = form.get("grant_type") ?? "";
    const dc = form.get("device_code") ?? "";
    tokSrvState.lastGrantType.update((b) => {
      b.val = gt.clone();
    });
    tokSrvState.lastDeviceCode.update((b) => {
      b.val = dc.clone();
    });
    const now = Date.now();
    tokSrvState.pollTimes.update((ts) => {
      ts.push(now);
    });
    const n = tokSrvState.pollCount.add(1) + 1;
    if (n === 1) {
      return Response.json({ error: "authorization_pending" }, { status: 400 });
    }
    if (n === 2) {
      return Response.json({ error: "slow_down" }, { status: 400 });
    }
    return Response.json({
      access_token: "cli-access-token",
      token_type: "Bearer",
      expires_in: 3600,
      refresh_token: "cli-refresh-token",
      scope: "repo read:user",
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);

  const client = new OAuthClient({
    provider: {
      tokenEndpoint: base + "/token",
      deviceAuthorizationEndpoint: base + "/device",
    },
    clientId: "cli-app",
  });

  try {
    const device = await client.startDeviceAuthorization({
      scopes: ["repo", "read:user"],
    });
    same(device.deviceCode, "dev-code-xyz", "deviceCode parsed");
    same(device.userCode, "WDJB-MJHT", "userCode parsed");
    same(
      device.verificationUri,
      "https://auth.example/device",
      "verificationUri parsed",
    );
    same(
      device.verificationUriComplete ?? "",
      "https://auth.example/device?user_code=WDJB-MJHT",
      "verificationUriComplete parsed",
    );
    assert(device.expiresIn === 300, "expiresIn parsed");
    assert(device.interval === 5, "default interval is 5s when omitted per RFC 8628");
    same(
      state.deviceScope.update((b) => b.val.clone()),
      "repo read:user",
      "scopes sent to device endpoint",
    );

    // Poll using fast intervals (40ms initial, +120ms on slow_down) to verify pace increase.
    const tokens = await client.pollDeviceToken(device, {
      intervalMs: 40,
      slowDownStepMs: 120,
    });
    same(tokens.accessToken, "cli-access-token", "device token received");
    same(tokens.refreshToken ?? "", "cli-refresh-token", "refresh token received");
    assert(
      state.pollCount.load() === 3,
      "polled 3 times (pending, slow_down, success)",
    );
    same(
      state.lastGrantType.update((b) => b.val.clone()),
      "urn:ietf:params:oauth:grant-type:device_code",
      "RFC 8628 grant_type sent",
    );
    same(
      state.lastDeviceCode.update((b) => b.val.clone()),
      "dev-code-xyz",
      "device_code sent",
    );

    const times = state.pollTimes.update((ts) => ts.slice());
    assert(times.length === 3, "3 poll timestamps recorded");
    const gap1 = times[1] - times[0];
    const gap2 = times[2] - times[1];
    assert(
      gap2 >= gap1 + 80,
      "slow_down must increase polling interval (gap1=" +
        String(gap1) +
        "ms, gap2=" +
        String(gap2) +
        "ms)",
    );

    // Verify presets carry deviceAuthorizationEndpoint.
    same(
      github.deviceAuthorizationEndpoint ?? "",
      "https://github.com/login/device/code",
      "github device endpoint",
    );
    same(
      google.deviceAuthorizationEndpoint ?? "",
      "https://oauth2.googleapis.com/device/code",
      "google device endpoint",
    );
  } catch (e) {
    await stopServer(srv);
    throw new Error(e.code + ": " + e.message);
  }

  await stopServer(srv);
}, { leaks: false });

test("deviceAuthorize convenience helper invokes onPrompt and returns tokens", async () => {
  let app = new Router();
  app.post("/device", async (_req) => {
    return Response.json({
      device_code: "dev-conv",
      user_code: "ABCD-1234",
      verification_uri: "https://auth.example/verify",
      expires_in: 60,
      interval: 1,
    });
  });
  app.post("/token", async (_req) => {
    return Response.json({
      access_token: "conv-token",
      token_type: "Bearer",
      expires_in: 120,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);
  const client = new OAuthClient({
    provider: {
      tokenEndpoint: base + "/token",
      deviceAuthorizationEndpoint: base + "/device",
    },
    clientId: "cli-conv",
  });

  try {
    let promptedCode = "";
    const tokens = await client.deviceAuthorize(
      (d) => {
        promptedCode = d.userCode.clone();
      },
      { intervalMs: 20 },
    );
    same(promptedCode, "ABCD-1234", "onPrompt received userCode");
    same(tokens.accessToken, "conv-token", "deviceAuthorize returned tokens");
  } catch (e) {
    await stopServer(srv);
    throw new Error(e.code + ": " + e.message);
  }

  await stopServer(srv);
}, { leaks: false });

test("device grant error paths: access_denied, expired_token, local deadline, and AbortSignal", async () => {
  const mode = shared({ kind: new Lock<StrBox>({ val: "access_denied" }) });
  const srvMode = mode.clone();
  let app = new Router();
  app.post("/token", async (_req) => {
    const k = srvMode.kind.update((b) => b.val.clone());
    if (k === "access_denied") {
      return Response.json(
        { error: "access_denied", error_description: "user clicked cancel" },
        { status: 400 },
      );
    }
    if (k === "expired_token") {
      return Response.json({ error: "expired_token" }, { status: 400 });
    }
    return Response.json({ error: "authorization_pending" }, { status: 400 });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);
  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "cli-err",
  });

  const makeDevice = (expiresInMs: i64): DeviceAuthorization => ({
    deviceCode: "dc-err",
    userCode: "ERR-0000",
    verificationUri: "https://auth.example/device",
    verificationUriComplete: null,
    expiresIn: 60,
    expiresAt: Date.now() + expiresInMs,
    interval: 1,
  });

  // 1. access_denied
  mode.kind.update((b) => {
    b.val = "access_denied";
  });
  const dev1 = makeDevice(10000);
  let errCode = "";
  try {
    await client.pollDeviceToken(dev1, { intervalMs: 20 });
  } catch (e) {
    errCode = e.code;
  }
  same(
    errCode,
    "access_denied",
    "access_denied throws OAuthError with code access_denied",
  );

  // 2. expired_token from server
  mode.kind.update((b) => {
    b.val = "expired_token";
  });
  const dev2 = makeDevice(10000);
  errCode = "";
  try {
    await client.pollDeviceToken(dev2, { intervalMs: 20 });
  } catch (e) {
    errCode = e.code;
  }
  same(
    errCode,
    "expired_token",
    "expired_token throws OAuthError with code expired_token",
  );

  // 3. Local deadline exceeded while authorization_pending
  mode.kind.update((b) => {
    b.val = "pending";
  });
  const dev3 = makeDevice(80);
  errCode = "";
  try {
    await client.pollDeviceToken(dev3, { intervalMs: 40 });
  } catch (e) {
    errCode = e.code;
  }
  same(errCode, "expired_token", "local deadline exceeded throws expired_token");

  // 4. AbortSignal cancels polling promptly
  const controller = new AbortController();
  const aborter = controller.clone();
  const abortTask = spawn(async () => {
    await sleep(60);
    aborter.abort();
  });
  const dev4 = makeDevice(30000);
  const t0 = Date.now();
  errCode = "";
  try {
    await client.pollDeviceToken(dev4, {
      signal: controller.signal,
      intervalMs: 5000,
    });
  } catch (e) {
    errCode = e.code;
  }
  await abortTask;
  const elapsed = Date.now() - t0;
  same(errCode, "aborted", "AbortSignal throws OAuthError with code aborted");
  assert(
    elapsed < 1000,
    "AbortSignal should cancel promptly, took " + String(elapsed) + "ms",
  );

  await stopServer(srv);
}, { leaks: false });

test("clearTokenCache invalidates in-flight request so stale token does not repopulate cache", async () => {
  const gate = new Channel<boolean>(1);
  const srvGate = gate.clone();
  const state = shared({ calls: new Atomic(0) });
  const srvState = state.clone();
  let app = new Router();
  app.post("/token", async (_req) => {
    const n = srvState.calls.add(1) + 1;
    if (n === 1) {
      await srvGate.receive();
    }
    return Response.json({
      access_token: "clear-tok-" + String(n),
      token_type: "Bearer",
      expires_in: 3600,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);
  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "clear-client",
    clientSecret: "clear-secret",
  });

  try {
    const [staleTok, _cleared] = await Promise.all([
      attemptClientCredentialsToken(client),
      delayedClearTokenCache(client, gate, 40),
    ]);
    same(staleTok, "clear-tok-1", "in-flight caller still receives its own response");

    // Cache must NOT have been repopulated with clear-tok-1; next call must fetch clear-tok-2.
    const fresh = await client.clientCredentials();
    same(fresh.accessToken, "clear-tok-2", "post-clear call fetches fresh token");
    assert(state.calls.load() === 2, "two token requests made");
  } catch (e) {
    await stopServer(srv);
    throw new Error(e.code + ": " + e.message);
  }

  await stopServer(srv);
}, { leaks: false });

test("authorize throws OAuthError when authorizationEndpoint is omitted", async () => {
  const client = new OAuthClient({
    provider: { tokenEndpoint: "https://auth.example/token" },
    clientId: "svc-only",
  });
  let errCode = "";
  try {
    client.authorize();
  } catch (e) {
    errCode = e.code;
  }
  same(errCode, "authorize", "missing authorizationEndpoint throws OAuthError");
});

test("leader AbortSignal cancels leader without poisoning concurrent non-aborted waiter", async () => {
  const state = shared({ calls: new Atomic(0) });
  const srvState = state.clone();
  let app = new Router();
  app.post("/token", async (_req) => {
    const n = srvState.calls.add(1) + 1;
    if (n === 1) {
      await sleep(300);
    }
    return Response.json({
      access_token: "leader-abort-tok-" + String(n),
      token_type: "Bearer",
      expires_in: 3600,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);
  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "abort-client",
    clientSecret: "abort-secret",
  });

  const controller = new AbortController();
  const aborter = controller.clone();
  const abortTask = spawn(async () => {
    await sleep(60);
    aborter.abort();
  });

  const [leaderRes, waiterRes] = await Promise.all([
    attemptClientCredentialsWithSignal(client, controller.signal),
    delayedClientCredentialsToken(client, 20),
  ]);
  await abortTask;

  same(leaderRes, "ERR:aborted", "aborted leader fails with aborted");
  same(
    waiterRes,
    "leader-abort-tok-2",
    "non-aborted waiter retries as new leader and succeeds",
  );
  assert(state.calls.load() === 2, "second request sent for non-aborted waiter");

  await stopServer(srv);
}, { leaks: false });

test("clientAuth basic encodes special characters per RFC 6749", async () => {
  const state = shared({ lastAuth: new Lock<StrBox>({ val: "" }) });
  const srvState = state.clone();
  let app = new Router();
  app.post("/token", async (req) => {
    const auth = req.headers.get("authorization") ?? "";
    srvState.lastAuth.update((b) => {
      b.val = auth.clone();
    });
    return Response.json({
      access_token: "basic-special-tok",
      token_type: "Bearer",
      expires_in: 3600,
    });
  });

  let srv = await startServer(app);
  const base = "http://127.0.0.1:" + String(srv.port);
  const client = new OAuthClient({
    provider: { tokenEndpoint: base + "/token" },
    clientId: "id with:space+100%",
    clientSecret: "sec:ret+val%20 !",
    clientAuth: "basic",
  });

  try {
    const tok = await client.clientCredentials();
    same(tok.accessToken, "basic-special-tok", "token received");
    const expectedRaw =
      "id+with%3Aspace%2B100%25:sec%3Aret%2Bval%2520+%21";
    const expectedHeader =
      "Basic " + new TextEncoder().encode(expectedRaw).toBase64();
    same(
      state.lastAuth.update((b) => b.val.clone()),
      expectedHeader,
      "Basic header encodes spaces, colons, plus, and percent per form-urlencoded",
    );
  } catch (e) {
    await stopServer(srv);
    throw new Error(e.code + ": " + e.message);
  }

  await stopServer(srv);
}, { leaks: false });
