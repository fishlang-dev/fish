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
// expect: idn: can't fetch 'http://xn--/': it isn't a valid URL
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
  await attempt("idn", "http://xn--/", {}, port);
}
// case: fetch_framing_errors
// expect: bad method: can't fetch 'http://127.0.0.1:PORT/': 'G ET' isn't a method name
// expect: bad header: the response's headers are malformed
// expect: bad chunk crlf: the response's chunk of 5 bytes isn't followed by CR LF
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

async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const url = "http://127.0.0.1:" + String(port) + "/";
  try {
    const res = await fetch(url, { method: "G ET" });
    console.log("bad method: got", res.status);
  } catch (e) {
    if (e instanceof IoError) console.log("bad method: " + e.message.replace(String(port), "PORT"));
    else console.log("bad method: aborted");
  }
  spawn(answer(listener, [
    "HTTP/1.1 200 OK\r\nno-colon-here\r\n\r\n",
    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhelloXX0\r\n\r\n",
  ]));
  for (const what of ["bad header", "bad chunk crlf"]) {
    try {
      const res = await fetch(url);
      const text = await res.text();
      console.log(what + ": got", res.status, text);
    } catch (e) {
      if (e instanceof IoError) console.log(what + ": " + e.message);
      else console.log(what + ": aborted");
    }
  }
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
// expect: accept-encoding: gzip, deflate, br, zstd
// expect: accept: */*
// expect: user-agent: fish
// expect: content-length: 13
// expect: connection: keep-alive
// expect: body: {"name":"ok"}
// expect: empty post content-length: 0
// expect: own accept: text/plain
// expect: own accept-encoding: gzip, deflate, br, zstd
// A POST's body and headers as the server sees them: the caller's, then Host, Accept,
// User-Agent, Content-Length and Connection as fetch sets them, the codings it decodes, and the
// connection kept alive.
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
// expect: request: 302 false basic false
// expect: read: true
// expect: 307 stream: can't fetch 'http://127.0.0.1:PORT/307': it redirected with a 307, and its streamed body can't be sent again
// expect: 303 stream: 200 true http://127.0.0.1:PORT/b GET http://127.0.0.1:PORT/b body= type=- auth=-
// Redirects followed to the end, res.redirected and res.url saying so: a 301 or 302 to a POST and
// a 303 turn into a GET without the body, 307 and 308 keep both, Authorization goes only to the
// same origin, and a Location resolves against the URL it came from. redirect: "manual" returns
// the redirect, as does one with no Location, and "error", a loop and a scheme fetch can't speak
// fail, as does a 307 or 308 for a streamed body, which can't be sent twice; a 303 drops it.
async function* chunks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("s");
}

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
  console.log("request: " + String(kept.status) + " " + String(kept.redirected) + " " + kept.type + " " + String(kept.bodyUsed));
  await kept.text();
  console.log("read: " + String(kept.bodyUsed));
  await show("307 stream", base + "/307", { method: "POST", body: ReadableStream.from(chunks()) }, port);
  await show("303 stream", base + "/303", { method: "POST", body: ReadableStream.from(chunks()) }, port);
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
// case: fetch_compressed
// expect: gzip: hello hello hello null null
// expect: x-gzip: hello hello hello null null
// expect: deflate: hello hello hello null null
// expect: raw: hello hello hello null null
// expect: br: hello hello hello null null
// expect: zstd: hello hello hello null null
// expect: stacked: hello hello hello null null
// expect: unknown: lz4 abc
// expect: own: identity
// expect: empty head: 200 gzip 0
// expect: broken: can't decode the response's gzip body
// A coded body is decoded whatever coding the server chose, stacked codings last first, and its
// Content-Encoding and Content-Length go; an unknown coding is left as it came, and a caller's
// own Accept-Encoding is sent as given.
import { brotliCompressSync, deflateRawSync, deflateSync, gzipSync, zstdCompressSync } from "std:zlib";

function coded(path: string): Response {
  const text = "hello hello hello";
  let h = new Headers();
  try {
    let bytes = new TextEncoder().encode("abc");
    if (path === "/gzip" || path === "/x-gzip") bytes = gzipSync(text);
    else if (path === "/deflate") bytes = deflateSync(text);
    else if (path === "/raw") bytes = deflateRawSync(text);
    else if (path === "/br") bytes = brotliCompressSync(text);
    else if (path === "/zstd") bytes = zstdCompressSync(text);
    else if (path === "/stacked") bytes = gzipSync(brotliCompressSync(text));
    else if (path === "/broken") bytes = new TextEncoder().encode("not gzip");
    const named = path === "/raw" ? "deflate" : path === "/stacked" ? "br, gzip" : path === "/lz4" ? "lz4" : path === "/broken" ? "gzip" : path.slice(1);
    h.set("content-encoding", named);
    return new Response(bytes, { headers: h });
  } catch (e) {
    return new Response(e.message, { status: 500 });
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/echo") return new Response(req.headers.get("accept-encoding") ?? "none");
    if (req.method === "HEAD") return coded("/gzip");
    return coded(req.path);
  }));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  for (const path of ["gzip", "x-gzip", "deflate", "raw", "br", "zstd", "stacked"]) {
    const res = await fetch(base + "/" + path);
    const text = await res.text();
    console.log(path + ": " + text, res.headers.get("content-encoding"), res.headers.get("content-length"));
  }
  const lz4 = await fetch(base + "/lz4");
  const raw = await lz4.text();
  console.log("unknown:", lz4.headers.get("content-encoding"), raw);
  let own = new Headers();
  own.set("accept-encoding", "identity");
  const echo = await fetch(base + "/echo", { headers: own });
  const asked = await echo.text();
  console.log("own: " + asked);
  const head = await fetch(base + "/gzip", { method: "HEAD" });
  const none = await head.bytes();
  console.log("empty head:", head.status, head.headers.get("content-encoding"), none.length);
  try {
    await fetch(base + "/broken");
  } catch (e) {
    console.log("broken: " + e.message.split(":")[0]);
  }
}
// case: fetch_form
// expect: application/x-www-form-urlencoded;charset=UTF-8
// expect: a=1&b=x+y%26z
// expect: multipart true
// expect: name="Ada Lovelace"
// expect: note="one\r\ntwo"
// expect: say %22hi%22="q"
// expect: doc=notes.txt text/plain 5 hello
// expect: blob=b.bin application/octet-stream 3
// expect: own: text/plain
// expect: request: true
// URLSearchParams and FormData as bodies: each with its Content-Type, files and all, read back by
// the server's formData(); a caller's own Content-Type stands.
async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const type = req.headers.get("content-type") ?? "none";
    if (!type.startsWith("multipart/form-data")) {
      const text = await req.text();
      return new Response(type + "\n" + text);
    }
    try {
      const form = await req.formData();
      let out = "multipart " + (type.includes("boundary=----FishFormBoundary") ? "true" : "false");
      for (const [name, value] of form.entries()) {
        if (typeof value === "string") out = out + "\n" + name + "=" + JSON.stringify(value);
        else {
          const text = await value.text();
          out = out + "\n" + name + "=" + value.name + " " + value.type + " " + String(value.size) + (value.type === "text/plain" ? " " + text : "");
        }
      }
      return new Response(out);
    } catch (e) {
      return new Response("bad: " + e.message);
    }
  }));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load()) + "/";
  const pairs = await fetch(base, { method: "POST", body: new URLSearchParams([["a", "1"], ["b", "x y&z"]]) });
  console.log(await pairs.text());
  let form = new FormData();
  form.append("name", "Ada Lovelace");
  form.append("note", "one\ntwo");
  form.append("say \"hi\"", "q");
  form.append("doc", new File(["hello"], "notes.txt", { type: "text/plain" }));
  const raw: u8[] = [0, 1, 2];
  form.append("blob", new File([raw], "b.bin"));
  const sent = await fetch(base, { method: "POST", body: form });
  console.log(await sent.text());
  let own = new Headers();
  own.set("content-type", "text/plain");
  const typed = await fetch(base, { method: "POST", headers: own, body: new URLSearchParams("q=1") });
  const said = await typed.text();
  console.log("own: " + said.split("\n")[0]);
  let other = new FormData();
  other.append("k", "v");
  const req = new Request(base, { method: "POST", body: other });
  console.log("request:", (req.headers.get("content-type") ?? "").startsWith("multipart/form-data; boundary="));
}
// case: fetch_stream_upload
// expect: chunked true, length false
// expect: first chunk before the second was made true
// expect: body 5 hello 6  world true
// expect: 201 done
// A ReadableStream body goes out chunked as the stream gives it: the server sees the first chunk
// before the stream makes the second, which it only does once the server has the first.
async function* produce(gate: shared<{ go: Atomic<i64> }>): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("hello");
  while (gate.go.load() === 0) await sleep(1);
  yield new TextEncoder().encode(" world");
}

async function readUntil(conn: Ref<TcpStream>, got: string, wanted: string): Promise<string> throws IoError | AbortError {
  let text = got;
  while (!text.includes(wanted)) {
    const more = await conn.read(4096, AbortSignal.timeout(5000));
    if (more.length === 0) break;
    text = text + new TextDecoder().decode(more);
  }
  return text;
}

async function answer(listener: TcpListener, gate: shared<{ go: Atomic<i64> }>): Promise<void> {
  try {
    const conn = await listener.accept();
    const first = await readUntil(conn, "", "5\r\nhello\r\n");
    const early = gate.go.load() === 0;
    gate.go.store(1);
    const all = await readUntil(conn, first, "0\r\n\r\n");
    const at = all.indexOf("\r\n\r\n");
    const head = all.slice(0, at).toLowerCase();
    console.log("chunked " + String(head.includes("transfer-encoding: chunked")) + ", length " + String(head.includes("content-length")));
    console.log("first chunk before the second was made " + String(early));
    const body = all.slice(at + 4).split("\r\n");
    console.log("body " + body[0] + " " + body[1] + " " + body[2] + " " + body[3] + " " + String(body[4] === "0"));
    await conn.write(new TextEncoder().encode("HTTP/1.1 201 Created\r\ncontent-length: 4\r\nconnection: close\r\n\r\ndone"), AbortSignal.timeout(5000));
  } catch (e) {
    console.log("server: " + e.message);
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const gate = shared({ go: new Atomic(0) });
  spawn(answer(listener, gate.clone()));
  const res = await fetch("http://127.0.0.1:" + String(port) + "/up", { method: "POST", body: ReadableStream.from(produce(gate)), signal: AbortSignal.timeout(5000) });
  const text = await res.text();
  console.log(res.status, text);
}
// case: fetch_tls_options
// expect: unverified refused: true
// expect: insecure: 200 hi
// expect: insecure again: 200
// expect: half a pair: fetch's tls.cert and tls.key go together: give both for a client certificate
// expect: client certificate: 200
// expect: no client certificate refused: true
// stderr: warning: TLS certificate verification is off (tls.insecure), so any server can pose as the one a request names
// A server whose CA isn't given is refused unless tls.insecure says otherwise, which warns once
// a process; a client certificate and key answer a server asking for one, which refuses a client
// without. The mutual TLS server is openssl's s_server, trusting the client's self-signed cert.
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function opensslServer(port: i64, dir: string): Promise<void> {
  await spawnBlocking(() => spawnSync("openssl", ["s_server", "-accept", "127.0.0.1:" + String(port), "-cert", dir + "server.pem", "-key", dir + "server-key.pem", "-CAfile", dir + "client.pem", "-Verify", "1", "-verify_return_error", "-www", "-naccept", "2"], { timeout: 20000 }).pid);
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response("hi")));
  while (found.port.load() === 0) await sleep(1);
  const url = "https://localhost:" + String(found.port.load()) + "/";
  let refused = false;
  try {
    await fetch(url);
  } catch (e) {
    refused = e.message.includes("certificate verify failed");
  }
  console.log("unverified refused:", refused);
  const loose = await fetch(url, { tls: { insecure: true } });
  const said = await loose.text();
  console.log("insecure:", loose.status, said);
  const again = await fetch(url, { tls: { insecure: true } });
  console.log("insecure again:", again.status);
  const cert = readFileSync(dir + "client.pem", "utf8");
  const key = readFileSync(dir + "client-key.pem", "utf8");
  try {
    await fetch(url, { tls: { cert: cert.clone() } });
  } catch (e) {
    console.log("half a pair: " + e.message);
  }
  let port: i64 = 0;
  {
    const probe = await TcpListener.bind("127.0.0.1", 0);
    port = probe.port;
  }
  const server = spawn(opensslServer(port, dir));
  const mutual = "https://localhost:" + String(port) + "/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  for (let i = 0; i < 400; i++) {
    try {
      const res = await fetch(mutual, { tls: { ca: ca.clone(), cert: cert.clone(), key: key.clone() } });
      await res.bytes();
      console.log("client certificate:", res.status);
      break;
    } catch (e) {
      if (!e.message.includes("Connection refused")) {
        console.log("client certificate: " + e.message);
        break;
      }
      await sleep(25);
    }
  }
  let without = false;
  try {
    const res = await fetch(mutual, { tls: { ca: ca.clone() } });
    await res.bytes();
  } catch (e) {
    without = true;
  }
  console.log("no client certificate refused:", without);
  await server;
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
// case: fetch_resend
// expect: POST failed, sent 1
// expect: PATCH failed, sent 1
// expect: GET ok, sent 2
// expect: HEAD ok, sent 2
// expect: PUT ok, sent 2
// expect: DELETE ok, sent 2
// expect: GET /part failed, sent 1
// expect: POST after a failure ok, sent 1
// A kept connection the server closes instead of answering may have carried a request it acted on,
// so only an idempotent method is sent again, and none once part of an answer has come.
type Seen = { sent: Atomic<i64>; drop: Atomic<i64> };

async function session(conn: TcpStream, seen: shared<Seen>): Promise<void> {
  let buffer = "";
  try {
    while (true) {
      while (!buffer.includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) return;
        buffer = buffer + new TextDecoder().decode(more);
      }
      const path = buffer.split(" ")[1];
      buffer = "";
      if (path !== "/warm") seen.sent.add(1);
      if (path !== "/warm" && seen.drop.exchange(0) === 1) {
        if (path === "/part") await conn.write(new TextEncoder().encode("HTTP/1.1 200 OK\r\ncontent-"));
        return;
      }
      await conn.write(new TextEncoder().encode("HTTP/1.1 200 OK\r\ncontent-length: 0\r\n\r\n"));
    }
  } catch (e) {
    return;
  }
}

async function accepting(listener: TcpListener, seen: shared<Seen>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(session(conn, seen.clone()));
    } catch (e) {
      return;
    }
  }
}

async function send(url: string, method: string): Promise<string> {
  try {
    const res = await fetch(url, { method: method });
    return res.ok ? "ok" : "not ok";
  } catch (e) {
    return "failed";
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const seen = shared<Seen>({ sent: new Atomic(0), drop: new Atomic(0) });
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const base = "http://127.0.0.1:" + String(listener.port);
  spawn(accepting(listener, seen.clone()));
  for (const [method, path] of [["POST", "/"], ["PATCH", "/"], ["GET", "/"], ["HEAD", "/"], ["PUT", "/"], ["DELETE", "/"], ["GET", "/part"]]) {
    await fetch(base + "/warm");
    seen.sent.store(0);
    seen.drop.store(1);
    const said = await send(base + path, method);
    console.log(method + (path === "/" ? "" : " " + path), said + ", sent", seen.sent.load());
  }
  seen.sent.store(0);
  console.log("POST after a failure", await send(base + "/", "POST") + ", sent", seen.sent.load());
}
// case: fetch_pool_http10
// expect: HTTP/1.0: ok ok, connections 2
// expect: HTTP/1.0 connection: Keep-Alive: ok ok, connections 1
// expect: HTTP/1.1 connection: x, Close: ok ok, connections 2
// expect: HTTP/1.1 proxy-connection: CLOSE: ok ok, connections 2
// expect: HTTP/1.1: ok ok, connections 1
// An HTTP/1.0 server that doesn't say keep-alive closes some time after its answer, so its
// connection isn't kept for the next request, nor one a Connection header lists close for.
async function session(conn: TcpStream, version: string, field: string): Promise<void> {
  let buffer = "";
  try {
    while (true) {
      while (!buffer.includes("\r\n\r\npay")) {
        const more = await conn.read(4096);
        if (more.length === 0) return;
        buffer = buffer + new TextDecoder().decode(more);
      }
      buffer = "";
      await conn.write(new TextEncoder().encode(version + " 200 OK\r\n" + (field === "" ? "" : field + "\r\n") + "content-length: 2\r\n\r\nok"));
      if (field.toLowerCase().includes("close") || (version === "HTTP/1.0" && field === "")) {
        await sleep(20);
        return;
      }
    }
  } catch (e) {
    return;
  }
}

async function accepting(listener: TcpListener, conns: shared<{ n: Atomic<i64> }>, version: string, field: string): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      conns.n.add(1);
      spawn(session(conn, version.clone(), field.clone()));
    } catch (e) {
      return;
    }
  }
}

async function post(url: string): Promise<string> {
  try {
    const res = await fetch(url, { method: "POST", body: "pay" });
    return await res.text();
  } catch (e) {
    return e.message;
  }
}

async function main(): Promise<void> throws IoError {
  for (const [version, field] of [["HTTP/1.0", ""], ["HTTP/1.0", "connection: Keep-Alive"], ["HTTP/1.1", "connection: x, Close"], ["HTTP/1.1", "proxy-connection: CLOSE"], ["HTTP/1.1", ""]]) {
    const conns = shared({ n: new Atomic(0) });
    const listener = await TcpListener.bind("127.0.0.1", 0);
    const url = "http://127.0.0.1:" + String(listener.port) + "/";
    spawn(accepting(listener, conns.clone(), version.clone(), field.clone()));
    const one = await post(url.clone());
    const two = await post(url);
    console.log(version + (field === "" ? "" : " " + field) + ": " + one, two + ", connections", conns.n.load());
  }
}
// case: fetch_credentials_pool_and_limits
// Cross-origin redirects strip Authorization, Cookie and Proxy-Authorization while same-origin
// keeps them; proxy credentials stay off HTTPS origins; an insecure TLS connection is never
// reused by a checked fetch; NO_PROXY matches at a dot boundary; 20 redirects succeed and 21 fail;
// and a truncated gzip body fails.
// expect: cross-origin auth=- cookie=- pauth=- keep=yes
// expect: same-origin auth=Bearer tok cookie=sid=1
// expect: https-proxy origin-pauth=-
// expect: tls-insecure 200 tls-checked-failed true
// expect: no-proxy-dot-boundary via-proxy
// expect: redirects-20 200 redirects-21-failed true
// expect: gzip-truncated-failed true
import { readFileSync } from "node:fs";

declare function setenv(name: Ptr<u8>, value: Ptr<u8>, overwrite: i32): i32;
declare function unsetenv(name: Ptr<u8>): i32;

function env(name: string, value: string) {
  unsafe {
    if (value.length === 0) unsetenv(cString(name));
    else setenv(cString(name), cString(value), 1);
  }
}

async function runProxy(listener: TcpListener, tlsPort: i64): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(async () => {
        try {
          let buf = "";
          while (!buf.includes("\r\n\r\n")) {
            const more = await conn.read(4096);
            if (more.length === 0) return;
            buf = buf + new TextDecoder().decode(more);
          }
          const line = buf.split("\r\n")[0]!;
          if (line.startsWith("CONNECT ")) {
            const up = await TcpStream.connect("127.0.0.1", tlsPort);
            await conn.write(new TextEncoder().encode("HTTP/1.1 200 Connection Established\r\n\r\n"));
            const c1 = conn.clone();
            const u1 = up.clone();
            spawn(async () => {
              try {
                while (true) {
                  const d = await c1.read(4096);
                  if (d.length === 0) break;
                  await u1.write(d);
                }
              } catch (_e) {}
              u1.shutdown("write");
            });
            try {
              while (true) {
                const d = await up.read(4096);
                if (d.length === 0) break;
                await conn.write(d);
              }
            } catch (_e) {}
            conn.shutdown("write");
            return;
          }
          await conn.write(new TextEncoder().encode("HTTP/1.1 200 OK\r\nContent-Length: 9\r\nConnection: close\r\n\r\nvia-proxy"));
        } catch (_e) {}
      });
    } catch (_e) {
      return;
    }
  }
}

async function runTruncatedGzip(listener: TcpListener): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      let buf = "";
      while (!buf.includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) break;
        buf = buf + new TextDecoder().decode(more);
      }
      const head = new TextEncoder().encode("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 100\r\nConnection: close\r\n\r\n");
      let out: u8[] = [];
      for (const b of head) out.push(b);
      for (const b of [0x1f as u8, 0x8b as u8, 0x08 as u8, 0x00 as u8]) out.push(b);
      await conn.write(out);
      conn.shutdown("both");
    } catch (_e) {
      return;
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  for (const k of ["http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "no_proxy", "NO_PROXY"]) env(k, "");

  // Target origin B for cross-origin redirect.
  const bPort = shared({ p: new Atomic(0) });
  const bSeen = bPort.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { bSeen.p.store(info.port); } }, async (req: Request) => {
    return new Response(
      "auth=" + (req.headers.get("authorization") ?? "-") +
      " cookie=" + (req.headers.get("cookie") ?? "-") +
      " pauth=" + (req.headers.get("proxy-authorization") ?? "-") +
      " keep=" + (req.headers.get("x-keep") ?? "-"),
    );
  }));
  while (bPort.p.load() === 0) await sleep(1);

  // Origin A for redirects (cross-origin, same-origin, and redirect count limit).
  const aPort = shared({ p: new Atomic(0) });
  const aSeen = aPort.clone();
  const bTarget = `http://127.0.0.1:${bPort.p.load()}/landed`;
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { aSeen.p.store(info.port); } }, async (req: Request) => {
    if (req.path === "/cross") {
      let res = new Response(null, { status: 302 });
      res.headers.set("location", bTarget.clone());
      return res;
    }
    if (req.path === "/same-start") {
      let res = new Response(null, { status: 302 });
      res.headers.set("location", "/same-end");
      return res;
    }
    if (req.path === "/same-end") {
      return new Response("auth=" + (req.headers.get("authorization") ?? "-") + " cookie=" + (req.headers.get("cookie") ?? "-"));
    }
    if (req.path.startsWith("/hop/")) {
      const n = parseInt(req.path.slice(5)) ?? 0;
      if (n <= 0) return new Response("done");
      let res = new Response(null, { status: 302 });
      res.headers.set("location", "/hop/" + String(n - 1));
      return res;
    }
    return new Response("ok");
  }));
  while (aPort.p.load() === 0) await sleep(1);

  const aBase = `http://127.0.0.1:${aPort.p.load()}`;
  const crossRes = await fetch(aBase + "/cross", {
    headers: { authorization: "Bearer tok", cookie: "sid=1", "proxy-authorization": "Basic abc", "x-keep": "yes" },
  });
  console.log("cross-origin", await crossRes.text());

  const sameRes = await fetch(aBase + "/same-start", {
    headers: { authorization: "Bearer tok", cookie: "sid=1" },
  });
  console.log("same-origin", await sameRes.text());

  // HTTPS server with self-signed fixture cert.
  const dir = "tests/fixtures/tls/";
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  const tlsPort = shared({ p: new Atomic(0) });
  const tlsSeen = tlsPort.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, onListen: (info: ServeInfo) => { tlsSeen.p.store(info.port); } }, async (req: Request) => {
    return new Response("origin-pauth=" + (req.headers.get("proxy-authorization") ?? "-"));
  }));
  while (tlsPort.p.load() === 0) await sleep(1);

  // Proxy with credentials: HTTPS origin must not see Proxy-Authorization.
  const proxyListener = await TcpListener.bind("127.0.0.1", 0);
  const proxyAddr = "127.0.0.1:" + String(proxyListener.port);
  spawn(runProxy(proxyListener, tlsPort.p.load()));
  env("HTTPS_PROXY", "http://user:pass@" + proxyAddr);
  const httpsRes = await fetch(`https://localhost:${tlsPort.p.load()}/p`, { tls: { insecure: true } });
  console.log("https-proxy", await httpsRes.text());
  env("HTTPS_PROXY", "");

  // Insecure TLS connection pooled must never be reused by a checked fetch.
  const httpsUrl = `https://localhost:${tlsPort.p.load()}/tls`;
  const rInsecure = await fetch(httpsUrl.clone(), { tls: { insecure: true }, keepalive: true });
  let checkedFailed = false;
  try {
    await fetch(httpsUrl, { keepalive: true });
  } catch (_e) {
    checkedFailed = true;
  }
  console.log("tls-insecure", rInsecure.status, "tls-checked-failed", checkedFailed);

  // NO_PROXY matches at a dot boundary, so "notexample.test" still goes through the proxy.
  env("HTTP_PROXY", "http://" + proxyAddr);
  env("NO_PROXY", "example.test");
  const npRes = await fetch("http://notexample.test/x");
  console.log("no-proxy-dot-boundary", await npRes.text());
  env("HTTP_PROXY", "");
  env("NO_PROXY", "");

  // Redirect limit: 20 succeeds, 21 fails.
  const r20 = await fetch(aBase + "/hop/20");
  let r21Failed = false;
  try {
    await fetch(aBase + "/hop/21");
  } catch (e) {
    r21Failed = e.message.includes("more than 20 times");
  }
  console.log("redirects-20", r20.status, "redirects-21-failed", r21Failed);

  // Truncated gzip body fails.
  const gzListener = await TcpListener.bind("127.0.0.1", 0);
  const gzPort = gzListener.port;
  spawn(runTruncatedGzip(gzListener));
  let gzFailed = false;
  try {
    await fetch(`http://127.0.0.1:${gzPort}/gz`);
  } catch (_e) {
    gzFailed = true;
  }
  console.log("gzip-truncated-failed", gzFailed);
}
