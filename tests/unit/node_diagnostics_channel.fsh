// node:diagnostics_channel: Channel, subscribe/unsubscribe/hasSubscribers, TracingChannel,
// and std HTTP server / fetch channel publishing, compiled with this tree's compiler and
// run with FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-diag-channel-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

test(
  "node:diagnostics_channel Channel pub/sub, re-entrant unsubscribe, and aliases",
  () => {
    const out = runProgram(
      "channel",
      `import {
  channel,
  subscribe,
  unsubscribe,
  hasSubscribers,
  type ChannelListener,
  type DiagnosticMessage,
} from "node:diagnostics_channel";
import { channel as bareChannel } from "diagnostics_channel";
import { hasSubscribers as stdHasSubscribers } from "std:diagnostics_channel";

const topLog = lazy(() => new Lock<string[]>([]));

function asStr(v: Json): string {
  return typeof v === "string" ? v : "";
}

function topHandler(msg: DiagnosticMessage, name: string): void {
  topLog.update((items) => {
    items.push(name + ":" + asStr(msg));
  });
}

function main(): void {
  assert(!hasSubscribers("app:events"), "initially no subscribers");
  const ch1 = channel("app:events");
  const ch2 = bareChannel("app:events");
  assert(ch1.name === "app:events", "channel name");
  assert(!ch1.hasSubscribers, "ch1 no subscribers");
  assert(!ch2.hasSubscribers, "ch2 no subscribers");

  // Publish with no subscribers is a no-op.
  ch1.publish("ignored");

  // Top-level function subscribe / publish / unsubscribe.
  const topSub: ChannelListener = topHandler;
  subscribe("app:events", topSub.clone());
  assert(hasSubscribers("app:events"), "hasSubscribers true");
  assert(stdHasSubscribers("app:events"), "std alias sees subscribers");
  assert(ch1.hasSubscribers && ch2.hasSubscribers, "both handles see subscribers");

  ch2.publish("hello");
  const gotTop = topLog.update((items) => items.clone());
  assert(gotTop.length === 1 && gotTop[0] === "app:events:hello", "topHandler received");

  assert(unsubscribe("app:events", topSub.clone()), "unsubscribe topHandler returns true");
  assert(!unsubscribe("app:events", topSub), "second unsubscribe returns false");
  assert(!ch1.hasSubscribers, "no subscribers after unsubscribe");
  assert(!hasSubscribers("app:events"), "top-level hasSubscribers false");

  ch1.publish("after-unsub");
  assert(topLog.update((items) => items.length) === 1, "no delivery after unsubscribe");

  // Re-entrant unsubscribe inside subscriber must not deadlock.
  const events = shared({ log: new Lock<string[]>([]) });
  const sink = events.clone();
  const reentrantCh = channel("app:reentrant");
  const selfSub = shared({ holder: new Lock<ChannelListener[]>([]) });
  const selfHolder = selfSub.clone();
  const onceListener: ChannelListener = move (msg: DiagnosticMessage, name: string) => {
    sink.log.update((items) => {
      items.push(name + ":" + asStr(msg));
    });
    const mine = selfHolder.holder.update((h) => h.pop());
    if (mine !== null) {
      const removed = unsubscribe("app:reentrant", mine);
      assert(removed, "re-entrant unsubscribe succeeded");
    }
  };
  selfSub.holder.update((h) => {
    h.push(onceListener.clone());
  });
  reentrantCh.subscribe(onceListener.clone());
  assert(reentrantCh.hasSubscribers, "re-entrant subscribed");
  reentrantCh.publish("first");
  assert(!reentrantCh.hasSubscribers, "re-entrant unsubscribed itself");
  reentrantCh.publish("second");
  const reLog = events.log.update((items) => items.clone());
  assert(reLog.length === 1 && reLog[0] === "app:reentrant:first", "delivered exactly once");

  console.log("ok");
}
`,
    );
    same(out, "ok\n", "channel stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:diagnostics_channel TracingChannel traceSync and tracePromise",
  () => {
    const out = runProgram(
      "tracing",
      `import {
  tracingChannel,
  type ChannelListener,
  type DiagnosticMessage,
} from "node:diagnostics_channel";

function main(): void {
  const tc = tracingChannel("app:work");
  assert(tc.start.name === "tracing:app:work:start", "start name");
  assert(tc.end.name === "tracing:app:work:end", "end name");
  assert(tc.asyncStart.name === "tracing:app:work:asyncStart", "asyncStart name");
  assert(tc.asyncEnd.name === "tracing:app:work:asyncEnd", "asyncEnd name");
  assert(tc.error.name === "tracing:app:work:error", "error name");
  assert(!tc.hasSubscribers, "initially no subscribers");

  // Fast path when unsubscribed.
  const fastVal = tc.traceSync((): i64 => 41 + 1);
  assert(fastVal === 42, "fast traceSync result");

  const trace = shared({ events: new Lock<string[]>([]) });
  const pushEvent = (label: string): ChannelListener => {
    const sink = trace.clone();
    return move (msg: DiagnosticMessage, _name: string) => {
      const op = msg.op;
      const suffix = typeof op === "string" ? ":" + op : "";
      sink.events.update((items) => {
        items.push(label + suffix);
      });
    };
  };

  const onStart = pushEvent("start");
  const onEnd = pushEvent("end");
  const onAsyncStart = pushEvent("asyncStart");
  const onAsyncEnd = pushEvent("asyncEnd");
  const onError = pushEvent("error");

  tc.subscribe({
    start: onStart.clone(),
    end: onEnd.clone(),
    asyncStart: onAsyncStart.clone(),
    asyncEnd: onAsyncEnd.clone(),
    error: onError.clone(),
  });
  assert(tc.hasSubscribers, "hasSubscribers true");

  // traceSync success.
  let syncCtx = new Map<string, Json>();
  syncCtx.set("op", "add");
  const sum = tc.traceSync((): i64 => 10 + 20, syncCtx);
  assert(sum === 30, "traceSync success value");
  const afterSyncOk = trace.events.update((items) => {
    const copy = items.clone();
    items.splice(0, items.length as i64);
    return copy;
  });
  assert(
    afterSyncOk.join(",") === "start:add,end:add",
    "traceSync success order: " + afterSyncOk.join(","),
  );

  // traceSync error.
  let errCtx = new Map<string, Json>();
  errCtx.set("op", "boom");
  let caughtSync = false;
  try {
    tc.traceSync((): i64 throws Error => {
      throw new Error("sync failure");
    }, errCtx);
  } catch (e) {
    caughtSync = e.message === "sync failure";
  }
  assert(caughtSync, "traceSync re-threw error");
  const afterSyncErr = trace.events.update((items) => {
    const copy = items.clone();
    items.splice(0, items.length as i64);
    return copy;
  });
  assert(
    afterSyncErr.join(",") === "start:boom,error:boom,end:boom",
    "traceSync error order: " + afterSyncErr.join(","),
  );

  // Unsubscribe all.
  const allRemoved = tc.unsubscribe({
    start: onStart,
    end: onEnd,
    asyncStart: onAsyncStart,
    asyncEnd: onAsyncEnd,
    error: onError,
  });
  assert(allRemoved, "unsubscribe returned true");
  assert(!tc.hasSubscribers, "no subscribers after unsubscribe");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "tracing sync stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:diagnostics_channel TracingChannel tracePromise resolve and reject",
  () => {
    const out = runProgram(
      "tracing-promise",
      `import {
  tracingChannel,
  type ChannelListener,
  type DiagnosticMessage,
} from "node:diagnostics_channel";

async function main(): Promise<void> {
  const tc = tracingChannel("app:async");
  assert(!tc.hasSubscribers, "initially no subscribers");

  const fast = await tc.tracePromise(async (): Promise<i64> => {
    await sleep(1);
    return 7;
  });
  assert(fast === 7, "fast tracePromise result");

  const trace = shared({ events: new Lock<string[]>([]) });
  const pushEvent = (label: string): ChannelListener => {
    const sink = trace.clone();
    return move (msg: DiagnosticMessage, _name: string) => {
      const op = msg.op;
      const suffix = typeof op === "string" ? ":" + op : "";
      sink.events.update((items) => {
        items.push(label + suffix);
      });
    };
  };

  const onStart = pushEvent("start");
  const onEnd = pushEvent("end");
  const onAsyncStart = pushEvent("asyncStart");
  const onAsyncEnd = pushEvent("asyncEnd");
  const onError = pushEvent("error");

  tc.subscribe({
    start: onStart.clone(),
    end: onEnd.clone(),
    asyncStart: onAsyncStart.clone(),
    asyncEnd: onAsyncEnd.clone(),
    error: onError.clone(),
  });

  // Resolve case.
  let okCtx = new Map<string, Json>();
  okCtx.set("op", "ok");
  const val = await tc.tracePromise(async (): Promise<string> => {
    await sleep(1);
    return "done";
  }, okCtx);
  assert(val === "done", "tracePromise resolved value");
  const afterOk = trace.events.update((items) => {
    const copy = items.clone();
    items.splice(0, items.length as i64);
    return copy;
  });
  assert(
    afterOk.join(",") === "start:ok,end:ok,asyncStart:ok,asyncEnd:ok",
    "tracePromise resolve order: " + afterOk.join(","),
  );

  // Reject case.
  let rejCtx = new Map<string, Json>();
  rejCtx.set("op", "rej");
  let caught = false;
  try {
    await tc.tracePromise(async (): Promise<string> throws Error => {
      await sleep(1);
      throw new Error("async failure");
    }, rejCtx);
  } catch (e) {
    caught = e.message === "async failure";
  }
  assert(caught, "tracePromise re-threw rejection");
  const afterRej = trace.events.update((items) => {
    const copy = items.clone();
    items.splice(0, items.length as i64);
    return copy;
  });
  assert(
    afterRej.join(",") === "start:rej,end:rej,error:rej,asyncStart:rej,asyncEnd:rej",
    "tracePromise reject order: " + afterRej.join(","),
  );

  // Immediate rejection before any await inside an async callback.
  let immCtx = new Map<string, Json>();
  immCtx.set("op", "imm-rej");
  let caughtImm = false;
  try {
    await tc.tracePromise(async (): Promise<string> throws Error => {
      throw new Error("immediate failure in tracePromise");
    }, immCtx);
  } catch (e) {
    caughtImm = e.message === "immediate failure in tracePromise";
  }
  assert(caughtImm, "tracePromise re-threw immediate async error");
  const afterImm = trace.events.update((items) => {
    const copy = items.clone();
    items.splice(0, items.length as i64);
    return copy;
  });
  assert(
    afterImm.join(",") === "start:imm-rej,end:imm-rej,error:imm-rej,asyncStart:imm-rej,asyncEnd:imm-rej",
    "tracePromise immediate reject order: " + afterImm.join(","),
  );

  tc.unsubscribe({
    start: onStart,
    end: onEnd,
    asyncStart: onAsyncStart,
    asyncEnd: onAsyncEnd,
    error: onError,
  });
  assert(!tc.hasSubscribers, "unsubscribed cleanly");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "tracing promise stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:diagnostics_channel HTTP server and fetch publish standard Node channels",
  () => {
    const out = runProgram(
      "http-channels",
      `import {
  subscribe,
  unsubscribe,
  hasSubscribers,
  type ChannelListener,
  type DiagnosticMessage,
} from "node:diagnostics_channel";

async function main(): Promise<void> throws IoError | AbortError {
  const names = [
    "http.server.request.start",
    "http.server.response.finish",
    "undici:request:create",
    "undici:request:headers",
    "undici:request:trailers",
    "undici:request:error",
  ];
  for (const n of names) {
    assert(!hasSubscribers(n), n + " initially false");
  }

  const log = shared({ items: new Lock<string[]>([]) });

  const makeSub = (tag: string): ChannelListener => {
    const sink = log.clone();
    return move (msg: DiagnosticMessage, name: string) => {
      const mVal = msg.request.method;
      const pVal = msg.request.path;
      const method = typeof mVal === "string" ? mVal : "";
      const path = typeof pVal === "string" ? pVal : "";
      let extra = "";
      if (tag === "srv-finish" || tag === "undici-headers" || tag === "undici-trailers") {
        const sVal = msg.response.statusCode;
        extra = ":" + (typeof sVal === "number" ? String(sVal as i64) : "");
      } else if (tag === "undici-error") {
        extra = ":" + (typeof msg.error.message === "string" ? "err" : "none");
      }
      sink.items.update((arr) => {
        arr.push(name + "|" + method + "|" + path + extra);
      });
    };
  };

  const sStart = makeSub("srv-start");
  const sFinish = makeSub("srv-finish");
  const uCreate = makeSub("undici-create");
  const uHeaders = makeSub("undici-headers");
  const uTrailers = makeSub("undici-trailers");
  const uError = makeSub("undici-error");

  subscribe("http.server.request.start", sStart.clone());
  subscribe("http.server.response.finish", sFinish.clone());
  subscribe("undici:request:create", uCreate.clone());
  subscribe("undici:request:headers", uHeaders.clone());
  subscribe("undici:request:trailers", uTrailers.clone());
  subscribe("undici:request:error", uError.clone());

  for (const n of names) {
    assert(hasSubscribers(n), n + " subscribed");
  }

  const stopper = new AbortController();
  const server = await serve(
    { hostname: "127.0.0.1", port: 0, signal: stopper.signal },
    async (req: Request): Promise<Response> => {
      return new Response("pong:" + req.path, { status: 201 });
    },
  );
  const port = server.port;
  const res = await fetch("http://127.0.0.1:" + String(port) + "/ping");
  const body = await res.text();
  assert(res.status === 201 && body === "pong:/ping", "fetch response");

  // Trigger an undici:request:error via an already-aborted signal.
  const ac = new AbortController();
  ac.abort();
  let fetchFailed = false;
  try {
    await fetch("http://127.0.0.1:" + String(port) + "/aborted", {
      signal: ac.signal,
    });
  } catch (_e) {
    fetchFailed = true;
  }
  assert(fetchFailed, "aborted fetch failed");

  stopper.abort();
  await server.finished;

  const entries = log.items.update((arr) => arr.clone());
  assert(
    entries.includes("http.server.request.start|GET|/ping"),
    "missing http.server.request.start: " + entries.join("; "),
  );
  assert(
    entries.includes("http.server.response.finish|GET|/ping:201"),
    "missing http.server.response.finish: " + entries.join("; "),
  );
  assert(
    entries.includes("undici:request:create|GET|/ping"),
    "missing undici:request:create: " + entries.join("; "),
  );
  assert(
    entries.includes("undici:request:headers|GET|/ping:201"),
    "missing undici:request:headers: " + entries.join("; "),
  );
  assert(
    entries.includes("undici:request:trailers|GET|/ping:201"),
    "missing undici:request:trailers: " + entries.join("; "),
  );
  assert(
    entries.includes("undici:request:error|GET|/aborted:err"),
    "missing undici:request:error: " + entries.join("; "),
  );

  assert(unsubscribe("http.server.request.start", sStart), "unsub srv start");
  assert(unsubscribe("http.server.response.finish", sFinish), "unsub srv finish");
  assert(unsubscribe("undici:request:create", uCreate), "unsub uCreate");
  assert(unsubscribe("undici:request:headers", uHeaders), "unsub uHeaders");
  assert(unsubscribe("undici:request:trailers", uTrailers), "unsub uTrailers");
  assert(unsubscribe("undici:request:error", uError), "unsub uError");

  for (const n of names) {
    assert(!hasSubscribers(n), n + " false after unsubscribe");
  }
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "http channels stdout");
  },
  { timeout: 120_000 },
);
