// HTTP/2: serve speaking it by prior knowledge and over TLS once ALPN picks it, with curl and
// fetch as clients; curl must be on PATH and built with nghttp2.
// case: h2_prior_knowledge
// expect: get: GET http://127.0.0.1:PORT/p?q=1 a=1 2
// expect: post: 70000 2
// expect: big: 1048576 2
// expect: head: HTTP/2 204
// expect: cookie: set-cookie: s=1; Path=/; SameSite=Lax
// expect: events: data: one|data: two|
// expect: panic: 500
// expect: parallel: 5 done over 1 connection
// Requests and responses over cleartext HTTP/2: headers, a body past the first window, a body of
// many frames, HEAD with a cookie, a streamed body, a handler's panic and streams at once.
import { spawnSync } from "node:child_process";

async function* events(): AsyncGenerator<string | ServerSentEvent> {
  yield "one";
  yield "two";
}

async function curl(args: string[]): Promise<string> {
  const out = await spawnBlocking(() => new TextDecoder().decode(spawnSync("curl", args).stdout));
  return out;
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/big") return new Response("y".repeat(1048576));
    if (req.path === "/head") {
      let res = new Response(null, { status: 204 });
      res.cookies.set("s", "1");
      return res;
    }
    if (req.path === "/events") return Response.sse(events());
    if (req.path === "/panic") assert(false, "no");
    if (req.path === "/slow") {
      await sleep(200);
      return new Response("done");
    }
    const body = await req.text();
    if (req.method === "POST") return new Response(String(body.length));
    return new Response(req.method + " " + req.url + " a=" + (req.headers.get("x-a") ?? "-"));
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  const base = "http://127.0.0.1:" + port;
  const h2 = "--http2-prior-knowledge";
  const got1 = await curl(["-s", h2, "-H", "x-a: 1", "-w", " %{http_version}", base + "/p?q=1"]);
  console.log("get:", got1.replace(port, "PORT"));
  const got2 = await curl(["-s", h2, "--data-binary", "x".repeat(70000), "-w", " %{http_version}", base + "/up"]);
  console.log("post:", got2);
  const got3 = await curl(["-s", h2, "-o", "/dev/null", "-w", "%{size_download} %{http_version}", base + "/big"]);
  console.log("big:", got3);
  const got4 = await curl(["-s", h2, "-I", base + "/head"]);
  const head = got4.split("\r\n");
  console.log("head:", head[0].trim());
  for (const line of head) if (line.startsWith("set-cookie")) console.log("cookie:", line);
  const got5 = await curl(["-s", "-N", h2, base + "/events"]);
  console.log("events:", got5.split("\n").filter((l) => l.length > 0).join("|") + "|");
  const got6 = await curl(["-s", h2, "-o", "/dev/null", "-w", "%{http_code}", base + "/panic"]);
  console.log("panic:", got6);
  let urls: string[] = ["-s", h2, "--parallel", "-w", "%{http_code} %{num_connects}\n"];
  for (let i = 0; i < 5; i++) {
    urls.push("-o");
    urls.push("/dev/null");
    urls.push(base + "/slow");
  }
  const said = await curl(urls);
  let done = 0;
  let connects: i64 = 0;
  for (const line of said.split("\n")) {
    if (!line.startsWith("200 ")) continue;
    done += 1;
    connects += parseInt(line.slice(4)) ?? 0;
  }
  console.log("parallel:", done, "done over", connects, "connection");
}
// case: h2_tls
// expect: curl: GET https://localhost:PORT/x none 2
// expect: http/1.1 still: GET https://localhost:PORT/x close 1.1
// expect: fetch: 200 GET https://localhost:PORT/x none
// expect: fetch post: 201 100000
// expect: fetch big: 1048576
// expect: fetch head: 200 0
// ALPN picks h2 for curl and fetch alike, and http/1.1 for a client offering only that; fetch's
// body goes out within the server's windows and a large reply comes in within its own.
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function curl(args: string[]): Promise<string> {
  const out = await spawnBlocking(() => new TextDecoder().decode(spawnSync("curl", args).stdout));
  return out;
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/big") return new Response("y".repeat(1048576));
    const body = await req.text();
    if (req.method === "POST") return new Response(String(body.length), { status: 201 });
    // fetch over HTTP/1.1 sends 'connection: close', which HTTP/2 has no place for.
    return new Response(req.method + " " + req.url + " " + (req.headers.get("connection") ?? "none"));
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  const url = "https://localhost:" + port;
  const resolve = "localhost:" + port + ":127.0.0.1";
  const got7 = await curl(["-s", "--http2", "--cacert", dir + "ca.pem", "--resolve", resolve, "-w", " %{http_version}", url + "/x"]);
  console.log("curl:", got7.replace(port, "PORT"));
  const got8 = await curl(["-s", "--http1.1", "-H", "connection: close", "--cacert", dir + "ca.pem", "--resolve", resolve, "-w", " %{http_version}", url + "/x"]);
  console.log("http/1.1 still:", got8.replace(port, "PORT"));
  const res = await fetch(url + "/x", { tls: { ca: ca } });
  const text = await res.text();
  console.log("fetch:", res.status, text.replace(port, "PORT"));
  const post = await fetch(url + "/up", { method: "POST", body: "x".repeat(100000), tls: { ca: ca } });
  const posted = await post.text();
  console.log("fetch post:", post.status, posted);
  const big = await fetch(url + "/big", { tls: { ca: ca } });
  const bytes = await big.bytes();
  console.log("fetch big:", bytes.length);
  const head = await fetch(url + "/x", { method: "HEAD", tls: { ca: ca } });
  const empty = await head.bytes();
  console.log("fetch head:", head.status, empty.length);
}
// case: h2_hpack
// expect: http://www.example.com/ - -
// expect: http://www.example.com/ no-cache -
// expect: http://www.example.com/index.html - custom-value
// RFC 7541's C.4 requests, Huffman-coded and leaning on the dynamic table, sent as raw frames on
// three streams of one connection.
function hex(s: string): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i + 1 < (s.length as i64); i += 2) out.push((parseInt(s.slice(i, i + 2), 16) ?? 0) as u8);
  return out;
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const lines: string[] = [];
  const heard = shared({ lines: new Lock(lines) });
  const tell = heard.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const line = req.url + " " + (req.headers.get("cache-control") ?? "-") + " " + (req.headers.get("custom-key") ?? "-");
    tell.lines.update((ls) => { ls.push(line); });
    return new Response("ok");
  }));
  while (found.port.load() === 0) await sleep(1);
  const conn = await TcpStream.connect("127.0.0.1", found.port.load());
  // An empty SETTINGS, then each request as a HEADERS frame ending its header block and stream.
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  for (const b of hex("000000040000000000000011010500000001828684418cf1e3c2e5f23a6ba0ab90f4ff00000c010500000003828684be5886a8eb10649cbf000018010500000005828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf")) out.push(b);
  await conn.write(out);
  while (heard.lines.update((ls) => ls.length) < 3) await sleep(5);
  let got = heard.lines.update((ls) => ls.clone());
  got.sort();
  for (const line of got) console.log(line);
}
// case: h2_server_limits
// expect: headers of 20000 bytes: 431, then 200
// expect: 2000 references to a 3000 byte entry: 431, then 200
// expect: headers under the limit: 200
// expect: trailers of 36000 bytes: 431
// expect: 101 uploads at once: reset 7 on stream 201
// expect: a new upload once one ends: 200
// expect: a header block of 70000 bytes: goaway 11
// expect: windows past 2 GiB: goaway 3
// What a client may have the server hold: a request's headers and trailers as decoded, a header
// block, open streams, and a window. A request refused for its headers leaves the
// connection and its header table usable.
function frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  for (const v of [n >> 16, n >> 8, n, kind, flags, id >> 24, id >> 16, id >> 8, id]) out.push((v & 255) as u8);
  for (const b of payload) out.push(b);
  return out;
}

function text(out: Mut<u8[]>, s: string): void {
  const n = s.length as i64;
  if (n < 127) out.push(n as u8);
  else {
    out.push(127 as u8);
    let left = n - 127;
    while (left >= 128) {
      out.push(((left & 127) | 128) as u8);
      left = left >> 7;
    }
    out.push(left as u8);
  }
  for (const b of new TextEncoder().encode(s)) out.push(b);
}

// A POST / to host x, then a field, added to the table when first is 64, and more bytes as they are.
function block(name: string, value: string, first: i64, more: Ref<u8[]>): u8[] {
  let out: u8[] = [131 as u8, 132 as u8, 134 as u8, 1 as u8];
  text(out, "x");
  out.push(first as u8);
  text(out, name);
  text(out, value);
  for (const b of more) out.push(b);
  return out;
}

// A connection that has sent the preface, its settings and frames.
async function open(port: i64, frames: u8[]): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const none: u8[] = [];
  for (const b of frame(4, 0, 0, none)) out.push(b);
  for (const b of frames) out.push(b);
  await conn.write(out);
  return conn;
}

// The next answer, reset or goaway the server sends, or "closed".
async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string> throws IoError | AbortError {
  while (true) {
    while (buffer.length < 9 || (buffer.length as i64) < 9 + (((buffer[1] as i64) << 8) | (buffer[2] as i64))) {
      const got = await conn.read(16384);
      if (got.length === 0) return "closed";
      for (const b of got) buffer.push(b);
    }
    const length = ((buffer[1] as i64) << 8) | (buffer[2] as i64);
    const f = buffer.splice(0, 9 + length);
    const id = ((f[7] as i64) << 8) | (f[8] as i64);
    if (f[3] === 3) return "reset " + String(f[12]) + " on stream " + String(id);
    if (f[3] === 7) return "goaway " + String(f[16]);
    if (f[3] === 1) {
      // :status is a static table entry, or a literal of three digits.
      if (f[9] === 136) return "200";
      return new TextDecoder().decode(f.slice(11, 14));
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response(req.headers.get("x-a") ?? "-")));
  while (found.port.load() === 0) await sleep(1);
  const none: u8[] = [];
  const port = found.port.load();
  const last = frame(1, 5, 3, block("x-b", "2", 0, none));

  let first = frame(1, 1, 1, block("x-a", "y".repeat(16000), 0, none));
  for (const b of frame(9, 4, 1, block("x-d", "y".repeat(4000), 0, none).slice(6))) first.push(b);
  for (const b of last) first.push(b);
  let conn = await open(port, first);
  let buffer: u8[] = [];
  const a1 = await next(conn, buffer);
  await next(conn, buffer);
  const a2 = await next(conn, buffer);
  console.log("headers of 20000 bytes: " + a1 + ", then " + a2);

  let refs: u8[] = [];
  for (let i = 0; i < 2000; i++) refs.push(190 as u8);
  first = frame(1, 5, 1, block("x-a", "y".repeat(3000), 64, refs));
  // The refused request's entry is still in the table for the next.
  for (const b of frame(1, 5, 3, block("x-b", "2", 0, [190 as u8]))) first.push(b);
  conn = await open(port, first);
  buffer = [];
  const b1 = await next(conn, buffer);
  await next(conn, buffer);
  const b2 = await next(conn, buffer);
  console.log("2000 references to a 3000 byte entry: " + b1 + ", then " + b2);

  conn = await open(port, frame(1, 5, 1, block("x-a", "y".repeat(16000), 0, none)));
  buffer = [];
  console.log("headers under the limit:", await next(conn, buffer));

  first = frame(1, 4, 1, block("x-a", "1", 64, none));
  let trailers: u8[] = [];
  for (let i = 0; i < 1000; i++) trailers.push(190 as u8);
  for (const b of frame(1, 5, 1, trailers)) first.push(b);
  conn = await open(port, first);
  buffer = [];
  console.log("trailers of 36000 bytes:", await next(conn, buffer));

  first = [];
  for (let i = 0; i < 101; i++) for (const b of frame(1, 4, 1 + 2 * i, block("x-a", "1", 0, none))) first.push(b);
  conn = await open(port, first);
  buffer = [];
  console.log("101 uploads at once:", await next(conn, buffer));
  await conn.write(frame(0, 1, 1, none));
  await next(conn, buffer);
  await conn.write(frame(1, 5, 203, block("x-a", "1", 0, none)));
  console.log("a new upload once one ends:", await next(conn, buffer));

  const piece: u8[] = new Array(16384).fill(0 as u8);
  first = frame(1, 0, 1, piece);
  for (let i = 0; i < 4; i++) for (const b of frame(9, 0, 1, piece)) first.push(b);
  conn = await open(port, first);
  buffer = [];
  console.log("a header block of 70000 bytes:", await next(conn, buffer));

  conn = await open(port, frame(8, 0, 0, [127 as u8, 255 as u8, 255 as u8, 255 as u8]));
  buffer = [];
  console.log("windows past 2 GiB:", await next(conn, buffer));
}
// case: h2_server_timeouts
// expect: silence after an answer: 200, then goaway 0
// expect: a header block never ended: goaway 0
// expect: a body that stops: 408
// expect: a body that stops beside an answer: 408, then 200
// expect: a body that keeps coming: 200
// expect: a window never opened: 200, then reset 8 on stream 1
// Timeouts that end a client's hold on the server: the idle one once nothing is being answered,
// though not while something is, the header one for a block that never ends, and the write one for
// a window kept shut.
function frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  for (const v of [n >> 16, n >> 8, n, kind, flags, id >> 24, id >> 16, id >> 8, id]) out.push((v & 255) as u8);
  for (const b of payload) out.push(b);
  return out;
}

function text(out: Mut<u8[]>, s: string): void {
  const n = s.length as i64;
  if (n < 127) out.push(n as u8);
  else {
    out.push(127 as u8);
    let left = n - 127;
    while (left >= 128) {
      out.push(((left & 127) | 128) as u8);
      left = left >> 7;
    }
    out.push(left as u8);
  }
  for (const b of new TextEncoder().encode(s)) out.push(b);
}

// A POST / to host x, then a field, added to the table when first is 64, and more bytes as they are.
function block(name: string, value: string, first: i64, more: Ref<u8[]>): u8[] {
  let out: u8[] = [131 as u8, 132 as u8, 134 as u8, 1 as u8];
  text(out, "x");
  out.push(first as u8);
  text(out, name);
  text(out, value);
  for (const b of more) out.push(b);
  return out;
}

// A connection that has sent the preface, its settings and frames.
async function open(port: i64, frames: u8[]): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const none: u8[] = [];
  for (const b of frame(4, 0, 0, none)) out.push(b);
  for (const b of frames) out.push(b);
  await conn.write(out);
  return conn;
}

// The next answer, reset or goaway the server sends, or "closed".
async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string> throws IoError | AbortError {
  while (true) {
    while (buffer.length < 9 || (buffer.length as i64) < 9 + (((buffer[1] as i64) << 8) | (buffer[2] as i64))) {
      const got = await conn.read(16384);
      if (got.length === 0) return "closed";
      for (const b of got) buffer.push(b);
    }
    const length = ((buffer[1] as i64) << 8) | (buffer[2] as i64);
    const f = buffer.splice(0, 9 + length);
    const id = ((f[7] as i64) << 8) | (f[8] as i64);
    if (f[3] === 3) return "reset " + String(f[12]) + " on stream " + String(id);
    if (f[3] === 7) return "goaway " + String(f[16]);
    if (f[3] === 1) {
      // :status is a static table entry, or a literal of three digits.
      if (f[9] === 136) return "200";
      return new TextDecoder().decode(f.slice(11, 14));
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const times = { idleTimeout: 400, headerTimeout: 400, writeTimeout: 400 };
  spawn(serve({ port: 0, hostname: "127.0.0.1", ...times, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.headers.get("x-a") === "slow") await sleep(1500);
    return new Response("ok");
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const none: u8[] = [];

  let conn = await open(port, frame(1, 5, 1, block("x-a", "1", 0, none)));
  let buffer: u8[] = [];
  const a1 = await next(conn, buffer);
  console.log("silence after an answer: " + a1 + ", then " + (await next(conn, buffer)));

  conn = await open(port, frame(1, 0, 1, block("x-a", "1", 0, none)));
  buffer = [];
  console.log("a header block never ended:", await next(conn, buffer));

  let first = frame(1, 4, 1, block("x-a", "1", 0, none));
  for (const b of frame(0, 0, 1, [1 as u8])) first.push(b);
  conn = await open(port, first);
  buffer = [];
  console.log("a body that stops:", await next(conn, buffer));

  first = frame(1, 5, 1, block("x-a", "slow", 0, none));
  for (const b of frame(1, 4, 3, block("x-a", "1", 0, none))) first.push(b);
  conn = await open(port, first);
  buffer = [];
  const b1 = await next(conn, buffer);
  await next(conn, buffer);
  console.log("a body that stops beside an answer: " + b1 + ", then " + (await next(conn, buffer)));

  conn = await open(port, frame(1, 4, 1, block("x-a", "1", 0, none)));
  buffer = [];
  for (let i = 0; i < 10; i++) {
    await sleep(100);
    await conn.write(frame(0, i === 9 ? 1 : 0, 1, [1 as u8]));
  }
  console.log("a body that keeps coming:", await next(conn, buffer));

  first = frame(4, 0, 0, [0 as u8, 4 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8]);
  for (const b of frame(1, 5, 1, block("x-a", "1", 0, none))) first.push(b);
  conn = await open(port, first);
  buffer = [];
  const c1 = await next(conn, buffer);
  console.log("a window never opened: " + c1 + ", then " + (await next(conn, buffer)));
}
// case: h2_server_frames
// expect: PRIORITY 4 bytes: goaway 6
// expect: RST_STREAM 3 bytes: goaway 6
// expect: SETTINGS 7 bytes: goaway 6
// expect: SETTINGS ack with bytes: goaway 6
// expect: PING 7 bytes: goaway 6
// expect: GOAWAY 7 bytes: goaway 6
// expect: WINDOW_UPDATE 1 byte: goaway 6
// expect: empty HEADERS with padding: goaway 1
// expect: DATA with padding past its end: goaway 1
// expect: DATA on stream 0: goaway 1
// expect: PING on a stream: goaway 1
// expect: CONTINUATION alone: goaway 1
// expect: table size over the setting: goaway 9
// expect: 100000 PINGs: goaway 11
// expect: 100000 SETTINGS: goaway 11
// expect: 100000 empty DATA: goaway 11
// expect: 100000 empty CONTINUATION: goaway 11
// expect: 5000 requests reset at once: goaway 11
// expect: a frame of no known type: 200
// Each frame type's length and stream checked before its payload is read, and floods of frames
// that ask for nothing ended.
function frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  for (const v of [n >> 16, n >> 8, n, kind, flags, id >> 24, id >> 16, id >> 8, id]) out.push((v & 255) as u8);
  for (const b of payload) out.push(b);
  return out;
}

function text(out: Mut<u8[]>, s: string): void {
  const n = s.length as i64;
  if (n < 127) out.push(n as u8);
  else {
    out.push(127 as u8);
    let left = n - 127;
    while (left >= 128) {
      out.push(((left & 127) | 128) as u8);
      left = left >> 7;
    }
    out.push(left as u8);
  }
  for (const b of new TextEncoder().encode(s)) out.push(b);
}

// A POST / to host x, then a field, added to the table when first is 64, and more bytes as they are.
function block(name: string, value: string, first: i64, more: Ref<u8[]>): u8[] {
  let out: u8[] = [131 as u8, 132 as u8, 134 as u8, 1 as u8];
  text(out, "x");
  out.push(first as u8);
  text(out, name);
  text(out, value);
  for (const b of more) out.push(b);
  return out;
}

// A connection that has sent the preface, its settings and frames.
async function open(port: i64, frames: u8[]): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const none: u8[] = [];
  for (const b of frame(4, 0, 0, none)) out.push(b);
  for (const b of frames) out.push(b);
  await conn.write(out);
  return conn;
}

// The next answer, reset or goaway the server sends, or "closed".
async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string> throws IoError | AbortError {
  while (true) {
    while (buffer.length < 9 || (buffer.length as i64) < 9 + (((buffer[1] as i64) << 8) | (buffer[2] as i64))) {
      const got = await conn.read(16384);
      if (got.length === 0) return "closed";
      for (const b of got) buffer.push(b);
    }
    const length = ((buffer[1] as i64) << 8) | (buffer[2] as i64);
    const f = buffer.splice(0, 9 + length);
    const id = ((f[7] as i64) << 8) | (f[8] as i64);
    if (f[3] === 3) return "reset " + String(f[12]) + " on stream " + String(id);
    if (f[3] === 7) return "goaway " + String(f[16]);
    if (f[3] === 1) {
      // :status is a static table entry, or a literal of three digits.
      if (f[9] === 136) return "200";
      return new TextDecoder().decode(f.slice(11, 14));
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (_req: Request) => new Response("ok")));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const none: u8[] = [];
  const zeros: u8[] = new Array(8).fill(0 as u8);
  const post = block("x-a", "1", 0, none);
  const cases: { name: string; first: u8[]; bad: u8[] }[] = [
    { name: "PRIORITY 4 bytes", first: [], bad: frame(2, 0, 1, zeros.slice(0, 4)) },
    { name: "RST_STREAM 3 bytes", first: frame(1, 4, 1, post), bad: frame(3, 0, 1, zeros.slice(0, 3)) },
    { name: "SETTINGS 7 bytes", first: [], bad: frame(4, 0, 0, zeros.slice(0, 7)) },
    { name: "SETTINGS ack with bytes", first: [], bad: frame(4, 1, 0, zeros.slice(0, 6)) },
    { name: "PING 7 bytes", first: [], bad: frame(6, 0, 0, zeros.slice(0, 7)) },
    { name: "GOAWAY 7 bytes", first: [], bad: frame(7, 0, 0, zeros.slice(0, 7)) },
    { name: "WINDOW_UPDATE 1 byte", first: [], bad: frame(8, 0, 0, zeros.slice(0, 1)) },
    { name: "empty HEADERS with padding", first: [], bad: frame(1, 13, 1, none) },
    { name: "DATA with padding past its end", first: frame(1, 4, 1, post), bad: frame(0, 8, 1, [2 as u8, 0 as u8]) },
    { name: "DATA on stream 0", first: [], bad: frame(0, 0, 0, [1 as u8]) },
    { name: "PING on a stream", first: [], bad: frame(6, 0, 1, zeros) },
    { name: "CONTINUATION alone", first: [], bad: frame(9, 4, 1, none) },
    { name: "table size over the setting", first: [], bad: frame(1, 5, 1, [63 as u8, 226 as u8, 31 as u8]) },
  ];
  for (const c of cases) {
    const conn = await open(port, c.first.clone());
    await conn.write(c.bad.clone());
    let buffer: u8[] = [];
    console.log(c.name + ":", await next(conn, buffer));
  }
  const floods: { name: string; first: u8[]; each: u8[] }[] = [
    { name: "100000 PINGs", first: [], each: frame(6, 0, 0, zeros) },
    { name: "100000 SETTINGS", first: [], each: frame(4, 0, 0, none) },
    { name: "100000 empty DATA", first: frame(1, 4, 1, post), each: frame(0, 0, 1, none) },
    { name: "100000 empty CONTINUATION", first: frame(1, 0, 1, post), each: frame(9, 0, 1, none) },
    { name: "5000 requests reset at once", first: [], each: none },
  ];
  for (const f of floods) {
    const conn = await open(port, f.first.clone());
    const to = conn.clone();
    const each = f.each.clone();
    const sending = spawn(flood(to, each, post.clone()));
    let buffer: u8[] = [];
    let said = "";
    while (!said.startsWith("goaway") && said !== "closed") said = await next(conn, buffer);
    console.log(f.name + ":", said);
    conn.shutdown();
    await sending;
  }
  let first = frame(77, 255, 1, zeros);
  for (const b of frame(1, 5, 1, post)) first.push(b);
  const conn = await open(port, first);
  let buffer: u8[] = [];
  console.log("a frame of no known type:", await next(conn, buffer));
}

// 100,000 of a frame, or with none, 5,000 requests each reset before its body comes: with the
// SETTINGS a connection opens with, the last is the first too many, so the server has read every
// frame when it closes, and the goaway isn't lost.
async function flood(conn: TcpStream, each: u8[], post: u8[]): Promise<void> {
  let id: i64 = 1;
  try {
    for (let i = 0; i < 100; i++) {
      let out: u8[] = [];
      for (let k = 0; k < (each.length > 0 ? 1000 : 50); k++) {
        if (each.length > 0) for (const b of each) out.push(b);
        else {
          for (const b of frame(1, 4, id, post)) out.push(b);
          for (const b of frame(3, 0, id, [0 as u8, 0 as u8, 0 as u8, 8 as u8])) out.push(b);
          id += 2;
        }
      }
      await conn.write(out);
    }
  } catch (e) {}
}
// case: h2_fetch_frames
// expect: a good reply: 200 with 2 bytes
// expect: a reply's headers split in two: 200 with 2 bytes
// expect: split headers ending the reply: 200 with 0 bytes
// expect: WINDOW_UPDATE 1 byte: the server sent an HTTP/2 frame of type 8 and 1 bytes on stream 0, which isn't allowed there
// expect: SETTINGS 5 bytes: the server sent an HTTP/2 frame of type 4 and 5 bytes on stream 0, which isn't allowed there
// expect: GOAWAY 3 bytes: the server sent an HTTP/2 frame of type 7 and 3 bytes on stream 0, which isn't allowed there
// expect: RST_STREAM 1 byte: the server sent an HTTP/2 frame of type 3 and 1 bytes on stream 1, which isn't allowed there
// expect: PING 0 bytes: the server sent an HTTP/2 frame of type 6 and 0 bytes on stream 0, which isn't allowed there
// expect: PUSH_PROMISE: the server sent an HTTP/2 frame of type 5 and 4 bytes on stream 1, which isn't allowed there
// expect: CONTINUATION alone: the server sent an HTTP/2 frame of type 9 and 0 bytes on stream 1, which isn't allowed there
// expect: HEADERS on a stream never opened: the server sent an HTTP/2 frame of type 1 and 1 bytes on stream 3, which isn't allowed there
// expect: HEADERS with padding past its end: the server's HEADERS frame is malformed
// expect: windows past 2 GiB: the server's HTTP/2 window is over 2 GiB
// expect: headers that decode to 1 MB: the response's headers are over 64 KiB
// expect: headers of 80000 bytes: the response's headers are over 64 KiB
// expect: headers again with no end: the server sent headers after its response's that don't end it
// expect: PINGs: the server sent over 100,000 HTTP/2 frames with nothing in them in ten seconds
// fetch meeting a server whose frames break HTTP/2's rules: each fails the fetch with an IoError.
import { readFileSync } from "node:fs";
import { listen } from "std:tls";

function frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  for (const v of [n >> 16, n >> 8, n, kind, flags, id >> 24, id >> 16, id >> 8, id]) out.push((v & 255) as u8);
  for (const b of payload) out.push(b);
  return out;
}

// Answers each connection with the next reply, the frames after the server's own SETTINGS.
async function answer(listener: TlsListener, replies: u8[][]): Promise<void> {
  for (const reply of replies) {
    try {
      const conn = await listener.accept();
      let buffer: u8[] = [];
      while (buffer.length < 24) for (const b of await conn.read(16384)) buffer.push(b);
      const none: u8[] = [];
      let out = frame(4, 0, 0, none);
      for (const b of reply) out.push(b);
      await conn.write(out);
      let more = true;
      while (more) {
        const got = await conn.read(16384);
        more = got.length > 0;
      }
    } catch (e) {}
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const zeros: u8[] = new Array(16384).fill(0 as u8);
  const none: u8[] = [];
  const ok: u8[] = [136 as u8];
  const end = frame(0, 1, 1, [111 as u8, 107 as u8]);
  // One entry of 4000 bytes in the table, then 250 references to it.
  let bomb: u8[] = [136 as u8, 64 as u8, 1 as u8, 97 as u8, 127 as u8, 161 as u8, 30 as u8];
  for (let i = 0; i < 4000; i++) bomb.push(98 as u8);
  for (let i = 0; i < 250; i++) bomb.push(190 as u8);
  let many = frame(1, 0, 1, zeros);
  for (let i = 0; i < 4; i++) for (const b of frame(9, 0, 1, zeros)) many.push(b);
  let pings: u8[] = [];
  for (let i = 0; i < 101000; i++) for (const b of frame(6, 1, 0, zeros.slice(0, 8))) pings.push(b);
  const cases: { name: string; reply: u8[] }[] = [
    { name: "a good reply", reply: [...frame(1, 4, 1, ok), ...end] },
    { name: "a reply's headers split in two", reply: [...frame(1, 0, 1, ok), ...frame(9, 4, 1, none), ...end] },
    { name: "split headers ending the reply", reply: [...frame(1, 1, 1, ok), ...frame(9, 4, 1, none)] },
    { name: "WINDOW_UPDATE 1 byte", reply: frame(8, 0, 0, zeros.slice(0, 1)) },
    { name: "SETTINGS 5 bytes", reply: frame(4, 0, 0, zeros.slice(0, 5)) },
    { name: "GOAWAY 3 bytes", reply: frame(7, 0, 0, zeros.slice(0, 3)) },
    { name: "RST_STREAM 1 byte", reply: frame(3, 0, 1, zeros.slice(0, 1)) },
    { name: "PING 0 bytes", reply: frame(6, 0, 0, none) },
    { name: "PUSH_PROMISE", reply: frame(5, 4, 1, zeros.slice(0, 4)) },
    { name: "CONTINUATION alone", reply: frame(9, 4, 1, none) },
    { name: "HEADERS on a stream never opened", reply: frame(1, 4, 3, ok) },
    { name: "HEADERS with padding past its end", reply: frame(1, 12, 1, [9 as u8, 136 as u8]) },
    { name: "windows past 2 GiB", reply: frame(8, 0, 1, [127 as u8, 255 as u8, 255 as u8, 255 as u8]) },
    { name: "headers that decode to 1 MB", reply: frame(1, 4, 1, bomb) },
    { name: "headers of 80000 bytes", reply: many },
    { name: "headers again with no end", reply: [...frame(1, 4, 1, ok), ...frame(1, 4, 1, ok)] },
    { name: "PINGs", reply: pings },
  ];
  const listener = await listen("127.0.0.1", 0, { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") });
  const url = "https://localhost:" + String(listener.port) + "/";
  let replies: u8[][] = [];
  for (const c of cases) replies.push(c.reply.clone());
  spawn(answer(listener, replies));
  for (const c of cases) {
    try {
      const res = await fetch(url, { tls: { ca: ca } });
      const body = await res.bytes();
      console.log(c.name + ":", res.status, "with", body.length, "bytes");
    } catch (e) {
      console.log(c.name + ":", e.message);
    }
  }
}
// case: h2_body_panics
// expect: /text: ok[200 0] one[200 92] ok[200 0]
// expect: /early: ok[200 0] [200 92] ok[200 0]
// expect: /bytes: ok[200 0] one[200 92] ok[200 0]
// expect: /handler: ok[200 0] [500 0] ok[200 0]
// expect: /drop: ok[200 0] [000 92] ok[200 0]
// expect: finished
// A streamed body whose generator panics, and an answer that is dropped, reset their stream, which
// curl reports as exit 92, and nothing else: the client is told at once, the server serves on, and
// it can finish. A handler that panics is still answered.
import { spawnSync } from "node:child_process";
import { faults } from "std:faults";

async function* text(first: boolean): AsyncGenerator<string> {
  if (first) yield "one";
  await sleep(2);
  panic("the body broke");
}

async function* bytes(): AsyncGenerator<u8[]> {
  yield [111 as u8, 110 as u8, 101 as u8];
  await sleep(2);
  panic("the body broke");
}

async function curl(args: string[]): Promise<string> {
  const out = await spawnBlocking(() => new TextDecoder().decode(spawnSync("curl", args).stdout));
  return out;
}

async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.use(faults({ env: "PATH", rules: [{ path: "/drop", drop: true }] }));
  app.get("/ok", async (_req) => new Response("ok"));
  app.get("/drop", async (_req) => new Response("never"));
  app.get("/text", async (_req) => new Response(text(true)));
  app.get("/early", async (_req) => new Response(text(false)));
  app.get("/bytes", async (_req) => new Response(ReadableStream.from(bytes())));
  app.get("/handler", async (req) => {
    assert(req.method !== "GET", "no");
    return new Response("never");
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const base = "http://127.0.0.1:" + String(server.port);
  for (const path of ["/text", "/early", "/bytes", "/handler", "/drop"]) {
    const said = await curl(["-sN", "-m", "2", "--http2-prior-knowledge", "-w", "[%{http_code} %{exitcode}] ", base + "/ok", base + path, base + "/ok"]);
    console.log(path + ":", said.trim());
  }
  server.stop();
  await server.finished;
  console.log("finished");
}

// case: h2_streamed_memory
// mode: release
// expect: 4000 answers over HTTP/2: kept nothing
// expect: 2000 answers over HTTP/1: kept nothing
// What sending a streamed answer took is let go once it is sent, by the server and by fetch. Built in
// release, as a debug build keeps an entry for every lock made to check their order.
async function* parts(): AsyncGenerator<string> {
  yield "one";
  await sleep(0);
  yield "two";
}

function grew(before: i64): string {
  const n = process.memoryUsage().heapUsed - before;
  return n < 2000000 ? "kept nothing" : "kept " + String(n) + " bytes";
}

// Sends 100 requests on streams from first, and reads until each answer has ended.
async function batch(conn: Ref<TcpStream>, buffer: Mut<u8[]>, first: i64): Promise<void> throws IoError | AbortError {
  let out: u8[] = [];
  for (let i = 0; i < 100; i++) {
    const id = first + 2 * i;
    // GET / to host x, ending the request.
    for (const v of [0, 0, 6, 1, 5, 0, 0, id >> 8, id, 130, 132, 134, 1, 1, 120]) out.push((v & 255) as u8);
  }
  await conn.write(out);
  let ended = 0;
  while (ended < 100) {
    while (buffer.length < 9 || buffer.length < 9 + (buffer[2] as usize)) {
      const got = await conn.read(16384);
      assert(got.length > 0, "closed");
      for (const b of got) buffer.push(b);
    }
    const f = buffer.splice(0, 9 + (buffer[2] as i64));
    assert(f[3] !== 3, "a request was reset");
    if (f[3] === 0 && (f[4] & 1) !== 0) ended++;
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (_req) => new Response(parts()));
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  await conn.write(new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"));
  await conn.write([0 as u8, 0 as u8, 0 as u8, 4 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8]);
  // Answers of 6 bytes, so the connection's window of 64 KiB is enough for all of them.
  let buffer: u8[] = [];
  let before: i64 = 0;
  for (let i = 0; i < 50; i++) {
    if (i === 10) before = process.memoryUsage().heapUsed;
    await batch(conn, buffer, 1 + 200 * i);
  }
  console.log("4000 answers over HTTP/2:", grew(before));
  for (let i = 0; i < 2500; i++) {
    if (i === 500) before = process.memoryUsage().heapUsed;
    const res = await fetch("http://127.0.0.1:" + String(server.port) + "/");
    await res.text();
  }
  console.log("2000 answers over HTTP/1:", grew(before));
}

// case: h2_refused_trailers
// expect: refused for its body: 413, then 200
// expect: refused for its headers: 431, then 200
// expect: refused for stopping: 408, then 200
// expect: refused past 100: reset 7 on stream 201, then 200
// expect: header list limit: 4294967295
// A request refused before its client sent all of it may still have trailers on the way. They are
// read for the header table, as the next request's use of it shows, and the connection goes on.
function frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  for (const v of [n >> 16, n >> 8, n, kind, flags, id >> 24, id >> 16, id >> 8, id]) out.push((v & 255) as u8);
  for (const b of payload) out.push(b);
  return out;
}

function text(out: Mut<u8[]>, s: string): void {
  const n = s.length as i64;
  if (n < 127) out.push(n as u8);
  else {
    out.push(127 as u8);
    let left = n - 127;
    while (left >= 128) {
      out.push(((left & 127) | 128) as u8);
      left = left >> 7;
    }
    out.push(left as u8);
  }
  for (const b of new TextEncoder().encode(s)) out.push(b);
}

// A POST / to host x, then a field, added to the table when first is 64, and more bytes as they are.
function block(name: string, value: string, first: i64, more: Ref<u8[]>): u8[] {
  let out: u8[] = [131 as u8, 132 as u8, 134 as u8, 1 as u8];
  text(out, "x");
  out.push(first as u8);
  text(out, name);
  text(out, value);
  for (const b of more) out.push(b);
  return out;
}

// A connection that has sent the preface, its settings and frames.
async function open(port: i64, frames: u8[]): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  const none: u8[] = [];
  for (const b of frame(4, 0, 0, none)) out.push(b);
  for (const b of frames) out.push(b);
  await conn.write(out);
  return conn;
}

// The next answer, reset or goaway the server sends, or "closed".
async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string> throws IoError | AbortError {
  while (true) {
    while (buffer.length < 9 || (buffer.length as i64) < 9 + (((buffer[1] as i64) << 8) | (buffer[2] as i64))) {
      const got = await conn.read(16384);
      if (got.length === 0) return "closed";
      for (const b of got) buffer.push(b);
    }
    const length = ((buffer[1] as i64) << 8) | (buffer[2] as i64);
    const f = buffer.splice(0, 9 + length);
    const id = ((f[7] as i64) << 8) | (f[8] as i64);
    if (f[3] === 3) return "reset " + String(f[12]) + " on stream " + String(id);
    if (f[3] === 7) return "goaway " + String(f[16]);
    if (f[3] === 1) {
      // :status is a static table entry, or a literal of three digits.
      if (f[9] === 136) return "200";
      return new TextDecoder().decode(f.slice(11, 14));
    }
  }
}

// Trailers for stream id, then a request on stream then using the entry they added to the table.
function late(id: i64, then: i64): u8[] {
  let trailers: u8[] = [64 as u8];
  text(trailers, "x-t");
  text(trailers, "1");
  let out = frame(1, 5, id, trailers);
  for (const b of frame(1, 5, then, block("x-b", "2", 0, [190 as u8]))) out.push(b);
  return out;
}

// The next status, reset or goaway other than a refused stream's own reset.
async function answer(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string> throws IoError | AbortError {
  while (true) {
    const got = await next(conn, buffer);
    if (!got.startsWith("reset 0") && got !== "reset 8 on stream 1") return got;
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const server = await serve({ port: 0, hostname: "127.0.0.1", maxBodySize: 1000, idleTimeout: 1000 }, async (req: Request) => {
    if (req.headers.get("x-a") === "slow") await sleep(2500);
    return new Response("ok");
  });
  const none: u8[] = [];
  let first = frame(1, 4, 1, block("x-a", "1", 0, none));
  const body: u8[] = new Array(2000).fill(0 as u8);
  for (const b of frame(0, 0, 1, body)) first.push(b);
  let conn = await open(server.port, first);
  let buffer: u8[] = [];
  let was = await answer(conn, buffer);
  await conn.write(late(1, 3));
  console.log("refused for its body: " + was + ", then " + (await answer(conn, buffer)));

  first = frame(1, 0, 1, block("x-a", "y".repeat(16000), 0, none));
  for (const b of frame(9, 4, 1, block("x-d", "y".repeat(4000), 0, none).slice(6))) first.push(b);
  conn = await open(server.port, first);
  buffer = [];
  was = await answer(conn, buffer);
  await conn.write(late(1, 3));
  console.log("refused for its headers: " + was + ", then " + (await answer(conn, buffer)));

  // Beside an answer still being made, which keeps the connection from being idle.
  first = frame(1, 5, 1, block("x-a", "slow", 0, none));
  for (const b of frame(1, 4, 3, block("x-a", "1", 0, none))) first.push(b);
  conn = await open(server.port, first);
  buffer = [];
  was = await answer(conn, buffer);
  await conn.write(late(3, 5));
  console.log("refused for stopping: " + was + ", then " + (await answer(conn, buffer)));
  await answer(conn, buffer);

  first = [];
  for (let i = 0; i < 101; i++) for (const b of frame(1, 4, 1 + 2 * i, block("x-a", "1", 0, none))) first.push(b);
  conn = await open(server.port, first);
  buffer = [];
  was = await answer(conn, buffer);
  await conn.write(frame(0, 1, 1, none));
  await answer(conn, buffer);
  await conn.write(late(201, 203));
  console.log("refused past 100: " + was + ", then " + (await answer(conn, buffer)));

  // The server's first frame is its settings, 6 bytes each, the header list's limit second.
  const wide = await serve({ port: 0, hostname: "127.0.0.1", maxHeaderSize: 4294967296 }, async (_req) => new Response("ok"));
  conn = await open(wide.port, none);
  buffer = [];
  while (buffer.length < 21) for (const b of await conn.read(100)) buffer.push(b);
  console.log("header list limit:", ((buffer[17] as i64) << 24) | ((buffer[18] as i64) << 16) | ((buffer[19] as i64) << 8) | (buffer[20] as i64));
}

// case: h2_small_frames
// mode: release
// expect: 100000 frames of 1 byte: read whole, kept little, few window updates
// expect: a client that stops reading: closed
// A body a byte a frame costs neither memory nor a write for each, and a client that leaves its
// answers unread past writeTimeout loses its connection, though it goes on reading later.
function frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let out: u8[] = [];
  for (const v of [n >> 16, n >> 8, n, kind, flags, id >> 24, id >> 16, id >> 8, id]) out.push((v & 255) as u8);
  for (const b of payload) out.push(b);
  return out;
}

function starts(): u8[] {
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  // Settings giving each stream a window of 2 GiB, then the same for the connection.
  for (const b of frame(4, 0, 0, [0 as u8, 4 as u8, 127 as u8, 255 as u8, 255 as u8, 255 as u8])) out.push(b);
  for (const b of frame(8, 0, 0, [127 as u8, 255 as u8, 0 as u8, 0 as u8])) out.push(b);
  return out;
}

// A request on stream id, a POST its body is to follow or a GET.
function request(id: i64, post: boolean): u8[] {
  return frame(1, post ? 4 : 5, id, [(post ? 131 : 130) as u8, 134 as u8, 132 as u8, 1 as u8, 1 as u8, 120 as u8]);
}

// Reads frames until an answer ends, giving how many window updates came and the answer's body.
async function answered(conn: TcpStream): Promise<{ updates: i64; body: string }> throws IoError | AbortError {
  let buffer: u8[] = [];
  let updates: i64 = 0;
  let body = "";
  while (true) {
    while (buffer.length < 9 || buffer.length < 9 + (buffer[2] as usize)) {
      const got = await conn.read(16384);
      if (got.length === 0) return { updates, body: "closed" };
      for (const b of got) buffer.push(b);
    }
    const f = buffer.splice(0, 9 + (buffer[2] as i64));
    if (f[3] === 8) updates++;
    if (f[3] === 0) {
      body += new TextDecoder().decode(f.slice(9));
      if ((f[4] & 1) !== 0) return { updates, body };
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const server = await serve({ port: 0, hostname: "127.0.0.1", idleTimeout: 60000, writeTimeout: 30000 }, async (req: Request) => {
    const body = await req.bytes();
    return new Response(String(body.length));
  });
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  await conn.write(starts());
  await conn.write(request(1, true));
  const reading = spawn(answered(conn.clone()));
  let some: u8[] = [];
  for (let i = 0; i < 1000; i++) for (const b of frame(0, 0, 1, [1 as u8])) some.push(b);
  const before = process.memoryUsage().heapUsed;
  for (let i = 0; i < 100; i++) await conn.write(some.clone());
  await conn.write(frame(0, 1, 1, []));
  const got = await reading;
  const kept = process.memoryUsage().heapUsed - before;
  console.log("100000 frames of 1 byte: " + (got.body === "100000" ? "read whole" : got.body) + ", " + (kept < 8000000 ? "kept little" : "kept " + String(kept)) + ", " + (got.updates < 100 ? "few" : String(got.updates)) + " window updates");

  const slow = await serve({ port: 0, hostname: "127.0.0.1", idleTimeout: 60000, writeTimeout: 300 }, async (_req) => new Response("b".repeat(20000000)));
  const lazy = await TcpStream.connect("127.0.0.1", slow.port);
  await lazy.write(starts());
  await lazy.write(request(1, false));
  await sleep(1500);
  let ended = "closed";
  try {
    while (true) {
      const got = await lazy.read(1000000, AbortSignal.timeout(5000));
      if (got.length === 0) break;
    }
  } catch (e) {
    if (e instanceof AbortError) ended = "still open";
  }
  console.log("a client that stops reading:", ended);
}

// case: h2_stop_unread
// expect: all of it: 300000
// expect: stopped within its limit: true
// A server that stops waits for a client still reading: closing while the client sends would reset
// the connection, and lose what it hadn't read. One that reads nothing is cut at the limit.
function frame(kind: u8, flags: u8, id: u8, payload: u8[]): u8[] {
  return [0, 0, payload.length as u8, kind, flags, 0, 0, 0, id, ...payload];
}

function opening(): u8[] {
  const wide: u8[] = [0, 4, 0, 255, 255, 255];
  const ask: u8[] = [0x82, 0x86, 0x84, 0x01, 1, 104];
  return [
    ...new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"),
    ...frame(4, 0, 0, wide),
    ...frame(8, 0, 0, [0, 255, 255, 255]),
    ...frame(1, 5, 1, ask),
  ];
}

async function reading(port: i64, asked: shared<{ n: Atomic<i64> }>): Promise<i64> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(opening());
  while (asked.n.load() < 2) await sleep(1);
  await sleep(200);
  let held: u8[] = [];
  let got: i64 = 0;
  while (true) {
    await conn.write(frame(8, 0, 0, [0, 0, 0, 1]));
    await sleep(5);
    const some = await conn.read(16384);
    if (some.length === 0) return got;
    for (const b of some) held.push(b);
    while (held.length >= 9) {
      const n = ((held[0] as i64) << 16) | ((held[1] as i64) << 8) | (held[2] as i64);
      if ((held.length as i64) < 9 + n) break;
      const f = held.splice(0, 9 + n);
      if (f[3] === 0) got += n;
      if (f[3] === 6) await conn.write(frame(6, 1, 0, f.slice(9)));
    }
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  for (const reads of [true, false]) {
    const asked = shared({ n: new Atomic(0) });
    const seen = asked.clone();
    const server = await serve({ port: 0, hostname: "127.0.0.1", writeTimeout: 2000 }, async (_req) => {
      seen.n.store(1);
      return new Response("x".repeat(reads ? 300000 : 8000000));
    });
    if (reads) {
      const got = spawn(reading(server.port, asked.clone()));
      while (asked.n.load() === 0) await sleep(1);
      await sleep(50);
      server.stop();
      asked.n.store(2);
      try {
        console.log("all of it:", await got);
      } catch (e) {
        console.log("cut:", e.message);
      }
      await server.finished;
    } else {
      const conn = await TcpStream.connect("127.0.0.1", server.port);
      await conn.write(opening());
      while (asked.n.load() === 0) await sleep(1);
      const from = Date.now();
      server.stop();
      await server.finished;
      const took = Date.now() - from;
      console.log("stopped within its limit:", took > 500 && took < 8000);
    }
  }
}

// case: h2_client_goaway
// expect: open streams: 1 whole 300000, 3 whole 5, 5 refused
// expect: not reading: closed at the limit
// expect: half closed: 1 whole 3000000
// A client that says GOAWAY has the streams it opened finished, one whose request is still
// arriving included, and opens no more. One that then reads nothing is cut at writeTimeout, 5
// seconds where it is 0. A client that shuts its own side while the server stops still gets the
// rest.
function frame(kind: u8, flags: u8, id: u8, payload: u8[]): u8[] {
  return [0, 0, payload.length as u8, kind, flags, 0, 0, 0, id, ...payload];
}

function opening(wide: boolean): u8[] {
  const start = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  if (!wide) return [...start, ...frame(4, 0, 0, [])];
  return [...start, ...frame(4, 0, 0, [0, 4, 0, 255, 255, 255]), ...frame(8, 0, 0, [0, 255, 255, 255])];
}

const get: u8[] = [0x82, 0x86, 0x84, 0x01, 1, 104];
const post: u8[] = [0x83, 0x86, 0x84, 0x01, 1, 104];
const bye: u8[] = [0, 0, 0, 0, 0, 0, 0, 0];

// What each stream got, until the connection closes or all of them ended.
async function read(conn: Ref<TcpStream>, streams: i64, answers: boolean): Promise<string> {
  let held: u8[] = [];
  let got = new Map<i64, i64>();
  let ends = new Map<i64, string>();
  try {
    while ((ends.size as i64) < streams) {
      const some = await conn.read(16384);
      if (some.length === 0) break;
      for (const b of some) held.push(b);
      let at: usize = 0;
      while (held.length - at >= 9) {
        const n = ((held[at] as usize) << 16) | ((held[at + 1] as usize) << 8) | (held[at + 2] as usize);
        if (held.length - at < 9 + n) break;
        const kind = held[at + 3];
        const ended = (held[at + 4] & 1) !== 0;
        const id = held[at + 8] as i64;
        if (kind === 0) got.set(id, (got.get(id) ?? 0) + (n as i64));
        if (kind === 0 && n > 0 && answers) {
          const more: u8[] = [0, 0, (n >> 8) as u8, (n & 255) as u8];
          await conn.write([...frame(8, 0, 0, more.clone()), ...frame(8, 0, id as u8, more)]);
        }
        if (kind === 6 && !ended && answers) await conn.write(frame(6, 1, 0, bye.clone()));
        if (kind === 3) ends.set(id, "refused");
        if (kind === 0 && ended) ends.set(id, "whole " + String(got.get(id) ?? 0));
        at += 9 + n;
      }
      held.splice(0, at as i64);
    }
  } catch (_e) {
    return "broken";
  }
  if (ends.size === 0) return "cut";
  return [...ends.keys()].sort((a, b) => a - b).map((id) => String(id) + " " + (ends.get(id) ?? "")).join(", ");
}

async function main(): Promise<void> throws IoError | AbortError {
  const asked = shared({ n: new Atomic(0) });
  const seen = asked.clone();
  const handler = async (req: Request): Promise<Response> => {
    if (req.method === "POST") return new Response(await req.text());
    const n = seen.n.add(1);
    return new Response("x".repeat(n === 0 ? 300000 : n === 1 ? 8000000 : 3000000));
  };
  const server = await serve({ port: 0, hostname: "127.0.0.1", writeTimeout: 0 }, handler);
  const one = await TcpStream.connect("127.0.0.1", server.port);
  await one.write([...opening(false), ...frame(1, 5, 1, get.clone()), ...frame(1, 4, 3, post.clone())]);
  while (asked.n.load() < 1) await sleep(1);
  await one.write([...frame(7, 0, 0, bye.clone()), ...frame(1, 5, 5, get.clone())]);
  await one.write(frame(0, 1, 3, new TextEncoder().encode("hello")));
  console.log("open streams:", await read(one, 3, true));

  const two = await TcpStream.connect("127.0.0.1", server.port);
  await two.write([...opening(true), ...frame(1, 5, 1, get.clone())]);
  while (asked.n.load() < 2) await sleep(1);
  await two.write(frame(7, 0, 0, bye.clone()));
  await sleep(7000);
  const left = await read(two, 1, false);
  console.log("not reading:", left === "cut" || left === "broken" ? "closed at the limit" : left);

  const three = await TcpStream.connect("127.0.0.1", server.port);
  await three.write([...opening(true), ...frame(1, 5, 1, get.clone())]);
  while (asked.n.load() < 3) await sleep(1);
  server.stop();
  await sleep(50);
  three.shutdown("write");
  await sleep(100);
  console.log("half closed:", await read(three, 1, false));
  await server.finished;
}
// case: h2_frames_written_together
// expect: the answer: 20000 bytes
// expect: fewer writes than frames: true
// Small frames queued together go out in one write. Each write is at least one TLS record, whose
// header is sent in the open, so a relay between the two ends counts them: there were more
// than the 2000 chunks when each frame was written by itself.
import { readFileSync } from "node:fs";

async function* parts(): AsyncGenerator<string> {
  for (let i = 0; i < 2000; i++) yield "ten bytes!";
}

// Passes what from sends on to to, and counts the TLS records of application data in it.
async function relay(from: TcpStream, to: TcpStream): Promise<i64> {
  let records: i64 = 0;
  let held: u8[] = [];
  try {
    while (true) {
      const got = await from.read(16384);
      if (got.length === 0) break;
      for (const b of got) held.push(b);
      let at: usize = 0;
      while (held.length - at >= 5) {
        const n = ((held[at + 3] as usize) << 8) | (held[at + 4] as usize);
        if (held.length - at < 5 + n) break;
        if (held[at] === 23) records++;
        at += 5 + n;
      }
      held.splice(0, at as i64);
      await to.write(got);
    }
  } catch (_e) {}
  to.shutdown();
  return records;
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  const server = await serve({ port: 0, hostname: "127.0.0.1", tls: keys }, async (_req) => new Response(parts()));
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const asking = spawn(ask("https://localhost:" + String(listener.port) + "/", readFileSync(dir + "ca.pem", "utf8")));
  const near = await listener.accept();
  const far = await TcpStream.connect("127.0.0.1", server.port);
  const _up = spawn(relay(near.clone(), far.clone()));
  const records = await relay(far, near);
  console.log("the answer:", await asking, "bytes");
  console.log("fewer writes than frames:", records > 0 && records < 1900 ? "true" : String(records));
}

async function ask(url: string, ca: string): Promise<i64> {
  try {
    const res = await fetch(url, { tls: { ca: ca } });
    const text = await res.text();
    return text.length as i64;
  } catch (e) {
    console.log(e.message);
    return -1;
  }
}
// case: h2_last_frame_ends
// expect: small: HEADERS, DATA 5 end
// expect: two frames: HEADERS, DATA 16384, DATA 3616 end
// expect: empty: HEADERS end
// expect: streamed: HEADERS, DATA 5, DATA 0 end
// An answer whose length is known ends with its last DATA frame, not an empty one after it.
async function* parts(): AsyncGenerator<string> {
  yield "hello";
}

async function frames(port: i64, what: string, path: u8): Promise<void> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"));
  await conn.write([0, 0, 0, 4, 0, 0, 0, 0, 0]);
  // GET /<path> to host x, ending the request.
  await conn.write([0, 0, 9, 1, 5, 0, 0, 0, 1, 130, 134, 4, 2, 47, path, 1, 1, 120]);
  let held: u8[] = [];
  let seen: string[] = [];
  while (true) {
    while (held.length < 9 || held.length < 9 + (((held[1] as usize) << 8) | (held[2] as usize))) {
      const got = await conn.read(16384);
      assert(got.length > 0, "closed");
      for (const b of got) held.push(b);
    }
    const n = ((held[1] as i64) << 8) | (held[2] as i64);
    const f = held.splice(0, 9 + n);
    if (f[3] > 1) continue;
    const ended = (f[4] & 1) !== 0;
    seen.push((f[3] === 1 ? "HEADERS" : "DATA " + String(n)) + (ended ? " end" : ""));
    if (ended) break;
  }
  console.log(what + ":", seen.join(", "));
}

async function main(): Promise<void> throws IoError | AbortError {
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (req) => {
    if (req.path === "/s") return new Response("hello");
    if (req.path === "/l") return new Response("y".repeat(20000));
    if (req.path === "/e") return new Response("");
    return new Response(parts());
  });
  await frames(server.port, "small", 115);
  await frames(server.port, "two frames", 108);
  await frames(server.port, "empty", 101);
  await frames(server.port, "streamed", 103);
}
// case: h2_stop_held_windows
// expect: whole answers: 10 of 10
// Answers held at a window of 0 all end at once when it opens. The server asks with a PING whether
// they were read, so one that stops waits for a client that pauses first. Closing sooner would have
// what the client sends next reset the connection, and lose what it hasn't read.
function frame(kind: u8, flags: u8, id: u8, payload: u8[]): u8[] {
  return [0, 0, payload.length as u8, kind, flags, 0, 0, 0, id, ...payload];
}

async function main(): Promise<void> throws IoError | AbortError {
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (_req) => new Response("y".repeat(20000)));
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  let out = new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  for (const b of frame(4, 0, 0, [0, 4, 0, 0, 0, 0])) out.push(b);
  for (const b of frame(8, 0, 0, [0, 255, 255, 255])) out.push(b);
  for (let i = 0; i < 10; i++) for (const b of frame(1, 5, (2 * i + 1) as u8, [130, 132, 134, 1, 1, 120])) out.push(b);
  await conn.write(out);
  let held: u8[] = [];
  let headed = 0;
  let whole = 0;
  let got = new Map<u8, i64>();
  try {
    while (true) {
      const some = await conn.read(65536);
      if (some.length === 0) break;
      for (const b of some) held.push(b);
      let at: usize = 0;
      while (held.length - at >= 9) {
        const n = ((held[at + 1] as usize) << 8) | (held[at + 2] as usize);
        if (held.length - at < 9 + n) break;
        const kind = held[at + 3];
        const ended = (held[at + 4] & 1) !== 0;
        const id = held[at + 8];
        if (kind === 1) headed++;
        if (kind === 0) {
          const all = (got.get(id) ?? 0) + (n as i64);
          got.set(id, all);
          if (ended && all === 20000) whole++;
        }
        if (kind === 6 && !ended) await conn.write(frame(6, 1, 0, [0, 0, 0, 0, 0, 0, 0, 0]));
        at += 9 + n;
      }
      held.splice(0, at as i64);
      if (headed === 10) {
        headed = 0;
        await sleep(100);
        await conn.write(frame(4, 0, 0, [0, 4, 0, 255, 255, 255]));
        await sleep(200);
        server.stop();
        await sleep(2500);
        await conn.write(frame(8, 0, 0, [0, 0, 0, 1]));
        await sleep(100);
      }
    }
  } catch (e) {
    console.log(e.message);
  }
  console.log("whole answers:", whole, "of 10");
  await server.finished;
}
