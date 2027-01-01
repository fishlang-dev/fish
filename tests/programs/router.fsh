// case: router_middleware_logs
// expect: -> GET /users/7
// expect: <- 200
// expect: 200 user 7
// A middleware sees the request before the route runs and the response after.
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  app.use(async (req, next) => {
    console.log("->", req.method, req.path);
    const res = await next(req);
    console.log("<-", res.status);
    return res;
  });
  const res = await app.handle(new Request("http://h/users/7"));
  const body = await res.text();
  console.log(res.status, body);
}
// case: router_middleware_order
// expect: a in
// expect: b in
// expect: handler
// expect: b out
// expect: a out
// Middleware run in the order they were added, the first outermost.
async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    console.log("a in");
    const res = await next(req);
    console.log("a out");
    return res;
  });
  app.use(async (req, next) => {
    console.log("b in");
    const res = await next(req);
    console.log("b out");
    return res;
  });
  app.get("/", async (req) => {
    console.log("handler");
    return new Response("ok");
  });
  const res = await app.handle(new Request("http://h/"));
}
// case: router_middleware_answers
// expect: 401 no token
// expect: handler ran
// expect: 200 secret
// A middleware that doesn't call next answers alone, and the route never runs.
async function show(app: Ref<Router>, req: Request): Promise<void> {
  const res = await app.handle(req);
  const body = await res.text();
  console.log(res.status, body);
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    if (!req.headers.has("authorization")) return new Response("no token", { status: 401 });
    const res = await next(req);
    return res;
  });
  app.get("/secret", async (req) => {
    console.log("handler ran");
    return new Response("secret");
  });
  await show(app, new Request("http://h/secret"));
  let headers = new Headers();
  headers.set("authorization", "Bearer x");
  await show(app, new Request("http://h/secret", { headers: headers }));
}
// case: router_middleware_headers
// expect: 200 hello alice
// expect: x-served-by fish
// A middleware adds a request header the route reads and a response header the caller sees.
async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    let changed = req;
    changed.headers.set("x-user", "alice");
    let res = await next(changed);
    res.headers.set("x-served-by", "fish");
    return res;
  });
  app.get("/", async (req) => new Response("hello " + (req.headers.get("x-user") ?? "nobody")));
  const res = await app.handle(new Request("http://h/"));
  const body = await res.text();
  console.log(res.status, body);
  console.log("x-served-by", res.headers.get("x-served-by") ?? "missing");
}
// case: router_middleware_rewrite
// expect: 200 new 5
// expect: 200 other
// A middleware rewriting the path makes a different route match, with its params.
async function show(app: Ref<Router>, url: string): Promise<void> {
  const res = await app.handle(new Request(url));
  const body = await res.text();
  console.log(res.status, body);
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    let moved = req;
    if (moved.path.startsWith("/old/")) moved.path = "/new/" + moved.path.slice(5);
    const res = await next(moved);
    return res;
  });
  app.get("/new/:n", async (req) => new Response("new " + req.param("n")));
  app.get("/old/:n", async (req) => new Response("old " + req.param("n")));
  app.get("/other", async (req) => new Response("other"));
  await show(app, "http://h/old/5");
  await show(app, "http://h/other");
}
// case: router_middleware_after_routes
// expect: seen GET /a
// expect: 200 a
// expect: seen GET /nowhere
// expect: 404 Not Found
// expect: seen HEAD /a
// expect: 200 a
// Middleware added after the routes still wraps them, the 404 and a HEAD request to a GET route.
async function show(app: Ref<Router>, method: string, url: string): Promise<void> {
  const res = await app.handle(new Request(url, { method: method }));
  const body = await res.text();
  console.log(res.status, body.trim());
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/a", async (req) => new Response("a"));
  app.use(async (req, next) => {
    console.log("seen", req.method, req.path);
    const res = await next(req);
    return res;
  });
  await show(app, "GET", "http://h/a");
  await show(app, "GET", "http://h/nowhere");
  await show(app, "HEAD", "http://h/a");
}
// case: router_middleware_serve
// expect: 200 hello|request 1|slow before after
// expect: 200 hello|request 2|slow before after
// expect: 200 run 3 then run 4|request 3|slow before after
// expect: 404 Not Found|request 4|slow before after
// expect: handler runs 4
// A served router's middleware keeps a count in a shared value across requests, awaits before and
// after next, and runs the route twice when it calls next twice.
async function get(port: i64, path: string): Promise<void> throws IoError | AbortError {
  const res = await fetch("http://127.0.0.1:" + String(port) + path);
  const body = await res.text();
  console.log(res.status, body.trim() + "|" + (res.headers.get("x-count") ?? "") + "|" + (res.headers.get("x-slow") ?? ""));
}

async function main(): Promise<void> throws IoError | AbortError {
  const hits = shared({ n: new Atomic(0) });
  const runs = shared({ n: new Atomic(0) });
  const counted = hits.clone();
  const ran = runs.clone();
  const ranTwice = runs.clone();
  let app = new Router();
  app.use(async (req, next) => {
    counted.n.add(1);
    let res = await next(req);
    res.headers.set("x-count", "request " + String(counted.n.load()));
    return res;
  });
  app.use(async (req, next) => {
    await sleep(1);
    let note = "slow before";
    let res = await next(req);
    await sleep(1);
    note += " after";
    res.headers.set("x-slow", note);
    return res;
  });
  app.use(async (req, next) => {
    if (req.path !== "/twice") {
      const res = await next(req);
      return res;
    }
    const first = await next(req.clone());
    const a = await first.text();
    const second = await next(req);
    const b = await second.text();
    return new Response(a + " then " + b);
  });
  app.get("/hello", async (req) => {
    ran.n.add(1);
    return new Response("hello");
  });
  app.get("/twice", async (req) => {
    ranTwice.n.add(1);
    return new Response("run " + String(ranTwice.n.load()));
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  await get(port, "/hello");
  await get(port, "/hello");
  await get(port, "/twice");
  await get(port, "/nowhere");
  console.log("handler runs", runs.n.load());
}
// case: router_middleware_own_names
// expect: ok 1 2
// A program's own Next, Middleware and RouterTable leave the router and its middleware working.
type Next = { n: i64 };
type Middleware = { m: i64 };
class RouterTable { x = 2; }
async function main(): Promise<void> {
  const n: Next = { n: 1 };
  let app = new Router();
  app.use(async (req, next) => {
    let res = await next(req);
    res.headers.set("x-n", String(n.n));
    return res;
  });
  app.get("/", async (req) => new Response("ok"));
  const res = await app.handle(new Request("http://h/"));
  const body = await res.text();
  console.log(body, res.headers.get("x-n") ?? "", new RouterTable().x);
}
// case: router_clone
// error: can't clone a value holding a Dyn
// A Router can't be cloned: clones would share one table of routes.
function main() {
  let app = new Router();
  const copy = app.clone();
}
// case: router_decoded_params
// expect: 200 café /users/caf%C3%A9
// expect: 400 Bad Request
// expect: 400 Bad Request
// expect: middleware ran
// expect: 200 100% /users/100%25
// A :param arrives percent-decoded as UTF-8; one that isn't is answered 400 before any
// middleware or handler runs.
async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    if (req.path !== "/users/caf%C3%A9") console.log("middleware ran");
    const res = await next(req);
    return res;
  });
  app.get("/users/:name", async (req) => new Response(req.param("name") + " " + req.path));
  for (const path of ["/users/caf%C3%A9", "/users/%E9", "/users/%zz", "/users/100%25"]) {
    const res = await app.handle(new Request("http://h" + path));
    const body = await res.text();
    console.log(res.status, body.trim());
  }
}
// case: router_bad_host
// expect: h 200 admin x
// expect: h:8080 200 admin x
// expect: h:abc 400 Bad Request
// expect: a^b 400 Bad Request
// expect: [::1 400 Bad Request
// expect: a%zz 400 Bad Request
// A Host header the URL parser refuses is answered 400, never routed with some other path.
async function ask(port: i64, host: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(2000));
  await conn.write(new TextEncoder().encode("GET /admin/x HTTP/1.1\r\nHost: " + host + "\r\nConnection: close\r\n\r\n"), AbortSignal.timeout(2000));
  let got: u8[] = [];
  while (true) {
    const more = await conn.read(4096, AbortSignal.timeout(2000));
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  const text = new TextDecoder().decode(got);
  const parts = text.split("\r\n\r\n");
  return parts[0].split(" ")[1] + " " + parts[parts.length - 1].trim();
}

async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/", async (req) => new Response("root"));
  app.get("/admin/:x", async (req) => new Response("admin " + req.param("x")));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  for (const host of ["h", "h:8080", "h:abc", "a^b", "[::1", "a%zz"]) {
    const said = await ask(found.port.load(), host);
    console.log(host, said);
  }
}
// case: router_own_url
// expect: 200 mine: /x
// A program's own URL and URLSearchParams classes work beside the HTTP library, which keeps
// std's under names no program can write.
class URL {
  constructor(public text: string) {}
  describe(): string { return "mine: " + this.text; }
}
class URLSearchParams {}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/x", async (req) => new Response(new URL(req.path).describe()));
  const res = await app.handle(new Request("http://h/x"));
  const body = await res.text();
  console.log(res.status, body);
}
// case: router_groups_serve
// expect: GET /health 200 ok|-|app
// expect: GET /users/7 200 user 7|users|app
// expect: GET /users/7/posts 200 posts of 7|users posts|app
// expect: GET /users/7/posts/3 200 post 3 of user 7|users posts|app
// expect: POST /users/7/posts 201 made for 7|users posts|app
// expect: HEAD /users/7/posts/3 200 |users posts|app
// expect: GET /users/7/nothing 404 Not Found|-|app
// expect: GET /users/7/posts/3/x 404 Not Found|-|app
// expect: GET /users 404 Not Found|-|app
// expect: GET /users/7/after 200 after 7|-|app
// expect: GET /v1 200 v1 root|-|app
// expect: GET /v1/ping 200 pong|-|app
// expect: POST /lower 200 lowered|-|app
// A router mounted under a prefix, and another mounted inside it, serve their routes below the
// prefixes with the prefix's params, each group's middleware running inside the parent's for its
// own routes only; a path below a prefix that no route takes is the parent's 404.
async function ask(port: i64, method: string, path: string): Promise<void> throws IoError | AbortError {
  const res = await fetch("http://127.0.0.1:" + String(port) + path, { method: method });
  const body = await res.text();
  console.log(method, path, res.status, body.trim() + "|" + (res.headers.get("x-groups") ?? "-") + "|" + (res.headers.get("x-app") ?? "-"));
}

function tag(name: string): (req: Request, next: (req: Request) => Promise<Response>) => Promise<Response> {
  return async (req, next) => {
    let res = await next(req);
    const had = res.headers.get("x-groups");
    res.headers.set("x-groups", had === null ? name : name + " " + had);
    return res;
  };
}

async function main(): Promise<void> throws IoError | AbortError {
  let posts = new Router();
  posts.use(tag("posts"));
  posts.get("/", async (req) => new Response("posts of " + req.param("id")));
  posts.get("/:pid", async (req) => new Response("post " + req.param("pid") + " of user " + req.param("id")));
  posts.post("/", async (req) => new Response("made for " + req.param("id"), { status: 201 }));
  let users = new Router();
  users.get("/", async (req) => new Response("user " + req.param("id")));
  users.route("/posts", posts);
  users.use(tag("users"));
  let v1 = new Router();
  v1.get("/", async (_req) => new Response("v1 root"));
  v1.get("ping", async (_req) => new Response("pong"));
  let app = new Router();
  app.use(async (req, next) => {
    let res = await next(req);
    res.headers.set("x-app", "app");
    return res;
  });
  app.get("/health", async (_req) => new Response("ok"));
  app.route("/users/:id", users);
  app.get("/users/:id/after", async (req) => new Response("after " + req.param("id")));
  app.route("v1/", v1);
  app.route("post", "/lower", async (_req) => new Response("lowered"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  await ask(port, "GET", "/health");
  await ask(port, "GET", "/users/7");
  await ask(port, "GET", "/users/7/posts");
  await ask(port, "GET", "/users/7/posts/3");
  await ask(port, "POST", "/users/7/posts");
  await ask(port, "HEAD", "/users/7/posts/3");
  await ask(port, "GET", "/users/7/nothing");
  await ask(port, "GET", "/users/7/posts/3/x");
  await ask(port, "GET", "/users");
  await ask(port, "GET", "/users/7/after");
  await ask(port, "GET", "/v1");
  await ask(port, "GET", "/v1/ping");
  await ask(port, "POST", "/lower");
}
// case: router_groups_static
// expect: /api/files/a.txt 200 file|assets
// expect: /api/files 200 index|assets
// expect: /api/files/ 200 index|assets
// expect: /api/files/b 200 b|assets
// expect: /api/files/missing 200 parent route|-
// expect: /api/files/.env 200 parent .env|-
// expect: /api/files/..%2fa.txt 404 Not Found|-
// expect: /api/files/nothing 404 Not Found|-
// expect: /api 404 Not Found|-
// A static route in a router mounted two levels down serves its files under the combined prefix,
// and a miss or a refusal there falls through to the parent's later routes, ending in the same 404.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";

async function show(app: Ref<Router>, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path));
  const body = await res.text();
  console.log(path, res.status, body.trim() + "|" + (res.headers.get("x-group") ?? "-"));
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-static-");
  writeFileSync(dir + "/a.txt", "file");
  writeFileSync(dir + "/index.html", "index");
  writeFileSync(dir + "/.env", "KEY=1");
  let assets = new Router();
  assets.use(async (req, next) => {
    let res = await next(req);
    res.headers.set("x-group", "assets");
    return res;
  });
  assets.static("/", dir);
  assets.get("/b", async (_req) => new Response("b"));
  let api = new Router();
  api.route("/files", assets);
  let app = new Router();
  app.route("/api", api);
  app.get("/api/files/missing", async (_req) => new Response("parent route"));
  app.get("/api/files/.env", async (_req) => new Response("parent .env"));
  for (const path of ["/api/files/a.txt", "/api/files", "/api/files/", "/api/files/b", "/api/files/missing", "/api/files/.env", "/api/files/..%2fa.txt", "/api/files/nothing", "/api"]) await show(app, path);
  rmSync(dir, { recursive: true });
}
// case: router_groups_rewrite
// expect: /api/old 401 no token
// expect: /api/old 200 secret
// expect: /api/new 200 new
// A group's middleware that changes the path has the request routed again, through the middleware
// of the group the new path belongs to.
async function show(app: Ref<Router>, path: string, token: boolean): Promise<void> {
  let headers = new Headers();
  if (token) headers.set("authorization", "Bearer x");
  const res = await app.handle(new Request("http://h" + path, { headers: headers }));
  const body = await res.text();
  console.log(path, res.status, body.trim());
}

async function main(): Promise<void> {
  let admin = new Router();
  admin.use(async (req, next) => {
    if (!req.headers.has("authorization")) return new Response("no token", { status: 401 });
    const res = await next(req);
    return res;
  });
  admin.get("/secret", async (_req) => new Response("secret"));
  let api = new Router();
  api.use(async (req, next) => {
    let moved = req;
    if (moved.path === "/api/old") moved.path = "/admin/secret";
    const res = await next(moved);
    return res;
  });
  api.get("/old", async (_req) => new Response("old"));
  api.get("/new", async (_req) => new Response("new"));
  let app = new Router();
  app.route("/api", api);
  app.route("/admin", admin);
  await show(app, "/api/old", false);
  await show(app, "/api/old", true);
  await show(app, "/api/new", false);
}
// case: router_groups_moved
// error: 'api' was moved, so it can't be used here
// Mounting a router moves it in, so routes can't be added to it afterwards.
function main() {
  let api = new Router();
  let app = new Router();
  app.route("/api", api);
  api.get("/x", async (_req) => new Response("x"));
}
// case: router_route_arguments
// error: no overload of 'Router.route' takes ("GET", "/api")
// A route needs its handler; a router to mount is the only two-argument form.
function main() {
  let app = new Router();
  app.route("GET", "/api");
}
// case: router_groups_loop
// expect: /g/a 500 Internal Server Error
// expect: /ok 200 ok
// Group middleware that keep rewriting a request between each other's routes are stopped with a
// 500 after a few re-routes, and the server goes on serving.
async function get(port: i64, path: string): Promise<void> throws IoError | AbortError {
  const res = await fetch("http://127.0.0.1:" + String(port) + path);
  const body = await res.text();
  console.log(path, res.status, body.trim());
}

async function main(): Promise<void> throws IoError | AbortError {
  let g = new Router();
  g.use(async (req, next) => {
    let moved = req;
    moved.path = moved.path === "/g/a" ? "/g/b" : "/g/a";
    const res = await next(moved);
    return res;
  });
  g.get("/a", async (_req) => new Response("a"));
  g.get("/b", async (_req) => new Response("b"));
  let app = new Router();
  app.route("/g", g);
  app.get("/ok", async (_req) => new Response("ok"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  await get(found.port.load(), "/g/a");
  await get(found.port.load(), "/ok");
}
// case: router_groups_edges
// expect: GET /admin/secret 401 denied
// expect: GET /admin/secret/ 404 Not Found
// expect: GET /admin//secret 404 Not Found
// expect: GET //admin/secret 404 Not Found
// expect: GET /Admin/secret 404 Not Found
// expect: GET /admin/%73ecret 401 denied
// expect: GET /admin 401 denied
// expect: GET /admin/ 404 Not Found
// expect: GET /admin/zzz 401 denied
// expect: GET /admin/../admin/secret 401 denied
// expect: HEAD /admin/secret 401 denied
// expect: DELETE /admin/foo 401 denied
// expect: OPTIONS /admin/secret 401 denied
// expect: token GET /admin/secret 200 SECRET
// expect: token GET /admin 200 ROOT
// expect: token GET /admin/%73ecret 200 ALL secret
// expect: token DELETE /admin/foo 200 ALL foo
// expect: token OPTIONS /admin/secret 200 ALL secret
// expect: GET /users/1/2 200 child id 2
// expect: GET /e 200 E
// expect: GET /s 200 S
// A group's middleware runs for every path its routes take, encoded, dotted, or through an 'all'
// route; paths differing by a slash or by case are the parent's 404; routers mount under "" and
// "/" alike; and a child's :param named like the prefix's gives the child's value.
async function show(app: Ref<Router>, method: string, path: string, token: boolean): Promise<void> {
  let headers = new Headers();
  if (token) headers.set("authorization", "Bearer x");
  const res = await app.handle(new Request("http://h" + path, { method: method, headers: headers }));
  const body = await res.text();
  console.log((token ? "token " : "") + method, path, res.status, body.trim());
}

async function main(): Promise<void> {
  let admin = new Router();
  admin.use(async (req, next) => {
    if (!req.headers.has("authorization")) return new Response("denied", { status: 401 });
    const res = await next(req);
    return res;
  });
  admin.get("/secret", async (_req) => new Response("SECRET"));
  admin.get("/", async (_req) => new Response("ROOT"));
  admin.all("/:x", async (req) => new Response("ALL " + req.param("x")));
  let users = new Router();
  users.get("/:id", async (req) => new Response("child id " + req.param("id")));
  let empty = new Router();
  empty.get("/e", async (_req) => new Response("E"));
  let slash = new Router();
  slash.get("/s", async (_req) => new Response("S"));
  let app = new Router();
  app.route("/admin", admin);
  app.route("/users/:id", users);
  app.route("", empty);
  app.route("/", slash);
  for (const p of ["/admin/secret", "/admin/secret/", "/admin//secret", "//admin/secret", "/Admin/secret", "/admin/%73ecret", "/admin", "/admin/", "/admin/zzz", "/admin/../admin/secret"]) await show(app, "GET", p, false);
  await show(app, "HEAD", "/admin/secret", false);
  await show(app, "DELETE", "/admin/foo", false);
  await show(app, "OPTIONS", "/admin/secret", false);
  for (const p of ["/admin/secret", "/admin", "/admin/%73ecret"]) await show(app, "GET", p, true);
  await show(app, "DELETE", "/admin/foo", true);
  await show(app, "OPTIONS", "/admin/secret", true);
  for (const p of ["/users/1/2", "/e", "/s"]) await show(app, "GET", p, false);
}
// case: router_typed_body
// expect: 200 application/json [{"id":4,"name":"ann POST"}]
// expect: 200 application/json [{"id":4,"name":"bob POST"}]
// expect: 400 application/problem+json [{"type":"about:blank","title":"Bad Request","status":400,"detail":"Unexpected end of JSON input","errors":[{"path":"","expected":"valid JSON","message":"Unexpected end of JSON input"}]}]
// expect: 400 application/problem+json [{"type":"about:blank","title":"Bad Request","status":400,"detail":"missing field 'name' at $","errors":[{"path":"name","expected":"string","message":"missing field 'name' at $"}]}]
// expect: 200 text/plain;charset=UTF-8 [plain POST]
// A handler taking its body as a type has it read from JSON and answers with what it gives as
// JSON, an optional field left out while empty; a body that isn't that type is answered 400 with
// why, and the handler never runs.
type NewUser = { name: string; age?: i64 };
type User = { id: i64; name: string; nick?: string };
async function show(app: Ref<Router>, method: string, path: string, body: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method, body }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (req, body: NewUser): Promise<User> => ({ id: 4, name: body.name + " " + req.method }));
  app.post("/plain", async (req) => new Response("plain " + req.method));
  await show(app, "POST", "/users", "{\"name\":\"ann\"}");
  await show(app, "POST", "/users", "{\"name\":\"bob\",\"age\":3}");
  await show(app, "POST", "/users", "{\"name\":");
  await show(app, "POST", "/users", "{\"age\":3}");
  await show(app, "POST", "/plain", "{\"name\":");
}
// case: router_typed_form
// expect: 200 application/json [{"name":"ann","age":7,"admin":true,"tags":["a","b"]}]
// expect: 200 application/json [{"name":"bo","age":30,"tags":[]}]
// expect: 400 application/problem+json [{"type":"about:blank","title":"Bad Request","status":400,"detail":"field 'age' isn't a number: \"x\"","errors":[{"path":"age","expected":"number","message":"field 'age' isn't a number: \"x\""}]}]
// expect: 400 application/problem+json [{"type":"about:blank","title":"Bad Request","status":400,"detail":"missing field 'name' at $","errors":[{"path":"name","expected":"string","message":"missing field 'name' at $"}]}]
// expect: 200 application/json [{"name":"cy","age":2,"tags":["z"]}]
// expect: 415 application/problem+json [{"type":"about:blank","title":"Unsupported Media Type","status":415,"detail":"the body is read from application/json, application/x-www-form-urlencoded or multipart/form-data, not 'text/plain'"}]
// expect: 415 application/problem+json [{"type":"about:blank","title":"Unsupported Media Type","status":415,"detail":"the body is read from application/json, not 'application/x-www-form-urlencoded;charset=UTF-8'"}]
// A typed body is read from a URL-encoded or multipart form as well as JSON: strings as given,
// numbers and booleans parsed, a repeated key into an array, a file part left out. A body of any
// other content type, or a form for a type no form gives, is answered 415.
type Signup = { name: string; age: i64; admin?: boolean; tags: string[] };
type Nested = { at: { x: i64 } };
async function show(app: Ref<Router>, req: Request): Promise<void> {
  const res = await app.handle(req);
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
function post(path: string, body: string | FormData | URLSearchParams, type: string): Request {
  let headers = new Headers();
  if (type.length > 0) headers.set("content-type", type);
  return new Request("http://h" + path, { method: "POST", body, headers });
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/signup", async (_req, body: Signup): Promise<Signup> => body);
  app.post("/nested", async (_req, body: Nested): Promise<i64> => body.at.x);
  await show(app, post("/signup", new URLSearchParams("name=ann&age=7&admin=on&tags=a&tags=b"), ""));
  let form = new FormData();
  form.append("name", "bo");
  form.append("age", " 30 ");
  form.append("avatar", new File(["png"], "a.png", { type: "image/png" }));
  await show(app, post("/signup", form, ""));
  await show(app, post("/signup", new URLSearchParams("name=ann&age=x"), ""));
  await show(app, post("/signup", new URLSearchParams("age=1"), ""));
  await show(app, post("/signup", "{\"name\":\"cy\",\"age\":2,\"tags\":[\"z\"]}", "application/json"));
  await show(app, post("/signup", "name=ann", "text/plain"));
  await show(app, post("/nested", new URLSearchParams("x=1"), ""));
}
// case: router_typed_response
// expect: 200 application/json [{"id":3,"name":"/users/7"}]
// expect: 200 application/json [[1,2,3]]
// expect: 200 application/json ["sync"]
// expect: gone /users/7
// expect: 204 none []
// expect: 200 application/json [{"hits":1}]
// expect: 200 application/json [{"hits":2}]
// A handler's written return type is what it answers with as JSON, a handler giving nothing
// answers 204, and a handler keeps what it captures.
type User = { id: i64; name: string };
type Hits = { hits: i64 };
async function show(app: Ref<Router>, method: string, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
async function main(): Promise<void> {
  let app = new Router();
  const hits = shared({ n: new Atomic(0) });
  app.get("/users/:id", async (req): Promise<User> => ({ id: 3, name: req.path }));
  app.get("/list", async (): Promise<i64[]> => [1, 2, 3]);
  app.get("/sync", (_req): string => "sync");
  app.delete("/users/:id", async (req: Request): Promise<void> => {
    console.log("gone", req.path);
  });
  app.get("/hits", async (_req): Promise<Hits> => ({ hits: hits.n.add(1) + 1 }));
  await show(app, "GET", "/users/7");
  await show(app, "GET", "/list");
  await show(app, "GET", "/sync");
  await show(app, "DELETE", "/users/7");
  await show(app, "GET", "/hits");
  await show(app, "GET", "/hits");
}
// case: router_typed_named
// expect: 200 application/json [{"id":7,"name":"cy"}]
// expect: 400 application/problem+json [{"type":"about:blank","title":"Bad Request","status":400,"detail":"missing field 'name' at $","errors":[{"path":"name","expected":"string","message":"missing field 'name' at $"}]}]
// expect: 200 application/json [{"id":3,"name":"PUT"}]
// expect: 200 application/json [{"id":1,"name":"di"}]
// expect: 200 application/json [{"id":7,"name":"ed"}]
// A function named as a handler is typed by its declaration, and 'route' takes a handler that
// says its types as the methods named for a verb do.
type NewUser = { name: string };
type User = { id: i64; name: string };
async function create(_req: Request, body: NewUser): Promise<User> {
  return { id: 7, name: body.name };
}
function describe(req: Request): User {
  return { id: 3, name: req.method };
}
async function show(app: Ref<Router>, method: string, path: string, body: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method, body }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", create);
  app.put("/users", describe);
  app.route("POST", "/things", async (_req, body: NewUser): Promise<User> => ({ id: 1, name: body.name }));
  app.route("patch", "/users", create);
  await show(app, "POST", "/users", "{\"name\":\"cy\"}");
  await show(app, "POST", "/users", "{}");
  await show(app, "PUT", "/users", "");
  await show(app, "POST", "/things", "{\"name\":\"di\"}");
  await show(app, "PATCH", "/users", "{\"name\":\"ed\"}");
}
// case: router_typed_body_not_json
// error: values of type 'Set<string>' can't be read from JSON: a Set has no JSON form; use an array of its members
async function main(): Promise<void> {
  let app = new Router();
  app.post("/tags", async (_req, body: Set<string>) => new Response("" + body.size));
}
// case: router_typed_answer_not_json
// error: values of type 'Point' can't be written as JSON: a class is written as JSON when it has '@derive(Json)', which 'Point' doesn't
class Point {
  x: i64;
  constructor(x: i64) { this.x = x; }
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/point", async (_req): Promise<Point> => new Point(1));
}
// case: router_typed_throws
// expect: 409 text/plain;charset=UTF-8 [taken: root]
// expect: 200 application/json [{"name":"ann"}]
// A typed handler may throw: an error with 'intoResponse()' answers with the response it makes.
type NewUser = { name: string };
class Taken extends Error implements IntoResponse {
  intoResponse(): Response {
    return new Response("taken: " + this.message, { status: 409 });
  }
}
async function show(app: Ref<Router>, body: string): Promise<void> {
  const res = await app.handle(new Request("http://h/users", { method: "POST", body }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<NewUser> => {
    if (body.name === "root") throw new Taken(body.name);
    return body;
  });
  await show(app, "{\"name\":\"root\"}");
  await show(app, "{\"name\":\"ann\"}");
}
// case: router_typed_named_throws
// expect: 500 application/json [{"error":"Internal Server Error"}]
// expect: 200 application/json [{"name":"ann"}]
// An error without 'intoResponse()' answers a 500 that doesn't say what it was.
type NewUser = { name: string };
class Taken extends Error {}
async function create(_req: Request, body: NewUser): Promise<NewUser> throws Taken {
  if (body.name === "root") throw new Taken("secret detail");
  return body;
}
async function show(app: Ref<Router>, body: string): Promise<void> {
  const res = await app.handle(new Request("http://h/users", { method: "POST", body }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", create);
  await show(app, "{\"name\":\"root\"}");
  await show(app, "{\"name\":\"ann\"}");
}
// case: router_errors_plain
// expect: 404 text/plain;charset=UTF-8 [no user 7]
// expect: 200 text/plain;charset=UTF-8 [user 1]
// expect: 418 text/plain;charset=UTF-8 [teapot]
// expect: 500 text/plain;charset=UTF-8 [bad input]
// A plain handler may throw too: its own response, a thrown Response as it is, and a string as a
// 500's text.
class NotFound extends Error implements IntoResponse {
  intoResponse(): Response {
    return new Response(this.message, { status: 404 });
  }
}
function find(id: string): string throws NotFound {
  if (id !== "1") throw new NotFound("no user " + id);
  return "user " + id;
}
async function show(app: Ref<Router>, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response(find(req.param("id"))));
  app.get("/tea", async (_req) => {
    throw new Response("teapot", { status: 418 });
  });
  app.get("/bad", async (_req) => {
    throw "bad input";
  });
  await show(app, "/users/7");
  await show(app, "/users/1");
  await show(app, "/tea");
  await show(app, "/bad");
}
// case: router_errors_answer
// expect: 201 text/plain;charset=UTF-8 [made ann]
// A handler's written return type with 'intoResponse()' answers with the response it makes.
class Created implements IntoResponse {
  name: string;
  constructor(name: string) { this.name = name; }
  intoResponse(): Response {
    return new Response("made " + this.name, { status: 201 });
  }
}
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req): Promise<Created> => new Created("ann"));
  const res = await app.handle(new Request("http://h/users", { method: "POST" }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}
// case: router_state
// expect: mw 1
// expect: 200 text/plain;charset=UTF-8 [hits 1]
// expect: mw 2
// expect: 200 application/json [{"id":2,"name":"ann"}]
// expect: mw 3
// expect: 404 text/plain;charset=UTF-8 [Not Found]
// A router's state is given to each handler and middleware, cloned for each request; a handler
// taking a body takes it after the state.
type NewUser = { name: string };
type User = { id: i64; name: string };
type App = shared<{ hits: Atomic<i64> }>;
async function create(_req: Request, state: App, body: NewUser): Promise<User> {
  return { id: state.hits.load(), name: body.name };
}
async function show(app: Ref<StateRouter<App>>, method: string, path: string, body: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method, body }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text.trim() + "]");
}
async function main(): Promise<void> {
  const initial: App = shared({ hits: new Atomic(0) });
  let app = new Router().state(initial);
  app.use(async (req, state, next) => {
    console.log("mw", state.hits.add(1) + 1);
    const res = await next(req);
    return res;
  });
  app.get("/hits", async (_req, state) => new Response("hits " + state.hits.load()));
  app.post("/users", create);
  await show(app, "GET", "/hits", "");
  await show(app, "POST", "/users", "{\"name\":\"ann\"}");
  await show(app, "GET", "/nowhere", "");
}
// case: router_typed_untyped_body
// error: a route's handler's parameter after the request is its body, read as JSON, so it needs the body's type written
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body) => new Response("x"));
}
// case: router_typed_three_parameters
// error: a route's handler can't be given a 'i64': it isn't the request, the router's state, a field of the state by its type, or a class implementing FromRequest, and the body, read as JSON, is already the '{ name: string }'
type NewUser = { name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req: Request, body: NewUser, _extra: i64): Promise<NewUser> => body);
}
// case: router_typed_get_body
// error: a GET request carries no body, so its handler can't take one after the request
type Query = { q: string };
async function main(): Promise<void> {
  let app = new Router();
  app.get("/search", async (_req, body: Query): Promise<Query> => body);
}
// case: router_method_not_allowed
// expect: GET /users 200 [-] list
// expect: DELETE /users 405 [GET, HEAD, POST, OPTIONS] Method Not Allowed
// expect: OPTIONS /users 204 [GET, HEAD, POST, OPTIONS]
// expect: PUT /items/3 405 [PATCH, OPTIONS] Method Not Allowed
// expect: OPTIONS /custom 200 [-] own options
// expect: PUT /any 200 [-] any
// expect: GET /nowhere 404 [-] Not Found
// expect: OPTIONS /nowhere 404 [-] Not Found
// expect: POST /files/a.txt 404 [-] Not Found
// A path routed only for other methods gets a 405 naming each once, OPTIONS there a 204 naming them,
// and an OPTIONS or 'all' route of the program's own still answers first; static routes and
// paths no route takes stay 404.
async function show(app: Ref<Router>, method: string, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method: method }));
  const body = await res.text();
  console.log(`${method} ${path} ${res.status} [${res.headers.get("allow") ?? "-"}] ${body.trim()}`.trimEnd());
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/users", async (_req) => new Response("list"));
  app.post("/users", async (_req) => new Response("made", { status: 201 }));
  app.patch("/items/3", async (_req) => new Response("patched three"));
  app.patch("/items/:id", async (_req) => new Response("patched"));
  app.route("OPTIONS", "/custom", async (_req) => new Response("own options"));
  app.get("/custom", async (_req) => new Response("custom"));
  app.all("/any", async (_req) => new Response("any"));
  app.static("/files", ".");
  await show(app, "GET", "/users");
  await show(app, "DELETE", "/users");
  await show(app, "OPTIONS", "/users");
  await show(app, "PUT", "/items/3");
  await show(app, "OPTIONS", "/custom");
  await show(app, "PUT", "/any");
  await show(app, "GET", "/nowhere");
  await show(app, "OPTIONS", "/nowhere");
  await show(app, "POST", "/files/a.txt");
}
// case: router_wildcard
// expect: /files 200 files []
// expect: /files/ 200 files []
// expect: /files/a.txt 200 files [a.txt]
// expect: /files/docs/a%20b.txt 200 files [docs/a b.txt]
// expect: /filesx 404 Not Found
// expect: /users/7/x/y 200 user 7 [x/y]
// expect: /api/v1/anything 200 api [v1/anything]
// expect: /api 200 api []
// A last '*' segment takes the rest of the path, none included, read percent-decoded as the
// param '*'; it works after :params and in a mounted router.
async function show(app: Ref<Router>, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path));
  const body = await res.text();
  console.log(path, res.status, body.trim());
}

async function main(): Promise<void> {
  let api = new Router();
  api.get("/*", async (req) => new Response("api [" + req.param("*") + "]"));
  let app = new Router();
  app.get("/files/*", async (req) => new Response("files [" + req.param("*") + "]"));
  app.get("/users/:id/*", async (req) => new Response("user " + req.param("id") + " [" + req.param("*") + "]"));
  app.route("/api", api);
  for (const p of ["/files", "/files/", "/files/a.txt", "/files/docs/a%20b.txt", "/filesx", "/users/7/x/y", "/api/v1/anything", "/api"]) await show(app, p);
}
// case: router_not_found
// expect: seen /nowhere
// expect: 404 application/json {"error":"no route for /nowhere"}
// expect: seen /old
// expect: 404 application/json {"error":"no route for /gone"}
// expect: seen /a
// expect: 405 text/plain;charset=UTF-8 Method Not Allowed
// expect: seen /a
// expect: 200 text/plain;charset=UTF-8 a
// notFound's handler answers what no route takes, inside the middleware, after a re-route too,
// and the last set wins; a 405 is still the router's own.
async function show(app: Ref<Router>, method: string, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method: method }));
  const body = await res.text();
  console.log(res.status, res.headers.get("content-type") ?? "-", body.trim());
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    console.log("seen", req.path);
    let moved = req;
    if (moved.path === "/old") moved.path = "/gone";
    const res = await next(moved);
    return res;
  });
  app.get("/a", async (_req) => new Response("a"));
  app.notFound(async (_req) => new Response("first"));
  app.notFound(async (req) => {
    let res = new Response("{\"error\":\"no route for " + req.path + "\"}", { status: 404 });
    res.headers.set("content-type", "application/json");
    return res;
  });
  await show(app, "GET", "/nowhere");
  await show(app, "GET", "/old");
  await show(app, "POST", "/a");
  await show(app, "GET", "/a");
}
// case: router_state_not_found
// expect: 404 missing, 3 routes
// A StateRouter's notFound handler is given the state.
async function main(): Promise<void> {
  let app = new Router().state({ routes: 3 });
  app.get("/a", async (_req, _state) => new Response("a"));
  app.notFound(async (_req, state) => new Response("missing, " + String(state.routes) + " routes", { status: 404 }));
  const res = await app.handle(new Request("http://h/b"));
  const body = await res.text();
  console.log(res.status, body);
}
// case: router_state_disposable
// expect: mw db
// expect: 200 a from db
// expect: mw db
// expect: 404 missing from db
// A router's state may have a disposer, as a Database does: each route and middleware is given a
// clone of it, made through the state's own clone().
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  clone(): Conn { return new Conn(this.name); }
  [Symbol.dispose]() {}
}
async function main(): Promise<void> {
  let app = new Router().state(new Conn("db"));
  app.use(async (req, conn, next) => {
    console.log("mw", conn.name);
    const res = await next(req);
    return res;
  });
  app.get("/a", async (_req, conn) => new Response("a from " + conn.name));
  app.notFound(async (_req, conn) => new Response("missing from " + conn.name, { status: 404 }));
  for (const path of ["/a", "/b"]) {
    const res = await app.handle(new Request("http://h" + path));
    const body = await res.text();
    console.log(res.status, body);
  }
}
// case: router_params_typed
// expect: user 7
// expect: post 3 of ann
// expect: 42 /n/42
// expect: /files/x
// A route's req.params has a string field for each :name in its literal path.
async function body(app: Ref<Router>, path: string): Promise<string> {
  const res = await app.handle(new Request("http://h" + path));
  return await res.text();
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.params.id));
  app.get("/users/:user/posts/:post", async (req) => {
    const { post } = req.params;
    const p = req.params;
    return new Response(`post ${post} of ${p.user}`);
  });
  app.route("GET", "/n/:n", async (req) => {
    const n = parseInt(req.params.n) ?? 0;
    return new Response(`${n} ${req.path}`);
  });
  app.get("/files/:name", async (req) => new Response(req.path));
  for (const path of ["/users/7", "/users/ann/posts/3", "/n/42", "/files/x"]) {
    const text = await body(app, path);
    console.log(text);
  }
}
// case: router_params_state_and_typed
// expect: 200 [{"id":"9","name":"ann"}]
// expect: hits 1 for 5
// A typed handler and a StateRouter's handler read req.params as a plain one does.
type User = { id: string; name: string };
type NewUser = { name: string };
type App = shared<{ hits: Atomic<i64> }>;
async function main(): Promise<void> {
  const initial: App = shared({ hits: new Atomic(0) });
  let app = new Router().state(initial);
  app.put("/users/:id", async (req, _state, body: NewUser): Promise<User> => ({ id: req.params.id, name: body.name }));
  app.get("/hits/:at", async (req, state) => new Response(`hits ${state.hits.add(1) + 1} for ${req.params.at}`));
  const res = await app.handle(new Request("http://h/users/9", { method: "PUT", body: "{\"name\":\"ann\"}" }));
  const text = await res.text();
  console.log(res.status, "[" + text + "]");
  const hit = await app.handle(new Request("http://h/hits/5"));
  const hits = await hit.text();
  console.log(hits);
}
// case: router_params_named_type
// expect: a b
// expect: {}
// std's RouteParams names a path's params as a type of its own.
function main() {
  const p: RouteParams<"/x/:a/y/:b"> = { a: "a", b: "b" };
  const none: RouteParams<"/x"> = {};
  console.log(p.a, p.b);
  console.log(none);
}
// case: router_params_misspelled
// error: 'idd'
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response(req.params.idd));
}
// case: router_params_none
// error: 'id'
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users", async (req) => new Response(req.params.id));
}
// case: router_openapi
// expect: 200 application/json 3.1.0
// expect: {"/users":{"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}},"application/x-www-form-urlencoded":{"schema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}},"multipart/form-data":{"schema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}}}},"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"id":{"type":"integer"},"name":{"type":"string"}},"required":["id","name"]}}}},"400":{"description":"Bad Request","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}},"415":{"description":"Unsupported Media Type","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}}}}},"/items/{id}":{"get":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"array","items":{"type":"integer"}}}}}}}}}
// expect: 200 application/json
// The document is made from the program's routes while compiling and served as written; the
// route serving it isn't one of them.
type NewUser = { name: string };
type User = { id: i64; name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<User> => ({ id: 1, name: body.name }));
  app.openapi("/openapi.json");
  app.get("/items/:id", async (_req): Promise<i64[]> => [1, 2]);
  const res = await app.handle(new Request("http://h/openapi.json"));
  const text = await res.text();
  try {
    const v = JSON.parse(text);
    if (v instanceof Map) {
      const version = v.get("openapi");
      console.log(res.status, res.headers.get("content-type") ?? "", typeof version === "string" ? version : "?");
      console.log(JSON.stringify(v.get("paths")));
    }
  } catch (e) {
    console.log(e.message);
  }
  let state = new Router().state(1);
  state.openapi("/spec");
  const spec = await state.handle(new Request("http://h/spec"));
  console.log(spec.status, spec.headers.get("content-type") ?? "");
}
// case: router_docs
// expect: 200 text/html; charset=utf-8
// expect: true true true true true
// expect: true true true
// expect: false
// expect: 200 text/html; charset=utf-8
// The page is rendered from the program's OpenAPI document while compiling: each route's method,
// path, parameters and bodies as types, named schemas linked, and no script.
type NewUser = { name: string; age?: i64 };
type User = { id: i64; name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<User> => ({ id: 1, name: body.name }));
  app.docs("/docs");
  app.get("/items/:id", async (_req): Promise<i64[]> => [1, 2]);
  const res = await app.handle(new Request("http://h/docs"));
  const page = await res.text();
  console.log(res.status, res.headers.get("content-type") ?? "");
  console.log(page.startsWith("<!DOCTYPE html>"), page.includes("<code>/users</code>"), page.includes("<code>/items/{id}</code>"), page.includes(">post</span>"), page.includes(">get</span>"));
  console.log(page.includes("{ age?: integer; name: string }"), page.includes("integer[]"), page.includes("<code>id</code></td><td>path</td>"));
  console.log(page.includes("<script"));
  let state = new Router().state(1);
  state.docs("/reference");
  const ref = await state.handle(new Request("http://h/reference"));
  console.log(ref.status, ref.headers.get("content-type") ?? "");
}
// case: router_routes
// expect: GET / false
// expect: POST /users false
// expect: GET /users/:id false
// expect: ALL /any false
// expect: GET /files true
// expect: GET /chat false
// expect: GET /api false
// expect: DELETE /api/items/:id false
// expect: GET /api/assets true
// expect: PUT /after false
// expect: 1 PUT /x
// Every route in the order it was added, a mounted router's at its place under the prefix; a
// route for every method is ALL, and a static route is a prefix.
async function main(): Promise<void> {
  let api = new Router();
  api.get("/", async (_req) => new Response("api"));
  api.delete("items/:id", async (_req) => new Response("gone"));
  api.static("/assets/", ".");
  let app = new Router();
  app.get("/", async (_req) => new Response("home"));
  app.post("/users", async (_req) => new Response("made"));
  app.route("get", "/users/:id", async (_req) => new Response("user"));
  app.all("/any", async (_req) => new Response("any"));
  app.static("/files", ".");
  app.ws("/chat", async (_ws, _req) => {});
  app.route("/api", api);
  app.put("/after", async (_req) => new Response("after"));
  for (const r of app.routes()) console.log(r.method, r.path, r.prefix);
  let state = new Router().state(1);
  state.put("/x", async (_req, _n) => new Response("x"));
  const listed = state.routes();
  console.log(listed.length, listed[0].method, listed[0].path);
}
// case: router_route_shadowed
// error: this route never runs: the route for 'GET /users/:id' is tried first and takes every request it would
// The first route matching a request runs, so one after a route taking all its requests never does.
function main() {
  let app = new Router();
  app.get("/users/:id", async (_req) => new Response("user"));
  app.get("/users/me", async (_req) => new Response("me"));
}
// case: router_route_repeated
// error: this route never runs: the route for 'POST /items' is tried first
function main() {
  let app = new Router();
  app.post("/items", async (_req) => new Response("made"));
  app.route("post", "/items", async (_req) => new Response("made again"));
}
// case: router_route_head_after_get
// error: this route never runs: the route for 'GET /a' is tried first
// A GET route answers HEAD requests too.
function main() {
  let app = new Router();
  app.get("/a", async (_req) => new Response("a"));
  app.route("HEAD", "/a", async (_req) => new Response(null));
}
// case: router_route_shadowed_all
// error: this route never runs: the route for 'ALL /files/*' is tried first
function main() {
  let app = new Router();
  app.all("/files/*", async (_req) => new Response("any file"));
  app.delete("/files/a/b", async (_req) => new Response("gone"));
}
// case: router_route_shadowed_mounted
// error: this route never runs: the route for 'GET /api/x' is tried first
// A mounted router's routes join the table at the mount, under its prefix.
function main() {
  let api = new Router();
  api.get("/x", async (_req) => new Response("x"));
  let app = new Router();
  app.route("/api", api);
  app.get("/api/x", async (_req) => new Response("parent x"));
}
// case: router_route_ambiguous
// error: this route and the route for 'GET /users/:id' tried before it both take some requests, and neither takes every request of the other
// '/users/me' matches both, and neither path is the more specific.
function main() {
  let app = new Router();
  app.get("/users/:id", async (_req) => new Response("user"));
  app.get("/:kind/me", async (_req) => new Response("me"));
}
// case: router_route_ambiguous_methods
// error: this route and the route for 'GET /users/:id' tried before it both take some requests
// The first is the more specific in method and the second in path.
function main() {
  let app = new Router();
  app.get("/users/:id", async (_req) => new Response("user"));
  app.all("/users/me", async (_req) => new Response("me"));
}
// case: router_route_specific_first
// expect: GET /users/me me
// expect: GET /users/7 user 7
// expect: GET /users/ any
// expect: PUT /users/7 put 7
// expect: GET /other/x any
// A route taking only some of a later route's requests comes first, as specific before general.
async function show(app: Ref<Router>, method: string, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method: method }));
  console.log(method, path, (await res.text()).trim());
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/me", async (_req) => new Response("me"));
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  app.put("/users/:id", async (req) => new Response("put " + req.param("id")));
  app.all("/*", async (_req) => new Response("any"));
  await show(app, "GET", "/users/me");
  await show(app, "GET", "/users/7");
  await show(app, "GET", "/users/");
  await show(app, "PUT", "/users/7");
  await show(app, "GET", "/other/x");
}
// case: router_inject
// expect: 200 [hello ann, 3 left]
// expect: 401 [no user]
// expect: 200 [{"by":"ann","item":"pen"}]
// expect: 401 [no user]
// A handler's parameters are given by their types, in any order: a class implementing FromRequest
// is made from each request, what its fromRequest throws answered as the handler's own errors are,
// and a type one field of the state has is given that field.
class Unauthorized extends Error implements IntoResponse {
  intoResponse(): Response {
    return new Response(this.message, { status: 401 });
  }
}
class CurrentUser implements FromRequest {
  name: string;
  constructor(name: string) { this.name = name; }
  static async fromRequest(req: Request): Promise<CurrentUser> throws Unauthorized {
    const name = req.headers.get("x-user") ?? "";
    if (name === "") throw new Unauthorized("no user");
    return new CurrentUser(name);
  }
}
type Config = { greeting: string; limit: i64 };
type NewItem = { item: string };
type Made = { by: string; item: string };
async function make(user: CurrentUser, body: NewItem): Promise<Made> {
  return { by: user.name, item: body.item };
}
async function show(app: Ref<StateRouter<Config>>, method: string, user: string, body: string): Promise<void> {
  let headers = new Headers();
  if (user !== "") headers.set("x-user", user);
  const res = await app.handle(new Request("http://h/items", { method, headers, body }));
  const text = await res.text();
  console.log(res.status, "[" + text.trim() + "]");
}
async function main(): Promise<void> {
  const config: Config = { greeting: "hello", limit: 3 };
  let app = new Router().state(config);
  app.get("/items", async (greeting: string, user: CurrentUser, limit: i64) => new Response(`${greeting} ${user.name}, ${limit} left`));
  app.post("/items", make);
  await show(app, "GET", "ann", "");
  await show(app, "GET", "", "");
  await show(app, "POST", "ann", "{\"item\":\"pen\"}");
  await show(app, "POST", "", "{\"item\":\"pen\"}");
}
// case: router_inject_sync
// expect: 200 [tenant acme for /t]
// expect: 200 [tenant none for /t]
// A FromRequest whose fromRequest isn't async is called as it is, and the request may come after
// what is made from it.
class Tenant implements FromRequest {
  id: string;
  constructor(id: string) { this.id = id; }
  static fromRequest(req: Request): Tenant {
    return new Tenant(req.headers.get("x-tenant") ?? "none");
  }
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/t", async (tenant: Tenant, req: Request) => new Response(`tenant ${tenant.id} for ${req.path}`));
  for (const tenant of ["acme", ""]) {
    let headers = new Headers();
    if (tenant !== "") headers.set("x-tenant", tenant);
    const res = await app.handle(new Request("http://h/t", { headers }));
    const text = await res.text();
    console.log(res.status, "[" + text + "]");
  }
}
// case: router_inject_two_fields
// error: a route's handler's parameter of type 'string' could be the router state's field 'from' or 'to'; give the one it means a type of its own
async function main(): Promise<void> {
  let app = new Router().state({ from: "a", to: "b" });
  app.get("/x", async (name: string) => new Response(name));
}
// case: router_inject_unresolved
// error: a route's handler can't be given a 'Clock'
class Clock {
  now: i64;
  constructor(now: i64) { this.now = now; }
}
type Note = { text: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/x", async (_req: Request, note: Note, clock: Clock) => new Response(note.text + String(clock.now)));
}
// case: router_version
// expect: 200 [{"id":7,"name":"Ann Lee"}]
// expect: 200 [{"fullName":"Ann Lee","id":7}]
// expect: 200 [ok]
// expect: 200 [ok]
// expect: 200 [{"id":1}]
// expect: 200 [{"id":1,"plan":"pro"}]
// expect: 404 [missing]
// API versions, Stripe-style: v2 renames a field of the user, so v1's prefix runs v2's handler
// and converts its answer down; a route v2 doesn't redefine is served under /v2 too; a response
// that only gains fields needs no converter, and v1 keeps its own handler; an error passes as it is.
type UserV1 = { id: i64; name: string };
type UserV2 = { fullName: string; id: i64 };
type OrgV1 = { id: i64 };
type OrgV2 = { id: i64; plan: string };
function userV1(u: UserV2): UserV1 {
  return { id: u.id, name: u.fullName };
}
async function show(api: Ref<Router>, path: string): Promise<void> {
  const res = await api.handle(new Request("http://h" + path));
  const text = await res.text();
  console.log(res.status, "[" + text.trim() + "]");
}
async function main(): Promise<void> {
  let v1 = new Router();
  v1.get("/users/:id", async (_req: Request): Promise<UserV1> => {
    return { id: 7, name: "old" };
  });
  v1.get("/health", async (_req: Request) => new Response("ok"));
  v1.get("/orgs", async (_req: Request): Promise<OrgV1> => {
    return { id: 1 };
  });
  let v2 = new Router();
  v2.get("/users/:id", async (req: Request): Promise<UserV2> => {
    if (req.param("id") !== "7") throw new Response("missing", { status: 404 });
    return { fullName: "Ann Lee", id: 7 };
  });
  v2.get("/orgs", async (_req: Request): Promise<OrgV2> => {
    return { id: 1, plan: "pro" };
  });
  let api = new Router();
  api.version("v1", v1);
  api.version("v2", v2, [userV1]);
  await show(api, "/v1/users/7");
  await show(api, "/v2/users/7");
  await show(api, "/v1/health");
  await show(api, "/v2/health");
  await show(api, "/v1/orgs");
  await show(api, "/v2/orgs");
  await show(api, "/v1/users/8");
}
// case: router_version_removed
// error: the route for 'GET /users' answers a '{ fullName: string; id: i64 }', which doesn't fit the '{ id: i64; name: string }' the version 'v1' answers: the field 'name' is removed; pass a converter
type UserV1 = { id: i64; name: string };
type UserV2 = { fullName: string; id: i64 };
async function main(): Promise<void> {
  let v1 = new Router();
  v1.get("/users", async (_req: Request): Promise<UserV1> => {
    return { id: 7, name: "Ann" };
  });
  let v2 = new Router();
  v2.get("/users", async (_req: Request): Promise<UserV2> => {
    return { fullName: "Ann", id: 7 };
  });
  let api = new Router();
  api.version("v1", v1);
  api.version("v2", v2);
}
// case: router_version_retyped
// error: the field 'id' is now 'string', not 'i64'
type UserV1 = { id: i64 };
type UserV2 = { id: string };
async function main(): Promise<void> {
  let v1 = new Router();
  v1.get("/users", async (_req: Request): Promise<UserV1> => {
    return { id: 7 };
  });
  let v2 = new Router();
  v2.get("/users", async (_req: Request): Promise<UserV2> => {
    return { id: "u7" };
  });
  let api = new Router();
  api.version("v1", v1);
  api.version("v2", v2);
}
// case: router_version_converter_arrow
// error: an API version's converter is a top-level function taking one parameter
type UserV1 = { id: i64 };
type UserV2 = { id: string };
async function main(): Promise<void> {
  let v1 = new Router();
  v1.get("/users", async (_req: Request): Promise<UserV1> => {
    return { id: 7 };
  });
  let v2 = new Router();
  v2.get("/users", async (_req: Request): Promise<UserV2> => {
    return { id: "7" };
  });
  let api = new Router();
  api.version("v1", v1);
  api.version("v2", v2, [(u: UserV2): UserV1 => ({ id: 7 })]);
}
// case: router_host
// expect: 200 api users
// expect: 200 tenant acme
// expect: 200 tenant other
// expect: 200 main users
// expect: 200 main users
// expect: 404 Not Found
// expect: 200 api users
// expect: 405 GET, HEAD, OPTIONS
// router.host answers only for its host, by the Host header or the URL's authority, in any case
// and without the port; a '*' label takes any one label, and other hosts fall through to the
// routes after it.
import { testClient } from "std:testclient";

async function show(res: Response): Promise<void> {
  const status = res.status;
  if (status === 405) {
    console.log(status, res.headers.get("allow"));
    return;
  }
  const body = await res.text();
  console.log(status, body.trim());
}

async function main(): Promise<void> {
  let api = new Router();
  api.get("/users", async (_req) => new Response("api users"));
  let tenants = new Router();
  tenants.get("/", async (req) => new Response("tenant " + req.headers.get("host")!.split(".")[0]));
  let app = new Router();
  app.host("API.example.com", api);
  app.host("*.example.com", tenants);
  app.get("/users", async (_req) => new Response("main users"));
  const client = testClient(app);
  const r1 = await client.get("http://api.example.com:8080/users");
  await show(r1);
  let acme = new Request("http://localhost/");
  acme.headers.set("host", "acme.example.com");
  const r2 = await client.fetch(acme);
  await show(r2);
  let other = new Request("http://localhost/");
  other.headers.set("host", "other.example.com.");
  const r3 = await client.fetch(other);
  await show(r3);
  const r4 = await client.get("http://example.com/users");
  await show(r4);
  const r5 = await client.get("http://a.b.example.com/users");
  await show(r5);
  const r6 = await client.get("http://example.com/");
  await show(r6);
  let upper = new Request("http://localhost/users");
  upper.headers.set("host", "Api.Example.com:443");
  const r7 = await client.fetch(upper);
  await show(r7);
  let post = new Request("http://api.example.com/users", { method: "POST" });
  const r8 = await client.fetch(post);
  await show(r8);
}
// case: router_path_options
// expect: 301 /users?page=2
// expect: 301 /docs/
// expect: 308 /users
// expect: 200 users
// expect: 404 /nothing/
// expect: 404 /users/
// expect: 404 /USERS/ada
// expect: 200 Ada
// expect: 200 Ada
// strictSlash redirects a path missing a route only by its trailing slash to the route's form,
// keeping the query: 301 for GET, 308 for other methods. caseSensitive: false matches fixed
// segments in any case, keeping a :param's. Neither is on by default.
import { testClient } from "std:testclient";

async function show(res: Response): Promise<void> {
  const status = res.status;
  if (status === 301 || status === 308) {
    console.log(status, res.headers.get("location"));
    return;
  }
  const body = await res.text();
  console.log(status, body.trim());
}

async function main(): Promise<void> {
  let strict = new Router({ strictSlash: true });
  strict.get("/users", async (_req) => new Response("users"));
  strict.post("/users", async (_req) => new Response("made"));
  strict.get("/docs/", async (_req) => new Response("docs"));
  strict.notFound(async (req) => new Response(req.path, { status: 404 }));
  const a = testClient(strict);
  const r1 = await a.get("/users/?page=2");
  await show(r1);
  const r2 = await a.get("/docs");
  await show(r2);
  const r3 = await a.post("/users/");
  await show(r3);
  const r4 = await a.get("/users");
  await show(r4);
  const r5 = await a.get("/nothing/");
  await show(r5);
  let plain = new Router();
  plain.get("/users", async (_req) => new Response("users"));
  plain.get("/users/:name", async (req) => new Response(req.param("name")));
  plain.notFound(async (req) => new Response(req.path, { status: 404 }));
  const b = testClient(plain);
  const r6 = await b.get("/users/");
  await show(r6);
  const r7 = await b.get("/USERS/ada");
  await show(r7);
  const r8 = await b.get("/users/Ada");
  await show(r8);
  let loose = new Router({ caseSensitive: false });
  loose.get("/users/:name", async (req) => new Response(req.param("name")));
  const c = testClient(loose);
  const r9 = await c.get("/USERS/Ada");
  await show(r9);
}
// case: router_tree_order
// expect: /users/me -> me
// expect: /users/7 -> user 7
// expect: /users/ -> 404
// expect: /posts/new -> post new
// expect: /static/x.css -> 404 static
// expect: /files/a/b -> files a/b
// expect: / -> root
// expect: /a/1/b -> ab 1
// expect: /a/1/c -> 404
// expect: /x -> 405 GET, HEAD, OPTIONS
// Routes are found through their segments' tree, and the first route added that matches still
// wins: a literal before a param, a param before a literal, a prefix and a '*' route in their turn.
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/me", async (_req) => new Response("me"));
  app.get("/users/:id", async (req) => new Response("user " + req.params.id));
  app.get("/posts/:id", async (req) => new Response("post " + req.params.id));
  // A literal path here is refused while compiling as a route that never runs; a computed one
  // reaches the router, which still lets the earlier param route win.
  const shadowed = "/posts/" + "new";
  app.get(shadowed, async (_req) => new Response("never"));
  app.get("/static/*", async (_req) => new Response("404 static", { status: 404 }));
  app.get("/files/*", async (req) => new Response("files " + req.param("*")));
  app.get("/", async (_req) => new Response("root"));
  app.get("/a/:x/b", async (req) => new Response("ab " + req.params.x));
  app.get("/x", async (_req) => new Response("x"));
  for (const path of ["/users/me", "/users/7", "/users/", "/posts/new", "/static/x.css", "/files/a/b", "/", "/a/1/b", "/a/1/c"]) {
    const res = await app.handle(new Request("http://h" + path));
    const text = await res.text();
    console.log(path, "->", res.status === 404 && text === "Not Found\n" ? "404" : text);
  }
  const res = await app.handle(new Request("http://h/x", { method: "POST" }));
  console.log("/x ->", res.status, res.headers.get("allow") ?? "");
}
// case: router_ported_routes
// expect: 200 {"id":"7"}
// expect: 201 hi
// expect: 404 {"missing":"3"}
// expect: {"hello":"x"}
// expect: 200 text/html; charset=utf-8 <b>hi</b>
// The shapes fishc port --skeleton writes Hono, Express and Fastify routes in: a top-level app
// built by a function of its name, and each handler async, taking the request.
function app(): Router {
  let app = new Router();
  app.get("/users/:id", async (req) => Response.json({ id: req.param("id") }));
  app.post("/echo", async (req) => {
    const body = await req.text();
    return new Response(body, { status: 201 });
  });
  app.get("/items/:id", async (req) => {
    return Response.json({ missing: req.param("id") }, { status: 404 });
  });
  app.get("/hello", async (request) => Response.json({ hello: new URL(request.url).searchParams.get("name") }));
  app.get("/page", async (_req) => new Response("<b>hi</b>", { headers: { "content-type": "text/html; charset=utf-8" } }));
  return app;
}

async function main(): Promise<void> {
  const a = app();
  const user = await a.handle(new Request("http://h/users/7"));
  const userText = await user.text();
  console.log(user.status, userText);
  const echo = await a.handle(new Request("http://h/echo", { method: "POST", body: "hi" }));
  const echoText = await echo.text();
  console.log(echo.status, echoText);
  const item = await a.handle(new Request("http://h/items/3"));
  const itemText = await item.text();
  console.log(item.status, itemText);
  const hello = await a.handle(new Request("http://h/hello?name=x"));
  const helloText = await hello.text();
  console.log(helloText);
  const page = await a.handle(new Request("http://h/page"));
  const pageText = await page.text();
  console.log(page.status, page.headers.get("content-type"), pageText);
}
// case: router_openapi_optional_in_recursive_types
// expect: "leaf":{"type":"object","properties":{"a":{"type":"integer"},"y":{"type":"string"}},"required":["a"]
// expect: {"leaf":{"a":1},"kids":[]}
// The document lists an optional field as one that may be left out, inside a type holding itself too.
type Leaf = { a: i64; y?: string };
type Tree = { leaf: Leaf; kids: Tree[] };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/t", async (_req, body: Tree): Promise<Tree> => body);
  app.get("/r", async (_req) => {
    const t: Tree = { leaf: { a: 1 }, kids: [] };
    return Response.json(t);
  });
  app.openapi("/openapi.json");
  const doc = await app.handle(new Request("http://h/openapi.json"));
  const text = await doc.text();
  const from = text.indexOf(`"leaf":`);
  console.log(text.slice(from, text.indexOf(`"required":["a`, from) + 16));
  const res = await app.handle(new Request("http://h/r"));
  console.log(await res.text());
}
