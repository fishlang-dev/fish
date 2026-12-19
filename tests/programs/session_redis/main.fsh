// expect: 1 new cookie
// expect: 2 new cookie
// expect: stored: ["n","2"] 60
// expect: 2 -
// expect: bye cleared
// expect: stored: null
// expect: none -
// std:session's RedisStore against the small RESP server std:redis's test uses: a session is a
// JSON array of names and values under sess:<id>, expiring after maxAge, and destroy() deletes it.
import { createClient, RedisError } from "std:redis";
import { RedisStore, session, unsign } from "std:session";
import { fakeRedis } from "../redis/fake.fsh";

async function ask(app: Ref<Router>, path: string, cookie: string): Promise<string> {
  let headers = new Headers();
  if (cookie !== "") headers.set("cookie", cookie);
  const res = await app.handle(new Request("http://h" + path, { headers: headers }));
  const lines = res.cookies.toSetCookieHeaders();
  let shown = "-";
  if (lines.length > 0) shown = lines[0].includes("Max-Age=0") ? "cleared" : "new cookie";
  console.log(await res.text(), shown);
  return lines.length > 0 ? lines[0].split(";")[0] : cookie;
}

async function main(): Promise<void> throws IoError | AbortError | RedisError | TypeError {
  const port = await fakeRedis();
  const client = createClient({ url: "redis://127.0.0.1:" + String(port) });
  let app = new Router();
  app.use(session({ secret: "s", maxAge: 60, store: new RedisStore(client.clone()) }));
  app.get("/count", async (req) => {
    const n = parseInt(req.session.get("n") ?? "0") ?? 0;
    req.session.set("n", String(n + 1));
    return new Response(String(n + 1));
  });
  app.get("/peek", async (req) => new Response(req.session.get("n") ?? "none"));
  app.get("/logout", async (req) => {
    req.session.destroy();
    return new Response("bye");
  });
  let c = await ask(app, "/count", "");
  c = await ask(app, "/count", c);
  const id = unsign(c.slice(4).replaceAll("%3A", ":").replaceAll("%2F", "/").replaceAll("%2B", "+").replaceAll("%3D", "="), "s") ?? "";
  const stored = await client.get("sess:" + id);
  const ttl = await client.ttl("sess:" + id);
  console.log("stored:", stored, ttl);
  await ask(app, "/peek", c);
  const gone = await ask(app, "/logout", c);
  const after = await client.get("sess:" + id);
  console.log("stored:", after);
  await ask(app, "/peek", gone);
}
