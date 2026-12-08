// case: health_checks
// expect: /healthz 200 {"status":"ok","checks":{"self":"ok"}}
// expect: /readyz 503 {"status":"fail","checks":{"db":"ok","queue":"failed","cache":"timed out after 50ms","self":"ok"}}
// expect: no-store application/json
// expect: concurrently: true
// /healthz runs only the checks marked live, /readyz all of them at once, each cut off at its
// timeout.
import { health } from "std:health";
import { testClient } from "std:testclient";
async function main(): Promise<void> {
  let app = new Router();
  health(app, [
    { name: "db", run: async () => { await sleep(40); return true; } },
    { name: "queue", run: async () => { await sleep(40); return false; } },
    { name: "cache", run: async () => { await sleep(500); return true; }, timeout: 50 },
    { name: "self", run: async () => true, live: true },
  ]);
  const client = testClient(app);
  const live = await client.get("/healthz");
  console.log("/healthz", live.status, await live.text());
  const began = Date.now();
  const ready = await client.get("/readyz");
  const took = Date.now() - began;
  console.log("/readyz", ready.status, await ready.text());
  console.log(ready.headers.get("cache-control"), ready.headers.get("content-type"));
  console.log("concurrently:", took < 400);
}
// case: health_ready_fails_while_draining
// expect: before: 200
// expect: during: 503 {"status":"draining","checks":{"slow":"ok"}}
// expect: finished
// Once serve stops accepting, a readiness check still in flight answers 503 "draining".
import { health } from "std:health";
async function ask(port: i64, path: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET " + path + " HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  health(app, [{ name: "slow", run: async () => { await sleep(200); return true; } }]);
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false }, app.handler());
  const before = await ask(server.port, "/readyz");
  console.log("before: " + before.split(" ")[1]);
  const during = spawn(ask(server.port, "/readyz"));
  await sleep(50);
  server.stop();
  const text = await during;
  console.log("during: " + text.split(" ")[1] + " " + text.split("\r\n\r\n")[1]);
  await server.finished;
  console.log("finished");
}
