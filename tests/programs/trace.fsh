// case: trace_context
// expect: a child shares its parent's trace: true
// expect: a child names its parent: true
// expect: a root has no parent: true
// expect: ids are lowercase hex, 32 digits and 16: true
// expect: the parent is current again after end: true
// expect: ending twice changes nothing: true
// expect: a span after an await is still a child: true
// expect: a spawned task's span is a child of the spawner's: true
// expect: the spawner's current span is still its own: true
// expect: a new trace starts once every span has ended: true
// expect: ending a span that isn't current leaves the current one: true
// The current span follows its task through awaits and into the tasks it spawns. Ids are
// random, so each line says how two of them relate. The endpoint is this program's own server.
import { span, configureTracing } from "std:trace";

async function collect(got: shared<{ port: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (_req: Request) => new Response("{}"));
  await server.finished;
}

async function inTask(parent: string, trace: string): Promise<boolean> {
  let s = span("in a task");
  await sleep(1);
  const ok = s.parentSpanId === parent && s.traceId === trace;
  s.end();
  return ok;
}

async function main(): Promise<void> {
  const got = shared({ port: new Atomic(0) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 10 });
  let root = span("root");
  let child = span("child");
  console.log("a child shares its parent's trace:", child.traceId === root.traceId);
  console.log("a child names its parent:", child.parentSpanId === root.spanId);
  console.log("a root has no parent:", root.parentSpanId === "");
  console.log("ids are lowercase hex, 32 digits and 16:", /^[0-9a-f]{32}$/.test(root.traceId) && /^[0-9a-f]{16}$/.test(child.spanId));
  child.end();
  let second = span("second");
  console.log("the parent is current again after end:", second.parentSpanId === root.spanId);
  second.end();
  second.end();
  let third = span("third");
  console.log("ending twice changes nothing:", third.parentSpanId === root.spanId);
  third.end();
  await sleep(1);
  let later = span("later");
  console.log("a span after an await is still a child:", later.parentSpanId === root.spanId && later.traceId === root.traceId);
  later.end();
  const task = spawn(inTask(root.spanId, root.traceId));
  let beside = span("beside the task");
  const inherited = await task;
  console.log("a spawned task's span is a child of the spawner's:", inherited);
  console.log("the spawner's current span is still its own:", beside.parentSpanId === root.spanId);
  beside.end();
  root.end();
  let fresh = span("fresh");
  console.log("a new trace starts once every span has ended:", fresh.parentSpanId === "" && fresh.traceId !== root.traceId);
  let inner = span("inner");
  fresh.end();
  let under = span("under the one still open");
  console.log("ending a span that isn't current leaves the current one:", under.parentSpanId === inner.spanId);
  under.end();
  inner.end();
}
// case: trace_off
// expect: ids are empty when tracing is off: true true true
// An empty endpoint is off whatever OTEL_EXPORTER_OTLP_ENDPOINT says where this runs.
import { span, configureTracing } from "std:trace";

async function main(): Promise<void> {
  configureTracing({ endpoint: "" });
  let s = span("unseen");
  s.set("key", "value");
  let under = span("under it");
  console.log("ids are empty when tracing is off:", s.traceId === "", s.spanId === "", under.parentSpanId === "");
  under.end();
  s.end();
}
// case: trace_export
// expect: POST /v1/traces
// expect: content-type: application/json
// expect: service.name: golden
// expect: load "user" <- checkout, same trace: true, kind 1, times in nanoseconds: true
// expect:   user.id: string ada
// expect:   rows: int 42
// expect:   cached: bool true
// expect: checkout <- nothing, same trace: true, kind 1, times in nanoseconds: true
// expect: flushed: 1 batch
// expect: main returns with a span still to send
// expect: POST /v1/traces
// expect: content-type: application/json
// expect: service.name: golden
// expect: last <- nothing, same trace: true, kind 1, times in nanoseconds: true
// A stand-in collector in the same program prints what it is sent: one batch at flushTraces,
// and one the batch timer sends after main has returned, which the program waits for.
import { span, configureTracing, flushTraces } from "std:trace";

type Sent = { resourceSpans: { resource: { attributes: { key: string; value: { stringValue?: string } }[] }; scopeSpans: { spans: { traceId: string; spanId: string; parentSpanId?: string; name: string; kind: i64; startTimeUnixNano: string; endTimeUnixNano: string; attributes: { key: string; value: AnyValue }[] }[] }[] }[] };
// An attribute's value, under the name of its type.
type AnyValue = { stringValue?: string; intValue?: string; boolValue?: boolean };

function typed(v: Ref<AnyValue>): string {
  const text = v.stringValue;
  if (text !== null) return "string " + text;
  const int = v.intValue;
  if (int !== null) return "int " + int;
  const bool = v.boolValue;
  return bool !== null ? "bool " + String(bool) : "?";
}

// A batch as lines: each span, the span in the batch that is its parent, and its attributes.
function described(text: string): string {
  let out = "";
  try {
    const sent = JSON.parse<Sent>(text);
    for (const r of sent.resourceSpans) {
      for (const a of r.resource.attributes) out += a.key + ": " + (a.value.stringValue ?? "?") + "\n";
      for (const scope of r.scopeSpans) {
        for (const s of scope.spans) {
          let parent = s.parentSpanId === null ? "nothing" : "a span not in the batch";
          for (const other of scope.spans) if (s.parentSpanId === other.spanId) parent = other.name;
          const timed = /^[0-9]{19}$/.test(s.startTimeUnixNano) && /^[0-9]{19}$/.test(s.endTimeUnixNano) && s.endTimeUnixNano >= s.startTimeUnixNano;
          out += s.name + " <- " + parent + ", same trace: " + String(s.traceId === scope.spans[0].traceId) + ", kind " + String(s.kind) + ", times in nanoseconds: " + String(timed) + "\n";
          for (const a of s.attributes) out += "  " + a.key + ": " + typed(a.value) + "\n";
        }
      }
    }
  } catch (e) {
    out += "not the JSON expected: " + text + "\n";
  }
  return out;
}

async function collect(got: shared<{ port: Atomic<i64>; posts: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const counted = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const head = req.method + " " + req.path + "\ncontent-type: " + (req.headers.get("content-type") ?? "none") + "\n";
    const body = await req.text();
    counted.posts.add(1);
    // One write, so a line of main's can't land inside a batch's.
    console.log(head + described(body).trimEnd());
    return new Response("{}");
  });
  await server.finished;
}

async function main(): Promise<void> {
  const got = shared({ port: new Atomic(0), posts: new Atomic(0) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  // The delay is long enough that only the flush sends the first batch.
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 2000 });
  let checkout = span("checkout");
  let load = span("load \"user\"");
  load.set("user.id", "ada");
  load.set("rows", 42);
  load.set("cached", true);
  load.end();
  load.set("late", "dropped");
  checkout.end();
  await flushTraces();
  console.log("flushed:", got.posts.load(), "batch");
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 20 });
  let last = span("last");
  console.log("main returns with a span still to send");
  last.end();
}
// case: trace_serve
// expect: /users/7 gave 200 ok
// expect: /boom gave 500
// expect: /plain gave 200 ok
// expect: /users/8 gave 200 ok
// expect: batches by the time serve returned: 1
// expect: service.name: golden
// expect: load user <- GET, kind 1, in the caller's trace: true
// expect:   user.id: int 7
// expect: GET <- the caller's span, kind 2, in the caller's trace: true
// expect:   http.request.method: string GET
// expect:   url.path: string /users/7
// expect:   http.response.status_code: int 200
// expect: GET <- nothing, kind 2, in the caller's trace: false
// expect:   http.request.method: string GET
// expect:   url.path: string /boom
// expect:   http.response.status_code: int 500
// expect: GET <- nothing, kind 2, in the caller's trace: false
// expect:   http.request.method: string GET
// expect:   url.path: string /plain
// expect:   http.response.status_code: int 200
// expect: /plain gave 200 ok
// expect: batches from a server with trace: false: 0
// serve gives each request a span its handler's spans go under. A traceparent header puts it
// in its caller's trace, a malformed one is ignored, and one whose caller didn't sample the
// trace is followed but not exported. A handler that panics still ends its span, with the 500
// its client gets. The spans go out as serve returns, and a server with trace: false has none.
import { span, configureTracing, flushTraces } from "std:trace";

type Sent = { resourceSpans: { resource: { attributes: { key: string; value: AnyValue }[] }; scopeSpans: { spans: { traceId: string; spanId: string; parentSpanId?: string; name: string; kind: i64; attributes: { key: string; value: AnyValue }[] }[] }[] }[] };
// An attribute's value, under the name of its type.
type AnyValue = { stringValue?: string; intValue?: string; boolValue?: boolean };

// The caller's trace and span, as its traceparent header names them.
const TRACE = "0af7651916cd43dd8448eb211c80319c";
const CALLER = "b7ad6b7169203331";

function typed(v: Ref<AnyValue>): string {
  const text = v.stringValue;
  if (text !== null) return "string " + text;
  const int = v.intValue;
  if (int !== null) return "int " + int;
  const bool = v.boolValue;
  return bool !== null ? "bool " + String(bool) : "?";
}

// A batch as lines: each span, what it is under, and its attributes.
function described(text: string): string {
  let out = "";
  try {
    const sent = JSON.parse<Sent>(text);
    for (const r of sent.resourceSpans) {
      for (const a of r.resource.attributes) out += a.key + ": " + typed(a.value).slice(7) + "\n";
      for (const scope of r.scopeSpans) {
        for (const s of scope.spans) {
          let parent = s.parentSpanId === null ? "nothing" : s.parentSpanId === CALLER ? "the caller's span" : "a span not in the batch";
          for (const other of scope.spans) if (s.parentSpanId === other.spanId) parent = other.name;
          out += s.name + " <- " + parent + ", kind " + String(s.kind) + ", in the caller's trace: " + String(s.traceId === TRACE) + "\n";
          for (const a of s.attributes) out += "  " + a.key + ": " + typed(a.value) + "\n";
        }
      }
    }
  } catch (e) {
    out += "not the JSON expected: " + text + "\n";
  }
  return out;
}

async function collect(got: shared<{ port: Atomic<i64>; posts: Lock<string[]> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const kept = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    kept.posts.update((p) => { p.push(body); });
    return new Response("{}");
  });
  await server.finished;
}

async function app(found: shared<{ port: Atomic<i64> }>, stop: AbortSignal, traced: boolean): Promise<void> throws IoError {
  const seen = found.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", signal: stop, trace: traced, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    assert(req.path !== "/boom", "the handler gives up");
    if (req.path.startsWith("/users/")) {
      let s = span("load user");
      s.set("user.id", parseInt(req.path.slice(7)) ?? 0);
      await sleep(1);
      s.end();
    }
    return new Response("ok");
  });
  await server.finished;
}

async function get(port: i64, path: string, traceparent: string): Promise<string> throws IoError | AbortError {
  let h = new Headers();
  if (traceparent.length > 0) h.set("traceparent", traceparent);
  const res = await fetch("http://127.0.0.1:" + String(port) + path, { headers: h });
  const text = await res.text();
  return path + " gave " + String(res.status) + (text.length > 0 ? " " + text : "");
}

async function main(): Promise<void> throws IoError | AbortError {
  const got = shared({ port: new Atomic(0), posts: new Lock<string[]>([]) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  // The delay is long enough that only serve's return sends the batch.
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 5000 });
  const found = shared({ port: new Atomic(0) });
  const ctl = new AbortController();
  const server = spawn(app(found.clone(), ctl.signal, true));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const sampled = await get(port, "/users/7", "00-" + TRACE + "-" + CALLER + "-01");
  console.log(sampled);
  const panicked = await get(port, "/boom", "");
  console.log(panicked);
  const malformed = await get(port, "/plain", "00-" + TRACE + "-" + CALLER);
  console.log(malformed);
  const unsampled = await get(port, "/users/8", "00-" + TRACE + "-" + CALLER + "-00");
  console.log(unsampled);
  ctl.abort();
  await server;
  const posts = got.posts.update((p) => p.splice(0));
  console.log("batches by the time serve returned:", posts.length);
  for (const body of posts) console.log(described(body).trimEnd());

  const quiet = shared({ port: new Atomic(0) });
  const second = new AbortController();
  const untraced = spawn(app(quiet.clone(), second.signal, false));
  while (quiet.port.load() === 0) await sleep(1);
  const plain = await get(quiet.port.load(), "/plain", "");
  console.log(plain);
  second.abort();
  await untraced;
  await flushTraces();
  console.log("batches from a server with trace: false:", got.posts.update((p) => p.length));
}
// case: trace_using
// expect: 1
// expect: caught: no such user
// expect: true true
// expect: early <- nothing
// expect:   stopped: bool true
// expect: failing <- nothing
// expect: inner <- outer
// expect: again <- outer
// expect: outer <- nothing
// A span bound with 'using' ends where its scope does, however the scope is left: at an early
// return, at a throw, and at a block's end, the span around it current again.
import { span, configureTracing, flushTraces } from "std:trace";

type Sent = { resourceSpans: { scopeSpans: { spans: { spanId: string; parentSpanId?: string; name: string; attributes: { key: string; value: { boolValue?: boolean } }[] }[] }[] }[] };

function early(stop: boolean): i64 {
  using s = span("early");
  s.set("stopped", stop);
  if (stop) return 1;
  return 2;
}

function failing(): void throws Error {
  using s = span("failing");
  throw new Error("no such user");
}

async function nested(): Promise<void> {
  using outer = span("outer");
  await sleep(1);
  let inside = false;
  {
    using inner = span("inner");
    inside = inner.parentSpanId === outer.spanId;
  }
  using again = span("again");
  console.log(inside, again.parentSpanId === outer.spanId);
}

async function collect(got: shared<{ port: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    let out = "";
    try {
      const sent = JSON.parse<Sent>(body);
      for (const r of sent.resourceSpans) {
        for (const scope of r.scopeSpans) {
          for (const s of scope.spans) {
            let parent = s.parentSpanId === null ? "nothing" : "a span not in the batch";
            for (const other of scope.spans) if (s.parentSpanId === other.spanId) parent = other.name;
            out += s.name + " <- " + parent + "\n";
            for (const a of s.attributes) out += "  " + a.key + ": bool " + String(a.value.boolValue ?? false) + "\n";
          }
        }
      }
    } catch (e) {
      out = "not the JSON expected: " + body;
    }
    console.log(out.trimEnd());
    return new Response("{}");
  });
  await server.finished;
}

async function main(): Promise<void> {
  const got = shared({ port: new Atomic(0) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 5000 });
  console.log(early(true));
  try {
    failing();
  } catch (e) {
    console.log("caught:", e.message);
  }
  await nested();
  await flushTraces();
}
// case: trace_sync_main
// expect: main returns
// expect: startup <- nothing
// A program that traces runs on the async runtime, as one that sets timers does, so a main that
// isn't async can still end a span: the batch goes out after main returns. Main can't await the
// stand-in collector, so it polls for it.
import { span, configureTracing } from "std:trace";

type Sent = { resourceSpans: { scopeSpans: { spans: { parentSpanId?: string; name: string }[] }[] }[] };

declare function usleep(microseconds: u32): i32;

async function collect(got: shared<{ port: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    try {
      const sent = JSON.parse<Sent>(body);
      for (const s of sent.resourceSpans[0].scopeSpans[0].spans) console.log(s.name + " <- " + (s.parentSpanId === null ? "nothing" : "a span"));
    } catch (e) {
      console.log("not the JSON expected: " + body);
    }
    return new Response("{}");
  });
  await server.finished;
}

function main() {
  const got = shared({ port: new Atomic(0) });
  spawn(collect(got.clone()));
  // The collector listens on another worker thread; five seconds is far more than it needs.
  for (let i = 0; i < 5000 && got.port.load() === 0; i++) unsafe { usleep(1000) };
  if (got.port.load() === 0) {
    console.log("the collector never listened");
    return;
  }
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 10 });
  using s = span("startup");
  console.log("main returns");
}
// case: trace_beside_std_modules
// expect: 200 unset true
// A program with the HTTP library has std's tracing too, beside std modules that declare the C
// functions they call: the environment's and the random source's among them.
import { randomUUID } from "node:crypto";

async function main(): Promise<void> {
  const r = new Response("x");
  console.log(r.status, process.env.FISH_GOLDEN_UNSET ?? "unset", randomUUID().length === 36);
}
// case: trace_fetch
// expect: /ok gave 200, traceparent in outer's trace: true, sampled: true
// expect: /fail gave 500
// expect: refused: io
// expect: service.name: golden
// expect: GET <- outer, kind 3, sent as traceparent: true
// expect:   http.request.method: string GET
// expect:   url.full: string http://127.0.0.1:PORT/ok
// expect:   server.address: string 127.0.0.1
// expect:   server.port: int PORT
// expect:   http.response.status_code: int 200
// expect: GET <- outer, kind 3, sent as traceparent: true
// expect:   http.request.method: string GET
// expect:   url.full: string http://127.0.0.1:PORT/fail
// expect:   server.address: string 127.0.0.1
// expect:   server.port: int PORT
// expect:   http.response.status_code: int 500
// expect:   error.type: string 500
// expect:   status: 2, with a message: false
// expect: GET <- outer, kind 3, sent as traceparent: false
// expect:   http.request.method: string GET
// expect:   url.full: string http://127.0.0.1:1/
// expect:   server.address: string 127.0.0.1
// expect:   server.port: int 1
// expect:   status: 2, with a message: true
// expect: outer <- nothing, kind 1, sent as traceparent: false
// fetch opens a client span under the current one and sends a traceparent naming it; a 5xx and a
// connection refused fail the span. One server with trace: false answers the fetches, echoing the
// traceparent it got, and stands in for the collector.
import { span, configureTracing, flushTraces } from "std:trace";

type Sent = { resourceSpans: { resource: { attributes: { key: string; value: AnyValue }[] }; scopeSpans: { spans: { traceId: string; spanId: string; parentSpanId?: string; name: string; kind: i64; attributes: { key: string; value: AnyValue }[]; status?: { code: i64; message: string } }[] }[] }[] };
type AnyValue = { stringValue?: string; intValue?: string; boolValue?: boolean };
type Got = shared<{ port: Atomic<i64>; parents: Lock<string[]> }>;

function typed(v: Ref<AnyValue>): string {
  const text = v.stringValue;
  if (text !== null) return "string " + text;
  const int = v.intValue;
  if (int !== null) return "int " + int;
  const bool = v.boolValue;
  return bool !== null ? "bool " + String(bool) : "?";
}

// A batch as lines: each span, its parent in the batch, whether a traceparent the server got
// named it, its attributes with the server's port as PORT, and its status when it has one.
function described(text: string, parents: Ref<string[]>, port: string): string {
  let out = "";
  try {
    const sent = JSON.parse<Sent>(text);
    for (const r of sent.resourceSpans) {
      for (const a of r.resource.attributes) out += a.key + ": " + typed(a.value).slice(7) + "\n";
      for (const scope of r.scopeSpans) {
        for (const s of scope.spans) {
          let parent = s.parentSpanId === null ? "nothing" : "a span not in the batch";
          for (const other of scope.spans) if (s.parentSpanId === other.spanId) parent = other.name;
          out += s.name + " <- " + parent + ", kind " + String(s.kind) + ", sent as traceparent: " + String(parents.includes(s.spanId.clone())) + "\n";
          for (const a of s.attributes) out += "  " + a.key + ": " + typed(a.value).replaceAll(port, "PORT") + "\n";
          const status = s.status.clone();
          if (status !== null) out += "  status: " + String(status.code) + ", with a message: " + String(status.message.length > 0) + "\n";
        }
      }
    }
  } catch (e) {
    out += "not the JSON expected: " + text + "\n";
  }
  return out;
}

async function answer(got: Got): Promise<void> throws IoError {
  const seen = got.clone();
  const kept = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/v1/traces") {
      const body = await req.text();
      const parents = kept.parents.update((p) => p.clone());
      console.log(described(body, parents, String(kept.port.load())).trimEnd());
      return new Response("{}");
    }
    const given = req.headers.get("traceparent") ?? "";
    const id = given.slice(36, 52);
    kept.parents.update((p) => { p.push(id); });
    return new Response(given, { status: req.path === "/fail" ? 500 : 200 });
  });
  await server.finished;
}

async function main(): Promise<void> {
  const got: Got = shared({ port: new Atomic(0), parents: new Lock<string[]>([]) });
  spawn(answer(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(got.port.load());
  configureTracing({ endpoint: base, serviceName: "golden", batchDelay: 2000 });
  let outer = span("outer");
  try {
    const ok = await fetch(base + "/ok");
    const tp = await ok.text();
    console.log("/ok gave " + String(ok.status) + ", traceparent in outer's trace: " + String(tp.slice(3, 35) === outer.traceId) + ", sampled: " + String(tp.endsWith("-01")));
    const fail = await fetch(base + "/fail");
    console.log("/fail gave " + String(fail.status));
  } catch (e) {
    console.log("failed: " + e.message);
  }
  try {
    const _res = await fetch("http://127.0.0.1:1/");
    console.log("refused: connected");
  } catch (e) {
    console.log("refused: " + (e instanceof IoError ? "io" : "other"));
  }
  outer.end();
  await flushTraces();
}
// case: trace_sqlite
// expect: rows 1, prepared 1, missing: SqliteError
// expect: service.name: golden
// expect: INSERT <- work, kind 3
// expect:   db.system: string sqlite
// expect:   db.operation.name: string INSERT
// expect:   db.query.text: string insert into t values (?)
// expect: SELECT <- work, kind 3
// expect:   db.system: string sqlite
// expect:   db.operation.name: string SELECT
// expect:   db.query.text: string select n from t
// expect: SELECT <- work, kind 3
// expect:   db.system: string sqlite
// expect:   db.operation.name: string SELECT
// expect:   db.query.text: string select n from t where n = ?
// expect: SELECT <- work, kind 3
// expect:   db.system: string sqlite
// expect:   db.operation.name: string SELECT
// expect:   db.query.text: string select n from missing
// expect:   status: 2, with a message: true
// expect: work <- nothing, kind 1
// std:sqlite's queries and prepared statements open client spans under the current span, with
// their parameterized text; a failed one has an error status, and one outside any span has none.
import { span, configureTracing, flushTraces } from "std:trace";
import { Database, SqliteError, RowError } from "std:sqlite";

type Sent = { resourceSpans: { resource: { attributes: { key: string; value: AnyValue }[] }; scopeSpans: { spans: { spanId: string; parentSpanId?: string; name: string; kind: i64; attributes: { key: string; value: AnyValue }[]; status?: { code: i64; message: string } }[] }[] }[] };
type AnyValue = { stringValue?: string; intValue?: string; boolValue?: boolean };

function typed(v: Ref<AnyValue>): string {
  const text = v.stringValue;
  if (text !== null) return "string " + text;
  const int = v.intValue;
  if (int !== null) return "int " + int;
  const bool = v.boolValue;
  return bool !== null ? "bool " + String(bool) : "?";
}

function described(text: string): string {
  let out = "";
  try {
    const sent = JSON.parse<Sent>(text);
    for (const r of sent.resourceSpans) {
      for (const a of r.resource.attributes) out += a.key + ": " + typed(a.value).slice(7) + "\n";
      for (const scope of r.scopeSpans) {
        for (const s of scope.spans) {
          let parent = s.parentSpanId === null ? "nothing" : "a span not in the batch";
          for (const other of scope.spans) if (s.parentSpanId === other.spanId) parent = other.name;
          out += s.name + " <- " + parent + ", kind " + String(s.kind) + "\n";
          for (const a of s.attributes) out += "  " + a.key + ": " + typed(a.value) + "\n";
          const status = s.status.clone();
          if (status !== null) out += "  status: " + String(status.code) + ", with a message: " + String(status.message.length > 0) + "\n";
        }
      }
    }
  } catch (e) {
    out += "not the JSON expected: " + text + "\n";
  }
  return out;
}

async function collect(got: shared<{ port: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    console.log(described(body).trimEnd());
    return new Response("{}");
  });
  await server.finished;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const got = shared({ port: new Atomic(0) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 2000 });
  const db = await Database.open(":memory:");
  await db.run("create table t (n integer)");
  let work = span("work");
  await db.run("insert into t values (?)", [1]);
  const rows = await db.query<{ n: i64 }>("select n from t");
  const st = await db.prepare("select n from t where n = ?");
  const one = await st.get<{ n: i64 }>([1]);
  let missing = "none";
  try {
    const _rows = await db.query<{ n: i64 }>("select n from missing");
  } catch (e) {
    missing = e instanceof SqliteError ? "SqliteError" : "other";
  }
  console.log("rows " + String(rows.length) + ", prepared " + String(one !== null ? one.n : 0) + ", missing: " + missing);
  work.end();
  await flushTraces();
}
// case: trace_postgres
// expect: inserted 1, missing: PostgresError 42P01
// expect: service.name: golden
// expect: INSERT <- work, kind 3
// expect:   db.system: string postgresql
// expect:   db.operation.name: string INSERT
// expect:   db.query.text: string insert into t values ($1)
// expect: SELECT <- work, kind 3
// expect:   db.system: string postgresql
// expect:   db.operation.name: string SELECT
// expect:   db.query.text: string select n from missing
// expect:   status: 2, with a message: true
// expect: work <- nothing, kind 1
// std:postgres's queries open client spans too. A stand-in server speaking just enough of
// Postgres's protocol answers: trust authentication, then each statement's Sync with a command tag,
// or with an error for a statement naming the missing table.
import { span, configureTracing, flushTraces } from "std:trace";
import { Pool, PostgresError } from "std:postgres";

type Sent = { resourceSpans: { resource: { attributes: { key: string; value: AnyValue }[] }; scopeSpans: { spans: { spanId: string; parentSpanId?: string; name: string; kind: i64; attributes: { key: string; value: AnyValue }[]; status?: { code: i64; message: string } }[] }[] }[] };
type AnyValue = { stringValue?: string; intValue?: string; boolValue?: boolean };

function typed(v: Ref<AnyValue>): string {
  const text = v.stringValue;
  if (text !== null) return "string " + text;
  const int = v.intValue;
  if (int !== null) return "int " + int;
  const bool = v.boolValue;
  return bool !== null ? "bool " + String(bool) : "?";
}

function described(text: string): string {
  let out = "";
  try {
    const sent = JSON.parse<Sent>(text);
    for (const r of sent.resourceSpans) {
      for (const a of r.resource.attributes) out += a.key + ": " + typed(a.value).slice(7) + "\n";
      for (const scope of r.scopeSpans) {
        for (const s of scope.spans) {
          let parent = s.parentSpanId === null ? "nothing" : "a span not in the batch";
          for (const other of scope.spans) if (s.parentSpanId === other.spanId) parent = other.name;
          out += s.name + " <- " + parent + ", kind " + String(s.kind) + "\n";
          for (const a of s.attributes) out += "  " + a.key + ": " + typed(a.value) + "\n";
          const status = s.status.clone();
          if (status !== null) out += "  status: " + String(status.code) + ", with a message: " + String(status.message.length > 0) + "\n";
        }
      }
    }
  } catch (e) {
    out += "not the JSON expected: " + text + "\n";
  }
  return out;
}

async function collect(got: shared<{ port: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    console.log(described(body).trimEnd());
    return new Response("{}");
  });
  await server.finished;
}

// A message as Postgres frames one: its kind, then its length counting itself, then its body.
function message(kind: u8, body: u8[]): u8[] {
  const n = (body.length as i64) + 4;
  let out: u8[] = [kind, ((n >> 24) & 255) as u8, ((n >> 16) & 255) as u8, ((n >> 8) & 255) as u8, (n & 255) as u8];
  for (const b of body) out.push(b);
  return out;
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function length(b: Ref<u8[]>, at: usize): usize {
  return (((b[at] as i64) << 24) | ((b[at + 1] as i64) << 16) | ((b[at + 2] as i64) << 8) | (b[at + 3] as i64)) as usize;
}

async function postgres(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let got: u8[] = [];
    let started = false;
    let failing = false;
    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) return;
      for (const b of more) got.push(b);
      let at: usize = 0;
      let reply: u8[] = [];
      while (true) {
        if (!started) {
          if (got.length < 4 || got.length < length(got, 0)) break;
          at = length(got, 0);
          started = true;
          for (const b of message(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of message(90, [73])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + length(got, at + 1)) break;
        const kind = got[at];
        const end = at + 1 + length(got, at + 1);
        if (kind === 80) failing = new TextDecoder().decode(got.slice((at + 5) as i64, end as i64)).includes("missing");
        if (kind === 83) {
          if (failing) {
            let fields: u8[] = [83];
            for (const b of cstring("ERROR")) fields.push(b);
            fields.push(67);
            for (const b of cstring("42P01")) fields.push(b);
            fields.push(77);
            for (const b of cstring("relation \"missing\" does not exist")) fields.push(b);
            fields.push(0);
            for (const b of message(69, fields)) reply.push(b);
          } else for (const b of message(67, cstring("INSERT 0 1"))) reply.push(b);
          for (const b of message(90, [73])) reply.push(b);
        }
        at = end;
      }
      got.splice(0, at as i64);
      if (reply.length > 0) await conn.write(reply);
    }
  } catch (e) {
    console.log("the stand-in server failed: " + e.message);
  }
}

async function main(): Promise<void> throws PostgresError | IoError | AbortError | TypeError {
  const got = shared({ port: new Atomic(0) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 2000 });
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const url = "postgres://golden@127.0.0.1:" + String(listener.port) + "/golden";
  spawn(postgres(listener));
  const pool = await Pool.connect(url);
  let work = span("work");
  const inserted = await pool.execute("insert into t values ($1)", [1]);
  let missing = "none";
  try {
    const _rows = await pool.query<{ n: i64 }>("select n from missing");
  } catch (e) {
    missing = e instanceof PostgresError ? "PostgresError " + e.code : "other " + e.message;
  }
  console.log("inserted " + String(inserted) + ", missing: " + missing);
  work.end();
  await flushTraces();
}
// case: trace_console
// expect: OTEL_TRACES_EXPORTER=console:
// expect: "GET" <- "inner", same trace: true, timed: true, failed: true, http.request.method="GET" url.full="http://127.0.0.1:1/" server.address="127.0.0.1" server.port=1
// expect: "inner" <- "outer", same trace: true, timed: true, failed: false, rows=2 who="ann" hit=true
// expect: "outer" <- root, same trace: true, timed: true, failed: false
// expect: configureTracing({ exporter: "console" }):
// expect: "GET" <- "inner", same trace: true, timed: true, failed: true, http.request.method="GET" url.full="http://127.0.0.1:1/" server.address="127.0.0.1" server.port=1
// expect: "inner" <- "outer", same trace: true, timed: true, failed: false, rows=2 who="ann" hit=true
// expect: "outer" <- root, same trace: true, timed: true, failed: false
// The console exporter prints each span to stderr as it ends, one line each: trace id, span id,
// parent, name, duration, attributes and error. The program runs itself twice, chosen by the
// environment and by configureTracing, and prints the lines it got back with the ids as names.
import { span, configureTracing } from "std:trace";
import { spawnSync } from "node:child_process";

async function traced(): Promise<void> {
  let outer = span("outer");
  let inner = span("inner");
  inner.set("rows", 2);
  inner.set("who", "ann");
  inner.set("hit", true);
  try {
    const _res = await fetch("http://127.0.0.1:1/");
  } catch (_e) {}
  inner.end();
  outer.end();
}

// The child's span lines, each id given as the name of its span.
function described(stderr: string): string {
  const lines = stderr.trimEnd().split("\n");
  let names = new Map<string, string>();
  let trace = "";
  for (const line of lines) {
    const parts = line.split(" ");
    if (parts.length < 7 || parts[0] !== "span") continue;
    names.set(parts[2].clone(), parts[5].clone());
    trace = parts[1].clone();
  }
  let out = "";
  for (const line of lines) {
    const parts = line.split(" ");
    if (parts.length < 7 || parts[0] !== "span") {
      out += "not a span line: " + line + "\n";
      continue;
    }
    const failed = line.includes(" error=");
    const plain = failed ? line.slice(0, line.indexOf(" error=")) : line.clone();
    const words = plain.split(" ");
    const found = names.get(parts[4].clone());
    const parent = parts[4] === "root" ? "root" : found === null ? "?" : found.clone();
    out += parts[5].clone() + " <- " + parent + ", same trace: " + String(parts[1] === trace) + ", timed: " + String(/^[0-9]+\.[0-9]{3}ms$/.test(parts[6].clone())) + ", failed: " + String(failed);
    if (words.length > 7) out += ", " + words.slice(7).join(" ");
    out += "\n";
  }
  return out;
}

async function main(): Promise<void> {
  let args = process.argv;
  if (args.length > 2) {
    if (args[2] === "code") configureTracing({ exporter: "console" });
    await traced();
    return;
  }
  const self = process.execPath;
  const runs: [string, string][] = [["OTEL_TRACES_EXPORTER=console:", "OTEL_TRACES_EXPORTER=console exec \"$0\" env"], ["configureTracing({ exporter: \"console\" }):", "exec \"$0\" code"]];
  for (const [what, command] of runs) {
    const me = self.clone();
    const stderr = await spawnBlocking(() => new TextDecoder().decode(spawnSync("sh", ["-c", command, me]).stderr));
    console.log(what);
    console.log(described(stderr).trimEnd());
  }
}
// case: trace_status_events
// expect: plain: no status, no events
// expect: failed: status 2 "row 7 is locked"
// expect:   event cache miss at a time in the span: true
// expect:     key: string user:1
// expect:     tries: int 2
// expect:     stale: bool false
// expect:   event exception at a time in the span: true
// expect:     exception.type: string TypeError
// expect:     exception.message: string row 7 is locked
// expect: settled: status 1
// expect:   event started at a time in the span: true
// A span's status and events go out with it: a status only once one is set, "ok" final and with
// no message, and an error recorded as OpenTelemetry's exception event. Nothing set after a span
// ends is kept.
import { span, configureTracing, flushTraces } from "std:trace";

type Value = { stringValue?: string; intValue?: string; boolValue?: boolean };
type Attribute = { key: string; value: Value };
type Event = { timeUnixNano: string; name: string; attributes: Attribute[] };
type Sent = { resourceSpans: { scopeSpans: { spans: { name: string; startTimeUnixNano: string; endTimeUnixNano: string; events?: Event[]; status?: { code: i64; message?: string } }[] }[] }[] };

function typed(v: Ref<Value>): string {
  const text = v.stringValue;
  if (text !== null) return "string " + text;
  const int = v.intValue;
  if (int !== null) return "int " + int;
  const bool = v.boolValue;
  return bool !== null ? "bool " + String(bool) : "?";
}

function described(text: string): string {
  let out = "";
  try {
    const sent = JSON.parse<Sent>(text);
    for (const r of sent.resourceSpans) {
      for (const scope of r.scopeSpans) {
        for (const s of scope.spans) {
          const status = s.status.clone();
          out += s.name + ": " + (status === null ? "no status" : "status " + String(status.code) + (status.message === null ? "" : " " + JSON.stringify(status.message)));
          const events = s.events.clone();
          if (events === null) out += ", no events";
          out += "\n";
          if (events !== null) {
            for (const e of events) {
              const within = e.timeUnixNano >= s.startTimeUnixNano && e.timeUnixNano <= s.endTimeUnixNano;
              out += "  event " + e.name + " at a time in the span: " + String(within) + "\n";
              for (const a of e.attributes) out += "    " + a.key + ": " + typed(a.value) + "\n";
            }
          }
        }
      }
    }
  } catch (e) {
    out += "not the JSON expected: " + text + "\n";
  }
  return out;
}

async function collect(got: shared<{ port: Atomic<i64> }>): Promise<void> throws IoError {
  const seen = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    console.log(described(body).trimEnd());
    return new Response("{}");
  });
  await server.finished;
}

function lookup(row: i64): void throws TypeError {
  throw new TypeError("row " + String(row) + " is locked");
}

async function main(): Promise<void> {
  const got = shared({ port: new Atomic(0) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 2000 });
  let plain = span("plain");
  plain.end();
  let failed = span("failed");
  failed.addEvent("cache miss", { key: "user:1", tries: 2, stale: false });
  try {
    lookup(7);
  } catch (e) {
    failed.recordError(e);
    failed.setStatus("error", e.message);
  }
  failed.end();
  failed.setStatus("ok");
  failed.addEvent("dropped");
  let settled = span("settled");
  settled.addEvent("started");
  settled.setStatus("ok", "kept only with an error");
  settled.setStatus("error", "too late, ok is final");
  settled.end();
  await flushTraces();
}
// case: trace_status_events_off
// expect: nothing to send
// With tracing off a span's status, events and errors are dropped where they are given.
import { span, configureTracing, flushTraces } from "std:trace";

async function main(): Promise<void> {
  configureTracing({ endpoint: "" });
  let s = span("unseen");
  s.setStatus("error", "never sent");
  s.addEvent("never sent", { n: 1 });
  s.recordError(new TypeError("never sent"));
  s.end();
  await flushTraces();
  console.log("nothing to send");
}
// case: trace_memory_testclient
// expect: 200 0
// expect: GET
// expect:   lookup
// expect:     CREATE
// expect:     SELECT
// expect: ["create table t (n integer)","select n from t where n = ?"]
// expect: kind 2, url.path /item/1, status 200
// expect: 0 left
// The memory exporter keeps a test client's spans for takeSpans: the request's server span, the
// handler's own spans and its queries under them.
import { span, configureTracing, takeSpans, spanTree, dbQueries } from "std:trace";
import { testClient } from "std:testclient";
import { Database, SqliteError, RowError } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  configureTracing({ exporter: "memory" });
  let app = new Router();
  app.get("/item/:id", async (req) => {
    using s = span("lookup");
    const db = await Database.open(":memory:");
    await db.run("create table t (n integer)");
    const rows = await db.query<{ n: i64 }>("select n from t where n = ?", [Number(req.params.id)]);
    return new Response(String(rows.length));
  });
  const client = testClient(app);
  const res = await client.get("/item/1");
  console.log(res.status, await res.text());
  const spans = takeSpans();
  console.log(spanTree(spans).trimEnd());
  console.log(JSON.stringify(dbQueries(spans)));
  const root = spans[0].clone();
  console.log("kind " + String(root.kind) + ", url.path " + (root.attributes.get("url.path") ?? "") + ", status " + (root.attributes.get("http.response.status_code") ?? ""));
  console.log(String(takeSpans().length) + " left");
}
// case: trace_left_out_untraced
// A program that serves but imports none of std:trace, std:log and std:metrics carries no tracing
// code: serve's span and request-log hooks are stubs.
// mode: llvm
// ir-not: @"fsh.__traceFinish
// ir-not: @"fsh.__logWrite
// ir: @"fsh.__logBegin
async function main(): Promise<void> throws IoError | AbortError {
  await serve({ port: 0 }, async (_req) => new Response("ok"));
}
// case: trace_kept_with_log
// Importing std:log brings tracing back, so serve's requests are traced and logged.
// mode: llvm
// ir: @"fsh.__traceFinish
// ir: @"fsh.__logWrite
import { info } from "std:log";
async function main(): Promise<void> throws IoError | AbortError {
  info("starting");
  await serve({ port: 0 }, async (_req) => new Response("ok"));
}
// case: trace_env_invalid_endpoint
// env: OTEL_EXPORTER_OTLP_ENDPOINT=ftp://bad.example
// env: OTEL_SERVICE_NAME=envsvc
// stderr: tracing is off: its endpoint 'ftp://bad.example' isn't an http:// URL of a collector; give one like 'http://localhost:4318' in OTEL_EXPORTER_OTLP_ENDPOINT or configureTracing's 'endpoint'
// expect: done
import { span, flushTraces } from "std:trace";

async function main(): Promise<void> {
  using s = span("ignored");
  await flushTraces();
  console.log("done");
}
// case: trace_env_unreachable_collector
// env: OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:1
// env: OTEL_SERVICE_NAME=envsvc
// expect: dropped cleanly
import { span, flushTraces } from "std:trace";

async function main(): Promise<void> {
  {
    using s = span("work");
  }
  await flushTraces();
  console.log("dropped cleanly");
}
// case: trace_queue_cap
// expect: 2048 0
import { span, configureTracing, takeSpans } from "std:trace";

async function main(): Promise<void> {
  configureTracing({ exporter: "memory" });
  for (let i: i64 = 0; i < 2060; i++) {
    using s = span("s");
  }
  const got = takeSpans();
  console.log(got.length, takeSpans().length);
}
// case: trace_invalid_traceparent
// expect: 4
// expect: true true true true
// Invalid W3C traceparent headers (version=ff, all-zero trace/parent IDs, uppercase hex) are
// ignored so each request starts a fresh root span.
import { configureTracing, takeSpans } from "std:trace";
import { testClient } from "std:testclient";

async function main(): Promise<void> {
  configureTracing({ exporter: "memory" });
  let app = new Router();
  app.get("/ping", async (_req) => new Response("ok"));
  const client = testClient(app);
  const bad = [
    "ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    "00-00000000000000000000000000000000-00f067aa0ba902b7-01",
    "00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01",
    "00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01",
  ];
  for (const h of bad) {
    let headers = new Headers();
    headers.set("traceparent", h);
    const res = await client.get("/ping", { headers });
    assert(res.status === 200);
  }
  const spans = takeSpans();
  console.log(spans.length);
  console.log(
    spans[0]!.parentSpanId === "",
    spans[1]!.parentSpanId === "",
    spans[2]!.parentSpanId === "",
    spans[3]!.parentSpanId === "",
  );
}
