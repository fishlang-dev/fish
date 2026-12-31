// Model Context Protocol servers: tools whose input and output JSON Schemas are written while
// compiling from the types their handlers take and give, resources by URI or typed URI template,
// and prompts with typed arguments, served over standard input and output or Streamable HTTP with
// subscriptions and change notifications. The protocol's JSON-RPC is std:jsonrpc's.
import { randomUUID } from "std:crypto";
import { RpcServer, RpcError } from "std:jsonrpc";

// The protocol versions served, newest first: a client asking for one of them gets it, and any
// other client the newest, as the protocol's version negotiation says.
const __MCP_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const __MCP_MAX_SESSIONS: usize = 1024;
const __MCP_MAX_SUBSCRIPTIONS: usize = 256;

// What a tool's handler returns when it couldn't do what it was asked: the client gets the message
// as a tool error, which the model reads and can correct its call from.
export class ToolError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ToolError";
  }
}

// Metadata for a resource or resource template listed to clients.
export type ResourceInfo = {
  name: string;
  description?: string;
  mimeType?: string;
};

// One content item returned by a resource or resource template handler.
// When uri or mimeType is omitted, the requested URI and registered mimeType are used.
export type ResourceContent = {
  uri?: string;
  mimeType?: string;
  text?: string;
  blob?: string;
};

// Metadata for a prompt listed to clients.
export type PromptInfo = {
  description?: string;
  argumentDescriptions?: Record<string, string>;
};

// Content block inside a prompt message.
export type PromptMessageContent = {
  type: string;
  text?: string;
  data?: string;
  mimeType?: string;
};

// One role/content turn in a prompt response.
export type PromptMessage = {
  role: string;
  content: PromptMessageContent;
};

// The result returned by a prompt handler for prompts/get.
export type PromptResult = {
  description?: string;
  messages: PromptMessage[];
};

// A tool as the server holds it: the arguments' JSON text in, the `tools/call` result's out.
type __mcpRun = (args: string) => Promise<string>;
type __mcpResourceRun = (uri: string) => Promise<string | RpcError>;
type __mcpTemplateRun = (
  paramsJson: string,
  uri: string,
) => Promise<string | RpcError>;
type __mcpPromptRun = (argsJson: string) => Promise<string | RpcError>;

type __mcpTemplateSpec = {
  uriTemplate: string;
  literals: string[];
  params: string[];
  expandSlash: boolean[];
  types: string[];
};

type __mcpPromptSpec = {
  name: string;
  paramNames: string[];
  paramTypes: string[];
};

type __mcpToolStore = {
  names: string[];
  listed: string[];
  runs: __mcpRun[];
};

type __mcpResourceStore = {
  uris: string[];
  listed: string[];
  runs: __mcpResourceRun[];
};

type __mcpTemplateStore = {
  uris: string[];
  listed: string[];
  specs: __mcpTemplateSpec[];
  runs: __mcpTemplateRun[];
};

type __mcpPromptStore = {
  names: string[];
  listed: string[];
  specs: __mcpPromptSpec[];
  runs: __mcpPromptRun[];
};

type __mcpTemplateLookup = {
  run: __mcpTemplateRun | null;
  params: string;
  err: RpcError | null;
};

type __mcpPromptLookup = {
  run: __mcpPromptRun | null;
  coerced: string;
  err: RpcError | null;
};

type __mcpSession = {
  id: string;
  out: Channel<string>;
  subscriptions: string[];
};

type __mcpSchemaProps = {
  names: string[];
  types: string[];
  required: string[];
};

type __mcpParsedTemplate = {
  literals: string[];
  params: string[];
  expandSlash: boolean[];
};

type __mcpSessions = {
  list: Lock<__mcpSession[]>;
};

// Cycle-free handle for announcing resource and prompt changes from handlers or background tasks.
export class McpNotifier {
  #sessions: shared<__mcpSessions>;

  constructor(sessions: shared<__mcpSessions>) {
    this.#sessions = sessions;
  }

  // Announces that a resource at `uri` changed, only to clients subscribed to that URI.
  notifyResourceUpdated(uri: string) {
    __mcpEmitResourceUpdated(this.#sessions, uri);
  }

  // Announces that the server's resource list changed to all connected clients.
  notifyResourceListChanged() {
    __mcpEmitResourceListChanged(this.#sessions);
  }

  // Announces that the server's prompt list changed to all connected clients.
  notifyPromptListChanged() {
    __mcpEmitPromptListChanged(this.#sessions);
  }

  clone(): McpNotifier {
    return new McpNotifier(this.#sessions.clone());
  }
}

// Shared server registry for tools, resources, resource templates, prompts, and client sessions.
type __mcpTable = {
  tools: RwLock<__mcpToolStore>;
  resources: RwLock<__mcpResourceStore>;
  templates: RwLock<__mcpTemplateStore>;
  prompts: RwLock<__mcpPromptStore>;
  sessions: shared<__mcpSessions>;
};

type __mcpInitialize = { protocolVersion?: string };
type __mcpCall = { name: string; arguments?: Json };
type __mcpRead = { uri: string };
type __mcpSubscribe = { uri: string };
type __mcpPromptGet = { name: string; arguments?: Json };

export class McpServer {
  #rpc: RpcServer;
  #table: shared<__mcpTable>;

  // A server telling clients its name and version as it is initialized.
  constructor(name: string, version: string) {
    // Named first: an empty array literal for a field of callables is typed 'never[]'.
    const toolRuns: __mcpRun[] = [];
    const resourceRuns: __mcpResourceRun[] = [];
    const templateSpecs: __mcpTemplateSpec[] = [];
    const templateRuns: __mcpTemplateRun[] = [];
    const promptSpecs: __mcpPromptSpec[] = [];
    const promptRuns: __mcpPromptRun[] = [];
    const sessions: __mcpSession[] = [];
    const table = shared<__mcpTable>({
      tools: new RwLock<__mcpToolStore>({
        names: [],
        listed: [],
        runs: toolRuns,
      }),
      resources: new RwLock<__mcpResourceStore>({
        uris: [],
        listed: [],
        runs: resourceRuns,
      }),
      templates: new RwLock<__mcpTemplateStore>({
        uris: [],
        listed: [],
        specs: templateSpecs,
        runs: templateRuns,
      }),
      prompts: new RwLock<__mcpPromptStore>({
        names: [],
        listed: [],
        specs: promptSpecs,
        runs: promptRuns,
      }),
      sessions: shared<__mcpSessions>({
        list: new Lock<__mcpSession[]>(sessions),
      }),
    });
    const info =
      '{"name":' +
      JSON.stringify(name) +
      ',"version":' +
      JSON.stringify(version) +
      "}";
    let rpc = new RpcServer();
    const initTable = table.clone();
    rpc.method(
      "initialize",
      async (p: __mcpInitialize): Promise<Json | RpcError> => {
        const asked = p.protocolVersion ?? "";
        const chosen = __MCP_VERSIONS.includes(asked) ? asked : "2025-11-25";
        const hasResources =
          initTable.resources.read((r) => r.uris.length) > 0 ||
          initTable.templates.read((t) => t.uris.length) > 0;
        const hasPrompts = initTable.prompts.read((pr) => pr.names.length) > 0;
        let caps = '{"tools":{"listChanged":false}';
        if (hasResources)
          caps = caps + ',"resources":{"subscribe":true,"listChanged":true}';
        if (hasPrompts) caps = caps + ',"prompts":{"listChanged":true}';
        caps = caps + "}";
        return __mcpJson(
          '{"protocolVersion":' +
            JSON.stringify(chosen) +
            ',"capabilities":' +
            caps +
            ',"serverInfo":' +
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
      __mcpJson(
        '{"tools":[' + listing.tools.read((t) => t.listed.join(",")) + "]}",
      ),
    );
    const calling = table.clone();
    rpc.method("tools/call", async (p: __mcpCall): Promise<Json | RpcError> => {
      const run = calling.tools.read((t): __mcpRun | null => {
        const at = t.names.indexOf(p.name);
        return at >= 0 ? t.runs[at as usize].clone() : null;
      });
      if (run === null) return new RpcError(-32602, "Unknown tool: " + p.name);
      const given = JSON.stringify(p.arguments);
      return __mcpJson(await run(given === "null" ? "{}" : given));
    });
    const resList = table.clone();
    rpc.method("resources/list", async (_p: Json): Promise<Json | RpcError> =>
      __mcpJson(
        '{"resources":[' +
          resList.resources.read((r) => r.listed.join(",")) +
          "]}",
      ),
    );
    const tplList = table.clone();
    rpc.method(
      "resources/templates/list",
      async (_p: Json): Promise<Json | RpcError> =>
        __mcpJson(
          '{"resourceTemplates":[' +
            tplList.templates.read((t) => t.listed.join(",")) +
            "]}",
        ),
    );
    const resRead = table.clone();
    rpc.method(
      "resources/read",
      async (p: __mcpRead): Promise<Json | RpcError> => {
        if (p.uri.length === 0)
          return new RpcError(
            -32602,
            "Invalid params",
            '"uri must not be empty"',
          );
        const staticRun = resRead.resources.read(
          (r): __mcpResourceRun | null => {
            const at = r.uris.indexOf(p.uri);
            return at >= 0 ? r.runs[at as usize].clone() : null;
          },
        );
        if (staticRun !== null) {
          const out = await staticRun(p.uri);
          if (out instanceof RpcError) return out;
          return __mcpJson(out);
        }
        const found = resRead.templates.read((t): __mcpTemplateLookup => {
          for (let i: usize = 0; i < t.specs.length; i++) {
            const matched = __mcpMatchTemplate(t.specs[i], p.uri);
            if (matched === null) continue;
            if (matched instanceof RpcError)
              return { run: null, params: "", err: matched };
            return { run: t.runs[i].clone(), params: matched, err: null };
          }
          return { run: null, params: "", err: null };
        });
        if (found.err !== null) return found.err;
        if (found.run !== null) {
          const out = await found.run(found.params, p.uri);
          if (out instanceof RpcError) return out;
          return __mcpJson(out);
        }
        return new RpcError(-32002, "Resource not found: " + p.uri);
      },
    );
    const subTable = table.clone();
    rpc.method(
      "resources/subscribe",
      async (p: __mcpSubscribe): Promise<Json | RpcError> => {
        if (p.uri.length === 0)
          return new RpcError(
            -32602,
            "Invalid params",
            '"uri must not be empty"',
          );
        if (!__mcpSetSubscription(subTable.sessions, "default", p.uri, true))
          return new RpcError(-32603, "Subscription limit exceeded");
        return __mcpJson("{}");
      },
    );
    const unsubTable = table.clone();
    rpc.method(
      "resources/unsubscribe",
      async (p: __mcpSubscribe): Promise<Json | RpcError> => {
        if (p.uri.length === 0)
          return new RpcError(
            -32602,
            "Invalid params",
            '"uri must not be empty"',
          );
        __mcpSetSubscription(unsubTable.sessions, "default", p.uri, false);
        return __mcpJson("{}");
      },
    );
    const promptList = table.clone();
    rpc.method("prompts/list", async (_p: Json): Promise<Json | RpcError> =>
      __mcpJson(
        '{"prompts":[' +
          promptList.prompts.read((pr) => pr.listed.join(",")) +
          "]}",
      ),
    );
    const promptGet = table.clone();
    rpc.method(
      "prompts/get",
      async (p: __mcpPromptGet): Promise<Json | RpcError> => {
        const found = promptGet.prompts.read((pr): __mcpPromptLookup => {
          const at = pr.names.indexOf(p.name);
          if (at < 0)
            return {
              run: null,
              coerced: "",
              err: new RpcError(-32602, "Unknown prompt: " + p.name),
            };
          const coerced = __mcpCoerceArgs(
            p.arguments,
            pr.specs[at as usize].paramNames,
            pr.specs[at as usize].paramTypes,
          );
          if (coerced instanceof RpcError)
            return { run: null, coerced: "", err: coerced };
          return {
            run: pr.runs[at as usize].clone(),
            coerced: coerced,
            err: null,
          };
        });
        if (found.err !== null) return found.err;
        const out = await found.run!(found.coerced);
        if (out instanceof RpcError) return out;
        return __mcpJson(out);
      },
    );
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
    this.#table.tools.update((t) => {
      assert(
        !t.names.includes(name),
        "an MCP server's tools each have a name of their own",
      );
      t.names.push(name);
      t.listed.push(listed);
      t.runs.push(run);
    });
  }

  // Adds a static resource addressable by its exact URI.
  resource(
    this: Mut<this>,
    uri: string,
    info: ResourceInfo,
    handler: (uri: string) => Promise<ResourceContent | RpcError>,
  ) {
    assert(uri.length > 0, "an MCP resource's URI can't be empty");
    const defaultMime = info.mimeType ?? "";
    const listed = __mcpResourceInfoJson("uri", uri, info);
    const run: __mcpResourceRun = async (
      requestedUri: string,
    ): Promise<string | RpcError> => {
      const answer = await handler(requestedUri.clone());
      if (answer instanceof RpcError) return answer;
      return __mcpResourceJson(requestedUri, defaultMime.clone(), answer);
    };
    this.#table.resources.update((r) => {
      assert(
        !r.uris.includes(uri),
        "an MCP server's static resources each have a URI of their own",
      );
      r.uris.push(uri);
      r.listed.push(listed);
      r.runs.push(run);
    });
    this.notifyResourceListChanged();
  }

  // Adds a resource template with typed parameters extracted from `{param}` placeholders in the
  // URI template according to the JSON Schema of P, an object type.
  resourceTemplate<P>(
    this: Mut<this>,
    uriTemplate: string,
    info: ResourceInfo,
    handler: (params: P, uri: string) => Promise<ResourceContent | RpcError>,
  ) {
    const schema = __mcpSchema<P>();
    assert(
      __mcpRootType(schema) === "object",
      "an MCP resource template's parameters are an object type",
    );
    const parsed = __mcpParseTemplate(uriTemplate);
    const props = __mcpSchemaProperties(schema);
    let types: string[] = [];
    for (const param of parsed.params) {
      const at = props.names.indexOf(param);
      types.push(at >= 0 ? props.types[at as usize].clone() : "string");
    }
    const defaultMime = info.mimeType ?? "";
    const listed = __mcpResourceInfoJson("uriTemplate", uriTemplate, info);
    const run: __mcpTemplateRun = async (
      paramsJson: string,
      requestedUri: string,
    ): Promise<string | RpcError> => {
      let given: P;
      try {
        given = JSON.parse<P>(paramsJson);
      } catch (e) {
        return new RpcError(
          -32602,
          "Invalid resource template parameters: " + e.message,
        );
      }
      const answer = await handler(given, requestedUri.clone());
      if (answer instanceof RpcError) return answer;
      return __mcpResourceJson(requestedUri, defaultMime.clone(), answer);
    };
    const spec: __mcpTemplateSpec = {
      uriTemplate: uriTemplate.clone(),
      literals: parsed.literals,
      params: parsed.params,
      expandSlash: parsed.expandSlash,
      types: types,
    };
    this.#table.templates.update((t) => {
      assert(
        !t.uris.includes(uriTemplate),
        "an MCP server's resource templates each have a template of their own",
      );
      t.uris.push(uriTemplate);
      t.listed.push(listed);
      t.specs.push(spec);
      t.runs.push(run);
    });
    this.notifyResourceListChanged();
  }

  // Adds a prompt whose arguments are described by A, an object type, and validated before calling
  // handler.
  prompt<A>(
    this: Mut<this>,
    name: string,
    info: PromptInfo,
    handler: (args: A) => Promise<PromptResult | RpcError>,
  ) {
    const schema = __mcpSchema<A>();
    assert(
      __mcpRootType(schema) === "object",
      "an MCP prompt's arguments are an object type",
    );
    assert(name.length > 0, "an MCP prompt's name can't be empty");
    const props = __mcpSchemaProperties(schema);
    const listed = __mcpPromptInfoJson(name, info, props);
    const run: __mcpPromptRun = async (
      argsJson: string,
    ): Promise<string | RpcError> => {
      let given: A;
      try {
        given = JSON.parse<A>(argsJson);
      } catch (e) {
        return new RpcError(-32602, "Invalid prompt arguments: " + e.message);
      }
      const answer = await handler(given);
      if (answer instanceof RpcError) return answer;
      return __mcpPromptResultJson(answer);
    };
    const spec: __mcpPromptSpec = {
      name: name.clone(),
      paramNames: props.names,
      paramTypes: props.types,
    };
    this.#table.prompts.update((pr) => {
      assert(
        !pr.names.includes(name),
        "an MCP server's prompts each have a name of their own",
      );
      pr.names.push(name);
      pr.listed.push(listed);
      pr.specs.push(spec);
      pr.runs.push(run);
    });
    this.notifyPromptListChanged();
  }

  // Returns a cycle-free notifier handle for emitting change notifications from handlers or tasks.
  notifier(): McpNotifier {
    return new McpNotifier(this.#table.sessions.clone());
  }

  // Announces that a resource at `uri` changed, only to clients subscribed to that URI.
  notifyResourceUpdated(uri: string) {
    __mcpEmitResourceUpdated(this.#table.sessions, uri);
  }

  // Announces that the server's resource list changed to all connected clients.
  notifyResourceListChanged() {
    __mcpEmitResourceListChanged(this.#table.sessions);
  }

  // Announces that the server's prompt list changed to all connected clients.
  notifyPromptListChanged() {
    __mcpEmitPromptListChanged(this.#table.sessions);
  }

  // Closes all open client notification streams.
  close() {
    this.#table.sessions.list.update((sessions) => {
      for (const s of sessions) s.out.close();
      sessions.splice(0);
    });
  }

  // Another handle on the same server state, for triggering notifications from handlers or tasks.
  clone(): McpServer {
    let copy = new McpServer("", "");
    copy.#rpc = this.#rpc.clone();
    copy.#table = this.#table.clone();
    return copy;
  }

  // The answer to one JSON-RPC message as JSON text, or null for a notification.
  async handle(text: string): Promise<string | null> {
    return await this.__mcpHandle("default", text);
  }

  // Serves a client that started this program, reading its messages from standard input, one per
  // line, and answering on standard output until input ends. Nothing else may print to standard
  // output while it serves: write logs to standard error.
  async serveStdio(): Promise<void> {
    const out = __mcpEnsureSession(this.#table.sessions, "stdio");
    const writer = spawn(__mcpStdioWriter(out.clone()));
    while (true) {
      const line = await readLine();
      if (line === null) break;
      if (line.trim().length === 0) continue;
      const answer = await this.__mcpHandle("stdio", line);
      if (answer !== null) await out.send(answer);
    }
    __mcpCloseSession(this.#table.sessions, "stdio");
    await writer;
  }

  // A Streamable HTTP endpoint, for serve or a Router's routes at one path: each POSTed message
  // answered as JSON, 202 for notifications, GET with Accept: text/event-stream for server
  // notifications, and DELETE to end a session. A request from a browser page is served only when
  // its Origin is local or one of `origins`, as the transport requires against DNS rebinding.
  handler(origins: string[] = []): (req: Request) => Promise<Response> {
    const server = this.clone();
    return async (req: Request): Promise<Response> => {
      const origin = req.headers.get("origin");
      if (origin !== null && !__mcpOriginAllowed(origin, origins))
        return new Response(
          "this server doesn't take requests from that origin\n",
          { status: 403 },
        );
      const version = req.headers.get("mcp-protocol-version");
      if (version !== null && !__MCP_VERSIONS.includes(version))
        return new Response(
          "unsupported MCP-Protocol-Version: " + version + "\n",
          { status: 400 },
        );
      if (req.method === "GET") {
        const accept = req.headers.get("accept") ?? "";
        if (!accept.includes("text/event-stream")) {
          let allow = new Headers();
          allow.set("allow", "POST");
          return new Response(
            "this MCP endpoint takes POST and opens an event stream when Accept includes text/event-stream\n",
            { status: 405, headers: allow },
          );
        }
        const givenSid = req.headers.get("mcp-session-id") ?? "";
        if (givenSid.length > 0) {
          const existing = __mcpGetSession(server.#table.sessions, givenSid);
          if (existing === null)
            return new Response("unknown MCP-Session-Id\n", { status: 404 });
          let headers = new Headers();
          headers.set("mcp-session-id", givenSid.clone());
          return Response.sse(
            __mcpSseStream(server.#table.sessions.clone(), givenSid, existing),
            { headers: headers },
          );
        }
        const sid = randomUUID();
        const created = __mcpCreateSession(server.#table.sessions, sid.clone());
        if (created === null)
          return new Response("too many active MCP sessions\n", {
            status: 503,
          });
        let headers = new Headers();
        headers.set("mcp-session-id", sid.clone());
        return Response.sse(
          __mcpSseStream(server.#table.sessions.clone(), sid, created),
          { headers: headers },
        );
      }
      if (req.method === "DELETE") {
        const givenSid = req.headers.get("mcp-session-id") ?? "";
        if (givenSid.length === 0)
          return new Response("missing MCP-Session-Id\n", { status: 400 });
        if (!__mcpCloseSession(server.#table.sessions, givenSid))
          return new Response("unknown MCP-Session-Id\n", { status: 404 });
        return new Response(null, { status: 204 });
      }
      if (req.method !== "POST") {
        let allow = new Headers();
        allow.set("allow", "POST");
        return new Response(
          "this MCP endpoint takes POST and opens an event stream on GET\n",
          { status: 405, headers: allow },
        );
      }
      const body = await req.text();
      const givenSid = req.headers.get("mcp-session-id") ?? "";
      let activeSid = "default";
      let assignedSession = "";
      if (givenSid.length > 0) {
        if (!__mcpHasSession(server.#table.sessions, givenSid))
          return new Response("unknown MCP-Session-Id\n", { status: 404 });
        activeSid = givenSid;
      } else if (__mcpIsInitialize(body)) {
        const sid = randomUUID();
        const created = __mcpCreateSession(server.#table.sessions, sid.clone());
        if (created === null)
          return new Response("too many active MCP sessions\n", {
            status: 503,
          });
        assignedSession = sid.clone();
        activeSid = sid;
      }
      const answer = await server.__mcpHandle(activeSid, body);
      if (answer === null) return new Response(null, { status: 202 });
      let headers = new Headers();
      headers.set("content-type", "application/json");
      if (assignedSession.length > 0)
        headers.set("mcp-session-id", assignedSession);
      return new Response(answer, { headers: headers });
    };
  }

  async __mcpHandle(sessionId: string, text: string): Promise<string | null> {
    if (
      text.includes("resources/subscribe") ||
      text.includes("resources/unsubscribe")
    ) {
      let parsed: Json;
      try {
        parsed = JSON.parse(text);
      } catch (e) {
        return await this.#rpc.handle(text);
      }
      if (parsed instanceof Map) {
        const method = parsed.get("method");
        if (
          method === "resources/subscribe" ||
          method === "resources/unsubscribe"
        ) {
          return __mcpHandleSubscription(
            this.#table.sessions,
            sessionId,
            parsed,
            method === "resources/subscribe",
          );
        }
      }
    }
    return await this.#rpc.handle(text);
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

// Extracts property names, JSON Schema types, and required names from an object schema.
function __mcpSchemaProperties(schema: string): __mcpSchemaProps {
  let names: string[] = [];
  let types: string[] = [];
  let required: string[] = [];
  let parsed: Json;
  try {
    parsed = JSON.parse(schema);
  } catch (e) {
    return { names: names, types: types, required: required };
  }
  if (!(parsed instanceof Map))
    return { names: names, types: types, required: required };
  let rawRequired: string[] = [];
  const reqVal = parsed.get("required");
  if (Array.isArray(reqVal)) {
    for (const item of reqVal) {
      if (typeof item === "string") rawRequired.push(item.clone());
    }
  }
  const propsVal = parsed.get("properties");
  if (propsVal instanceof Map) {
    for (const [k, v] of propsVal) {
      names.push(k.clone());
      let t = "string";
      let nullable = false;
      if (v instanceof Map) {
        const vt = v.get("type");
        if (typeof vt === "string") {
          t = vt.clone();
          if (t === "null") nullable = true;
        } else {
          const anyOf = v.get("anyOf");
          if (Array.isArray(anyOf)) {
            for (const branch of anyOf) {
              if (branch instanceof Map) {
                const bt = branch.get("type");
                if (typeof bt === "string") {
                  if (bt === "null") nullable = true;
                  else t = bt.clone();
                }
              }
            }
          }
        }
      }
      types.push(t);
      if (rawRequired.includes(k) && !nullable) required.push(k.clone());
    }
  }
  return { names: names, types: types, required: required };
}

function __mcpResourceInfoJson(
  key: string,
  value: string,
  info: ResourceInfo,
): string {
  let out =
    '{"' +
    key +
    '":' +
    JSON.stringify(value) +
    ',"name":' +
    JSON.stringify(info.name);
  if (info.description !== null)
    out = out + ',"description":' + JSON.stringify(info.description!);
  if (info.mimeType !== null)
    out = out + ',"mimeType":' + JSON.stringify(info.mimeType!);
  return out + "}";
}

function __mcpResourceJson(
  requestedUri: string,
  defaultMimeType: string,
  content: ResourceContent,
): string {
  const uri = content.uri !== null ? content.uri! : requestedUri;
  const mime =
    content.mimeType !== null ? content.mimeType! : defaultMimeType;
  let out = '{"uri":' + JSON.stringify(uri);
  if (mime.length > 0) out = out + ',"mimeType":' + JSON.stringify(mime);
  if (content.text !== null)
    out = out + ',"text":' + JSON.stringify(content.text!);
  else if (content.blob !== null)
    out = out + ',"blob":' + JSON.stringify(content.blob!);
  else out = out + ',"text":""';
  return '{"contents":[' + out + "}]}";
}

function __mcpPromptInfoJson(
  name: string,
  info: PromptInfo,
  props: Ref<__mcpSchemaProps>,
): string {
  let descKeys: string[] = [];
  let descVals: string[] = [];
  if (info.argumentDescriptions !== null) {
    for (const [k, v] of Object.entries(info.argumentDescriptions!)) {
      descKeys.push(k);
      descVals.push(v);
    }
  }
  let out = '{"name":' + JSON.stringify(name);
  if (info.description !== null)
    out = out + ',"description":' + JSON.stringify(info.description!);
  if (props.names.length > 0) {
    let args: string[] = [];
    for (let i: usize = 0; i < props.names.length; i++) {
      const pname = props.names[i];
      let a = '{"name":' + JSON.stringify(pname);
      const di = descKeys.indexOf(pname);
      if (di >= 0)
        a = a + ',"description":' + JSON.stringify(descVals[di as usize]);
      a =
        a +
        ',"required":' +
        (props.required.includes(pname) ? "true" : "false") +
        "}";
      args.push(a);
    }
    out = out + ',"arguments":[' + args.join(",") + "]";
  }
  return out + "}";
}

function __mcpPromptResultJson(result: PromptResult): string {
  let out = "{";
  let first = true;
  if (result.description !== null) {
    out = out + '"description":' + JSON.stringify(result.description!);
    first = false;
  }
  if (!first) out = out + ",";
  out = out + '"messages":[';
  let firstMsg = true;
  for (const msg of result.messages) {
    if (!firstMsg) out = out + ",";
    firstMsg = false;
    let c = '{"type":' + JSON.stringify(msg.content.type);
    if (msg.content.text !== null)
      c = c + ',"text":' + JSON.stringify(msg.content.text!);
    if (msg.content.data !== null)
      c = c + ',"data":' + JSON.stringify(msg.content.data!);
    if (msg.content.mimeType !== null)
      c = c + ',"mimeType":' + JSON.stringify(msg.content.mimeType!);
    c = c + "}";
    out = out + '{"role":' + JSON.stringify(msg.role) + ',"content":' + c + "}";
  }
  return out + "]}";
}

// Parses a URI template like `item://{category}/{id}` into literal segments and placeholder names.
function __mcpParseTemplate(uriTemplate: string): __mcpParsedTemplate {
  let literals: string[] = [];
  let params: string[] = [];
  let expandSlash: boolean[] = [];
  let pos: i64 = 0;
  const len = uriTemplate.length as i64;
  while (pos <= len) {
    const rest = uriTemplate.slice(pos);
    const open = rest.indexOf("{");
    const close = rest.indexOf("}");
    if (open < 0) {
      assert(close < 0, "unmatched '}' in MCP resource template");
      literals.push(rest);
      break;
    }
    assert(
      close > open,
      "unclosed or malformed '{...}' in MCP resource template",
    );
    const lit = rest.slice(0, open);
    assert(
      params.length === 0 || lit.length > 0,
      "adjacent placeholders in an MCP resource template need a separator between them",
    );
    literals.push(lit);
    let rawName = rest.slice(open + 1, close);
    let allowSlash = false;
    if (rawName.startsWith("+")) {
      allowSlash = true;
      rawName = rawName.slice(1);
    }
    assert(
      rawName.length > 0,
      "empty placeholder '{}' in MCP resource template",
    );
    assert(
      !rawName.includes("{") && !rawName.includes("}"),
      "nested braces in MCP resource template",
    );
    assert(
      !params.includes(rawName),
      "duplicate parameter name in MCP resource template: " + rawName,
    );
    params.push(rawName);
    expandSlash.push(allowSlash);
    pos = pos + close + 1;
  }
  assert(
    params.length > 0,
    "an MCP resource template must contain at least one {param} placeholder",
  );
  return { literals: literals, params: params, expandSlash: expandSlash };
}

// Matches a URI against a compiled resource template and encodes its typed parameters as JSON.
function __mcpMatchTemplate(
  spec: Ref<__mcpTemplateSpec>,
  uri: string,
): string | RpcError | null {
  const k = spec.params.length;
  const firstLit = spec.literals[0];
  if (!uri.startsWith(firstLit)) return null;
  let pos: i64 = firstLit.length as i64;
  let rawValues: string[] = [];
  for (let i: usize = 0; i < k; i++) {
    let raw: string;
    if (i + 1 < k) {
      const nextLit = spec.literals[i + 1];
      const rel = uri.slice(pos).indexOf(nextLit);
      if (rel < 0) return null;
      raw = uri.slice(pos, pos + rel);
      pos = pos + rel + (nextLit.length as i64);
    } else {
      const tail = spec.literals[k];
      const tailLen = tail.length as i64;
      const uriLen = uri.length as i64;
      if (tailLen > 0) {
        if (!uri.endsWith(tail) || uriLen < pos + tailLen) return null;
        raw = uri.slice(pos, uriLen - tailLen);
      } else {
        raw = uri.slice(pos);
      }
    }
    if (raw.length === 0) return null;
    if (!spec.expandSlash[i] && raw.includes("/")) return null;
    let decoded: string;
    try {
      decoded = decodeURIComponent(raw);
    } catch (e) {
      return new RpcError(
        -32602,
        "Invalid URI encoding for parameter '" + spec.params[i] + "'",
      );
    }
    rawValues.push(decoded);
  }
  let pairs: string[] = [];
  for (let i: usize = 0; i < k; i++) {
    const encoded = __mcpEncodeTypedParam(
      spec.params[i],
      spec.types[i],
      rawValues[i],
    );
    if (encoded instanceof RpcError) return encoded;
    pairs.push(JSON.stringify(spec.params[i]) + ":" + encoded);
  }
  return "{" + pairs.join(",") + "}";
}

function __mcpEncodeTypedParam(
  name: string,
  schemaType: string,
  value: string,
): string | RpcError {
  if (schemaType === "integer") {
    if (!__mcpIsInteger(value))
      return new RpcError(
        -32602,
        "Invalid parameter '" + name + "': expected integer",
      );
    return value;
  }
  if (schemaType === "number") {
    if (!__mcpIsNumber(value))
      return new RpcError(
        -32602,
        "Invalid parameter '" + name + "': expected number",
      );
    return value;
  }
  if (schemaType === "boolean") {
    if (value === "true" || value === "false") return value;
    return new RpcError(
      -32602,
      "Invalid parameter '" + name + "': expected boolean",
    );
  }
  return JSON.stringify(value);
}

// Coerces MCP prompt arguments (which may arrive as strings or typed JSON values) to match the
// prompt's typed argument schema.
function __mcpCoerceArgs(
  args: Json,
  paramNames: Ref<string[]>,
  paramTypes: Ref<string[]>,
): string | RpcError {
  if (args === null) return "{}";
  if (!(args instanceof Map))
    return new RpcError(-32602, "Invalid prompt arguments: expected object");
  let pairs: string[] = [];
  for (const [k, v] of args) {
    const at = paramNames.indexOf(k);
    if (at >= 0 && typeof v === "string") {
      const t = paramTypes[at as usize];
      if (t === "integer" || t === "number" || t === "boolean") {
        const encoded = __mcpEncodeTypedParam(k, t, v.clone());
        if (encoded instanceof RpcError) return encoded;
        pairs.push(JSON.stringify(k) + ":" + encoded);
        continue;
      }
    }
    pairs.push(JSON.stringify(k) + ":" + JSON.stringify(v));
  }
  return "{" + pairs.join(",") + "}";
}

function __mcpIsInteger(s: string): boolean {
  if (s.length === 0) return false;
  let i: usize = 0;
  if (s.charCodeAt(0) === 45) {
    if (s.length === 1) return false;
    i = 1;
  }
  while (i < s.length) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return false;
    i++;
  }
  return true;
}

function __mcpIsNumber(s: string): boolean {
  if (s.length === 0) return false;
  try {
    const _n = JSON.parse<f64>(s);
    return true;
  } catch (e) {
    return false;
  }
}

function __mcpEmitResourceUpdated(
  sessionsLock: Ref<shared<__mcpSessions>>,
  uri: string,
) {
  const msg =
    '{"jsonrpc":"2.0","method":"notifications/resources/updated","params":{"uri":' +
    JSON.stringify(uri) +
    "}}";
  sessionsLock.list.update((sessions) => {
    for (const s of sessions) {
      if (s.subscriptions.includes(uri)) s.out.trySend(msg.clone());
    }
  });
}

function __mcpEmitResourceListChanged(
  sessionsLock: Ref<shared<__mcpSessions>>,
) {
  const msg =
    '{"jsonrpc":"2.0","method":"notifications/resources/list_changed"}';
  sessionsLock.list.update((sessions) => {
    for (const s of sessions) s.out.trySend(msg.clone());
  });
}

function __mcpEmitPromptListChanged(sessionsLock: Ref<shared<__mcpSessions>>) {
  const msg =
    '{"jsonrpc":"2.0","method":"notifications/prompts/list_changed"}';
  sessionsLock.list.update((sessions) => {
    for (const s of sessions) s.out.trySend(msg.clone());
  });
}

function __mcpHasSession(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
): boolean {
  return sessionsLock.list.update((sessions): boolean => {
    for (const s of sessions) {
      if (s.id === sessionId) return true;
    }
    return false;
  });
}

function __mcpGetSession(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
): Channel<string> | null {
  return sessionsLock.list.update((sessions): Channel<string> | null => {
    for (const s of sessions) {
      if (s.id === sessionId) return s.out.clone();
    }
    return null;
  });
}

function __mcpCreateSession(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
): Channel<string> | null {
  return sessionsLock.list.update((sessions): Channel<string> | null => {
    for (const s of sessions) {
      if (s.id === sessionId) return s.out.clone();
    }
    if (sessions.length >= __MCP_MAX_SESSIONS) return null;
    const out = new Channel<string>(64);
    sessions.push({
      id: sessionId.clone(),
      out: out.clone(),
      subscriptions: [],
    });
    return out;
  });
}

function __mcpEnsureSession(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
): Channel<string> {
  return sessionsLock.list.update((sessions): Channel<string> => {
    for (const s of sessions) {
      if (s.id === sessionId) return s.out.clone();
    }
    const out = new Channel<string>(64);
    sessions.push({
      id: sessionId.clone(),
      out: out.clone(),
      subscriptions: [],
    });
    return out;
  });
}

function __mcpCloseSession(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
): boolean {
  return sessionsLock.list.update((sessions): boolean => {
    for (let i: usize = 0; i < sessions.length; i++) {
      if (sessions[i].id === sessionId) {
        sessions[i].out.close();
        sessions.splice(i as i64, 1);
        return true;
      }
    }
    return false;
  });
}

function __mcpSetSubscription(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
  uri: string,
  subscribe: boolean,
): boolean {
  return sessionsLock.list.update((sessions): boolean => {
    for (let i: usize = 0; i < sessions.length; i++) {
      if (sessions[i].id === sessionId) {
        const at = sessions[i].subscriptions.indexOf(uri);
        if (subscribe) {
          if (at >= 0) return true;
          if (sessions[i].subscriptions.length >= __MCP_MAX_SUBSCRIPTIONS)
            return false;
          sessions[i].subscriptions.push(uri.clone());
        } else {
          if (at >= 0) sessions[i].subscriptions.splice(at, 1);
        }
        return true;
      }
    }
    if (subscribe) {
      if (sessions.length >= __MCP_MAX_SESSIONS) return false;
      const out = new Channel<string>(64);
      sessions.push({
        id: sessionId.clone(),
        out: out,
        subscriptions: [uri.clone()],
      });
    }
    return true;
  });
}

function __mcpHandleSubscription(
  sessionsLock: Ref<shared<__mcpSessions>>,
  sessionId: string,
  message: Ref<Map<string, Json>>,
  subscribe: boolean,
): string | null {
  const hasId = message.has("id");
  const id = message.get("id");
  const idText = hasId ? JSON.stringify(id) : "null";
  if (
    message.get("jsonrpc") !== "2.0" ||
    (hasId && id !== null && typeof id !== "string" && typeof id !== "number")
  )
    return __mcpErrorJson(idText, -32600, "Invalid Request");
  const params = message.get("params");
  if (!(params instanceof Map)) {
    if (!hasId) return null;
    return __mcpErrorJson(idText, -32602, "Invalid params");
  }
  const uri = params.get("uri");
  if (typeof uri !== "string" || uri.length === 0) {
    if (!hasId) return null;
    return __mcpErrorJson(idText, -32602, "Invalid params");
  }
  if (!__mcpSetSubscription(sessionsLock, sessionId, uri.clone(), subscribe)) {
    if (!hasId) return null;
    return __mcpErrorJson(idText, -32603, "Subscription limit exceeded");
  }
  if (!hasId) return null;
  return '{"jsonrpc":"2.0","result":{},"id":' + idText + "}";
}

function __mcpErrorJson(idText: string, code: i64, message: string): string {
  return (
    '{"jsonrpc":"2.0","error":{"code":' +
    String(code) +
    ',"message":' +
    JSON.stringify(message) +
    '},"id":' +
    idText +
    "}"
  );
}

function __mcpIsInitialize(body: string): boolean {
  if (!body.includes("initialize")) return false;
  try {
    const parsed = JSON.parse(body);
    return parsed instanceof Map && parsed.get("method") === "initialize";
  } catch (e) {
    return false;
  }
}

async function __mcpStdioWriter(out: Channel<string>): Promise<void> {
  while (true) {
    const msg = await out.receive();
    if (msg === null) return;
    console.log(msg);
  }
}

async function* __mcpSseStream(
  sessions: shared<__mcpSessions>,
  sessionId: string,
  out: Channel<string>,
): AsyncGenerator<string | ServerSentEvent> {
  try {
    while (true) {
      const msg = await out.receive();
      if (msg === null) return;
      yield msg;
    }
  } finally {
    __mcpCloseSession(sessions, sessionId);
  }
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
