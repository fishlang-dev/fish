// case: std_github
// Exercises std:github: RS256 App JWT signing and verification, cached installation tokens with
// concurrent deduplication, proactive renewal before expiry, 401 single-retry token refresh,
// typed JSON requests with query params and bodies, GitHubError secret scrubbing on 404/422,
// rate-limit 429 Retry-After retry and 403 exhaustion, RFC 5988 Link pagination across 3 pages,
// and refusal of path traversal, CRLF headers, cross-origin redirects, and cross-origin Link URLs.
// expect: jwt:ok
// expect: redact:ok
// expect: token_cache:ok
// expect: token_renew:ok
// expect: retry_401:ok
// expect: request_typed:ok
// expect: errors_404_422:ok
// expect: ratelimit_429:ok
// expect: ratelimit_403:ok
// expect: paginate:ok
// expect: security:ok
import { verifyJwt, JwtError } from "std:auth";
import { GitHubApp, GitHubError, type GitHubResponse } from "std:github";

// Ephemeral RSA-2048 keypair generated solely for this test; guards nothing.
const TEST_RSA_PRIVATE =
  "-----BEGIN PRIVATE KEY-----\nMIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDdJ1ZdKNPwciPg\nxRz5M6JL/94od6JuxzuLHX5vI8XZabCLFLTNuKX+A3sjGo12fkmQEVBZJzmQisZp\nsQZI3kG6Ny0jBIrU74dtKMVtqqkceBNvXOQFqvho2NelgBLskv4LV9surZr38x8C\nqgqGVvbm4bk13FUAb2w+kj3AD7BCfo2rVZ3ZPC3sSVJNZvx7asNyL+YLe4KScYN9\nAzNJTFulBIofFViwtVhls7hBNuoApyfV5qY+uB3+VM116M6o3/2B/4l0l19h8rht\nuCXvwt0WTZHFXzOsF/6v6wJxTCQxzSyYgMxviOJZ2lAReYoXx58yCJOQdPECTWYo\nZH/lU529AgMBAAECggEACYOtPAHLKG+Iqp1gUzpM868U3DHVa6WnoqMIsvhbhTB+\nV2VzJ9yXS5fTvt1gE6Z4PLn59nPxDo5h3d8vUYg6VKwWBYkm/eU2MtSLtd2fO+nQ\nkDxzVOkXmc8ma+jYJ5RlWJCVjesLHTq47VDqdgAczC8O3EnX4FZq1kBNZstl/l5F\n9xEIMovK/LZvqH0uLTRGdQTyLrwv4gMVwtzEZqFwfkJ8yFMk3wjtquStFHk91ffJ\nezNzTK1Au1CORj793w82jmpGK+SoC9cof8ieeZS9GRePUuqBWR64RzUga/JbMae9\npGjydeI9ZLlVPB/wZ98CVsjFqDj5RXPcEeEo4WBUUwKBgQD10Ex6I9TxWzrQ9eOw\nEbn2tQSy/YysJZjDnQA90GAHrYxsesAnxVHGRZo3u0mZ2t29oWP6kKM/EhQtUXv6\n7hDfgKvqcHliU01hNjG10YNP2zD8ZZPAvT5upViGMh/mpC890EGKFchdwwsksC7A\nDfFaaQhLppLxpHsHTl3udFnXswKBgQDmUW8rpWyLjxDsTn5KJ0cNimwlU+c+0qHW\nn9Dn/5amhxxRI/Qcs3oGRR0ACGrbLtrxcnwtu+xWrU326oSyIWaw5t/7+esOrAXH\n5nqQyWE4iIvoRfqMWDZ02rsyGt/eN1IugerUl+JE2nowGvRk0V6UheSAqWfU7Qp7\nBa2E0T78zwKBgQCJ8/i3o1xih7yegSDjM0+WcUjN2xYTlpYBUh9MkaETLgbc6pbk\nuwyFpZJDLMzFl9tSDT065el4AAFq3Ywi63B0vpW84Jp+4BlRMUT8sTRsoKsBO1CM\nnqhnGExyI7dbjVEl87aUdF0aodejI21ZQ3nsL34EVtuo2ZJiK0z0AkBZmQKBgQDE\n5oHAMqBlf13caA6XnpSkAt8J2n0rvC8XqXGTpXJJ0+BljfM4Rkff7F4qlQelcp1D\nJbj78FjQkUDCAySGlP+R5Q9AABzwYihfCa9m8ILpLfNOE+Vq7k8//29iGo+hDnJ3\nyCHWtjJ+4rjrP2AIgOX227DKPgnCgxQesG/zyF+tCQKBgFQnPL/3hKIldh8Y1+Ld\nPqk8BNXxDq7ZOOAhOzcLGQTmqqz+QQsFN8vjJcyjRvqlK5gqK1y4TqSJzK1B3Q0N\nHfSkq4Xlj516AdS1J/gnrP7ARwXDTQSyPZKnXDMQIaYT2F4bP1SzUl+oAt/9wuwB\nfbeGXPJ+AIOi4l51ieJMPsY2\n-----END PRIVATE KEY-----\n";
const TEST_RSA_PUBLIC =
  "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA3SdWXSjT8HIj4MUc+TOi\nS//eKHeibsc7ix1+byPF2WmwixS0zbil/gN7IxqNdn5JkBFQWSc5kIrGabEGSN5B\nujctIwSK1O+HbSjFbaqpHHgTb1zkBar4aNjXpYAS7JL+C1fbLq2a9/MfAqoKhlb2\n5uG5NdxVAG9sPpI9wA+wQn6Nq1Wd2Twt7ElSTWb8e2rDci/mC3uCknGDfQMzSUxb\npQSKHxVYsLVYZbO4QTbqAKcn1eamPrgd/lTNdejOqN/9gf+JdJdfYfK4bbgl78Ld\nFk2RxV8zrBf+r+sCcUwkMc0smIDMb4jiWdpQEXmKF8efMgiTkHTxAk1mKGR/5VOd\nvQIDAQAB\n-----END PUBLIC KEY-----\n";

type AppJwtClaims = {
  iss: string;
  iat: i64;
  exp: i64;
};

type CreateIssueBody = {
  title: string;
  body: string;
};

type Issue = {
  id: i64;
  title: string;
  state: string;
};

type PageItem = {
  id: i64;
  name: string;
};

async function main(): Promise<void> throws GitHubError | JwtError {
  const state = shared({
    port: new Atomic(0),
    tokenMintCount: new Atomic(0),
    shortMintCount: new Atomic(0),
    revokedMintCount: new Atomic(0),
    rateLimit429Hits: new Atomic(0),
    revoked401Hits: new Atomic(0),
  });

  const sPort = state.clone();
  const sMint = state.clone();
  const sShort = state.clone();
  const sRev = state.clone();
  const s429 = state.clone();
  const s401 = state.clone();
  const sBase = state.clone();

  let appRouter = new Router();

  // Installation token endpoint: verifies RS256 App JWT before minting.
  appRouter.post("/app/installations/:id/access_tokens", async (req) => {
    const auth = req.headers.get("authorization") ?? "";
    if (!auth.startsWith("Bearer ")) {
      return Response.json({ message: "missing bearer" }, { status: 401 });
    }
    const jwt = auth.slice(7);
    try {
      const claims = verifyJwt<AppJwtClaims>(jwt, TEST_RSA_PUBLIC, {
        algorithms: ["RS256"],
        issuer: "12345",
      });
      assert(claims.exp > claims.iat, "exp > iat");
    } catch (_e) {
      return Response.json({ message: "bad jwt" }, { status: 401 });
    }

    const id = req.params.id;
    if (id === "1001") {
      await sleep(15);
      const n = sMint.tokenMintCount.add(1) + 1;
      const expIso = new Date(Date.now() + 3_600_000).toISOString();
      return Response.json(
        { token: "ghs_install_1001_" + String(n), expires_at: expIso },
        { status: 201 },
      );
    }
    if (id === "1002") {
      const n = sShort.shortMintCount.add(1) + 1;
      // First token expires in 200ms (within 500ms renewMarginMs); second expires in 1h.
      const ttl = n === 1 ? 200 : 3_600_000;
      const expIso = new Date(Date.now() + ttl).toISOString();
      return Response.json(
        { token: "ghs_short_1002_" + String(n), expires_at: expIso },
        { status: 201 },
      );
    }
    if (id === "1003") {
      const n = sRev.revokedMintCount.add(1) + 1;
      const expIso = new Date(Date.now() + 3_600_000).toISOString();
      return Response.json(
        { token: "ghs_revoked_1003_" + String(n), expires_at: expIso },
        { status: 201 },
      );
    }
    return Response.json({ message: "Not Found" }, { status: 404 });
  });

  // Typed request endpoint checking standard headers, query params, and JSON body.
  appRouter.post("/repos/:owner/:repo/issues", async (req) => {
    const auth = req.headers.get("authorization") ?? "";
    const accept = req.headers.get("accept") ?? "";
    const ver = req.headers.get("x-github-api-version") ?? "";
    const ua = req.headers.get("user-agent") ?? "";
    const url = new URL(req.url);
    const label = url.searchParams.get("label") ?? "";
    const draft = url.searchParams.get("draft") ?? "";
    const payload = JSON.parse<CreateIssueBody>(await req.text());
    assert(
      auth.startsWith("Bearer ghs_install_1001_"),
      "expected install token",
    );
    assert(accept === "application/vnd.github+json", "expected github accept");
    assert(ver === "2022-11-28", "expected api version");
    assert(ua === "fish-test-app/1.0", "expected user-agent");
    assert(label === "bug" && draft === "false", "expected query params");
    let headers = new Headers();
    headers.set("content-type", "application/json");
    headers.set("x-ratelimit-limit", "5000");
    headers.set("x-ratelimit-remaining", "4999");
    headers.set("x-ratelimit-used", "1");
    headers.set("x-ratelimit-reset", String(Date.now() / 1000 + 3600));
    headers.set("x-github-request-id", "REQ-ISSUE-1");
    return new Response(
      JSON.stringify({
        id: 77,
        title: payload.title,
        state: "open",
      }),
      { status: 201, headers },
    );
  });

  // 401 retry endpoint: rejects token #1 with 401, accepts token #2.
  appRouter.get("/revoked-check", async (req) => {
    const auth = req.headers.get("authorization") ?? "";
    if (auth === "Bearer ghs_revoked_1003_1") {
      s401.revoked401Hits.add(1);
      return Response.json({ message: "Bad credentials" }, { status: 401 });
    }
    if (auth === "Bearer ghs_revoked_1003_2") {
      return Response.json({ id: 2, title: "refreshed", state: "ok" });
    }
    return Response.json({ message: "unexpected token" }, { status: 403 });
  });

  // 404 and 422 endpoints that intentionally try to echo the caller's token.
  appRouter.get("/missing", async (req) => {
    const auth = req.headers.get("authorization") ?? "";
    const tok = auth.startsWith("Bearer ") ? auth.slice(7) : "";
    let headers = new Headers();
    headers.set("content-type", "application/json");
    headers.set("x-github-request-id", "REQ-404");
    return new Response(
      JSON.stringify({
        message: "Not Found for " + tok,
        documentation_url: "https://docs.github.com/rest",
      }),
      { status: 404, headers },
    );
  });

  appRouter.post("/unprocessable", async (_req) => {
    let headers = new Headers();
    headers.set("content-type", "application/json");
    headers.set("x-github-request-id", "REQ-422");
    return new Response(
      JSON.stringify({
        message: "Validation Failed",
        documentation_url: "https://docs.github.com/rest/issues",
      }),
      { status: 422, headers },
    );
  });

  // Rate limit 429 with Retry-After: 0, then 200 on second attempt.
  appRouter.get("/rate-429", async (_req) => {
    const n = s429.rateLimit429Hits.add(1) + 1;
    if (n === 1) {
      let headers = new Headers();
      headers.set("content-type", "application/json");
      headers.set("retry-after", "0");
      headers.set("x-ratelimit-remaining", "0");
      return new Response(
        JSON.stringify({ message: "You have exceeded a secondary rate limit" }),
        { status: 429, headers },
      );
    }
    return Response.json({ id: 9, title: "after-429", state: "ok" });
  });

  // Primary rate limit 403 with remaining=0 and Retry-After exceeding maxRetryDelayMs.
  appRouter.get("/rate-403-exhausted", async (_req) => {
    let headers = new Headers();
    headers.set("content-type", "application/json");
    headers.set("x-ratelimit-limit", "5000");
    headers.set("x-ratelimit-remaining", "0");
    headers.set("retry-after", "120");
    headers.set("x-github-request-id", "REQ-RL-403");
    return new Response(
      JSON.stringify({ message: "API rate limit exceeded" }),
      { status: 403, headers },
    );
  });

  // 3-page pagination endpoint using RFC 5988 Link headers.
  appRouter.get("/items", async (req) => {
    const url = new URL(req.url);
    const page = url.searchParams.get("page") ?? "1";
    const base = "http://127.0.0.1:" + String(sBase.port.load());
    let headers = new Headers();
    headers.set("content-type", "application/json");
    if (page === "1") {
      headers.set(
        "link",
        "<" +
          base +
          '/items?page=2>; rel="next", <' +
          base +
          '/items?page=3>; rel="last"',
      );
      return new Response(
        JSON.stringify([
          { id: 1, name: "one" },
          { id: 2, name: "two" },
        ]),
        { status: 200, headers },
      );
    }
    if (page === "2") {
      headers.set(
        "link",
        "<" +
          base +
          '/items?page=1>; rel="prev", <' +
          base +
          '/items?page=3>; rel="next"',
      );
      return new Response(JSON.stringify([{ id: 3, name: "three" }]), {
        status: 200,
        headers,
      });
    }
    return new Response(
      JSON.stringify([
        { id: 4, name: "four" },
        { id: 5, name: "five" },
      ]),
      { status: 200, headers },
    );
  });

  // Malicious cross-origin Link header.
  appRouter.get("/evil-link", async (_req) => {
    let headers = new Headers();
    headers.set("content-type", "application/json");
    headers.set("link", '<https://evil.example/steal?page=2>; rel="next"');
    return new Response(JSON.stringify([{ id: 1, name: "bait" }]), {
      status: 200,
      headers,
    });
  });

  // Malicious cross-origin redirect.
  appRouter.get("/evil-redirect", async (_req) => {
    let headers = new Headers();
    headers.set("location", "https://evil.example/capture");
    return new Response("", { status: 302, headers });
  });

  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          sPort.port.store(info.port);
        },
      },
      appRouter.handler(),
    ),
  );
  while (state.port.load() === 0) await sleep(1);
  const apiUrl = "http://127.0.0.1:" + String(state.port.load());

  const ghApp = new GitHubApp({
    appId: 12345,
    privateKeyPem: TEST_RSA_PRIVATE,
    apiUrl: apiUrl,
    userAgent: "fish-test-app/1.0",
    renewMarginMs: 500,
    maxRateLimitRetries: 2,
    maxRetryDelayMs: 5_000,
  });

  // 1. App JWT signing & verification.
  const jwt = ghApp.signAppJwt();
  const verified = verifyJwt<AppJwtClaims>(jwt, TEST_RSA_PUBLIC, {
    algorithms: ["RS256"],
    issuer: "12345",
  });
  const nowSec = Date.now() / 1000;
  assert(
    verified.iss === "12345" &&
      verified.iat <= nowSec &&
      verified.exp > nowSec + 400 &&
      verified.exp <= nowSec + 600,
    "JWT claims out of expected range",
  );
  console.log("jwt:ok");

  // 2. Redaction in toString / __inspect.
  const install = ghApp.installation(1001);
  const appStr = ghApp.toString();
  const instStr = install.toString();
  assert(
    appStr === "GitHubApp(12345)" &&
      !appStr.includes("BEGIN PRIVATE KEY") &&
      instStr === "GitHubInstallationClient(1001)",
    "unexpected string representation",
  );
  console.log("redact:ok");

  // 3. Installation token caching + concurrent single-flight dedup.
  const [t1, t2, t3] = await Promise.all([
    ghApp.getInstallationToken(1001),
    ghApp.getInstallationToken(1001),
    install.getToken(),
  ]);
  assert(
    t1.token === "ghs_install_1001_1" &&
      t2.token === t1.token &&
      t3.token === t1.token &&
      state.tokenMintCount.load() === 1,
    "expected single installation token mint across concurrent callers",
  );
  console.log("token_cache:ok");

  // 4. Proactive renewal before expiry (within renewMarginMs = 500ms).
  const s1 = await ghApp.getInstallationToken(1002);
  const s2 = await ghApp.getInstallationToken(1002);
  assert(
    s1.token === "ghs_short_1002_1" &&
      s2.token === "ghs_short_1002_2" &&
      state.shortMintCount.load() === 2,
    "expected expiring token to be renewed proactively",
  );
  const s3 = await ghApp.getInstallationToken(1002);
  assert(
    s3.token === "ghs_short_1002_2" && state.shortMintCount.load() === 2,
    "expected renewed token to stay cached",
  );
  console.log("token_renew:ok");

  // 5. 401 Unauthorized triggers single refresh and retry.
  const revClient = ghApp.installation(1003);
  const revRes = await revClient.request<Issue>("GET", "/revoked-check");
  assert(
    revRes.status === 200 &&
      revRes.data.title === "refreshed" &&
      state.revoked401Hits.load() === 1 &&
      state.revokedMintCount.load() === 2,
    "expected 401 single token refresh retry",
  );
  console.log("retry_401:ok");

  // 6. Typed request with query params and JSON body + rate-limit header parsing.
  const issueQuery: Record<string, string> = { label: "bug", draft: "false" };
  const created: GitHubResponse<Issue> = await install.request<
    Issue,
    CreateIssueBody
  >("POST", "/repos/fishlang/fish/issues", {
    query: issueQuery,
    body: { title: "Ship std:github", body: "Ready" },
  });
  assert(
    created.status === 201 &&
      created.data.id === 77 &&
      created.data.title === "Ship std:github" &&
      created.rateLimit.limit === 5000 &&
      created.rateLimit.remaining === 4999 &&
      created.rateLimit.used === 1 &&
      created.requestId === "REQ-ISSUE-1",
    "typed request response mismatch",
  );
  console.log("request_typed:ok");

  // 7. 404 and 422 GitHubError with zero secret/token leakage.
  let got404 = false;
  try {
    await install.request<Issue>("GET", "/missing");
  } catch (e) {
    got404 = true;
    assert(
      e.status === 404 &&
        e.requestId === "REQ-404" &&
        e.documentationUrl === "https://docs.github.com/rest" &&
        !e.message.includes("ghs_install_1001_1") &&
        !e.message.includes("BEGIN PRIVATE KEY"),
      "404 error fields or secret redaction failed: " + e.message,
    );
  }
  let got422 = false;
  try {
    await install.request<Issue, CreateIssueBody>("POST", "/unprocessable", {
      body: { title: "", body: "" },
    });
  } catch (e) {
    got422 = true;
    assert(
      e.status === 422 &&
        e.requestId === "REQ-422" &&
        e.message === "Validation Failed",
      "422 error fields mismatch",
    );
  }
  assert(got404 && got422, "expected 404 and 422 errors");
  console.log("errors_404_422:ok");

  // 8. Rate-limit 429 + Retry-After automatic retry.
  const rlRes = await install.request<Issue>("GET", "/rate-429");
  assert(
    rlRes.status === 200 &&
      rlRes.data.title === "after-429" &&
      state.rateLimit429Hits.load() === 2,
    "expected 429 Retry-After retry to succeed",
  );
  console.log("ratelimit_429:ok");

  // 9. Rate-limit 403 exceeding maxRetryDelayMs throws GitHubError("rate_limit").
  let got403Rl = false;
  try {
    await install.request<Issue>("GET", "/rate-403-exhausted");
  } catch (e) {
    got403Rl = true;
    assert(
      e.code === "rate_limit" &&
        e.status === 403 &&
        e.requestId === "REQ-RL-403" &&
        e.rateLimit !== null &&
        e.rateLimit!.remaining === 0 &&
        e.rateLimit!.retryAfter === 120,
      "expected rate_limit GitHubError on 403 exhaustion",
    );
  }
  assert(got403Rl, "expected 403 rate_limit error");
  console.log("ratelimit_403:ok");

  // 10. Pagination across 3 pages + cross-origin Link refusal.
  let pageSizes: i64[] = [];
  let names: string[] = [];
  for await (const page of install.paginate<PageItem>("/items")) {
    pageSizes.push(page.length as i64);
    for (const item of page) names.push(item.name);
  }
  assert(
    pageSizes.length === 3 &&
      pageSizes[0] === 2 &&
      pageSizes[1] === 1 &&
      pageSizes[2] === 2 &&
      names.join(",") === "one,two,three,four,five",
    "pagination mismatch: " + names.join(","),
  );

  let refusedCrossOriginLink = false;
  try {
    for await (const _page of install.paginate<PageItem>("/evil-link")) {
      // page 1 yields, page 2 cross-origin Link must throw
    }
  } catch (e) {
    refusedCrossOriginLink =
      e.code === "invalid_request" && e.message.includes("cross-origin");
  }
  assert(refusedCrossOriginLink, "expected cross-origin Link URL refusal");
  console.log("paginate:ok");

  // 11. Security checks: traversal, protocol-relative, CRLF header, cross-origin redirect.
  let refusedTraversal = false;
  try {
    await install.request<Issue>("GET", "/repos/../secret");
  } catch (e) {
    refusedTraversal = e.code === "invalid_request";
  }
  let refusedProtoRel = false;
  try {
    await install.request<Issue>("GET", "//evil.example/steal");
  } catch (e) {
    refusedProtoRel = e.code === "invalid_request";
  }
  let refusedCrlf = false;
  const badHeaders: Record<string, string> = {
    "x-custom": "ok\r\nX-Injected: bad",
  };
  try {
    await install.request<Issue>("GET", "/items", {
      headers: badHeaders,
    });
  } catch (e) {
    refusedCrlf = e.code === "invalid_request";
  }
  let refusedRedirect = false;
  try {
    await install.request<Issue>("GET", "/evil-redirect");
  } catch (e) {
    refusedRedirect =
      e.code === "invalid_request" && e.message.includes("cross-origin");
  }
  assert(
    refusedTraversal && refusedProtoRel && refusedCrlf && refusedRedirect,
    "expected all security checks to reject",
  );
  console.log("security:ok");
}
