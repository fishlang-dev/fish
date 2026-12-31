// End-to-end tests for std:mcp resources, URI templates, prompts, subscriptions, and
// notifications over stdio and Streamable HTTP, compiled via src/ and run under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string, stdinText: string = ""): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-std-mcp-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran =
      stdinText.length > 0
        ? spawnSync("env", ["FISH_LEAKS=1", out], { input: stdinText })
        : spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    same(err, "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code: ${ran.status ?? -1}`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test(
  "std:mcp capabilities, static resources, URI templates, prompts, and tools coexistence",
  () => {
    const src = `
import {
  McpServer,
  ToolError,
  type PromptResult,
  type ResourceContent,
} from "std:mcp";
import { RpcError } from "std:jsonrpc";

type AddArgs = { a: i64; b: i64 };
type AddOut = { sum: i64 };
type DocParams = { id: i64 };
type ItemParams = { category: string; id: i64 };
type ReviewArgs = { code: string; maxIssues?: i64; strict?: boolean };

async function main(): Promise<void> {
  // 1. Tools-only server keeps minimal capabilities for backward compatibility.
  let toolsOnly = new McpServer("tools-only", "1.0.0");
  toolsOnly.tool("add", "Adds two numbers", async (args: AddArgs): Promise<AddOut | ToolError> => ({
    sum: args.a + args.b,
  }));
  const initToolsOnly = (await toolsOnly.handle(
    '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-06-18"},"id":1}',
  ))!;
  assert(
    initToolsOnly.includes('"protocolVersion":"2025-06-18"'),
    "tools-only version: " + initToolsOnly,
  );
  assert(
    initToolsOnly.includes('"capabilities":{"tools":{"listChanged":false}}'),
    "tools-only caps: " + initToolsOnly,
  );

  // 2. Full server with tools, static resources, URI templates, and prompts.
  let server = new McpServer("full-mcp", "2.0.0");
  server.tool("add", "Adds two numbers", async (args: AddArgs): Promise<AddOut | ToolError> => ({
    sum: args.a + args.b,
  }));
  server.resource(
    "file:///readme.md",
    { name: "readme", description: "Project readme", mimeType: "text/markdown" },
    async (_uri: string): Promise<ResourceContent | RpcError> => ({
      text: "# Fish MCP",
    }),
  );
  server.resource(
    "file:///logo.bin",
    { name: "logo", mimeType: "application/octet-stream" },
    async (_uri: string): Promise<ResourceContent | RpcError> => ({
      blob: "AQID",
    }),
  );
  server.resourceTemplate(
    "file:///docs/{id}",
    { name: "doc", description: "Document by integer id", mimeType: "text/plain" },
    async (params: DocParams, _uri: string): Promise<ResourceContent | RpcError> => ({
      text: "document " + String(params.id),
    }),
  );
  server.resourceTemplate(
    "item://{category}/{id}",
    { name: "item", description: "Catalog item", mimeType: "application/json" },
    async (params: ItemParams, _uri: string): Promise<ResourceContent | RpcError> => ({
      text: JSON.stringify(params),
    }),
  );
  server.prompt(
    "review",
    {
      description: "Review code snippet",
      argumentDescriptions: {
        code: "Source code to review",
        maxIssues: "Maximum issues to report",
      },
    },
    async (args: ReviewArgs): Promise<PromptResult | RpcError> => {
      const limit = args.maxIssues ?? 5;
      const mode = args.strict === true ? "strict" : "normal";
      return {
        description: "Code review prompt",
        messages: [
          {
            role: "user",
            content: {
              type: "text",
              text: "Review (" + mode + ", max " + String(limit) + "): " + args.code,
            },
          },
        ],
      };
    },
  );

  // Initialize negotiates version and advertises resources + prompts + tools.
  const initRes = (await server.handle(
    '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2099-01-01"},"id":1}',
  ))!;
  assert(initRes.includes('"protocolVersion":"2025-11-25"'), "fallback version: " + initRes);
  assert(initRes.includes('"tools":{"listChanged":false}'), "tools cap: " + initRes);
  assert(
    initRes.includes('"resources":{"subscribe":true,"listChanged":true}'),
    "resources cap: " + initRes,
  );
  assert(initRes.includes('"prompts":{"listChanged":true}'), "prompts cap: " + initRes);

  // tools/list and tools/call coexist cleanly.
  const tList = (await server.handle('{"jsonrpc":"2.0","method":"tools/list","id":2}'))!;
  assert(tList.includes('"name":"add"'), "tools/list: " + tList);
  const tCall = (await server.handle(
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"add","arguments":{"a":7,"b":8}},"id":3}',
  ))!;
  assert(tCall.includes('"sum":15'), "tools/call: " + tCall);

  // resources/list and resources/templates/list.
  const rList = (await server.handle('{"jsonrpc":"2.0","method":"resources/list","id":4}'))!;
  assert(rList.includes('"uri":"file:///readme.md"'), "rList readme: " + rList);
  assert(rList.includes('"description":"Project readme"'), "rList desc: " + rList);
  assert(rList.includes('"mimeType":"text/markdown"'), "rList mime: " + rList);
  assert(rList.includes('"uri":"file:///logo.bin"'), "rList logo: " + rList);

  const tplList = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/templates/list","id":5}',
  ))!;
  assert(tplList.includes('"uriTemplate":"file:///docs/{id}"'), "tplList doc: " + tplList);
  assert(tplList.includes('"uriTemplate":"item://{category}/{id}"'), "tplList item: " + tplList);

  // resources/read static text and binary blob.
  const readReadme = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/read","params":{"uri":"file:///readme.md"},"id":6}',
  ))!;
  assert(
    readReadme.includes('"contents":[{"uri":"file:///readme.md","mimeType":"text/markdown","text":"# Fish MCP"}]'),
    "readReadme: " + readReadme,
  );
  const readLogo = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/read","params":{"uri":"file:///logo.bin"},"id":7}',
  ))!;
  assert(
    readLogo.includes('"contents":[{"uri":"file:///logo.bin","mimeType":"application/octet-stream","blob":"AQID"}]'),
    "readLogo: " + readLogo,
  );

  // resources/read via URI templates with typed parameters and URL decoding.
  const readDoc = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/read","params":{"uri":"file:///docs/42"},"id":8}',
  ))!;
  assert(readDoc.includes('"text":"document 42"'), "readDoc: " + readDoc);

  const readItem = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/read","params":{"uri":"item://sci%20fi/7"},"id":9}',
  ))!;
  assert(
    readItem.includes(JSON.stringify('{"category":"sci fi","id":7}')),
    "readItem: " + readItem,
  );

  // Unknown URI -> -32002 Resource not found.
  const readMissing = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/read","params":{"uri":"file:///missing.txt"},"id":10}',
  ))!;
  assert(readMissing.includes('"code":-32002'), "readMissing: " + readMissing);

  // Invalid typed template param -> -32602.
  const readBadParam = (await server.handle(
    '{"jsonrpc":"2.0","method":"resources/read","params":{"uri":"file:///docs/notanint"},"id":11}',
  ))!;
  assert(readBadParam.includes('"code":-32602'), "readBadParam: " + readBadParam);

  // prompts/list.
  const pList = (await server.handle('{"jsonrpc":"2.0","method":"prompts/list","id":12}'))!;
  assert(pList.includes('"name":"review"'), "pList name: " + pList);
  assert(pList.includes('"description":"Review code snippet"'), "pList desc: " + pList);
  assert(pList.includes('"name":"code"'), "pList code arg: " + pList);
  assert(pList.includes('"description":"Source code to review"'), "pList arg desc: " + pList);
  assert(pList.includes('"required":true'), "pList req true: " + pList);
  assert(pList.includes('"required":false'), "pList req false: " + pList);

  // prompts/get with typed JSON args and string-encoded args.
  const pGet1 = (await server.handle(
    '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"review","arguments":{"code":"let x = 1;","maxIssues":3,"strict":true}},"id":13}',
  ))!;
  assert(pGet1.includes('"description":"Code review prompt"'), "pGet1 desc: " + pGet1);
  assert(pGet1.includes('"text":"Review (strict, max 3): let x = 1;"'), "pGet1 msg: " + pGet1);

  const pGet2 = (await server.handle(
    '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"review","arguments":{"code":"let y = 2;","maxIssues":"2","strict":"false"}},"id":14}',
  ))!;
  assert(pGet2.includes('"text":"Review (normal, max 2): let y = 2;"'), "pGet2 msg: " + pGet2);

  // prompts/get with optional args omitted.
  const pGet3 = (await server.handle(
    '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"review","arguments":{"code":"fn()"}},"id":15}',
  ))!;
  assert(pGet3.includes('"text":"Review (normal, max 5): fn()"'), "pGet3 msg: " + pGet3);

  // prompts/get with missing required arg -> -32602.
  const pMissingArg = (await server.handle(
    '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"review","arguments":{}},"id":16}',
  ))!;
  assert(pMissingArg.includes('"code":-32602'), "pMissingArg: " + pMissingArg);

  // prompts/get with invalid typed arg -> -32602.
  const pBadArg = (await server.handle(
    '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"review","arguments":{"code":"x","maxIssues":"nope"}},"id":17}',
  ))!;
  assert(pBadArg.includes('"code":-32602'), "pBadArg: " + pBadArg);

  // prompts/get for unknown prompt -> -32602.
  const pUnknown = (await server.handle(
    '{"jsonrpc":"2.0","method":"prompts/get","params":{"name":"nope","arguments":{}},"id":18}',
  ))!;
  assert(pUnknown.includes('"code":-32602'), "pUnknown: " + pUnknown);

  console.log("ok-core");
}
`;
    const out = runCompiled("mcp_core", src);
    same(out.trim(), "ok-core", "mcp_core output");
  },
  { timeout: 120_000 },
);

test(
  "std:mcp subscriptions and change notifications over stdio",
  () => {
    const src = `
import {
  McpServer,
  ToolError,
  type ResourceContent,
} from "std:mcp";
import { RpcError } from "std:jsonrpc";

type TouchArgs = { uri: string };
type EmptyArgs = {};

async function main(): Promise<void> {
  let server = new McpServer("stdio-sub", "1.0.0");
  server.resource(
    "file:///notes.txt",
    { name: "notes", mimeType: "text/plain" },
    async (_uri: string): Promise<ResourceContent | RpcError> => ({ text: "v1" }),
  );
  const n1 = server.notifier();
  server.tool("touch", "Emits resource updated", async (args: TouchArgs): Promise<string | ToolError> => {
    n1.notifyResourceUpdated(args.uri);
    return "touched";
  });
  const n2 = server.notifier();
  server.tool("list_changed", "Emits list changed", async (_args: EmptyArgs): Promise<string | ToolError> => {
    n2.notifyResourceListChanged();
    n2.notifyPromptListChanged();
    return "notified";
  });
  await server.serveStdio();
}
`;
    const stdinLines = [
      '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-11-25"},"id":1}',
      '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"touch","arguments":{"uri":"file:///notes.txt"}},"id":2}',
      '{"jsonrpc":"2.0","method":"resources/subscribe","params":{"uri":"file:///notes.txt"},"id":3}',
      '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"touch","arguments":{"uri":"file:///notes.txt"}},"id":4}',
      '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"touch","arguments":{"uri":"file:///other.txt"}},"id":5}',
      '{"jsonrpc":"2.0","method":"resources/unsubscribe","params":{"uri":"file:///notes.txt"},"id":6}',
      '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"touch","arguments":{"uri":"file:///notes.txt"}},"id":7}',
      '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"list_changed","arguments":{}},"id":8}',
    ].join("\n") + "\n";

    const out = runCompiled("mcp_stdio_sub", src, stdinLines);
    const lines = out.trimEnd().split("\n");
    // Expected: 8 RPC replies + 1 resources/updated (for id 4) + 1 resources/list_changed + 1 prompts/list_changed = 11 lines.
    assert(
      lines.length === 11,
      `expected 11 stdio lines, got ${lines.length}:\n${out}`,
    );
    let updatedCount: i64 = 0;
    let resListChangedCount: i64 = 0;
    let promptListChangedCount: i64 = 0;
    for (const line of lines) {
      if (line.includes('"method":"notifications/resources/updated"')) {
        assert(
          line.includes('"uri":"file:///notes.txt"'),
          "unexpected updated uri: " + line,
        );
        updatedCount++;
      }
      if (line.includes('"method":"notifications/resources/list_changed"'))
        resListChangedCount++;
      if (line.includes('"method":"notifications/prompts/list_changed"'))
        promptListChangedCount++;
    }
    same(String(updatedCount), "1", "only subscribed uri triggers updated");
    same(String(resListChangedCount), "1", "resources/list_changed count");
    same(String(promptListChangedCount), "1", "prompts/list_changed count");
  },
  { timeout: 120_000 },
);

test(
  "std:mcp subscriptions and change notifications over Streamable HTTP SSE",
  () => {
    const src = `
import {
  McpServer,
  type PromptResult,
  type ResourceContent,
} from "std:mcp";
import { RpcError } from "std:jsonrpc";

type Empty = {};

async function postJson(
  url: string,
  body: string,
  sessionId: string,
): Promise<{ status: i64; body: string; sessionId: string }> throws IoError | AbortError {
  let headers = new Headers();
  headers.set("content-type", "application/json");
  headers.set("mcp-protocol-version", "2025-11-25");
  if (sessionId.length > 0) headers.set("mcp-session-id", sessionId);
  const res = await fetch(url, { method: "POST", headers: headers, body: body });
  const sid = res.headers.get("mcp-session-id") ?? "";
  const text = await res.text();
  return { status: res.status, body: text, sessionId: sid };
}

async function readSse(url: string, sessionId: string): Promise<string> throws IoError | AbortError {
  let headers = new Headers();
  headers.set("accept", "text/event-stream");
  headers.set("mcp-session-id", sessionId);
  const res = await fetch(url, { method: "GET", headers: headers });
  assert(res.status === 200, "SSE status: " + String(res.status));
  const ct = res.headers.get("content-type") ?? "";
  assert(ct.includes("text/event-stream"), "SSE content-type: " + ct);
  return await res.text();
}

async function deleteSession(url: string, sessionId: string): Promise<void> throws IoError | AbortError {
  let headers = new Headers();
  headers.set("mcp-session-id", sessionId);
  const res = await fetch(url, { method: "DELETE", headers: headers });
  assert(res.status === 204, "DELETE status: " + String(res.status));
}

async function main(): Promise<void> throws IoError | AbortError {
  let server = new McpServer("http-mcp", "1.0.0");
  server.resource(
    "file:///a.txt",
    { name: "a", mimeType: "text/plain" },
    async (_uri: string): Promise<ResourceContent | RpcError> => ({ text: "A" }),
  );
  server.resource(
    "file:///b.txt",
    { name: "b", mimeType: "text/plain" },
    async (_uri: string): Promise<ResourceContent | RpcError> => ({ text: "B" }),
  );
  server.prompt(
    "hello",
    { description: "Say hello" },
    async (_args: Empty): Promise<PromptResult | RpcError> => ({
      messages: [{ role: "user", content: { type: "text", text: "hi" } }],
    }),
  );

  let app = new Router();
  app.all("/mcp", server.handler());
  const httpServer = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const url = "http://127.0.0.1:" + String(httpServer.port) + "/mcp";

  // GET without Accept: text/event-stream still returns 405 Allow: POST.
  const noSse = await fetch(url.clone());
  assert(noSse.status === 405, "GET without SSE accept should be 405");
  assert(noSse.headers.get("allow") === "POST", "Allow header should be POST");

  // Initialize two independent HTTP sessions and verify random UUID session IDs.
  const initA = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-11-25"},"id":1}',
    "",
  );
  const initB = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-11-25"},"id":1}',
    "",
  );
  assert(initA.status === 200 && initA.sessionId.length === 36, "session A uuid: " + initA.sessionId);
  assert(initB.status === 200 && initB.sessionId.length === 36, "session B uuid: " + initB.sessionId);
  assert(!initA.sessionId.startsWith("mcp-"), "session A must not be sequential");
  assert(initA.sessionId !== initB.sessionId, "sessions must be distinct");

  // Unknown Mcp-Session-Id is rejected with HTTP 404 on POST, GET, and DELETE.
  const badPost = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"resources/subscribe","params":{"uri":"file:///a.txt"},"id":99}',
    "00000000-0000-4000-8000-000000000000",
  );
  assert(badPost.status === 404, "unknown session POST should be 404, got " + String(badPost.status));
  let badGetHeaders = new Headers();
  badGetHeaders.set("accept", "text/event-stream");
  badGetHeaders.set("mcp-session-id", "00000000-0000-4000-8000-000000000000");
  const badGet = await fetch(url.clone(), { method: "GET", headers: badGetHeaders });
  assert(badGet.status === 404, "unknown session GET should be 404, got " + String(badGet.status));
  let badDelHeaders = new Headers();
  badDelHeaders.set("mcp-session-id", "00000000-0000-4000-8000-000000000000");
  const badDel = await fetch(url.clone(), { method: "DELETE", headers: badDelHeaders });
  assert(badDel.status === 404, "unknown session DELETE should be 404, got " + String(badDel.status));

  // Subscription cap enforcement: 256 unique URIs succeed, the 257th fails cleanly.
  const initCap = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-11-25"},"id":1}',
    "",
  );
  assert(initCap.status === 200, "initCap");
  for (let i: i64 = 0; i < 256; i++) {
    const r = await postJson(
      url.clone(),
      '{"jsonrpc":"2.0","method":"resources/subscribe","params":{"uri":"file:///cap/' + String(i) + '"},"id":' + String(i + 10) + '}',
      initCap.sessionId.clone(),
    );
    assert(r.status === 200 && r.body.includes('"result":{}'), "cap sub " + String(i) + ": " + r.body);
  }
  const overCap = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"resources/subscribe","params":{"uri":"file:///cap/overflow"},"id":999}',
    initCap.sessionId.clone(),
  );
  assert(overCap.status === 200 && overCap.body.includes('"code":-32603'), "overCap: " + overCap.body);
  await deleteSession(url.clone(), initCap.sessionId.clone());

  // Session A subscribes to a.txt; Session B subscribes to b.txt.
  const subA = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"resources/subscribe","params":{"uri":"file:///a.txt"},"id":2}',
    initA.sessionId.clone(),
  );
  assert(subA.status === 200 && subA.body.includes('"result":{}'), "subA: " + subA.body);
  const subB = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"resources/subscribe","params":{"uri":"file:///b.txt"},"id":2}',
    initB.sessionId.clone(),
  );
  assert(subB.status === 200 && subB.body.includes('"result":{}'), "subB: " + subB.body);

  // Open SSE streams for both sessions concurrently.
  const sseA = spawn(readSse(url.clone(), initA.sessionId.clone()));
  const sseB = spawn(readSse(url.clone(), initB.sessionId.clone()));
  await sleep(20);

  // Notify updates and list changes.
  server.notifyResourceUpdated("file:///a.txt");
  server.notifyResourceListChanged();
  server.notifyPromptListChanged();

  // Unsubscribe A from a.txt, then notify a.txt again and b.txt once.
  const unsubA = await postJson(
    url.clone(),
    '{"jsonrpc":"2.0","method":"resources/unsubscribe","params":{"uri":"file:///a.txt"},"id":3}',
    initA.sessionId.clone(),
  );
  assert(unsubA.status === 200, "unsubA");
  server.notifyResourceUpdated("file:///a.txt");
  server.notifyResourceUpdated("file:///b.txt");

  // End both sessions cleanly so SSE streams terminate.
  await deleteSession(url.clone(), initA.sessionId.clone());
  await deleteSession(url.clone(), initB.sessionId.clone());

  const streamA = await sseA;
  const streamB = await sseB;

  assert(
    streamA.includes('"method":"notifications/resources/updated","params":{"uri":"file:///a.txt"}'),
    "A missing a.txt update: " + streamA,
  );
  assert(
    !streamA.includes('"uri":"file:///b.txt"'),
    "A should not get b.txt update: " + streamA,
  );
  // A should have received a.txt update only ONCE (before unsubscribe).
  const firstA = streamA.indexOf('"uri":"file:///a.txt"');
  const secondA = streamA.slice(firstA + 1).indexOf('"uri":"file:///a.txt"');
  assert(secondA < 0, "A received a.txt update after unsubscribe: " + streamA);
  assert(
    streamA.includes('"method":"notifications/resources/list_changed"'),
    "A missing resources/list_changed: " + streamA,
  );
  assert(
    streamA.includes('"method":"notifications/prompts/list_changed"'),
    "A missing prompts/list_changed: " + streamA,
  );

  assert(
    !streamB.includes('"uri":"file:///a.txt"'),
    "B should not get a.txt update: " + streamB,
  );
  assert(
    streamB.includes('"method":"notifications/resources/updated","params":{"uri":"file:///b.txt"}'),
    "B missing b.txt update: " + streamB,
  );
  assert(
    streamB.includes('"method":"notifications/resources/list_changed"'),
    "B missing resources/list_changed: " + streamB,
  );
  assert(
    streamB.includes('"method":"notifications/prompts/list_changed"'),
    "B missing prompts/list_changed: " + streamB,
  );

  server.close();
  httpServer.stop();
  console.log("ok-http");
}
`;
    const out = runCompiled("mcp_http_sse", src);
    same(out.trim(), "ok-http", "mcp_http_sse output");
  },
  { timeout: 120_000 },
);
