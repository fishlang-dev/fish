// case: server_timing
// expect: db;dur=12.5, cache;desc="hit \"warm\"";dur=0.25
// expect: served true
// res.timing adds Server-Timing entries, the description quoted; serve sends them unless told not to.
import { testClient } from "std:testclient";

async function raw(port: i64): Promise<string> throws IoError | AbortError {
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

async function timed(_req: Request): Promise<Response> {
  let res = new Response("ok");
  res.timing("db", 12.5);
  res.timing("cache", 0.25, "hit \"warm\"");
  return res;
}

async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/", timed);
  const client = testClient(app);
  const res = await client.get("/");
  console.log(res.headers.get("server-timing"));
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, timed);
  const text = await raw(server.port);
  console.log("served", text.includes("server-timing: db;dur=12.5"));
  server.stop();
  await server.finished;
}
// case: server_timing_production
// env: NODE_ENV=production
// expect: default false
// expect: asked true
// With NODE_ENV=production serve leaves Server-Timing off unless serverTiming: true turns it on.
async function raw(port: i64): Promise<string> throws IoError | AbortError {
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

async function timed(_req: Request): Promise<Response> {
  let res = new Response("ok");
  res.timing("db", 3.5);
  return res;
}

async function main(): Promise<void> throws IoError | AbortError {
  const plain = await serve({ port: 0, hostname: "127.0.0.1" }, timed);
  const a = await raw(plain.port);
  console.log("default", a.includes("server-timing"));
  const asked = await serve({ port: 0, hostname: "127.0.0.1", serverTiming: true }, timed);
  const b = await raw(asked.port);
  console.log("asked", b.includes("server-timing: db;dur=3.5"));
  plain.stop();
  asked.stop();
}
// case: server_timing_name
// panic: a Server-Timing name is a token, which 'two words' isn't
// A name that isn't a token can't be written in the header.
function main() {
  let res = new Response("ok");
  res.timing("two words", 1.0);
}
