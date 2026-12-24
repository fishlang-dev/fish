// case: serve_error_built
// expect: HTTP/1.1 503 Service Unavailable|x-why: boom|sorry: boom
// expect: HTTP/1.1 503 Service Unavailable|x-why: boom|
// expect: after|HTTP/1.1 200 OK|fine
// A handler that panics gets the response serve's error option builds from the panic, HEAD
// without its body, and the server goes on serving.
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

function show(raw: string): string {
  const lines = raw.split("\r\n");
  let why = "";
  for (const line of lines) if (line.toLowerCase().startsWith("x-why:")) why = line.toLowerCase();
  return lines[0] + "|" + why + "|" + raw.split("\r\n\r\n")[1];
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
    error: (e: TaskPanic) => {
      let res = new Response("sorry: " + e.message, { status: 503 });
      res.headers.set("x-why", e.message);
      return res;
    },
  }, async (req: Request) => {
    if (req.path === "/boom") assert(false, "boom");
    return new Response("fine");
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  console.log(show(await ask(port, "GET /boom HTTP/1.1\r\nHost: h\r\n\r\n")));
  console.log(show(await ask(port, "HEAD /boom HTTP/1.1\r\nHost: h\r\n\r\n")));
  const after = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("after|" + after.split("\r\n")[0] + "|" + after.split("\r\n\r\n")[1]);
}
// case: serve_error_fallback
// expect: none|HTTP/1.1 500 Internal Server Error|
// expect: twice|HTTP/1.1 500 Internal Server Error|
// expect: after|HTTP/1.1 200 OK|fine
// Without an error option a panic gets an empty 500, as it does when the error option panics too,
// and either way the server goes on serving.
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

async function handler(req: Request): Promise<Response> {
  if (req.path === "/boom") assert(false, "boom");
  return new Response("fine");
}

async function main(): Promise<void> throws IoError | AbortError {
  const plain = shared({ port: new Atomic(0) });
  const plainSeen = plain.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { plainSeen.port.store(info.port); } }, handler));
  const twice = shared({ port: new Atomic(0) });
  const twiceSeen = twice.clone();
  spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    onListen: (info: ServeInfo) => { twiceSeen.port.store(info.port); },
    error: (e: TaskPanic) => {
      assert(e.message === "", "the error handler panics too");
      return new Response("unreached");
    },
  }, handler));
  while (plain.port.load() === 0 || twice.port.load() === 0) await sleep(1);
  const none = await ask(plain.port.load(), "GET /boom HTTP/1.1\r\nHost: h\r\n\r\n");
  console.log("none|" + none.split("\r\n")[0] + "|" + none.split("\r\n\r\n")[1]);
  const both = await ask(twice.port.load(), "GET /boom HTTP/1.1\r\nHost: h\r\n\r\n");
  console.log("twice|" + both.split("\r\n")[0] + "|" + both.split("\r\n\r\n")[1]);
  const after = await ask(twice.port.load(), "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("after|" + after.split("\r\n")[0] + "|" + after.split("\r\n\r\n")[1]);
}
// case: serve_error_http2
// expect: teapot: boom 418
// Over HTTP/2 a panicking stream's handler is answered with the error option's response too; curl
// must be on PATH and built with nghttp2.
import { spawnSync } from "node:child_process";

async function curl(args: string[]): Promise<string> {
  const out = await spawnBlocking(() => new TextDecoder().decode(spawnSync("curl", args).stdout));
  return out;
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
    error: (e: TaskPanic) => new Response("teapot: " + e.message, { status: 418 }),
  }, async (req: Request) => {
    if (req.path === "/boom") assert(false, "boom");
    return new Response("fine");
  }));
  while (found.port.load() === 0) await sleep(1);
  const got = await curl(["-s", "--http2-prior-knowledge", "-w", " %{http_code}", "http://127.0.0.1:" + String(found.port.load()) + "/boom"]);
  console.log(got);
}

// case: serve_streamed_body_panics
// expect: cut short
// expect: cut short
// expect: 200 whole
// expect: finished
// A panic in a streamed body closes its connection, which no longer counts, so the next is served
// and the server can finish.
async function* parts(bad: boolean): AsyncGenerator<string> {
  yield "wh";
  await sleep(2);
  if (bad) panic("the body broke");
  yield "ole";
}
async function main(): Promise<void> throws IoError {
  const server = await serve({ port: 0, hostname: "127.0.0.1", maxConnections: 1 }, async (req) => new Response(parts(req.path === "/bad")));
  const base = "http://127.0.0.1:" + String(server.port);
  for (let i = 0; i < 2; i++) {
    try {
      const res = await fetch(base + "/bad");
      console.log(await res.text());
    } catch (e) {
      console.log("cut short");
    }
    await sleep(50);
  }
  try {
    const res = await fetch(base + "/ok", { headers: { connection: "close" } });
    console.log(res.status, await res.text());
  } catch (e) {
    console.log(e.message);
  }
  server.stop();
  await server.finished;
  console.log("finished");
}
