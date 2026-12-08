// case: sentry_capture
// expect: off: ""
// expect: sent: true true
// expect: envelope: {"type":"event"}
// expect: auth: Sentry sentry_version=7, sentry_key=pub, sentry_client=fish/1
// expect: path: /api/42/envelope/
// expect: exception: {"values":[{"type":"LimitError","value":"out of range"}]} "staging"
// expect: message: {"formatted":"deployed"} "info"
// expect: panic: "TaskPanic" "fatal" {"method":"GET","url":"/boom"}
// captureException and captureMessage post envelopes to the DSN's project, and serve reports a
// handler's panic. The endpoint is this program's own server.
import { captureException, captureMessage, init } from "std:sentry";

type Got = { auth: string; path: string; envelope: string };

async function collect(found: shared<{ port: Atomic<i64>; got: Lock<Got[]> }>): Promise<void> throws IoError {
  const seen = found.clone();
  let app = new Router();
  const kept = found.clone();
  app.post("/api/42/envelope/", async (req) => {
    const auth = req.headers.get("x-sentry-auth") ?? "";
    const path = req.path.clone();
    const envelope = await req.text();
    kept.got.update((g) => { g.push({ auth, path, envelope }); });
    return new Response("{}");
  });
  app.get("/boom", async (_req) => {
    assert(false, "the handler broke");
    return new Response("never");
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler());
  await server.finished;
}

// The event's field named, as its JSON text: a string, or an object holding no strings with braces.
function field(envelope: string, name: string): string {
  const event = envelope.split("\n")[2];
  const at = event.indexOf('"' + name + '":');
  if (at < 0) return "";
  const from = at + (name.length as i64) + 3;
  if (event.charAt(from) === '"') return event.slice(from, event.indexOf('"', from + 1) + 1);
  let depth = 0;
  for (let i = from; i < (event.length as i64); i++) {
    const c = event.charAt(i);
    if (c === "{" || c === "[") depth++;
    if (c === "}" || c === "]") depth--;
    if (depth === 0) return event.slice(from, i + 1);
  }
  return "";
}

async function main(): Promise<void> throws IoError | AbortError {
  const off = await captureMessage("nobody hears this");
  console.log("off:", JSON.stringify(off));
  const found = shared({ port: new Atomic(0), got: new Lock<Got[]>([]) });
  spawn(collect(found.clone()));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  init({ dsn: "http://pub@127.0.0.1:" + port + "/42", environment: "staging" });
  const id = await captureException({ name: "LimitError", message: "out of range" });
  const said = await captureMessage("deployed");
  console.log("sent:", /^[0-9a-f]{32}$/.test(id), said.length === 32);
  const res = await fetch("http://127.0.0.1:" + port + "/boom");
  await res.text();
  while (found.got.update((g): usize => g.length) < 3) await sleep(5);
  const got = found.got.update((g) => g.clone());
  console.log("envelope:", got[0].envelope.split("\n")[1]);
  console.log("auth:", got[0].auth);
  console.log("path:", got[0].path);
  console.log("exception:", field(got[0].envelope, "exception"), field(got[0].envelope, "environment"));
  console.log("message:", field(got[1].envelope, "message"), field(got[1].envelope, "level"));
  console.log("panic:", field(got[2].envelope, "type"), field(got[2].envelope, "level"), field(got[2].envelope, "request"));
}
