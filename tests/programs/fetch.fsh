// The HTTP client: fetch against servers the same program runs on 127.0.0.1 or localhost.
// case: fetch_abort
// expect: before: This operation was aborted
// expect: before: no connection was made
// expect: headers: This operation was aborted
// expect: headers: the server saw the connection end
// expect: body: This operation was aborted
// expect: body: the server saw the connection end
// An abort before fetch starts, while it waits for the response's headers, and while it reads
// the body: each throws AbortError, and a connection it opened is closed.
async function hold(listener: TcpListener, reply: string): Promise<string> {
  try {
    const conn = await listener.accept();
    let got: u8[] = [];
    while (!new TextDecoder().decode(got).includes("\r\n\r\n")) {
      const more = await conn.read(4096);
      if (more.length === 0) break;
      for (const b of more) got.push(b);
    }
    if (reply.length > 0) await conn.write(new TextEncoder().encode(reply));
    const rest = await conn.read(16, AbortSignal.timeout(5000));
    return rest.length === 0 ? "the server saw the connection end" : "the server got more";
  } catch (e) {
    if (e instanceof AbortError) return "the connection stayed open";
    return "the server failed: " + e.message;
  }
}

async function attempt(what: string, url: string, signal: AbortSignal): Promise<void> {
  try {
    const res = await fetch(url, { signal: signal });
    console.log(what + ": got", res.status);
  } catch (e) {
    if (e instanceof AbortError) console.log(what + ": " + e.message);
    else console.log(what + ": io " + e.message);
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const idle = await TcpListener.bind("127.0.0.1", 0);
  const ctl = new AbortController();
  ctl.abort();
  await attempt("before", "http://127.0.0.1:" + String(idle.port) + "/", ctl.signal);
  try {
    const conn = await idle.accept(AbortSignal.timeout(50));
    console.log("before: a connection was made");
  } catch (e) {
    if (e instanceof AbortError) console.log("before: no connection was made");
  }
  const cases: [string, string][] = [["headers", ""], ["body", "HTTP/1.1 200 OK\r\ncontent-length: 100\r\n\r\npart of it"]];
  for (const [what, reply] of cases) {
    const listener = await TcpListener.bind("127.0.0.1", 0);
    const url = "http://localhost:" + String(listener.port) + "/";
    const server = spawn(hold(listener, reply));
    await attempt(what, url, AbortSignal.timeout(200));
    const saw = await server;
    console.log(what + ": " + saw);
  }
}
// case: fetch_binary
// expect: server got 3|0 255 195
// expect: 200 3|0 255 195|content-type: true|text 3
// expect: big 20000 true
// A u8[] body goes out from fetch as it is, and res.bytes() gives a binary download as it came,
// one past the size the server joins to its head included.
async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/big") {
      let big: u8[] = [];
      for (let i = 0; i < 20000; i++) big.push((i % 256) as u8);
      return new Response(big);
    }
    const got = await req.bytes();
    console.log("server got " + String(got.length) + "|" + String(got[0]) + " " + String(got[1]) + " " + String(got[2]));
    return new Response(got);
  }));
  while (found.port.load() === 0) await sleep(1);
  const sent: u8[] = [0, 255, 195];
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/upload", { method: "POST", body: sent });
  const back = await res.bytes();
  const text = await res.text();
  console.log(String(res.status) + " " + String(back.length) + "|" + String(back[0]) + " " + String(back[1]) + " " + String(back[2]) + "|content-type: " + String(res.headers.get("content-type") === null) + "|text " + String(text.length));
  const download = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/big");
  const all = await download.bytes();
  let same = true;
  for (let i: usize = 0; i < all.length; i++) if (all[i] !== ((i % 256) as u8)) same = false;
  console.log("big " + String(all.length) + " " + String(same));
}
// case: fetch_cookie_jar
// expect: login: (none)
// expect: echo: session=abc; dated=1
// expect: deeper path: theme=dark; session=abc; dated=1
// expect: through a redirect: session=abc; dated=1; step=1
// expect: with its own: mine=1; session=abc; dated=1; step=1
// expect: other host: (none)
// expect: no jar: (none)
// expect: https: session=abc; secure=1; dated=1; step=1
// expect: replaced: session=new; dated=1; step=1
// expect: removed: dated=1; step=1
// expect: subdomain: wide=1
// expect: default path: narrow=1; wide=1
// expect: elsewhere: []
// A CookieJar given to fetch: the cookies a response sets kept, an expired, already-past or
// foreign-domain one dropped, and sent back to the same host by path, longer paths first, a Secure
// one only over https:, after a request's own Cookie and across a redirect that sets one. Read and
// set directly: replacing keeps a cookie's place, Max-Age below zero removes it, and a Domain
// covers the names under it but can't be a bare top-level one.
async function show(what: string, url: string, init: RequestInit, port: string): Promise<void> throws IoError | AbortError {
  const res = await fetch(url, init);
  const text = await res.text();
  console.log(what + ": " + (text.length > 0 ? text.replaceAll(port, "PORT") : "(none)"));
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    let h = new Headers();
    if (req.path === "/login") {
      for (const line of ["session=abc; Path=/", "theme=dark; Path=/app", "secure=1; Secure", "gone=x; Max-Age=0", "dated=1; Expires=Wed, 21 Oct 2099 07:28:00 GMT", "old=1; Expires=Thu, 01 Jan 1970 00:00:00 GMT", "evil=1; Domain=example.test"]) h.append("set-cookie", line);
      return new Response("", { headers: h });
    }
    if (req.path === "/redirect") {
      h.set("location", "/echo");
      h.append("set-cookie", "step=1; Path=/");
      return new Response("moved", { status: 302, headers: h });
    }
    return new Response(req.headers.get("cookie") ?? "");
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  const base = "http://127.0.0.1:" + port;
  const jar = new CookieJar();
  await show("login", base + "/login", { cookieJar: jar.clone() }, port);
  await show("echo", base + "/echo", { cookieJar: jar.clone() }, port);
  await show("deeper path", base + "/app/x", { cookieJar: jar.clone() }, port);
  await show("through a redirect", base + "/redirect", { cookieJar: jar.clone() }, port);
  let own = new Headers();
  own.set("cookie", "mine=1");
  await show("with its own", base + "/echo", { headers: own, cookieJar: jar.clone() }, port);
  await show("other host", "http://localhost:" + port + "/echo", { cookieJar: jar.clone() }, port);
  await show("no jar", base + "/echo", {}, port);
  console.log("https: " + jar.getCookieString("https://127.0.0.1/"));
  jar.setCookie("session=new; Path=/", base + "/");
  console.log("replaced: " + jar.getCookieString(base + "/"));
  jar.setCookie("session=; Max-Age=-1", base + "/");
  console.log("removed: " + jar.getCookieString(base + "/"));
  jar.setCookie("wide=1; Domain=.example.test", "http://www.example.test/");
  jar.setCookie("tld=1; Domain=test", "http://www.example.test/");
  jar.setCookie("narrow=1", "http://www.example.test/a/b");
  console.log("subdomain: " + jar.getCookieString("http://a.example.test/x"));
  console.log("default path: " + jar.getCookieString("http://www.example.test/a/c"));
  console.log("elsewhere: [" + jar.getCookieString("http://other.test/") + "]");
}
// case: fetch_errors
// expect: refused: can't connect: Connection refused ECONNREFUSED
// expect: malformed: the response's status line 'garbage' isn't HTTP/1.x
// expect: bad length: the response's Content-Length isn't a number
// expect: bad chunk: the response's chunk size 'zz' isn't a hexadecimal number
// expect: cut short: the connection closed before the response's body ended
// expect: long chunk line: the response's chunk size line is over 1 KiB
// expect: too big: the response's status line and headers are over 64 KiB
// expect: header: can't fetch 'http://127.0.0.1:PORT/': header 'x-a' holds a line break or isn't a header name
// expect: ftp: can't fetch 'ftp://example.test/': only http: and https: URLs are supported
// expect: no host: can't fetch 'http://': it isn't a valid URL
// expect: user: can't fetch 'http://me@example.test/': a URL can't hold a user name or password
// expect: port: can't fetch 'http://example.test:0/': the port isn't a number from 1 to 65535
// expect: big port: can't fetch 'http://example.test:99999/': it isn't a valid URL
// expect: relative: can't fetch '/x': it isn't a valid URL
// expect: idn: can't fetch 'http://café.test/': international domain names aren't supported yet
// Each raw reply answers one connection; anything that goes wrong comes back as an IoError.
async function answer(listener: TcpListener, replies: string[]): Promise<void> {
  for (const reply of replies) {
    try {
      const conn = await listener.accept();
      let got: u8[] = [];
      while (!new TextDecoder().decode(got).includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) break;
        for (const b of more) got.push(b);
      }
      await conn.write(new TextEncoder().encode(reply));
    } catch (e) {
      continue;
    }
  }
}

async function attempt(what: string, url: string, init: RequestInit, port: i64): Promise<void> {
  try {
    const res = await fetch(url, init);
    console.log(what + ": got", res.status);
  } catch (e) {
    if (e instanceof IoError) console.log(what + ": " + e.message.replace(String(port), "PORT"));
    else console.log(what + ": aborted");
  }
}

async function main(): Promise<void> throws IoError {
  let free: i64 = 0;
  {
    const closed = await TcpListener.bind("127.0.0.1", 0);
    free = closed.port;
  }
  try {
    const res = await fetch("http://127.0.0.1:" + String(free) + "/");
  } catch (e) {
    if (e instanceof IoError) console.log("refused: " + e.message, e.code);
  }
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const url = "http://127.0.0.1:" + String(port) + "/";
  spawn(answer(listener, [
    "garbage\r\n\r\n",
    "HTTP/1.1 200 OK\r\ncontent-length: ten\r\n\r\n",
    "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\nzz\r\nhi\r\n0\r\n\r\n",
    "HTTP/1.1 200 OK\r\ncontent-length: 10\r\n\r\nhi",
    "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n1" + "0".repeat(100000),
    "HTTP/1.1 200 OK\r\nx-big: " + "a".repeat(70000) + "\r\n\r\n",
  ]));
  for (const what of ["malformed", "bad length", "bad chunk", "cut short", "long chunk line", "too big"]) {
    try {
      const res = await fetch(url);
      const text = await res.text();
      console.log(what + ": got", res.status, text);
    } catch (e) {
      if (e instanceof IoError) console.log(what + ": " + e.message);
    }
  }
  let h = new Headers();
  h.set("x-a", "1\r\nx-b: 2");
  await attempt("header", url, { headers: h }, port);
  await attempt("ftp", "ftp://example.test/", {}, port);
  await attempt("no host", "http://", {}, port);
  await attempt("user", "http://me@example.test/", {}, port);
  await attempt("port", "http://example.test:0/", {}, port);
  await attempt("big port", "http://example.test:99999/", {}, port);
  await attempt("relative", "/x", {}, port);
  await attempt("idn", "http://café.test/", {}, port);
}
// case: fetch_framing
// expect: length|hello
// expect: chunked|hello, world
// expect: to the end|until it closes
// expect: head|200 0
// expect: no content|204 0
// expect: early hints|200 after
// Bodies framed by Content-Length, by chunks, and by the connection closing, and none for HEAD,
// 204, or an interim 1xx before the response.
async function answer(listener: TcpListener, replies: string[]): Promise<void> {
  for (const reply of replies) {
    try {
      const conn = await listener.accept();
      let got: u8[] = [];
      while (!new TextDecoder().decode(got).includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) break;
        for (const b of more) got.push(b);
      }
      await conn.write(new TextEncoder().encode(reply));
    } catch (e) {
      continue;
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const url = "http://localhost:" + String(listener.port) + "/";
  spawn(answer(listener, [
    "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello and more",
    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;ext=1\r\nhello\r\n7\r\n, world\r\n0\r\nx-trailer: 1\r\n\r\n",
    "HTTP/1.0 200 OK\r\n\r\nuntil it closes",
    "HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n",
    "HTTP/1.1 204 No Content\r\n\r\n",
    "HTTP/1.1 103 Early Hints\r\nlink: </a.css>\r\n\r\nHTTP/1.1 200 OK\r\ncontent-length: 5\r\n\r\nafter",
  ]));
  for (const what of ["length", "chunked", "to the end"]) {
    const res = await fetch(url);
    const text = await res.text();
    console.log(what + "|" + text);
  }
  const head = await fetch(url, { method: "HEAD" });
  const headBody = await head.bytes();
  console.log("head|" + String(head.status), headBody.length);
  const none = await fetch(url);
  const noneBody = await none.bytes();
  console.log("no content|" + String(none.status), noneBody.length);
  const hinted = await fetch(url);
  const text = await hinted.text();
  console.log("early hints|" + String(hinted.status), text);
}
// case: fetch_get
// expect: 200 OK true application/json 3 http://localhost:PORT/data?x=1
// expect: from a request: PUT /echo q
// expect: built: 0 ""
// A GET against serve: status, headers, text, json, ok and the URL without its fragment, and a
// Request given in place of a URL, with init overriding it.
async function main(): Promise<void> throws IoError | AbortError | JsonError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/data") return Response.json({ n: 3 });
    const body = await req.text();
    return new Response(req.method + " " + req.path + " " + body);
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const res = await fetch("http://localhost:" + String(port) + "/data?x=1#part");
  const data = await res.json<{ n: i64 }>();
  console.log(res.status, res.statusText, res.ok, res.headers.get("content-type"), data.n, res.url.replace(String(port), "PORT"));
  const req = new Request("http://127.0.0.1:" + String(port) + "/echo", { method: "POST", body: "q" });
  const put = await fetch(req, { method: "put" });
  const text = await put.text();
  console.log("from a request: " + text);
  const built = new Response("x");
  console.log("built:", built.status - 200, JSON.stringify(built.url));
}
// case: fetch_url
// expect: GET /caf%C3%A9 http://127.0.0.1:PORT/caf%C3%A9?q=%C3%BC
// expect: http://127.0.0.1:PORT/caf%C3%A9?q=%C3%BC
// expect: GET /a%20b http://127.0.0.1:PORT/a%20b
// A URL given to fetch, and a string parsed as one, sent with its path percent-encoded.
async function main(): Promise<void> throws IoError | AbortError | TypeError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    return new Response(req.method + " " + req.path + " " + req.url);
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  const res = await fetch(new URL("/caf\u00e9?q=\u00fc", "http://127.0.0.1:" + port));
  const text = await res.text();
  console.log(text.replaceAll(port, "PORT"));
  console.log(res.url.replace(port, "PORT"));
  const spaced = await fetch("http://127.0.0.1:" + port + "/a b#frag");
  const said = await spaced.text();
  console.log(said.replaceAll(port, "PORT"));
}
// case: fetch_ipv6
// expect: listening on ::1
// expect: [::1]:PORT http://[::1]:PORT/a [::1]:PORT
// expect: no host: http://[::1]:PORT/b
// expect: dual stack: 127.0.0.1:PORT
// A server on ::1 fetched by a bracketed URL, the brackets kept in the Host header and the URL;
// a request with no Host header named by the server's own address; and a server on :: reached
// over IPv4.
async function listen(hostname: string, quiet: boolean): Promise<i64> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: hostname, onListen: (info: ServeInfo) => {
    if (!quiet) console.log("listening on " + info.hostname);
    seen.port.store(info.port);
  } }, async (req: Request) => {
    const host = req.headers.get("host") ?? "none";
    return new Response(host + " " + req.url);
  }));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

async function main(): Promise<void> throws IoError | AbortError | TypeError {
  const port = await listen("::1", false);
  const p = String(port);
  const url = new URL("http://[::1]:" + p + "/a");
  const host = url.host;
  const res = await fetch(url);
  const text = await res.text();
  console.log(text.replaceAll(p, "PORT"), host.replace(p, "PORT"));
  const conn = await TcpStream.connect("::1", port);
  await conn.write(new TextEncoder().encode("GET /b HTTP/1.0\r\n\r\n"));
  let got: u8[] = [];
  while (true) {
    const more = await conn.read(4096);
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  const reply = new TextDecoder().decode(got);
  console.log("no host: " + reply.slice(reply.indexOf("none ") + 5).replaceAll(p, "PORT"));
  const dual = await listen("::", true);
  const both = String(dual);
  const four = await fetch("http://127.0.0.1:" + both + "/");
  const said = await four.text();
  console.log("dual stack: " + said.slice(0, said.indexOf(" ")).replaceAll(both, "PORT"));
}
// case: fetch_post
// expect: POST /submit
// expect: host: 127.0.0.1:PORT
// expect: content-type: application/json
// expect: x-trace: abc
// expect: accept: */*
// expect: user-agent: fish
// expect: content-length: 13
// expect: connection: keep-alive
// expect: body: {"name":"ok"}
// expect: empty post content-length: 0
// expect: own accept: text/plain
// A POST's body and headers as the server sees them: the caller's, then Host, Accept,
// User-Agent, Content-Length and Connection as fetch sets them, keeping the connection alive.
async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    let text = req.method + " " + req.path + "\n";
    req.headers.forEach((value: string, name: string) => { text = text + name + ": " + value + "\n"; });
    const body = await req.text();
    return new Response(text + "body: " + body);
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const url = "http://127.0.0.1:" + String(port) + "/submit";
  let h = new Headers();
  h.set("Content-Type", "application/json");
  h.set("X-Trace", "abc");
  h.set("Connection", "keep-alive");
  h.set("Content-Length", "999");
  const res = await fetch(url, { method: "POST", headers: h, body: JSON.stringify({ name: "ok" }) });
  const text = await res.text();
  console.log(text.replace(String(port), "PORT"));
  const empty = await fetch(url, { method: "POST" });
  const got = await empty.text();
  for (const line of got.split("\n")) if (line.startsWith("content-length")) console.log("empty post " + line);
  let own = new Headers();
  own.set("accept", "text/plain");
  const mine = await fetch(url, { headers: own });
  const back = await mine.text();
  for (const line of back.split("\n")) if (line.startsWith("accept")) console.log("own " + line);
}
// case: fetch_proxy
// expect: none: 200 direct GET http://127.0.0.1:PORT/a
// expect: proxy: GET http://127.0.0.1:PORT/a?b=1 HTTP/1.1 host=127.0.0.1:PORT auth=Basic dXNlcjpwYSBzcw==
// expect: http: 200 via proxy
// expect: proxy: GET http://example.test/c HTTP/1.1 host=example.test auth=-
// expect: lowercase first: 200 via proxy
// expect: proxy: CONNECT localhost:PORT HTTP/1.1 host=localhost:PORT auth=-
// expect: https: 200 tls GET https://localhost:PORT/d auth=-
// expect: proxy: CONNECT example.test:443 HTTP/1.1 host=example.test:443 auth=-
// expect: refused: the proxy refused a tunnel to example.test:443: HTTP/1.1 403 Forbidden
// expect: no_proxy: 200 tls GET https://localhost:PORT/g auth=-
// expect: proxy: GET http://localhost:PORT/f HTTP/1.1 host=localhost:PORT auth=-
// expect: port differs: 200 via proxy
// expect: proxy: GET http://127.0.0.1:PORT/h HTTP/1.1 host=127.0.0.1:PORT auth=-
// expect: other port: 200 via proxy
// expect: star: 200 direct GET http://127.0.0.1:PORT/i
// expect: https proxy: can't use the proxy 'https://127.0.0.1:PORT': only http: proxies are supported
// The environment's proxies: http_proxy, or HTTP_PROXY when it isn't set, sent each http: request
// with the whole URL and the Proxy-Authorization its user name and password make; HTTPS_PROXY
// tunnelling https: requests with CONNECT, and a refused tunnel failing; NO_PROXY's names, with a
// port when one is given, and "*" going direct; and an https: proxy refused.
import { readFileSync } from "node:fs";

declare function setenv(name: Ptr<u8>, value: Ptr<u8>, overwrite: i32): i32;
declare function unsetenv(name: Ptr<u8>): i32;

function env(name: string, value: string) {
  unsafe {
    if (value.length === 0) unsetenv(cString(name));
    else setenv(cString(name), cString(value), 1);
  }
}

async function pump(from: TcpStream, to: TcpStream): Promise<void> {
  try {
    while (true) {
      const got = await from.read(16384);
      if (got.length === 0) return;
      await to.write(got);
    }
  } catch (e) {
    return;
  }
}

// A proxy that answers a plain request itself, naming what it was asked, and opens a CONNECT
// tunnel to the TLS server at the port it was given, refusing one to any other host.
async function proxying(listener: TcpListener, tls: i64, ports: string[]): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      let got = "";
      while (!got.includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) break;
        got = got + new TextDecoder().decode(more);
      }
      const lines = got.split("\r\n");
      let auth = "-";
      let host = "-";
      for (const line of lines) {
        if (line.startsWith("proxy-authorization: ")) auth = line.slice(21);
        if (line.startsWith("host: ")) host = line.slice(6);
      }
      let said = lines[0] + " host=" + host + " auth=" + auth;
      for (const p of ports) said = said.replaceAll(p, "PORT");
      console.log("proxy: " + said);
      if (!lines[0].startsWith("CONNECT ")) {
        const text = "via proxy";
        await conn.write(new TextEncoder().encode("HTTP/1.1 200 OK\r\ncontent-length: " + String(text.length) + "\r\n\r\n" + text));
        continue;
      }
      if (!lines[0].startsWith("CONNECT localhost:")) {
        await conn.write(new TextEncoder().encode("HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\n\r\n"));
        continue;
      }
      const server = await TcpStream.connect("127.0.0.1", tls);
      await conn.write(new TextEncoder().encode("HTTP/1.1 200 Connection Established\r\n\r\n"));
      spawn(pump(conn.clone(), server.clone()));
      spawn(pump(server, conn));
    } catch (e) {
      continue;
    }
  }
}

async function show(what: string, url: string, init: RequestInit, ports: Ref<string[]>): Promise<void> {
  try {
    const res = await fetch(url, init);
    let text = await res.text();
    for (const p of ports) text = text.replaceAll(p, "PORT");
    console.log(what + ": " + String(res.status) + " " + text);
  } catch (e) {
    let said = e.message;
    for (const p of ports) said = said.replaceAll(p, "PORT");
    console.log(what + ": " + said);
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  for (const name of ["http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "no_proxy", "NO_PROXY"]) env(name, "");
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ plain: new Atomic(0), secure: new Atomic(0) });
  const seen = found.clone();
  const also = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.plain.store(info.port); } }, async (req: Request) => new Response("direct " + req.method + " " + req.url)));
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, onListen: (info: ServeInfo) => { also.secure.store(info.port); } }, async (req: Request) => new Response("tls " + req.method + " " + req.url + " auth=" + (req.headers.get("proxy-authorization") ?? "-"))));
  while (found.plain.load() === 0 || found.secure.load() === 0) await sleep(1);
  const plain = String(found.plain.load());
  const secure = String(found.secure.load());
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const proxy = "127.0.0.1:" + String(listener.port);
  const ports = [plain, secure, String(listener.port)];
  spawn(proxying(listener, found.secure.load(), ports.clone()));
  await show("none", "http://127.0.0.1:" + plain + "/a", {}, ports);
  env("HTTP_PROXY", "http://user:pa%20ss@" + proxy);
  await show("http", "http://127.0.0.1:" + plain + "/a?b=1#frag", {}, ports);
  env("http_proxy", proxy);
  await show("lowercase first", "http://example.test/c", {}, ports);
  env("HTTPS_PROXY", proxy);
  await show("https", "https://localhost:" + secure + "/d", { tls: { ca: ca } }, ports);
  await show("refused", "https://example.test/e", {}, ports);
  env("NO_PROXY", "example.test, .localhost:" + secure + ", 127.0.0.1:1");
  await show("no_proxy", "https://localhost:" + secure + "/g", { tls: { ca: ca } }, ports);
  await show("port differs", "http://localhost:" + plain + "/f", {}, ports);
  await show("other port", "http://127.0.0.1:" + plain + "/h", {}, ports);
  env("NO_PROXY", "*");
  await show("star", "http://127.0.0.1:" + plain + "/i", {}, ports);
  env("NO_PROXY", "");
  env("http_proxy", "https://" + proxy);
  await show("https proxy", "http://127.0.0.1:" + plain + "/j", {}, ports);
}
// case: fetch_redirect
// expect: get: 200 true http://127.0.0.1:PORT/b GET http://127.0.0.1:PORT/b body= type=- auth=-
// expect: 301 post: 200 true http://127.0.0.1:PORT/b GET http://127.0.0.1:PORT/b body= type=- auth=-
// expect: 302 post: 200 true http://127.0.0.1:PORT/b GET http://127.0.0.1:PORT/b body= type=- auth=-
// expect: 303 post: 200 true http://127.0.0.1:PORT/b GET http://127.0.0.1:PORT/b body= type=- auth=-
// expect: 307 post: 200 true http://127.0.0.1:PORT/b POST http://127.0.0.1:PORT/b body=q type=text/plain auth=-
// expect: 308 post: 200 true http://127.0.0.1:PORT/b POST http://127.0.0.1:PORT/b body=q type=text/plain auth=-
// expect: 301 put: 200 true http://127.0.0.1:PORT/b PUT http://127.0.0.1:PORT/b body=q type=text/plain auth=-
// expect: same origin: 200 true http://127.0.0.1:PORT/b GET http://127.0.0.1:PORT/b body= type=- auth=secret
// expect: other origin: 200 true http://localhost:PORT/b GET http://localhost:PORT/b body= type=- auth=-
// expect: relative: 200 true http://127.0.0.1:PORT/b?q=1 GET http://127.0.0.1:PORT/b?q=1 body= type=- auth=-
// expect: manual: 302 false http://127.0.0.1:PORT/a moved
// expect: error: can't fetch 'http://127.0.0.1:PORT/a': it redirected with a 302, and redirect is "error"
// expect: no location: 302 false http://127.0.0.1:PORT/nowhere none
// expect: loop: can't fetch 'http://127.0.0.1:PORT/loop': it redirected more than 20 times
// expect: ftp: can't fetch 'ftp://example.test/': only http: and https: URLs are supported
// expect: request: 302 false
// Redirects followed to the end, res.redirected and res.url saying so: a 301 or 302 to a POST and
// a 303 turn into a GET without the body, 307 and 308 keep both, Authorization goes only to the
// same origin, and a Location resolves against the URL it came from. redirect: "manual" returns
// the redirect, as does one with no Location, and "error", a loop and a scheme fetch can't speak
// fail.
async function show(what: string, url: string, init: RequestInit, port: string): Promise<void> {
  try {
    const res = await fetch(url, init);
    const text = await res.text();
    console.log(what + ": " + String(res.status) + " " + String(res.redirected) + " " + res.url.replace(port, "PORT") + " " + text);
  } catch (e) {
    if (e instanceof IoError) console.log(what + ": " + e.message.replaceAll(port, "PORT"));
    else console.log(what + ": aborted");
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const known = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const port = String(known.port.load());
    let to = "";
    let status = 302;
    if (req.path === "/a") to = "/b";
    else if (req.path === "/rel/x") to = "../b?q=1";
    else if (req.path === "/loop") to = "/loop";
    else if (req.path === "/far") to = "http://localhost:" + port + "/b";
    else if (req.path === "/ftp") to = "ftp://example.test/";
    else if (req.path === "/301" || req.path === "/302" || req.path === "/303" || req.path === "/307" || req.path === "/308") {
      to = "/b";
      status = parseInt(req.path.slice(1))!;
    }
    if (req.path === "/nowhere") return new Response("none", { status: 302 });
    if (to.length > 0) {
      let h = new Headers();
      h.set("location", to);
      return new Response("moved", { status: status, headers: h });
    }
    const body = await req.text();
    return new Response(req.method + " " + req.url.replace(port, "PORT") + " body=" + body + " type=" + (req.headers.get("content-type") ?? "-") + " auth=" + (req.headers.get("authorization") ?? "-"));
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  const base = "http://127.0.0.1:" + port;
  await show("get", base + "/a", {}, port);
  for (const code of ["301", "302", "303", "307", "308"]) {
    let h = new Headers();
    h.set("content-type", "text/plain");
    await show(code + " post", base + "/" + code, { method: "POST", headers: h, body: "q" }, port);
  }
  let typed = new Headers();
  typed.set("content-type", "text/plain");
  await show("301 put", base + "/301", { method: "PUT", headers: typed, body: "q" }, port);
  let same = new Headers();
  same.set("authorization", "secret");
  await show("same origin", base + "/a", { headers: same }, port);
  let other = new Headers();
  other.set("authorization", "secret");
  await show("other origin", base + "/far", { headers: other }, port);
  await show("relative", base + "/rel/x", {}, port);
  await show("manual", base + "/a", { redirect: "manual" }, port);
  await show("error", base + "/a", { redirect: "error" }, port);
  await show("no location", base + "/nowhere", {}, port);
  await show("loop", base + "/loop", {}, port);
  await show("ftp", base + "/ftp", {}, port);
  const req = new Request(base + "/a", { redirect: "manual" });
  const kept = await fetch(req);
  console.log("request: " + String(kept.status) + " " + String(kept.redirected));
}
// case: fetch_status
// expect: 404 false Not Found
// expect: 302 false /elsewhere
// A 404 resolves as a response, and with redirect: "manual" a redirect is returned with its
// Location, not followed.
async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/moved") {
      let h = new Headers();
      h.set("location", "/elsewhere");
      return new Response(null, { status: 302, headers: h });
    }
    return new Response("Not Found", { status: 404 });
  }));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  const missing = await fetch(base + "/nothing");
  const text = await missing.text();
  console.log(missing.status, missing.ok, text);
  const moved = await fetch(base + "/moved", { redirect: "manual" });
  console.log(moved.status, moved.ok, moved.headers.get("location"));
}
// case: fetch_unix
// expect: 200 POST http://example.test/data q
// expect: missing: ENOENT
// fetch with unix sends the request over a socket path, the URL's host in the Host header.
import { mkdtempSync, rmSync } from "node:fs";

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-unix-");
  const path = dir + "/f.sock";
  const state = shared({ ready: new Atomic(0) });
  const seen = state.clone();
  const ctl = new AbortController();
  const server = spawn(serve({ unix: path, signal: ctl.signal, onListen: (info: ServeInfo) => { seen.ready.store(1); } }, async (req: Request) => {
    const body = await req.text();
    return new Response(req.method + " " + req.url + " " + body);
  }));
  while (state.ready.load() === 0) await sleep(1);
  const res = await fetch("http://example.test/data", { method: "POST", body: "q", unix: path });
  const text = await res.text();
  console.log(res.status, text);
  try {
    const none = await fetch("http://example.test/", { unix: dir + "/none.sock" });
  } catch (e) {
    if (e instanceof IoError) console.log("missing: " + e.code);
    else console.log("aborted");
  }
  ctl.abort();
  const running = await server;
  await running.finished;
  rmSync(dir, { recursive: true });
}
// case: fetch_pool
// expect: /: conn 1 request 1
// expect: /: conn 1 request 2
// expect: /chunked: conn 1 request 3
// expect: /: conn 1 request 4
// expect: /close: conn 1 request 5
// expect: /: conn 2 request 1
// expect: /bye: conn 2 request 2
// expect: /: conn 3 request 1
// expect: /: conn 4 request 1 close
// expect: /: conn 3 request 2
// expect: /: conn 5 request 1
// Kept-alive connections: one reused across requests, a chunked body's trailers included, until
// a response says Connection: close; one the server closed while idle dropped for a new one;
// keepalive: false using a connection of its own and leaving the kept one; and a connection idle
// over 4 seconds not reused.
// A server that numbers its connections and each connection's requests, keeping a connection
// open until the client ends it, a request asks to close, or the path says to.
async function session(conn: TcpStream, n: i64): Promise<void> {
  let asked = 0;
  let buffer = "";
  try {
    while (true) {
      while (!buffer.includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) return;
        buffer = buffer + new TextDecoder().decode(more);
      }
      const end = buffer.indexOf("\r\n\r\n");
      const head = buffer.slice(0, end);
      buffer = buffer.slice(end + 4);
      asked++;
      const path = head.split(" ")[1];
      const closing = head.includes("connection: close");
      const text = "conn " + String(n) + " request " + String(asked) + (closing ? " close" : "");
      let reply = "";
      if (path === "/chunked") reply = "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n" + text.length.toString(16) + "\r\n" + text + "\r\n0\r\nx-trailer: 1\r\n\r\n";
      else if (path === "/close") reply = "HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: " + String(text.length) + "\r\n\r\n" + text;
      else reply = "HTTP/1.1 200 OK\r\ncontent-length: " + String(text.length) + "\r\n\r\n" + text;
      await conn.write(new TextEncoder().encode(reply));
      if (path === "/close" || path === "/bye" || closing) return;
    }
  } catch (e) {
    return;
  }
}

async function accepting(listener: TcpListener): Promise<void> {
  let n = 0;
  while (true) {
    try {
      const conn = await listener.accept();
      n++;
      spawn(session(conn, n));
    } catch (e) {
      return;
    }
  }
}

async function get(base: string, path: string, keep: boolean): Promise<void> throws IoError | AbortError {
  const res = await fetch(base + path, { keepalive: keep });
  const text = await res.text();
  console.log(path + ": " + text);
}

async function main(): Promise<void> throws IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const base = "http://127.0.0.1:" + String(listener.port);
  spawn(accepting(listener));
  await get(base, "/", true);
  await get(base, "/", true);
  await get(base, "/chunked", true);
  await get(base, "/", true);
  await get(base, "/close", true);
  await get(base, "/", true);
  await get(base, "/bye", true);
  await sleep(20);
  await get(base, "/", true);
  await get(base, "/", false);
  await get(base, "/", true);
  await sleep(4100);
  await get(base, "/", true);
}
