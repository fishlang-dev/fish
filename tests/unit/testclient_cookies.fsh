// End-to-end tests for std:testclient cookie jar support, compiled via src/ and
// executed under FISH_LEAKS=1 with no TCP ports bound.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-tc-cookies-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    const status = ran.status ?? -1;
    assert(status === 0, `${name} exit=${String(status)} stderr=${err}`);
    same(err.trim(), "", `${name} leaks/stderr`);
    stdout = text(ran.stdout).trim();
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir.length > 0) rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test("cookies are off by default and when cookies: false", () => {
  const out = runCompiled(
    "cookies_off_default",
    `
import { testClient } from "std:testclient";

function makeApp(): Router {
  let app = new Router();
  app.post("/login", async (_req) => {
    let h = new Headers();
    h.append("set-cookie", "sid=abc123; Path=/; HttpOnly");
    return new Response("logged-in", { headers: h });
  });
  app.get("/me", async (req) => {
    return new Response(req.headers.get("cookie") ?? "(none)");
  });
  return app;
}

async function main(): Promise<void> {
  const c1 = testClient(makeApp());
  assert(c1.cookies === null, "default client.cookies should be null");
  assert(c1.cookieJar === null, "default client.cookieJar should be null");
  c1.clearCookies();
  await c1.post("/login");
  const r1 = await c1.get("/me");
  assert((await r1.text()) === "(none)", "default client must not send cookies");

  const c2 = testClient(makeApp(), { cookies: false });
  assert(c2.cookies === null, "cookies:false client.cookies should be null");
  assert(c2.cookieJar === null, "cookies:false client.cookieJar should be null");
  c2.clearCookies();
  await c2.post("/login");
  const r2 = await c2.get("/me");
  assert((await r2.text()) === "(none)", "cookies:false must not send cookies");

  console.log("ok");
}
`,
  );
  same(out, "ok", "cookies_off_default");
});

test("login, protected page, redirect Set-Cookie, and logout with cookies: true", () => {
  const out = runCompiled(
    "cookies_login_flow",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> {
  let app = new Router();
  app.post("/login", async (_req) => {
    let h = new Headers();
    h.append("set-cookie", "session=tok42; Path=/; HttpOnly; Max-Age=3600");
    return new Response("ok", { status: 200, headers: h });
  });
  app.get("/redirect-login", async (_req) => {
    let h = new Headers();
    h.set("location", "/dashboard");
    h.append("set-cookie", "flash=welcome; Path=/");
    return new Response("moved", { status: 302, headers: h });
  });
  app.get("/dashboard", async (req) => {
    const c = req.headers.get("cookie") ?? "";
    if (!c.includes("session=tok42")) {
      return new Response("unauthorized", { status: 401 });
    }
    return new Response("dashboard:" + c);
  });
  app.post("/logout", async (_req) => {
    let h = new Headers();
    h.append("set-cookie", "session=; Path=/; Max-Age=0");
    return new Response("bye", { headers: h });
  });

  const client = testClient(app, { cookies: true });

  // Before login: unauthorized.
  const before = await client.get("/dashboard");
  assert(before.status === 401, "expected 401 before login");

  // Login sets session cookie.
  const loginRes = await client.post("/login");
  assert(loginRes.status === 200, "expected 200 on login");

  // Redirect response also stores Set-Cookie in the jar.
  const redir = await client.get("/redirect-login");
  assert(redir.status === 302, "expected 302");
  const nextPath = redir.headers.get("location") ?? "";
  assert(nextPath === "/dashboard", "expected /dashboard location");

  // Protected page sees both session and flash cookies.
  const dash = await client.get(nextPath);
  assert(dash.status === 200, "expected 200 on dashboard");
  const body = await dash.text();
  assert(body === "dashboard:session=tok42; flash=welcome", "unexpected body: " + body);

  // Logout clears session cookie via Max-Age=0.
  await client.post("/logout");
  const after = await client.get("/dashboard");
  assert(after.status === 401, "expected 401 after logout");
  const remaining = client.cookies!.getCookieString("http://localhost/dashboard");
  assert(remaining === "flash=welcome", "expected only flash remaining, got: " + remaining);

  console.log("ok");
}
`,
  );
  same(out, "ok", "cookies_login_flow");
});

test("path, domain, Secure, and expiry rules match CookieJar", () => {
  const out = runCompiled(
    "cookies_jar_rules",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> {
  let app = new Router();
  app.get("/set", async (_req) => {
    let h = new Headers();
    h.append("set-cookie", "root=1; Path=/");
    h.append("set-cookie", "scoped=2; Path=/app");
    h.append("set-cookie", "sec=3; Path=/; Secure");
    h.append("set-cookie", "future=4; Path=/; Expires=Wed, 21 Oct 2099 07:28:00 GMT");
    h.append("set-cookie", "expired=5; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT");
    h.append("set-cookie", "neg=6; Path=/; Max-Age=-10");
    h.append("set-cookie", "wide=7; Path=/; Domain=.example.test");
    h.append("set-cookie", "foreign=8; Path=/; Domain=other.test");
    h.append("set-cookie", "tld=9; Path=/; Domain=test");
    return new Response("set", { headers: h });
  });
  app.get("/echo", async (req) => new Response(req.headers.get("cookie") ?? ""));
  app.get("/app/page", async (req) => new Response(req.headers.get("cookie") ?? ""));
  app.get("/app2/page", async (req) => new Response(req.headers.get("cookie") ?? ""));

  const client = testClient(app, { cookies: true });

  // Seed cookies from http://www.example.test/set.
  await client.fetch("http://www.example.test/set");

  // Root HTTP on www.example.test: root, future, wide (no scoped, no sec, no expired/neg/foreign/tld).
  const rRoot = await client.fetch("http://www.example.test/echo");
  const tRoot = await rRoot.text();
  assert(tRoot === "root=1; future=4; wide=7", "root http mismatch: " + tRoot);

  // Deeper path /app/page: longer path (/app) comes first.
  const rApp = await client.fetch("http://www.example.test/app/page");
  const tApp = await rApp.text();
  assert(tApp === "scoped=2; root=1; future=4; wide=7", "app path mismatch: " + tApp);

  // Sibling path /app2/page must NOT match Path=/app.
  const rApp2 = await client.fetch("http://www.example.test/app2/page");
  const tApp2 = await rApp2.text();
  assert(tApp2 === "root=1; future=4; wide=7", "app2 path mismatch: " + tApp2);

  // HTTPS on www.example.test includes Secure cookie.
  const rHttps = await client.fetch("https://www.example.test/echo");
  const tHttps = await rHttps.text();
  assert(tHttps === "root=1; sec=3; future=4; wide=7", "https mismatch: " + tHttps);

  // Subdomain sub.example.test receives Domain=.example.test only (not host-only cookies).
  const rSub = await client.fetch("http://sub.example.test/echo");
  const tSub = await rSub.text();
  assert(tSub === "wide=7", "subdomain mismatch: " + tSub);

  // Unrelated host receives nothing.
  const rOther = await client.fetch("http://other.test/echo");
  const tOther = await rOther.text();
  assert(tOther === "", "other host mismatch: " + tOther);

  console.log("ok");
}
`,
  );
  same(out, "ok", "cookies_jar_rules");
});

test("jar is readable, writable, and clearable via client.cookies, client.cookieJar, and clearCookies", () => {
  const out = runCompiled(
    "cookies_inspect_clear",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> {
  let app = new Router();
  app.get("/set", async (_req) => {
    let h = new Headers();
    h.append("set-cookie", "a=1; Path=/");
    h.append("set-cookie", "b=2; Path=/");
    return new Response("ok", { headers: h });
  });
  app.get("/echo", async (req) => new Response(req.headers.get("cookie") ?? ""));

  const client = testClient(app, { cookies: true });
  await client.get("/set");

  const jar = client.cookies!;
  const jarAlias = client.cookieJar!;
  assert(jar.getCookieString("http://localhost/") === "a=1; b=2", "jar read mismatch");
  assert(jarAlias.getCookieString("http://localhost/") === "a=1; b=2", "cookieJar alias mismatch");

  // Mutating through the exposed jar handle is visible to the client.
  jar.setCookie("c=3; Path=/", "http://localhost/");
  const r1 = await client.get("/echo");
  assert((await r1.text()) === "a=1; b=2; c=3", "mutated jar not reflected");

  // clearCookies() empties the shared jar.
  client.clearCookies();
  assert(jar.getCookieString("http://localhost/") === "", "jar not cleared");
  const r2 = await client.get("/echo");
  assert((await r2.text()) === "", "cleared cookies still sent");

  // jar.clear() also clears the client's jar.
  await client.get("/set");
  assert(jar.getCookieString("http://localhost/") === "a=1; b=2", "re-set mismatch");
  jar.clear();
  const r3 = await client.get("/echo");
  assert((await r3.text()) === "", "jar.clear() did not clear client");

  console.log("ok");
}
`,
  );
  same(out, "ok", "cookies_inspect_clear");
});

test("merging jar cookies with explicit Cookie header, WebSocket, and SSE", () => {
  const out = runCompiled(
    "cookies_merge_ws_sse",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.use(async (req, next) => {
    const isWs = req.path === "/ws";
    let res = await next(req);
    if (isWs) {
      res.headers.append("set-cookie", "ws_seen=yes; Path=/");
    }
    return res;
  });
  app.post("/login", async (_req) => {
    let h = new Headers();
    h.append("set-cookie", "sid=jar_sid; Path=/");
    h.append("set-cookie", "theme=dark; Path=/");
    return new Response("ok", { headers: h });
  });
  app.get("/echo", async (req) => new Response(req.headers.get("cookie") ?? ""));
  app.ws("/ws", async (ws, req) => {
    ws.send(req.headers.get("cookie") ?? "");
    ws.close(1000, "done");
  });
  app.get("/sse", async (req) => {
    const seen = req.headers.get("cookie") ?? "";
    const stream = new ReadableStream<u8[]>({
      start: (controller) => {
        controller.enqueue(new TextEncoder().encode("data: " + seen + "\\n\\n"));
        controller.close();
      },
    });
    let h = new Headers();
    h.set("content-type", "text/event-stream");
    h.append("set-cookie", "sse_seen=yes; Path=/");
    return new Response(stream, { status: 200, headers: h });
  });

  const client = testClient(app, { cookies: true });
  await client.post("/login");

  // Explicit header with a new cookie merges cleanly with jar cookies.
  const rAdd = await client.get("/echo", { headers: { cookie: "extra=1" } });
  const tAdd = await rAdd.text();
  assert(tAdd === "extra=1; sid=jar_sid; theme=dark", "merge add mismatch: " + tAdd);

  // Explicit header overriding an existing jar cookie does not duplicate its name.
  const rOverride = await client.get("/echo", { headers: { cookie: "sid=explicit_sid; extra=2" } });
  const tOverride = await rOverride.text();
  assert(tOverride === "sid=explicit_sid; extra=2; theme=dark", "merge override mismatch: " + tOverride);

  // WebSocket request receives jar cookies (and merges explicit Cookie header cleanly),
  // and captures Set-Cookie from the 101 upgrade response.
  const ws = await client.ws("/ws", { headers: { cookie: "ws_flag=1" } });
  const wsSeen = await ws.receiveText();
  assert(wsSeen === "ws_flag=1; sid=jar_sid; theme=dark", "ws cookie mismatch: " + wsSeen);
  await ws.close();

  const afterWs = client.cookies!.getCookieString("http://localhost/");
  assert(afterWs === "sid=jar_sid; theme=dark; ws_seen=yes", "ws Set-Cookie not stored: " + afterWs);

  // SSE request receives jar cookies AND captures Set-Cookie from the SSE response.
  const sse = await client.sse("/sse");
  const ev = await sse.next();
  assert(ev !== null && ev!.data === "sid=jar_sid; theme=dark; ws_seen=yes", "sse cookie mismatch");
  await sse.close();

  const afterSse = client.cookies!.getCookieString("http://localhost/");
  assert(afterSse === "sid=jar_sid; theme=dark; ws_seen=yes; sse_seen=yes", "sse Set-Cookie not stored: " + afterSse);

  console.log("ok");
}
`,
  );
  same(out, "ok", "cookies_merge_ws_sse");
});
