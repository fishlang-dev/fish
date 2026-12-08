// case: etag_router
// expect: 200 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" hello world
// expect: 304 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" Accept null
// expect: 304 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" Accept null
// expect: 200 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" hello world
// expect: 200 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" hello world
// expect: 200 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" hello world
// expect: 304 "v1"
// A body's tag is weak by default; a GET or HEAD naming it, weakly or in a list, gets an empty 304
// keeping Vary; a different tag, Cache-Control: no-cache or a POST gets the 200; a tag the handler
// set is kept and matched.
import { etag } from "std:etag";
import { testClient, type TestClient } from "std:testclient";
function conditional(method: string, path: string, match: string, cache: string): Request {
  let req = new Request("http://localhost" + path);
  req.method = method;
  req.headers.set("if-none-match", match);
  if (cache !== "") req.headers.set("cache-control", cache);
  return req;
}

async function show(client: Ref<TestClient>, req: Request): Promise<void> {
  const res = await client.fetch(req);
  const status = res.status;
  const tag = res.headers.get("etag");
  if (status === 304) {
    console.log(status, tag, res.headers.get("vary"), res.headers.get("content-type"));
  } else {
    const body = await res.text();
    console.log(status, tag, body);
  }
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(etag());
  app.get("/", async (_req) => {
    let res = new Response("hello world");
    res.headers.set("vary", "Accept");
    return res;
  });
  app.post("/", async (_req) => new Response("hello world"));
  app.get("/own", async (_req) => {
    let res = new Response("x");
    res.headers.set("etag", "\"v1\"");
    return res;
  });
  const client = testClient(app);
  const plain = await client.get("/");
  const status = plain.status;
  const body = await plain.text();
  console.log(status, plain.headers.get("etag"), body);
  await show(client, conditional("GET", "/", "W/\"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0\"", ""));
  await show(client, conditional("HEAD", "/", "\"x\", \"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0\"", ""));
  await show(client, conditional("GET", "/", "\"other\"", ""));
  await show(client, conditional("GET", "/", "*", "no-cache"));
  await show(client, conditional("POST", "/", "*", ""));
  const own = await client.fetch(conditional("GET", "/own", "W/\"v1\"", ""));
  console.log(own.status, own.headers.get("etag"));
}
// case: etag_strong
// expect: "0-2jmj7l5rSw0yVb/vlWAYkK/YBwk"
// expect: 200 "b-Kq5sNclPz7QV2+lfQIuc6R7oRu0"
// expect: 204 null
// weak: false gives strong tags, as etagOf does; a bodiless status gets no tag.
import { etag, etagOf } from "std:etag";
import { testClient } from "std:testclient";
async function main(): Promise<void> {
  const empty: u8[] = [];
  console.log(etagOf(empty, false));
  let app = new Router();
  app.use(etag({ weak: false }));
  app.get("/", async (_req) => new Response("hello world"));
  app.get("/none", async (_req) => new Response(null, { status: 204 }));
  const client = testClient(app);
  const a = await client.get("/");
  console.log(a.status, a.headers.get("etag"));
  const b = await client.get("/none");
  console.log(b.status, b.headers.get("etag"));
}
