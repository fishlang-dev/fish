// case: node_http_server
// expect: listening 127.0.0.1 IPv4 true
// expect: 201 text/plain 5 /hello?x=1 a, b
// expect: hello GET
// expect: 404 missing
// expect: closed
// createServer's listener gets each request's method, path and query, and lowercase headers;
// setHeader and writeHead set the response's headers, write and end its body, and listen serves
// until its signal aborts.
import http from "node:http";

async function client(found: shared<{ port: Atomic<i64> }>, stop: AbortController): Promise<void> {
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  try {
    let headers = new Headers();
    headers.append("x-two", "a");
    headers.append("x-two", "b");
    const a = await fetch(base + "/hello?x=1", { headers: headers });
    const body = await a.text();
    console.log(a.status, a.headers.get("content-type") ?? "", a.headers.get("x-n") ?? "", a.headers.get("x-url") ?? "", a.headers.get("x-two") ?? "");
    console.log(body);
    const b = await fetch(base + "/nope");
    const missing = await b.text();
    console.log(b.status, missing);
  } catch (e) {
    console.log("failed", e.message);
  }
  stop.abort();
}

async function main(): Promise<void> throws IoError {
  const server = http.createServer((req, res) => {
    try {
      if (req.url !== "/hello?x=1") {
        res.writeHead(404);
        res.end("missing");
        return;
      }
      res.setHeader("X-Url", req.url);
      res.setHeader("X-Two", req.headers["x-two"] ?? "");
      res.writeHead(201, { "Content-Type": "text/plain", "X-N": 5 });
    } catch (_e) {}
    res.write("hello ");
    res.end(req.method);
  });
  const stop = new AbortController();
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(client(found, stop.clone()));
  await server.listen({ port: 0, host: "127.0.0.1", signal: stop.signal }, (address) => {
    console.log("listening", address.address, address.family, address.port > 0);
    seen.port.store(address.port);
  });
  console.log("closed");
}
// case: node_http_async_listener
// expect: 200 later
// expect: a, b
// An async listener can await before it answers, and a response can be ended from a task it starts.
import { createServer, ServerResponse } from "node:http";

async function finish(res: ServerResponse): Promise<void> {
  await sleep(5);
  try {
    res.setHeader("X-Many", ["a", "b"]);
  } catch (_e) {}
  res.end("later");
}

async function client(found: shared<{ port: Atomic<i64> }>, stop: AbortController): Promise<void> {
  while (found.port.load() === 0) await sleep(1);
  try {
    const r = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/");
    const text = await r.text();
    console.log(r.status, text);
    console.log(r.headers.get("x-many") ?? "");
  } catch (e) {
    console.log("failed", e.message);
  }
  stop.abort();
}

async function main(): Promise<void> throws IoError {
  const server = createServer(async (_req, res) => {
    await sleep(5);
    spawn(finish(res));
  });
  const stop = new AbortController();
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(client(found, stop.clone()));
  await server.listen({ port: 0, host: "127.0.0.1", signal: stop.signal }, (address) => {
    seen.port.store(address.port);
  });
}
// case: node_http_close
// expect: 0
// expect: stopped
// close() stops the server, so a listen after it settles once it has started.
import { createServer } from "node:http";

async function main(): Promise<void> throws IoError {
  const server = createServer((_req, res) => {
    res.end();
  });
  console.log(server.address().port);
  server.close();
  await server.listen(0);
  console.log("stopped");
}
