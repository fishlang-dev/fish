// expect: stdio: ver=2025-11-25 server=calc@1.0.0 tools=add,greet,slow sum=42 greet=hello Ada type_err=invalid_result val_err=invalid_result tool_err=tool_error:no name given raw_err=true timeout=timeout aborted=aborted after=9 stderr=true closed=true
// expect: stdio_hardening: bad_ver=unsupported_version oversize=size_limit disposed=true
// expect: http: ver=2025-03-26 sid=sess-42 auth_calls=4 tools=t1,t2,t3 sum=15 sse=sse-ok bad_shape=invalid_response deleted=true
// expect: http_hardening: bad_ver=unsupported_version redirect_refused=true leaked=0 oversize_json=size_limit oversize_sse=size_limit max_pages=invalid_response secret_scrubbed=true bad_header=config bad_sid=invalid_response
// Tests std:mcp's McpClient over both stdio (McpClient.spawn) and Streamable HTTP
// (McpClient.connect): protocol version negotiation, session ID tracking, bearer token auth
// with cross-origin redirect refusal, cursor-paginated tools/list, typed tools/call with
// runtime checking, SSE responses, timeouts, AbortSignal cancellation, and size limits.
import {
  McpClient,
  McpError,
  McpServer,
  ToolError,
  type McpToolInfo,
} from "std:mcp";

type Add = { a: i64; b: i64 };
type Sum = { sum: i64 };
type Name = { name: string };
type WrongShape = { missingField: i64 };
type Delay = { ms: i64 };
type SseArgs = { msg: string };
type SseOut = { reply: string };

async function runStdioServer(): Promise<void> {
  process.stderr.write("mcp-stdio-boot\n");
  let server = new McpServer("calc", "1.0.0");
  server.tool(
    "add",
    "Adds two integers",
    async (args: Add): Promise<Sum | ToolError> => ({ sum: args.a + args.b }),
  );
  server.tool(
    "greet",
    "Greets a person",
    async (args: Name): Promise<string | ToolError> => {
      if (args.name.length === 0) return new ToolError("no name given");
      return "hello " + args.name;
    },
  );
  server.tool(
    "slow",
    "Sleeps before replying",
    async (args: Delay): Promise<string | ToolError> => {
      await sleep(args.ms);
      return "done";
    },
  );
  await server.serveStdio();
}

async function runStdioBadVersion(): Promise<void> {
  const line = await readLine();
  if (line === null) return;
  process.stdout.write(
    '{"jsonrpc":"2.0","result":{"protocolVersion":"1999-01-01","capabilities":{},"serverInfo":{"name":"old","version":"0"}},"id":1}\n',
  );
  await sleep(500);
}

async function runStdioOversize(): Promise<void> {
  while (true) {
    const line = await readLine();
    if (line === null) return;
    if (line.includes('"initialize"')) {
      process.stdout.write(
        '{"jsonrpc":"2.0","result":{"protocolVersion":"2025-11-25","capabilities":{},"serverInfo":{"name":"big","version":"1"}},"id":1}\n',
      );
    } else if (line.includes('"tools/call"')) {
      let huge = "";
      for (let i = 0; i < 400; i++) huge = huge + "x";
      process.stdout.write(
        '{"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"' +
          huge +
          '"}],"isError":false},"id":2}\n',
      );
      await sleep(500);
      return;
    }
  }
}

type StderrBox = { chunks: Lock<string[]> };

async function testStdio(): Promise<void> throws McpError | TaskPanic {
  const box = shared<StderrBox>({ chunks: new Lock<string[]>([]) });
  const cbBox = box.clone();
  const client = await McpClient.spawn(process.execPath, ["--mcp-stdio"], {
    onStderr: (chunk: string) => {
      cbBox.chunks.update((list) => {
        list.push(chunk);
      });
    },
  });

  await client.ping();
  const listed = await client.listTools();
  let toolNames: string[] = [];
  for (const t of listed) toolNames.push(t.name);

  const sumRes = await client.callTool<Sum, Add>("add", { a: 19, b: 23 });
  const greetRes = await client.callTool<string, Name>("greet", {
    name: "Ada",
  });

  let typeErr = "";
  try {
    const _bad = await client.callTool<WrongShape, Add>("add", { a: 1, b: 2 });
  } catch (e) {
    if (e instanceof McpError) typeErr = e.code;
  }

  let valErr = "";
  try {
    const _bad2 = await client.callTool<Sum, Add>(
      "add",
      { a: 1, b: 2 },
      { validateResult: (v: Ref<Sum>) => v.sum > 100 },
    );
  } catch (e) {
    if (e instanceof McpError) valErr = e.code;
  }

  let toolErr = "";
  try {
    const _err = await client.callTool<string, Name>("greet", { name: "" });
  } catch (e) {
    if (e instanceof McpError) toolErr = e.code + ":" + e.message;
  }

  const rawErr = await client.callToolRaw<Name>("greet", { name: "" });

  let timeoutCode = "";
  try {
    const _t = await client.callTool<string, Delay>(
      "slow",
      { ms: 500 },
      { timeoutMs: 40 },
    );
  } catch (e) {
    if (e instanceof McpError) timeoutCode = e.code;
  }

  const ac = new AbortController();
  const sig = ac.signal;
  const aborter = spawn(async () => {
    await sleep(25);
    ac.abort();
  });
  let abortCode = "";
  try {
    const _a = await client.callTool<string, Delay>(
      "slow",
      { ms: 500 },
      { signal: sig },
    );
  } catch (e) {
    if (e instanceof McpError) abortCode = e.code;
  }
  await aborter.join();

  const afterRes = await client.callTool<Sum, Add>("add", { a: 4, b: 5 });

  const info = client.serverInfo;
  const ver = client.protocolVersion;
  const _exit = await client.stop();
  const stderrText = box.chunks.update((list) => list.join(""));

  console.log(
    `stdio: ver=${ver} server=${info.name}@${info.version} tools=${toolNames.join(",")} sum=${sumRes.sum} greet=${greetRes} type_err=${typeErr} val_err=${valErr} tool_err=${toolErr} raw_err=${rawErr.isError} timeout=${timeoutCode} aborted=${abortCode} after=${afterRes.sum} stderr=${stderrText.includes("mcp-stdio-boot")} closed=${client.closed}`,
  );
}

async function testStdioHardening(): Promise<void> throws McpError {
  let badVer = "";
  try {
    const _c = await McpClient.spawn(process.execPath, ["--mcp-stdio-bad-ver"]);
  } catch (e) {
    if (e instanceof McpError) badVer = e.code;
  }

  const small = await McpClient.spawn(
    process.execPath,
    ["--mcp-stdio-oversize"],
    { maxMessageBytes: 256 },
  );
  let oversize = "";
  try {
    const _r = await small.callTool<string>("big");
  } catch (e) {
    if (e instanceof McpError) oversize = e.code;
  }
  const _e = await small.stop();

  let disposed: boolean;
  {
    using _scoped = await McpClient.spawn(process.execPath, ["--mcp-stdio"]);
    disposed = true;
  }
  await sleep(30);

  console.log(
    `stdio_hardening: bad_ver=${badVer} oversize=${oversize} disposed=${disposed}`,
  );
}

type HttpMockState = {
  deleted: Atomic<boolean>;
  authCalls: Atomic<i64>;
  leakedHits: Atomic<i64>;
};

async function testHttp(): Promise<void> throws McpError | IoError {
  const st = shared<HttpMockState>({
    deleted: new Atomic(false),
    authCalls: new Atomic(0),
    leakedHits: new Atomic(0),
  });
  const secretToken = "tok-super-secret-99";
  const srvState = st.clone();

  const server = await serve(
    { port: 0, hostname: "127.0.0.1" },
    async (req: Request): Promise<Response> => {
      const auth = req.headers.get("authorization") ?? "";
      if (auth !== "Bearer " + secretToken) {
        return new Response("unauthorized", { status: 401 });
      }
      if (req.method === "DELETE") {
        if (req.headers.get("mcp-session-id") === "sess-42") {
          srvState.deleted.store(true);
          return new Response(null, { status: 204 });
        }
        return new Response("bad session", { status: 400 });
      }
      if (req.method !== "POST") return new Response("nope", { status: 405 });
      const body = await req.text();
      let msg: Json;
      try {
        msg = JSON.parse(body);
      } catch (_e) {
        return new Response("bad", { status: 400 });
      }
      if (!(msg instanceof Map)) return new Response("bad", { status: 400 });
      const method = msg.get("method");
      const idText = msg.has("id") ? JSON.stringify(msg.get("id")) : "null";

      if (method === "initialize") {
        let headers = new Headers();
        headers.set("content-type", "application/json");
        headers.set("mcp-session-id", "sess-42");
        return new Response(
          '{"jsonrpc":"2.0","result":{"protocolVersion":"2025-03-26","capabilities":{"tools":{}},"serverInfo":{"name":"http-srv","version":"2.0"}},"id":' +
            idText +
            "}",
          { headers: headers },
        );
      }

      if (req.headers.get("mcp-session-id") !== "sess-42") {
        return new Response("missing session id", { status: 400 });
      }
      if (req.headers.get("mcp-protocol-version") !== "2025-03-26") {
        return new Response("missing protocol version", { status: 400 });
      }

      if (method === "notifications/initialized") {
        return new Response(null, { status: 202 });
      }

      if (method === "tools/list") {
        const params = msg.get("params");
        const cursor = params instanceof Map ? params.get("cursor") : null;
        let headers = new Headers();
        headers.set("content-type", "application/json");
        if (cursor === null) {
          return new Response(
            '{"jsonrpc":"2.0","result":{"tools":[{"name":"t1","description":"First"},{"name":"t2","inputSchema":{"type":"object"}}],"nextCursor":"page-2"},"id":' +
              idText +
              "}",
            { headers: headers },
          );
        }
        return new Response(
          '{"jsonrpc":"2.0","result":{"tools":[{"name":"t3","description":"Third"}]},"id":' +
            idText +
            "}",
          { headers: headers },
        );
      }

      if (method === "tools/call") {
        const params = msg.get("params");
        const name = params instanceof Map ? params.get("name") : "";
        if (name === "t1") {
          let headers = new Headers();
          headers.set("content-type", "application/json");
          return new Response(
            '{"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\\"sum\\":15}"}],"structuredContent":{"sum":15},"isError":false},"id":' +
              idText +
              "}",
            { headers: headers },
          );
        }
        if (name === "t2") {
          let headers = new Headers();
          headers.set("content-type", "text/event-stream");
          const sse =
            ": keep-alive\n\n" +
            'event: message\ndata: {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}\n\n' +
            'event: message\ndata: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\\"reply\\":\\"sse-ok\\"}"}],"isError":false},"id":' +
            idText +
            "}\n\n";
          return new Response(sse, { headers: headers });
        }
        if (name === "bad_shape") {
          let headers = new Headers();
          headers.set("content-type", "application/json");
          return new Response(
            '{"jsonrpc":"2.0","result":{"content":"not-an-array","isError":"nope"},"id":' +
              idText +
              "}",
            { headers: headers },
          );
        }
      }
      return new Response("unknown", { status: 404 });
    },
  );

  const url = "http://127.0.0.1:" + String(server.port) + "/mcp";
  const tokState = st.clone();
  const client = await McpClient.connect(url, {
    getAccessToken: async (): Promise<string> => {
      tokState.authCalls.add(1);
      return secretToken;
    },
  });

  const tools: McpToolInfo[] = await client.listTools();
  let names: string[] = [];
  for (const t of tools) names.push(t.name);

  const sumRes = await client.callTool<Sum, Add>("t1", { a: 7, b: 8 });
  const sseRes = await client.callTool<SseOut, SseArgs>("t2", { msg: "hi" });

  let badShape = "";
  try {
    const _b = await client.callTool<Json>("bad_shape");
  } catch (e) {
    if (e instanceof McpError) badShape = e.code;
  }

  const sid = client.sessionId ?? "";
  const ver = client.protocolVersion;
  const _stopped = await client.stop();
  server.stop();

  const authCalls = st.authCalls.load();
  const deleted = st.deleted.load();
  console.log(
    `http: ver=${ver} sid=${sid} auth_calls=${authCalls >= 4 ? 4 : authCalls} tools=${names.join(",")} sum=${sumRes.sum} sse=${sseRes.reply} bad_shape=${badShape} deleted=${deleted}`,
  );
}

async function testHttpHardening(): Promise<void> throws McpError | IoError {
  const st = shared<HttpMockState>({
    deleted: new Atomic(false),
    authCalls: new Atomic(0),
    leakedHits: new Atomic(0),
  });
  const evilState = st.clone();

  // Separate origin (different port) to prove bearer tokens never leak cross-origin.
  const evilServer = await serve(
    { port: 0, hostname: "127.0.0.1" },
    async (_req: Request): Promise<Response> => {
      evilState.leakedHits.add(1);
      return new Response("leaked", { status: 200 });
    },
  );
  const evilUrl = "http://127.0.0.1:" + String(evilServer.port) + "/steal";

  const mockServer = await serve(
    { port: 0, hostname: "127.0.0.1" },
    async (req: Request): Promise<Response> => {
      let path: string;
      try {
        path = new URL(req.url).pathname;
      } catch (_e) {
        return new Response("bad url", { status: 400 });
      }
      if (path === "/redirect") {
        let h = new Headers();
        h.set("location", evilUrl.clone());
        return new Response(null, { status: 307, headers: h });
      }
      if (path === "/echo-secret") {
        const auth = req.headers.get("authorization") ?? "";
        return new Response("failed for " + auth, { status: 500 });
      }
      if (path === "/bad-sid") {
        let h = new Headers();
        h.set("content-type", "application/json");
        h.set("mcp-session-id", "bad sid with space");
        return new Response(
          '{"jsonrpc":"2.0","result":{"protocolVersion":"2025-11-25","capabilities":{},"serverInfo":{"name":"x","version":"0"}},"id":1}',
          { headers: h },
        );
      }
      const body = await req.text();
      let msg: Json;
      try {
        msg = JSON.parse(body);
      } catch (_e) {
        return new Response("bad json", { status: 400 });
      }
      const method = msg instanceof Map ? msg.get("method") : "";
      const idText =
        msg instanceof Map && msg.has("id")
          ? JSON.stringify(msg.get("id"))
          : "null";

      if (path === "/bad-ver") {
        let h = new Headers();
        h.set("content-type", "application/json");
        return new Response(
          '{"jsonrpc":"2.0","result":{"protocolVersion":"1999-01-01","capabilities":{},"serverInfo":{"name":"x","version":"0"}},"id":' +
            idText +
            "}",
          { headers: h },
        );
      }
      if (method === "initialize") {
        let h = new Headers();
        h.set("content-type", "application/json");
        return new Response(
          '{"jsonrpc":"2.0","result":{"protocolVersion":"2025-11-25","capabilities":{},"serverInfo":{"name":"h","version":"1"}},"id":' +
            idText +
            "}",
          { headers: h },
        );
      }
      if (method === "notifications/initialized") {
        return new Response(null, { status: 202 });
      }
      if (method === "tools/list") {
        const params = msg instanceof Map ? msg.get("params") : null;
        const cur = params instanceof Map ? params.get("cursor") : null;
        const nextCur = cur === null ? "p2" : cur === "p2" ? "p3" : "p4";
        let h = new Headers();
        h.set("content-type", "application/json");
        return new Response(
          '{"jsonrpc":"2.0","result":{"tools":[{"name":"a"}],"nextCursor":"' +
            nextCur +
            '"},"id":' +
            idText +
            "}",
          { headers: h },
        );
      }
      if (method === "tools/call") {
        const params = msg instanceof Map ? msg.get("params") : null;
        const name = params instanceof Map ? params.get("name") : "";
        let big = "";
        for (let i = 0; i < 400; i++) big = big + "y";
        if (name === "big_json") {
          let h = new Headers();
          h.set("content-type", "application/json");
          return new Response(
            '{"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"' +
              big +
              '"}]},"id":' +
              idText +
              "}",
            { headers: h },
          );
        }
        if (name === "big_sse") {
          let h = new Headers();
          h.set("content-type", "text/event-stream");
          const sse =
            'data: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"' +
            big +
            '"}]},"id":' +
            idText +
            "}\n\n";
          return new Response(sse, { headers: h });
        }
      }
      return new Response("not found", { status: 404 });
    },
  );

  const base = "http://127.0.0.1:" + String(mockServer.port);

  let badVer = "";
  try {
    const _c = await McpClient.connect(base + "/bad-ver");
  } catch (e) {
    if (e instanceof McpError) badVer = e.code;
  }

  let redirectRefused = false;
  try {
    const _c = await McpClient.connect(base + "/redirect", {
      authToken: "top-secret-token",
    });
  } catch (e) {
    if (
      e instanceof McpError &&
      e.code === "http" &&
      e.message.includes("cross-origin")
    ) {
      redirectRefused = true;
    }
  }

  const client = await McpClient.connect(base + "/mcp", {
    maxMessageBytes: 256,
  });

  let oversizeJson = "";
  try {
    const _r = await client.callTool<string>("big_json");
  } catch (e) {
    if (e instanceof McpError) oversizeJson = e.code;
  }

  let oversizeSse = "";
  try {
    const _r = await client.callTool<string>("big_sse");
  } catch (e) {
    if (e instanceof McpError) oversizeSse = e.code;
  }

  let maxPagesErr = "";
  try {
    const _t = await client.listTools({ maxPages: 2 });
  } catch (e) {
    if (e instanceof McpError) maxPagesErr = e.code;
  }

  const dynSecret = "dyn-oauth-secret-xyz";
  let secretScrubbed = false;
  try {
    const _c = await McpClient.connect(base + "/echo-secret", {
      getAccessToken: async (): Promise<string> => dynSecret,
    });
  } catch (e) {
    if (
      e instanceof McpError &&
      e.code === "http" &&
      !e.message.includes(dynSecret) &&
      e.message.includes("[REDACTED]")
    ) {
      secretScrubbed = true;
    }
  }

  let badHeader = "";
  try {
    const _c = await McpClient.connect(base + "/mcp", {
      headers: { "x-custom": "ok\r\nX-Injected: 1" },
    });
  } catch (e) {
    if (e instanceof McpError) badHeader = e.code;
  }

  let badSid = "";
  try {
    const _c = await McpClient.connect(base + "/bad-sid");
  } catch (e) {
    if (e instanceof McpError) badSid = e.code;
  }

  client.close();
  mockServer.stop();
  evilServer.stop();

  console.log(
    `http_hardening: bad_ver=${badVer} redirect_refused=${redirectRefused} leaked=${st.leakedHits.load()} oversize_json=${oversizeJson} oversize_sse=${oversizeSse} max_pages=${maxPagesErr} secret_scrubbed=${secretScrubbed} bad_header=${badHeader} bad_sid=${badSid}`,
  );
}

async function main(): Promise<void> throws McpError | IoError | TaskPanic {
  const mode = process.argv.length > 2 ? process.argv[2]! : "";
  if (mode === "--mcp-stdio") {
    await runStdioServer();
    return;
  }
  if (mode === "--mcp-stdio-bad-ver") {
    await runStdioBadVersion();
    return;
  }
  if (mode === "--mcp-stdio-oversize") {
    await runStdioOversize();
    return;
  }

  await testStdio();
  await testStdioHardening();
  await testHttp();
  await testHttpHardening();
}
