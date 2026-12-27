// case: static_files_serve
// expect: /assets/a.txt 200 text/plain; charset=utf-8 hello
// expect: /assets/docs 200 text/html; charset=utf-8 <p>docs</p>
// expect: /assets/docs/ 200 text/html; charset=utf-8 <p>docs</p>
// expect: /assets/app.JS 200 text/javascript; charset=utf-8 run()
// expect: /assets/pic.png 200 image/png 4 bytes
// expect: /assets/data.bin 200 application/octet-stream 4 bytes
// expect: /assets/inner 200 text/plain; charset=utf-8 hello
// expect: /assets/caf%C3%A9.txt 200 text/plain; charset=utf-8 café
// expect: /relative/a.txt 200 text/plain; charset=utf-8 hello
// expect: /linked/a.txt 200 text/plain; charset=utf-8 hello
// expect: / 200 text/html; charset=utf-8 home
// expect: weak etag true last-modified true
// expect: if-none-match 304 0 bytes, same etag true
// expect: if-none-match list 304
// expect: if-none-match star 304
// expect: if-none-match other 200
// A directory's files are served with a type from the extension, a weak ETag and Last-Modified,
// index.html for a directory, a 304 for a matching If-None-Match, from a root given relative to
// the working directory or through a symlink.
import { mkdtempSync, writeFileSync, rmSync, realpathSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { relative } from "node:path";

async function get(port: i64, path: string, tag: string): Promise<Response> throws IoError | AbortError {
  let headers = new Headers();
  if (tag !== "") headers.set("if-none-match", tag);
  const res = await fetch("http://127.0.0.1:" + String(port) + path, { headers: headers });
  return res;
}

async function show(port: i64, path: string): Promise<void> throws IoError | AbortError {
  const res = await get(port, path, "");
  const type = res.headers.get("content-type") ?? "-";
  const binary = !type.includes("charset");
  const body = await res.bytes();
  const bytes = body.length;
  const text = new TextDecoder().decode(body);
  console.log(path, res.status, type, binary ? String(bytes) + " bytes" : text);
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-");
  spawnSync("mkdir", ["-p", dir + "/public/docs", dir + "/home"]);
  writeFileSync(dir + "/public/a.txt", "hello");
  writeFileSync(dir + "/public/docs/index.html", "<p>docs</p>");
  writeFileSync(dir + "/public/app.JS", "run()");
  writeFileSync(dir + "/public/pic.png", [137, 80, 78, 71]);
  writeFileSync(dir + "/public/data.bin", [0, 1, 2, 255]);
  writeFileSync(dir + "/public/café.txt", "café");
  writeFileSync(dir + "/home/index.html", "home");
  spawnSync("ln", ["-s", "a.txt", dir + "/public/inner"]);
  spawnSync("ln", ["-s", "public", dir + "/rootlink"]);
  let app = new Router();
  app.static("/assets", dir + "/public");
  app.static("relative/", relative(realpathSync("."), dir + "/public"));
  app.static("/linked", dir + "/rootlink");
  app.static("/", dir + "/home");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  for (const path of ["/assets/a.txt", "/assets/docs", "/assets/docs/", "/assets/app.JS", "/assets/pic.png", "/assets/data.bin", "/assets/inner", "/assets/caf%C3%A9.txt", "/relative/a.txt", "/linked/a.txt", "/"]) {
    await show(port, path);
  }
  const first = await get(port, "/assets/a.txt", "");
  const tag = first.headers.get("etag") ?? "";
  const modified = first.headers.get("last-modified") ?? "";
  console.log("weak etag", tag.startsWith("W/\"") && tag.endsWith("\""), "last-modified", modified.endsWith(" GMT"));
  const again = await get(port, "/assets/a.txt", tag);
  const unsent = await again.bytes();
  console.log("if-none-match", again.status, unsent.length, "bytes, same etag", again.headers.get("etag") === tag);
  const listed = await get(port, "/assets/a.txt", "\"other\", " + tag.slice(2));
  console.log("if-none-match list", listed.status);
  const star = await get(port, "/assets/a.txt", "*");
  console.log("if-none-match star", star.status);
  const other = await get(port, "/assets/a.txt", "W/\"0-0\"");
  console.log("if-none-match other", other.status);
  rmSync(dir, { recursive: true });
}
// case: static_files_refused
// expect: GET /assets/a.txt 200
// expect: GET /assets/../secret 404
// expect: GET /assets/%2e%2e/secret 404
// expect: GET /assets/..%2fsecret 404
// expect: GET /assets/%2E%2E%2Fsecret 404
// expect: GET /assets/sub/..%2f..%2fsecret 404
// expect: GET /assets/..%5csecret 404
// expect: GET /assets/..\secret 404
// expect: GET /assets/a.txt%00.png 404
// expect: GET /assets/%2fetc%2fpasswd 404
// expect: GET /assets//etc/passwd 404
// expect: GET /assets/%zz 404
// expect: GET /assets/.env 404
// expect: GET /assets/sub/.hidden 404
// expect: GET /assets/info 404
// expect: GET /assets/git/config 404
// expect: GET /assets/out 404
// expect: GET /assets/escape/secret 404
// expect: GET /assets/sub 404
// expect: GET /assets/ 404
// expect: GET /assets/fifo 404
// expect: GET /assets/a.txt/ 404
// expect: GET /assets/outdex 404
// expect: GET /assets/outdex/ 404
// expect: GET /pub/sib 404
// expect: GET /pub/own.txt 200
// expect: GET /ASSETS/a.txt 404
// expect: GET /assetsx/a.txt 404
// expect: GET /missing/a.txt 404
// expect: POST /assets/a.txt 404
// Nothing outside the root is served, however the path is spelled: dot segments, encoded and
// Windows-style separators, NUL, empty segments, hidden files, symlinks leading out or to a
// hidden file or directory, a directory
// with no index.html, which is never listed, a file that isn't a regular one, a file named with a
// trailing slash, an index.html linking out, or a link into a sibling whose name starts with the
// root's. Each is a 404, so a refusal doesn't say whether the file exists. Requests are written
// raw, so no client cleans the path first.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function ask(port: i64, method: string, target: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(2000));
  await conn.write(new TextEncoder().encode(method + " " + target + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"), AbortSignal.timeout(2000));
  let got: u8[] = [];
  while (true) {
    const more = await conn.read(4096, AbortSignal.timeout(2000));
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  const text = new TextDecoder().decode(got);
  return text.split("\r\n")[0].split(" ")[1];
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-");
  spawnSync("mkdir", ["-p", dir + "/public/sub"]);
  writeFileSync(dir + "/public/a.txt", "hello");
  writeFileSync(dir + "/public/.env", "KEY=1");
  writeFileSync(dir + "/public/sub/.hidden", "hidden");
  writeFileSync(dir + "/secret", "secret");
  spawnSync("mkdir", ["-p", dir + "/public/.git"]);
  writeFileSync(dir + "/public/.git/config", "config");
  spawnSync("ln", ["-s", ".env", dir + "/public/info"]);
  spawnSync("ln", ["-s", ".git", dir + "/public/git"]);
  spawnSync("ln", ["-s", "../secret", dir + "/public/out"]);
  spawnSync("ln", ["-s", "..", dir + "/public/escape"]);
  spawnSync("mkfifo", [dir + "/public/fifo"]);
  spawnSync("mkdir", ["-p", dir + "/public/outdex", dir + "/pub"]);
  spawnSync("ln", ["-s", "../../secret", dir + "/public/outdex/index.html"]);
  writeFileSync(dir + "/pub/own.txt", "own");
  spawnSync("ln", ["-s", "../public/a.txt", dir + "/pub/sib"]);
  let app = new Router();
  app.static("/assets", dir + "/public");
  app.static("/pub", dir + "/pub");
  app.static("/missing", dir + "/nowhere");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const targets = ["/assets/a.txt", "/assets/../secret", "/assets/%2e%2e/secret", "/assets/..%2fsecret", "/assets/%2E%2E%2Fsecret", "/assets/sub/..%2f..%2fsecret", "/assets/..%5csecret", "/assets/..\\secret", "/assets/a.txt%00.png", "/assets/%2fetc%2fpasswd", "/assets//etc/passwd", "/assets/%zz", "/assets/.env", "/assets/sub/.hidden", "/assets/info", "/assets/git/config", "/assets/out", "/assets/escape/secret", "/assets/sub", "/assets/", "/assets/fifo", "/assets/a.txt/", "/assets/outdex", "/assets/outdex/", "/pub/sib", "/pub/own.txt", "/ASSETS/a.txt", "/assetsx/a.txt", "/missing/a.txt"];
  for (const target of targets) {
    const status = await ask(port, "GET", target);
    console.log("GET", target, status);
  }
  const posted = await ask(port, "POST", "/assets/a.txt");
  console.log("POST /assets/a.txt", posted);
  rmSync(dir, { recursive: true });
}
// case: static_files_handle
// expect: 404 Not Found
// expect: 404 Not Found
// expect: 404 Not Found
// A request handed to the router directly, with no URL parser cleaning its path, is refused the
// same way.
async function main(): Promise<void> {
  let app = new Router();
  app.static("/assets", "/");
  for (const path of ["/assets/../etc/passwd", "/assets/%2e%2e/etc/passwd", "/assets/a/..%2f..%2fetc%2fpasswd"]) {
    let req = new Request("http://h/");
    req.path = path;
    const res = await app.handle(req);
    const body = await res.text();
    console.log(res.status, body.trim());
  }
}
// case: static_files_head
// expect: HTTP/1.1 200 OK
// expect: content-type: text/plain; charset=utf-8
// expect: content-length: 5
// expect: etag true
// expect: body 0
// A HEAD request gets a GET's headers and no body.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-");
  writeFileSync(dir + "/a.txt", "hello");
  let app = new Router();
  app.static("/", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const conn = await TcpStream.connect("127.0.0.1", found.port.load(), AbortSignal.timeout(2000));
  await conn.write(new TextEncoder().encode("HEAD /a.txt HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"), AbortSignal.timeout(2000));
  let got: u8[] = [];
  while (true) {
    const more = await conn.read(4096, AbortSignal.timeout(2000));
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  const parts = new TextDecoder().decode(got).split("\r\n\r\n");
  const lines = parts[0].split("\r\n");
  console.log(lines[0]);
  for (const line of lines) {
    if (line.startsWith("content-length") || line.startsWith("content-type")) console.log(line);
  }
  console.log("etag", lines.some((l) => l.startsWith("etag: W/")));
  console.log("body", parts[1].length);
  rmSync(dir, { recursive: true });
}
// case: static_files_fall_through
// expect: /api 200 api
// expect: /a.txt 200 file
// expect: /.env 200 route .env
// expect: /old 200 api
// expect: /..%2fsecret 404 Not Found
// expect: /missing 404 Not Found
// expect: /a.txt/ 404 Not Found
// expect: HEAD /api 200 api
// A static route finding no file passes the request on to the routes after it, so one registered
// first at '/' hides nothing. A refused path is passed on just as a missing file is, so neither
// says which it was.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";

async function show(app: Ref<Router>, method: string, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method: method }));
  const body = await res.text();
  console.log(method === "GET" ? path : method + " " + path, res.status, body.trim());
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-static-");
  writeFileSync(dir + "/a.txt", "file");
  writeFileSync(dir + "/.env", "KEY=1");
  let app = new Router();
  app.use(async (req, next) => {
    let moved = req;
    if (moved.path === "/old") moved.path = "/api";
    const res = await next(moved);
    return res;
  });
  app.static("/", dir);
  app.get("/api", async (req) => new Response("api"));
  app.get("/.env", async (req) => new Response("route .env"));
  for (const path of ["/api", "/a.txt", "/.env", "/old", "/..%2fsecret", "/missing", "/a.txt/"]) await show(app, "GET", path);
  await show(app, "HEAD", "/api");
  rmSync(dir, { recursive: true });
}
// case: static_files_options
// expect: /a.txt 200 public, max-age=3600 hello
// expect: /docs 200 public, max-age=3600 <p>docs</p>
// expect: /app/users/7 200 public, max-age=3600 <main>app</main>
// expect: /.env 200 public, max-age=3600 <main>app</main>
// expect: /docs/index.html 404 - Not Found
// expect: since same 304 public, max-age=3600
// expect: since later 304
// expect: since earlier 200
// expect: since unreadable 200
// expect: etag wins over since 200
// expect: plain index 200 home
// expect: missing fallback 404
// Router.static's options add Cache-Control, name a directory's index file, and serve a fallback
// file for any path no file answers; If-Modified-Since gives a 304 when the file is no newer, but
// only without an If-None-Match.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function get(app: Ref<Router>, path: string, name: string, value: string): Promise<Response> {
  let headers = new Headers();
  if (name !== "") headers.set(name, value);
  const res = await app.handle(new Request("http://h" + path, { headers: headers }));
  return res;
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-options-");
  spawnSync("mkdir", ["-p", dir + "/public/docs", dir + "/home"]);
  writeFileSync(dir + "/public/a.txt", "hello");
  writeFileSync(dir + "/public/docs/index.htm", "<p>docs</p>");
  writeFileSync(dir + "/public/shell.html", "<main>app</main>");
  writeFileSync(dir + "/home/index.html", "home");
  let app = new Router();
  app.static("/", dir + "/public", { cacheControl: "public, max-age=3600", index: "index.htm", fallback: "/shell.html" });
  for (const path of ["/a.txt", "/docs", "/app/users/7", "/.env"]) {
    const res = await get(app, path, "", "");
    const body = await res.text();
    console.log(path, res.status, res.headers.get("cache-control") ?? "-", body.trim());
  }
  let strict = new Router();
  strict.static("/", dir + "/public", { index: "index.htm" });
  const missing = await get(strict, "/docs/index.html", "", "");
  const why = await missing.text();
  console.log("/docs/index.html", missing.status, missing.headers.get("cache-control") ?? "-", why.trim());
  const first = await get(app, "/a.txt", "", "");
  const modified = first.headers.get("last-modified") ?? "";
  const same = await get(app, "/a.txt", "if-modified-since", modified);
  console.log("since same", same.status, same.headers.get("cache-control") ?? "-");
  const later = await get(app, "/a.txt", "if-modified-since", "Fri, 01 Jan 2100 00:00:00 GMT");
  console.log("since later", later.status);
  const earlier = await get(app, "/a.txt", "if-modified-since", "Thu, 01 Jan 1970 00:00:00 GMT");
  console.log("since earlier", earlier.status);
  const unreadable = await get(app, "/a.txt", "if-modified-since", "yesterday");
  console.log("since unreadable", unreadable.status);
  let both = new Headers();
  both.set("if-none-match", "W/\"0-0\"");
  both.set("if-modified-since", "Fri, 01 Jan 2100 00:00:00 GMT");
  const tagged = await app.handle(new Request("http://h/a.txt", { headers: both }));
  console.log("etag wins over since", tagged.status);
  let plain = new Router();
  plain.static("/", dir + "/home");
  const home = await get(plain, "/", "", "");
  const text = await home.text();
  console.log("plain index", home.status, text);
  let lost = new Router();
  lost.static("/", dir + "/public", { fallback: "nowhere.html" });
  const none = await get(lost, "/nothing", "", "");
  console.log("missing fallback", none.status);
  rmSync(dir, { recursive: true });
}
// case: static_files_range
// expect: whole 200 - [0123456789]
// expect: bytes=2-4 206 bytes 2-4/10 [234]
// expect: bytes=7- 206 bytes 7-9/10 [789]
// expect: bytes=-3 206 bytes 7-9/10 [789]
// expect: bytes=8-100 206 bytes 8-9/10 [89]
// expect: bytes=10- 416 bytes */10 []
// expect: bytes=0-1,3-4 200 - [0123456789]
// expect: items=0-1 200 - [0123456789]
// expect: accept-ranges bytes
// expect: if-range date 206 bytes 2-4/10 [234]
// expect: if-range weak etag 200 - [0123456789]
// expect: head 200 -
// expect: handler body 206 bytes 1-2/5 [el]
// expect: streamed body 200 - [hello]
// A GET's single bytes Range gets a 206 or a 416 for a static file and for any buffered body;
// several ranges, another unit, an If-Range not naming the file, a HEAD and a streamed body get
// the whole response.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function show(label: string, port: i64, path: string, names: string[], values: string[]): Promise<void> throws IoError | AbortError {
  let headers = new Headers();
  for (let i: usize = 0; i < names.length; i++) headers.set(names[i], values[i]);
  const res = await fetch("http://127.0.0.1:" + String(port) + path, { headers: headers });
  const body = await res.text();
  console.log(label, res.status, res.headers.get("content-range") ?? "-", "[" + body + "]");
}

async function* pieces(): AsyncGenerator<string> {
  yield "hel";
  yield "lo";
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-range-");
  writeFileSync(dir + "/digits.txt", "0123456789");
  let app = new Router();
  app.static("/files", dir);
  app.get("/hello", async (req: Request) => new Response("hello"));
  app.get("/streamed", async (req: Request) => new Response(pieces()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  await show("whole", port, "/files/digits.txt", [], []);
  for (const range of ["bytes=2-4", "bytes=7-", "bytes=-3", "bytes=8-100", "bytes=10-", "bytes=0-1,3-4", "items=0-1"]) {
    await show(range, port, "/files/digits.txt", ["range"], [range]);
  }
  const first = await fetch("http://127.0.0.1:" + String(port) + "/files/digits.txt");
  const modified = first.headers.get("last-modified") ?? "";
  const tag = first.headers.get("etag") ?? "";
  console.log("accept-ranges", first.headers.get("accept-ranges") ?? "-");
  await show("if-range date", port, "/files/digits.txt", ["range", "if-range"], ["bytes=2-4", modified]);
  await show("if-range weak etag", port, "/files/digits.txt", ["range", "if-range"], ["bytes=2-4", tag]);
  let asked = new Headers();
  asked.set("range", "bytes=2-4");
  const head = await fetch("http://127.0.0.1:" + String(port) + "/files/digits.txt", { method: "HEAD", headers: asked });
  console.log("head", head.status, head.headers.get("content-range") ?? "-");
  await show("handler body", port, "/hello", ["range"], ["bytes=1-2"]);
  await show("streamed body", port, "/streamed", ["range"], ["bytes=1-2"]);
  rmSync(dir, { recursive: true });
}

// case: static_files_large
// expect: get 200 20000000 same true
// expect: range 206 bytes 262140-600000/20000000 same true
// expect: suffix 206 same true
// expect: head 200 content-length: 20000000 body 0
// expect: read twice true true
// expect: clone true true
// A file larger than one piece is sent from the disk a piece at a time, with the headers of one sent
// whole. Middleware reading or cloning the response leaves its body to be sent.
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";

function same(a: Ref<u8[]>, b: Ref<u8[]>, from: usize): boolean {
  for (let i: usize = 0; i < a.length; i++)
    if (a[i] !== b[from + i]) return false;
  return true;
}

async function get(
  port: i64,
  range: string,
): Promise<Response> throws IoError | AbortError {
  let headers = new Headers();
  if (range !== "") headers.set("range", range);
  const res = await fetch(
    "http://127.0.0.1:" + String(port) + "/files/big.bin",
    { headers: headers },
  );
  return res;
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-large-");
  let bytes: u8[] = new Array(20000000).fill(0 as u8);
  for (let i: usize = 0; i < bytes.length; i++)
    bytes[i] = ((i * 31 + i / 256) % 251) as u8;
  writeFileSync(dir + "/big.bin", bytes.clone());
  let app = new Router();
  app.static("/files", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const whole = await get(port, "");
  const all = await whole.bytes();
  console.log(
    "get",
    whole.status,
    whole.headers.get("content-length") ?? "-",
    "same",
    all.length === bytes.length && same(all, bytes, 0),
  );
  const part = await get(port, "bytes=262140-600000");
  const some = await part.bytes();
  console.log(
    "range",
    part.status,
    part.headers.get("content-range") ?? "-",
    "same",
    some.length === 337861 && same(some, bytes, 262140),
  );
  const last = await get(port, "bytes=-300000");
  const tail = await last.bytes();
  console.log(
    "suffix",
    last.status,
    "same",
    tail.length === 300000 && same(tail, bytes, 19700000),
  );
  const conn = await TcpStream.connect(
    "127.0.0.1",
    port,
    AbortSignal.timeout(2000),
  );
  await conn.write(
    new TextEncoder().encode(
      "HEAD /files/big.bin HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n",
    ),
    AbortSignal.timeout(2000),
  );
  let got: u8[] = [];
  while (true) {
    const more = await conn.read(4096, AbortSignal.timeout(5000));
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  const parts = new TextDecoder().decode(got).split("\r\n\r\n");
  const lines = parts[0].split("\r\n");
  console.log(
    "head",
    lines[0].split(" ")[1],
    lines.filter((l) => l.startsWith("content-length")).join(),
    "body",
    parts[1].length,
  );
  let direct = new Router();
  direct.static("/files", dir);
  const res = await direct.handle(new Request("http://h/files/big.bin"));
  const copy = res.clone();
  const once = await res.bytes();
  const twice = await res.bytes();
  console.log(
    "read twice",
    same(once, bytes, 0) && once.length === bytes.length,
    twice.length === bytes.length,
  );
  rmSync(dir, { recursive: true });
  const copied = await copy.bytes();
  console.log("clone", copied.length === bytes.length, same(copied, bytes, 0));
}

// case: static_files_cut_short
// expect: truncated: promised 20000000, got fewer true
// expect: replaced: promised 20000000, got 20000000, old true
// expect: grown: promised 20000000, got 20000000, old true
// A file truncated while it is sent ends the connection short of its Content-Length, so the client
// can tell; one replaced or appended to is sent as it was opened.
import {
  mkdtempSync,
  writeFileSync,
  appendFileSync,
  renameSync,
  rmSync,
} from "node:fs";

async function fetched(
  port: i64,
  change: () => void,
): Promise<[string, i64, boolean]> throws IoError | AbortError {
  const conn = await TcpStream.connect(
    "127.0.0.1",
    port,
    AbortSignal.timeout(2000),
  );
  await conn.write(
    new TextEncoder().encode(
      "GET /big.bin HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n",
    ),
    AbortSignal.timeout(2000),
  );
  let head = "";
  let body: i64 = 0;
  let old = true;
  let changed = false;
  while (true) {
    const more = await conn.read(65536, AbortSignal.timeout(10000));
    if (more.length === 0) break;
    let from: usize = 0;
    if (head === "") {
      const text = new TextDecoder().decode(more);
      const end = text.indexOf("\r\n\r\n");
      head = text.slice(0, end);
      from = (end + 4) as usize;
    }
    for (let i = from; i < more.length; i++) if (more[i] !== 97) old = false;
    body += (more.length - from) as i64;
    if (!changed) {
      changed = true;
      change();
    }
  }
  const length = head
    .split("\r\n")
    .filter((l) => l.startsWith("content-length: "))
    .join()
    .slice(16);
  return [length, body, old];
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-cut-");
  const path = dir + "/big.bin";
  const bytes: u8[] = new Array(20000000).fill(97 as u8);
  let app = new Router();
  app.static("/", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  writeFileSync(path, bytes.clone());
  const [a, b] = await fetched(port, () => {
    try {
      writeFileSync(path, "x");
    } catch (_e) {}
  });
  console.log(`truncated: promised ${a}, got fewer ${b < 20000000}`);
  writeFileSync(path, bytes.clone());
  const [c, d, e] = await fetched(port, () => {
    try {
      writeFileSync(path + ".new", "b".repeat(30000000));
      renameSync(path + ".new", path);
    } catch (_e) {}
  });
  console.log(`replaced: promised ${c}, got ${d}, old ${e}`);
  writeFileSync(path, bytes.clone());
  const [f, g, h] = await fetched(port, () => {
    try {
      appendFileSync(path, "b".repeat(1000));
    } catch (_e) {}
  });
  console.log(`grown: promised ${f}, got ${g}, old ${h}`);
  rmSync(dir, { recursive: true });
}

// case: static_files_cut_short_compressed
// expect: http/1 ended true
// expect: http/2 reset 2
// A file truncated while it is sent compressed cuts the answer off, without the last chunk over
// HTTP/1 and with a stream reset over HTTP/2, so the client neither takes it for whole nor waits.
import { compress } from "std:compress";
import {
  mkdtempSync,
  closeSync,
  ftruncateSync,
  openSync,
  rmSync,
  writeFileSync,
} from "node:fs";

function cut(path: string) {
  try {
    const fd = openSync(path, "r+");
    ftruncateSync(fd, 1000);
    closeSync(fd);
  } catch (_e) {}
}

// Sends a request, cuts the file short once its body has begun, and gives all that came.
async function sent(
  port: i64,
  request: u8[],
  path: string,
  done: (got: Ref<u8[]>) => boolean,
): Promise<u8[]> throws IoError | AbortError {
  const conn = await TcpStream.connect(
    "127.0.0.1",
    port,
    AbortSignal.timeout(2000),
  );
  await conn.write(request, AbortSignal.timeout(2000));
  let got: u8[] = [];
  let whole = true;
  while (!done(got)) {
    const more = await conn.read(65536, AbortSignal.timeout(10000));
    if (more.length === 0) break;
    for (const b of more) got.push(b);
    // More than the headers, so the file is open and being read.
    if (whole && got.length > 5000) {
      whole = false;
      cut(path);
    }
  }
  return got;
}

// The error code of the RST_STREAM among a server's HTTP/2 frames, or -1.
function resetCode(got: Ref<u8[]>): i64 {
  let at: usize = 0;
  while (at + 13 <= got.length) {
    if (got[at + 3] === 3) return got[at + 12] as i64;
    at +=
      9 +
      (got[at] as usize) * 65536 +
      (got[at + 1] as usize) * 256 +
      (got[at + 2] as usize);
  }
  return -1;
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-cut-coded-");
  const path = dir + "/a";
  // Noise, so that compressing leaves more than the sockets hold.
  let noise: u8[] = new Array(20000000).fill(0 as u8);
  let x: i64 = 1;
  for (let i: usize = 0; i < noise.length; i++) {
    x = (x * 48271) % 2147483647;
    noise[i] = ((x >> 8) & 255) as u8;
  }
  let app = new Router();
  app.use(compress());
  app.static("/", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  writeFileSync(path, noise.clone());
  const one = await sent(
    port,
    new TextEncoder().encode(
      "GET /a HTTP/1.1\r\nHost: h\r\nAccept-Encoding: gzip\r\n\r\n",
    ),
    path,
    (_got) => false,
  );
  const last = new TextDecoder().decode(one.slice(-5));
  console.log("http/1 ended", last !== "0\r\n\r\n");
  writeFileSync(path, noise);
  // The preface, SETTINGS and a WINDOW_UPDATE that open the windows, and GET http h /a with
  // accept-encoding: gzip on stream 1.
  let request = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const frames: u8[] = [
    0, 0, 6, 4, 0, 0, 0, 0, 0, 0, 4, 0x3f, 0, 0, 0, 0, 0, 4, 8, 0, 0, 0, 0, 0,
    0x3f, 0, 0, 0, 0, 0, 16, 1, 5, 0, 0, 0, 1, 0x82, 0x86, 0x04, 2, 0x2f, 0x61,
    0x01, 1, 0x68, 0x0f, 0x01, 4, 0x67, 0x7a, 0x69, 0x70,
  ];
  for (const b of frames) request.push(b);
  const two = await sent(port, request, path, (got) => resetCode(got) >= 0);
  console.log("http/2 reset", resetCode(two));
  rmSync(dir, { recursive: true });
}

// case: static_files_stalled
// expect: 8 heads: kept little true
// expect: 8 stalled: kept little true
// Clients that stop reading a large file hold a piece of it each, not the file, and a HEAD reads
// none of it.
import {
  mkdtempSync,
  closeSync,
  ftruncateSync,
  openSync,
  rmSync,
} from "node:fs";
import { memoryUsage } from "node:process";

async function asked(
  port: i64,
  method: string,
): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect(
    "127.0.0.1",
    port,
    AbortSignal.timeout(2000),
  );
  await conn.write(
    new TextEncoder().encode(method + " /big.bin HTTP/1.1\r\nHost: h\r\n\r\n"),
    AbortSignal.timeout(2000),
  );
  await conn.read(1000, AbortSignal.timeout(10000));
  return conn;
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-stalled-");
  const fd = openSync(dir + "/big.bin", "w");
  ftruncateSync(fd, 30000000);
  closeSync(fd);
  let app = new Router();
  app.static("/", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const before = memoryUsage().rss;
  let conns: TcpStream[] = [];
  for (const method of ["HEAD", "GET"]) {
    for (let i = 0; i < 8; i++) conns.push(await asked(port, method));
    await sleep(200);
    console.log(
      method === "HEAD" ? "8 heads:" : "8 stalled:",
      "kept little",
      memoryUsage().rss - before < 25000000,
    );
  }
  rmSync(dir, { recursive: true });
}

// case: static_files_http2_reset
// expect: answered true
// expect: descriptors left 0
// An HTTP/2 client that resets its connection part way through a file closes the connection and
// the file at the server.
import {
  mkdtempSync,
  closeSync,
  ftruncateSync,
  openSync,
  rmSync,
} from "node:fs";

function text(s: string): u8[] {
  return new TextEncoder().encode(s);
}

// The tenth descriptor free, which is higher while others are still open.
function tenth(path: string): i64 throws IoError {
  let fds: i64[] = [];
  for (let i = 0; i < 10; i++) fds.push(openSync(path, "r"));
  for (const fd of fds) closeSync(fd);
  return fds[9];
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-reset-");
  const made = openSync(dir + "/a", "w");
  ftruncateSync(made, 30000000);
  closeSync(made);
  let app = new Router();
  app.static("/", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  // The preface, SETTINGS and a WINDOW_UPDATE that allow 8 MB, more than the sockets hold and less
  // than the file, and GET http h /a on stream 1.
  let hello = text("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const frames: u8[] = [
    0, 0, 6, 4, 0, 0, 0, 0, 0, 0, 4, 0, 0x80, 0, 0, 0, 0, 4, 8, 0, 0, 0, 0, 0,
    0, 0x80, 0, 0, 0, 0, 9, 1, 5, 0, 0, 0, 1, 0x82, 0x86, 0x04, 2, 0x2f, 0x61,
    0x01, 1, 0x68,
  ];
  for (const b of frames) hello.push(b);
  const before = tenth(dir + "/a");
  let answered = true;
  for (let i = 0; i < 5; i++) {
    const conn = await TcpStream.connect(
      "127.0.0.1",
      found.port.load(),
      AbortSignal.timeout(2000),
    );
    await conn.write(hello.clone(), AbortSignal.timeout(2000));
    let got: usize = 0;
    while (got < 20000) {
      const piece = await conn.read(1000, AbortSignal.timeout(10000));
      if (piece.length === 0) break;
      got += piece.length;
    }
    if (got < 20000) answered = false;
    // Dropped with bytes unread, which resets the connection.
    await sleep(100);
  }
  console.log("answered", answered);
  let left: i64 = -1;
  for (let i = 0; i < 100 && left !== 0; i++) {
    await sleep(50);
    left = tenth(dir + "/a") - before;
  }
  console.log("descriptors left", left);
  rmSync(dir, { recursive: true });
}

// case: static_files_few_descriptors
// expect: not kept open: same true
// expect: changed since: a file being sent ended before its length, or can't be read
// expect: waited for one: same true
// expect: none left: big.json 503, missing 404
// expect: HEAD of none left 503
// expect: relative root of none left 503
// A file isn't kept open while its answer waits when that would take descriptors connections need:
// each piece opens it again, waiting for a descriptor when none is left, and one changed since cuts
// the body off. With none left as the request arrives the answer is a 503, since the file is there.
import {
  mkdtempSync,
  closeSync,
  openSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { chdir, setResourceLimit } from "node:process";

async function get(
  app: Ref<Router>,
  path: string,
  method: string,
): Promise<Response> {
  return await app.handle(
    new Request("http://h" + path, { method: method }),
  );
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-static-few-");
  const text = JSON.stringify("x".repeat(600000));
  writeFileSync(dir + "/big.json", text);
  let app = new Router();
  app.static("/", dir);
  // One answer first, so what the runtime opens once is open.
  const first = await get(app, "/big.json", "GET");
  const whole = await first.text();
  const next = openSync(dir + "/big.json", "r");
  closeSync(next);
  setResourceLimit("nofile", next + 2);
  const sent = await get(app, "/big.json", "GET");
  const body = await sent.text();
  console.log("not kept open: same", body === text && whole === text);
  const cut = await get(app, "/big.json", "GET");
  writeFileSync(dir + "/big.json", text + " ");
  try {
    const value = await cut.json<string>();
    console.log("read", value.length);
  } catch (e) {
    console.log("changed since:", e.message);
  }
  const slow = await get(app, "/big.json", "GET");
  setResourceLimit("nofile", next);
  const freed = spawn(
    (async () => {
      await sleep(200);
      try {
        setResourceLimit("nofile", next + 2);
      } catch (e) {}
    })(),
  );
  const late = await slow.text();
  await freed;
  console.log("waited for one: same", late === text + " ");
  chdir("/tmp");
  app.static("/relative", dir.slice(5));
  setResourceLimit("nofile", next);
  const full = await get(app, "/big.json", "GET");
  const missing = await get(app, "/none.json", "GET");
  console.log(`none left: big.json ${full.status}, missing ${missing.status}`);
  const head = await get(app, "/big.json", "HEAD");
  console.log("HEAD of none left", head.status);
  const relative = await get(app, "/relative/big.json", "GET");
  console.log("relative root of none left", relative.status);
  setResourceLimit("nofile", next + 10);
  rmSync(dir, { recursive: true });
}

// case: static_files_many_waiting
// expect: small 200, others kept few true
// HTTP/2 clients that never open their windows leave descriptors for others, however many files they
// ask for.
import {
  mkdtempSync,
  closeSync,
  ftruncateSync,
  openSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { setResourceLimit } from "node:process";

async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-static-many-");
  const made = openSync(dir + "/a", "w");
  ftruncateSync(made, 1000000);
  closeSync(made);
  writeFileSync(dir + "/small", "small");
  setResourceLimit("nofile", 256);
  let app = new Router();
  app.static("/", dir);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  let conns: TcpStream[] = [];
  for (let c = 0; c < 3; c++) {
    // The preface, SETTINGS that shut each stream's window, and GET http h /a on 100 streams.
    let hello = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
    const settings: u8[] = [0, 0, 6, 4, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0];
    for (const b of settings) hello.push(b);
    for (let i = 0; i < 100; i++) {
      const get: u8[] = [
        0, 0, 9, 1, 5, 0, 0, 0, (2 * i + 1) as u8, 0x82, 0x86, 0x04, 2, 0x2f,
        0x61, 0x01, 1, 0x68,
      ];
      for (const b of get) hello.push(b);
    }
    const conn = await TcpStream.connect(
      "127.0.0.1",
      port,
      AbortSignal.timeout(2000),
    );
    await conn.write(hello, AbortSignal.timeout(2000));
    conns.push(conn);
  }
  await sleep(1000);
  const res = await fetch("http://127.0.0.1:" + String(port) + "/small");
  const next = openSync(dir + "/small", "r");
  closeSync(next);
  console.log(`small ${res.status}, others kept few ${next < 200}`);
  rmSync(dir, { recursive: true });
}

// case: static_files_empty_head
// expect: GET body null true
// expect: HEAD body null true
// An empty file has no body to hand on, for a HEAD as for a GET.
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-static-empty-");
  writeFileSync(dir + "/none", "");
  let app = new Router();
  app.static("/", dir);
  for (const method of ["GET", "HEAD"]) {
    const res = await app.handle(
      new Request("http://h/none", { method: method }),
    );
    console.log(method, "body null", res.body === null);
  }
  rmSync(dir, { recursive: true });
}

// case: static_files_fifo_swapped
// expect: answered 4000 of 4000
// A name that turns into a FIFO between the look at it and the opening is a 404, rather than an
// opening that waits for a writer and holds a thread of the blocking pool.
import {
  linkSync,
  mkdtempSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { spawnSync } from "node:child_process";

@blocking
function swap(dir: string, done: shared<{ n: Atomic<i64> }>): void {
  while (done.n.load() < 4000) {
    for (const from of ["/file", "/fifo"]) {
      try {
        linkSync(dir + from, dir + "/next");
        renameSync(dir + "/next", dir + "/a");
      } catch (e) {
        return;
      }
    }
  }
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-static-fifo-");
  writeFileSync(dir + "/file", "text");
  spawnSync("mkfifo", [dir + "/fifo"]);
  const done = shared({ n: new Atomic<i64>(0) });
  const swapped = done.clone();
  const at = dir.clone();
  const swapping = spawnBlocking(() => swap(at, swapped));
  for (let t = 0; t < 8; t++) {
    const count = done.clone();
    const root = dir.clone();
    spawn(
      (async () => {
        let app = new Router();
        app.static("/", root);
        for (let i = 0; i < 500; i++) {
          const res = await app.handle(new Request("http://h/a"));
          if (res.status === 200 || res.status === 404) count.n.add(1);
        }
      })(),
    );
  }
  for (let i = 0; i < 200 && done.n.load() < 4000; i++) await sleep(50);
  const answered = done.n.load();
  console.log(`answered ${answered} of 4000`);
  if (answered < 4000) process.exit(1);
  await swapping;
  rmSync(dir, { recursive: true });
}
