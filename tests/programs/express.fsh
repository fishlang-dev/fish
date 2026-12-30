// case: express_routes_params_query_body
// expect: 200 fish-express {"id":"42","postId":"hello world","sort":"asc","tag":"fish"}
// expect: 201 application/json; charset=utf-8 {"fromMap":"widget","name":"widget","count":3}
// expect: 400 {"error":"Invalid JSON"}
// expect: 200 text/plain; charset=utf-8 echo:hello text
// expect: 404 Cannot GET /missing
// Basic Express routing: app.get, app.post, req.params, req.query, req.body with express.json
// and express.text, res.status().json(), res.type().send(), and 404 fallback.
import express from "express";

type CreateItem = { name: string; count: i64 };

async function main(): Promise<void> {
  const app = express();
  app.use((_req, res, next) => {
    res.set("X-Powered-By", "fish-express");
    next();
  });
  app.use(express.json());
  app.use(express.text());

  app.get("/users/:id/posts/:postId", (req, res) => {
    res.status(200).json({
      id: req.params["id"] ?? "",
      postId: req.params["postId"] ?? "",
      sort: req.query["sort"] ?? "none",
      tag: req.query["tag"] ?? "",
    });
  });

  app.post("/items", (req, res) => {
    const body = req.body;
    let fromMap = "";
    if (body instanceof Map) {
      const n = body.get("name");
      if (typeof n === "string") fromMap = n;
    }
    let typedName = "";
    let typedCount: i64 = 0;
    try {
      const item = req.json<CreateItem>();
      typedName = item.name;
      typedCount = item.count;
    } catch (_e) {}
    res.status(201).json({
      fromMap: fromMap,
      name: typedName,
      count: typedCount,
    });
  });

  app.post("/echo", (req, res) => {
    const b = req.body;
    const s = typeof b === "string" ? b : "";
    res.type("text").send("echo:" + s);
  });

  const r1 = await app.fetch("/users/42/posts/hello%20world?sort=asc&tag=fish");
  console.log(r1.status, r1.headers.get("x-powered-by") ?? "", await r1.text());

  const r2 = await app.fetch("/items", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: '{"name":"widget","count":3}',
  });
  console.log(r2.status, r2.headers.get("content-type") ?? "", await r2.text());

  const r2bad = await app.fetch("/items", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: "{bad",
  });
  console.log(r2bad.status, await r2bad.text());

  const r3 = await app.fetch("/echo", {
    method: "POST",
    headers: { "Content-Type": "text/plain" },
    body: "hello text",
  });
  console.log(r3.status, r3.headers.get("content-type") ?? "", await r3.text());

  const r404 = await app.fetch("/missing");
  console.log(r404.status, (await r404.text()).trim());
}
// case: express_middleware_next_and_shortcircuit
// expect: 401 {"error":"unauthorized"}
// expect: 200 /panel {"ok":true,"path":"/admin/panel"}
// expect: 200 1 {"step":2}
// expect: 200 v1 {"pong":true}
// expect: 200 {"deleted":"99"}
// expect: 204 No Content
// expect: 301 /new
// Async and sync middleware chaining with next(), path-prefixed short-circuiting middleware,
// multiple route handlers, mounted express.Router(), sendStatus, and redirect.
import express from "express";

async function main(): Promise<void> {
  const app = express();

  app.usePath("/admin", async (req, res, next) => {
    await sleep(1);
    if (req.get("x-token") !== "secret") {
      res.status(401).json({ error: "unauthorized" });
      return;
    }
    res.set("X-Admin-Path", req.path);
    next();
  });

  app.get("/admin/panel", (req, res) => {
    res.json({ ok: true, path: req.path });
  });

  app.get(
    "/multi",
    (_req, res, next) => {
      res.set("X-Step", "1");
      next();
    },
    async (_req, res) => {
      await sleep(1);
      res.json({ step: 2 });
    },
  );

  const api = express.Router();
  api.use((_req, res, next) => {
    res.set("X-Api", "v1");
    next();
  });
  api.get("/ping", (_req, res) => {
    res.json({ pong: true });
  });
  api.delete("/things/:id", (req, res) => {
    res.status(200).json({ deleted: req.params["id"] ?? "" });
  });
  app.mount("/api/v1", api);

  app.put("/empty", (_req, res) => {
    res.sendStatus(204);
  });
  app.get("/old", (_req, res) => {
    res.redirect(301, "/new");
  });

  const denied = await app.fetch("/admin/panel");
  console.log(denied.status, await denied.text());

  const allowed = await app.fetch("/admin/panel", {
    headers: { "X-Token": "secret" },
  });
  console.log(
    allowed.status,
    allowed.headers.get("x-admin-path") ?? "",
    await allowed.text(),
  );

  const multi = await app.fetch("/multi");
  console.log(multi.status, multi.headers.get("x-step") ?? "", await multi.text());

  const ping = await app.fetch("/api/v1/ping");
  console.log(ping.status, ping.headers.get("x-api") ?? "", await ping.text());

  const del = await app.fetch("/api/v1/things/99", { method: "DELETE" });
  console.log(del.status, await del.text());

  const empty = await app.fetch("/empty", { method: "PUT" });
  console.log(empty.status, await empty.text());

  const redir = await app.fetch("/old");
  console.log(redir.status, redir.headers.get("location") ?? "");
}
// case: express_listen_port_zero
// expect: listening true
// expect: 200 {"hello":"world","from":"live"}
// expect: 201 {"created":"item-1"}
// expect: stopped
// app.listen on port 0 serves real loopback HTTP requests over serve and stops cleanly.
import express from "std:express";

type Body = { name: string };

async function main(): Promise<void> throws IoError | AbortError {
  const app = express();
  app.use(express.json());
  app.get("/hello/:who", (req, res) => {
    res.json({
      hello: req.params["who"] ?? "",
      from: req.query["from"] ?? "",
    });
  });
  app.post("/create", (req, res) => {
    let name = "";
    try {
      const b = req.json<Body>();
      name = b.name;
    } catch (_e) {}
    res.status(201).json({ created: name });
  });

  const server = await app.listen({ port: 0, host: "127.0.0.1" }, (info) => {
    console.log("listening", info.port > 0);
  });
  const base = "http://127.0.0.1:" + String(server.port);
  const r1 = await fetch(base + "/hello/world?from=live");
  console.log(r1.status, await r1.text());
  const r2 = await fetch(base + "/create", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: '{"name":"item-1"}',
  });
  console.log(r2.status, await r2.text());
  server.stop();
  await server.finished;
  console.log("stopped");
}
// case: express_headers_security_and_fetch_request
// expect: 200 ok-val missing
// expect: 302 /safeX-Evil: 1
// expect: 201 first {"ok":true}
// expect: 201 secret {"name":"req-obj"}
// Header names with whitespace/colon/CRLF are ignored, CRLF/NUL in values and redirect Location
// are stripped, status()/set() after headersSent are ignored, and app.fetch(new Request(...))
// preserves method, headers, and body.
import express from "express";

async function main(): Promise<void> {
  const app = express();
  app.use(express.json());

  app.get("/crlf", (_req, res) => {
    res.set("X-Good", "ok-\r\nval\0");
    res.set("Bad Name", "ignored");
    res.set("Bad:Name", "ignored");
    res.set("Bad\r\nName", "ignored");
    res.send("done");
  });

  app.get("/redir", (_req, res) => {
    res.redirect("/safe\r\nX-Evil: 1");
  });

  app.get("/double", (_req, res) => {
    res.status(201).set("X-Order", "first").json({ ok: true });
    res.status(500).set("X-Order", "second").send("ignored");
  });

  app.post("/echo-req", (req, res) => {
    res.status(201).set("X-Seen", req.get("x-auth") ?? "").json(req.body);
  });

  const c = await app.fetch("/crlf");
  console.log(
    c.status,
    c.headers.get("x-good") ?? "",
    c.headers.get("bad name") ?? "missing",
  );

  const rd = await app.fetch("/redir");
  console.log(rd.status, rd.headers.get("location") ?? "");

  const dbl = await app.fetch("/double");
  console.log(dbl.status, dbl.headers.get("x-order") ?? "", await dbl.text());

  const req = new Request("http://localhost/echo-req", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Auth": "secret",
    },
    body: '{"name":"req-obj"}',
  });
  const fromReq = await app.fetch(req);
  console.log(
    fromReq.status,
    fromReq.headers.get("x-seen") ?? "",
    await fromReq.text(),
  );
}
