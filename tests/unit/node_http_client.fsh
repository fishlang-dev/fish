// Unit tests for node:http client (request, get, ClientRequest, IncomingMessage)
// and constants/validators (METHODS, STATUS_CODES, validateHeaderName, validateHeaderValue).
import {
  METHODS,
  STATUS_CODES,
  validateHeaderName,
  validateHeaderValue,
  IncomingMessage,
  ClientRequest,
  createServer,
  createServerAsync,
  request,
  get,
} from "../../src/std/modules/http.fsh";
import { same } from "./support.fsh";

test("METHODS is sorted and contains standard HTTP methods", () => {
  assert(METHODS.length >= 30, "expected standard HTTP methods");
  for (let i: usize = 1; i < METHODS.length; i++) {
    assert(
      METHODS[i - 1] < METHODS[i],
      `METHODS not strictly sorted at ${i}: ${METHODS[i - 1]} >= ${METHODS[i]}`,
    );
  }
  for (const m of [
    "ACL",
    "CONNECT",
    "DELETE",
    "GET",
    "HEAD",
    "OPTIONS",
    "PATCH",
    "POST",
    "PUT",
    "TRACE",
    "UNSUBSCRIBE",
  ]) {
    assert(METHODS.includes(m), `METHODS should include ${m}`);
  }
});

test("STATUS_CODES maps standard status codes to reason phrases", () => {
  same(STATUS_CODES["100"] ?? "", "Continue", "100");
  same(STATUS_CODES["101"] ?? "", "Switching Protocols", "101");
  same(STATUS_CODES["200"] ?? "", "OK", "200");
  same(STATUS_CODES["201"] ?? "", "Created", "201");
  same(STATUS_CODES["204"] ?? "", "No Content", "204");
  same(STATUS_CODES["301"] ?? "", "Moved Permanently", "301");
  same(STATUS_CODES["302"] ?? "", "Found", "302");
  same(STATUS_CODES["304"] ?? "", "Not Modified", "304");
  same(STATUS_CODES["400"] ?? "", "Bad Request", "400");
  same(STATUS_CODES["401"] ?? "", "Unauthorized", "401");
  same(STATUS_CODES["403"] ?? "", "Forbidden", "403");
  same(STATUS_CODES["404"] ?? "", "Not Found", "404");
  same(STATUS_CODES["418"] ?? "", "I'm a Teapot", "418");
  same(STATUS_CODES["429"] ?? "", "Too Many Requests", "429");
  same(STATUS_CODES["500"] ?? "", "Internal Server Error", "500");
  same(STATUS_CODES["502"] ?? "", "Bad Gateway", "502");
  same(STATUS_CODES["503"] ?? "", "Service Unavailable", "503");
  same(STATUS_CODES["511"] ?? "", "Network Authentication Required", "511");
});

test("validateHeaderName accepts valid RFC 9110 tokens and rejects invalid names", () => {
  for (const ok of [
    "Content-Type",
    "x-custom-header",
    "X-Request_ID.1",
    "!#$%&'*+-.^_`|~09AZaz",
  ]) {
    let failed = false;
    try {
      validateHeaderName(ok);
    } catch (_e) {
      failed = true;
    }
    assert(!failed, `expected valid header name: ${ok}`);
  }

  for (const bad of [
    "",
    "Content Type",
    " Leading",
    "Trailing ",
    "Content-Type:",
    "X-Bad\r\nInject",
    "X-Bad\nName",
    "X-Bad\rName",
    "X-Bad\0Name",
    "X-Bad\tName",
    "X(Paren)",
    "X/Slash",
    "X=Eq",
    "X-Ütf8",
  ]) {
    let threwTypeError = false;
    try {
      validateHeaderName(bad);
    } catch (e) {
      threwTypeError = e instanceof TypeError;
    }
    assert(threwTypeError, `expected TypeError for header name: ${bad}`);
  }
});

test("validateHeaderValue accepts valid values and rejects CRLF, NUL, and control chars", () => {
  for (const ok of [
    "",
    "application/json; charset=utf-8",
    "a\tb",
    "value with spaces and !@#()/:;=",
  ]) {
    let failed = false;
    try {
      validateHeaderValue("X-Test", ok);
    } catch (_e) {
      failed = true;
    }
    assert(!failed, `expected valid header value: ${ok}`);
  }

  let okArray = true;
  try {
    validateHeaderValue("X-Num", 42);
    validateHeaderValue("Set-Cookie", ["a=1", "b=2"]);
  } catch (_e) {
    okArray = false;
  }
  assert(okArray, "expected i64 and valid string[] header values to pass");

  for (const bad of [
    "foo\r\nX-Injected: evil",
    "foo\nbar",
    "foo\rbar",
    "foo\0bar",
    "foo\x01bar",
    "foo\x08bar",
    "foo\x0bbar",
    "foo\x1fbar",
    "foo\x7fbar",
    "caf\u0100",
    "hello \u2603",
  ]) {
    let threwTypeError = false;
    try {
      validateHeaderValue("X-Test", bad);
    } catch (e) {
      threwTypeError = e instanceof TypeError;
    }
    assert(threwTypeError, `expected TypeError for header value`);
  }

  let arrayRejected = false;
  try {
    validateHeaderValue("X-List", ["ok", "bad\r\nheader"]);
  } catch (e) {
    arrayRejected = e instanceof TypeError;
  }
  assert(arrayRejected, "expected TypeError for invalid element in string[]");
});

test("request() and ClientRequest.setHeader() validate headers synchronously", () => {
  let badName = false;
  try {
    const _r = request("http://127.0.0.1:1/", {
      headers: { "Bad Header": "ok" },
    });
  } catch (e) {
    badName = e instanceof TypeError;
  }
  assert(badName, "request() should reject invalid header name");

  let badValue = false;
  try {
    const _r = request("http://127.0.0.1:1/", {
      headers: { "X-Good": "bad\r\nInject: 1" },
    });
  } catch (e) {
    badValue = e instanceof TypeError;
  }
  assert(badValue, "request() should reject CRLF in header value");

  let setHeaderRejected = false;
  try {
    const req = request("http://127.0.0.1:1/");
    req.setHeader("X-Ok", "1");
    same(req.getHeader("x-ok") ?? "", "1", "getHeader case-insensitive");
    req.removeHeader("X-OK");
    assert(req.getHeader("x-ok") === null, "removeHeader removes header");
    req.setHeader("X-Ok", "evil\r\nX-Other: 2");
  } catch (e) {
    setHeaderRejected = e instanceof TypeError;
  }
  assert(setHeaderRejected, "setHeader() should reject CRLF in header value");

  // Case-insensitive header deduplication in request() options
  let dedupHeaders: Record<string, string> = {};
  dedupHeaders["X-Dup"] = "first";
  dedupHeaders["x-dup"] = "second";
  try {
    const dedupReq = request("http://127.0.0.1:1/", { headers: dedupHeaders });
    same(
      dedupReq.getHeader("X-DUP") ?? "",
      "second",
      "case-differing headers deduplicated in request() options",
    );
  } catch (e) {
    panic("unexpected error in dedup test: " + e.message);
  }
});

async function readChunksText(res: IncomingMessage): Promise<string> {
  let bytes: u8[] = [];
  for await (const chunk of res) {
    for (const b of chunk) bytes.push(b);
  }
  return new TextDecoder().decode(bytes);
}

test(
  "http.get and http.request talk to local createServer and stream IncomingMessage via for await",
  async () => {
    const server = createServerAsync(async (req, res) => {
      try {
        if (req.url === "/hello?a=1" && req.method === "GET") {
          res.setHeader("X-Echo", req.headers["x-client"] ?? "");
          res.setHeader("Content-Type", "text/plain");
          res.writeHead(200);
          res.write("hello ");
          res.end("world");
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
    });

    const stop = new AbortController();
    const found = shared({ port: new Atomic(0) });
    const seen = found.clone();
    const stopForServer = stop.clone();
    const serverTask = spawn(async () => {
      try {
        await server.listen(
          { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
          (addr) => {
            seen.port.store(addr.port);
          },
        );
      } catch (_e) {}
    });

    while (found.port.load() === 0) await sleep(1);
    const port = found.port.load();
    const base = "http://127.0.0.1:" + String(port);

    let failure = "";
    try {
      // 1. http.get with URL string and options, reading IncomingMessage via for await
      let h1: Record<string, string> = {};
      h1["X-Client"] = "fish-get";
      const r1 = await get(base + "/hello?a=1", {
        headers: h1,
      });
      same(String(r1.statusCode), "200", "GET statusCode");
      same(r1.statusMessage, "OK", "GET statusMessage");
      same(r1.httpVersion, "1.1", "GET httpVersion");
      same(r1.headers["x-echo"] ?? "", "fish-get", "GET echoed header");
      assert(r1.rawHeaders.length >= 2, "GET rawHeaders populated");
      const text1 = await readChunksText(r1);
      same(text1, "hello world", "GET body via for await");

      // 2. http.get with options object (hostname, port, path) and callback
      const cbBox = shared({ seen: new Lock<string[]>([]) });
      const cbWriter = cbBox.clone();
      const r2 = await get(
        {
          hostname: "127.0.0.1",
          port: port,
          path: "/hello?a=1",
          headers: { "X-Client": "from-opts" },
        },
        (res) => {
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
      const text2 = await readChunksText(r2);
      same(text2, "hello world", "GET options object body via for await");

      // 3. http.request POST with write(), end(), setHeader(), removeHeader(), and for await
      const req = request(base + "/echo", {
        method: "POST",
        headers: { "X-Custom": "v1", "X-Removed": "gone" },
      });
      req.setHeader("X-Custom", "v2");
      req.removeHeader("X-Removed");
      assert(req.write("part1-"), "write before end returns true");
      const r3 = await req.end("part2");
      assert(!req.write("ignored"), "write after end returns false");
      same(String(r3.statusCode), "201", "POST statusCode");
      same(r3.statusMessage, "Created", "POST statusMessage");
      same(r3.headers["x-custom"] ?? "", "v2", "POST custom header");
      same(r3.headers["x-removed"] ?? "", "none", "POST removed header");
      const text3 = await readChunksText(r3);
      same(text3, "POST:part1-part2", "POST body via for await");

      // 4. http.get with URL object hitting 404
      const r4 = await get(new URL(base + "/missing"));
      same(String(r4.statusCode), "404", "404 statusCode");
      same(r4.statusMessage, "Not Found", "404 statusMessage");
      const text4 = await r4.text();
      same(text4, "not found", "404 body via .text()");

      // 5. http.request POST with inline body option
      const req5 = request(base + "/echo", {
        method: "POST",
        body: "inline-payload",
      });
      const r5 = await req5.end();
      same(String(r5.statusCode), "201", "inline body POST statusCode");
      const text5 = await readChunksText(r5);
      same(text5, "POST:inline-payload", "inline body POST response");

      // 6. timeout option aborts slow request
      let timedOut = false;
      try {
        const _slow = await get(base + "/slow", { timeout: 30 });
      } catch (e) {
        timedOut = e instanceof AbortError;
      }
      assert(timedOut, "expected AbortError on timeout");

      // 7. Repeated end() and response() calls do not deadlock
      const r7a = await req5.end();
      const r7b = await req5.response();
      const r7c = await req5.response();
      same(String(r7a.statusCode), "201", "second end() returns settled status");
      same(String(r7b.statusCode), "201", "first response() returns settled status");
      same(String(r7c.statusCode), "201", "second response() returns settled status");

      // 8. abort()/destroy() before end() settles immediately with AbortError and fires onError
      const abortedReq = request("http://127.0.0.1:1/never");
      const errSeen = shared({ msg: new Lock<string[]>([]) });
      const errWriter = errSeen.clone();
      abortedReq.onError(move (err) => {
        const m = err.message.clone();
        errWriter.msg.update((s) => {
          s.push(m.clone());
        });
      });
      abortedReq.abort();
      let preEndAborted1 = false;
      try {
        const _x = await abortedReq.end();
      } catch (e) {
        preEndAborted1 = e instanceof AbortError;
      }
      assert(preEndAborted1, "end() after abort() throws AbortError without hanging");
      let preEndAborted2 = false;
      try {
        const _y = await abortedReq.response();
      } catch (e) {
        preEndAborted2 = e instanceof AbortError;
      }
      assert(preEndAborted2, "response() after abort() throws AbortError without hanging");
      const errMsg = errSeen.msg.update((s): string =>
        s.length > 0 ? s[0].clone() : "",
      );
      assert(errMsg.length > 0, "onError fired when destroy()/abort() called before end()");
    } catch (e) {
      failure = e.message;
    }

    stop.abort();
    await serverTask;
    if (failure !== "") panic("unexpected error in http client test: " + failure);
  },
  { timeout: 30_000 },
);
