// case: httpcache_router
// expect: /n 200 null n0
// expect: /n 200 0 n0
// expect: /n 200 null n1
// expect: /n 200 0 n1
// expect: /n 200 null n2
// expect: /private 200 null p3
// expect: /private 200 null p4
// expect: /cookie 200 null c5
// expect: /cookie 200 null c6
// expect: /lang 200 null en7
// expect: /lang 200 null fr8
// expect: /lang 200 0 en7
// expect: /swr 200 null s9
// expect: /swr 200 0 s9
// expect: /swr 200 0 s10
// A GET is answered from the cache with an Age; no-cache skips it and Authorization bypasses it; a
// private response or one setting a cookie is never kept; Vary keeps one response per header value;
// a stale-while-revalidate response is served stale while it is fetched again.
import { cache } from "std:httpcache";
import { testClient, type TestClient } from "std:testclient";

async function get(client: Ref<TestClient>, path: string, header: string, value: string): Promise<void> {
  let req = new Request("http://localhost" + path);
  if (header !== "") req.headers.set(header, value);
  const res = await client.fetch(req);
  const status = res.status;
  const age = res.headers.get("age");
  const body = await res.text();
  console.log(path, status, age, body);
}

async function main(): Promise<void> {
  const hits = shared({ n: new Atomic(0) });
  let app = new Router();
  app.use(cache({ ttl: 60000 }));
  const h1 = hits.clone();
  app.get("/n", async (_req) => new Response("n" + h1.n.add(1).toString()));
  const h2 = hits.clone();
  app.get("/private", async (_req) => {
    let res = new Response("p" + h2.n.add(1).toString());
    res.headers.set("cache-control", "private");
    return res;
  });
  const h3 = hits.clone();
  app.get("/cookie", async (_req) => {
    let res = new Response("c" + h3.n.add(1).toString());
    res.cookies.set("sid", "x");
    return res;
  });
  const h4 = hits.clone();
  app.get("/lang", async (req) => {
    let res = new Response((req.headers.get("accept-language") ?? "-") + h4.n.add(1).toString());
    res.headers.set("vary", "Accept-Language");
    return res;
  });
  const h5 = hits.clone();
  app.get("/swr", async (_req) => {
    let res = new Response("s" + h5.n.add(1).toString());
    res.headers.set("cache-control", "max-age=0, stale-while-revalidate=60");
    return res;
  });
  const client = testClient(app);
  await get(client, "/n", "", "");
  await get(client, "/n", "", "");
  await get(client, "/n", "cache-control", "no-cache");
  await get(client, "/n", "", "");
  await get(client, "/n", "authorization", "Bearer x");
  await get(client, "/private", "", "");
  await get(client, "/private", "", "");
  await get(client, "/cookie", "", "");
  await get(client, "/cookie", "", "");
  await get(client, "/lang", "accept-language", "en");
  await get(client, "/lang", "accept-language", "fr");
  await get(client, "/lang", "accept-language", "en");
  await get(client, "/swr", "", "");
  await get(client, "/swr", "", "");
  await sleep(50);
  await get(client, "/swr", "", "");
}

// case: httpcache_coalesce
// expect: 200 slow0
// expect: 200 slow0
// expect: 200 slow0
// expect: 1
// Requests missing one URL together run its route once and share the response.
import { cache } from "std:httpcache";
import { testClient } from "std:testclient";

async function main(): Promise<void> {
  const hits = shared({ n: new Atomic(0) });
  let app = new Router();
  app.use(cache({ ttl: 60000 }));
  const h = hits.clone();
  app.get("/slow", async (_req) => {
    await sleep(50);
    return new Response("slow" + h.n.add(1).toString());
  });
  const client = testClient(app);
  const all = await Promise.all([client.get("/slow"), client.get("/slow"), client.get("/slow")]);
  for (const res of all) console.log(res.status, await res.text());
  console.log(hits.n.load());
}
