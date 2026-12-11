// Model Context Protocol servers: tools whose input and output JSON Schemas are written while
// compiling from the types their handlers take and give, whose arguments are read as those types,
// served over standard input and output or Streamable HTTP. The protocol's JSON-RPC is std:jsonrpc's.
import { RpcServer, RpcError } from "std:jsonrpc";

// The protocol versions served, newest first: a client asking for one of them gets it, and any
// other client the newest, as the protocol's version negotiation says.
const __MCP_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

// What a tool's handler returns when it couldn't do what it was asked: the client gets the message
// as a tool error, which the model reads and can correct its call from.
export class ToolError {
  name: string = "ToolError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

// A tool as the server holds it: the arguments' JSON text in, the `tools/call` result's out.
type __mcpRun = (args: string) => Promise<string>;
// The tools by name, and each as `tools/list` lists it, shared by the server's methods.
type __mcpTable = {
  names: RwLock<string[]>;
  listed: RwLock<string[]>;
  runs: RwLock<__mcpRun[]>;
};
type __mcpInitialize = { protocolVersion?: string };
type __mcpCall = { name: string; arguments?: Json };

export class McpServer {
  #rpc: RpcServer;
  #table: shared<__mcpTable>;

  // A server telling clients its name and version as it is initialized.
  constructor(name: string, version: string) {
    // Named first: an empty array literal for a field of callables is typed 'never[]'.
    const runs: __mcpRun[] = [];
    const table = shared<__mcpTable>({
      names: new RwLock<string[]>([]),
      listed: new RwLock<string[]>([]),
      runs: new RwLock<__mcpRun[]>(runs),
    });
    const info =
      '{"name":' +
      JSON.stringify(name) +
      ',"version":' +
      JSON.stringify(version) +
      "}";
    let rpc = new RpcServer();
    rpc.method(
      "initialize",
      async (p: __mcpInitialize): Promise<Json | RpcError> => {
        const asked = p.protocolVersion ?? "";
        const chosen = __MCP_VERSIONS.includes(asked) ? asked : "2025-11-25";
        return __mcpJson(
          '{"protocolVersion":' +
            JSON.stringify(chosen) +
            ',"capabilities":{"tools":{"listChanged":false}},"serverInfo":' +
            info +
            "}",
        );
      },
    );
    rpc.method("ping", async (_p: Json): Promise<Json | RpcError> =>
      __mcpJson("{}"),
    );
    const listing = table.clone();
    rpc.method("tools/list", async (_p: Json): Promise<Json | RpcError> =>
      __mcpJson('{"tools":[' + listing.listed.read((l) => l.join(",")) + "]}"),
    );
    const calling = table.clone();
    rpc.method("tools/call", async (p: __mcpCall): Promise<Json | RpcError> => {
      const at = calling.names.read((n) => n.indexOf(p.name));
      if (at < 0) return new RpcError(-32602, "Unknown tool: " + p.name);
      const run = calling.runs.read((r) => r[at as usize].clone());
      const given = JSON.stringify(p.arguments);
      return __mcpJson(await run(given === "null" ? "{}" : given));
    });
    this.#table = table;
    this.#rpc = rpc;
  }

  // Adds a tool. Its inputSchema is the JSON Schema of A, an object type, and the arguments a call
  // gives are read as A, a call whose arguments don't fit answered with a tool error saying why.
  // A string result is the tool's text; an object result is its structured content, described by
  // its outputSchema, and also its text as JSON.
  tool<A, R>(
    this: Mut<this>,
    name: string,
    description: string,
    handler: (args: A) => Promise<R | ToolError>,
  ) {
    const input = __mcpSchema<A>();
    const output = __mcpSchema<R>();
    assert(
      __mcpRootType(input) === "object",
      "an MCP tool's arguments are an object type, as its inputSchema describes an object",
    );
    const result = __mcpRootType(output);
    assert(
      result === "object" || result === "string",
      "an MCP tool's result is an object type, which its outputSchema describes, or a string, which is its text",
    );
    const structured = result === "object";
    assert(
      !this.#table.names.read((n) => n.includes(name)),
      "an MCP server's tools each have a name of their own",
    );
    const listed =
      '{"name":' +
      JSON.stringify(name) +
      ',"description":' +
      JSON.stringify(description) +
      ',"inputSchema":' +
      input +
      (structured ? ',"outputSchema":' + output : "") +
      "}";
    const run: __mcpRun = async (args: string): Promise<string> => {
      let given: A;
      try {
        given = JSON.parse<A>(args);
      } catch (e) {
        return __mcpToolError(
          "the arguments don't fit the tool's inputSchema: " + e.message,
        );
      }
      const answer = await handler(given);
      if (answer instanceof ToolError) return __mcpToolError(answer.message);
      const text = JSON.stringify(answer);
      if (structured)
        return (
          '{"content":[{"type":"text","text":' +
          JSON.stringify(text) +
          '}],"structuredContent":' +
          text +
          ',"isError":false}'
        );
      return (
        '{"content":[{"type":"text","text":' + text + '}],"isError":false}'
      );
    };
    this.#table.names.update((n) => {
      n.push(name);
    });
    this.#table.listed.update((l) => {
      l.push(listed);
    });
    this.#table.runs.update((r) => {
      r.push(run);
    });
  }

  // The answer to one JSON-RPC message as JSON text, or null for a notification.
  async handle(text: string): Promise<string | null> {
    return await this.#rpc.handle(text);
  }

  // Serves a client that started this program, reading its messages from standard input, one per
  // line, and answering on standard output until input ends. Nothing else may print to standard
  // output while it serves: write logs to standard error.
  async serveStdio(): Promise<void> {
    await this.#rpc.serveStdio();
  }

  // A Streamable HTTP endpoint, for serve or a Router's routes at one path: each POSTed message
  // answered as JSON, 202 for notifications. A request from a browser page is served only when
  // its Origin is local or one of `origins`, as the transport requires against DNS rebinding.
  handler(origins: string[] = []): (req: Request) => Promise<Response> {
    const rpc = this.#rpc.clone();
    return async (req: Request): Promise<Response> => {
      const origin = req.headers.get("origin");
      if (origin !== null && !__mcpOriginAllowed(origin, origins))
        return new Response(
          "this server doesn't take requests from that origin\n",
          { status: 403 },
        );
      if (req.method !== "POST") {
        let allow = new Headers();
        allow.set("allow", "POST");
        return new Response(
          "this MCP endpoint takes POST and opens no event stream\n",
          { status: 405, headers: allow },
        );
      }
      const version = req.headers.get("mcp-protocol-version");
      if (version !== null && !__MCP_VERSIONS.includes(version))
        return new Response(
          "unsupported MCP-Protocol-Version: " + version + "\n",
          { status: 400 },
        );
      const body = await req.text();
      const answer = await rpc.handle(body);
      if (answer === null) return new Response(null, { status: 202 });
      let headers = new Headers();
      headers.set("content-type", "application/json");
      return new Response(answer, { headers: headers });
    };
  }
}

// Codegen writes the JSON Schema of T in place of this call.
function __mcpSchema<T>(): string {
  return "{}";
}

// The type a schema's root says it describes, or "" when it says none.
function __mcpRootType(schema: string): string {
  let parsed: Json;
  try {
    parsed = JSON.parse(schema);
  } catch (e) {
    return "";
  }
  if (!(parsed instanceof Map)) return "";
  const t = parsed.get("type");
  return typeof t === "string" ? t.clone() : "";
}

// A result written as JSON text, as the JSON-RPC server's methods give it.
function __mcpJson(text: string): Json | RpcError {
  try {
    return JSON.parse(text);
  } catch (e) {
    return new RpcError(-32603, "Internal error", JSON.stringify(e.message));
  }
}

function __mcpToolError(message: string): string {
  return (
    '{"content":[{"type":"text","text":' +
    JSON.stringify(message) +
    '}],"isError":true}'
  );
}

function __mcpOriginAllowed(origin: string, origins: Ref<string[]>): boolean {
  if (origins.includes(origin)) return true;
  for (const local of [
    "http://localhost",
    "https://localhost",
    "http://127.0.0.1",
    "https://127.0.0.1",
    "http://[::1]",
    "https://[::1]",
  ]) {
    if (origin === local || origin.startsWith(local + ":")) return true;
  }
  return false;
}
