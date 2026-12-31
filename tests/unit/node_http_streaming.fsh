// Unit tests for streaming ServerResponse in node:http (std:http):
// incremental write(), flushHeaders(), headersSent, ERR_HTTP_HEADERS_SENT,
// backpressure with drain()/"drain", non-streamed Content-Length fast path,
// and clean handling of mid-stream client disconnect.
import {
  createServerAsync,
  type ServerResponse,
} from "../../src/std/modules/http.fsh";
import { same } from "./support.fsh";

async function readUntilContains(
  conn: Ref<TcpStream>,
  needle: string,
  initial: string,
): Promise<string> throws IoError | AbortError {
  let acc = initial;
  const dec = new TextDecoder();
  while (!acc.includes(needle)) {
    const chunk = await conn.read(16384, AbortSignal.timeout(10000));
    if (chunk.length === 0) break;
    acc = acc + dec.decode(chunk);
  }
  return acc;
}

async function readAllText(
  conn: Ref<TcpStream>,
  initial: string,
): Promise<string> throws IoError | AbortError {
  let acc = initial;
  const dec = new TextDecoder();
  while (true) {
    const chunk = await conn.read(16384, AbortSignal.timeout(10000));
    if (chunk.length === 0) break;
    acc = acc + dec.decode(chunk);
  }
  return acc;
}

async function sendGet(conn: Ref<TcpStream>, path: string): Promise<void> throws IoError | AbortError {
  const req =
    "GET " +
    path +
    " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
  await conn.write(new TextEncoder().encode(req), AbortSignal.timeout(10000));
}

test("incremental write() streams status, headers, and chunk 1 before chunk 2 and end()", async () => {
  const gate = new Channel<boolean>(1);
  const gateForServer = gate.clone();
  const checks = shared({
    beforeWrite: new Atomic(-1),
    afterWrite: new Atomic(-1),
    afterEnd: new Atomic(-1),
  });
  const checksForServer = checks.clone();

  const server = createServerAsync(async (_req, res) => {
    try {
      res.setHeader("X-Stream", "yes");
      res.setHeader("Content-Type", "text/plain");
      res.writeHead(200);
      checksForServer.beforeWrite.store(res.headersSent ? 1 : 0);
      res.write("chunk-1\n");
      checksForServer.afterWrite.store(res.headersSent ? 1 : 0);
      // Wait until the client has observed chunk 1 on the wire before sending chunk 2.
      await gateForServer.receive();
      res.write("chunk-2\n");
      res.end("chunk-3\n");
      checksForServer.afterEnd.store(res.writableEnded ? 1 : 0);
    } catch (e) {
      assert(false, "unexpected error in streaming handler: " + e.message);
    }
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

  try {
    const conn = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(5000));
    await sendGet(conn, "/stream");
    // Read until chunk-1 arrives while the server is still parked on gate.
    const first = await readUntilContains(conn, "chunk-1\n", "");
    const lowerFirst = first.toLowerCase();
    assert(first.startsWith("HTTP/1.1 200"), "expected 200 status line");
    assert(lowerFirst.includes("x-stream: yes"), "expected x-stream header");
    assert(
      lowerFirst.includes("transfer-encoding: chunked"),
      "expected chunked transfer-encoding",
    );
    assert(
      !lowerFirst.includes("content-length:"),
      "streamed response must not send content-length",
    );
    assert(first.includes("chunk-1\n"), "expected chunk-1 before gate opens");
    assert(!first.includes("chunk-2"), "chunk-2 must not have arrived before gate opens");

    // Unblock the server so it writes chunk-2 and calls end("chunk-3\n").
    gate.close();
    const full = await readAllText(conn, first);
    assert(full.includes("chunk-2\n"), "expected chunk-2 after gate opens");
    assert(full.includes("chunk-3\n"), "expected chunk-3 from end()");
    assert(full.endsWith("0\r\n\r\n"), "expected HTTP/1.1 chunked terminator");
  } catch (e) {
    gate.close();
    stop.abort();
    assert(false, "client failed: " + e.message);
  }

  stop.abort();
  try {
    await serverTask.join();
  } catch (_e) {}

  assert(checks.beforeWrite.load() === 0, "headersSent is false before first write");
  assert(checks.afterWrite.load() === 1, "headersSent is true after first write");
  assert(checks.afterEnd.load() === 1, "writableEnded is true after end");
});

test("flushHeaders() sends status and headers before any body chunk and sets headersSent", async () => {
  const gate = new Channel<boolean>(1);
  const gateForServer = gate.clone();
  const checks = shared({
    beforeFlush: new Atomic(-1),
    afterFlush: new Atomic(-1),
  });
  const checksForServer = checks.clone();

  const server = createServerAsync(async (_req, res) => {
    try {
      res.statusCode = 202;
      res.setHeader("X-Flushed", "early");
      checksForServer.beforeFlush.store(res.headersSent ? 1 : 0);
      res.flushHeaders();
      checksForServer.afterFlush.store(res.headersSent ? 1 : 0);
      // Second flushHeaders() is a no-op and must not throw.
      res.flushHeaders();
      await gateForServer.receive();
      res.write("after-flush");
      res.end();
    } catch (e) {
      assert(false, "unexpected error in flushHeaders handler: " + e.message);
    }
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

  try {
    const conn = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(5000));
    await sendGet(conn, "/flush");
    const head = await readUntilContains(conn, "\r\n\r\n", "");
    const lowerHead = head.toLowerCase();
    assert(head.startsWith("HTTP/1.1 202"), "expected 202 status line");
    assert(lowerHead.includes("x-flushed: early"), "expected x-flushed header");
    assert(
      lowerHead.includes("transfer-encoding: chunked"),
      "expected chunked transfer-encoding after flushHeaders",
    );
    assert(
      !head.includes("after-flush"),
      "body must not arrive before server writes it",
    );

    gate.close();
    const full = await readAllText(conn, head);
    assert(full.includes("after-flush"), "expected body chunk after gate opens");
    assert(full.endsWith("0\r\n\r\n"), "expected chunked terminator");
  } catch (e) {
    gate.close();
    stop.abort();
    assert(false, "client failed: " + e.message);
  }

  stop.abort();
  try {
    await serverTask.join();
  } catch (_e) {}

  assert(checks.beforeFlush.load() === 0, "headersSent false before flushHeaders");
  assert(checks.afterFlush.load() === 1, "headersSent true after flushHeaders");
});

test("setHeader, removeHeader, and writeHead throw ERR_HTTP_HEADERS_SENT after write(), flushHeaders(), or end()", async () => {
  const results = shared({
    afterWriteSet: new Lock<string[]>([]),
    afterWriteRemove: new Lock<string[]>([]),
    afterWriteHead: new Lock<string[]>([]),
    afterFlushSet: new Lock<string[]>([]),
    afterFlushRemove: new Lock<string[]>([]),
    afterFlushHead: new Lock<string[]>([]),
    afterEndSet: new Lock<string[]>([]),
    afterEndRemove: new Lock<string[]>([]),
    afterEndHead: new Lock<string[]>([]),
    preHeaderOk: new Atomic(0),
  });
  const resForServer = results.clone();

  const server = createServerAsync(async (req, res) => {
    try {
      res.setHeader("X-Keep", "ok");
      res.setHeader("X-Temp", "drop");
      const hadTemp = res.hasHeader("x-temp");
      const gotKeep = res.getHeader("x-keep") ?? "";
      res.removeHeader("X-Temp");
      const droppedTemp = !res.hasHeader("x-temp");
      if (hadTemp && gotKeep === "ok" && droppedTemp) {
        resForServer.preHeaderOk.add(1);
      }
    } catch (_e) {}

    if (req.url === "/after-write") {
      res.write("hi");
      try {
        res.setHeader("X-Late", "1");
      } catch (e) {
        const code = e.code.clone();
        resForServer.afterWriteSet.update((a) => { a.push(code); });
      }
      try {
        res.removeHeader("X-Keep");
      } catch (e) {
        const code = e.code.clone();
        resForServer.afterWriteRemove.update((a) => { a.push(code); });
      }
      try {
        res.writeHead(500);
      } catch (e) {
        const code = e.code.clone();
        resForServer.afterWriteHead.update((a) => { a.push(code); });
      }
      res.end();
      return;
    }

    if (req.url === "/after-flush") {
      res.flushHeaders();
      try {
        res.setHeader("X-Late", "1");
      } catch (e) {
        const code = e.code.clone();
        resForServer.afterFlushSet.update((a) => { a.push(code); });
      }
      try {
        res.removeHeader("X-Keep");
      } catch (e) {
        const code = e.code.clone();
        resForServer.afterFlushRemove.update((a) => { a.push(code); });
      }
      try {
        res.writeHead(500);
      } catch (e) {
        const code = e.code.clone();
        resForServer.afterFlushHead.update((a) => { a.push(code); });
      }
      res.end();
      return;
    }

    res.end("done");
    try {
      res.setHeader("X-Late", "1");
    } catch (e) {
      const code = e.code.clone();
      resForServer.afterEndSet.update((a) => { a.push(code); });
    }
    try {
      res.removeHeader("X-Keep");
    } catch (e) {
      const code = e.code.clone();
      resForServer.afterEndRemove.update((a) => { a.push(code); });
    }
    try {
      res.writeHead(500);
    } catch (e) {
      const code = e.code.clone();
      resForServer.afterEndHead.update((a) => { a.push(code); });
    }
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
  const base = "http://127.0.0.1:" + String(found.port.load());

  try {
    const r1 = await fetch(base + "/after-write");
    same(await r1.text(), "hi", "after-write body");
    const r2 = await fetch(base + "/after-flush");
    same(await r2.text(), "", "after-flush body");
    const r3 = await fetch(base + "/after-end");
    same(await r3.text(), "done", "after-end body");
  } catch (e) {
    stop.abort();
    assert(false, "fetch failed: " + e.message);
  }

  stop.abort();
  try {
    await serverTask.join();
  } catch (_e) {}

  assert(results.preHeaderOk.load() === 3, "header helpers work before headersSent");
  same(
    results.afterWriteSet.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "setHeader after write throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterWriteRemove.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "removeHeader after write throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterWriteHead.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "writeHead after write throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterFlushSet.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "setHeader after flushHeaders throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterFlushRemove.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "removeHeader after flushHeaders throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterFlushHead.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "writeHead after flushHeaders throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterEndSet.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "setHeader after end throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterEndRemove.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "removeHeader after end throws ERR_HTTP_HEADERS_SENT",
  );
  same(
    results.afterEndHead.update((a): string => (a.length > 0 ? a[0].clone() : "")),
    "ERR_HTTP_HEADERS_SENT",
    "writeHead after end throws ERR_HTTP_HEADERS_SENT",
  );
});

test("backpressure pauses writes when the client reads slowly and resumes on drain", async () => {
  const chunkSize: i64 = 65536;
  const totalChunks: i64 = 64; // 4 MiB total
  const stats = shared({
    backpressureHits: new Atomic(0),
    drainEvents: new Atomic(0),
    writtenChunks: new Atomic(0),
    needDrainSawTrue: new Atomic(0),
  });
  const statsForServer = stats.clone();

  const server = createServerAsync(async (_req, res) => {
    const payload: u8[] = new Array(chunkSize as usize).fill(65 as u8);
    for (let i: i64 = 0; i < totalChunks; i++) {
      const ok = res.write(payload.clone());
      statsForServer.writtenChunks.add(1);
      if (!ok) {
        statsForServer.backpressureHits.add(1);
        if (res.writableNeedDrain) {
          statsForServer.needDrainSawTrue.store(1);
        }
        const eventsRef = statsForServer.clone();
        res.once("drain", move () => {
          eventsRef.drainEvents.add(1);
        });
        const resumed = await res.drain();
        if (!resumed) break;
      }
    }
    res.end();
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

  let totalReadBytes: i64 = 0;
  try {
    const conn = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(5000));
    await sendGet(conn, "/big");

    // Hold off reading until the server hits backpressure and pauses on drain().
    let waited: i64 = 0;
    while (stats.backpressureHits.load() === 0 && waited < 2000) {
      await sleep(5);
      waited += 5;
    }
    assert(
      stats.backpressureHits.load() > 0,
      "expected server write() to signal backpressure while client is paused",
    );
    // While paused, the server should not have queued all 64 chunks unboundedly.
    const writtenWhilePaused = stats.writtenChunks.load();
    assert(
      writtenWhilePaused < totalChunks,
      "expected server to pause writing before all chunks were buffered, wrote " +
        String(writtenWhilePaused),
    );

    // Now drain the socket; server should wake from drain() and finish all chunks.
    while (true) {
      const buf = await conn.read(32768, AbortSignal.timeout(10000));
      if (buf.length === 0) break;
      totalReadBytes += buf.length as i64;
    }
  } catch (e) {
    stop.abort();
    assert(false, "backpressure client failed: " + e.message);
  }

  stop.abort();
  try {
    await serverTask.join();
  } catch (_e) {}

  assert(stats.writtenChunks.load() === totalChunks, "all chunks written after drain");
  assert(stats.needDrainSawTrue.load() === 1, "writableNeedDrain was true under backpressure");
  assert(stats.drainEvents.load() > 0, "expected drain event to fire");
  assert(
    totalReadBytes > chunkSize * totalChunks,
    "expected full 4 MiB payload plus HTTP/1.1 framing bytes",
  );
});

test("response ended with only res.end() sends whole response with Content-Length (not chunked)", async () => {
  const server = createServerAsync(async (req, res) => {
    try {
      res.setHeader("X-Fast", "yes");
      res.setHeader("Content-Type", "text/plain");
      res.writeHead(200);
    } catch (_e) {}
    if (req.url === "/empty") {
      res.end();
      return;
    }
    res.end("hello");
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

  try {
    const conn1 = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(5000));
    await sendGet(conn1, "/hello");
    const raw1 = await readAllText(conn1, "");
    const lower1 = raw1.toLowerCase();
    assert(raw1.startsWith("HTTP/1.1 200"), "expected 200 status line");
    assert(lower1.includes("content-length: 5"), "expected Content-Length: 5");
    assert(
      !lower1.includes("transfer-encoding: chunked"),
      "non-streamed response must not use chunked encoding",
    );
    assert(lower1.includes("x-fast: yes"), "expected custom header");
    assert(raw1.endsWith("\r\n\r\nhello"), "expected whole body 'hello'");

    const conn2 = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(5000));
    await sendGet(conn2, "/empty");
    const raw2 = await readAllText(conn2, "");
    const lower2 = raw2.toLowerCase();
    assert(lower2.includes("content-length: 0"), "expected Content-Length: 0 for empty end()");
    assert(
      !lower2.includes("transfer-encoding: chunked"),
      "empty end() must not use chunked encoding",
    );
  } catch (e) {
    stop.abort();
    assert(false, "fast-path client failed: " + e.message);
  }

  stop.abort();
  try {
    await serverTask.join();
  } catch (_e) {}
});

test("mid-stream client disconnect aborts cleanly without panic or hang", async () => {
  const disconnected = new Channel<boolean>(1);
  const disconnectedForServer = disconnected.clone();
  const handlerFinished = shared({ done: new Atomic(0), aborted: new Atomic(0) });
  const handlerFinishedForServer = handlerFinished.clone();

  const server = createServerAsync(async (_req, res) => {
    const chunk: u8[] = new Array(32768).fill(66 as u8);
    res.write("start\n");
    await disconnectedForServer.receive();
    // Keep writing until backpressure or client disconnect stops the stream.
    for (let i: i64 = 0; i < 200; i++) {
      const ok = res.write(chunk.clone());
      if (!ok) {
        const resumed = await res.drain();
        if (!resumed) {
          handlerFinishedForServer.aborted.store(1);
          break;
        }
      }
      await sleep(2);
    }
    res.end();
    handlerFinishedForServer.done.store(1);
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

  try {
    {
      const conn = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(5000));
      await sendGet(conn, "/drop");
      const first = await readUntilContains(conn, "start\n", "");
      assert(first.includes("start\n"), "expected initial chunk before disconnect");
      // Drop the client connection abruptly mid-stream when conn leaves scope.
    }
    disconnected.close();

    let waited: i64 = 0;
    while (handlerFinished.done.load() === 0 && waited < 5000) {
      await sleep(10);
      waited += 10;
    }
    assert(handlerFinished.done.load() === 1, "server handler exited cleanly after disconnect");
  } catch (e) {
    disconnected.close();
    stop.abort();
    assert(false, "disconnect test client failed: " + e.message);
  }

  stop.abort();
  try {
    await serverTask.join();
  } catch (_e) {}
});
