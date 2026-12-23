// case: event_source_resume
// expect: asked from start
// expect: message "hello\nworld" 1
// expect: ping "typed" 2
// expect: asked from 2
// expect: message "resumed after 2" 3
// expect: message "plain" 3
// expect: closed 2 3
// An EventSource reads each event as it arrives, and when the stream ends reconnects after the
// retry the server named, sending the last event ID so the server resumes from it.
async function* events(from: string): AsyncGenerator<string | ServerSentEvent> {
  console.log("asked from", from.length > 0 ? from : "start");
  if (from === "") {
    yield { data: "hello\nworld", id: "1", retry: 20 };
    yield { data: "typed", event: "ping", id: "2" };
  } else {
    yield { data: "resumed after " + from, id: "3" };
    yield "plain";
  }
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.get("/events", async (req) => Response.sse(events(req.headers.get("last-event-id") ?? "")));
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  let source = new EventSource("http://127.0.0.1:" + String(found.port.load()) + "/events");
  let n = 0;
  for await (const e of source) {
    console.log(e.type, JSON.stringify(e.data), e.lastEventId);
    n++;
    if (n === 4) source.close();
  }
  console.log("closed", source.readyState, source.lastEventId);
}
// case: event_source_refused
// expect: can't open an EventSource to '/nope': the server answered 404
// expect: closed 2
// expect: can't open an EventSource to '/text': the server's answer is 'text/plain', not text/event-stream
// expect: can't open an EventSource to 'ftp://h/': its scheme must be http: or https:
// An answer that isn't a 200 event stream closes the source for good, and opened() says why.
async function why(url: string): Promise<string> {
  let source = new EventSource(url);
  try {
    await source.opened();
  } catch (e) {
    return e.message;
  }
  return "opened";
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.get("/nope", async (req) => new Response("no", { status: 404 }));
  app.get("/text", async (req) => new Response("hi"));
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  console.log((await why(base + "/nope")).replace(base, ""));
  let bad = new EventSource(base + "/nope");
  for await (const e of bad) console.log(e.data);
  console.log("closed", bad.readyState);
  console.log((await why(base + "/text")).replace(base, ""));
  console.log(await why("ftp://h/"));
}
// case: event_source_attempts
// expect: gave up 2 true
// A source whose server is gone gives up after its attempts, here with no wait between them.
async function main(): Promise<void> throws IoError {
  let port: i64 = 0;
  {
    const closed = await TcpListener.bind("127.0.0.1", 0);
    port = closed.port;
  }
  let source = new EventSource("http://127.0.0.1:" + String(port) + "/", { attempts: 2, retry: 0 });
  for await (const e of source) console.log(e.data);
  let failed = false;
  try {
    await source.opened();
  } catch (e) {
    failed = true;
  }
  console.log("gave up", source.readyState, failed);
}
// case: event_source_attempts_empty
// expect: gave up after 2
// expect: events keep it going 5
// A stream that ends at once with no event counts as a failed connection; one that gave an event
// doesn't.
async function* events(n: i64): AsyncGenerator<string | ServerSentEvent> {
  if (n > 2) yield "event";
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0), asked: new Atomic(0) });
  const seen = found.clone();
  const counted = found.clone();
  let app = new Router();
  app.get("/events", async (_req) => Response.sse(events(counted.asked.add(1) + 1)));
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load()) + "/events";
  let empty = new EventSource(url.clone(), { attempts: 2, retry: 1 });
  for await (const e of empty) console.log(e.data);
  console.log("gave up after", found.asked.load());
  let source = new EventSource(url, { attempts: 2, retry: 1 });
  let n = 0;
  for await (const _e of source) {
    n++;
    if (n === 5) source.close();
  }
  console.log("events keep it going", n);
}
