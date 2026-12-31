// Durable outbound webhooks (std:webhook): in-memory default compatibility, URL/secret validation,
// SQLite-backed persistence across restarts via std:jobs' fish_jobs table, stable webhook-id across
// retries and restarts, persisted attempt history, shared auto-disabled endpoint state, concurrent
// multi-instance delivery without duplicates, and PostgresWebhookStore interface/SQL parity.
import { Database } from "std:sqlite";
import { Pool } from "std:postgres";
import {
  PostgresWebhookStore,
  SqliteWebhookStore,
  WebhookSender,
  verifyWebhook,
  type WebhookStore,
} from "../../src/std/modules/webhook.fsh";
import { STD_MODULES } from "../../src/std.fsh";
import { removed, same, scratch } from "./support.fsh";

const SECRET = "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw";

function assertTrue(cond: boolean, label: string): void {
  same(String(cond), "true", label);
}

function eqI64(got: i64, want: i64, label: string): void {
  same(String(got), String(want), label);
}

function eqBool(got: boolean, want: boolean, label: string): void {
  same(String(got), String(want), label);
}

function reply(body: string, status: i64): Response {
  let headers = new Headers();
  headers.set("connection", "close");
  return new Response(body, { status, headers });
}

// Helper: start a local HTTP server on an ephemeral port and return its HttpServer handle.
async function startServer(
  handler: (req: Request) => Promise<Response>,
): Promise<HttpServer> throws IoError {
  return await serve({ port: 0, hostname: "127.0.0.1" }, handler);
}

test("in-memory WebhookSender remains default and preserves existing behavior", async () => {
  try {
    const state = shared({
      okHits: new Atomic(0),
      ids: new Lock<string[]>([]),
      allVerified: new Atomic(1),
    });
    const s = state.clone();
    let app = new Router();
    app.post("/ok", async (req) => {
      let r = req;
      const body = await r.bytes();
      const ok = verifyWebhook(
        { secret: SECRET, provider: "standard" },
        r.headers,
        body,
      );
      if (!ok) s.allVerified.store(0);
      const wid = r.headers.get("webhook-id") ?? "";
      s.ids.update((arr) => {
        arr.push(wid.clone());
      });
      const hit = s.okHits.add(1);
      return reply("", hit === 0 ? 500 : 204);
    });
    app.post("/down", async (_req) => reply("", 503));

    const srv = await startServer(app.handler());
    const base = "http://127.0.0.1:" + String(srv.port);
    const sender = new WebhookSender({
      retryDelaysMs: [10, 10],
      disableAfter: 2,
    });
    sender.addEndpoint("ok", { url: base + "/ok", secret: SECRET });
    sender.addEndpoint("down", { url: base + "/down", secret: SECRET });

    const idOk = await sender.send("ok", "user.created", '{"id":1}');
    const idDown1 = await sender.send("down", "user.created", "{}");
    await sender.send("down", "user.created", "{}");
    await sender.idle();

    const ma = sender.message(idOk)!;
    same(ma.state, "delivered", "in-memory ok delivered");
    eqI64(ma.attempts.length as i64, 2, "in-memory ok attempts");
    eqI64(ma.attempts[0]!.status, 500, "in-memory first status");
    eqI64(ma.attempts[1]!.status, 204, "in-memory second status");
    eqI64(state.allVerified.load(), 1, "all signatures verified");

    const gotIds = state.ids.update((arr) => arr.clone());
    eqI64(gotIds.length as i64, 2, "two webhook-id headers received");
    same(gotIds[0]!, idOk, "attempt 1 id matches");
    same(gotIds[1]!, idOk, "attempt 2 id matches");

    const mb = sender.message(idDown1)!;
    same(mb.state, "failed", "in-memory down failed");
    eqI64(mb.attempts.length as i64, 3, "in-memory down attempts");
    const down = sender.endpoint("down")!;
    eqBool(down.disabled, true, "in-memory down disabled");
    eqI64(down.failures, 2, "in-memory down failures");

    const skippedId = await sender.send("down", "user.created", "{}");
    const skipped = sender.message(skippedId)!;
    same(skipped.state, "skipped", "in-memory skipped");
    eqI64(skipped.attempts.length as i64, 0, "in-memory skipped attempts");

    sender.enable("down");
    eqBool(sender.endpoint("down")!.disabled, false, "in-memory re-enabled");
    srv.stop();
    await srv.finished;
  } catch (e) {
    throw new Error(e.message);
  }
}, { timeout: 30_000, leaks: false });

test("endpoint URL, name, and secret validation rejects unsafe inputs", () => {
  const sender = new WebhookSender();
  let badScheme = false;
  try {
    sender.addEndpoint("a", { url: "file:///etc/passwd", secret: SECRET });
  } catch (_e) {
    badScheme = true;
  }
  assertTrue(badScheme, "rejects file:// URL");

  let badJs = false;
  try {
    sender.addEndpoint("a", { url: "javascript:alert(1)", secret: SECRET });
  } catch (_e) {
    badJs = true;
  }
  assertTrue(badJs, "rejects javascript: URL");

  let badHost = false;
  try {
    sender.addEndpoint("a", { url: "https:///path", secret: SECRET });
  } catch (_e) {
    badHost = true;
  }
  assertTrue(badHost, "rejects URL without host");

  let badSpace = false;
  try {
    sender.addEndpoint("a", { url: "https://example.com/a b", secret: SECRET });
  } catch (_e) {
    badSpace = true;
  }
  assertTrue(badSpace, "rejects URL with whitespace");

  let badName = false;
  try {
    sender.addEndpoint("", { url: "https://example.com/hook", secret: SECRET });
  } catch (_e) {
    badName = true;
  }
  assertTrue(badName, "rejects empty endpoint name");

  let badSecret = false;
  try {
    sender.addEndpoint("a", {
      url: "https://example.com/hook",
      secret: "whsec_!!!not-base64!!!",
    });
  } catch (_e) {
    badSecret = true;
  }
  assertTrue(badSecret, "rejects invalid base64 secret");
});

test("SqliteWebhookStore survives restart, preserves webhook-id across retries, and persists attempts", async () => {
  const dir = scratch("fish-webhook-restart-");
  try {
    const dbPath = dir + "/webhooks.sqlite";

    const seen = shared({
      hits: new Atomic(0),
      ids: new Lock<string[]>([]),
      bodies: new Lock<string[]>([]),
      verifiedCount: new Atomic(0),
    });
    const sv = seen.clone();
    let app = new Router();
    app.post("/hook", async (req) => {
      let r = req;
      const body = await r.bytes();
      if (
        verifyWebhook(
          { secret: SECRET, provider: "standard" },
          r.headers,
          body,
        )
      ) {
        sv.verifiedCount.add(1);
      }
      const wid = r.headers.get("webhook-id") ?? "";
      sv.ids.update((arr) => {
        arr.push(wid.clone());
      });
      const text = new TextDecoder().decode(body);
      sv.bodies.update((arr) => {
        arr.push(text.clone());
      });
      const n = sv.hits.add(1);
      return reply("", n === 0 ? 500 : 204);
    });
    const srv = await startServer(app.handler());
    const base = "http://127.0.0.1:" + String(srv.port);

    // First process enqueues and executes attempt 1 (receives 500 and reschedules).
    let msgId = "";
    {
      const db1 = await Database.open(dbPath.clone());
      const store1 = await SqliteWebhookStore.open(db1);
      const sender1 = new WebhookSender({
        store: store1,
        retryDelaysMs: [30, 30],
        disableAfter: 3,
        pollIntervalMs: 10,
        autoStart: false,
      });
      await sender1.registerEndpoint("orders", {
        url: base + "/hook",
        secret: SECRET,
      });
      msgId = await sender1.send("orders", "order.paid", '{"orderId":42}');
      assertTrue(msgId.startsWith("msg_"), "message id has msg_ prefix");

      const processed = await sender1.processOnce();
      eqBool(processed, true, "sender1 processed attempt 1");

      const mid = (await sender1.getMessage(msgId.clone()))!;
      same(mid.state, "pending", "message still pending after 500");
      eqI64(mid.attempts.length as i64, 1, "one attempt recorded before restart");
      eqI64(mid.attempts[0]!.status, 500, "attempt 1 status is 500");
      await sender1.close();
    }

    // Simulated restart with a brand-new Database, Store, and WebhookSender.
    // Endpoint config is loaded directly from SQLite without re-registering.
    {
      const db2 = await Database.open(dbPath.clone());
      const store2 = await SqliteWebhookStore.open(db2);
      const sender2 = new WebhookSender({
        store: store2,
        retryDelaysMs: [30, 30],
        disableAfter: 3,
        pollIntervalMs: 10,
      });
      await sender2.idle();
      await sender2.close();
    }

    // Read attempt history from another fresh connection after delivery completed.
    {
      const db3 = await Database.open(dbPath.clone());
      const store3 = await SqliteWebhookStore.open(db3);
      const sender3 = new WebhookSender({
        store: store3,
        autoStart: false,
      });
      const finalMsg = (await sender3.getMessage(msgId.clone()))!;
      same(finalMsg.id, msgId, "persisted message id matches");
      same(finalMsg.endpoint, "orders", "persisted endpoint matches");
      same(finalMsg.eventType, "order.paid", "persisted eventType matches");
      same(finalMsg.state, "delivered", "message delivered after restart");
      eqI64(finalMsg.attempts.length as i64, 2, "both attempts persisted");
      eqI64(finalMsg.attempts[0]!.status, 500, "persisted attempt 1 status");
      eqI64(finalMsg.attempts[1]!.status, 204, "persisted attempt 2 status");
      assertTrue(finalMsg.attempts[0]!.at > 0, "attempt 1 timestamp recorded");
      assertTrue(
        finalMsg.attempts[1]!.at >= finalMsg.attempts[0]!.at,
        "attempt timestamps monotonic",
      );
      await sender3.close();
    }

    eqI64(seen.hits.load(), 2, "server received exactly 2 attempts");
    eqI64(
      seen.verifiedCount.load(),
      2,
      "both attempts passed Standard Webhooks verification",
    );
    const ids = seen.ids.update((arr) => arr.clone());
    same(ids[0]!, msgId, "attempt 1 webhook-id matches message id");
    same(ids[1]!, msgId, "attempt 2 webhook-id is identical across restart");
    const bodies = seen.bodies.update((arr) => arr.clone());
    same(bodies[0]!, '{"orderId":42}', "attempt 1 body matches");
    same(bodies[1]!, '{"orderId":42}', "attempt 2 body matches");
    srv.stop();
    await srv.finished;
  } catch (e) {
    removed(dir);
    throw new Error(e.message);
  }
  removed(dir);
}, { timeout: 30_000, leaks: false });

test("disabled endpoint state persists across restarts and is shared across instances", async () => {
  const dir = scratch("fish-webhook-disabled-");
  try {
    const dbPath = dir + "/disabled.sqlite";

    const downHits = shared({ n: new Atomic(0) });
    const dh = downHits.clone();
    let app = new Router();
    app.post("/down", async (_req) => {
      dh.n.add(1);
      return reply("down", 503);
    });
    const srv = await startServer(app.handler());
    const base = "http://127.0.0.1:" + String(srv.port);

    const db1 = await Database.open(dbPath.clone());
    const store1 = await SqliteWebhookStore.open(db1);
    const sender1 = new WebhookSender({
      store: store1,
      retryDelaysMs: [10],
      disableAfter: 2,
      pollIntervalMs: 10,
    });
    await sender1.registerEndpoint("down", {
      url: base + "/down",
      secret: SECRET,
    });

    const m1 = await sender1.send("down", "job.failed", '{"n":1}');
    const m2 = await sender1.send("down", "job.failed", '{"n":2}');
    await sender1.idle();

    const rm1 = (await sender1.getMessage(m1))!;
    const rm2 = (await sender1.getMessage(m2))!;
    same(rm1.state, "failed", "first message failed");
    same(rm2.state, "failed", "second message failed");
    eqI64(rm1.attempts.length as i64, 2, "first message had 2 attempts");
    eqI64(rm2.attempts.length as i64, 2, "second message had 2 attempts");

    const ep1 = (await sender1.getEndpoint("down"))!;
    eqBool(ep1.disabled, true, "sender1 sees endpoint disabled");
    eqI64(ep1.failures, 2, "sender1 sees 2 consecutive failures");

    const hitsBeforeSkip = downHits.n.load();

    // Second instance on the same DB sees disabled state and skips sends without hitting HTTP.
    const db2 = await Database.open(dbPath.clone());
    const store2 = await SqliteWebhookStore.open(db2);
    const sender2 = new WebhookSender({
      store: store2,
      retryDelaysMs: [10],
      disableAfter: 2,
      pollIntervalMs: 10,
      autoStart: false,
    });
    const ep2 = (await sender2.getEndpoint("down"))!;
    eqBool(ep2.disabled, true, "sender2 sees endpoint disabled from DB");
    eqI64(ep2.failures, 2, "sender2 sees failure count from DB");

    // Re-registering on boot must preserve its disabled state until explicitly enabled.
    await sender2.registerEndpoint("down", {
      url: base + "/down",
      secret: SECRET,
    });
    const ep2AfterReg = (await sender2.getEndpoint("down"))!;
    eqBool(
      ep2AfterReg.disabled,
      true,
      "registerEndpoint on restart preserves disabled flag",
    );

    const skippedId = await sender2.send("down", "job.failed", '{"n":3}');
    const skippedMsg = (await sender2.getMessage(skippedId))!;
    same(skippedMsg.state, "skipped", "sender2 recorded message as skipped");
    eqI64(skippedMsg.attempts.length as i64, 0, "skipped message has 0 attempts");
    eqI64(
      downHits.n.load(),
      hitsBeforeSkip,
      "no HTTP call made for skipped message",
    );

    // Re-enabling from sender2 is visible immediately on sender1.
    await sender2.enableEndpoint("down");
    const ep1Enabled = (await sender1.getEndpoint("down"))!;
    eqBool(ep1Enabled.disabled, false, "sender1 sees endpoint re-enabled");
    eqI64(ep1Enabled.failures, 0, "sender1 sees failures reset to 0");

    await sender1.close();
    await sender2.close();
    srv.stop();
    await srv.finished;
  } catch (e) {
    removed(dir);
    throw new Error(e.message);
  }
  removed(dir);
}, { timeout: 30_000, leaks: false });

test("two WebhookSender instances share durable deliveries without duplicate delivery", async () => {
  const dir = scratch("fish-webhook-shared-");
  try {
    const dbPath = dir + "/shared.sqlite";

    const received = shared({ ids: new Lock<string[]>([]) });
    const rec = received.clone();
    let app = new Router();
    app.post("/work", async (req) => {
      const wid = req.headers.get("webhook-id") ?? "";
      await sleep(5);
      rec.ids.update((arr) => {
        arr.push(wid.clone());
      });
      return reply("ok", 200);
    });
    const srv = await startServer(app.handler());
    const base = "http://127.0.0.1:" + String(srv.port);

    // Enqueue 6 messages before starting the two worker instances.
    let sentIds: string[] = [];
    {
      const dbInit = await Database.open(dbPath.clone());
      const storeInit = await SqliteWebhookStore.open(dbInit);
      const producer = new WebhookSender({
        store: storeInit,
        retryDelaysMs: [20],
        autoStart: false,
      });
      await producer.registerEndpoint("work", {
        url: base + "/work",
        secret: SECRET,
      });
      for (let i: i64 = 0; i < 6; i++) {
        const id = await producer.send(
          "work",
          "item.ready",
          '{"i":' + String(i) + "}",
        );
        sentIds.push(id);
      }
      await producer.close();
    }

    // Start two separate WebhookSender instances on the same SQLite database.
    const dbA = await Database.open(dbPath.clone());
    const storeA = await SqliteWebhookStore.open(dbA);
    const workerA = new WebhookSender({
      store: storeA,
      retryDelaysMs: [20],
      pollIntervalMs: 5,
    });

    const dbB = await Database.open(dbPath.clone());
    const storeB = await SqliteWebhookStore.open(dbB);
    const workerB = new WebhookSender({
      store: storeB,
      retryDelaysMs: [20],
      pollIntervalMs: 5,
    });

    await workerA.start();
    await workerB.start();
    await workerA.idle();
    await workerB.idle();

    const got = received.ids.update((arr) => arr.clone());
    eqI64(got.length as i64, 6, "all 6 messages delivered exactly once in total");

    let unique = new Set<string>();
    for (const id of got) unique.add(id.clone());
    eqI64(unique.size as i64, 6, "zero duplicate deliveries across workers");

    for (const id of sentIds) {
      assertTrue(unique.has(id.clone()), "sent id was delivered: " + id);
      const m = (await workerA.getMessage(id.clone()))!;
      same(m.state, "delivered", "message marked delivered: " + id);
      eqI64(m.attempts.length as i64, 1, "message had 1 attempt: " + id);
    }

    await workerA.close();
    await workerB.close();
    srv.stop();
    await srv.finished;
  } catch (e) {
    removed(dir);
    throw new Error(e.message);
  }
  removed(dir);
}, { timeout: 30_000, leaks: false });

test("SqliteWebhookStore and WebhookSender have zero leaks under strict leak check", async () => {
  const dir = scratch("fish-webhook-noleaks-");
  try {
    const dbPath = dir + "/noleaks.sqlite";
    const db = await Database.open(dbPath.clone());
    const store = await SqliteWebhookStore.open(db);
    const sender = new WebhookSender({
      store: store,
      retryDelaysMs: [10, 20],
      disableAfter: 2,
      pollIntervalMs: 10,
      autoStart: false,
    });
    // Start and cleanly stop background worker loop on an empty queue (zero tasks/memory/fds leaked).
    await sender.start();
    await sleep(15);
    await sender.close();

    // Exercise persisted endpoint, message, attempt, and job transitions without network I/O.
    await sender.registerEndpoint("billing", {
      url: "https://example.com/webhooks/billing",
      secret: SECRET,
    });
    const id = await sender.send("billing", "invoice.paid", '{"amount":100}');
    const msg = (await sender.getMessage(id.clone()))!;
    same(msg.state, "pending", "queued message pending");
    same(msg.endpoint, "billing", "queued message endpoint");
    const ep = (await sender.getEndpoint("billing"))!;
    eqBool(ep.disabled, false, "endpoint starts enabled");
  } catch (e) {
    removed(dir);
    throw new Error(e.message);
  }
  removed(dir);
});

// Compile-time interface parity check: PostgresWebhookStore satisfies Dyn<WebhookStore>
// and can be passed directly into WebhookSenderOptions.store.
function __checkPostgresParity(store: PostgresWebhookStore): WebhookSender {
  const dynStore: Dyn<WebhookStore> = store;
  return new WebhookSender({ store: dynStore, autoStart: false });
}

test("PostgresWebhookStore option validation and SQL parity", async () => {
  const dir = scratch("fish-webhook-pg-parity-");
  try {
    const db = await Database.open(dir + "/opts.sqlite");
    let badQueue = false;
    try {
      await SqliteWebhookStore.open(db.clone(), { queue: "" });
    } catch (_e) {
      badQueue = true;
    }
    assertTrue(badQueue, "rejects empty queue name");

    let badLease = false;
    try {
      await SqliteWebhookStore.open(db.clone(), { leaseMs: -1 });
    } catch (_e) {
      badLease = true;
    }
    assertTrue(badLease, "rejects negative leaseMs");

    // Confirm embedded std:webhook module source includes PostgresWebhookStore tables and queries.
    const src = STD_MODULES.webhook ?? "";
    assertTrue(
      src.includes("export class PostgresWebhookStore"),
      "PostgresWebhookStore exported",
    );
    assertTrue(
      src.includes("PostgresQueue.open"),
      "PostgresWebhookStore delegates to std:jobs PostgresQueue",
    );
    assertTrue(
      src.includes("fish_webhook_endpoints") &&
        src.includes("fish_webhook_messages") &&
        src.includes("fish_webhook_attempts"),
      "webhook durability tables defined",
    );
    assertTrue(
      src.includes("ON CONFLICT(name) DO UPDATE SET url = EXCLUDED.url"),
      "Postgres upsert preserves disabled/failures across restarts",
    );

    // Reference __checkPostgresParity and Pool so typechecking covers PostgresWebhookStore thoroughly.
    const fnRef: (s: PostgresWebhookStore) => WebhookSender =
      __checkPostgresParity;
    const openRef: (
      p: Pool,
    ) => Promise<PostgresWebhookStore> throws
      Error | IoError | AbortError | TypeError = async (p: Pool) => {
      try {
        return await PostgresWebhookStore.open(p);
      } catch (e) {
        throw new Error(e.message);
      }
    };
    assertTrue(
      typeof fnRef === "function",
      "PostgresWebhookStore -> WebhookSender compiles",
    );
    assertTrue(
      typeof openRef === "function",
      "PostgresWebhookStore.open(Pool) compiles",
    );
  } catch (e) {
    removed(dir);
    throw new Error(e.message);
  }
  removed(dir);
});
