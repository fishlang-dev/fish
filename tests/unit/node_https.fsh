// Unit tests for node:https (createServer, createServerAsync, Server, Agent, globalAgent,
// ClientRequest, request, get), module registration, capabilities, and survey.
import { readFileSync } from "std:fs";
import { join } from "std:path";
import type { IncomingMessage } from "std:http";
import {
  Agent,
  ClientRequest,
  Server,
  createServer,
  createServerAsync,
  get,
  globalAgent,
  request,
} from "../../src/std/modules/https.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { NODE_MODULES } from "../../src/noderesolve.fsh";
import { STD_MODULES, stdModule, stdModuleNames } from "../../src/std.fsh";
import { featureOf } from "../../src/survey.fsh";
import { root, same } from "./support.fsh";

function tlsFixture(name: string): string {
  try {
    return readFileSync(join(root(), "tests", "fixtures", "tls", name), "utf8");
  } catch (e) {
    assert(false, `can't read TLS fixture ${name}: ${e.message}`);
    return "";
  }
}

async function readChunksText(res: IncomingMessage): Promise<string> {
  let bytes: u8[] = [];
  for await (const chunk of res) {
    for (const b of chunk) bytes.push(b);
  }
  return new TextDecoder().decode(bytes);
}

test("node:https module registration, capabilities, and survey", () => {
  assert(STD_MODULES["https"] !== undefined, "STD_MODULES should contain https");
  assert(NODE_MODULES.has("https"), "NODE_MODULES should contain https");
  same(stdModule("node:https") ?? "", "https", "stdModule(node:https)");
  same(stdModule("https") ?? "", "https", "stdModule(https)");
  same(stdModule("std:https") ?? "", "https", "stdModule(std:https)");
  assert(stdModuleNames().includes("https"), "stdModuleNames includes https");

  for (const name of [
    "createServer",
    "createServerAsync",
    "Server",
    "ClientRequest",
    "request",
    "get",
  ]) {
    const needs = moduleNeeds("https", name);
    same(
      needs === undefined ? "undefined" : needs.join(","),
      "net",
      `capability for https.${name}`,
    );
  }
  for (const name of ["Agent", "globalAgent"]) {
    const needs = moduleNeeds("https", name);
    same(
      needs === undefined ? "undefined" : needs.join(","),
      "",
      `capability for https.${name}`,
    );
  }

  same(
    featureOf("nodeBuiltins", "https") ?? "",
    "Node built-ins",
    "survey should report node:https as implemented in std (not a planned feature)",
  );
});

test("Agent and globalAgent defaults", () => {
  same(globalAgent.protocol, "https:", "globalAgent protocol");
  same(String(globalAgent.defaultPort), "443", "globalAgent defaultPort");
  assert(globalAgent.keepAlive, "globalAgent keepAlive default");

  try {
    const custom = new Agent({
      keepAlive: false,
      maxSockets: 16,
      timeout: 5000,
      rejectUnauthorized: true,
    });
    same(custom.protocol, "https:", "Agent protocol");
    same(String(custom.defaultPort), "443", "Agent defaultPort");
    assert(!custom.keepAlive, "Agent keepAlive false");
    same(String(custom.maxSockets), "16", "Agent maxSockets");
    same(String(custom.timeout), "5000", "Agent timeout");
    custom.destroy();
  } catch (e) {
    assert(false, "new Agent threw unexpectedly: " + e.message);
  }
});

test("unsupported TLS security options fail closed with TypeError", () => {
  const cert = tlsFixture("server.pem");
  const key = tlsFixture("server-key.pem");

  let reqCertThrew = false;
  try {
    const _s = createServer({ key: key, cert: cert, requestCert: true });
  } catch (e) {
    reqCertThrew = e instanceof TypeError;
  }
  assert(reqCertThrew, "createServer with requestCert: true must throw TypeError");

  let passThrew = false;
  try {
    const _s = createServer({ key: key, cert: cert, pass: "secret" });
  } catch (e) {
    passThrew = e instanceof TypeError;
  }
  assert(passThrew, "createServer with pass must throw TypeError");

  let passphraseThrew = false;
  try {
    const _s = createServer({ key: key, cert: cert, passphrase: "secret" });
  } catch (e) {
    passphraseThrew = e instanceof TypeError;
  }
  assert(passphraseThrew, "createServer with passphrase must throw TypeError");

  let setCtxReqCertThrew = false;
  let setCtxPassThrew = false;
  try {
    const s = createServer({ key: key, cert: cert });
    try {
      s.setSecureContext({ key: key, cert: cert, requestCert: true });
    } catch (e) {
      setCtxReqCertThrew = e instanceof TypeError;
    }
    try {
      s.setSecureContext({ key: key, cert: cert, passphrase: "secret" });
    } catch (e) {
      setCtxPassThrew = e instanceof TypeError;
    }
  } catch (e) {
    assert(false, "createServer failed unexpectedly: " + e.message);
  }
  assert(
    setCtxReqCertThrew,
    "setSecureContext with requestCert: true must throw TypeError",
  );
  assert(
    setCtxPassThrew,
    "setSecureContext with passphrase must throw TypeError",
  );

  let agentServernameThrew = false;
  try {
    const _a = new Agent({ servername: "other.example" });
  } catch (e) {
    agentServernameThrew = e instanceof TypeError;
  }
  assert(agentServernameThrew, "new Agent with servername must throw TypeError");

  let agentPassphraseThrew = false;
  try {
    const _a = new Agent({ passphrase: "secret" });
  } catch (e) {
    agentPassphraseThrew = e instanceof TypeError;
  }
  assert(agentPassphraseThrew, "new Agent with passphrase must throw TypeError");

  let reqServernameThrew = false;
  try {
    const _r = request("https://127.0.0.1:443/", {
      servername: "other.example",
    });
  } catch (e) {
    reqServernameThrew = e instanceof TypeError;
  }
  assert(reqServernameThrew, "request with servername must throw TypeError");

  let reqPassphraseThrew = false;
  try {
    const _r = request("https://127.0.0.1:443/", { passphrase: "secret" });
  } catch (e) {
    reqPassphraseThrew = e instanceof TypeError;
  }
  assert(reqPassphraseThrew, "request with passphrase must throw TypeError");
});

test("createServer validates cert and key, and request validates headers", () => {
  let missingBoth = false;
  try {
    const _s = createServer({});
  } catch (e) {
    missingBoth = e instanceof TypeError;
  }
  assert(missingBoth, "createServer({}) should throw TypeError");

  let missingKey = false;
  try {
    const _s = createServer({ cert: "CERT_ONLY" });
  } catch (e) {
    missingKey = e instanceof TypeError;
  }
  assert(missingKey, "createServer without key should throw TypeError");

  let missingCert = false;
  try {
    const _s = createServer({ key: "KEY_ONLY" });
  } catch (e) {
    missingCert = e instanceof TypeError;
  }
  assert(missingCert, "createServer without cert should throw TypeError");

  let badHeaderName = false;
  try {
    const _r = request("https://127.0.0.1:443/", {
      headers: { "Bad Header": "ok" },
    });
  } catch (e) {
    badHeaderName = e instanceof TypeError;
  }
  assert(badHeaderName, "request() should reject invalid header name");

  let badHeaderValue = false;
  try {
    const req = request("https://127.0.0.1:443/");
    req.setHeader("X-Ok", "1");
    same(req.getHeader("x-ok") ?? "", "1", "getHeader case-insensitive");
    req.removeHeader("X-OK");
    assert(req.getHeader("x-ok") === null, "removeHeader removes header");
    req.setHeader("X-Ok", "bad\r\nInject: 1");
  } catch (e) {
    badHeaderValue = e instanceof TypeError;
  }
  assert(badHeaderValue, "setHeader() should reject CRLF in header value");
});

test(
  "https.createServer, https.get, and https.request over local TLS with cert verification",
  async () => {
    const cert = tlsFixture("server.pem");
    const key = tlsFixture("server-key.pem");
    const ca = tlsFixture("ca.pem");

    let serverOpt: Server | null = null;
    try {
      serverOpt = createServerAsync(
        { key: key, cert: cert },
        async (req, res) => {
          try {
            if (req.url === "/hello?a=1" && req.method === "GET") {
              res.setHeader("X-Echo", req.headers["x-client"] ?? "");
              res.setHeader("Content-Type", "text/plain");
              res.writeHead(200);
              res.write("hello ");
              res.end("https");
              return;
            }
            if (req.url === "/echo" && req.method === "POST") {
              const body = await req.text();
              res.setHeader("Content-Type", "text/plain");
              res.setHeader("X-Custom", req.headers["x-custom"] ?? "");
              res.setHeader("X-Removed", req.headers["x-removed"] ?? "none");
              res.writeHead(201);
              res.end("POST:" + body);
              return;
            }
            if (req.url === "/slow" && req.method === "GET") {
              await sleep(500);
              res.writeHead(200);
              res.end("late");
              return;
            }
            res.writeHead(404);
            res.end("not found");
          } catch (_e) {}
        },
      );
    } catch (e) {
      assert(false, "createServerAsync threw: " + e.message);
      return;
    }
    const server: Server = serverOpt!;

    const events = shared({
      listened: new Atomic(0),
      closed: new Atomic(0),
      port: new Atomic(0),
    });
    const evListen = events.clone();
    const evClose = events.clone();
    const evPort = events.clone();
    server.onListening(move () => {
      evListen.listened.store(1);
    });
    server.onClose(move () => {
      evClose.closed.store(1);
    });

    const stop = new AbortController();
    const stopForServer = stop.clone();
    const serverForTask = server.clone();
    const serverTask = spawn(async () => {
      try {
        await serverForTask.listen(
          { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
          (addr) => {
            evPort.port.store(addr.port);
          },
        );
      } catch (_e) {}
    });

    while (events.port.load() === 0) await sleep(1);
    const port = events.port.load();
    const base = "https://127.0.0.1:" + String(port);
    same(String(server.address().port), String(port), "server.address().port");
    assert(server.listening, "server.listening should be true");
    same(String(events.listened.load()), "1", "onListening fired");

    let failure = "";
    try {
      // 1. https.get with URL string and CA cert
      let h1: Record<string, string> = {};
      h1["X-Client"] = "fish-https-get";
      const r1 = await get(base + "/hello?a=1", {
        ca: ca,
        headers: h1,
      });
      same(String(r1.statusCode), "200", "GET statusCode");
      same(r1.statusMessage, "OK", "GET statusMessage");
      same(r1.httpVersion, "1.1", "GET httpVersion");
      same(r1.headers["x-echo"] ?? "", "fish-https-get", "GET echoed header");
      assert(r1.rawHeaders.length >= 2, "GET rawHeaders populated");
      const text1 = await readChunksText(r1);
      same(text1, "hello https", "GET body via for await");

      // 2. https.get with options object (default protocol https:) + callback
      const cbBox = shared({ seen: new Lock<string[]>([]) });
      const cbWriter = cbBox.clone();
      let h2: Record<string, string> = {};
      h2["X-Client"] = "from-opts";
      const r2 = await get(
        {
          hostname: "127.0.0.1",
          port: port,
          path: "/hello?a=1",
          ca: ca,
          headers: h2,
        },
        move (res) => {
          const line =
            String(res.statusCode) +
            "|" +
            res.statusMessage +
            "|" +
            (res.headers["x-echo"] ?? "");
          cbWriter.seen.update((s) => {
            s.push(line.clone());
          });
        },
      );
      const cbSeen = cbBox.seen.update((s): string =>
        s.length > 0 ? s[0].clone() : "",
      );
      same(cbSeen, "200|OK|from-opts", "GET callback + options object");
      same(await readChunksText(r2), "hello https", "GET options body");

      // 3. https.request POST with body, custom headers, setHeader, removeHeader
      let h3: Record<string, string> = {};
      h3["X-Custom"] = "v1";
      h3["X-Removed"] = "gone";
      const req: ClientRequest = request(base + "/echo", {
        method: "POST",
        ca: ca,
        headers: h3,
      });
      req.setHeader("X-Custom", "v2");
      req.removeHeader("X-Removed");
      assert(req.write("part1-"), "write() returns true before end()");
      const r3 = await req.end("part2");
      assert(!req.write("ignored"), "write() returns false after end()");
      same(String(r3.statusCode), "201", "POST statusCode");
      same(r3.statusMessage, "Created", "POST statusMessage");
      same(r3.headers["x-custom"] ?? "", "v2", "POST X-Custom header");
      same(r3.headers["x-removed"] ?? "", "none", "POST removed header");
      same(await readChunksText(r3), "POST:part1-part2", "POST echoed body");

      // 4. Agent carrying CA certificate
      const agent = new Agent({ ca: ca, keepAlive: true });
      let h4: Record<string, string> = {};
      h4["X-Client"] = "via-agent";
      const r4 = await get(base + "/hello?a=1", {
        agent: agent,
        headers: h4,
      });
      same(String(r4.statusCode), "200", "Agent GET statusCode");
      same(r4.headers["x-echo"] ?? "", "via-agent", "Agent GET header");
      same(await r4.text(), "hello https", "Agent GET body");

      // 5. Bad TLS cert rejection when rejectUnauthorized is omitted (defaults to true) and when true
      let rejectedDefault = false;
      try {
        const _r = await get(base + "/hello?a=1");
      } catch (e) {
        rejectedDefault = e instanceof IoError;
      }
      assert(
        rejectedDefault,
        "untrusted self-signed cert must be rejected by default when rejectUnauthorized is omitted",
      );

      let rejected = false;
      try {
        const _r = await get(base + "/hello?a=1", {
          rejectUnauthorized: true,
        });
      } catch (e) {
        rejected = e instanceof IoError;
      }
      assert(
        rejected,
        "untrusted self-signed cert must be rejected when rejectUnauthorized is true",
      );

      // 6. rejectUnauthorized: false allows self-signed cert without CA
      let h6: Record<string, string> = {};
      h6["X-Client"] = "insecure-ok";
      const r6 = await get(base + "/hello?a=1", {
        rejectUnauthorized: false,
        headers: h6,
      });
      same(String(r6.statusCode), "200", "insecure GET statusCode");
      same(await r6.text(), "hello https", "insecure GET body");

      // 7. abort() before end() settles with AbortError
      const abortReq = request(base + "/hello?a=1", { ca: ca });
      abortReq.abort();
      let aborted = false;
      try {
        const _r = await abortReq.response();
      } catch (e) {
        aborted = e instanceof AbortError;
      }
      assert(aborted, "abort() should reject response() with AbortError");

      // 8. setTimeout() fires timeout callback and aborts slow request
      const timed = shared({ fired: new Atomic(0) });
      const timedW = timed.clone();
      const slowReq = request(base + "/slow", { ca: ca });
      slowReq.setTimeout(50, move () => {
        timedW.fired.store(1);
      });
      let timedOut = false;
      try {
        const _r = await slowReq.end();
      } catch (e) {
        timedOut = e instanceof AbortError;
      }
      assert(timedOut, "setTimeout() should abort slow request");
      same(String(timed.fired.load()), "1", "setTimeout() callback fired");
    } catch (e) {
      failure = e.message;
    }

    server.close();
    stop.abort();
    try {
      await serverTask.join();
    } catch (_e) {}
    same(String(events.closed.load()), "1", "onClose fired");
    assert(!server.listening, "server.listening false after close");
    same(failure, "", "HTTPS server/client round-trip failure");
  },
);

test("https.createServer sync handler and server.on/once request listeners", async () => {
  const cert = tlsFixture("server.pem");
  const key = tlsFixture("server-key.pem");
  const ca = tlsFixture("ca.pem");

  let serverOpt: Server | null = null;
  try {
    serverOpt = createServer({ key: key, cert: cert });
  } catch (e) {
    assert(false, "createServer threw: " + e.message);
    return;
  }
  const server = serverOpt!;
  server.once("request", (_req, res) => {
    try {
      res.setHeader("X-Once", "yes");
    } catch (_e) {}
  });
  server.on("request", (req, res) => {
    try {
      res.writeHead(200, { "Content-Type": "text/plain" });
    } catch (_e) {}
    res.end("sync:" + req.url);
  });

  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const stop = new AbortController();
  const stopForServer = stop.clone();
  const serverForTask = server.clone();
  const task = spawn(async () => {
    try {
      await serverForTask.listen(
        { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
        (addr) => {
          seen.port.store(addr.port);
        },
      );
    } catch (_e) {}
  });

  while (found.port.load() === 0) await sleep(1);
  const base = "https://127.0.0.1:" + String(found.port.load());

  let failure = "";
  try {
    const r1 = await get(base + "/first", { ca: ca });
    same(String(r1.statusCode), "200", "sync first status");
    same(r1.headers["x-once"] ?? "", "yes", "once listener ran on first");
    same(await r1.text(), "sync:/first", "sync first body");

    const r2 = await get(base + "/second", { ca: ca });
    same(String(r2.statusCode), "200", "sync second status");
    same(r2.headers["x-once"] ?? "", "", "once listener did not run on second");
    same(await r2.text(), "sync:/second", "sync second body");
  } catch (e) {
    failure = e.message;
  }

  server.close();
  stop.abort();
  try {
    await task.join();
  } catch (_e) {}
  same(failure, "", "sync handler test failure");
});
