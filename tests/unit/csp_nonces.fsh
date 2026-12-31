// CSP nonces in std:security (securityHeaders({ nonce: true }), cspNonce(req), reportOnly)
// and std:httpcache refusing to cache any response carrying a CSP nonce.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

type RunResult = {
  status: i64;
  stdout: string;
  stderr: string;
};

function compileAndRun(name: string, src: string): RunResult {
  const dir = scratch(`fish-csp-nonces-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    return {
      status: ran.status ?? -1,
      stdout: decode(ran.stdout),
      stderr: decode(ran.stderr),
    };
  } finally {
    removed(dir);
  }
}

test(
  "securityHeaders({ nonce: true }), cspNonce(req), JSX rendering, reportOnly, and custom CSP",
  () => {
    const res = compileAndRun(
      "security_nonces",
      `
import {
  securityHeaders,
  securityHeaderList,
  cspNonce,
  DEFAULT_CSP,
} from "std:security";

function renderPage(nonce: string) {
  return (
    <html>
      <head>
        <style nonce={nonce}>{"body{color:black}"}</style>
      </head>
      <body>
        <script nonce={nonce}>{"window.__ok=1"}</script>
      </body>
    </html>
  );
}

async function main(): Promise<void> {
  // 1. Default nonce mode with JSX <script> and <style>, uniqueness, clone preservation, 404, and override.
  let app = new Router();
  app.use(securityHeaders({ nonce: true }));
  app.get("/page", async (req) => {
    const n = cspNonce(req);
    assert(n !== null, "cspNonce(req) must be non-null when nonce: true");
    const cloned = req.clone();
    assert(cspNonce(cloned) === n, "req.clone() must preserve cspNonce");
    return Response.html(renderPage(n));
  });
  app.get("/custom-header", async (_req) => {
    let r = new Response("ok");
    r.headers.set("content-security-policy", "default-src 'none'");
    return r;
  });

  const r1 = await app.handle(new Request("http://h/page"));
  const b1 = await r1.text();
  const csp1 = r1.headers.get("content-security-policy") ?? "";
  assert(
    r1.headers.get("content-security-policy-report-only") === null,
    "report-only header must not be set by default",
  );
  assert(
    !csp1.includes("'unsafe-inline'"),
    "default nonce CSP must not include 'unsafe-inline': " + csp1,
  );

  const r2 = await app.handle(new Request("http://h/page"));
  const b2 = await r2.text();
  const csp2 = r2.headers.get("content-security-policy") ?? "";

  const m1 = /<script nonce="([^"]+)">/.exec(b1);
  const m2 = /<script nonce="([^"]+)">/.exec(b2);
  assert(m1 !== null && m2 !== null, "JSX must render script nonce attribute");
  const n1 = m1 !== null ? m1[1] : "";
  const n2 = m2 !== null ? m2[1] : "";
  assert(
    /^[A-Za-z0-9+/]{22}==$/.test(n1),
    "nonce 1 must be 128-bit standard base64, got: " + n1,
  );
  assert(
    /^[A-Za-z0-9+/]{22}==$/.test(n2),
    "nonce 2 must be 128-bit standard base64, got: " + n2,
  );
  assert(n1 !== n2, "each request must get a distinct nonce");
  assert(
    csp1.includes("script-src 'self' 'nonce-" + n1 + "'"),
    "csp1 script-src must carry n1: " + csp1,
  );
  assert(
    csp1.includes("style-src 'self' https: 'nonce-" + n1 + "'"),
    "csp1 style-src must carry n1: " + csp1,
  );
  assert(
    b1.includes('<style nonce="' + n1 + '">'),
    "JSX style must carry n1: " + b1,
  );
  assert(
    csp2.includes("script-src 'self' 'nonce-" + n2 + "'"),
    "csp2 script-src must carry n2: " + csp2,
  );

  // 404 also gets a fresh nonce CSP header.
  const r404 = await app.handle(new Request("http://h/missing"));
  assert(r404.status === 404, "expected 404");
  const csp404 = r404.headers.get("content-security-policy") ?? "";
  assert(
    csp404.includes("'nonce-") && !csp404.includes(n1) && !csp404.includes(n2),
    "404 must get its own fresh nonce: " + csp404,
  );

  // Route-set CSP header is preserved.
  const rCustom = await app.handle(new Request("http://h/custom-header"));
  assert(
    rCustom.headers.get("content-security-policy") === "default-src 'none'",
    "route-set CSP must be preserved",
  );

  // 2. cspNonce(req) returns null when nonce: true is not active.
  const bare = new Request("http://h/");
  assert(cspNonce(bare) === null, "bare Request must have null cspNonce");

  let plainApp = new Router();
  plainApp.use(securityHeaders());
  plainApp.get("/", async (req) => {
    assert(cspNonce(req) === null, "default securityHeaders must have null cspNonce");
    return new Response("plain");
  });
  const rPlain = await plainApp.handle(new Request("http://h/"));
  assert(
    rPlain.headers.get("content-security-policy") === null,
    "default securityHeaders must not emit CSP",
  );

  // 3. reportOnly: true with and without nonce: true.
  let roNonceApp = new Router();
  roNonceApp.use(securityHeaders({ nonce: true, reportOnly: true }));
  roNonceApp.get("/", async (req) => new Response(cspNonce(req) ?? "MISSING"));

  const ro1 = await roNonceApp.handle(new Request("http://h/"));
  const roN1 = await ro1.text();
  const roHdr1 = ro1.headers.get("content-security-policy-report-only") ?? "";
  assert(
    ro1.headers.get("content-security-policy") === null,
    "reportOnly must not set enforcing CSP header",
  );
  assert(
    roHdr1.includes("script-src 'self' 'nonce-" + roN1 + "'"),
    "reportOnly header must contain nonce: " + roHdr1,
  );
  const ro2 = await roNonceApp.handle(new Request("http://h/"));
  const roN2 = await ro2.text();
  assert(roN1 !== roN2, "reportOnly nonces must be unique per request");

  let roStaticApp = new Router();
  roStaticApp.use(
    securityHeaders({
      contentSecurityPolicy: "default-src 'self'",
      reportOnly: true,
    }),
  );
  roStaticApp.get("/", async (req) => {
    assert(cspNonce(req) === null, "static reportOnly must have null cspNonce");
    return new Response("ok");
  });
  const roStatic = await roStaticApp.handle(new Request("http://h/"));
  assert(
    roStatic.headers.get("content-security-policy") === null,
    "static reportOnly must not set enforcing CSP header",
  );
  assert(
    roStatic.headers.get("content-security-policy-report-only") ===
      "default-src 'self'",
    "static reportOnly must set report-only CSP header",
  );

  let roDefaultApp = new Router();
  roDefaultApp.use(securityHeaders({ reportOnly: true }));
  roDefaultApp.get("/", async (_req) => new Response("ok"));
  const roDefault = await roDefaultApp.handle(new Request("http://h/"));
  assert(
    roDefault.headers.get("content-security-policy-report-only") === DEFAULT_CSP,
    "reportOnly without custom CSP must use DEFAULT_CSP",
  );

  const roList = securityHeaderList({
    hsts: false,
    noSniff: false,
    referrerPolicy: "",
    frameOptions: "",
    contentSecurityPolicy: "default-src 'none'",
    reportOnly: true,
  });
  assert(
    roList.length === 1 &&
      roList[0].name === "content-security-policy-report-only" &&
      roList[0].value === "default-src 'none'",
    "securityHeaderList must support reportOnly",
  );

  // 4. Custom CSP with nonce: true (existing directives, missing directives, and {nonce} placeholder).
  let customExisting = new Router();
  customExisting.use(
    securityHeaders({
      nonce: true,
      contentSecurityPolicy:
        "default-src 'self'; script-src 'self' https://cdn.example; style-src 'self'",
    }),
  );
  customExisting.get("/", async (req) => new Response(cspNonce(req) ?? ""));
  const ceRes = await customExisting.handle(new Request("http://h/"));
  const ceNonce = await ceRes.text();
  const ceCsp = ceRes.headers.get("content-security-policy") ?? "";
  assert(
    ceCsp ===
      "default-src 'self'; script-src 'self' https://cdn.example 'nonce-" +
        ceNonce +
        "'; style-src 'self' 'nonce-" +
        ceNonce +
        "'",
    "custom CSP existing directives mismatch: " + ceCsp,
  );

  let customMissing = new Router();
  customMissing.use(
    securityHeaders({
      nonce: true,
      contentSecurityPolicy: "default-src 'none'; img-src 'self'",
    }),
  );
  customMissing.get("/", async (req) => new Response(cspNonce(req) ?? ""));
  const cmRes = await customMissing.handle(new Request("http://h/"));
  const cmNonce = await cmRes.text();
  const cmCsp = cmRes.headers.get("content-security-policy") ?? "";
  assert(
    cmCsp ===
      "default-src 'none'; img-src 'self'; script-src 'nonce-" +
        cmNonce +
        "'; style-src 'nonce-" +
        cmNonce +
        "'",
    "custom CSP missing directives mismatch: " + cmCsp,
  );

  let customPlaceholder = new Router();
  customPlaceholder.use(
    securityHeaders({
      nonce: true,
      reportOnly: true,
      contentSecurityPolicy:
        "default-src 'none'; script-src 'nonce-{nonce}'; style-src {nonce}",
    }),
  );
  customPlaceholder.get("/", async (req) => new Response(cspNonce(req) ?? ""));
  const cpRes = await customPlaceholder.handle(new Request("http://h/"));
  const cpNonce = await cpRes.text();
  const cpCsp =
    cpRes.headers.get("content-security-policy-report-only") ?? "";
  assert(
    cpCsp ===
      "default-src 'none'; script-src 'nonce-" +
        cpNonce +
        "'; style-src 'nonce-" +
        cpNonce +
        "'",
    "custom CSP placeholder mismatch: " + cpCsp,
  );

  console.log("OK");
}
`,
    );
    same(res.stderr, "", "stderr (including FISH_LEAKS=1)");
    assert(res.status === 0, `exit status ${res.status}`);
    same(res.stdout, "OK\n", "stdout");
  },
  { timeout: 120_000 },
);

test(
  "std:httpcache never stores responses carrying a CSP nonce in any middleware order",
  () => {
    const res = compileAndRun(
      "httpcache_nonces",
      `
import { cache } from "std:httpcache";
import { securityHeaders, cspNonce } from "std:security";

function renderScript(nonce: string, code: string) {
  return <script nonce={nonce}>{code}</script>;
}

async function main(): Promise<void> {
  // Order A: cache outer, securityHeaders({ nonce: true }) inner.
  {
    const hits = shared({ n: new Atomic(0) });
    let app = new Router();
    app.use(cache({ ttl: 60000 }));
    app.use(securityHeaders({ nonce: true }));
    const h = hits.clone();
    app.get("/a", async (req) => {
      const count = h.n.add(1);
      const nonce = cspNonce(req) ?? "";
      let r = Response.html(renderScript(nonce, "count=" + count.toString()));
      r.headers.set("cache-control", "public, max-age=60");
      return r;
    });

    const r1 = await app.handle(new Request("http://h/a"));
    const b1 = await r1.text();
    const c1 = r1.headers.get("content-security-policy") ?? "";
    const r2 = await app.handle(new Request("http://h/a"));
    const b2 = await r2.text();
    const c2 = r2.headers.get("content-security-policy") ?? "";

    assert(hits.n.load() === 2, "Order A: handler must run both times, got " + hits.n.load().toString());
    assert(r1.headers.get("age") === null && r2.headers.get("age") === null, "Order A: must never return Age");
    assert(c1 !== c2, "Order A: CSP headers must carry different nonces");
    assert(b1 !== b2, "Order A: bodies must carry different nonces");
  }

  // Order B: securityHeaders({ nonce: true }) outer, cache inner.
  {
    const hits = shared({ n: new Atomic(0) });
    let app = new Router();
    app.use(securityHeaders({ nonce: true }));
    app.use(cache({ ttl: 60000 }));
    const h = hits.clone();
    app.get("/b", async (req) => {
      h.n.add(1);
      const nonce = cspNonce(req) ?? "";
      let r = Response.html(renderScript(nonce, "ok"));
      r.headers.set("cache-control", "public, max-age=60");
      return r;
    });

    const r1 = await app.handle(new Request("http://h/b"));
    const b1 = await r1.text();
    const c1 = r1.headers.get("content-security-policy") ?? "";
    const r2 = await app.handle(new Request("http://h/b"));
    const b2 = await r2.text();
    const c2 = r2.headers.get("content-security-policy") ?? "";

    assert(hits.n.load() === 2, "Order B: handler must run both times, got " + hits.n.load().toString());
    assert(r2.headers.get("age") === null, "Order B: must never return Age");
    assert(c1 !== c2, "Order B: CSP headers must carry different nonces");
    const m2 = /<script nonce="([^"]+)">/.exec(b2);
    const n2 = m2 !== null ? m2[1] : "";
    assert(c2.includes("'nonce-" + n2 + "'"), "Order B: body nonce must match header nonce");
  }

  // Report-Only nonce must also never be cached.
  {
    const hits = shared({ n: new Atomic(0) });
    let app = new Router();
    app.use(cache({ ttl: 60000 }));
    app.use(securityHeaders({ nonce: true, reportOnly: true }));
    const h = hits.clone();
    app.get("/ro", async (req) => {
      h.n.add(1);
      let r = new Response(cspNonce(req) ?? "");
      r.headers.set("cache-control", "public, max-age=60");
      return r;
    });

    const r1 = await app.handle(new Request("http://h/ro"));
    const n1 = await r1.text();
    const r2 = await app.handle(new Request("http://h/ro"));
    const n2 = await r2.text();

    assert(hits.n.load() === 2, "Report-Only: handler must run both times");
    assert(n1 !== n2, "Report-Only: nonces must differ");
    assert(r2.headers.get("age") === null, "Report-Only: must never return Age");
  }

  // Manual CSP header with 'nonce-' must never be cached even without securityHeaders.
  {
    const hits = shared({ n: new Atomic(0) });
    let app = new Router();
    app.use(cache({ ttl: 60000 }));
    const h = hits.clone();
    app.get("/manual", async (_req) => {
      const n = h.n.add(1);
      let r = new Response("manual-" + n.toString());
      r.headers.set("cache-control", "public, max-age=60");
      r.headers.set("Content-Security-Policy", "script-src 'NONCE-abc" + n.toString() + "'");
      return r;
    });

    const r1 = await app.handle(new Request("http://h/manual"));
    const r2 = await app.handle(new Request("http://h/manual"));
    assert(hits.n.load() === 2, "Manual CSP nonce: handler must run both times");
    assert(r2.headers.get("age") === null, "Manual CSP nonce: must never return Age");
    assert((await r1.text()) !== (await r2.text()), "Manual CSP nonce: responses must not be cached");
  }

  // Control: non-nonce cacheable response with static CSP still caches.
  {
    const hits = shared({ n: new Atomic(0) });
    let app = new Router();
    app.use(cache({ ttl: 60000 }));
    app.use(securityHeaders({ contentSecurityPolicy: "default-src 'self'" }));
    const h = hits.clone();
    app.get("/static", async (_req) => {
      const n = h.n.add(1);
      let r = new Response("static-" + n.toString());
      r.headers.set("cache-control", "public, max-age=60");
      return r;
    });

    const r1 = await app.handle(new Request("http://h/static"));
    const b1 = await r1.text();
    const r2 = await app.handle(new Request("http://h/static"));
    const b2 = await r2.text();

    assert(hits.n.load() === 1, "Control: non-nonce response must cache (hits=" + hits.n.load().toString() + ")");
    assert(r1.headers.get("age") === null, "Control: first response has no Age");
    assert(r2.headers.get("age") !== null, "Control: second response must have Age");
    assert(b1 === "static-0" && b2 === "static-0", "Control: cached body must match");
    assert(
      r2.headers.get("content-security-policy") === "default-src 'self'",
      "Control: cached static CSP must be preserved",
    );
  }

  console.log("OK");
}
`,
    );
    same(res.stderr, "", "stderr (including FISH_LEAKS=1)");
    assert(res.status === 0, `exit status ${res.status}`);
    same(res.stdout, "OK\n", "stdout");
  },
  { timeout: 120_000 },
);
