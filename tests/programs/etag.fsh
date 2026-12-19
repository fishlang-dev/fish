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
// case: etag_precondition
// expect: go
// expect: 412 "v2"
// expect: 412 "v2"
// expect: go
// expect: go
// expect: 412 null
// expect: go
// expect: 412 "v2"
// expect: go
// expect: go
// expect: 412 W/"v2"
// A write's If-Match must name the current ETag, strongly, or be * for a resource that exists;
// with none, If-Unmodified-Since must not be before the last change, in whole seconds, and one
// that doesn't parse is ignored. A failed precondition is a 412 carrying the current ETag.
import { precondition, type CurrentResource } from "std:etag";

function asked(name: string, value: string): Request {
  let req = new Request("http://localhost/doc", { method: "PUT" });
  if (name !== "") req.headers.set(name, value);
  return req;
}

function show(req: Request, current: CurrentResource) {
  const failed = precondition(req, current);
  if (failed === null) console.log("go");
  else console.log(failed.status, failed.headers.get("etag"));
}

function main() {
  const at: i64 = 1700000000500;
  show(asked("if-match", "\"v2\""), { etag: "\"v2\"" });
  show(asked("if-match", "\"v1\""), { etag: "\"v2\"" });
  show(asked("if-match", "W/\"v2\""), { etag: "\"v2\"" });
  show(asked("if-match", "\"v1\", \"v2\""), { etag: "\"v2\"" });
  show(asked("if-match", "*"), { etag: "\"v2\"" });
  show(asked("if-match", "*"), {});
  show(asked("if-unmodified-since", "Tue, 14 Nov 2023 22:13:20 GMT"), { etag: "\"v2\"", lastModified: at });
  show(asked("if-unmodified-since", "Tue, 14 Nov 2023 22:13:19 GMT"), { etag: "\"v2\"", lastModified: new Date(at) });
  show(asked("if-unmodified-since", "yesterday"), { etag: "\"v2\"", lastModified: at });
  show(asked("", ""), { etag: "\"v2\"" });
  show(asked("if-match", "\"v2\""), { etag: "W/\"v2\"" });
}
