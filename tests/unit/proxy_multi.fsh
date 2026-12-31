// Unit tests for multi-server proxyTo: round-robin, least-busy, unhealthy backend tracking and
// recovery (both connection-refusal cooldown and health-check probes), all-unhealthy fallback,
// safe-method retry vs non-safe/streaming non-retry, and backward-compatible single-target calls.
import {
  proxyTo,
  type ProxyHealthCheck,
  type ProxyOptions,
  type ProxyStrategy,
} from "../../src/std/modules/proxy-pool.fsh";
import { same } from "./support.fsh";

function eq(actual: i64, expected: i64, label: string): void {
  assert(
    actual === expected,
    `${label}: expected ${expected}, got ${actual}`,
  );
}

type TestServer = {
  port: i64;
  url: string;
  stop: AbortController;
  task: JoinHandle<void>;
};

async function startServer(
  handler: ServeHandler,
  port: i64 = 0,
): Promise<TestServer> {
  const stop = new AbortController();
  const bound = shared({ port: new Atomic<i64>(0) });
  const seen = bound.clone();
  const sig = stop.signal.clone();
  const task = spawn(async () => {
    try {
      await serve(
        {
          port,
          hostname: "127.0.0.1",
          signal: sig,
          idleTimeout: 50,
          onListen: (info: ServeInfo) => {
            seen.port.store(info.port);
          },
        },
        async (req: Request) => {
          let res = await handler(req);
          res.headers.set("connection", "close");
          return res;
        },
      );
    } catch (_e) {}
  });
  while (bound.port.load() === 0) await sleep(1);
  const actualPort = bound.port.load();
  return {
    port: actualPort,
    url: `http://127.0.0.1:${actualPort}`,
    stop,
    task,
  };
}

async function stopServer(s: TestServer): Promise<void> {
  s.stop.abort();
  try {
    await s.task.join();
  } catch (_e) {}
  await sleep(10);
}

test("proxyTo single-target backward compatibility and empty target list", async () => {
  const backend = await startServer(async (req: Request) => {
    const body = await req.text();
    return new Response(`single:${req.method}:${req.path}:${body}`, {
      status: 201,
    });
  });
  const single = proxyTo(backend.url);
  const res = await single(
    new Request("http://front/items?a=1", { method: "POST", body: "hi" }),
  );
  eq(res.status, 201, "single status");
  same(await res.text(), "single:POST:/items:hi", "single body");

  const empty = proxyTo([]);
  const emptyRes = await empty(new Request("http://front/items"));
  eq(emptyRes.status, 502, "empty target list returns 502");
  await stopServer(backend);
});

test("proxyTo round-robin distributes requests across multiple backends", async () => {
  const s1 = await startServer(async (_req: Request) => new Response("b1"));
  const s2 = await startServer(async (_req: Request) => new Response("b2"));
  const s3 = await startServer(async (_req: Request) => new Response("b3"));
  const handler = proxyTo([s1.url, s2.url, s3.url]);
  let seen: string[] = [];
  for (let i: i64 = 0; i < 6; i++) {
    const res = await handler(new Request("http://front/ping"));
    eq(res.status, 200, "round-robin status");
    seen.push(await res.text());
  }
  same(seen.join(","), "b1,b2,b3,b1,b2,b3", "round-robin sequence");
  await stopServer(s1);
  await stopServer(s2);
  await stopServer(s3);
});

test("proxyTo least-busy routes concurrent requests away from busy backend and decrements on completion", async () => {
  const slowEntered = shared({ n: new Atomic<i64>(0) });
  const slowRelease = shared({ open: new Atomic<i64>(0) });
  const s1Entered = slowEntered.clone();
  const s1Release = slowRelease.clone();
  const s1Hits = shared({ n: new Atomic<i64>(0) });
  const s1Count = s1Hits.clone();
  const s2Hits = shared({ n: new Atomic<i64>(0) });
  const s2Count = s2Hits.clone();

  const s1 = await startServer(async (req: Request) => {
    s1Count.n.add(1);
    if (req.path === "/slow") {
      s1Entered.n.add(1);
      while (s1Release.open.load() === 0) await sleep(2);
      return new Response("s1-slow");
    }
    return new Response("s1-fast");
  });
  const s2 = await startServer(async (_req: Request) => {
    s2Count.n.add(1);
    return new Response("s2-fast");
  });

  const opts: ProxyOptions = { strategy: "least-busy" as ProxyStrategy };
  const handler = proxyTo([s1.url, s2.url], opts);

  // First request goes to s1 and stays in flight.
  const slowHandler = handler.clone();
  const slowReq = spawn(async () => await slowHandler(new Request("http://front/slow")));
  while (slowEntered.n.load() === 0) await sleep(2);

  // While s1 has 1 in-flight request and s2 has 0, subsequent requests must go to s2.
  let whileBusy: string[] = [];
  for (let i: i64 = 0; i < 4; i++) {
    const r = await handler(new Request("http://front/fast"));
    eq(r.status, 200, "fast status");
    whileBusy.push(await r.text());
  }
  same(
    whileBusy.join(","),
    "s2-fast,s2-fast,s2-fast,s2-fast",
    "all concurrent requests route to idle s2",
  );
  eq(s1Hits.n.load(), 1, "s1 only saw the slow request while busy");
  eq(s2Hits.n.load(), 4, "s2 handled all 4 concurrent requests");

  // Release the slow request; its finally block must decrement s1's inFlight back to 0.
  slowRelease.open.store(1);
  let slowStatus: i64 = 0;
  let slowBody = "";
  try {
    const slowRes = await slowReq.join();
    slowStatus = slowRes.status;
    slowBody = await slowRes.text();
  } catch (e) {
    assert(false, "slow request panicked: " + e.message);
  }
  eq(slowStatus, 200, "slow status");
  same(slowBody, "s1-slow", "slow body");

  // Now both backends have 0 in-flight, so subsequent requests spread across both.
  let afterIdle: string[] = [];
  for (let i: i64 = 0; i < 4; i++) {
    const r = await handler(new Request("http://front/fast"));
    afterIdle.push(await r.text());
  }
  assert(
    afterIdle.includes("s1-fast") && afterIdle.includes("s2-fast"),
    "both backends receive traffic once s1 is idle again: " +
      afterIdle.join(","),
  );
  await stopServer(s1);
  await stopServer(s2);
});

test("proxyTo skips refusing backend during cooldown and recovers once it answers again", async () => {
  const s1Hits = shared({ n: new Atomic<i64>(0) });
  const s1Count = s1Hits.clone();
  const s2Hits = shared({ n: new Atomic<i64>(0) });
  const s2Count = s2Hits.clone();

  const s1 = await startServer(async (_req: Request) => {
    s1Count.n.add(1);
    return new Response("s1");
  });
  // Start s2 to grab a free port, then stop it so that port refuses connections.
  let s2 = await startServer(async (_req: Request) => {
    s2Count.n.add(1);
    return new Response("s2");
  });
  const s2Port = s2.port;
  const s2Url = s2.url;
  await stopServer(s2);

  const handler = proxyTo([s1.url, s2Url], {
    strategy: "round-robin",
    cooldownMs: 120,
  });

  // Request 1 -> s1 (ok).
  // Request 2 -> tries s2 (refused -> marked unhealthy), safe GET retries on s1 (ok).
  // Requests 3..5 -> s2 skipped during cooldown, all answered by s1.
  for (let i: i64 = 0; i < 5; i++) {
    const res = await handler(new Request("http://front/check"));
    eq(res.status, 200, "healthy fallback status");
    same(await res.text(), "s1", "served by s1 while s2 is down");
  }
  eq(s1Hits.n.load(), 5, "s1 answered all 5 requests");
  eq(s2Hits.n.load(), 0, "s2 was down");

  // Bring s2 back up on the same port and wait past cooldownMs.
  const s2Count2 = s2Hits.clone();
  const s2Restarted = await startServer(async (_req: Request) => {
    s2Count2.n.add(1);
    return new Response("s2-recovered");
  }, s2Port);
  await sleep(150);

  let sawRecovered = false;
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/check"));
    eq(res.status, 200, "post-recovery status");
    const text = await res.text();
    if (text === "s2-recovered") sawRecovered = true;
  }
  assert(sawRecovered, "s2 re-entered rotation after cooldown expired");
  assert(s2Hits.n.load() > 0, "s2 received traffic after recovery");
  await stopServer(s1);
  await stopServer(s2Restarted);
});

test("proxyTo leaves out backend failing healthCheck until its health check passes again", async () => {
  const s2Healthy = shared({ ok: new Atomic<i64>(0) });
  const s2Flag = s2Healthy.clone();
  const s2ReqHits = shared({ n: new Atomic<i64>(0) });
  const s2ReqCount = s2ReqHits.clone();

  const s1 = await startServer(async (req: Request) => {
    if (req.path === "/healthz") return new Response("ok", { status: 200 });
    return new Response("s1");
  });
  const s2 = await startServer(async (req: Request) => {
    if (req.path === "/healthz") {
      return s2Flag.ok.load() === 1
        ? new Response("ok", { status: 200 })
        : new Response("unhealthy", { status: 503 });
    }
    s2ReqCount.n.add(1);
    return new Response("s2");
  });

  const hc: ProxyHealthCheck = {
    path: "/healthz",
    intervalMs: 60,
    timeoutMs: 500,
  };
  const handler = proxyTo([s1.url, s2.url], {
    strategy: "round-robin",
    healthCheck: hc,
  });

  // While s2 fails /healthz, every request must go only to s1.
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/data"));
    eq(res.status, 200, "status while s2 unhealthy");
    same(await res.text(), "s1", "only s1 serves while s2 fails healthz");
  }
  eq(s2ReqHits.n.load(), 0, "s2 received zero app requests while unhealthy");

  // Mark s2 healthy and wait past intervalMs so the next health probe runs.
  s2Healthy.ok.store(1);
  await sleep(80);

  let sawS1 = false;
  let sawS2 = false;
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/data"));
    eq(res.status, 200, "status after recovery");
    const body = await res.text();
    if (body === "s1") sawS1 = true;
    if (body === "s2") sawS2 = true;
  }
  assert(sawS1 && sawS2, "both s1 and s2 serve once s2 passes healthz");
  await stopServer(s1);
  await stopServer(s2);
});

test("proxyTo falls back cleanly when all backends are marked unhealthy", async () => {
  // Two ports that refuse connections.
  const handler = proxyTo(["http://127.0.0.1:1", "http://127.0.0.1:2"], {
    cooldownMs: 5000,
  });

  const first = await handler(new Request("http://front/a"));
  eq(first.status, 502, "first request with all backends down returns 502");

  // Second request while both are in cooldown must still return 502 immediately, not hang.
  const second = await handler(new Request("http://front/b"));
  eq(second.status, 502, "second request with all backends in cooldown returns 502");
});

test("proxyTo retries safe methods (GET, HEAD, OPTIONS) on failure onto a healthy backend", async () => {
  const healthyHits = shared({ n: new Atomic<i64>(0) });
  const healthyCount = healthyHits.clone();
  const healthy = await startServer(async (req: Request) => {
    healthyCount.n.add(1);
    if (req.method === "HEAD") {
      let res = new Response(null, { status: 200 });
      res.headers.set("x-handled", "healthy");
      return res;
    }
    return new Response(`ok:${req.method}:${req.path}`);
  });

  for (const method of ["GET", "HEAD", "OPTIONS", "TRACE"]) {
    const handler = proxyTo(["http://127.0.0.1:1", healthy.url], {
      strategy: "round-robin",
    });
    const res = await handler(
      new Request("http://front/safe", { method }),
    );
    eq(res.status, 200, `${method} retries onto healthy backend`);
    if (method === "HEAD") {
      same(res.headers.get("x-handled") ?? "", "healthy", "HEAD header");
    } else {
      same(await res.text(), `ok:${method}:/safe`, `${method} body`);
    }
  }
  eq(healthyHits.n.load(), 4, "healthy backend answered all 4 safe methods");
  await stopServer(healthy);
});

test("proxyTo does NOT retry unsafe methods (POST, PATCH) on failure", async () => {
  const healthyHits = shared({ n: new Atomic<i64>(0) });
  const healthyCount = healthyHits.clone();
  const healthy = await startServer(async (_req: Request) => {
    healthyCount.n.add(1);
    return new Response("should-not-run", { status: 200 });
  });

  for (const method of ["POST", "PATCH"]) {
    // Cursor starts at 0, so the first attempt always hits http://127.0.0.1:1 (refused).
    const handler = proxyTo(["http://127.0.0.1:1", healthy.url], {
      strategy: "round-robin",
    });
    const res = await handler(
      new Request("http://front/orders", { method, body: "payload" }),
    );
    eq(res.status, 502, `${method} must fail with 502 without retrying`);
  }
  eq(
    healthyHits.n.load(),
    0,
    "healthy backend must never be hit by retried POST/PATCH",
  );
  await stopServer(healthy);
});

test("proxyTo does NOT retry when request body is streaming", async () => {
  const healthyHits = shared({ n: new Atomic<i64>(0) });
  const healthyCount = healthyHits.clone();
  const healthy = await startServer(async (_req: Request) => {
    healthyCount.n.add(1);
    return new Response("should-not-retry-stream", { status: 200 });
  });

  const handler = proxyTo(["http://127.0.0.1:1", healthy.url], {
    strategy: "round-robin",
  });
  const stream = new ReadableStream<u8[]>({
    start: (ctrl) => {
      ctrl.enqueue(new TextEncoder().encode("chunk"));
      ctrl.close();
    },
  });
  const req = new Request("http://front/stream", {
    method: "OPTIONS",
    body: stream,
  });
  const res = await handler(req);
  eq(res.status, 502, "streaming request must not retry on failure");
  eq(
    healthyHits.n.load(),
    0,
    "healthy backend must not receive retried streaming request",
  );
  await stopServer(healthy);
});

test("proxyTo marks backend unhealthy without crashing when custom healthCheck.check throws", async () => {
  const s2Allow = shared({ ok: new Atomic<i64>(0) });
  const s2Flag = s2Allow.clone();
  const s2Hits = shared({ n: new Atomic<i64>(0) });
  const s2Count = s2Hits.clone();

  const s1 = await startServer(async (_req: Request) => new Response("s1"));
  const s2 = await startServer(async (_req: Request) => {
    s2Count.n.add(1);
    return new Response("s2");
  });
  const s2Url = s2.url;

  const handler = proxyTo([s1.url, s2.url], {
    strategy: "round-robin",
    healthCheck: {
      intervalMs: 60,
      timeoutMs: 500,
      check: async (url: string): Promise<boolean> throws Error => {
        if (url === s2Url && s2Flag.ok.load() === 0) {
          throw new Error("probe connection failed");
        }
        return true;
      },
    },
  });

  // While s2's custom probe throws, proxyTo must not crash and must route only to s1.
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/work"));
    eq(res.status, 200, "healthy s1 answers while s2 probe throws");
    same(await res.text(), "s1", "only s1 serves while s2 probe throws");
  }
  eq(s2Hits.n.load(), 0, "s2 skipped while custom probe throws");

  // Once s2's probe stops throwing and returns true, s2 re-enters rotation.
  s2Allow.ok.store(1);
  await sleep(80);

  let sawS2 = false;
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/work"));
    eq(res.status, 200, "status after custom probe recovers");
    if ((await res.text()) === "s2") sawS2 = true;
  }
  assert(sawS2, "s2 re-entered rotation after custom probe stopped throwing");
  await stopServer(s1);
  await stopServer(s2);
});

test("proxyTo keeps health-checked backend out of rotation after fallback 503 until probe passes", async () => {
  const s1Healthy = shared({ ok: new Atomic<i64>(0) });
  const s1Flag = s1Healthy.clone();
  const s2Healthy = shared({ ok: new Atomic<i64>(0) });
  const s2Flag = s2Healthy.clone();
  const s2AppHits = shared({ n: new Atomic<i64>(0) });
  const s2AppCount = s2AppHits.clone();

  const s1 = await startServer(async (req: Request) => {
    if (req.path === "/healthz") {
      return s1Flag.ok.load() === 1
        ? new Response("ok", { status: 200 })
        : new Response("down", { status: 503 });
    }
    return new Response("s1-ok", { status: 200 });
  });
  const s2 = await startServer(async (req: Request) => {
    if (req.path === "/healthz") {
      return s2Flag.ok.load() === 1
        ? new Response("ok", { status: 200 })
        : new Response("down", { status: 503 });
    }
    s2AppCount.n.add(1);
    return new Response("s2-degraded", { status: 503 });
  });

  const handler = proxyTo([s1.url, s2.url], {
    strategy: "round-robin",
    healthCheck: {
      path: "/healthz",
      intervalMs: 80,
      timeoutMs: 500,
    },
  });

  // Both backends start failing /healthz. Request 1 falls back to s1; request 2 falls back to s2
  // which returns HTTP 503. Returning 503 must NOT clear s2's unhealthy health-check state.
  const r1 = await handler(new Request("http://front/item"));
  eq(r1.status, 200, "fallback 1 answered by s1");
  const r2 = await handler(new Request("http://front/item"));
  eq(r2.status, 503, "fallback 2 answered by s2 with 503");
  eq(s2AppHits.n.load(), 1, "s2 saw the single all-unhealthy fallback request");

  // Now s1's /healthz recovers while s2's /healthz still fails. Wait past intervalMs.
  s1Healthy.ok.store(1);
  await sleep(100);

  // Subsequent requests must go ONLY to s1; s2 must stay out of rotation because its probe failed.
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/item"));
    eq(res.status, 200, "only healthy s1 serves");
    same(await res.text(), "s1-ok", "s2 remains out of rotation after 503");
  }
  eq(
    s2AppHits.n.load(),
    1,
    "s2 received no new requests while still failing /healthz",
  );

  // Once s2's /healthz passes, s2 re-enters rotation.
  s2Healthy.ok.store(1);
  await sleep(100);

  let sawS2After = false;
  for (let i: i64 = 0; i < 4; i++) {
    const res = await handler(new Request("http://front/item"));
    if ((await res.text()) === "s2-degraded") sawS2After = true;
  }
  assert(sawS2After, "s2 re-entered rotation once its /healthz passed");
  await stopServer(s1);
  await stopServer(s2);
});
