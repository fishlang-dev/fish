// End-to-end tests for std:testclient WebSocket and SSE support, compiled via src/ and
// executed under FISH_LEAKS=1 with no TCP ports bound.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string, allowPanicStderr?: boolean): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-tc-ws-sse-"));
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
    if (allowPanicStderr === true) {
      assert(!err.toLowerCase().includes("leak"), `${name} leaked: ${err}`);
    } else {
      same(err.trim(), "", `${name} leaks/stderr`);
    }
    stdout = text(ran.stdout).trim();
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir.length > 0) rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test("WebSocket echo, text/binary frames, large payloads, ping/pong, and clean close", () => {
  const out = runCompiled(
    "ws_echo",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.ws("/echo", async (ws, _req) => {
    ws.ping("hb");
    for await (const m of ws) {
      ws.send(m);
    }
  });
  const client = testClient(app);
  const ws = await client.ws("/echo");
  assert(ws.status === 101, "expected 101");
  assert(!ws.closed, "should be open");

  // Small text + UTF-8 text.
  await ws.sendText("hello fish");
  const t1 = await ws.receiveText();
  assert(t1 === "hello fish", "t1 mismatch: " + t1);

  // Extended 16-bit length text (> 125 bytes).
  const bigText = "abcde".repeat(60);
  await ws.send(bigText.clone());
  const t2 = await ws.receiveText();
  assert(t2 === bigText, "bigText mismatch");

  // Binary frames (small and > 125 bytes).
  const smallBin: u8[] = [0 as u8, 1 as u8, 127 as u8, 255 as u8];
  await ws.sendBytes(smallBin);
  const b1 = await ws.receiveBytes();
  assert(b1.length === 4 && b1[0] === 0 && b1[3] === 255, "b1 mismatch");

  let bigBin: u8[] = [];
  for (let i = 0; i < 300; i++) bigBin.push((i & 255) as u8);
  await ws.send(bigBin);
  const b2 = await ws.receiveBytes();
  assert(b2.length === 300 && b2[0] === 0 && b2[299] === 43, "b2 mismatch");

  // Client ping does not break subsequent messages.
  await ws.ping("check");
  await ws.sendText("after-ping");
  const t3 = await ws.receiveText();
  assert(t3 === "after-ping", "after-ping mismatch");

  const closed = await ws.close(1000, "done");
  assert(ws.closed, "should be closed");
  assert(closed.code === 1000, "expected close 1000, got " + String(closed.code));
  assert(ws.closeCode === 1000, "closeCode getter mismatch");
  console.log("ok");
}
`,
  );
  same(out, "ok", "ws_echo");
});

test("WebSocket forwards path/query/headers/cookies/auth, middleware, and subprotocol", () => {
  const out = runCompiled(
    "ws_routing",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.use(async (req, next) => {
    if (req.headers.get("authorization") !== "Bearer secret") {
      return new Response("unauthorized", { status: 401 });
    }
    let res = await next(req);
    res.headers.set("x-mw", "passed");
    return res;
  });
  app.ws(
    "/rooms/:room",
    async (ws, req) => {
      let role = "none";
      try {
        const url = new URL(req.url);
        role = url.searchParams.get("role") ?? "none";
      } catch (_e) {}
      const cookie = req.headers.get("cookie") ?? "none";
      const custom = req.headers.get("x-client") ?? "none";
      ws.send(
        req.param("room") +
          "|" +
          role +
          "|" +
          cookie +
          "|" +
          custom +
          "|" +
          ws.protocol,
      );
      for await (const _m of ws) {}
    },
    { protocols: ["chat.v1", "chat.v2"] },
  );

  const client = testClient(app);

  // Middleware rejection before upgrade.
  let denied = "";
  try {
    await client.ws("/rooms/lobby");
  } catch (e) {
    denied = e.message;
  }
  assert(denied.includes("401"), "expected 401 rejection, got: " + denied);

  // Authorized upgrade with path, query, cookies, custom header, and subprotocol.
  const ws = await client.ws("/rooms/alpha?role=mod", {
    headers: {
      authorization: "Bearer secret",
      cookie: "sid=xyz",
      "x-client": "tc",
    },
    protocols: ["other", "chat.v2", "chat.v1"],
  });
  assert(ws.protocol === "chat.v2", "expected chat.v2, got " + ws.protocol);
  assert(ws.headers.get("x-mw") === "passed", "middleware header missing");
  const info = await ws.receiveText();
  assert(
    info === "alpha|mod|sid=xyz|tc|chat.v2",
    "unexpected info: " + info,
  );
  await ws.close();
  console.log("ok");
}
`,
  );
  same(out, "ok", "ws_routing");
});

test("WebSocket close code and reason propagation from server, normal return, and panic", () => {
  const out = runCompiled(
    "ws_close_codes",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.ws("/kick", async (ws, _req) => {
    ws.send("bye soon");
    ws.close(4001, "session expired");
  });
  app.ws("/normal", async (ws, _req) => {
    ws.send("one");
  });
  app.ws("/boom", async (_ws, _req) => {
    assert(false, "handler panic");
  });

  const client = testClient(app);

  // Explicit server close with code + reason.
  const ws1 = await client.ws("/kick");
  assert((await ws1.receiveText()) === "bye soon", "expected greeting");
  const end1 = await ws1.receive();
  assert(end1 === null, "expected null after server close");
  assert(ws1.closed, "ws1 should be closed");
  assert(ws1.closeCode === 4001, "expected 4001, got " + String(ws1.closeCode));
  assert(
    ws1.closeReason === "session expired",
    "expected reason, got: " + ws1.closeReason,
  );

  // Normal handler return closes with 1000.
  const ws2 = await client.ws("/normal");
  assert((await ws2.receiveText()) === "one", "expected one");
  assert((await ws2.receive()) === null, "expected EOF");
  assert(ws2.closeCode === 1000, "expected 1000, got " + String(ws2.closeCode));
  assert(ws2.closeReason === "", "expected empty reason");

  // Handler panic closes with 1011.
  const ws3 = await client.ws("/boom");
  assert((await ws3.receive()) === null, "expected EOF on panic");
  assert(ws3.closeCode === 1011, "expected 1011, got " + String(ws3.closeCode));

  console.log("ok");
}
`,
    true,
  );
  same(out, "ok", "ws_close_codes");
});

test("WebSocket receive timeout does not corrupt stream and non-WS routes are rejected", () => {
  const out = runCompiled(
    "ws_timeout_reject",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.get("/plain", async (_req) => new Response("hello"));
  app.post("/only-post", async (_req) => new Response("posted"));
  app.ws("/echo", async (ws, _req) => {
    for await (const m of ws) ws.send(m);
  });

  const client = testClient(app);

  // Reject non-WS routes.
  let err200 = "";
  try {
    await client.ws("/plain");
  } catch (e) {
    err200 = e.message;
  }
  assert(err200.includes("200"), "expected 200 error, got: " + err200);

  let err404 = "";
  try {
    await client.ws("/missing");
  } catch (e) {
    err404 = e.message;
  }
  assert(err404.includes("404"), "expected 404 error, got: " + err404);

  let err405 = "";
  try {
    await client.ws("/only-post");
  } catch (e) {
    err405 = e.message;
  }
  assert(err405.includes("405"), "expected 405 error, got: " + err405);

  // Per-wait timeout when server is silent, then normal echo still works.
  const ws = await client.ws("/echo", { timeoutMs: 2000 });
  let timedOut = "";
  try {
    await ws.receive(50);
  } catch (e) {
    timedOut = e.message;
  }
  assert(
    timedOut.includes("timed out"),
    "expected timeout error, got: " + timedOut,
  );
  await ws.sendText("still-alive");
  const reply = await ws.receiveText(1000);
  assert(reply === "still-alive", "expected still-alive, got: " + reply);
  await ws.close();

  console.log("ok");
}
`,
  );
  same(out, "ok", "ws_timeout_reject");
});

test("SSE reads events with event, data, id, retry, multi-line data, headers, and collect", () => {
  const out = runCompiled(
    "sse_events",
    `
import { testClient } from "std:testclient";

async function* feed(
  room: string,
  since: string,
  tag: string,
): AsyncGenerator<string | ServerSentEvent> {
  yield "plain:" + room + ":" + since + ":" + tag;
  yield {
    event: "update",
    data: "line1\\nline2\\nline3",
    id: "ev-1",
    retry: 2500,
  };
  yield { data: "carried-id" };
  yield { event: "done", data: "bye", id: "ev-2" };
}

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.get("/streams/:room", async (req) => {
    let tag = "";
    try {
      const url = new URL(req.url);
      tag = url.searchParams.get("tag") ?? "";
    } catch (_e) {}
    const since = req.headers.get("last-event-id") ?? "";
    return Response.sse(feed(req.param("room"), since, tag));
  });

  const client = testClient(app);
  const sse = await client.sse("/streams/news?tag=v1", {
    lastEventId: "ev-0",
    timeoutMs: 2000,
  });
  assert(sse.status === 200, "expected 200");
  assert(
    (sse.headers.get("content-type") ?? "").startsWith("text/event-stream"),
    "expected text/event-stream",
  );

  const e1 = await sse.next();
  assert(e1 !== null, "expected e1");
  assert(e1!.event === "message", "e1 event: " + e1!.event);
  assert(e1!.data === "plain:news:ev-0:v1", "e1 data: " + e1!.data);
  assert(e1!.id === "ev-0", "e1 id: " + e1!.id);
  assert(e1!.retry === null, "e1 retry should be null");

  const e2 = await sse.next();
  assert(e2 !== null, "expected e2");
  assert(e2!.event === "update", "e2 event: " + e2!.event);
  assert(e2!.data === "line1\\nline2\\nline3", "e2 data: " + e2!.data);
  assert(e2!.id === "ev-1", "e2 id: " + e2!.id);
  assert(e2!.retry === 2500, "e2 retry mismatch");
  assert(sse.lastEventId === "ev-1", "lastEventId getter mismatch");
  assert(sse.retry === 2500, "retry getter mismatch");

  const rest = await sse.collect();
  assert(rest.length === 2, "expected 2 remaining events, got " + String(rest.length));
  assert(rest[0]!.event === "message" && rest[0]!.data === "carried-id" && rest[0]!.id === "ev-1", "rest[0] mismatch");
  assert(rest[1]!.event === "done" && rest[1]!.data === "bye" && rest[1]!.id === "ev-2", "rest[1] mismatch");
  assert(sse.closed, "should be closed at EOF");
  assert((await sse.next()) === null, "next after EOF should be null");

  console.log("ok");
}
`,
  );
  same(out, "ok", "sse_events");
});

test("SSE wait timeout, early client close/cancel, and non-SSE route rejection", () => {
  const out = runCompiled(
    "sse_timeout_cancel",
    `
import { testClient } from "std:testclient";

async function* slow(signal: AbortSignal): AsyncGenerator<string | ServerSentEvent> {
  yield { event: "start", data: "first", id: "1" };
  // Wait for abort or long delay.
  let waited = 0;
  while (!signal.aborted && waited < 5000) {
    await sleep(10);
    waited += 10;
  }
  if (!signal.aborted) yield { event: "late", data: "second", id: "2" };
}

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.get("/slow", async (req) => Response.sse(slow(req.signal.clone())));
  app.get("/text", async (_req) => new Response("not sse"));

  const client = testClient(app);

  // Reject non-SSE routes.
  let err404 = "";
  try {
    await client.sse("/missing");
  } catch (e) {
    err404 = e.message;
  }
  assert(err404.includes("404"), "expected 404 error, got: " + err404);

  let errCt = "";
  try {
    await client.sse("/text");
  } catch (e) {
    errCt = e.message;
  }
  assert(
    errCt.includes("text/event-stream"),
    "expected content-type error, got: " + errCt,
  );

  // Timeout on slow stream, then clean early cancel without waiting 5s.
  const sse = await client.sse("/slow", { timeoutMs: 2000 });
  const first = await sse.next();
  assert(first !== null && first!.data === "first", "expected first event");

  let timedOut = "";
  try {
    await sse.next(60);
  } catch (e) {
    timedOut = e.message;
  }
  assert(
    timedOut.includes("timed out"),
    "expected timeout error, got: " + timedOut,
  );

  const t0 = performance.now();
  await sse.close();
  const elapsed = performance.now() - t0;
  assert(elapsed < 1000.0, "close took too long: " + String(elapsed));
  assert(sse.closed, "should be closed");
  assert((await sse.next()) === null, "next after close should be null");

  console.log("ok");
}
`,
  );
  same(out, "ok", "sse_timeout_cancel");
});

test("WebSocket close with slow/non-responding handler tears down without panic or leak", () => {
  const out = runCompiled(
    "ws_slow_close",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  let app = new Router();
  app.ws("/stuck", async (ws, _req) => {
    // Sends periodically without draining incoming close frames, simulating a stuck handler.
    ws.send("hello");
    for (let i = 0; i < 30; i++) {
      await sleep(100);
      ws.send("tick-" + String(i));
    }
  });

  const client = testClient(app);
  const ws = await client.ws("/stuck", { timeoutMs: 2000 });
  assert((await ws.receiveText()) === "hello", "expected hello");

  // Close with a short timeout while the server handler is still sleeping and writing.
  const closed = await ws.close(1000, "giving up", 80);
  assert(ws.closed, "ws should be closed");
  assert(closed.code === 1006, "expected 1006 on timed-out close, got " + String(closed.code));
  console.log("ok");
}
`,
  );
  same(out, "ok", "ws_slow_close");
});

test("SSE early close triggers underlying ReadableStream cancel callback", () => {
  const out = runCompiled(
    "sse_stream_cancel",
    `
import { testClient } from "std:testclient";

async function main(): Promise<void> throws Error {
  const state = shared({ cancelled: new Atomic(0) });
  const seen = state.clone();
  let app = new Router();
  app.get("/custom-sse", async (_req) => {
    const hit = seen.clone();
    const stream = new ReadableStream<u8[]>({
      start: (controller) => {
        controller.enqueue(new TextEncoder().encode("event: ping\\ndata: one\\n\\n"));
      },
      cancel: (_reason) => {
        hit.cancelled.add(1);
      },
    });
    let headers = new Headers();
    headers.set("content-type", "text/event-stream");
    return new Response(stream, { status: 200, headers: headers });
  });

  const client = testClient(app);
  const sse = await client.sse("/custom-sse", { timeoutMs: 2000 });
  const first = await sse.next();
  assert(first !== null && first!.event === "ping" && first!.data === "one", "expected first event");
  await sse.close();
  assert(sse.closed, "expected closed");
  assert(state.cancelled.load() === 1, "expected ReadableStream cancel callback to run once, got " + String(state.cancelled.load()));
  console.log("ok");
}
`,
  );
  same(out, "ok", "sse_stream_cancel");
});
