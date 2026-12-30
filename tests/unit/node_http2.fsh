// Unit tests for node:http2 (constants, ClientHttp2Session, ClientHttp2Stream,
// Http2Server, Http2ServerRequest, Http2ServerResponse, ServerHttp2Stream,
// connect, createServer, createSecureServer) and module/capability registration.
import { readFileSync } from "std:fs";
import {
  constants,
  connect,
  createServer,
  createSecureServer,
  ClientHttp2Session,
  ClientHttp2Stream,
  Http2Server,
  Http2ServerRequest,
  Http2ServerResponse,
} from "../../src/std/modules/http2.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { same } from "./support.fsh";

test("node:http2 module registration and capabilities classification", () => {
  assert(STD_MODULES["http2"] !== undefined, "http2 registered in STD_MODULES");
  same(stdModule("node:http2") ?? "", "http2", "node:http2 resolves to http2");
  same(stdModule("http2") ?? "", "http2", "bare http2 resolves to http2");
  same(stdModule("std:http2") ?? "", "http2", "std:http2 resolves to http2");

  const constCaps = moduleNeeds("http2", "constants");
  assert(constCaps !== undefined && constCaps.length === 0, "constants needs no capabilities");

  const reqCaps = moduleNeeds("http2", "Http2ServerRequest");
  assert(reqCaps !== undefined && reqCaps.length === 0, "Http2ServerRequest needs no capabilities");

  for (const netMember of [
    "connect",
    "createServer",
    "createSecureServer",
    "ClientHttp2Session",
    "ClientHttp2Stream",
    "Http2Server",
    "Http2ServerResponse",
    "ServerHttp2Stream",
  ]) {
    const caps = moduleNeeds("http2", netMember);
    assert(
      caps !== undefined && caps.length === 1 && caps[0] === "net",
      `${netMember} should require net capability`,
    );
  }
});

test("http2.constants exposes standard header, method, status and error constants", () => {
  same(constants.HTTP2_HEADER_METHOD, ":method", ":method");
  same(constants.HTTP2_HEADER_PATH, ":path", ":path");
  same(constants.HTTP2_HEADER_SCHEME, ":scheme", ":scheme");
  same(constants.HTTP2_HEADER_AUTHORITY, ":authority", ":authority");
  same(constants.HTTP2_HEADER_STATUS, ":status", ":status");
  same(constants.HTTP2_HEADER_CONTENT_TYPE, "content-type", "content-type");
  same(constants.HTTP2_HEADER_CONTENT_LENGTH, "content-length", "content-length");

  same(constants.HTTP2_METHOD_GET, "GET", "GET");
  same(constants.HTTP2_METHOD_POST, "POST", "POST");
  same(constants.HTTP2_METHOD_PUT, "PUT", "PUT");
  same(constants.HTTP2_METHOD_DELETE, "DELETE", "DELETE");
  same(constants.HTTP2_METHOD_PATCH, "PATCH", "PATCH");

  same(String(constants.HTTP2_STATUS_OK), "200", "200");
  same(String(constants.HTTP2_STATUS_CREATED), "201", "201");
  same(String(constants.HTTP2_STATUS_NO_CONTENT), "204", "204");
  same(String(constants.HTTP2_STATUS_BAD_REQUEST), "400", "400");
  same(String(constants.HTTP2_STATUS_NOT_FOUND), "404", "404");
  same(String(constants.HTTP2_STATUS_INTERNAL_SERVER_ERROR), "500", "500");

  same(String(constants.NGHTTP2_NO_ERROR), "0", "NGHTTP2_NO_ERROR");
  same(String(constants.NGHTTP2_CANCEL), "8", "NGHTTP2_CANCEL");
});

test("createSecureServer and connect validate options synchronously", async () => {
  let emptyCertFailed = false;
  try {
    const _s = createSecureServer({ cert: "", key: "k" });
  } catch (e) {
    emptyCertFailed = e instanceof TypeError;
  }
  assert(emptyCertFailed, "createSecureServer should reject empty cert");

  let emptyKeyFailed = false;
  try {
    const _s = createSecureServer({ cert: "c", key: "" });
  } catch (e) {
    emptyKeyFailed = e instanceof TypeError;
  }
  assert(emptyKeyFailed, "createSecureServer should reject empty key");

  let badProtoFailed = false;
  try {
    const _c = await connect("ftp://127.0.0.1:80");
  } catch (e) {
    badProtoFailed = e instanceof TypeError;
  }
  assert(badProtoFailed, "connect should reject non-http/https scheme");
});

async function readStreamText(stream: ClientHttp2Stream): Promise<string> throws IoError | AbortError {
  let out: u8[] = [];
  for await (const chunk of stream) {
    for (const b of chunk) out.push(b);
  }
  return new TextDecoder().decode(out);
}

async function readReqBody(req: Http2ServerRequest): Promise<string> {
  let out: u8[] = [];
  for await (const chunk of req) {
    for (const b of chunk) out.push(b);
  }
  return new TextDecoder().decode(out);
}

test(
  "h2c createServer + connect: GET, POST, custom headers, stream.respond, multiplexing, and clean close",
  async () => {
    const server = createServer(async (req, res) => {
      if (req.url === "/hello" && req.method === "GET") {
        res.setHeader("x-echo", req.headers["x-client"] ?? "");
        res.setHeader("content-type", "text/plain");
        res.writeHead(200);
        res.write("hello ");
        res.end("h2c");
        return;
      }
      if (req.url === "/echo" && req.method === "POST") {
        const body = await readReqBody(req.clone());
        res.writeHead(201, {
          "content-type": "text/plain",
          "x-version": req.httpVersion,
          "x-scheme": req.scheme,
        });
        res.end("POST:" + body);
        return;
      }
      if (req.url === "/stream-respond" && req.method === "GET") {
        res.stream.respond({
          ":status": 202,
          "x-via": "server-stream",
        });
        res.stream.end("accepted");
        return;
      }
      if (req.url.startsWith("/mux/")) {
        const tag = req.url.slice(5);
        if (tag === "slow") {
          await sleep(40);
        }
        res.writeHead(200, { "x-tag": tag });
        res.end("mux:" + tag);
        return;
      }
      res.writeHead(404);
      res.end("missing");
    });

    const stop = new AbortController();
    const found = shared({ port: new Atomic(0) });
    const seen = found.clone();
    const srv = server.clone();
    const stopForServer = stop.clone();
    const serverTask = spawn(async () => {
      try {
        await srv.listen(
          { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
          (addr) => {
            seen.port.store(addr.port);
          },
        );
      } catch (_e) {}
    });

    while (found.port.load() === 0) await sleep(1);
    const port = found.port.load();
    same(String(server.address().port), String(port), "server.address().port");

    let failure = "";
    try {
      const session = await connect("http://127.0.0.1:" + String(port));
      assert(!session.closed, "session initially open");
      assert(!session.destroyed, "session initially not destroyed");

      // 1. GET with custom header and for-await body reading
      const s1 = session.request({
        ":method": constants.HTTP2_METHOD_GET,
        ":path": "/hello",
        "x-client": "fish-h2",
      });
      const r1 = await s1.response();
      same(String(r1.status), "200", "GET status");
      same(r1.headers["x-echo"] ?? "", "fish-h2", "GET echoed header");
      same(await readStreamText(s1), "hello h2c", "GET body via for await");

      // 2. POST with write() + end()
      const s2 = session.request({
        ":method": constants.HTTP2_METHOD_POST,
        ":path": "/echo",
      });
      assert(s2.write("part1-"), "write before end returns true");
      s2.end("part2");
      assert(!s2.write("ignored"), "write after end returns false");
      const r2 = await s2.response();
      same(String(r2.status), "201", "POST status");
      same(r2.headers["x-version"] ?? "", "2.0", "server saw httpVersion 2.0");
      same(r2.headers["x-scheme"] ?? "", "http", "server saw scheme http");
      same(await s2.text(), "POST:part1-part2", "POST body");

      // 3. Server replying via res.stream.respond()
      const s3 = session.request({ ":path": "/stream-respond" });
      const r3 = await s3.response();
      same(String(r3.status), "202", "stream.respond status");
      same(r3.headers["x-via"] ?? "", "server-stream", "stream.respond header");
      same(await s3.text(), "accepted", "stream.respond body");

      // 4. Concurrent multiplexed requests on a single session
      const mSlow = session.request({ ":path": "/mux/slow" });
      const mFast1 = session.request({ ":path": "/mux/fast1" });
      const mFast2 = session.request({ ":path": "/mux/fast2" });
      const mFast3 = session.request({ ":path": "/mux/fast3" });

      const tFast1 = spawn(async (): Promise<string> => {
        try {
          const _r = await mFast1.response();
          return await mFast1.text();
        } catch (e) {
          return "err:" + e.message;
        }
      });
      const tFast2 = spawn(async (): Promise<string> => {
        try {
          const _r = await mFast2.response();
          return await mFast2.text();
        } catch (e) {
          return "err:" + e.message;
        }
      });
      const tFast3 = spawn(async (): Promise<string> => {
        try {
          const _r = await mFast3.response();
          return await mFast3.text();
        } catch (e) {
          return "err:" + e.message;
        }
      });
      const tSlow = spawn(async (): Promise<string> => {
        try {
          const _r = await mSlow.response();
          return await mSlow.text();
        } catch (e) {
          return "err:" + e.message;
        }
      });

      same(await tFast1.join(), "mux:fast1", "mux fast1");
      same(await tFast2.join(), "mux:fast2", "mux fast2");
      same(await tFast3.join(), "mux:fast3", "mux fast3");
      same(await tSlow.join(), "mux:slow", "mux slow");

      // 5. Idempotent graceful close() and refusal of new requests after close
      await session.close();
      assert(session.closed, "session marked closed after close()");
      await session.close();

      let closedReqFailed = false;
      try {
        const _s = session.request({ ":path": "/hello" });
      } catch (e) {
        closedReqFailed = e instanceof IoError;
      }
      assert(closedReqFailed, "request() after close() should throw IoError");

      // 6. destroy() is idempotent
      const session2 = await connect("http://127.0.0.1:" + String(port));
      session2.destroy();
      assert(session2.destroyed, "session marked destroyed");
      assert(session2.closed, "destroyed session is also closed");
      session2.destroy();
      await session2.close();
    } catch (e) {
      failure = e.message;
    }

    // Idempotent server.close()
    server.close();
    server.close();
    await serverTask;
    if (failure !== "") panic("h2c test failed: " + failure);
  },
  { timeout: 30_000 },
);

test(
  "createSecureServer + connect over TLS (ALPN h2) loopback",
  async () => {
    const dir = "../fixtures/tls/";
    let cert = "";
    let key = "";
    let ca = "";
    try {
      cert = readFileSync(dir + "server.pem", "utf8");
      key = readFileSync(dir + "server-key.pem", "utf8");
      ca = readFileSync(dir + "ca.pem", "utf8");
    } catch (e) {
      panic("failed to read tls fixture: " + e.message);
    }

    let server: Http2Server;
    try {
      server = createSecureServer(
        { cert: cert, key: key },
        async (req, res) => {
          if (req.method === "POST" && req.url === "/secure") {
            const body = await req.text();
            res.writeHead(200, {
              "x-scheme": req.scheme,
              "x-http-version": req.httpVersion,
            });
            res.end("tls:" + body);
            return;
          }
          res.writeHead(200, { "x-scheme": req.scheme });
          res.end("tls-ok");
        },
      );
    } catch (e) {
      panic("createSecureServer failed: " + e.message);
      return;
    }

    const stop = new AbortController();
    const found = shared({ port: new Atomic(0) });
    const seen = found.clone();
    const srv = server.clone();
    const stopForServer = stop.clone();
    const serverTask = spawn(async () => {
      try {
        await srv.listen(
          { port: 0, host: "127.0.0.1", signal: stopForServer.signal },
          (addr) => {
            seen.port.store(addr.port);
          },
        );
      } catch (_e) {}
    });

    while (found.port.load() === 0) await sleep(1);
    const port = found.port.load();

    let failure = "";
    try {
      const session = await connect("https://127.0.0.1:" + String(port), {
        ca: ca,
        servername: "localhost",
      });

      const s1 = session.request({ ":path": "/ping" });
      const r1 = await s1.response();
      same(String(r1.status), "200", "TLS h2 GET status");
      same(r1.headers["x-scheme"] ?? "", "https", "TLS h2 GET scheme");
      same(await s1.text(), "tls-ok", "TLS h2 GET body");

      const s2 = session.request({
        ":method": "POST",
        ":path": "/secure",
      });
      s2.write("secret-");
      s2.end("payload");
      const r2 = await s2.response();
      same(String(r2.status), "200", "TLS h2 POST status");
      same(r2.headers["x-scheme"] ?? "", "https", "TLS h2 POST scheme");
      same(r2.headers["x-http-version"] ?? "", "2.0", "TLS h2 POST version");
      same(await s2.text(), "tls:secret-payload", "TLS h2 POST body");

      await session.close();
    } catch (e) {
      failure = e.message;
    }

    server.close();
    await serverTask;
    if (failure !== "") panic("TLS h2 test failed: " + failure);
  },
  { timeout: 30_000 },
);

// Raw HTTP/2 loopback peer for deterministic framing regression tests:
// - >64 DATA frames on stream 1 while stream 3 completes without head-of-line blocking
// - client stream.close() mid-DATA stream without panicking on a closed channel
// - END_STREAM without final (>= 200) headers rejects stream.response() instead of hanging
async function rawH2ReadExact(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
  need: i64,
  sig: Ref<AbortSignal>,
): Promise<boolean> {
  while ((buf.length as i64) < need) {
    try {
      const got = await conn.read(65536, sig.clone());
      if (got.length === 0) return false;
      for (const b of got) buf.push(b);
    } catch (_e) {
      return false;
    }
  }
  return true;
}

test(
  "regression: stream.close() mid-DATA, >64 DATA frames without HOL deadlock, and END_STREAM without final headers",
  async () => {
    let listener: TcpListener;
    try {
      listener = await TcpListener.bind("127.0.0.1", 0);
    } catch (e) {
      panic("bind failed: " + e.message);
      return;
    }
    const port = listener.port;
    const stop = new AbortController();
    const stopSig = stop.signal.clone();
    const serverTask = spawn(async () => {
      try {
        const conn = await listener.accept(stopSig.clone());
        let buf: u8[] = [];
        // Read 24-byte HTTP/2 client preface
        if (!(await rawH2ReadExact(conn, buf, 24, stopSig))) return;
        buf.splice(0, 24);
        // Send empty server SETTINGS
        const emptyPairs: i64[] = [];
        await conn.write(Http2.settings(emptyPairs));

        let responded1 = false;
        let responded3 = false;
        let responded5 = false;
        let responded7 = false;
        while (!stopSig.aborted) {
          if (!(await rawH2ReadExact(conn, buf, 9, stopSig))) break;
          const len = Http2.frameLength(buf);
          if (!(await rawH2ReadExact(conn, buf, 9 + len, stopSig))) break;
          const f = Http2.take(buf);
          if (f.kind === 4 && (f.flags & 1) === 0) {
            const ack: u8[] = [];
            await conn.write(Http2.frame(4, 1, 0, ack));
          } else if (f.kind === 1) {
            // Stream 1: send 200 headers + 80 small DATA frames (80 * 16 = 1280 bytes)
            if (f.id === 1 && !responded1) {
              responded1 = true;
              let blk: u8[] = [];
              Http2.putStatus(blk, 200);
              await conn.write(Http2.headers(1, blk, false, 16384));
              const chunk = new TextEncoder().encode("0123456789abcdef");
              for (let i: i64 = 0; i < 80; i++) {
                const flags = i === 79 ? 1 : 0;
                await conn.write(Http2.frame(0, flags, 1, chunk));
              }
            } else if (f.id === 3 && !responded3) {
              // Stream 3: fast response while stream 1 has 80 unread DATA frames queued
              responded3 = true;
              let blk: u8[] = [];
              Http2.putStatus(blk, 200);
              await conn.write(Http2.headers(3, blk, false, 16384));
              const okBytes = new TextEncoder().encode("fast-ok");
              await conn.write(Http2.frame(0, 1, 3, okBytes));
            } else if (f.id === 5 && !responded5) {
              // Stream 5: actively stream 40 DATA frames while client calls stream.close()
              responded5 = true;
              let blk: u8[] = [];
              Http2.putStatus(blk, 200);
              await conn.write(Http2.headers(5, blk, false, 16384));
              const chunk = new TextEncoder().encode("stream-chunk");
              for (let i: i64 = 0; i < 40; i++) {
                await conn.write(Http2.frame(0, 0, 5, chunk));
                await sleep(1);
              }
              const empty: u8[] = [];
              await conn.write(Http2.frame(0, 1, 5, empty));
            } else if (f.id === 7 && !responded7) {
              // Stream 7: send 103 interim headers with END_STREAM (no >= 200 status)
              responded7 = true;
              let blk: u8[] = [];
              Http2.putStatus(blk, 103);
              await conn.write(Http2.headers(7, blk, true, 16384));
            }
          } else if (f.kind === 7) {
            break;
          }
        }
        conn.shutdown("both");
      } catch (_e) {}
    });

    let failure = "";
    try {
      const session = await connect("http://127.0.0.1:" + String(port));

      // 1. Open stream 1 (>64 DATA frames) and do NOT drain it yet; open stream 3 and read it.
      const s1 = session.request({ ":path": "/many-chunks" });
      const s3 = session.request({ ":path": "/fast" });
      const r3 = await s3.response();
      same(String(r3.status), "200", "stream 3 status not blocked by stream 1");
      same(await s3.text(), "fast-ok", "stream 3 body not blocked by stream 1");

      // Now drain stream 1 (all 80 chunks = 1280 bytes)
      const r1 = await s1.response();
      same(String(r1.status), "200", "stream 1 status");
      const b1 = await s1.bytes();
      same(String(b1.length), "1280", "stream 1 received all 80 DATA frames");

      // 2. Open stream 5 and call close() while server is actively streaming DATA frames
      const s5 = session.request({ ":path": "/active-stream" });
      const r5 = await s5.response();
      same(String(r5.status), "200", "stream 5 headers received");
      s5.close();
      await sleep(20);
      assert(s5.closed, "stream 5 marked closed");

      // 3. Open stream 7 where server sends END_STREAM without final (>= 200) headers
      const s7 = session.request({ ":path": "/no-final-headers" });
      let s7Rejected = false;
      try {
        const _r7 = await s7.response();
      } catch (e) {
        s7Rejected = e instanceof IoError;
      }
      assert(s7Rejected, "stream.response() rejects on END_STREAM without final headers");

      // Clean session.close() without deadlock
      await session.close();
      assert(session.closed, "session closed cleanly");
    } catch (e) {
      failure = e.message;
    }

    stop.abort();
    await serverTask;
    if (failure !== "") panic("regression test failed: " + failure);
  },
  { timeout: 30_000 },
);

