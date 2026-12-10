// case: mcp_tools
// expect: {"jsonrpc":"2.0","result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":"calc","version":"1.0.0"}},"id":1}
// expect: null
// expect: {"jsonrpc":"2.0","result":{},"id":2}
// expect: {"jsonrpc":"2.0","result":{"tools":[{"name":"add","description":"Adds two integers","inputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"a":{"type":"integer"},"b":{"type":"integer"}},"required":["a","b"]},"outputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","$ref":"#/$defs/Total","$defs":{"Total":{"type":"object","properties":{"sum":{"type":"integer"}},"required":["sum"]}}}},{"name":"greet","description":"Greets someone","inputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"name":{"type":"string"}},"required":["name"]}}]},"id":3}
// expect: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\"sum\":5}"}],"structuredContent":{"sum":5},"isError":false},"id":4}
// expect: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"the arguments don't fit the tool's inputSchema: expected i64 at $.a"}],"isError":true},"id":5}
// expect: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"hello Ada"}],"isError":false},"id":6}
// expect: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"no name given"}],"isError":true},"id":7}
// expect: {"jsonrpc":"2.0","error":{"code":-32602,"message":"Unknown tool: nope"},"id":8}
// A server lists its tools with JSON Schemas written from the types their handlers take and give,
// a class's root saying it is an object, and answers calls with structured content, text, and
// tool errors for arguments that don't fit and for what a handler refuses.
import { McpServer, ToolError } from "std:mcp";
type Add = { a: i64; b: i64 };
type Name = { name: string };
@derive(Json)
class Total {
  sum: i64;
  constructor(sum: i64) {
    this.sum = sum;
  }
}
async function main(): Promise<void> {
  let server = new McpServer("calc", "1.0.0");
  server.tool("add", "Adds two integers", async (args: Add): Promise<Total | ToolError> => new Total(args.a + args.b));
  server.tool("greet", "Greets someone", async (args: Name): Promise<string | ToolError> => {
    if (args.name.length === 0) return new ToolError("no name given");
    return "hello " + args.name;
  });
  const messages = [
    '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}},"id":1}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    '{"jsonrpc":"2.0","method":"ping","id":2}',
    '{"jsonrpc":"2.0","method":"tools/list","id":3}',
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"add","arguments":{"a":2,"b":3}},"id":4}',
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"add","arguments":{"a":"x"}},"id":5}',
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"greet","arguments":{"name":"Ada"}},"id":6}',
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"greet","arguments":{"name":""}},"id":7}',
    '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"nope"},"id":8}',
  ];
  for (const m of messages) console.log(await server.handle(m.clone()));
}
// case: mcp_result_type
// panic: an MCP tool's result is an object type
// A tool whose result is neither an object nor a string is refused as it is added, since MCP's
// outputSchema describes an object.
import { McpServer, ToolError } from "std:mcp";
type Add = { a: i64; b: i64 };
async function main(): Promise<void> {
  let server = new McpServer("calc", "1.0.0");
  server.tool("add", "Adds two integers", async (args: Add): Promise<i64 | ToolError> => args.a + args.b);
  console.log(await server.handle('{"jsonrpc":"2.0","method":"tools/list","id":1}'));
}
// case: mcp_stdio
// stdin: "{\"jsonrpc\":\"2.0\",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2099-01-01\"},\"id\":1}\n{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n{\"jsonrpc\":\"2.0\",\"method\":\"tools/call\",\"params\":{\"name\":\"add\",\"arguments\":{\"a\":4,\"b\":5}},\"id\":2}\n"
// expect: {"jsonrpc":"2.0","result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":"calc","version":"1.0.0"}},"id":1}
// expect: {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\"sum\":9}"}],"structuredContent":{"sum":9},"isError":false},"id":2}
// A server started by its client reads a message per line of standard input and answers on standard
// output, offering its newest protocol version to a client asking for one it doesn't know.
import { McpServer, ToolError } from "std:mcp";
type Add = { a: i64; b: i64 };
type Sum = { sum: i64 };
async function main(): Promise<void> {
  let server = new McpServer("calc", "1.0.0");
  server.tool("add", "Adds two integers", async (args: Add): Promise<Sum | ToolError> => ({ sum: args.a + args.b }));
  await server.serveStdio();
}
// case: mcp_http
// expect: 200 {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\"sum\":3}"}],"structuredContent":{"sum":3},"isError":false},"id":1}
// expect: 202
// expect: 403 this server doesn't take requests from that origin
// expect: 200 {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\"sum\":3}"}],"structuredContent":{"sum":3},"isError":false},"id":1}
// expect: 200 {"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"{\"sum\":3}"}],"structuredContent":{"sum":3},"isError":false},"id":1}
// expect: 400 unsupported MCP-Protocol-Version: 1999-01-01
// expect: 405 POST
// Streamable HTTP: each POSTed message answered as JSON, 202 for a notification, a foreign Origin
// refused unless listed, an unknown protocol version refused, and no event stream on GET.
import { McpServer, ToolError } from "std:mcp";
type Add = { a: i64; b: i64 };
type Sum = { sum: i64 };
async function post(url: string, body: string, origin: string, version: string): Promise<void> throws IoError | AbortError {
  let headers = new Headers();
  headers.set("content-type", "application/json");
  if (origin.length > 0) headers.set("origin", origin);
  if (version.length > 0) headers.set("mcp-protocol-version", version);
  const res = await fetch(url, { method: "POST", headers: headers, body: body });
  const body = await res.text();
  console.log(body.length > 0 ? String(res.status) + " " + body.trimEnd() : String(res.status));
}
async function main(): Promise<void> throws IoError | AbortError {
  let server = new McpServer("calc", "1.0.0");
  server.tool("add", "Adds two integers", async (args: Add): Promise<Sum | ToolError> => ({ sum: args.a + args.b }));
  let app = new Router();
  app.all("/mcp", server.handler(["https://app.example"]));
  const s = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const url = "http://127.0.0.1:" + String(s.port) + "/mcp";
  const call = '{"jsonrpc":"2.0","method":"tools/call","params":{"name":"add","arguments":{"a":1,"b":2}},"id":1}';
  await post(url, call, "", "2025-11-25");
  await post(url, '{"jsonrpc":"2.0","method":"notifications/initialized"}', "", "");
  await post(url, call, "https://evil.example", "");
  await post(url, call, "https://app.example", "");
  await post(url, call, "http://localhost:3000", "");
  await post(url, call, "", "1999-01-01");
  const got = await fetch(url);
  console.log(got.status, got.headers.get("allow"));
  s.stop();
}
