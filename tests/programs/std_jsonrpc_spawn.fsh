// expect: line: sum=42 concurrent=slow-ok|fast-ok reverse=hello:42 note=from-child timeout=true aborted=true after_timeout=9 stderr_cb=true stderr_stream=true
// expect: lsp: echo=😀魚-café chunked=chunk-ok note=lsp-note
// expect: oversize: line=true lsp=true dup_cl=true
// expect: crash: failed=2 has_code=true
// expect: stop: closed_sig=SIGTERM disposed_ok=true
// expect: serve_stdio: sum=42 err=-32000:nope:{"why":1}
// Tests std:jsonrpc's RpcClient.spawn over a child process's stdin and stdout:
// - "line" (NDJSON) framing with call, notify, out-of-order concurrent calls, child-initiated
//   request and notification, call timeout, and separate stderr (callback + stream)
// - "content-length" (LSP) framing with multi-byte UTF-8 payloads, split chunks, and coalesced
//   frames
// - maxMessageBytes enforcement on both line and Content-Length framing
// - pending calls failing immediately with RpcError when the child exits/crashes mid-call
// - close() and [Symbol.dispose]() stopping the child cleanly via child.stop()
import { RpcClient, RpcError, RpcServer } from "std:jsonrpc";

type AddParams = { a: i64; b: i64 };
type TagParams = { tag: string };
type AskParams = { n: i64 };
type AskReply = { doubled: i64 };
type NoteParams = { text: string };
type ReverseReply = { remembered: string; asked: i64 };
type EchoParams = { text: string };

function writeStdoutRaw(text: string): void {
  process.stdout.write(text);
}

function writeStderrRaw(text: string): void {
  process.stderr.write(text);
}

function frameLsp(body: string, extraHeader: string = ""): string {
  const bytes = new TextEncoder().encode(body).length;
  return extraHeader + "Content-Length: " + String(bytes) + "\r\n\r\n" + body;
}

async function runServerLine(): Promise<void> throws JsonError {
  let remembered = "";
  let slowId: string = "";
  while (true) {
    const line = await readLine();
    if (line === null) return;
    if (line.trim().length === 0) continue;
    let parsed: Json;
    try {
      parsed = JSON.parse(line);
    } catch (_e) {
      continue;
    }
    if (!(parsed instanceof Map)) continue;
    const method = parsed.get("method");
    if (typeof method !== "string") continue;
    const idText = parsed.has("id") ? JSON.stringify(parsed.get("id")) : "";
    const params = parsed.get("params");

    if (method === "add") {
      const p = JSON.parse<AddParams>(JSON.stringify(params));
      writeStdoutRaw(
        '{"jsonrpc":"2.0","result":' +
          String(p.a + p.b) +
          ',"id":' +
          idText +
          "}\n",
      );
    } else if (method === "remember") {
      const p = JSON.parse<TagParams>(JSON.stringify(params));
      remembered = p.tag;
    } else if (method === "slow") {
      slowId = idText;
    } else if (method === "fast") {
      // Answer fast first, then slow, to verify out-of-order ID correlation.
      writeStdoutRaw(
        '{"jsonrpc":"2.0","result":"fast-ok","id":' + idText + "}\n",
      );
      if (slowId.length > 0) {
        writeStdoutRaw(
          '{"jsonrpc":"2.0","result":"slow-ok","id":' + slowId + "}\n",
        );
        slowId = "";
      }
    } else if (method === "trigger_reverse") {
      writeStderrRaw("stderr-log-line\n");
      writeStdoutRaw(
        '{"jsonrpc":"2.0","method":"client/note","params":{"text":"from-child"}}\n',
      );
      writeStdoutRaw(
        '{"jsonrpc":"2.0","method":"client/ask","params":{"n":21},"id":"rev-1"}\n',
      );
      const replyLine = await readLine();
      let asked: i64 = -1;
      if (replyLine !== null) {
        const rep = JSON.parse(replyLine);
        if (rep instanceof Map && rep.has("result")) {
          const r = JSON.parse<AskReply>(JSON.stringify(rep.get("result")));
          asked = r.doubled;
        }
      }
      writeStdoutRaw(
        '{"jsonrpc":"2.0","result":{"remembered":' +
          JSON.stringify(remembered) +
          ',"asked":' +
          String(asked) +
          '},"id":' +
          idText +
          "}\n",
      );
    } else if (method === "hang") {
      // Intentionally do not answer so caller's timeout triggers.
    }
  }
}

function findHeadersEnd(buf: Ref<u8[]>, from: usize): i64 {
  for (let i = from; i < buf.length && buf.length - i >= 4; i++) {
    if (
      buf[i] === 13 &&
      buf[i + 1] === 10 &&
      buf[i + 2] === 13 &&
      buf[i + 3] === 10
    ) {
      return i as i64;
    }
  }
  return -1;
}

function parseLspLen(headerText: string): i64 {
  for (const line of headerText.split("\r\n")) {
    const lower = line.trim().toLowerCase();
    if (lower.startsWith("content-length:")) {
      return (
        parseInt(
          line
            .trim()
            .slice("content-length:".length as i64)
            .trim(),
          10,
        ) ?? -1
      );
    }
  }
  return -1;
}

async function runServerLsp(): Promise<void> throws JsonError {
  let sawNotify = false;
  let buf: u8[] = [];
  const decoder = new TextDecoder();
  for await (const chunk of process.stdin) {
    for (const b of chunk) buf.push(b);
    let at: usize = 0;
    while (true) {
      const end = findHeadersEnd(buf, at);
      if (end < 0) break;
      const headerText = decoder.decode(buf.slice(at as i64, end));
      const contentLen = parseLspLen(headerText);
      if (contentLen < 0) return;
      const bodyStart = (end as usize) + 4;
      if (buf.length - bodyStart < (contentLen as usize)) break;
      const bodyEnd = bodyStart + (contentLen as usize);
      const body = decoder.decode(buf.slice(bodyStart as i64, bodyEnd as i64));
      at = bodyEnd;

      let parsed: Json;
      try {
        parsed = JSON.parse(body);
      } catch (_e) {
        continue;
      }
      if (!(parsed instanceof Map)) continue;
      const method = parsed.get("method");
      if (typeof method !== "string") continue;
      const idText = parsed.has("id") ? JSON.stringify(parsed.get("id")) : "";
      const params = parsed.get("params");

      if (method === "ping") {
        sawNotify = true;
      } else if (method === "echo") {
        const p = JSON.parse<EchoParams>(JSON.stringify(params));
        const resp =
          '{"jsonrpc":"2.0","result":' +
          JSON.stringify(p.text) +
          ',"id":' +
          idText +
          "}";
        const frame = frameLsp(
          resp,
          "Content-Type: application/vscode-jsonrpc; charset=utf-8\r\n",
        );
        // Send the frame in three split chunks to exercise incremental reassembly.
        const split1 = frame.slice(0, 12);
        const split2 = frame.slice(12, 40);
        const split3 = frame.slice(40);
        writeStdoutRaw(split1);
        await sleep(10);
        writeStdoutRaw(split2);
        await sleep(10);
        writeStdoutRaw(split3);
      } else if (method === "chunked") {
        const note =
          '{"jsonrpc":"2.0","method":"lsp/note","params":{"text":"lsp-note"}}';
        const resp =
          '{"jsonrpc":"2.0","result":' +
          JSON.stringify(sawNotify ? "chunk-ok" : "no-notify") +
          ',"id":' +
          idText +
          "}";
        // Coalesce notification + response into a single write.
        writeStdoutRaw(frameLsp(note) + frameLsp(resp));
      }
    }
    if (at > 0) buf = buf.slice(at as i64);
  }
}

async function runServerOversizeLine(): Promise<void> {
  const _line = await readLine();
  let big = "";
  for (let i = 0; i < 200; i++) big = big + "x";
  writeStdoutRaw('{"jsonrpc":"2.0","result":"' + big + '","id":1}\n');
  await sleep(500);
}

async function runServerOversizeLsp(): Promise<void> {
  for await (const _chunk of process.stdin) {
    writeStdoutRaw("Content-Length: 999999\r\n\r\n");
    await sleep(500);
    return;
  }
}

async function runServerDupCl(): Promise<void> {
  for await (const _chunk of process.stdin) {
    writeStdoutRaw("Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}");
    await sleep(500);
    return;
  }
}

async function runServerCrash(): Promise<void> {
  const _line = await readLine();
  process.exit(42);
}

async function runServerHang(): Promise<void> {
  await sleep(30000);
}

async function runServerServeStdio(): Promise<void> {
  let rpc = new RpcServer();
  rpc.method("add", async (p: AddParams): Promise<i64 | RpcError> => p.a + p.b);
  rpc.method(
    "fail",
    async (_p: AddParams): Promise<i64 | RpcError> =>
      new RpcError(-32000, "nope", '{"why":1}'),
  );
  await rpc.serveStdio();
}

async function collectStderr(
  stream: Dyn<AsyncGenerator<string>>,
): Promise<string> {
  let parts: string[] = [];
  for await (const chunk of stream) parts.push(chunk);
  return parts.join("");
}

type LineTestState = {
  stderrChunks: Lock<string[]>;
  notes: Lock<string[]>;
};

async function testLineMode(): Promise<void> throws
  RpcError | IoError | TaskPanic {
  const box = shared<LineTestState>({
    stderrChunks: new Lock<string[]>([]),
    notes: new Lock<string[]>([]),
  });
  const cbBox = box.clone();
  const client = RpcClient.spawn(process.execPath, ["--server-line"], {
    framing: "line",
    onStderr: (chunk: string) => {
      cbBox.stderrChunks.update((list) => {
        list.push(chunk);
      });
    },
  });
  const stderrTask = spawn(collectStderr(client.stderr));

  client.onRequest<AskParams, AskReply>(
    "client/ask",
    async (p: AskParams): Promise<AskReply | RpcError> => ({
      doubled: p.n * 2,
    }),
  );
  const noteBox = box.clone();
  client.onNotification<NoteParams>(
    "client/note",
    async (p: NoteParams): Promise<void> => {
      noteBox.notes.update((list) => {
        list.push(p.text);
      });
    },
  );

  const sum = await client.call<AddParams, i64>("add", { a: 20, b: 22 });
  await client.notify<TagParams>("remember", { tag: "hello" });

  // Concurrent calls answered out of order.
  const [slowRes, fastRes] = await Promise.all([
    client.call<Json, string>("slow", null),
    client.call<Json, string>("fast", null),
  ]);

  // Child-initiated notification + request + stderr log.
  const rev = await client.call<Json, ReverseReply>("trigger_reverse", null);

  // Per-call timeout should fail cleanly without breaking subsequent calls.
  let timedOut = false;
  try {
    const _never = await client.call<Json, string>("hang", null, {
      timeoutMs: 40,
    });
  } catch (e) {
    if (e instanceof RpcError && e.message.includes("timed out")) {
      timedOut = true;
    }
  }
  // Per-call AbortSignal cancellation should fail cleanly without breaking subsequent calls.
  const ac = new AbortController();
  const sig = ac.signal;
  const aborter = spawn(async () => {
    await sleep(25);
    ac.abort();
  });
  let aborted = false;
  try {
    const _never2 = await client.call<Json, string>("hang", null, {
      signal: sig,
    });
  } catch (e) {
    if (e instanceof RpcError && e.message.includes("aborted")) {
      aborted = true;
    }
  }
  await aborter.join();
  const afterTimeout = await client.call<AddParams, i64>("add", { a: 4, b: 5 });

  client.close();
  const _exit = await client.exited;
  const streamStderr = await stderrTask.join();
  const cbStderr = box.stderrChunks.update((list) => list.join(""));
  const noteGot = box.notes.update((list) => list.join(","));

  console.log(
    `line: sum=${sum} concurrent=${slowRes}|${fastRes} reverse=${rev.remembered}:${rev.asked} note=${noteGot} timeout=${timedOut} aborted=${aborted} after_timeout=${afterTimeout} stderr_cb=${cbStderr.includes("stderr-log-line")} stderr_stream=${streamStderr.includes("stderr-log-line")}`,
  );
}

type NoteBox = { notes: Lock<string[]> };

async function testContentLengthMode(): Promise<void> throws
  RpcError | IoError {
  const box = shared<NoteBox>({ notes: new Lock<string[]>([]) });
  const client = RpcClient.spawn(process.execPath, ["--server-lsp"], {
    framing: "content-length",
  });
  const noteBox = box.clone();
  client.onNotification<NoteParams>(
    "lsp/note",
    async (p: NoteParams): Promise<void> => {
      noteBox.notes.update((list) => {
        list.push(p.text);
      });
    },
  );

  await client.notify<TagParams>("ping", { tag: "ok" });
  const payload = "\u{1F600}\u9B5A-caf\u00E9";
  const echoed = await client.call<EchoParams, string>("echo", {
    text: payload,
  });
  const chunked = await client.call<Json, string>("chunked", null);
  // Give notification dispatcher a tick to finish before stopping.
  await sleep(15);
  const _exit = await client.stop();
  const noteGot = box.notes.update((list) => list.join(","));

  console.log(`lsp: echo=${echoed} chunked=${chunked} note=${noteGot}`);
}

async function testOversized(): Promise<void> throws IoError {
  const c1 = RpcClient.spawn(process.execPath, ["--server-oversize-line"], {
    framing: "line",
    maxMessageBytes: 64,
  });
  let lineRejected = false;
  try {
    const _r = await c1.call<Json, string>("big", null);
  } catch (e) {
    if (e instanceof RpcError && e.message.includes("maxMessageBytes")) {
      lineRejected = true;
    }
  }
  const _e1 = await c1.stop();

  const c2 = RpcClient.spawn(process.execPath, ["--server-oversize-lsp"], {
    framing: "content-length",
    maxMessageBytes: 64,
  });
  let lspRejected = false;
  try {
    const _r = await c2.call<Json, string>("big", null);
  } catch (e) {
    if (e instanceof RpcError && e.message.includes("maxMessageBytes")) {
      lspRejected = true;
    }
  }
  const _e2 = await c2.stop();

  const c3 = RpcClient.spawn(process.execPath, ["--server-dup-cl"], {
    framing: "content-length",
  });
  let dupClRejected = false;
  try {
    const _r = await c3.call<Json, string>("dup", null);
  } catch (e) {
    if (e instanceof RpcError && e.message.includes("Content-Length")) {
      dupClRejected = true;
    }
  }
  const _e3 = await c3.stop();

  console.log(
    `oversize: line=${lineRejected} lsp=${lspRejected} dup_cl=${dupClRejected}`,
  );
}

async function expectCrashError(
  client: Ref<RpcClient>,
  method: string,
): Promise<string> {
  try {
    const _r = await client.call<Json, string>(method, null);
    return "unexpected-ok";
  } catch (e) {
    if (e instanceof RpcError) return e.message;
    return "wrong-error:" + e.message;
  }
}

async function testCrashMidCall(): Promise<void> throws IoError {
  const client = RpcClient.spawn(process.execPath, ["--server-crash"], {
    framing: "line",
  });
  const [m1, m2] = await Promise.all([
    expectCrashError(client, "die"),
    expectCrashError(client, "never"),
  ]);
  const _exit = await client.exited;
  const failed =
    (m1.includes("exited") ? 1 : 0) + (m2.includes("exited") ? 1 : 0);
  const hasCode = m1.includes("42") && m2.includes("42");
  console.log(`crash: failed=${failed} has_code=${hasCode}`);
}

async function testCloseAndDispose(): Promise<void> throws IoError {
  const client = RpcClient.spawn(process.execPath, ["--server-hang"], {
    stopGrace: 1000,
  });
  client.close();
  const exit = await client.exited;
  const sig = exit !== null ? (exit.signal ?? "none") : "null";

  let disposedOk: boolean;
  {
    using _scoped = RpcClient.spawn(process.execPath, ["--server-hang"], {
      stopGrace: 1000,
    });
    disposedOk = true;
  }
  await sleep(30);
  console.log(`stop: closed_sig=${sig} disposed_ok=${disposedOk}`);
}

async function testServeStdioInterop(): Promise<void> throws
  RpcError | IoError {
  const client = RpcClient.spawn(process.execPath, ["--server-serve-stdio"]);
  const sum = await client.call<AddParams, i64>("add", { a: 19, b: 23 });
  let errStr = "";
  try {
    const _x = await client.call<AddParams, i64>("fail", { a: 1, b: 2 });
  } catch (e) {
    if (e instanceof RpcError) errStr = `${e.code}:${e.message}:${e.data}`;
  }
  await client.notify<AddParams>("add", { a: 1, b: 1 });
  const _exit = await client.stop();
  console.log(`serve_stdio: sum=${sum} err=${errStr}`);
}

async function main(): Promise<void> throws
  RpcError | IoError | JsonError | TaskPanic {
  const mode = process.argv.length > 2 ? process.argv[2]! : "";
  if (mode === "--server-line") {
    await runServerLine();
    return;
  }
  if (mode === "--server-lsp") {
    await runServerLsp();
    return;
  }
  if (mode === "--server-oversize-line") {
    await runServerOversizeLine();
    return;
  }
  if (mode === "--server-oversize-lsp") {
    await runServerOversizeLsp();
    return;
  }
  if (mode === "--server-dup-cl") {
    await runServerDupCl();
    return;
  }
  if (mode === "--server-crash") {
    await runServerCrash();
    return;
  }
  if (mode === "--server-hang") {
    await runServerHang();
    return;
  }
  if (mode === "--server-serve-stdio") {
    await runServerServeStdio();
    return;
  }

  await testLineMode();
  await testContentLengthMode();
  await testOversized();
  await testCrashMidCall();
  await testCloseAndDispose();
  await testServeStdioInterop();
}
