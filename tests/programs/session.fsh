// case: session_sign
// expect: s:abc.NC5RnOCtbAOja5jus/HRMNtIE7nfTRFg7aSI1xLceO4
// expect: abc null null null null
// A session ID is signed as express-session signs it, so a cookie under another secret, an
// altered signature or an unsigned value holds no ID.
import { sign, unsign } from "std:session";
async function main(): Promise<void> {
  const signed = sign("abc", "k");
  console.log(signed);
  const firstBad = "s:abc.MC5RnOCtbAOja5jus/HRMNtIE7nfTRFg7aSI1xLceO4";
  console.log(unsign(signed, "k"), unsign(signed, "j"), unsign("s:abc.xyz", "k"), unsign(firstBad, "k"), unsign("abc", "k"));
}
// case: session_router
// expect: GET /count 1 new cookie
// expect: GET /count 2 new cookie
// expect: GET /peek 2 -
// expect: GET /peek none -
// expect: GET /peek none -
// expect: GET /peek none -
// expect: GET /login moved new cookie
// expect: GET /peek ann -
// expect: GET /peek none -
// expect: GET /logout bye cleared
// expect: GET /peek none -
// A session is stored, and its cookie sent, only once a route changes it; no cookie, a forged one
// and one for no session each start empty; regenerate() moves the values' ID so the old cookie is
// worth nothing; destroy() removes the session and clears its cookie.
import { session, sign } from "std:session";
async function ask(app: Ref<Router>, path: string, cookie: string): Promise<string> {
  let headers = new Headers();
  if (cookie !== "") headers.set("cookie", cookie);
  const res = await app.handle(new Request("http://h" + path, { headers: headers }));
  const lines = res.cookies.toSetCookieHeaders();
  let shown = "-";
  if (lines.length > 0) shown = lines[0].includes("Max-Age=0") ? "cleared" : "new cookie";
  console.log("GET", path, await res.text(), shown);
  return lines.length > 0 ? lines[0].split(";")[0] : cookie;
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(session({ secret: "keyboard cat" }));
  app.get("/count", async (req) => {
    const n = parseInt(req.session.get("n") ?? "0") ?? 0;
    req.session.set("n", String(n + 1));
    return new Response(String(n + 1));
  });
  app.get("/peek", async (req) => new Response(req.session.get("user") ?? req.session.get("n") ?? "none"));
  app.get("/login", async (req) => {
    const before = req.session.id;
    req.session.regenerate();
    req.session.set("user", "ann");
    return new Response(before === req.session.id ? "same" : "moved");
  });
  app.get("/logout", async (req) => {
    req.session.destroy();
    return new Response("bye");
  });
  let c = await ask(app, "/count", "");
  c = await ask(app, "/count", c);
  const old = await ask(app, "/peek", c);
  await ask(app, "/peek", "");
  await ask(app, "/peek", "sid=" + sign("forged", "another secret"));
  await ask(app, "/peek", "sid=" + sign("unknown", "keyboard cat"));
  c = await ask(app, "/login", c);
  c = await ask(app, "/peek", c);
  await ask(app, "/peek", old);
  c = await ask(app, "/logout", c);
  await ask(app, "/peek", c);
}
// case: session_cookie
// expect: sid=s%3A true
// expect: Path=/ true
// expect: Max-Age=3600 true
// expect: HttpOnly true
// expect: SameSite=Lax true
// expect: Secure true
// expect: app=s%3A true
// The cookie is HttpOnly and SameSite=Lax at path /, lives maxAge seconds, is Secure when asked,
// and takes the name given.
import { session } from "std:session";
async function cookieOf(options: { name?: string; secure: boolean }): Promise<string> {
  let app = new Router();
  app.use(session({ secret: "s", name: options.name, maxAge: 3600, secure: options.secure }));
  app.get("/", async (req) => {
    req.session.set("a", "b");
    return new Response("ok");
  });
  const res = await app.handle(new Request("http://h/"));
  return res.cookies.toSetCookieHeaders()[0];
}

async function main(): Promise<void> {
  const line = await cookieOf({ secure: true });
  for (const part of ["sid=s%3A", "Path=/", "Max-Age=3600", "HttpOnly", "SameSite=Lax", "Secure"]) console.log(part, line.includes(part));
  const named = await cookieOf({ name: "app", secure: false });
  console.log("app=s%3A", named.startsWith("app=s%3A") && !named.includes("Secure"));
}
// case: session_memory_store
// expect: 1 true 0
// expect: 2
// A stored session lasts until its expiry, and once the table has grown the expired ones are swept.
import { MemoryStore } from "std:session";
async function main(): Promise<void> {
  const m = new MemoryStore();
  let v = new Map<string, string>();
  v.set("a", "1");
  m.save("x", v, 100, 0);
  const kept = m.load("x", 99);
  console.log(kept === null ? "gone" : kept.get("a"), m.load("x", 100) === null, m.size);
  for (let i = 0; i < 1024; i++) m.save(String(i), new Map<string, string>(), 10, 0);
  m.save("late", new Map<string, string>(), 1000000, 500);
  m.save("later", new Map<string, string>(), 1000000, 500);
  console.log(m.size);
}
// case: session_without_middleware
// panic: req.session needs std:session's session() middleware on the Router
// req.session outside the middleware has nothing to hold its values.
async function main(): Promise<void> {
  const req = new Request("http://h/");
  req.session.set("a", "b");
}
// case: session_own_class
// expect: mine /x
// A program's own Session class doesn't keep it from Request.
class Session {
  name: string = "mine";
}

function main() {
  const s = new Session();
  const req = new Request("http://h/x");
  console.log(s.name, req.path);
}
// case: session_distinct_ids_and_sweep_boundary
// Two new sessions receive distinct IDs, and MemoryStore sweeps sessions whose expiry equals now.
// expect: distinct true
// expect: swept 1
import { MemoryStore, session } from "std:session";

async function main(): Promise<void> {
  let app = new Router();
  app.use(session({ secret: "s" }));
  app.get("/", async (req) => {
    req.session.set("a", "1");
    return new Response(req.session.id);
  });
  const r1 = await app.handle(new Request("http://h/"));
  const r2 = await app.handle(new Request("http://h/"));
  const id1 = await r1.text();
  const id2 = await r2.text();
  console.log("distinct", id1 !== id2 && id1.length > 0 && id2.length > 0);
  const m = new MemoryStore();
  for (let i = 0; i < 1024; i++) m.save(String(i), new Map<string, string>(), 500, 0);
  m.save("live", new Map<string, string>(), 1000, 500);
  console.log("swept", m.size);
}
// case: session_empty_secret
// panic: session() needs a secret to sign its cookie with
import { session } from "std:session";
async function main(): Promise<void> {
  const _mw = session({ secret: "" });
}
