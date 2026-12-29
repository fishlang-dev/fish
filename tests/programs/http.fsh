// case: http_bad_options
// expect: serve's maxBodySize is -1, but it can't be negative; give it in bytes
// expect: serve's headerTimeout is -5, but it can't be negative; give it in milliseconds, or 0 for no timeout
// expect: serve's idleTimeout is -1, but it can't be negative; give it in milliseconds, or 0 for no timeout
// A negative limit is refused when serve is called, before it listens.
async function attempt(options: ServeOptions): Promise<void> {
  try {
    await serve(options, async (req: Request) => new Response("hi"));
    console.log("served");
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> {
  await attempt({ maxBodySize: -1 });
  await attempt({ headerTimeout: -5 });
  await attempt({ port: 0, idleTimeout: -1 });
}
// case: http_binary
// expect: got 0 255 195|text 3 true|again 3
// expect: HTTP/1.1 200 OK|content-length: 3|content-type: false
// expect: body 3|0 255 195
// Bytes that aren't UTF-8 pass through serve untouched: req.bytes() gives them as sent, text()
// decodes them with U+FFFD and can follow, and a u8[] response sends them with their length and
// no content type.
async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const bytes = await req.bytes();
    const text = await req.text();
    const again = await req.bytes();
    console.log("got " + String(bytes[0]) + " " + String(bytes[1]) + " " + String(bytes[2]) + "|text " + String(text.length) + " " + String(text.endsWith("��")) + "|again " + String(again.length));
    return new Response(bytes);
  }));
  while (found.port.load() === 0) await sleep(1);
  const conn = await TcpStream.connect("127.0.0.1", found.port.load());
  let raw = new TextEncoder().encode("POST / HTTP/1.1\r\nHost: h\r\nConnection: close\r\nContent-Length: 3\r\n\r\n");
  raw.push(0);
  raw.push(255);
  raw.push(195);
  await conn.write(raw);
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  const head = new TextDecoder().decode(all).split("\r\n\r\n")[0];
  const lines = head.split("\r\n");
  let length = "";
  for (const line of lines) if (line.startsWith("content-length")) length = line;
  console.log(lines[0] + "|" + length + "|content-type: " + String(head.includes("content-type")));
  const n = all.length - head.length - 4;
  console.log("body " + String(n) + "|" + String(all[all.length - 3]) + " " + String(all[all.length - 2]) + " " + String(all[all.length - 1]));
}
// case: http_body_limit
// expect: at the limit|HTTP/1.1 200 OK|0123456789
// expect: over the limit|HTTP/1.1 413 Content Too Large|true
// expect: none allowed|HTTP/1.1 413 Content Too Large|true
// expect: empty body|HTTP/1.1 200 OK|
// maxBodySize refuses a Content-Length over it before reading the body, and serves one at it.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function listen(limit: i64): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", maxBodySize: limit, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    return new Response(body);
  }));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

async function main(): Promise<void> throws IoError | AbortError {
  const port = await listen(10);
  const at = await ask(port, "POST / HTTP/1.1\r\nHost: h\r\nConnection: close\r\nContent-Length: 10\r\n\r\n0123456789");
  console.log("at the limit|" + at.split("\r\n")[0] + "|" + at.split("\r\n\r\n")[1]);
  const over = await ask(port, "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 11\r\n\r\n");
  console.log("over the limit|" + over.split("\r\n")[0] + "|" + String(over.includes("connection: close")));
  const zero = await listen(0);
  const none = await ask(zero, "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 1\r\n\r\n");
  console.log("none allowed|" + none.split("\r\n")[0] + "|" + String(none.includes("connection: close")));
  const empty = await ask(zero, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("empty body|" + empty.split("\r\n")[0] + "|" + empty.split("\r\n\r\n")[1]);
}
// case: http_classes
// expect: text/html a=1, b=2 false none
// expect: false
// expect: content-type=text/html;
// expect: POST http://localhost:8080/users/7?full=1#top /users/7 hello false
// expect: GET /x false
// expect: 201 true text/plain;charset=UTF-8 true
// expect: hi
// expect: 404 false false 0
// expect: 200
// The Fetch API's Headers, Request and Response, from the std HTTP library.
async function main(): Promise<void> {
  let h = new Headers();
  h.set("Content-Type", "text/html");
  h.append("Set-Cookie", "a=1");
  h.append("set-cookie", "b=2");
  console.log(h.get("content-type"), h.get("SET-COOKIE"), h.has("x"), h.get("x") ?? "none");
  h.delete("Set-Cookie");
  console.log(h.has("set-cookie"));
  let names = "";
  h.forEach((value: string, name: string) => { names = names + name + "=" + value + ";"; });
  console.log(names);
  const req = new Request("http://localhost:8080/users/7?full=1#top", { method: "post", body: "hello" });
  const body = await req.text();
  console.log(req.method, req.url, req.path, body, req.signal.aborted);
  const plain = new Request("/x");
  console.log(plain.method, plain.path, plain.headers.has("a"));
  const res = new Response("hi", { status: 201 });
  console.log(res.status, res.ok, res.headers.get("content-type"), res.statusText === "");
  const text = await res.text();
  console.log(text);
  const empty = new Response(null, { status: 404 });
  console.log(empty.status, empty.ok, empty.headers.has("content-type"), empty.body === null ? 0 : 1);
  const bare = new Response();
  console.log(bare.status);
}
// case: http_host
// expect: path from host|HTTP/1.1 400 Bad Request
// expect: no host|HTTP/1.1 400 Bad Request
// expect: two hosts|HTTP/1.1 400 Bad Request
// expect: 1.0 without host|/public|http://127.0.0.1:PORT/public
// expect: plain host|/public|http://example.test:8080/public
// The Host header names the server only: it can't change the path, and HTTP/1.1 needs one.
async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => new Response(req.path + "|" + req.url)));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const tricked = await ask(port, "GET /public HTTP/1.1\r\nHost: a/admin#\r\nConnection: close\r\n\r\n");
  console.log("path from host|" + tricked.split("\r\n")[0]);
  const none = await ask(port, "GET /public HTTP/1.1\r\nConnection: close\r\n\r\n");
  console.log("no host|" + none.split("\r\n")[0]);
  const two = await ask(port, "GET /public HTTP/1.1\r\nHost: a\r\nHost: b\r\nConnection: close\r\n\r\n");
  console.log("two hosts|" + two.split("\r\n")[0]);
  const old = await ask(port, "GET /public HTTP/1.0\r\n\r\n");
  console.log("1.0 without host|" + old.split("\r\n\r\n")[1].replace(String(port), "PORT"));
  const plain = await ask(port, "GET /public HTTP/1.1\r\nHost: example.test:8080\r\nConnection: close\r\n\r\n");
  console.log("plain host|" + plain.split("\r\n\r\n")[1]);
}
// case: http_idle
// expect: fresh|closed with nothing sent
// expect: kept alive|HTTP/1.1 200 OK|closed with nothing sent
// expect: headers only|closed with nothing sent
// expect: no timeouts|still open
// A connection with no request in flight is closed after idleTimeout, or headerTimeout when
// that is sooner, with nothing sent; 0 turns both off.
async function listen(header: i64, idle: i64): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", headerTimeout: header, idleTimeout: idle, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response("hi")));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

// What the server sends before it closes, or "still open" when it hasn't closed within ms.
async function rest(conn: Ref<TcpStream>, ms: i64): Promise<string> throws IoError {
  let all: u8[] = [];
  try {
    while (true) {
      const got = await conn.read(4096, AbortSignal.timeout(ms));
      if (got.length === 0) break;
      for (const b of got) all.push(b);
    }
  } catch (e) {
    if (e instanceof IoError) throw e;
    return "still open";
  }
  return all.length === 0 ? "closed with nothing sent" : new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError | AbortError {
  const port = await listen(60000, 200);
  const fresh = await TcpStream.connect("127.0.0.1", port);
  const closed = await rest(fresh, 5000);
  console.log("fresh|" + closed);
  const kept = await TcpStream.connect("127.0.0.1", port);
  await kept.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n\r\n"));
  const got = await kept.read(4096);
  const after = await rest(kept, 5000);
  console.log("kept alive|" + new TextDecoder().decode(got).split("\r\n")[0] + "|" + after);
  const short = await listen(200, 0);
  const waiting = await TcpStream.connect("127.0.0.1", short);
  const unasked = await rest(waiting, 5000);
  console.log("headers only|" + unasked);
  const off = await listen(0, 0);
  const silent = await TcpStream.connect("127.0.0.1", off);
  const open = await rest(silent, 500);
  console.log("no timeouts|" + open);
}
// case: http_limits
// expect: big head|HTTP/1.1 431 Request Header Fields Too Large|true
// expect: big body|HTTP/1.1 413 Content Too Large|true
// expect: garbage|HTTP/1.1 400 Bad Request|true
// expect: http/2|HTTP/1.1 400 Bad Request|true
// expect: no colon|HTTP/1.1 400 Bad Request|true
// expect: space before colon|HTTP/1.1 400 Bad Request|true
// expect: bad length|HTTP/1.1 400 Bad Request|true
// expect: coding|HTTP/1.1 501 Not Implemented|true
// expect: still serving|HTTP/1.1 200 OK|false
// Requests the server won't serve get their status and a closed connection; others go on.
async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function check(port: i64, label: string, raw: string): Promise<void> throws IoError {
  const text = await ask(port, raw);
  console.log(label + "|" + text.split("\r\n")[0] + "|" + String(text.includes("connection: close")));
}

async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response("ok")));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  await check(port, "big head", "GET / HTTP/1.1\r\nHost: h\r\nX-Big: " + "a".repeat(16500) + "\r\n\r\n");
  await check(port, "big body", "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 134217729\r\n\r\n");
  await check(port, "garbage", "GARBAGE\r\n\r\n");
  await check(port, "http/2", "GET / HTTP/2.0\r\n\r\n");
  await check(port, "no colon", "GET / HTTP/1.1\r\nHost\r\n\r\n");
  await check(port, "space before colon", "GET / HTTP/1.1\r\nHost : x\r\n\r\n");
  await check(port, "bad length", "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 12x\r\n\r\n");
  await check(port, "coding", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: gzip, chunked\r\n\r\n");
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n\r\n"));
  const got = await conn.read(4096);
  const text = new TextDecoder().decode(got);
  console.log("still serving|" + text.split("\r\n")[0] + "|" + String(text.includes("connection: close")));
}
// case: http_names_without_http
// expect: 1 2 3
// expect: 0
// Names that only look like the HTTP library's, in a program with a sync main, leave it out.
class Server {
  serve(): i64 { return 1; }
}
type T = { Response: i64 };
function main() {
  const o = { serve: 2 };
  const t: T = { Response: 3 };
  console.log(new Server().serve(), o.serve, t.Response);
  const Headers = 0;
  console.log(Headers);
}
// case: http_own_fetch
// expect: mine /a
// expect: listening
// A program's own fetch beside serve is the one it calls, and the HTTP library stays.
function fetch(path: string): string { return "mine " + path; }
async function main(): Promise<void> {
  console.log(fetch("/a"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req) => new Response("hi")));
  while (found.port.load() === 0) await sleep(1);
  console.log("listening");
}
// case: http_own_fetch_const
// expect: mine 200
// A program's own fetch constant beside the HTTP library is the one it reads.
const fetch = "mine";
async function main(): Promise<void> {
  console.log(fetch, new Response("hi").status);
}
// case: http_own_fetch_const_alone
// expect: mine
// A program's own fetch constant, with no HTTP library, is the one it reads.
const fetch = "mine";
function main() {
  console.log(fetch);
}
// case: http_own_names
// expect: mine /a
// A program declaring its own Request doesn't get the std HTTP library, so nothing clashes.
class Request { path: string; constructor(path: string) { this.path = path; } }
function main() {
  const r = new Request("/a");
  console.log("mine", r.path);
}
// case: http_router
// expect: 200 user 7 posts
// expect: 201 made
// expect: 200 user 9 posts
// expect: 405 Method Not Allowed
// expect: 405 Method Not Allowed
// expect: 404 Not Found
// expect: 200 first
// expect: 200 any PUT
// expect: 200 deleted 3
// expect: 200 empty
// A Router picks the first route matching a request's method and path, reads its :params,
// runs GET routes for HEAD, gives 405 for a path routed only for other methods, and 404 for the rest.
async function show(app: Ref<Router>, method: string, url: string): Promise<void> {
  const res = await app.handle(new Request(url, { method: method }));
  const body = await res.text();
  console.log(res.status, body.trim());
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id/:what", async (req) => new Response("user " + req.param("id") + " " + req.param("what")));
  app.post("/users", async (req) => new Response("made", { status: 201 }));
  app.get("/twice", async (req) => new Response("first"));
  app.all("/any", async (req) => new Response("any " + req.method));
  app.delete("/items/:n", async (req) => new Response("deleted " + req.param("n")));
  app.get("/empty", async (req) => new Response(req.param("nope") === "" ? "empty" : "?"));
  await show(app, "GET", "http://h/users/7/posts");
  await show(app, "POST", "http://h/users");
  await show(app, "HEAD", "http://h/users/9/posts");
  await show(app, "GET", "http://h/users");
  await show(app, "POST", "http://h/users/7/posts");
  await show(app, "GET", "http://h/users//posts");
  await show(app, "GET", "http://h/twice");
  await show(app, "PUT", "http://h/any");
  await show(app, "DELETE", "http://h/items/3");
  await show(app, "GET", "http://h/empty");
}
// case: http_router_edges
// expect: no slash|ok
// expect: lowercase method|ok
// expect: head route|head
// expect: head falls back|get
// expect: first match for head|get x
// expect: repeated param|2
// expect: query and fragment|a
// expect: trailing slash|Not Found
// Router edges: paths without a leading '/', methods in any case, HEAD routes, repeated
// :params, queries and trailing slashes.
async function show(app: Ref<Router>, label: string, method: string, url: string): Promise<void> {
  const res = await app.handle(new Request(url, { method: method }));
  const body = await res.text();
  console.log(label + "|" + body.trim());
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("noslash", async (req) => new Response("ok"));
  app.route("post", "/lower", async (req) => new Response("ok"));
  app.route("HEAD", "/h", async (req) => new Response("head"));
  app.get("/h", async (req) => new Response("get"));
  app.get("/x", async (req) => new Response("get x"));
  app.all("/x", async (req) => new Response("all x"));
  app.get("/g", async (req) => new Response("get"));
  app.get("/a/:id/b/:id", async (req) => new Response(req.param("id")));
  app.get("/q/:x", async (req) => new Response(req.param("x")));
  app.get("/users", async (req) => new Response("users"));
  await show(app, "no slash", "GET", "http://h/noslash");
  await show(app, "lowercase method", "POST", "http://h/lower");
  await show(app, "head route", "HEAD", "http://h/h");
  await show(app, "head falls back", "HEAD", "http://h/g");
  await show(app, "first match for head", "HEAD", "http://h/x");
  await show(app, "repeated param", "GET", "http://h/a/1/b/2");
  await show(app, "query and fragment", "GET", "http://h/q/a?b=/c#d");
  await show(app, "trailing slash", "GET", "http://h/users/");
}
// case: http_router_serve
// expect: HTTP/1.1 200 OK|user 7
// expect: HTTP/1.1 201 Created|made alice
// expect: HTTP/1.1 404 Not Found|Not Found
// expect: served 50
// A Router handed to serve answers routed requests from raw clients and 404s the rest.
async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

function line(text: string): string {
  const parts = text.split("\r\n\r\n");
  return parts[0].split("\r\n")[0] + "|" + parts[1].trim();
}

async function many(port: i64, i: i64): Promise<i64> {
  try {
    const text = await ask(port, "GET /users/" + String(i) + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
    return text.endsWith("user " + String(i)) ? 1 : 0;
  } catch (e) {
    return 0;
  }
}

async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  app.post("/users", async (req) => {
    const name = await req.text();
    return new Response("made " + name, { status: 201 });
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const a = await ask(port, "GET /users/7 HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log(line(a));
  const b = await ask(port, "POST /users HTTP/1.1\r\nHost: h\r\nContent-Length: 5\r\nConnection: close\r\n\r\nalice");
  console.log(line(b));
  const c = await ask(port, "GET /nowhere HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log(line(c));
  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 50; i++) handles.push(spawn(many(port, i)));
  let served: i64 = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const ok = await h;
    served += ok;
  }
  console.log("served " + String(served));
}
// case: http_serve
// expect: HTTP/1.1 200 OK|GET /hello http://example.test/hello?x=1 
// expect: HTTP/1.1 200 OK|POST /echo http://h/echo hello|true|true|true
// expect: keep-alive|GET /one |GET /two |false
// expect: http/1.0 closes|true
// expect: head|true|true
// expect: served 50
// The std server answering raw HTTP/1.x from TcpStream clients.
async function readAll(conn: TcpStream): Promise<string> throws IoError {
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  const text = await readAll(conn);
  return text;
}

// One response off a connection that stays open: its head, then as many bytes as it says.
async function one(conn: Ref<TcpStream>, held: Mut<u8[]>): Promise<string> throws IoError {
  while (true) {
    const text = new TextDecoder().decode(held);
    const end = text.indexOf("\r\n\r\n");
    if (end >= 0) {
      const at = text.indexOf("content-length: ");
      const size = text.slice(at + 16, text.indexOf("\r\n", at));
      let n: i64 = 0;
      for (let i = 0; i < size.length; i++) n = n * 10 + (size.charCodeAt(i) as i64 - 48);
      if ((held.length as i64) >= end + 4 + n) {
        const whole = text.slice(0, end + 4 + n);
        let rest: u8[] = [];
        for (let i = (end + 4 + n) as usize; i < held.length; i++) rest.push(held[i]);
        held = rest;
        return whole;
      }
    }
    const got = await conn.read(4096);
    if (got.length === 0) return "closed early";
    for (const b of got) held.push(b);
  }
}

async function many(port: i64, i: i64): Promise<i64> {
  try {
    const text = await ask(port, "GET /n/" + String(i) + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
    return text.includes("\r\n\r\nGET /n/" + String(i) + " ") ? 1 : 0;
  } catch (e) {
    return 0;
  }
}

async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    return new Response(req.method + " " + req.path + " " + req.url + " " + body);
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();

  const a = await ask(port, "GET /hello?x=1 HTTP/1.1\r\nHost: example.test\r\nConnection: close\r\n\r\n");
  const lines = a.split("\r\n");
  console.log(lines[0] + "|" + lines[lines.length - 1]);

  const b = await ask(port, "POST /echo HTTP/1.1\r\nHost: h\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello");
  const blines = b.split("\r\n");
  console.log(blines[0] + "|" + blines[blines.length - 1] + "|" + String(b.includes("content-length: 30\r\n")) + "|" + String(b.includes("content-type: text/plain;charset=UTF-8")) + "|" + String(b.includes("date: ")));

  // Two requests on one connection, sent together, answered in turn.
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET /one HTTP/1.1\r\nHost: h\r\n\r\nGET /two HTTP/1.1\r\nHost: h\r\n\r\n"));
  let held: u8[] = [];
  const first = await one(conn, held);
  const second = await one(conn, held);
  const r1 = first.split("\r\n");
  const r2 = second.split("\r\n");
  console.log("keep-alive|" + r1[r1.length - 1].slice(0, 9) + "|" + r2[r2.length - 1].slice(0, 9) + "|" + String(second.includes("connection: close")));

  const old = await ask(port, "GET /old HTTP/1.0\r\n\r\n");
  console.log("http/1.0 closes|" + String(old.includes("connection: close")));

  const head = await ask(port, "HEAD /h HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("head|" + String(head.endsWith("\r\n\r\n")) + "|" + String(!head.includes("content-length: 0\r\n")));

  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 50; i++) handles.push(spawn(many(port, i)));
  let served: i64 = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const ok = await h;
    served += ok;
  }
  console.log("served " + String(served));
}
// case: http_shutdown
// expect: handler saw the client leave
// expect: slow response|HTTP/1.1 200 OK|slow done
// expect: idle connection closed
// expect: serve returned
// A request's signal aborts when its client goes away; aborting the server's signal stops it
// once the request in flight is answered, closing idle connections.
async function readAll(conn: Ref<TcpStream>): Promise<string> throws IoError {
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function slow(port: i64): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET /slow HTTP/1.1\r\nHost: h\r\n\r\n"));
  const text = await readAll(conn);
  return text;
}

async function main(): Promise<void> throws IoError {
  const state = shared({ port: new Atomic(0), left: new Atomic(0), busy: new Atomic(0) });
  const seen = state.clone();
  const watched = state.clone();
  const ctl = new AbortController();
  const server = spawn(serve({ port: 0, hostname: "127.0.0.1", signal: ctl.signal, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/wait") {
      while (!req.signal.aborted) await sleep(5);
      watched.left.store(1);
      return new Response("gone");
    }
    if (req.path === "/first") return new Response("first");
    watched.busy.store(1);
    await sleep(100);
    return new Response("slow done");
  }));
  while (state.port.load() === 0) await sleep(1);
  const port = state.port.load();

  {
    const conn = await TcpStream.connect("127.0.0.1", port);
    await conn.write(new TextEncoder().encode("GET /wait HTTP/1.1\r\nHost: h\r\n\r\n"));
    await sleep(20);
  }
  while (state.left.load() === 0) await sleep(5);
  console.log("handler saw the client leave");

  // An idle keep-alive connection, and a request still being handled when the server stops.
  const idle = await TcpStream.connect("127.0.0.1", port);
  await idle.write(new TextEncoder().encode("GET /first HTTP/1.1\r\nHost: h\r\n\r\n"));
  const first = await idle.read(4096);
  const answer = spawn(slow(port));
  while (state.busy.load() === 0) await sleep(1);
  ctl.abort();
  const text = await answer;
  const lines = text.split("\r\n");
  console.log("slow response|" + lines[0] + "|" + lines[lines.length - 1]);
  const rest = await readAll(idle);
  if (rest.length === 0) console.log("idle connection closed");
  const running = await server;
  await running.finished;
  console.log("serve returned");
}
// case: http_stop_partial
// expect: serve returned
// expect: client closed
// A client part way through a request doesn't keep a stopping server waiting.
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const ctl = new AbortController();
  const server = spawn(serve({ port: 0, hostname: "127.0.0.1", signal: ctl.signal, onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => new Response("hi")));
  while (found.port.load() === 0) await sleep(1);
  const conn = await TcpStream.connect("127.0.0.1", found.port.load());
  // A whole request first, answered, so the connection is surely being served.
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n\r\n"));
  const answer = await conn.read(4096);
  await conn.write(new TextEncoder().encode("POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 100\r\n\r\nabc"));
  await sleep(20);
  ctl.abort();
  const running = await server;
  await running.finished;
  console.log("serve returned");
  const got = await conn.read(64);
  if (got.length === 0) console.log("client closed");
}
// case: http_sync_main
// expect: text/plain;charset=UTF-8 x
// Request, Response and Headers work in a program whose main isn't async.
function main() {
  let h = new Headers();
  h.set("x", "x");
  const res = new Response("hi", { headers: h });
  console.log(res.headers.get("content-type") ?? "", res.headers.get("x") ?? "");
}
// case: http_timeouts
// expect: slow head|HTTP/1.1 408 Request Timeout|true
// expect: slow body|HTTP/1.1 408 Request Timeout|true
// expect: steady body|HTTP/1.1 200 OK|abcdefgh
// A request that stalls once begun gets a 408 and a closed connection: its head past
// headerTimeout, or its body past idleTimeout between reads, while a body that keeps
// arriving is served however long it takes in all.
async function listen(header: i64, idle: i64): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", headerTimeout: header, idleTimeout: idle, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    return new Response(body);
  }));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

// Writes each part with a pause after it, then reads until the server closes.
async function trickle(port: i64, parts: string[], pause: i64): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  for (const part of parts) {
    await conn.write(new TextEncoder().encode(part));
    await sleep(pause);
  }
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError | AbortError {
  const head = await listen(300, 0);
  const slowHead = await trickle(head, ["GET / HTTP/1.1\r\nHost: h\r\n"], 0);
  console.log("slow head|" + slowHead.split("\r\n")[0] + "|" + String(slowHead.includes("connection: close")));
  const body = await listen(0, 400);
  const slowBody = await trickle(body, ["POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 10\r\n\r\nabc"], 0);
  console.log("slow body|" + slowBody.split("\r\n")[0] + "|" + String(slowBody.includes("connection: close")));
  const steady = await trickle(body, ["POST / HTTP/1.1\r\nHost: h\r\nConnection: close\r\nContent-Length: 8\r\n\r\n", "ab", "cd", "ef", "gh"], 150);
  console.log("steady body|" + steady.split("\r\n")[0] + "|" + steady.split("\r\n\r\n")[1]);
}
// case: http_unix
// expect: listening on the path, port 0
// expect: hello|HTTP/1.1 200 OK|GET http://h/hello
// expect: no host|HTTP/1.1 400 Bad Request
// expect: http/1.0 no host|HTTP/1.1 200 OK|GET http://localhost/old
// expect: big body|HTTP/1.1 413 Content Too Large
// expect: idle|closed with nothing sent
// expect: serve returned, file gone true
// serve on a socket path answers as on a port, with its limits and timeouts, and removes the
// socket file when it stops.
import { mkdtempSync, rmSync, existsSync } from "node:fs";

async function readAll(conn: Ref<UnixStream>): Promise<string> throws IoError {
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return all.length === 0 ? "closed with nothing sent" : new TextDecoder().decode(all);
}

async function ask(path: string, raw: string): Promise<string> throws IoError {
  const conn = await UnixStream.connect(path);
  await conn.write(new TextEncoder().encode(raw));
  const text = await readAll(conn);
  return text;
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-unix-");
  const path = dir + "/http.sock";
  const state = shared({ ready: new Atomic(0) });
  const seen = state.clone();
  const expected = path.clone();
  const ctl = new AbortController();
  const server = spawn(serve({ unix: path, signal: ctl.signal, maxBodySize: 10, idleTimeout: 200, onListen: (info: ServeInfo) => {
    if (info.hostname === expected && info.port === 0) seen.ready.store(1);
    else seen.ready.store(2);
  } }, async (req: Request) => new Response(req.method + " " + req.url)));
  while (state.ready.load() === 0) await sleep(1);
  if (state.ready.load() === 1) console.log("listening on the path, port 0");
  const hello = await ask(path, "GET /hello HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  const lines = hello.split("\r\n");
  console.log("hello|" + lines[0] + "|" + lines[lines.length - 1]);
  const bare = await ask(path, "GET / HTTP/1.1\r\n\r\n");
  console.log("no host|" + bare.split("\r\n")[0]);
  const old = await ask(path, "GET /old HTTP/1.0\r\n\r\n");
  const oldLines = old.split("\r\n");
  console.log("http/1.0 no host|" + oldLines[0] + "|" + oldLines[oldLines.length - 1]);
  const big = await ask(path, "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 11\r\n\r\nhello world");
  console.log("big body|" + big.split("\r\n")[0]);
  const idle = await UnixStream.connect(path);
  const quiet = await readAll(idle);
  console.log("idle|" + quiet);
  ctl.abort();
  const running = await server;
  await running.finished;
  console.log("serve returned, file gone", !existsSync(path));
  rmSync(dir, { recursive: true });
}
// case: http_unix_options
// expect: serve takes either a 'unix' socket path or a 'port' and 'hostname', not both
// expect: serve takes either a 'unix' socket path or a 'port' and 'hostname', not both
// expect: in use: EADDRINUSE true
// unix with a port or hostname is refused before anything is bound, and a path already taken
// is the system's error, its file left alone.
import { mkdtempSync, rmSync, existsSync, writeFileSync } from "node:fs";

async function attempt(options: ServeOptions): Promise<void> {
  try {
    await serve(options, async (req: Request) => new Response("hi"));
    console.log("served");
  } catch (e) {
    if (e.code === "") console.log(e.message);
    else console.log("in use: " + e.code, existsSync(e.path ?? ""));
  }
}

async function main(): Promise<void> throws IoError {
  await attempt({ unix: "/tmp/fish-never.sock", port: 0 });
  await attempt({ unix: "/tmp/fish-never.sock", hostname: "127.0.0.1" });
  const dir = mkdtempSync("/tmp/fish-unix-");
  writeFileSync(dir + "/taken", "x");
  await attempt({ unix: dir + "/taken" });
  rmSync(dir, { recursive: true });
}
// case: http_user_builtins
// expect: 3 4
// expect: 200
// A program's own spawn and sleep don't change what the std HTTP library calls.
function spawn(n: i64): i64 { return n + 1; }
function sleep(n: i64): i64 { return n + 2; }
async function main(): Promise<void> {
  console.log(spawn(2), sleep(2));
  const res = new Response("hi");
  console.log(res.status);
}
// case: http_wire
// expect: injected header|HTTP/1.1 500 Internal Server Error|false
// expect: injected status text|HTTP/1.1 500 Internal Server Error|false
// expect: bad status|HTTP/1.1 500 Internal Server Error|false
// expect: 204|HTTP/1.1 204 No Content|false|true
// expect: own framing|HTTP/1.1 200 OK|false
// expect: bare LF|HTTP/1.1 400 Bad Request
// expect: bare CR|HTTP/1.1 400 Bad Request
// expect: connection list|true
// expect: 1.0 keep-alive|true|true
// expect: continue|HTTP/1.1 100 Continue|true
// The server's rules for what goes on the wire: responses it won't send as they stand, line
// breaks in requests, Connection lists, HTTP/1.0 keep-alive and 100-continue.
async function readAll(conn: Ref<TcpStream>): Promise<string> throws IoError {
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  const text = await readAll(conn);
  return text;
}

async function get(port: i64, path: string): Promise<string> throws IoError {
  const text = await ask(port, "GET " + path + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  return text;
}

async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => {
    let headers = new Headers();
    if (req.path === "/header") headers.set("x-evil", "a\r\nset-cookie: pwned=1");
    if (req.path === "/te") headers.set("transfer-encoding", "chunked");
    if (req.path === "/status-text") return new Response("x", { statusText: "OK\r\nx-status: injected" });
    if (req.path === "/bad-status") return new Response("x", { status: 7 });
    if (req.path === "/204") return new Response("body!", { status: 204 });
    const body = await req.text();
    return new Response(req.method + " " + req.path + " " + body, { headers: headers });
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();

  const header = await get(port, "/header");
  console.log("injected header|" + header.split("\r\n")[0] + "|" + String(header.includes("pwned")));
  const statusText = await get(port, "/status-text");
  console.log("injected status text|" + statusText.split("\r\n")[0] + "|" + String(statusText.includes("injected")));
  const bad = await get(port, "/bad-status");
  console.log("bad status|" + bad.split("\r\n")[0] + "|" + String(bad.includes("HTTP/1.1 7 ")));
  const empty = await get(port, "/204");
  console.log("204|" + empty.split("\r\n")[0] + "|" + String(empty.includes("body!")) + "|" + String(empty.endsWith("\r\n\r\n")));
  const te = await get(port, "/te");
  console.log("own framing|" + te.split("\r\n")[0] + "|" + String(te.includes("transfer-encoding")));

  const lf = await ask(port, "POST / HTTP/1.1\r\nHost: h\r\nX: a\nContent-Length: 5\r\n\r\nhello");
  console.log("bare LF|" + lf.split("\r\n")[0]);
  const cr = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nX: a\rb\r\n\r\n");
  console.log("bare CR|" + cr.split("\r\n")[0]);

  const listed = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close, TE\r\n\r\n");
  console.log("connection list|" + String(listed.includes("connection: close")));

  // A 1.0 client asking to keep the connection is told it is kept, and can send another request.
  const old = await TcpStream.connect("127.0.0.1", port);
  await old.write(new TextEncoder().encode("GET /one HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"));
  const firstBytes = await old.read(4096);
  const first = new TextDecoder().decode(firstBytes);
  await old.write(new TextEncoder().encode("GET /two HTTP/1.0\r\n\r\n"));
  const second = await readAll(old);
  console.log("1.0 keep-alive|" + String(first.includes("connection: keep-alive")) + "|" + String(second.includes("\r\n\r\nGET /two ")));

  const slow = await TcpStream.connect("127.0.0.1", port);
  await slow.write(new TextEncoder().encode("POST /c HTTP/1.1\r\nHost: h\r\nExpect: 100-Continue\r\nContent-Length: 2\r\nConnection: close\r\n\r\n"));
  const interimBytes = await slow.read(4096);
  const interim = new TextDecoder().decode(interimBytes);
  await slow.write(new TextEncoder().encode("hi"));
  const rest = await readAll(slow);
  console.log("continue|" + interim.split("\r\n")[0] + "|" + String(rest.endsWith("POST /c hi")));
}
// case: http_stream
// expect: head|HTTP/1.1 200 OK|true|false
// expect: piece 0 arrived|made 1
// expect: piece 1 arrived|made 2
// expect: piece 2 arrived|made 3
// expect: chunked|7\r\npiece 0\r\n7\r\npiece 1\r\n7\r\npiece 2\r\n0\r\n\r\n
// expect: 1.0|false|true|piece 0piece 1piece 2
// expect: HEAD|true|0
// expect: disconnect stopped the stream|true
// expect: text|piece 0piece 1piece 2
// A body made by an async generator goes out a piece at a time, as each is made: chunked to an
// HTTP/1.1 client, closed-delimited to a 1.0 one, not at all for HEAD, and no further once the
// client leaves.
async function* pieces(state: shared<{ made: Atomic<i64>; read: Atomic<i64> }>): AsyncGenerator<string> {
  for (let i = 0; i < 3; i++) {
    // The next piece waits until the client has read the last, so each is seen before the next is made.
    while (state.read.load() < i) await sleep(1);
    await sleep(10);
    state.made.add(1);
    yield "piece " + i;
  }
}

async function* endless(count: shared<{ n: Atomic<i64> }>): AsyncGenerator<string> {
  const held = "tick" + 1;
  while (true) {
    count.n.add(1);
    await sleep(5);
    yield held;
  }
}

async function readAll(conn: Ref<TcpStream>): Promise<string> throws IoError {
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

// What the connection has sent once its text so far includes want.
async function readTo(conn: Ref<TcpStream>, sofar: string, want: string): Promise<string> throws IoError {
  let text = sofar;
  while (!text.includes(want)) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    text = text + new TextDecoder().decode(got);
  }
  return text;
}

async function ask(port: i64, raw: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  const text = await readAll(conn);
  return text;
}

async function main(): Promise<void> throws IoError {
  const state = shared({ made: new Atomic(0), read: new Atomic(0) });
  const count = shared({ n: new Atomic(0) });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const made = state.clone();
  const ticks = count.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => {
    let headers = new Headers();
    headers.set("content-length", "999");
    if (req.path === "/endless") return new Response(endless(ticks.clone()));
    return new Response(pieces(made.clone()), { headers: headers });
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();

  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  let text = await readTo(conn, "", "\r\n\r\n");
  const head = text.slice(0, text.indexOf("\r\n\r\n"));
  console.log("head|" + head.split("\r\n")[0] + "|" + String(head.includes("transfer-encoding: chunked")) + "|" + String(head.includes("content-length: 999")));
  for (let i = 0; i < 3; i++) {
    text = await readTo(conn, text, "piece " + i + "\r\n");
    console.log("piece " + i + " arrived|made " + state.made.load());
    state.read.store(i + 1);
  }
  const rest = await readAll(conn);
  text = text + rest;
  console.log("chunked|" + text.slice(text.indexOf("\r\n\r\n") + 4).replaceAll("\r\n", "\\r\\n"));

  state.read.store(99);
  const old = await ask(port, "GET / HTTP/1.0\r\n\r\n");
  const oldHead = old.slice(0, old.indexOf("\r\n\r\n"));
  console.log("1.0|" + String(oldHead.includes("transfer-encoding")) + "|" + String(oldHead.includes("connection: close")) + "|" + old.slice(old.indexOf("\r\n\r\n") + 4));

  const before = state.made.load();
  const headOnly = await ask(port, "HEAD / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("HEAD|" + String(headOnly.endsWith("\r\n\r\n")) + "|" + (state.made.load() - before));

  {
    const gone = await TcpStream.connect("127.0.0.1", port);
    await gone.write(new TextEncoder().encode("GET /endless HTTP/1.1\r\nHost: h\r\n\r\n"));
    const first = await readTo(gone, "", "tick1");
  }
  // Once the client has left, the generator is dropped where it paused and makes no more.
  let last = -1;
  while (last !== count.n.load()) {
    last = count.n.load();
    await sleep(100);
  }
  console.log("disconnect stopped the stream|" + String(last < 100));

  let res = new Response(pieces(state.clone()));
  const whole = await res.text();
  console.log("text|" + whole);
}
// case: http_sse
// expect: headers|HTTP/1.1 200 OK|text/event-stream|no-cache|true
// expect: own headers|text/event-stream; charset=utf-8|max-age=5
// expect: events|data: hello\n\ndata: two\ndata: lines\n\nevent: tick\nid: 7\nretry: 1500\ndata: x\n\n
// expect: middleware|true|true|data: hello
// expect: handled|data: hello
// expect: stopped|true|false
// expect: serve returned
// Server-sent events framed as EventSource reads them, through middleware, and an endless
// stream cut, with no last chunk, when the server stops.
async function* events(): AsyncGenerator<string | ServerSentEvent> {
  yield "hello";
  await sleep(5);
  yield "two\nlines";
  yield { data: "x", event: "tick", id: "7", retry: 1500 };
}

async function* forever(): AsyncGenerator<string | ServerSentEvent> {
  while (true) {
    await sleep(10);
    yield "beat";
  }
}

async function readAll(conn: Ref<TcpStream>): Promise<string> throws IoError {
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function get(port: i64, path: string): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET " + path + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  const text = await readAll(conn);
  return text;
}

// A chunked body's data, its chunk sizes taken out.
function unchunked(body: string): string {
  let out = "";
  let rest = body;
  while (true) {
    const end = rest.indexOf("\r\n");
    const size = parseInt(rest.slice(0, end), 16) ?? 0;
    if (size === 0) return out;
    out = out + rest.slice(end + 2, end + 2 + size);
    rest = rest.slice(end + 4 + size);
  }
}

function bodyOf(text: string): string {
  return text.slice(text.indexOf("\r\n\r\n") + 4);
}

async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const ctl = new AbortController();
  let app = new Router();
  app.use(async (req, next) => {
    let res = await next(req);
    res.headers.set("x-middleware", "yes");
    return res;
  });
  app.get("/events", async (req) => Response.sse(events()));
  app.get("/own", async (req) => {
    let headers = new Headers();
    headers.set("content-type", "text/event-stream; charset=utf-8");
    headers.set("cache-control", "max-age=5");
    return Response.sse(events(), { headers: headers });
  });
  app.get("/forever", async (req) => Response.sse(forever()));
  const handled = await app.handle(new Request("http://h/events"));
  const text = await handled.text();
  const server = spawn(serve({ port: 0, hostname: "127.0.0.1", signal: ctl.signal, onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();

  const got = await get(port, "/events");
  const head = got.slice(0, got.indexOf("\r\n\r\n"));
  console.log("headers|" + head.split("\r\n")[0] + "|" + String(head.includes("content-type: text/event-stream\r\n") ? "text/event-stream" : "?") + "|" + String(head.includes("cache-control: no-cache") ? "no-cache" : "?") + "|" + String(head.includes("transfer-encoding: chunked")));
  const own = await get(port, "/own");
  console.log("own headers|" + String(own.includes("content-type: text/event-stream; charset=utf-8") ? "text/event-stream; charset=utf-8" : "?") + "|" + String(own.includes("cache-control: max-age=5") ? "max-age=5" : "?"));
  console.log("events|" + unchunked(bodyOf(got)).replaceAll("\n", "\\n"));
  console.log("middleware|" + String(head.includes("x-middleware: yes")) + "|" + String(head.includes("transfer-encoding: chunked")) + "|" + unchunked(bodyOf(got)).split("\n")[0]);
  console.log("handled|" + text.split("\n")[0]);

  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET /forever HTTP/1.1\r\nHost: h\r\n\r\n"));
  // Once the stream is surely running, the server stops.
  let first = "";
  while (!first.includes("data: beat")) {
    const got = await conn.read(4096);
    first = first + new TextDecoder().decode(got);
  }
  ctl.abort();
  const rest = await readAll(conn);
  const all = first + rest;
  console.log("stopped|" + String(all.includes("data: beat")) + "|" + String(all.endsWith("\r\n0\r\n\r\n")));
  const running = await server;
  await running.finished;
  console.log("serve returned");
}
// case: http_response_clone
// expect: 201 [ 104, 105 ] 201
// expect: Response {
// expect:   status: 201,
// expect:   statusText: '',
// expect:   headers: Headers {
// expect:     names: [ 'content-type' ],
// expect:     __values: [ 'text/plain;charset=UTF-8' ]
// expect:   },
// expect:   url: '',
// expect:   redirected: false,
// expect:   type: 'default',
// expect:   cookies: CookieMap {}
// expect: }
// expect: true
// A response clones and prints with its body left out, as a stream or as bytes.
import { inspect } from "node:util";
async function* one(): AsyncGenerator<string> { yield "x"; }

async function main() {
  const res = new Response("hi", { status: 201 });
  const copy = res.clone();
  const copied = await copy.bytes();
  console.log(copy.status, copied, res.status);
  console.log(copy);
  const streamed = new Response(one(), { status: 201 });
  console.log(inspect(streamed) === inspect(new Response("", { status: 201 })));
}
// case: http_response_clone_streamed
// expect: streamed streamed
// expect: text/plain;charset=UTF-8
// expect: [ 1, 2 ] [ 1, 2 ]
// A streamed body, of text pieces or bytes, is teed, so the response and its clone each read all of it.
async function* pieces(): AsyncGenerator<string> {
  yield "str";
  yield "eamed";
}
async function* chunks(): AsyncGenerator<u8[]> {
  const a: u8[] = [1];
  yield a;
  const b: u8[] = [2];
  yield b;
}

async function main() {
  const res = new Response(pieces());
  const copy = res.clone();
  const copied = await copy.text();
  const kept = await res.text();
  console.log(copied, kept);
  console.log(copy.headers.get("content-type"));
  const raw = new Response(ReadableStream.from(chunks()));
  const rawCopy = raw.clone();
  const x = await rawCopy.bytes();
  const y = await raw.bytes();
  console.log(x, y);
}
// case: http_body_used
// expect: false false default
// expect: true false
// expect: none false
// expect: got body false
// expect: pulled true
// expect: streamed false true
// expect: request false true
// expect: request stream false true
// expect: error 0
// A body is used once read, through text() or bytes() or a chunk pulled from body, and a
// response or request with no body never is; a clone starts unread. A response the program builds
// is of type "default", Response.error()'s "error".
async function* one(): AsyncGenerator<string> { yield "x"; }
async function* bytes(): AsyncGenerator<u8[]> { yield [120]; }

async function main() {
  const res = new Response("hi");
  const copy = res.clone();
  console.log(res.bodyUsed, copy.bodyUsed, res.type);
  await res.text();
  console.log(res.bodyUsed, copy.bodyUsed);
  const empty = new Response(null);
  await empty.text();
  console.log("none", empty.bodyUsed);
  const body = copy.body;
  console.log("got body", copy.bodyUsed);
  if (body !== null) for await (const chunk of body) console.log("pulled", copy.bodyUsed);
  const streamed = new Response(one());
  const before = streamed.bodyUsed;
  await streamed.bytes();
  console.log("streamed", before, streamed.bodyUsed);
  const req = new Request("http://example.test/", { method: "POST", body: "q" });
  const unread = req.bodyUsed;
  await req.text();
  console.log("request", unread, req.bodyUsed);
  const sent = new Request("http://example.test/", { method: "POST", body: ReadableStream.from(bytes()) });
  const was = sent.bodyUsed;
  await sent.bytes();
  console.log("request stream", was, sent.bodyUsed);
  const failed = Response.error();
  console.log(failed.type, failed.status);
}
// case: http_sse_lines
// expect: data: a|data: b||data: c|data: d|data: e||event: xdata: injected|id: 12|data: z||
// Event data ends a line at CR LF, CR and LF, as EventSource does, and a line break can't
// smuggle a field in through an event's type or ID.
async function* ev(): AsyncGenerator<string | ServerSentEvent> {
  yield "a\rb";
  yield "c\r\nd\ne";
  yield { data: "z", event: "x\ndata: injected", id: "1\r2" };
}

async function main() {
  const res = Response.sse(ev());
  const text = await res.text();
  console.log(text.replaceAll("\n", "|"));
}
// case: http_stream_pipelined_disconnect
// expect: started
// expect: the stream was dropped
// A client that pipelines its next request during a stream, then leaves, still ends the stream.
async function* idle(gate: shared<{ sem: Semaphore }>): AsyncGenerator<string> {
  const held = await gate.sem.acquire();
  yield "start";
  await sleep(100000000);
}

async function freed(gate: shared<{ sem: Semaphore }>): Promise<string> {
  const p = await gate.sem.acquire();
  return "the stream was dropped";
}

async function held(): Promise<string> {
  await sleep(5000);
  return "the stream still holds its permit";
}

async function main(): Promise<void> throws IoError {
  const gate = shared({ sem: new Semaphore(1) });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const inner = gate.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/wait") return new Response(idle(inner.clone()));
    return new Response("next");
  }));
  while (found.port.load() === 0) await sleep(1);
  {
    const conn = await TcpStream.connect("127.0.0.1", found.port.load());
    await conn.write(new TextEncoder().encode("GET /wait HTTP/1.1\r\nHost: h\r\n\r\n"));
    let text = "";
    while (!text.includes("start")) {
      const got = await conn.read(4096);
      text = text + new TextDecoder().decode(got);
    }
    console.log("started");
    await conn.write(new TextEncoder().encode("GET /next HTTP/1.1\r\nHost: h\r\n\r\n"));
    await sleep(20);
  }
  const said = await Promise.race([freed(gate.clone()), held()]);
  console.log(said);
}
// case: http_stream_idle_disconnect
// expect: started
// expect: the stream was dropped
// A client leaving ends a stream whose generator is paused and would never write again, so its
// connection is freed at once.
async function* idle(gate: shared<{ sem: Semaphore }>): AsyncGenerator<string> {
  const held = await gate.sem.acquire();
  yield "start";
  await sleep(100000000);
}

async function freed(gate: shared<{ sem: Semaphore }>): Promise<string> {
  const p = await gate.sem.acquire();
  return "the stream was dropped";
}

async function held(): Promise<string> {
  await sleep(5000);
  return "the stream still holds its permit";
}

async function main(): Promise<void> throws IoError {
  const gate = shared({ sem: new Semaphore(1) });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const inner = gate.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => new Response(idle(inner.clone()))));
  while (found.port.load() === 0) await sleep(1);
  {
    const conn = await TcpStream.connect("127.0.0.1", found.port.load());
    await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n\r\n"));
    let text = "";
    while (!text.includes("start")) {
      const got = await conn.read(4096);
      text = text + new TextDecoder().decode(got);
    }
    console.log("started");
  }
  const said = await Promise.race([freed(gate.clone()), held()]);
  console.log(said);
}
// case: http_stream_pipeline_flood
// expect: started
// expect: the stream was dropped
// A client that pipelines more than one request may take during a stream is treated as gone,
// so the stream ends and its connection is freed even though no end of stream is seen.
async function* idle(gate: shared<{ sem: Semaphore }>): AsyncGenerator<string> {
  const held = await gate.sem.acquire();
  yield "start";
  await sleep(100000000);
}

async function freed(gate: shared<{ sem: Semaphore }>): Promise<string> {
  const p = await gate.sem.acquire();
  return "the stream was dropped";
}

async function held(): Promise<string> {
  await sleep(5000);
  return "the stream still holds its permit";
}

async function main(): Promise<void> throws IoError {
  const gate = shared({ sem: new Semaphore(1) });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const inner = gate.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, async (req: Request) => new Response(idle(inner.clone()))));
  while (found.port.load() === 0) await sleep(1);
  {
    const conn = await TcpStream.connect("127.0.0.1", found.port.load());
    await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n\r\n"));
    let text = "";
    while (!text.includes("start")) {
      const got = await conn.read(4096);
      text = text + new TextDecoder().decode(got);
    }
    console.log("started");
    // Just past the 16 KiB and 1 MiB a request may take, so the rest fits in the socket's buffers.
    const flood = "GET /x HTTP/1.1\r\nHost: h\r\n\r\n".repeat(39000);
    try {
      await conn.write(new TextEncoder().encode(flood));
    } catch (e) {}
    // Checked while conn is still open, so only the flood, not a disconnect, can free the stream.
    const said = await Promise.race([freed(gate.clone()), held()]);
    console.log(said);
  }
}
// case: http_response_clone_read
// panic: this Response's streamed body was already read, so it can't be cloned; make each copy from the text it gave
async function* one(): AsyncGenerator<string> { yield "x"; }

async function main() {
  const res = new Response(one());
  const text = await res.text();
  const copy = res.clone();
}
// case: http_response_redirect
// expect: 302 /login - []
// expect: 301 https://example.com/new - []
// expect: 303 /done - []
// expect: 307 /again - []
// expect: 308 /moved - []
// expect: false
// A redirect has the status asked for, 302 when none is, the Location as given, and no body.
async function main(): Promise<void> {
  let all = [Response.redirect("/login"), Response.redirect("https://example.com/new", 301)];
  for (const s of [303, 307, 308]) all.push(Response.redirect(s === 303 ? "/done" : s === 307 ? "/again" : "/moved", s));
  for (const res of all) {
    const body = await res.text();
    console.log(res.status, res.headers.get("location") ?? "-", res.headers.get("content-type") ?? "-", "[" + body + "]");
  }
  console.log(Response.redirect("/x").ok);
}
// case: http_response_redirect_status
// panic: Response.redirect's status must be 301, 302, 303, 307 or 308
function main() {
  const res = Response.redirect("/x", 200);
}
// case: http_response_error
// expect: 0 false []
// expect: 500
// Response.error() is a network error: status 0, not ok and no body; serve answers it with a 500.
async function main(): Promise<void> throws IoError | AbortError {
  const err = Response.error();
  const body = await err.text();
  console.log(err.status, err.ok, "[" + body + "]");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (_req: Request) => Response.error()));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/");
  console.log(res.status);
}
// case: http_request_clone
// expect: POST http://h/a /moved 7 [hi] [hi]
// expect: copy GET /a original kept
// expect: streamed [streamed!] [streamed!] [streamed!]
// A clone keeps the method, a rewritten path, the :params and the headers, and changing one copy
// leaves the other; a streamed body read to its end by one copy is there in full for the others.
async function* parts(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("stream");
  yield new TextEncoder().encode("ed!");
}

async function main(): Promise<void> {
  let headers = new Headers();
  headers.set("x-n", "7");
  let req = new Request("http://h/a", { method: "POST", headers: headers, body: "hi" });
  req.path = "/moved";
  const copy = req.clone();
  const copied = await copy.text();
  const kept = await req.text();
  console.log(copy.method, copy.url, copy.path, copy.headers.get("x-n") ?? "-", "[" + copied + "]", "[" + kept + "]");
  let changed = req.clone();
  changed.method = "GET";
  changed.path = "/a";
  console.log("copy", changed.method, changed.path, req.method === "POST" && req.path === "/moved" ? "original kept" : "original changed");
  const streamed = new Request("http://h/", { method: "POST", body: ReadableStream.from(parts()) });
  const one = streamed.clone();
  const two = one.clone();
  const first = await one.text();
  const second = await streamed.text();
  const third = await two.text();
  console.log("streamed", "[" + first + "]", "[" + second + "]", "[" + third + "]");
}
// case: http_remote_addr
// expect: plain 127.0.0.1
// expect: header ignored 127.0.0.1
// expect: made in the program [] kept [10.1.1.1]
// expect: past the proxies 9.9.9.9
// expect: rightmost untrusted 1.2.3.4
// expect: all trusted 10.0.0.5
// expect: no header 127.0.0.1
// expect: garbage hop junk
// expect: serve's trustProxy has 'proxy', which isn't an IP address or a CIDR range like '10.0.0.0/8' or 'fd00::/8'
// expect: serve's trustProxy has '10.0.0.0/33', which isn't an IP address or a CIDR range like '10.0.0.0/8' or 'fd00::/8'
// req.remoteAddr is the peer's address, or with trustProxy the X-Forwarded-For hop past the
// trusted proxies, read right to left; without trustProxy the header is never read.
async function ask(label: string, port: i64, forwarded: string): Promise<void> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  const header = forwarded.length > 0 ? "X-Forwarded-For: " + forwarded + "\r\n" : "";
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n" + header + "Connection: close\r\n\r\n"));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  console.log(label, new TextDecoder().decode(all).split("\r\n\r\n")[1]);
}

async function listen(trust: string[] | null): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let options: ServeOptions = { port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } };
  if (trust !== null) options.trustProxy = trust;
  spawn(serve(options, async (req: Request) => new Response(req.remoteAddr)));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

async function refused(trust: string[]): Promise<void> {
  try {
    await serve({ port: 0, trustProxy: trust }, async (req: Request) => new Response("hi"));
    console.log("served");
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws IoError {
  const plain = await listen(null);
  await ask("plain", plain, "");
  await ask("header ignored", plain, "6.6.6.6");
  let made = new Request("http://h/");
  made.remoteAddr = "10.1.1.1";
  console.log("made in the program [" + new Request("http://h/").remoteAddr + "] kept [" + made.clone().remoteAddr + "]");
  const behind = await listen(["127.0.0.1", "10.0.0.0/8"]);
  await ask("past the proxies", behind, "9.9.9.9");
  await ask("rightmost untrusted", behind, "6.6.6.6, 1.2.3.4, 10.0.0.2");
  await ask("all trusted", behind, "10.0.0.5, 10.0.0.2");
  await ask("no header", behind, "");
  await ask("garbage hop", behind, "junk");
  await refused(["proxy"]);
  await refused(["10.0.0.0/33"]);
}
// case: http_form_data
// expect: urlencoded|a=1|b=hello world|a=é
// expect: multipart|title=Hi there|up=file a;b.txt text/plain 12 [line1|line2]|empty=file  text/plain 0 []
// expect: plain text|formData() reads an application/x-www-form-urlencoded or multipart/form-data body, but the content type is 'text/plain'
// expect: no boundary|a multipart/form-data body needs a boundary of 1 to 70 characters in its content type
// expect: no name|a multipart/form-data part's Content-Disposition has no name
// expect: unclosed|a multipart/form-data part isn't closed by the boundary
// expect: too large|HTTP/1.1 413 Content Too Large
// req.formData() reads URL-encoded and multipart/form-data bodies, a part with a filename as a
// File; any other body is a TypeError, and serve's body limit holds as for any body.
async function ask(label: string, port: i64, type: string, body: string): Promise<void> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  const bytes = new TextEncoder().encode(body);
  await conn.write(new TextEncoder().encode("POST / HTTP/1.1\r\nHost: h\r\nContent-Type: " + type + "\r\nContent-Length: " + String(bytes.length as i64) + "\r\nConnection: close\r\n\r\n" + body));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  const text = new TextDecoder().decode(all);
  console.log(label + "|" + (text.startsWith("HTTP/1.1 200") ? text.split("\r\n\r\n")[1] : text.split("\r\n")[0]));
}

async function describe(req: Request): Promise<string> {
  try {
    const form = await req.formData();
    let parts: string[] = [];
    for (const [name, value] of form) {
      if (typeof value === "string") parts.push(name + "=" + value);
      else {
        const text = await value.text();
        parts.push(name + "=file " + value.name + " " + value.type + " " + String(value.size) + " [" + text.replaceAll("\r\n", "|") + "]");
      }
    }
    return parts.join("|");
  } catch (e) {
    return e.message;
  }
}

async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", maxBodySize: 400, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const said = await describe(req);
    return new Response(said);
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  await ask("urlencoded", port, "application/x-www-form-urlencoded", "a=1&b=hello+world&a=%C3%A9");
  const multipart = "preamble\r\n--XyZ\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nHi there\r\n--XyZ\r\nContent-Disposition: form-data; name=\"up\"; filename=\"a;b.txt\"\r\nContent-Type: Text/Plain\r\n\r\nline1\r\nline2\r\n--XyZ\r\nContent-Disposition: form-data; name=\"empty\"; filename=\"\"\r\n\r\n\r\n--XyZ--\r\n";
  await ask("multipart", port, "multipart/form-data; boundary=\"XyZ\"", multipart);
  await ask("plain text", port, "text/plain", "a=1");
  await ask("no boundary", port, "multipart/form-data", multipart);
  await ask("no name", port, "multipart/form-data; boundary=q", "--q\r\nContent-Disposition: form-data\r\n\r\nx\r\n--q--");
  await ask("unclosed", port, "multipart/form-data; boundary=q", "--q\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nx");
  await ask("too large", port, "multipart/form-data; boundary=q", "--q\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n" + "x".repeat(400) + "\r\n--q--");
}
// case: http_form_data_built
// expect: f.bin application/x 4 abcd
// expect: true 2 plain null
// FormData and File can be made in the program, as the File API and Fetch standard make them.
async function main(): Promise<void> {
  let form = new FormData();
  form.append("x", new File(["ab", new TextEncoder().encode("cd")], "f.bin", { type: "APPLICATION/X" }));
  form.append("y", "plain");
  form.append("y", "again");
  const x = form.get("x");
  if (x instanceof File) {
    const text = await x.text();
    console.log(x.name, x.type, String(x.size), text);
  }
  const y = form.get("y");
  console.log(form.has("x"), String(form.getAll("y").length), typeof y === "string" ? y : "-", form.get("z") === null ? "null" : "found");
}
// case: http_form_data_own_file
// expect: mine a.txt 200
// A program's own File keeps its name, and still gets the HTTP library.
class File {
  path: string;
  constructor(path: string) { this.path = path; }
}

async function main(): Promise<void> {
  const f = new File("a.txt");
  const res = new Response("hi");
  console.log("mine", f.path, res.status);
}
// case: http_server_header
// expect: default|server: -|date: true
// expect: named|server: fish/1|date: true
// expect: handler's own|server: mine|date: true
// expect: serve's server option holds a line break, which can't go in a header
// Every response carries an IMF-fixdate Date; Server is sent only when serve's server option
// names one, and a handler's own Server header stands.
async function ask(label: string, port: i64, path: string): Promise<void> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET " + path + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096);
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  let server = "-";
  let dated = false;
  for (const line of new TextDecoder().decode(all).split("\r\n\r\n")[0].split("\r\n")) {
    if (line.startsWith("server: ")) server = line.slice(8);
    if (line.startsWith("date: ")) dated = line.length === 35 && line.endsWith(" GMT") && line[9] === ",";
  }
  console.log(label + "|server: " + server + "|date: " + String(dated));
}

async function listen(server: string | null): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let options: ServeOptions = { port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } };
  if (server !== null) options.server = server;
  spawn(serve(options, async (req: Request) => {
    let res = new Response("hi");
    if (req.path === "/own") res.headers.set("server", "mine");
    return res;
  }));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

async function main(): Promise<void> throws IoError {
  const plain = await listen(null);
  await ask("default", plain, "/");
  const named = await listen("fish/1");
  await ask("named", named, "/");
  await ask("handler's own", named, "/own");
  try {
    await serve({ port: 0, server: "a\r\nx-injected: 1" }, async (req: Request) => new Response("hi"));
  } catch (e) {
    console.log(e.message);
  }
}
// case: http_chunked
// expect: two chunks|true|2
// expect: empty|HTTP/1.1 200 OK|[]
// expect: continue|true|true
// expect: upper hex|HTTP/1.1 200 OK|[0123456789]
// expect: at the limit|HTTP/1.1 200 OK|[helloworld]
// expect: over the limit|HTTP/1.1 413 Content Too Large|true
// expect: both lengths|HTTP/1.1 400 Bad Request|true
// expect: http/1.0|HTTP/1.1 400 Bad Request|true
// expect: chunked not last|HTTP/1.1 400 Bad Request|true
// expect: other coding|HTTP/1.1 501 Not Implemented|true
// expect: bad size|HTTP/1.1 400 Bad Request|true
// expect: bare LF|HTTP/1.1 400 Bad Request|true
// expect: no CR LF after data|HTTP/1.1 400 Bad Request|true
// A chunked request body is decoded for the handler, its extensions and trailers dropped and the
// next request on the connection kept; framing that could be read two ways is refused, and
// maxBodySize limits the decoded size.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function listen(limit: i64): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", maxBodySize: limit, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    return new Response("[" + body + "]");
  }));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

async function body(port: i64, label: string, raw: string): Promise<void> throws IoError | AbortError {
  const text = await ask(port, raw);
  console.log(label + "|" + text.split("\r\n")[0] + "|" + text.split("\r\n\r\n")[1]);
}

async function refused(port: i64, label: string, raw: string): Promise<void> throws IoError | AbortError {
  const text = await ask(port, raw);
  console.log(label + "|" + text.split("\r\n")[0] + "|" + String(text.includes("connection: close")));
}

async function main(): Promise<void> throws IoError | AbortError {
  const port = await listen(10);
  const start = "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n";
  const two = await ask(port, start + "\r\n5;ext=1\r\nhello\r\n5\r\nworld\r\n0\r\nx-trailer: 1\r\n\r\nGET /next HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("two chunks|" + String(two.includes("[helloworld]")) + "|" + String(two.split("HTTP/1.1 200 OK").length - 1));
  await body(port, "empty", start + "Connection: close\r\n\r\n0\r\n\r\n");
  const go = await ask(port, start + "Connection: close\r\nExpect: 100-continue\r\n\r\n2\r\nhi\r\n0\r\n\r\n");
  console.log("continue|" + String(go.startsWith("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK")) + "|" + String(go.endsWith("[hi]")));
  await body(port, "upper hex", start + "Connection: close\r\n\r\nA\r\n0123456789\r\n0\r\n\r\n");
  await body(port, "at the limit", start + "Connection: close\r\n\r\n5\r\nhello\r\n5\r\nworld\r\n0\r\n\r\n");
  await refused(port, "over the limit", start + "\r\n5\r\nhello\r\n6\r\nworld!\r\n0\r\n\r\n");
  await refused(port, "both lengths", start + "Content-Length: 7\r\n\r\n2\r\nhi\r\n0\r\n\r\n");
  await refused(port, "http/1.0", "POST / HTTP/1.0\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\n\r\n");
  await refused(port, "chunked not last", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked, gzip\r\n\r\n");
  await refused(port, "other coding", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: gzip, chunked\r\n\r\n");
  await refused(port, "bad size", start + "\r\nzz\r\nhi\r\n0\r\n\r\n");
  await refused(port, "bare LF", start + "\r\n2;x\nab\r\nhi\r\n0\r\n\r\n");
  await refused(port, "no CR LF after data", start + "\r\n2\r\nhiX\r\n0\r\n\r\n");
}
// case: http_server_handle
// expect: listening true
// expect: answered|HTTP/1.1 200 OK|hi
// expect: first finished
// expect: second finished
// expect: refused after stop true
// expect: finished again
// serve gives the running server once it listens: its port, port 0 included, stop() to stop it,
// and finished, which any number of tasks may await and which settles once it has stopped.
async function ask(port: i64): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function waiter(done: Promise<void>, label: string): Promise<string> {
  await done;
  return label;
}

async function main(): Promise<void> throws IoError | AbortError {
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (req: Request) => new Response("hi"));
  console.log("listening " + String(server.port > 0));
  const text = await ask(server.port);
  console.log("answered|" + text.split("\r\n")[0] + "|" + text.split("\r\n\r\n")[1]);
  const first = spawn(waiter(server.finished, "first finished"));
  const second = spawn(waiter(server.finished, "second finished"));
  await sleep(20);
  server.stop();
  const one = await first;
  console.log(one);
  const two = await second;
  console.log(two);
  let refused = false;
  try {
    await TcpStream.connect("127.0.0.1", server.port);
  } catch (e) {
    refused = true;
  }
  console.log("refused after stop " + String(refused));
  await server.finished;
  console.log("finished again");
}
// case: http_headers_iteration
// expect: a-first: 1, 2
// expect: content-type: text/plain
// expect: set-cookie: a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT
// expect: set-cookie: b=2
// expect: z-last: z
// expect: keys a-first,content-type,set-cookie,set-cookie,z-last
// expect: values 1, 2|text/plain|a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT|b=2|z
// expect: forEach keeps the order added: z-last content-type a-first set-cookie set-cookie a-first
// expect: getSetCookie 2 b=2
// expect: none 0 0
// Headers iterate as the Fetch standard has them: names lowercase and sorted, a repeated name's
// values joined with ", ", and Set-Cookie's values one pair each, as getSetCookie gives them.
async function main(): Promise<void> {
  let h = new Headers();
  h.append("Z-Last", "z");
  h.append("Content-Type", "text/plain");
  h.append("a-first", "1");
  h.append("Set-Cookie", "a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT");
  h.append("set-cookie", "b=2");
  h.append("A-First", "2");
  for (const [name, value] of h) console.log(name + ": " + value);
  let keys: string[] = [];
  for (const key of h.keys()) keys.push(key);
  console.log("keys " + keys.join(","));
  let values: string[] = [];
  for (const value of h.values()) values.push(value);
  console.log("values " + values.join("|"));
  let added: string[] = [];
  h.forEach((_value: string, name: string) => { added.push(name); });
  console.log("forEach keeps the order added: " + added.join(" "));
  const cookies = h.getSetCookie();
  console.log("getSetCookie " + String(cookies.length) + " " + cookies[1]);
  const empty = new Headers();
  let n: i64 = 0;
  for (const _entry of empty.entries()) n++;
  console.log("none " + String(n) + " " + String(empty.getSetCookie().length));
}
// case: http_headers_init
// expect: response text/plain 1
// expect: pairs a b, c
// expect: request POST application/json yes
// expect: copied x y
// expect: given kept 7
// Headers are made from an object literal or name and value pairs, in a ResponseInit and a
// RequestInit as in new Headers, names lowercased; another Headers given is copied, so one kept
// is passed as a clone.
async function main(): Promise<void> {
  const res = new Response("hi", { headers: { "Content-Type": "text/plain", "x-n": "1" } });
  console.log("response", res.headers.get("content-type") ?? "-", res.headers.get("X-N") ?? "-");
  const pairs = new Headers([["a", "b"], ["A", "c"]]);
  console.log("pairs", pairs.names[0], pairs.get("a") ?? "-");
  const req = new Request("http://h/", { method: "POST", headers: [["content-type", "application/json"], ["x-yes", "yes"]], body: "{}" });
  console.log("request", req.method, req.headers.get("content-type") ?? "-", req.headers.get("x-yes") ?? "-");
  let original = new Headers({ x: "y" });
  const copy = new Headers(original.clone());
  original.set("x", "changed");
  console.log("copied", copy.names[0], copy.get("x") ?? "-");
  let given = new Headers();
  given.set("x-n", "7");
  const kept = new Response(null, { status: 204, headers: given });
  console.log("given kept", kept.headers.get("x-n") ?? "-");
}

// case: http_stop_bodies
// expect: http1.1 /f/big.txt: 0 whole
// expect: http1.1 /f/big.txt gzip: 0 whole
// expect: http1.1 /copy gzip: 0 whole
// expect: http1.1 /slow: cut
// expect: http1.1 /slow gzip: cut
// expect: http2 /f/big.txt: 0 whole
// expect: http2 /f/big.txt gzip: 0 whole
// expect: http2 /slow: cut
// expect: http2 /slow gzip: cut
// A server told to stop part way through a body sends the rest of one whose bytes are at hand, a file
// as it is, coded, or passed on by a handler, and cuts one a generator is still making. A body cut
// is never ended as a whole one is, so curl fails, over HTTP/1.1 and HTTP/2.
import { compress } from "std:compress";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function* slow(): AsyncGenerator<string> {
  for (let i = 0; i < 400; i++) {
    yield "0123456789".repeat(100);
    await sleep(5);
  }
}

async function curl(args: string[]): Promise<[i64, u8[]]> {
  return await spawnBlocking((): [i64, u8[]] => {
    const r = spawnSync("curl", args);
    return [r.status ?? -1, r.stdout];
  });
}

async function stopped(dir: string, version: string, path: string, coding: string, size: i64): Promise<string> throws IoError {
  const asked = shared({ n: new Atomic(0) });
  const seen = asked.clone();
  let app = new Router();
  app.use(compress());
  app.use(async (req, next) => {
    seen.n.store(1);
    const res = await next(req);
    return res;
  });
  app.static("/f", dir);
  app.get("/slow", async (_req) => new Response(slow()));
  const files = dir.clone();
  app.get("/copy", async (_req) => {
    let inner = new Router();
    inner.static("/", files.clone());
    const res = await inner.handle(new Request("http://h/big.txt"));
    return new Response(res.body, { status: 200 });
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  let args = ["-sN", "-m", "20", "--limit-rate", "20M", "--" + version, "http://127.0.0.1:" + String(server.port) + path];
  if (coding !== "") args = [...args, "--compressed", "-H", "accept-encoding: " + coding];
  const got = spawn(curl(args));
  while (asked.n.load() === 0) await sleep(1);
  await sleep(60);
  server.stop();
  const [status, body] = await got;
  await server.finished;
  if ((body.length as i64) === size) return String(status) + " whole";
  return status !== 0 && body.length > 0 ? "cut" : String(status) + " with " + String(body.length);
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-stop-");
  let parts: string[] = [];
  let x: i64 = 1;
  for (let i = 0; i < 800000; i++) {
    x = (x * 1103515245 + 12345) % 2147483648;
    parts.push(String(x).padStart(10, "0"));
  }
  writeFileSync(dir + "/big.txt", parts.join(""));
  const asks = [
    ["http1.1", "/f/big.txt", ""], ["http1.1", "/f/big.txt", "gzip"], ["http1.1", "/copy", "gzip"],
    ["http1.1", "/slow", ""], ["http1.1", "/slow", "gzip"],
    ["http2-prior-knowledge", "/f/big.txt", ""], ["http2-prior-knowledge", "/f/big.txt", "gzip"],
    ["http2-prior-knowledge", "/slow", ""], ["http2-prior-knowledge", "/slow", "gzip"],
  ];
  for (const ask of asks) {
    const said = await stopped(dir.clone(), ask[0].clone(), ask[1].clone(), ask[2].clone(), 8000000);
    console.log(ask[0].split("-")[0] + " " + ask[1] + (ask[2] === "" ? "" : " " + ask[2]) + ":", said);
  }
  rmSync(dir, { recursive: true, force: true });
}

// case: http_broken_bodies
// expect: http1.1 /errored: failed
// expect: http1.1 /errored gzip: failed
// expect: http1.1 /cloned: failed
// expect: http1.1 /cloned gzip: failed
// expect: http1.1 /piped: failed
// expect: http1.1 /piped gzip: failed
// expect: http1.1 /panics: failed
// expect: http1.1 /panics gzip: failed
// expect: http2 /errored: failed
// expect: http2 /errored gzip: failed
// expect: http2 /cloned: failed
// expect: http2 /cloned gzip: failed
// expect: http2 /piped: failed
// expect: http2 /piped gzip: failed
// expect: http2 /panics: failed
// expect: http2 /panics gzip: failed
// expect: sent: the request's body failed: the disk went
// expect: finished
// A body whose stream errors or panics part way is cut, never ended as a whole one is, whatever
// passed it on: a clone, a pipe or compress(). Nor does fetch end a request body that failed.
import { compress } from "std:compress";
import { spawnSync } from "node:child_process";

function errored(): ReadableStream<u8[]> {
  const left = shared({ n: new Atomic(3) });
  return new ReadableStream<u8[]>({
    pull: (c: ReadableStreamDefaultController<u8[]>) => {
      if (left.n.sub(1) > 0) c.enqueue(new TextEncoder().encode("part"));
      else c.error(new Error("the disk went"));
    },
  });
}

async function* panics(): AsyncGenerator<string> {
  yield "part";
  await sleep(2);
  panic("the body broke");
}

async function curl(args: string[]): Promise<string> {
  const status = await spawnBlocking(() => spawnSync("curl", args).status ?? -1);
  return status === 0 ? "whole" : status === 28 ? "never ended" : "failed";
}

async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.use(compress());
  app.get("/errored", async (_req) => new Response(errored()));
  app.get("/cloned", async (_req) => new Response(errored()).clone());
  app.get("/piped", async (_req) => {
    const body = new Response(errored()).body!;
    return new Response(body.pipeThrough(new TextDecoderStream()).pipeThrough(new TextEncoderStream()));
  });
  app.get("/panics", async (_req) => new Response(panics()));
  app.post("/up", async (req) => new Response("got " + (await req.text())));
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const base = "http://127.0.0.1:" + String(server.port);
  for (const version of ["http1.1", "http2-prior-knowledge"])
    for (const path of ["/errored", "/cloned", "/piped", "/panics"])
      for (const coding of ["", "gzip"]) {
        let args = ["-sN", "-m", "5", "--" + version, base + path];
        if (coding !== "") args = [...args, "--compressed", "-H", "accept-encoding: gzip"];
        const said = await curl(args);
        console.log(version.split("-")[0] + " " + path + (coding === "" ? "" : " " + coding) + ":", said);
      }
  try {
    const res = await fetch(base + "/up", { method: "POST", body: errored() });
    const text = await res.text();
    console.log("sent:", text);
  } catch (e) {
    console.log("sent:", e.message);
  }
  server.stop();
  await server.finished;
  console.log("finished");
}

// case: http_handler_loops_failing_stream
// expect: 500
// expect: 500
// expect: 200 fine
// stderr: the ReadableStream this 'for await' reads failed: the disk went; catch it with 'getReader().read()', which throws it
// A handler looping over a stream that fails, or reading a body made of one, answers 500 as any
// other panic there does, and the server goes on.
function failing(): ReadableStream<u8[]> {
  return new ReadableStream<u8[]>({
    start(c: ReadableStreamDefaultController<u8[]>) {
      c.enqueue(new TextEncoder().encode("part"));
      setTimeout(() => {
        c.error(new Error("the disk went"));
      }, 5);
    },
  });
}

async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/loop", async (_req) => {
    let n: usize = 0;
    for await (const chunk of failing()) n += chunk.length;
    return new Response(String(n));
  });
  app.get("/text", async (_req) => {
    let part = new Response(failing());
    return new Response(await part.text());
  });
  app.get("/", async (_req) => new Response("fine"));
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const base = "http://127.0.0.1:" + String(server.port);
  const loop = await fetch(base + "/loop");
  console.log(loop.status);
  const text = await fetch(base + "/text");
  console.log(text.status);
  const fine = await fetch(base + "/");
  console.log(fine.status, await fine.text());
  server.stop();
  await server.finished;
}

// case: http_failed_body_reads
// expect: response text: the body's stream failed: the disk went; catch it with 'body.getReader().read()', which throws it
// expect: response bytes: the body's stream failed: the disk went; catch it with 'body.getReader().read()', which throws it
// expect: response blob: the body's stream failed: the disk went; catch it with 'body.getReader().read()', which throws it
// expect: response json: threw the body's stream failed: the disk went
// expect: request text: the body's stream failed: the disk went; catch it with 'body.getReader().read()', which throws it
// expect: request bytes: the body's stream failed: the disk went; catch it with 'body.getReader().read()', which throws it
// expect: request blob: the body's stream failed: the disk went; catch it with 'body.getReader().read()', which throws it
// expect: request json: threw the body's stream failed: the disk went
// expect: request formData: threw the body's stream failed: the disk went
// expect: whole: {"n":1}
// Reading a body whole never gives the part that came before its stream failed: json and formData
// throw, and the readers that can't throw panic.
function failing(): ReadableStream<u8[]> {
  const left = shared({ n: new Atomic(2) });
  return new ReadableStream<u8[]>({
    pull: (c: ReadableStreamDefaultController<u8[]>) => {
      if (left.n.sub(1) > 0) c.enqueue(new TextEncoder().encode("1"));
      else c.error(new Error("the disk went"));
    },
  });
}

function sent(): Request {
  return new Request("http://h/", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: failing(),
  });
}

async function* parts(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode('{"n"');
  yield new TextEncoder().encode(":1}");
}

async function read(what: string): Promise<string> {
  let req = sent();
  let res = new Response(failing());
  if (what === "response text") return await res.text();
  if (what === "response bytes") return String((await res.bytes()).length);
  if (what === "response blob") return String((await res.blob()).size);
  if (what === "request text") return await req.text();
  if (what === "request bytes") return String((await req.bytes()).length);
  if (what === "request blob") return String((await req.blob()).size);
  try {
    if (what === "response json") return String(await res.json<i64>());
    if (what === "request json") return String(await req.json<i64>());
    return String((await req.formData()).has("1"));
  } catch (e) {
    return "threw " + e.message;
  }
}

async function main(): Promise<void> {
  for (const of of ["response", "request"])
    for (const kind of ["text", "bytes", "blob", "json", "formData"]) {
      const what = of + " " + kind;
      if (what === "response formData") continue;
      try {
        const got = await spawn(read(what.clone())).join();
        console.log(what + ":", got);
      } catch (e) {
        console.log(what + ":", e.message);
      }
    }
  let whole = new Response(ReadableStream.from(parts()));
  console.log("whole:", await whole.text());
}

// case: http_stop_stalled
// expect: a stalled pipe: it stopped
// expect: a client not reading: it stopped
// expect: a client not reading, gzip: it stopped
// expect: a client not reading, one write: it stopped
// expect: a shut HTTP/2 window: it stopped
// expect: an HTTP/2 client not reading: it stopped
// A server stops though a body passed on has stalled, or its client doesn't read and there is no
// writeTimeout to say for how long that may be.
import { compress } from "std:compress";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";

function asked(path: string, coding: string): u8[] {
  return new TextEncoder().encode("GET " + path + " HTTP/1.1\r\nHost: h\r\nAccept-Encoding: " + coding + "\r\n\r\n");
}

// The preface, a SETTINGS giving each stream a window, one for the connection, and GET /f/big.txt.
function asked2(window: i64): u8[] {
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const widths = [window >> 24, (window >> 16) & 255, (window >> 8) & 255, window & 255];
  let frames: i64[] = [0, 0, 6, 4, 0, 0, 0, 0, 0, 0, 4, ...widths, 0, 0, 4, 8, 0, 0, 0, 0, 0, ...widths];
  const path = new TextEncoder().encode("/f/big.txt");
  frames = [...frames, 0, 0, 17, 1, 5, 0, 0, 0, 1, 0x82, 0x86, 0x04, path.length as i64];
  for (const f of frames) out.push(f as u8);
  for (const b of path) out.push(b);
  for (const f of [0x41, 1, 104]) out.push(f as u8);
  return out;
}

async function* stalls(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("first");
  await sleep(60000);
}

async function late(): Promise<boolean> {
  await sleep(12000);
  return false;
}

async function ended(server: HttpServer): Promise<boolean> {
  await server.finished;
  return true;
}

async function stops(what: string, dir: string, wait: i64, bytes: u8[]): Promise<string> throws IoError | AbortError {
  let app = new Router();
  app.use(compress());
  app.static("/f", dir.clone());
  app.get("/one", async (_req) => new Response("x".repeat(30000000)));
  app.get("/stalled", async (_req) => {
    let inner = new Router();
    inner.static("/", dir.clone());
    const res = await inner.handle(new Request("http://h/big.txt"));
    const pair = {
      writable: new WritableStream<u8[]>({}),
      readable: ReadableStream.from(stalls()),
    };
    return new Response(res.body!.pipeThrough(pair));
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1", writeTimeout: wait }, app.handler());
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  await conn.write(bytes);
  const first = await conn.read(100);
  assert(first.length > 0, "no answer");
  await sleep(200);
  server.stop();
  const done = await Promise.race([ended(server), late()]);
  conn.shutdown("both");
  return what + (done ? ": it stopped" : ": still stopping after 12 seconds");
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-stalled-");
  let parts: string[] = [];
  let x: i64 = 1;
  for (let i = 0; i < 2000000; i++) {
    x = (x * 1103515245 + 12345) % 2147483648;
    parts.push(String(x).padStart(10, "0"));
  }
  writeFileSync(dir + "/big.txt", parts.join(""));
  const all = await Promise.all([
    stops("a stalled pipe", dir.clone(), 1000, asked("/stalled", "identity")),
    stops("a client not reading", dir.clone(), 0, asked("/f/big.txt", "identity")),
    stops("a client not reading, gzip", dir.clone(), 0, asked("/f/big.txt", "gzip")),
    stops("a client not reading, one write", dir.clone(), 0, asked("/one", "identity")),
    stops("a shut HTTP/2 window", dir.clone(), 0, asked2(65535)),
    stops("an HTTP/2 client not reading", dir.clone(), 0, asked2(1073741824)),
  ]);
  for (const one of all) console.log(one);
  rmSync(dir, { recursive: true, force: true });
}
// case: http_request_as_init
// A Request given in place of the options carries its method, headers, body and signal, as a proxy
// passes one on; a body already read is an error, not an empty one.
async function* chunks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("one ");
  await sleep(2);
  yield new TextEncoder().encode("two");
}
function forward(url: string, req: Request): Request {
  return new Request(url, req);
}
async function main(): Promise<void> throws IoError | AbortError {
  const ctl = new AbortController();
  const a = forward("http://up/x", new Request("http://h/a", { method: "put", headers: { "x-a": "1" }, body: "hello", signal: ctl.signal, redirect: "manual" }));
  console.log(a.url, a.path, a.method, a.headers.get("x-a"), a.redirect);
  ctl.abort();
  console.log(a.signal.aborted, await a.text());
  const s = forward("http://up/y", new Request("http://h/b", { method: "POST", body: ReadableStream.from(chunks()) }));
  console.log(s.method, await s.text());
  const first = new Request("http://h/c", { method: "POST", body: ReadableStream.from(chunks()) });
  const second = first.clone();
  console.log(await first.text());
  const third = new Request("http://up/z", second);
  console.log(await third.text());
  let app = new Router();
  app.all("/up/*", async (r) => { const t = await r.text(); return new Response([r.method, r.url.slice(r.url.lastIndexOf("/")), r.headers.get("x-k") ?? "none", t].join("|")); });
  const up = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const at = "http://127.0.0.1:" + String(up.port) + "/up";
  const proxy = await serve({ port: 0, hostname: "127.0.0.1" }, async (r: Request): Promise<Response> => {
    try {
      return await fetch(at + r.path, r);
    } catch (e) {
      return new Response(e.message, { status: 502 });
    }
  });
  const base = "http://127.0.0.1:" + String(proxy.port);
  const p1 = await fetch(base + "/1", { method: "POST", headers: { "x-k": "v" }, body: "payload" });
  console.log(p1.status, await p1.text());
  const p2 = await fetch(base + "/2", new Request("http://h/", { method: "PATCH", body: ReadableStream.from(chunks()) }));
  console.log(p2.status, await p2.text());
  const p3 = await fetch(new Request(base + "/3", { method: "PUT", body: "kept" }), new Request("http://h/", { method: "DELETE", headers: { "x-k": "w" } }));
  console.log(p3.status, await p3.text());
  const read = new Request("http://h/d", { method: "POST", body: ReadableStream.from(chunks()) });
  console.log(await read.text());
  try {
    await fetch(base + "/4", read);
  } catch (e) {
    console.log(e.message);
  }
  proxy.stop();
  up.stop();
  await proxy.finished;
  await up.finished;
}
// expect: http://up/x /x PUT 1 manual
// expect: true hello
// expect: POST one two
// expect: one two
// expect: one two
// expect: 200 POST|/1|v|payload
// expect: 200 PATCH|/2|none|one two
// expect: 200 DELETE|/3|w|kept
// expect: one two
// expect: can't fetch: the body of the Request given has been read or taken, so it can't be sent; clone the request first
// case: http_test_client_request_as_init
import { testClient } from "std:testclient";
async function main(): Promise<void> {
  let app = new Router();
  app.post("/x", async (r) => { const t = await r.text(); return new Response(r.method + t); });
  const c = testClient(app);
  const r = await c.post("/x", new Request("http://h/", { body: "b" }));
  console.log(await r.text());
  const s = await c.fetch(new Request("http://h/x"), { method: "POST", body: "c" });
  console.log(await s.text());
}
// expect: POSTb
// expect: POSTc
// case: http_failed_body_copies
// Each copy of a request or response whose body fails says so, and so does reading it again.
async function* breaks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("abc");
  await sleep(2);
  panic("the generator broke");
}
async function* text(): AsyncGenerator<string> {
  yield "abc";
  await sleep(2);
  panic("the generator broke");
}
async function whole(name: string, r: Response): Promise<void> {
  console.log(name, "whole", await r.text());
}
async function wholeOf(name: string, r: Request): Promise<void> {
  console.log(name, "whole", await r.text());
}
async function read(name: string, s: ReadableStream<u8[]>): Promise<void> {
  try {
    const reader = s.getReader();
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
    }
    console.log(name, "whole");
  } catch (e) {
    console.log(name, e.message);
  }
}
async function main(): Promise<void> {
  const t = new Response(text());
  const u = t.clone();
  try { await spawn(whole("text copy", u)).join(); } catch (e) { console.log("text copy", e.message.slice(0, 45)); }
  try { await spawn(whole("text", t.clone())).join(); } catch (e) { console.log("text", e.message.slice(0, 45)); }
  await read("text body", t.body!);
  const q = new Request("http://h/", { method: "POST", body: ReadableStream.from(breaks()) });
  const w = q.clone();
  const [x, y] = [spawn(wholeOf("first", q)), spawn(wholeOf("second", w))];
  try { await x.join(); } catch (e) { console.log("first", e.message.slice(0, 45)); }
  try { await y.join(); } catch (e) { console.log("second", e.message.slice(0, 45)); }
  const j = new Response(ReadableStream.from(breaks()).pipeThrough(new CompressionStream("gzip")));
  try { await j.json<i64>(); } catch (e) { console.log("json", e.message); }
  try { await j.json<i64>(); } catch (e) { console.log("json again", e.message); }
  await read("body after", j.body!);
  const h = new Response(ReadableStream.from(breaks()));
  await read("handed out", h.body!.pipeThrough(new CompressionStream("gzip")));
  try { await h.json<i64>(); } catch (e) { console.log("then", e.message); }
}
// expect: text copy the body's stream failed: the generator broke
// expect: text the body's stream failed: the generator broke
// expect: text body the generator broke
// expect: first the body's stream failed: the generator broke
// expect: second the body's stream failed: the generator broke
// expect: json the body's stream failed: the generator broke
// expect: json again the body's stream failed: the generator broke
// expect: body after the generator broke
// expect: handed out the generator broke
// expect: then the body's stream failed: the generator broke
// case: http_cloned_bodies_panic
// A response sent while its clone is read is cut when the source they share panics.
import { compress } from "std:compress";
import { spawnSync } from "node:child_process";
async function* breaks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("part");
  await sleep(5);
  panic("the body broke");
}
async function* text(): AsyncGenerator<string> {
  yield "part";
  await sleep(5);
  panic("the body broke");
}
async function* events(): AsyncGenerator<string | ServerSentEvent> {
  yield "part";
  await sleep(5);
  panic("the body broke");
}
async function log(r: Response): Promise<void> {
  console.log("logged", await r.text());
}
async function curl(args: string[]): Promise<string> {
  const status = await spawnBlocking(() => spawnSync("curl", args).status ?? -1);
  return status === 0 ? "whole" : status === 28 ? "never ended" : "failed";
}
async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.use(compress());
  app.get("/original", async (_req) => {
    const res = new Response(ReadableStream.from(breaks()));
    spawn(log(res.clone()));
    return res;
  });
  app.get("/copy", async (_req) => {
    const res = new Response(ReadableStream.from(breaks()));
    const copy = res.clone();
    spawn(log(res));
    return copy;
  });
  app.get("/text", async (_req) => {
    const res = new Response(text());
    spawn(log(res.clone()));
    return res;
  });
  app.get("/events", async (_req) => {
    const res = Response.sse(events());
    spawn(log(res.clone()));
    return res;
  });
  app.get("/read", async (_req) => {
    const res = new Response(ReadableStream.from(breaks()));
    try {
      await res.json<i64>();
    } catch (_e) {}
    return res;
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const base = "http://127.0.0.1:" + String(server.port);
  for (const version of ["http1.1", "http2-prior-knowledge"])
    for (const path of ["/original", "/copy", "/text", "/events", "/read"])
      for (const coding of ["identity", "gzip"]) {
        const said = await curl(["-sfN", "-m", "5", "--" + version, base + path, "--compressed", "-H", "accept-encoding: " + coding]);
        console.log(version.split("-")[0], path, coding, said);
      }
  server.stop();
  await server.finished;
}
// expect: http1.1 /original identity failed
// expect: http1.1 /original gzip failed
// expect: http1.1 /copy identity failed
// expect: http1.1 /copy gzip failed
// expect: http1.1 /text identity failed
// expect: http1.1 /text gzip failed
// expect: http1.1 /events identity failed
// expect: http1.1 /events gzip failed
// expect: http1.1 /read identity failed
// expect: http1.1 /read gzip failed
// expect: http2 /original identity failed
// expect: http2 /original gzip failed
// expect: http2 /copy identity failed
// expect: http2 /copy gzip failed
// expect: http2 /text identity failed
// expect: http2 /text gzip failed
// expect: http2 /events identity failed
// expect: http2 /events gzip failed
// expect: http2 /read identity failed
// expect: http2 /read gzip failed
// case: http_logger_panics_beside_a_whole_body
// A logger that panics reading its clone leaves the response, or the request, whole: only the
// source of a body can fail it.
import { spawnSync } from "node:child_process";
async function* parts(): AsyncGenerator<u8[]> {
  for (let i = 0; i < 4; i++) {
    yield new TextEncoder().encode("p" + String(i));
    await sleep(3);
  }
}
async function* text(): AsyncGenerator<string> {
  for (let i = 0; i < 4; i++) {
    yield "t" + String(i);
    await sleep(3);
  }
}
async function log(r: Response): Promise<void> {
  for await (const _chunk of r.body!) panic("the logger broke");
}
async function logUpload(r: Request): Promise<void> {
  for await (const _chunk of r.body!) panic("the logger broke");
}
async function broke(): Promise<void> {
  await sleep(4);
  panic("the logger broke");
}
async function readAll(r: Response): Promise<void> {
  await r.text();
}
async function logBeside(r: Response): Promise<void> {
  await Promise.all([readAll(r), broke()]);
}
async function curl(args: string[]): Promise<string> {
  const p = await spawnBlocking(() => spawnSync("curl", args));
  return String(p.status ?? -1) + " " + new TextDecoder().decode(p.stdout);
}
async function main(): Promise<void> throws Error | IoError | AbortError {
  let app = new Router();
  app.get("/beside", async (_req) => {
    const res = new Response(ReadableStream.from(parts()));
    spawn(log(res.clone()));
    return res;
  });
  app.get("/before", async (_req) => {
    const res = new Response(ReadableStream.from(parts()));
    try { await spawn(log(res.clone())).join(); } catch (_e) {}
    return res;
  });
  app.get("/text", async (_req) => {
    const res = new Response(text());
    const copy = res.clone();
    spawn(log(res));
    return copy;
  });
  app.get("/waiting", async (_req) => {
    const res = new Response(ReadableStream.from(parts()));
    spawn(logBeside(res.clone()));
    return res;
  });
  app.post("/upload", async (req) => new Response(await req.text()));
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const base = "http://127.0.0.1:" + String(server.port);
  for (const version of ["http1.1", "http2-prior-knowledge"])
    for (const path of ["/beside", "/before", "/text", "/waiting"]) {
      const said = await curl(["-sN", "-m", "5", "--" + version, base + path]);
      console.log(version.split("-")[0], path, said);
    }
  const up = new Request(base + "/upload", { method: "POST", body: ReadableStream.from(parts()) });
  spawn(logUpload(up.clone()));
  const res = await fetch(up);
  const got = await res.text();
  console.log("upload", got);
  server.stop();
  await server.finished;
}
// expect: http1.1 /beside 0 p0p1p2p3
// expect: http1.1 /before 0 p0p1p2p3
// expect: http1.1 /text 0 t0t1t2t3
// expect: http1.1 /waiting 0 p0p1p2p3
// expect: http2 /beside 0 p0p1p2p3
// expect: http2 /before 0 p0p1p2p3
// expect: http2 /text 0 t0t1t2t3
// expect: http2 /waiting 0 p0p1p2p3
// expect: upload p0p1p2p3

// case: http_malformed_requests
// expect: space-before-colon 400
// expect: huge-chunk-size 400
// expect: missing-chunk-crlf 400
// expect: unterminated-headers EOF
// expect: duplicate-content-length 400
// expect: bare-lf-request-line 400
// expect: oversized-chunk-line 400
// expect: oversized-trailer-line 431
// expect: handler-content-length 1 true false
// Table-driven raw HTTP/1 malformed request checks and duplicate response content-length stripping.
async function sendRaw(port: i64, raw: string, closeWrite: boolean): Promise<string> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  if (closeWrite) conn.shutdown();
  let out = "";
  while (true) {
    const chunk = await conn.read(4096);
    if (chunk.length === 0) break;
    out = out + new TextDecoder().decode(chunk);
    if (out.includes("\r\n\r\n")) break;
  }
  return out;
}

function statusOf(out: string): string {
  if (out.length === 0) return "EOF";
  const line = out.split("\r\n")[0]!;
  const parts = line.split(" ");
  return parts.length >= 2 ? parts[1]! : line;
}

async function main(): Promise<void> throws IoError {
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (req: Request) => {
    if (req.url.endsWith("/dup-cl")) {
      let headers = new Headers();
      headers.set("content-length", "999");
      return new Response("hi", { headers });
    }
    const body = await req.text();
    return new Response("ok:" + body);
  });
  const port = server.port;
  const big = "a".repeat(17000);
  const cases: [string, string, boolean][] = [
    ["space-before-colon", "POST / HTTP/1.1\r\nHost: h\r\nContent-Length : 5\r\n\r\nhello", false],
    ["huge-chunk-size", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n1000000000000000\r\na\r\n0\r\n\r\n", false],
    ["missing-chunk-crlf", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n1\r\naXX0\r\n\r\n", false],
    ["unterminated-headers", "GET / HTTP/1.1\r\nHost: h\r\nX-Incomplete: 1", true],
    ["duplicate-content-length", "POST / HTTP/1.1\r\nHost: h\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\na", false],
    ["bare-lf-request-line", "GET / HTTP/1.1\nHost: h\r\n\r\n", false],
    ["oversized-chunk-line", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n0;" + big + "\r\n\r\n", false],
    ["oversized-trailer-line", "POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nX-Big: " + big + "\r\n\r\n", false],
  ];
  for (const [name, raw, closeWrite] of cases) {
    const out = await sendRaw(port, raw, closeWrite);
    console.log(name, statusOf(out));
  }
  const dupRes = await sendRaw(port, "GET /dup-cl HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n", false);
  const head = dupRes.slice(0, dupRes.indexOf("\r\n\r\n")).toLowerCase();
  const clLines = head.split("\r\n").filter((l) => l.startsWith("content-length:"));
  console.log("handler-content-length", clLines.length, head.includes("content-length: 2"), head.includes("content-length: 999"));
  server.stop();
  await server.finished;
}
