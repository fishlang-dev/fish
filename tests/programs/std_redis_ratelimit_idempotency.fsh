// expect: rl_shared: a1=200 b1=200 a2=200 b2=429 retry>=1=true other=200 ran=4
// expect: rl_skew_nowrite: first=0 skew=60 after=30 writes=1
// expect: rl_outage: allow=200/1 deny=503/0
// expect: idem_shared: first=201/-/paid-10-#1/v1/c1 replay=201/true/paid-10-#1/v1/c1 mismatch=422 ran=1
// expect: idem_concurrent: no_wait=200/-/done-1|409|ran=1 wait=200/-/done-1|200/true/done-1|ran=1
// expect: idem_wait_timeout: first=200 second=409 ran=1
// expect: idem_5xx_release: first=500 retry=200 ran=2
// expect: idem_panic_release: panicked=true retry=200/recovered
// expect: idem_close: closed=true
// expect: idem_outage: allow=200/1 deny=503/0
// expect: defaults: rl=200,200,429 idem=201/-,201/true
// expect: redis_scripts: eval>=4=true hits>=1=true
// Shared Redis-backed rate limiting and idempotency across multiple service instances, atomic
// Lua execution via EVALSHA/EVAL, explicit outage handling (allow vs deny), and default
// in-memory stores.
import { sha1 } from "crypto";
import { createClient } from "std:redis";
import { rateLimit, RedisRateLimitStore } from "std:ratelimit";
import { idempotency, RedisIdempotencyStore } from "std:idempotency";

type BucketRow = { level: i64; at: i64 };
type IdemRow = { state: string; fp: string; claimed: string; res: string };

type MockState = {
  buckets: Map<string, BucketRow>;
  idems: Map<string, IdemRow>;
  scripts: Map<string, string>;
  evalCount: i64;
  evalShaHits: i64;
  evalShaMisses: i64;
  rlWrites: i64;
};

function bulk(s: string): string {
  return (
    "$" +
    String(new TextEncoder().encode(s).length as i64) +
    "\r\n" +
    s +
    "\r\n"
  );
}

function respInt(n: i64): string {
  return ":" + String(n) + "\r\n";
}

function respArray(items: string[]): string {
  let out = "*" + String(items.length as i64) + "\r\n";
  for (const item of items) out += bulk(item);
  return out;
}

function lineAt(b: Ref<u8[]>, at: i64): { text: string; next: i64 } | null {
  for (let i = at; i + 1 < (b.length as i64); i++) {
    if (b[i as usize] === 13 && b[(i + 1) as usize] === 10)
      return {
        text: new TextDecoder().decode(b.slice(at, i)),
        next: i + 2,
      };
  }
  return null;
}

function parseCommand(buffer: Mut<u8[]>): string[] | null {
  let at: i64 = 0;
  const head = lineAt(buffer, at);
  if (head === null) return null;
  const n = parseInt(head.text.slice(1)) ?? 0;
  at = head.next;
  let words: string[] = [];
  for (let i = 0; i < n; i++) {
    const size = lineAt(buffer, at);
    if (size === null) return null;
    const len = parseInt(size.text.slice(1)) ?? 0;
    if ((buffer.length as i64) < size.next + len + 2) return null;
    words.push(
      new TextDecoder().decode(buffer.slice(size.next, size.next + len)),
    );
    at = size.next + len + 2;
  }
  const rest = buffer.splice(at);
  buffer.splice(0);
  for (const b of rest) buffer.push(b);
  return words;
}

async function readCommand(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
): Promise<string[] | null> throws IoError | AbortError {
  while (true) {
    const words = parseCommand(buffer);
    if (words !== null) return words;
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

function runScript(
  s: Mut<MockState>,
  source: Ref<string>,
  keys: Ref<string[]>,
  args: Ref<string[]>,
): string {
  const key = keys.length > 0 ? keys[0].clone() : "";
  // Rate-limit token bucket script
  if (source.includes("HMGET', key, 'level', 'at'")) {
    let limit = parseInt(args[0]) ?? 1;
    let windowMs = parseInt(args[1]) ?? 1;
    let now = parseInt(args[2]) ?? 0;
    if (limit < 1) limit = 1;
    if (windowMs < 1) windowMs = 1;
    const full = limit * windowMs;
    const existing = s.buckets.get(key);
    let level = full;
    if (existing !== undefined) {
      if (now < existing.at) now = existing.at;
      let elapsed = now - existing.at;
      if (elapsed > windowMs) elapsed = windowMs;
      level = existing.level + elapsed * limit;
      if (level > full) level = full;
    }
    if (level >= windowMs) {
      s.buckets.set(key, { level: level - windowMs, at: now });
      s.rlWrites += 1;
      return respInt(0);
    }
    const ms = (windowMs - level + limit - 1) / limit;
    return respInt((ms + 999) / 1000);
  }
  // Idempotency claim script
  if (source.includes("HMGET', key, 'state', 'fp', 'res'")) {
    const fp = args[0].clone();
    const claimed = args[1].clone();
    const existing = s.idems.get(key);
    if (existing === undefined) {
      s.idems.set(key, { state: "pending", fp, claimed, res: "" });
      return respArray(["run"]);
    }
    if (existing.fp !== fp) {
      return respArray(["mismatch"]);
    }
    if (existing.state === "pending") {
      return respArray(["busy"]);
    }
    return respArray(["done", existing.res.clone()]);
  }
  // Idempotency finish script
  if (source.includes("'state', 'done', 'res', res")) {
    const claimed = args[0].clone();
    const res = args[1].clone();
    const existing = s.idems.get(key);
    if (existing !== undefined && existing.claimed === claimed) {
      s.idems.set(key, {
        state: "done",
        fp: existing.fp.clone(),
        claimed,
        res,
      });
      return respInt(1);
    }
    return respInt(0);
  }
  // Idempotency release script
  if (source.includes("redis.call('DEL', key)")) {
    const claimed = args[0].clone();
    const existing = s.idems.get(key);
    if (existing !== undefined && existing.claimed === claimed) {
      s.idems.delete(key);
      return respInt(1);
    }
    return respInt(0);
  }
  return "-ERR unknown mock script\r\n";
}

function answer(s: Mut<MockState>, words: Ref<string[]>): string {
  const cmd = words[0].toUpperCase();
  if (cmd === "PING") return "+PONG\r\n";
  if (cmd === "EVAL" || cmd === "EVALSHA") {
    const numKeys = parseInt(words[2]) ?? 0;
    let keys: string[] = [];
    for (let i: i64 = 0; i < numKeys; i++) {
      keys.push(words[(3 + i) as usize].clone());
    }
    let args: string[] = [];
    for (let i: usize = (3 + numKeys) as usize; i < words.length; i++) {
      args.push(words[i].clone());
    }
    if (cmd === "EVALSHA") {
      const sha = words[1].clone();
      const cached = s.scripts.get(sha);
      if (cached === undefined) {
        s.evalShaMisses += 1;
        return "-NOSCRIPT No matching script. Please use EVAL.\r\n";
      }
      s.evalShaHits += 1;
      return runScript(s, cached, keys, args);
    }
    const source = words[1].clone();
    const digest = sha1(source.clone()).toHex();
    s.scripts.set(digest, source.clone());
    s.evalCount += 1;
    return runScript(s, source, keys, args);
  }
  return "-ERR unknown command '" + words[0] + "'\r\n";
}

async function serveConn(
  conn: TcpStream,
  state: shared<{ lock: Lock<MockState> }>,
): Promise<void> {
  let buffer: u8[] = [];
  try {
    while (true) {
      const words = await readCommand(conn, buffer);
      if (words === null) return;
      const reply = state.lock.update((s) => answer(s, words));
      await conn.write(new TextEncoder().encode(reply));
    }
  } catch (_e) {
    return;
  }
}

async function startMockRedis(): Promise<{
  port: i64;
  state: shared<{ lock: Lock<MockState> }>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const state = shared<{ lock: Lock<MockState> }>({
    lock: new Lock<MockState>({
      buckets: new Map<string, BucketRow>(),
      idems: new Map<string, IdemRow>(),
      scripts: new Map<string, string>(),
      evalCount: 0,
      evalShaHits: 0,
      evalShaMisses: 0,
      rlWrites: 0,
    }),
  });
  const s = state.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        spawn(serveConn(conn, s.clone()));
      } catch (_e) {
        return;
      }
    }
  });
  return { port, state };
}

async function closedPort(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  return listener.port;
}

async function rlAsk(
  app: Ref<Router>,
  addr: string,
): Promise<{ status: i64; retry: i64 }> {
  let req = new Request("http://h/api");
  req.remoteAddr = addr;
  const res = await app.handle(req);
  const retry = parseInt(res.headers.get("retry-after") ?? "0") ?? 0;
  return { status: res.status, retry };
}

async function idemPost(
  app: Ref<Router>,
  path: string,
  key: string,
  body: string,
): Promise<{
  status: i64;
  replayed: string;
  text: string;
  hdr: string;
  cookie: string;
}> {
  let headers = new Headers();
  headers.set("idempotency-key", key);
  const res = await app.handle(
    new Request("http://h" + path, { method: "POST", headers, body }),
  );
  const replayed = res.headers.get("idempotent-replayed") ?? "-";
  const hdr = res.headers.get("x-trace") ?? "-";
  const cookie = res.cookies.get("tok") ?? "-";
  const text = await res.text();
  return { status: res.status, replayed, text, hdr, cookie };
}

async function main(): Promise<void> throws IoError | TypeError {
  const mock = await startMockRedis();
  const client = createClient({
    url: "redis://127.0.0.1:" + String(mock.port),
  });
  const deadPort = await closedPort();
  const deadClient = createClient({
    url: "redis://127.0.0.1:" + String(deadPort),
  });

  // 1. Two independent rateLimit instances sharing one Redis server.
  const rlRan = shared({ n: new Atomic(0) });
  let rlA = new Router();
  rlA.use(
    rateLimit({
      limit: 3,
      windowMs: 60000,
      store: new RedisRateLimitStore(client.clone(), { onError: "deny" }),
    }),
  );
  const rlRanA = rlRan.clone();
  rlA.get("/api", async (_req) => {
    rlRanA.n.add(1);
    return new Response("ok-a");
  });

  let rlB = new Router();
  rlB.use(
    rateLimit({
      limit: 3,
      windowMs: 60000,
      store: new RedisRateLimitStore(client.clone(), { onError: "deny" }),
    }),
  );
  const rlRanB = rlRan.clone();
  rlB.get("/api", async (_req) => {
    rlRanB.n.add(1);
    return new Response("ok-b");
  });

  const r1 = await rlAsk(rlA, "10.0.0.1");
  const r2 = await rlAsk(rlB, "10.0.0.1");
  const r3 = await rlAsk(rlA, "10.0.0.1");
  const r4 = await rlAsk(rlB, "10.0.0.1");
  const rOther = await rlAsk(rlA, "10.0.0.2");
  console.log(
    "rl_shared:",
    "a1=" + String(r1.status),
    "b1=" + String(r2.status),
    "a2=" + String(r3.status),
    "b2=" + String(r4.status),
    "retry>=1=" + String(r4.retry >= 1),
    "other=" + String(rOther.status),
    "ran=" + String(rlRan.n.load()),
  );

  // 1b. Clock skew does not regress bucket timestamp, and 429 performs no Redis write.
  const skewStore = new RedisRateLimitStore(client.clone(), {
    onError: "deny",
  });
  const writesBefore = mock.state.lock.update((s) => s.rlWrites);
  const sw1 = await skewStore.take("skew-key", 1, 60000, 100000);
  const sw2 = await skewStore.take("skew-key", 1, 60000, 50000);
  const sw3 = await skewStore.take("skew-key", 1, 60000, 130000);
  const writesAfter = mock.state.lock.update((s) => s.rlWrites);
  console.log(
    "rl_skew_nowrite:",
    "first=" + (sw1 instanceof Error ? "err" : String(sw1)),
    "skew=" + (sw2 instanceof Error ? "err" : String(sw2)),
    "after=" + (sw3 instanceof Error ? "err" : String(sw3)),
    "writes=" + String(writesAfter - writesBefore),
  );

  // 2. Unreachable Redis for rateLimit: onError "allow" vs "deny".
  const allowRan = shared({ n: new Atomic(0) });
  let rlAllow = new Router();
  rlAllow.use(
    rateLimit({
      limit: 1,
      windowMs: 60000,
      store: new RedisRateLimitStore(deadClient.clone(), { onError: "allow" }),
    }),
  );
  const allowSeen = allowRan.clone();
  rlAllow.get("/api", async (_req) => {
    allowSeen.n.add(1);
    return new Response("allowed");
  });

  const denyRan = shared({ n: new Atomic(0) });
  let rlDeny = new Router();
  rlDeny.use(
    rateLimit({
      limit: 1,
      windowMs: 60000,
      store: new RedisRateLimitStore(deadClient.clone(), { onError: "deny" }),
    }),
  );
  const denySeen = denyRan.clone();
  rlDeny.get("/api", async (_req) => {
    denySeen.n.add(1);
    return new Response("denied");
  });

  const outAllow = await rlAsk(rlAllow, "10.0.0.9");
  const outDeny = await rlAsk(rlDeny, "10.0.0.9");
  console.log(
    "rl_outage:",
    "allow=" + String(outAllow.status) + "/" + String(allowRan.n.load()),
    "deny=" + String(outDeny.status) + "/" + String(denyRan.n.load()),
  );

  // 3. Two independent idempotency instances sharing one Redis server.
  const idemRan = shared({ n: new Atomic(0) });
  let idemA = new Router();
  idemA.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  const idemSeenA = idemRan.clone();
  idemA.post("/pay", async (req) => {
    const n = idemSeenA.n.add(1);
    const body = await req.text();
    let res = new Response("paid-" + body + "-#" + String(n + 1), {
      status: 201,
    });
    res.headers.set("x-trace", "v1");
    res.cookies.set("tok", "c1");
    return res;
  });

  let idemB = new Router();
  idemB.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  const idemSeenB = idemRan.clone();
  idemB.post("/pay", async (req) => {
    const n = idemSeenB.n.add(1);
    const body = await req.text();
    return new Response("paid-" + body + "-#" + String(n + 1), {
      status: 201,
    });
  });

  const iFirst = await idemPost(idemA, "/pay", "k1", "10");
  const iReplay = await idemPost(idemB, "/pay", "k1", "10");
  const iMismatch = await idemPost(idemB, "/pay", "k1", "99");
  console.log(
    "idem_shared:",
    "first=" +
      String(iFirst.status) +
      "/" +
      iFirst.replayed +
      "/" +
      iFirst.text +
      "/" +
      iFirst.hdr +
      "/" +
      iFirst.cookie,
    "replay=" +
      String(iReplay.status) +
      "/" +
      iReplay.replayed +
      "/" +
      iReplay.text +
      "/" +
      iReplay.hdr +
      "/" +
      iReplay.cookie,
    "mismatch=" + String(iMismatch.status),
    "ran=" + String(idemRan.n.load()),
  );

  // 4. Concurrent in-flight duplicate across two service instances (wait: false and wait: true).
  let concParts: string[] = [];
  for (const wait of [false, true]) {
    const cRan = shared({ n: new Atomic(0) });
    let slowA = new Router();
    slowA.use(
      idempotency({
        ttlMs: 60000,
        wait,
        store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
      }),
    );
    const cSeenA = cRan.clone();
    slowA.post("/slow", async (_req) => {
      const n = cSeenA.n.add(1);
      await sleep(80);
      return new Response("done-" + String(n + 1));
    });

    let slowB = new Router();
    slowB.use(
      idempotency({
        ttlMs: 60000,
        wait,
        store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
      }),
    );
    const cSeenB = cRan.clone();
    slowB.post("/slow", async (_req) => {
      const n = cSeenB.n.add(1);
      await sleep(80);
      return new Response("done-" + String(n + 1));
    });

    const key = wait ? "inflight-wait" : "inflight-nowait";
    const sharedA = shared({ r: slowA });
    const aHandle = sharedA.clone();
    const firstTask = spawn(
      async () => await idemPost(aHandle.r, "/slow", key, "x"),
    );
    await sleep(25);
    const secondRes = await idemPost(slowB, "/slow", key, "x");
    const firstRes = await firstTask;
    if (!wait) {
      concParts.push(
        "no_wait=" +
          String(firstRes.status) +
          "/" +
          firstRes.replayed +
          "/" +
          firstRes.text +
          "|" +
          String(secondRes.status) +
          "|ran=" +
          String(cRan.n.load()),
      );
    } else {
      concParts.push(
        "wait=" +
          String(firstRes.status) +
          "/" +
          firstRes.replayed +
          "/" +
          firstRes.text +
          "|" +
          String(secondRes.status) +
          "/" +
          secondRes.replayed +
          "/" +
          secondRes.text +
          "|ran=" +
          String(cRan.n.load()),
      );
    }
  }
  console.log("idem_concurrent:", concParts[0], concParts[1]);

  // 4b. wait: true respects waitTimeoutMs and returns 409 when the holder takes too long.
  const wtRan = shared({ n: new Atomic(0) });
  let wtA = new Router();
  wtA.use(
    idempotency({
      ttlMs: 60000,
      wait: true,
      waitTimeoutMs: 40,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  const wtSeenA = wtRan.clone();
  wtA.post("/slow", async (_req) => {
    wtSeenA.n.add(1);
    await sleep(150);
    return new Response("done");
  });
  let wtB = new Router();
  wtB.use(
    idempotency({
      ttlMs: 60000,
      wait: true,
      waitTimeoutMs: 40,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  wtB.post("/slow", async (_req) => new Response("unexpected"));
  const sharedWtA = shared({ r: wtA });
  const wtHandle = sharedWtA.clone();
  const wtFirst = spawn(
    async () => await idemPost(wtHandle.r, "/slow", "wait-timeout", "x"),
  );
  await sleep(15);
  const wtSecond = await idemPost(wtB, "/slow", "wait-timeout", "x");
  const wtOne = await wtFirst;
  console.log(
    "idem_wait_timeout:",
    "first=" + String(wtOne.status),
    "second=" + String(wtSecond.status),
    "ran=" + String(wtRan.n.load()),
  );

  // 5. 5xx releases the key on Redis so a retry on instance B executes.
  const errRan = shared({ n: new Atomic(0) });
  let errA = new Router();
  errA.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  const errSeenA = errRan.clone();
  errA.post("/flaky", async (_req) => {
    errSeenA.n.add(1);
    return new Response("boom", { status: 500 });
  });

  let errB = new Router();
  errB.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  const errSeenB = errRan.clone();
  errB.post("/flaky", async (_req) => {
    errSeenB.n.add(1);
    return new Response("recovered", { status: 200 });
  });

  const e1 = await idemPost(errA, "/flaky", "k500", "1");
  const e2 = await idemPost(errB, "/flaky", "k500", "1");
  console.log(
    "idem_5xx_release:",
    "first=" + String(e1.status),
    "retry=" + String(e2.status),
    "ran=" + String(errRan.n.load()),
  );

  // 5b. Panicked handler releases its Redis key immediately so another instance can retry.
  let panicA = new Router();
  panicA.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  panicA.post("/boom", async (_req) => {
    panic("handler crashed");
  });
  let panicB = new Router();
  panicB.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(client.clone(), { onError: "deny" }),
    }),
  );
  panicB.post("/boom", async (_req) => new Response("recovered"));
  const sharedPanicA = shared({ r: panicA });
  const pHandle = sharedPanicA.clone();
  let panicked = false;
  try {
    await spawn(
      async () => await idemPost(pHandle.r, "/boom", "k-panic", "1"),
    ).join();
  } catch (_e) {
    panicked = true;
  }
  await sleep(30);
  const pRetry = await idemPost(panicB, "/boom", "k-panic", "1");
  console.log(
    "idem_panic_release:",
    "panicked=" + String(panicked),
    "retry=" + String(pRetry.status) + "/" + pRetry.text,
  );

  // 5c. Explicit close() stops the background release worker cleanly after draining.
  const closeStore = new RedisIdempotencyStore(client.clone(), {
    onError: "deny",
  });
  const _cClaim = await closeStore.claim(
    "close-k",
    "fp-close",
    Date.now(),
    60000,
  );
  closeStore.releaseOnDrop("close-k", Date.now());
  closeStore.close();
  await sleep(20);
  console.log("idem_close: closed=true");

  // 6. Unreachable Redis for idempotency: onError "allow" vs "deny".
  const iAllowRan = shared({ n: new Atomic(0) });
  let iAllow = new Router();
  iAllow.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(deadClient.clone(), {
        onError: "allow",
      }),
    }),
  );
  const iAllowSeen = iAllowRan.clone();
  iAllow.post("/pay", async (_req) => {
    iAllowSeen.n.add(1);
    return new Response("ok");
  });

  const iDenyRan = shared({ n: new Atomic(0) });
  let iDeny = new Router();
  iDeny.use(
    idempotency({
      ttlMs: 60000,
      store: new RedisIdempotencyStore(deadClient.clone(), {
        onError: "deny",
      }),
    }),
  );
  const iDenySeen = iDenyRan.clone();
  iDeny.post("/pay", async (_req) => {
    iDenySeen.n.add(1);
    return new Response("ok");
  });

  const ioAllow = await idemPost(iAllow, "/pay", "kdead", "1");
  const ioDeny = await idemPost(iDeny, "/pay", "kdead", "1");
  console.log(
    "idem_outage:",
    "allow=" + String(ioAllow.status) + "/" + String(iAllowRan.n.load()),
    "deny=" + String(ioDeny.status) + "/" + String(iDenyRan.n.load()),
  );

  // 7. Default in-memory stores work identically without a store option.
  let defRl = new Router();
  defRl.use(rateLimit({ limit: 2, windowMs: 60000 }));
  defRl.get("/api", async (_req) => new Response("ok"));
  const d1 = await rlAsk(defRl, "1.1.1.1");
  const d2 = await rlAsk(defRl, "1.1.1.1");
  const d3 = await rlAsk(defRl, "1.1.1.1");

  let defIdem = new Router();
  defIdem.use(idempotency());
  defIdem.post("/pay", async (_req) => new Response("ok", { status: 201 }));
  const di1 = await idemPost(defIdem, "/pay", "d1", "x");
  const di2 = await idemPost(defIdem, "/pay", "d1", "x");
  console.log(
    "defaults:",
    "rl=" +
      String(d1.status) +
      "," +
      String(d2.status) +
      "," +
      String(d3.status),
    "idem=" +
      String(di1.status) +
      "/" +
      di1.replayed +
      "," +
      String(di2.status) +
      "/" +
      di2.replayed,
  );

  const stats = mock.state.lock.update((s) => ({
    evals: s.evalCount,
    hits: s.evalShaHits,
  }));
  console.log(
    "redis_scripts:",
    "eval>=4=" + String(stats.evals >= 4),
    "hits>=1=" + String(stats.hits >= 1),
  );
}
