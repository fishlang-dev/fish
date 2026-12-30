// Typed client for LLM providers' message APIs: OpenAI-compatible (/v1/chat/completions) and
// Anthropic (/v1/messages), with structured output parsed into declared Fish types, SSE streaming
// via `for await`, and tool definitions whose JSON Schemas are derived from Fish types.

export type LlmProvider = "openai" | "anthropic";
export type LlmRole = "system" | "user" | "assistant" | "tool";

export type LlmToolCall = {
  id: string;
  name: string;
  arguments: string;
};

export type LlmMessage = {
  role: LlmRole;
  content: string;
  toolCallId?: string;
  toolCalls?: LlmToolCall[];
};

export type LlmTool = {
  name: string;
  description: string;
  parameters: string;
};

export type LlmToolChoice = "auto" | "none" | "required" | { name: string };

export type LlmUsage = {
  inputTokens: i64;
  outputTokens: i64;
};

export type LlmResponse = {
  text: string;
  role: string;
  model: string;
  stopReason: string;
  usage: LlmUsage;
  toolCalls: LlmToolCall[];
};

export type LlmStructuredResponse<T> = {
  data: T;
  text: string;
  role: string;
  model: string;
  stopReason: string;
  usage: LlmUsage;
};

export type LlmConfig = {
  provider?: LlmProvider;
  apiKey?: string;
  baseUrl?: string;
  model?: string;
  maxTokens?: i64;
  temperature?: f64;
  system?: string;
  headers?: Record<string, string>;
  anthropicVersion?: string;
  signal?: AbortSignal;
};

export type LlmRequest = {
  messages: LlmMessage[];
  model?: string;
  system?: string;
  maxTokens?: i64;
  temperature?: f64;
  stop?: string[];
  tools?: LlmTool[];
  toolChoice?: LlmToolChoice;
  headers?: Record<string, string>;
  signal?: AbortSignal;
};

export type LlmStreamEvent =
  | { type: "text"; text: string }
  | { type: "tool_call"; call: LlmToolCall }
  | { type: "done"; stopReason: string; usage: LlmUsage };

export type ToolHandler = (argsJson: string) => Promise<string> throws LlmError;

export type DefinedTool = {
  schema: LlmTool;
  run: ToolHandler;
};

export class LlmError extends Error {
  status: i64;
  code: string;
  provider: string;

  constructor(
    message: string,
    status: i64 = 0,
    code: string = "",
    provider: string = "",
  ) {
    super(message);
    this.name = "LlmError";
    this.status = status;
    this.code = code;
    this.provider = provider;
  }
}

// Codegen writes the JSON Schema of T in place of this call.
function __llmSchema<T>(): string {
  return "{}";
}

// Returns the JSON Schema string derived at compile time from a Fish type T.
export function schemaOf<T>(): string {
  return __llmSchema<T>();
}

// Builds a tool schema whose `parameters` JSON Schema is derived from the Fish object type A.
export function tool<A>(name: string, description: string): LlmTool {
  const parameters = __llmSchema<A>();
  assert(
    __llmRootType(parameters) === "object",
    "an LLM tool's arguments must be an object type",
  );
  return { name, description, parameters };
}

// Defines a typed tool from a Fish handler function: derives its JSON Schema from A, validates
// incoming JSON arguments into A on dispatch, and serializes the return value R.
export function defineTool<A, R>(
  name: string,
  description: string,
  handler: (args: A) => Promise<R>,
): DefinedTool {
  const parameters = __llmSchema<A>();
  assert(
    __llmRootType(parameters) === "object",
    "an LLM tool's arguments must be an object type",
  );
  const isString = __llmRootType(__llmSchema<R>()) === "string";
  const toolName = name.clone();
  const run: ToolHandler = async (
    argsJson: string,
  ): Promise<string> throws LlmError => {
    let parsed: A;
    try {
      parsed = JSON.parse<A>(argsJson);
    } catch (e) {
      throw new LlmError(
        "tool '" + toolName + "' arguments failed to parse: " + e.message,
        0,
        "invalid_tool_args",
        "",
      );
    }
    const result = await handler(parsed);
    const encoded = JSON.stringify(result);
    if (isString) {
      try {
        return JSON.parse<string>(encoded);
      } catch (_e) {
        return encoded;
      }
    }
    return encoded;
  };
  return {
    schema: { name, description, parameters },
    run,
  };
}

// Extracts LlmTool definitions from a list of DefinedTool entries for passing in LlmRequest.tools.
export function toolSchemas(tools: Ref<DefinedTool[]>): LlmTool[] {
  let out: LlmTool[] = [];
  for (const t of tools) out.push(t.schema.clone());
  return out;
}

// Dispatches a single LlmToolCall against a list of DefinedTool entries, returning a tool LlmMessage.
export async function dispatchTool(
  tools: Ref<DefinedTool[]>,
  call: Ref<LlmToolCall>,
): Promise<LlmMessage> throws LlmError {
  for (const t of tools) {
    if (t.schema.name === call.name) {
      const content = await t.run(call.arguments.clone());
      return {
        role: "tool",
        toolCallId: call.id.clone(),
        content,
      };
    }
  }
  throw new LlmError(
    "unknown tool: " + call.name,
    0,
    "unknown_tool",
    "",
  );
}

// Creates a new LlmClient from configuration.
export function createClient(config: LlmConfig = {}): LlmClient {
  return new LlmClient(config);
}

export class LlmClient {
  #provider: LlmProvider;
  #apiKey: string;
  #baseUrl: string;
  #model: string;
  #maxTokens: i64 | null;
  #temperature: f64 | null;
  #system: string | null;
  #headers: Record<string, string>;
  #anthropicVersion: string;
  #signal: AbortSignal | null;

  constructor(config: LlmConfig = {}) {
    const provider: LlmProvider = config.provider ?? "openai";
    this.#provider = provider;
    this.#apiKey = config.apiKey ?? "";
    const defaultBase =
      provider === "anthropic"
        ? "https://api.anthropic.com"
        : "https://api.openai.com";
    this.#baseUrl = __llmTrimSlash(config.baseUrl ?? defaultBase);
    this.#model = config.model ?? "";
    this.#maxTokens = config.maxTokens;
    this.#temperature = config.temperature;
    this.#system = config.system;
    const emptyHeaders: Record<string, string> = {};
    this.#headers = config.headers ?? emptyHeaders;
    this.#anthropicVersion = config.anthropicVersion ?? "2023-06-01";
    this.#signal = config.signal;
  }

  get provider(): LlmProvider {
    return this.#provider;
  }

  // Sends a message completion request and returns the parsed response.
  async message(
    this: Ref<this>,
    req: LlmRequest,
  ): Promise<LlmResponse> throws LlmError | IoError | AbortError {
    const url = this.__endpoint();
    const headers = this.__headers(req.headers);
    const body = this.__buildBody(req, false, null, null);
    const init = this.__requestInit(headers, body, req.signal);
    const res = await fetch(url, init);
    const text = await res.text();
    if (!res.ok) throw __llmHttpError(res.status, text, this.#provider);
    if (this.#provider === "anthropic") return __llmParseAnthropic(text);
    return __llmParseOpenAI(text);
  }

  // Alias for message().
  async messages(
    this: Ref<this>,
    req: LlmRequest,
  ): Promise<LlmResponse> throws LlmError | IoError | AbortError {
    return await this.message(req);
  }

  // Requests structured JSON output matching the compile-time schema of T and parses it into T.
  async structured<T>(
    this: Ref<this>,
    req: LlmRequest,
    schemaName: string = "output",
  ): Promise<LlmStructuredResponse<T>> throws LlmError | IoError | AbortError {
    const schema = __llmSchema<T>();
    const url = this.__endpoint();
    const headers = this.__headers(req.headers);
    const body = this.__buildBody(req, false, schema, schemaName);
    const init = this.__requestInit(headers, body, req.signal);
    const res = await fetch(url, init);
    const rawText = await res.text();
    if (!res.ok) throw __llmHttpError(res.status, rawText, this.#provider);

    const parsed =
      this.#provider === "anthropic"
        ? __llmParseAnthropic(rawText)
        : __llmParseOpenAI(rawText);

    let jsonText = parsed.text.clone();
    if (this.#provider === "anthropic") {
      for (const tc of parsed.toolCalls) {
        if (tc.name === schemaName) {
          jsonText = tc.arguments.clone();
          break;
        }
      }
    }

    const data = __llmParseTyped<T>(jsonText, this.#provider);
    return {
      data,
      text: parsed.text,
      role: parsed.role,
      model: parsed.model,
      stopReason: parsed.stopReason,
      usage: parsed.usage,
    };
  }

  // Convenience wrapper around structured<T>() that returns the parsed T value directly.
  async complete<T>(
    this: Ref<this>,
    req: LlmRequest,
    schemaName: string = "output",
  ): Promise<T> throws LlmError | IoError | AbortError {
    const res = await this.structured<T>(req, schemaName);
    return res.data;
  }

  // Streams a completion as SSE events, consumable with `for await (const ev of client.stream(req))`.
  async *stream(
    this: Ref<this>,
    req: LlmRequest,
  ): AsyncGenerator<LlmStreamEvent> throws LlmError | IoError | AbortError {
    const url = this.__endpoint();
    let headers = this.__headers(req.headers);
    headers.set("accept", "text/event-stream");
    const body = this.__buildBody(req, true, null, null);
    const init = this.__requestInit(headers, body, req.signal);
    const res = await fetch(url, init);
    if (!res.ok) {
      const errText = await res.text();
      throw __llmHttpError(res.status, errText, this.#provider);
    }
    const stream = res.body;
    if (stream === null) return;
    let reader: ReadableStreamDefaultReader<u8[]>;
    try {
      reader = stream.getReader();
    } catch (e) {
      throw new LlmError(
        "could not read response stream: " + e.message,
        0,
        "stream_error",
        this.#provider,
      );
    }

    let lineBuf: u8[] = [];
    let eventName = "";
    let dataLines: string[] = [];
    let sseState: __LlmSseState = {
      stopReason: "",
      inputTokens: 0,
      outputTokens: 0,
      finished: false,
      oaiToolIds: [],
      oaiToolNames: [],
      oaiToolArgs: [],
      antToolActive: false,
      antToolId: "",
      antToolName: "",
      antToolArgs: "",
    };

    const decoder = new TextDecoder();

    try {
      while (!sseState.finished) {
        let step: ReadableStreamReadResult<u8[]>;
        try {
          step = await reader.read();
        } catch (e) {
          if (e instanceof AbortError) throw e;
          throw new LlmError(
            "stream read failed: " + e.message,
            0,
            "stream_error",
            this.#provider,
          );
        }

        let lines: string[] = [];
        if (!step.done) {
          for (const b of step.value) {
            if (b === 10) {
              if (lineBuf.length > 0 && lineBuf[lineBuf.length - 1] === 13)
                lineBuf.pop();
              lines.push(decoder.decode(lineBuf));
              lineBuf = [];
            } else {
              lineBuf.push(b);
            }
          }
        } else {
          if (lineBuf.length > 0) {
            if (lineBuf[lineBuf.length - 1] === 13) lineBuf.pop();
            lines.push(decoder.decode(lineBuf));
            lineBuf = [];
          }
          // Synthetic blank line to flush any pending event at EOF.
          lines.push("");
        }

        for (const line of lines) {
          if (line.length === 0) {
            if (dataLines.length > 0) {
              const payload = dataLines.join("\n");
              const evName = eventName.clone();
              eventName = "";
              dataLines = [];

              const events = __llmHandleSseEvent(
                sseState,
                this.#provider,
                evName,
                payload,
              );
              for (const ev of events) yield ev.clone();
              if (sseState.finished) break;
            } else {
              eventName = "";
            }
          } else if (line.startsWith(":")) {
            // SSE comment line
          } else if (line.startsWith("event:")) {
            eventName = line.slice(6).trim();
          } else if (line.startsWith("data:")) {
            let val = line.slice(5);
            if (val.startsWith(" ")) val = val.slice(1);
            dataLines.push(val);
          }
        }

        if (step.done) break;
      }
    } finally {
      reader.releaseLock();
    }
  }

  __endpoint(this: Ref<this>): string {
    const hasV1 = this.#baseUrl.endsWith("/v1");
    if (this.#provider === "anthropic") {
      return hasV1
        ? this.#baseUrl + "/messages"
        : this.#baseUrl + "/v1/messages";
    }
    return hasV1
      ? this.#baseUrl + "/chat/completions"
      : this.#baseUrl + "/v1/chat/completions";
  }

  __headers(
    this: Ref<this>,
    extra: Ref<Record<string, string> | null>,
  ): Headers {
    let headers = new Headers();
    headers.set("content-type", "application/json");
    if (this.#provider === "anthropic") {
      if (this.#apiKey.length > 0) headers.set("x-api-key", this.#apiKey.clone());
      headers.set("anthropic-version", this.#anthropicVersion.clone());
    } else {
      if (this.#apiKey.length > 0)
        headers.set("authorization", "Bearer " + this.#apiKey);
    }
    for (const k of Object.keys(this.#headers))
      headers.set(k.clone(), this.#headers[k]!.clone());
    if (extra !== null) {
      for (const k of Object.keys(extra!))
        headers.set(k.clone(), extra![k]!.clone());
    }
    return headers;
  }

  __requestInit(
    this: Ref<this>,
    headers: Headers,
    body: string,
    reqSignal: Ref<AbortSignal | null>,
  ): RequestInit {
    const sig = reqSignal !== null ? reqSignal!.clone() : this.#signal.clone();
    if (sig !== null) {
      return {
        method: "POST",
        headers,
        body,
        signal: sig!,
      };
    }
    return {
      method: "POST",
      headers,
      body,
    };
  }

  __buildBody(
    this: Ref<this>,
    req: Ref<LlmRequest>,
    stream: boolean,
    structuredSchema: string | null,
    schemaName: string | null,
  ): string throws LlmError {
    const model = req.model ?? this.#model;
    if (model.length === 0) {
      throw new LlmError(
        "no model specified in LlmConfig or LlmRequest",
        0,
        "missing_model",
        this.#provider,
      );
    }
    const system = req.system ?? this.#system;
    const maxTokens = req.maxTokens ?? this.#maxTokens;
    const temperature = req.temperature ?? this.#temperature;

    if (this.#provider === "anthropic") {
      return __llmBuildAnthropicBody(
        model,
        req.messages,
        system,
        maxTokens ?? 1024,
        temperature,
        req.stop,
        req.tools,
        req.toolChoice,
        stream,
        structuredSchema,
        schemaName,
      );
    }
    return __llmBuildOpenAIBody(
      model,
      req.messages,
      system,
      maxTokens,
      temperature,
      req.stop,
      req.tools,
      req.toolChoice,
      stream,
      structuredSchema,
      schemaName,
    );
  }
}

type __LlmSseState = {
  stopReason: string;
  inputTokens: i64;
  outputTokens: i64;
  finished: boolean;
  oaiToolIds: string[];
  oaiToolNames: string[];
  oaiToolArgs: string[];
  antToolActive: boolean;
  antToolId: string;
  antToolName: string;
  antToolArgs: string;
};

function __llmHandleSseEvent(
  state: Mut<__LlmSseState>,
  provider: LlmProvider,
  evName: string,
  payload: string,
): LlmStreamEvent[] throws LlmError {
  let out: LlmStreamEvent[] = [];
  if (provider === "openai") {
    if (payload === "[DONE]") {
      for (let i: usize = 0; i < state.oaiToolIds.length; i++) {
        if (state.oaiToolNames[i]!.length > 0) {
          out.push({
            type: "tool_call",
            call: {
              id: state.oaiToolIds[i]!.clone(),
              name: state.oaiToolNames[i]!.clone(),
              arguments: state.oaiToolArgs[i]!.clone(),
            },
          });
        }
      }
      state.oaiToolIds = [];
      state.oaiToolNames = [];
      state.oaiToolArgs = [];
      out.push({
        type: "done",
        stopReason: state.stopReason.clone(),
        usage: {
          inputTokens: state.inputTokens,
          outputTokens: state.outputTokens,
        },
      });
      state.finished = true;
      return out;
    }
    const obj = __llmParseJsonObject(payload);
    if (obj === null) return out;
    const u = __llmGetObject(obj, "usage");
    if (u !== null) {
      const pt = __llmGetInt(u, "prompt_tokens");
      const ct = __llmGetInt(u, "completion_tokens");
      if (pt > 0) state.inputTokens = pt;
      if (ct > 0) state.outputTokens = ct;
    }
    const choices = __llmGetArray(obj, "choices");
    if (choices !== null && choices.length > 0) {
      const first = __llmAsObject(choices[0]!);
      if (first !== null) {
        const fr = __llmGetString(first, "finish_reason");
        if (fr.length > 0) state.stopReason = fr;
        const delta = __llmGetObject(first, "delta");
        if (delta !== null) {
          const content = __llmGetString(delta, "content");
          if (content.length > 0) {
            out.push({ type: "text", text: content });
          }
          const tcs = __llmGetArray(delta, "tool_calls");
          if (tcs !== null) {
            for (const tcVal of tcs) {
              const tcObj = __llmAsObject(tcVal);
              if (tcObj === null) continue;
              const idx = __llmGetInt(tcObj, "index");
              if (idx < 0 || idx > 1024) continue;
              const uIdx: usize = idx as usize;
              while (state.oaiToolIds.length <= uIdx) {
                state.oaiToolIds.push("");
                state.oaiToolNames.push("");
                state.oaiToolArgs.push("");
              }
              const id = __llmGetString(tcObj, "id");
              if (id.length > 0) state.oaiToolIds[uIdx] = id;
              const fn = __llmGetObject(tcObj, "function");
              if (fn !== null) {
                const fnName = __llmGetString(fn, "name");
                if (fnName.length > 0)
                  state.oaiToolNames[uIdx] = state.oaiToolNames[uIdx]! + fnName;
                const fnArgs = __llmGetString(fn, "arguments");
                if (fnArgs.length > 0)
                  state.oaiToolArgs[uIdx] = state.oaiToolArgs[uIdx]! + fnArgs;
              }
            }
          }
        }
      }
    }
    return out;
  }

  // Anthropic SSE event
  const obj = __llmParseJsonObject(payload);
  if (obj === null) return out;
  const kind = evName.length > 0 ? evName : __llmGetString(obj, "type");
  if (kind === "error") {
    const errObj = __llmGetObject(obj, "error");
    const msg =
      errObj !== null ? __llmGetString(errObj, "message") : "stream error";
    const code = errObj !== null ? __llmGetString(errObj, "type") : "error";
    throw new LlmError(msg, 0, code, "anthropic");
  } else if (kind === "message_start") {
    const msgObj = __llmGetObject(obj, "message");
    if (msgObj !== null) {
      const u = __llmGetObject(msgObj, "usage");
      if (u !== null) state.inputTokens = __llmGetInt(u, "input_tokens");
    }
  } else if (kind === "content_block_start") {
    const cb = __llmGetObject(obj, "content_block");
    if (cb !== null && __llmGetString(cb, "type") === "tool_use") {
      state.antToolActive = true;
      state.antToolId = __llmGetString(cb, "id");
      state.antToolName = __llmGetString(cb, "name");
      state.antToolArgs = "";
    }
  } else if (kind === "content_block_delta") {
    const delta = __llmGetObject(obj, "delta");
    if (delta !== null) {
      const dt = __llmGetString(delta, "type");
      if (dt === "text_delta") {
        const t = __llmGetString(delta, "text");
        if (t.length > 0) out.push({ type: "text", text: t });
      } else if (dt === "input_json_delta" && state.antToolActive) {
        state.antToolArgs =
          state.antToolArgs + __llmGetString(delta, "partial_json");
      }
    }
  } else if (kind === "content_block_stop") {
    if (state.antToolActive) {
      out.push({
        type: "tool_call",
        call: {
          id: state.antToolId.clone(),
          name: state.antToolName.clone(),
          arguments:
            state.antToolArgs.length > 0 ? state.antToolArgs.clone() : "{}",
        },
      });
      state.antToolActive = false;
      state.antToolId = "";
      state.antToolName = "";
      state.antToolArgs = "";
    }
  } else if (kind === "message_delta") {
    const delta = __llmGetObject(obj, "delta");
    if (delta !== null) {
      const sr = __llmGetString(delta, "stop_reason");
      if (sr.length > 0) state.stopReason = sr;
    }
    const u = __llmGetObject(obj, "usage");
    if (u !== null) {
      const ot = __llmGetInt(u, "output_tokens");
      if (ot > 0) state.outputTokens = ot;
    }
  } else if (kind === "message_stop") {
    out.push({
      type: "done",
      stopReason: state.stopReason.clone(),
      usage: {
        inputTokens: state.inputTokens,
        outputTokens: state.outputTokens,
      },
    });
    state.finished = true;
  }
  return out;
}

function __llmBuildOpenAIBody(
  model: string,
  messages: Ref<LlmMessage[]>,
  system: Ref<string | null>,
  maxTokens: i64 | null,
  temperature: f64 | null,
  stop: Ref<string[] | null>,
  tools: Ref<LlmTool[] | null>,
  toolChoice: Ref<LlmToolChoice | null>,
  stream: boolean,
  structuredSchema: Ref<string | null>,
  schemaName: Ref<string | null>,
): string throws LlmError {
  let fields: string[] = [];
  fields.push('"model":' + JSON.stringify(model));

  let msgParts: string[] = [];
  if (system !== null && system!.length > 0) {
    msgParts.push('{"role":"system","content":' + JSON.stringify(system!) + "}");
  }
  for (const m of messages) {
    let mp: string[] = [];
    mp.push('"role":' + JSON.stringify(m.role));
    mp.push('"content":' + JSON.stringify(m.content));
    if (m.role === "tool" && m.toolCallId !== null) {
      mp.push('"tool_call_id":' + JSON.stringify(m.toolCallId!));
    }
    if (m.toolCalls !== null && m.toolCalls!.length > 0) {
      let tcParts: string[] = [];
      for (const tc of m.toolCalls!) {
        tcParts.push(
          '{"id":' +
            JSON.stringify(tc.id) +
            ',"type":"function","function":{"name":' +
            JSON.stringify(tc.name) +
            ',"arguments":' +
            JSON.stringify(tc.arguments) +
            "}}",
        );
      }
      mp.push('"tool_calls":[' + tcParts.join(",") + "]");
    }
    msgParts.push("{" + mp.join(",") + "}");
  }
  fields.push('"messages":[' + msgParts.join(",") + "]");

  if (maxTokens !== null) fields.push('"max_tokens":' + String(maxTokens!));
  if (temperature !== null)
    fields.push('"temperature":' + String(temperature!));
  if (stop !== null && stop!.length > 0)
    fields.push('"stop":' + JSON.stringify(stop!));
  if (stream) fields.push('"stream":true');

  if (tools !== null && tools!.length > 0) {
    let tParts: string[] = [];
    for (const t of tools!) {
      const paramsJson = __llmRequireJsonObject(
        t.parameters,
        "tool parameters schema for '" + t.name + "'",
        "openai",
      );
      tParts.push(
        '{"type":"function","function":{"name":' +
          JSON.stringify(t.name) +
          ',"description":' +
          JSON.stringify(t.description) +
          ',"parameters":' +
          paramsJson +
          "}}",
      );
    }
    fields.push('"tools":[' + tParts.join(",") + "]");
  }

  if (toolChoice !== null) {
    const tc = toolChoice!;
    if (typeof tc === "string") {
      fields.push('"tool_choice":' + JSON.stringify(tc));
    } else {
      fields.push(
        '"tool_choice":{"type":"function","function":{"name":' +
          JSON.stringify(tc.name) +
          "}}",
      );
    }
  }

  if (structuredSchema !== null) {
    const name = schemaName ?? "output";
    fields.push(
      '"response_format":{"type":"json_schema","json_schema":{"name":' +
        JSON.stringify(name) +
        ',"strict":true,"schema":' +
        structuredSchema! +
        "}}",
    );
  }

  return "{" + fields.join(",") + "}";
}

function __llmBuildAnthropicBody(
  model: string,
  messages: Ref<LlmMessage[]>,
  system: Ref<string | null>,
  maxTokens: i64,
  temperature: f64 | null,
  stop: Ref<string[] | null>,
  tools: Ref<LlmTool[] | null>,
  toolChoice: Ref<LlmToolChoice | null>,
  stream: boolean,
  structuredSchema: Ref<string | null>,
  schemaName: Ref<string | null>,
): string throws LlmError {
  let fields: string[] = [];
  fields.push('"model":' + JSON.stringify(model));
  fields.push('"max_tokens":' + String(maxTokens));

  let sysParts: string[] = [];
  if (system !== null && system!.length > 0) sysParts.push(system!.clone());

  let msgParts: string[] = [];
  for (const m of messages) {
    if (m.role === "system") {
      if (m.content.length > 0) sysParts.push(m.content.clone());
      continue;
    }
    if (m.role === "tool") {
      const id = m.toolCallId ?? "";
      msgParts.push(
        '{"role":"user","content":[{"type":"tool_result","tool_use_id":' +
          JSON.stringify(id) +
          ',"content":' +
          JSON.stringify(m.content) +
          "}]}",
      );
      continue;
    }
    if (
      m.role === "assistant" &&
      m.toolCalls !== null &&
      m.toolCalls!.length > 0
    ) {
      let blocks: string[] = [];
      if (m.content.length > 0) {
        blocks.push('{"type":"text","text":' + JSON.stringify(m.content) + "}");
      }
      for (const tc of m.toolCalls!) {
        const trimmedArgs = tc.arguments.trim();
        const inputJson =
          trimmedArgs.length > 0
            ? __llmRequireJsonObject(
                trimmedArgs,
                "tool call arguments for '" + tc.name + "'",
                "anthropic",
              )
            : "{}";
        blocks.push(
          '{"type":"tool_use","id":' +
            JSON.stringify(tc.id) +
            ',"name":' +
            JSON.stringify(tc.name) +
            ',"input":' +
            inputJson +
            "}",
        );
      }
      msgParts.push('{"role":"assistant","content":[' + blocks.join(",") + "]}");
      continue;
    }
    msgParts.push(
      '{"role":' +
        JSON.stringify(m.role) +
        ',"content":' +
        JSON.stringify(m.content) +
        "}",
    );
  }

  if (sysParts.length > 0) {
    fields.push('"system":' + JSON.stringify(sysParts.join("\n")));
  }
  fields.push('"messages":[' + msgParts.join(",") + "]");

  if (temperature !== null)
    fields.push('"temperature":' + String(temperature!));
  if (stop !== null && stop!.length > 0)
    fields.push('"stop_sequences":' + JSON.stringify(stop!));
  if (stream) fields.push('"stream":true');

  if (structuredSchema !== null) {
    const name = schemaName ?? "output";
    fields.push(
      '"tools":[{"name":' +
        JSON.stringify(name) +
        ',"description":"Return structured output matching the schema","input_schema":' +
        structuredSchema! +
        "}]",
    );
    fields.push(
      '"tool_choice":{"type":"tool","name":' + JSON.stringify(name) + "}",
    );
  } else {
    if (tools !== null && tools!.length > 0) {
      let tParts: string[] = [];
      for (const t of tools!) {
        const paramsJson = __llmRequireJsonObject(
          t.parameters,
          "tool parameters schema for '" + t.name + "'",
          "anthropic",
        );
        tParts.push(
          '{"name":' +
            JSON.stringify(t.name) +
            ',"description":' +
            JSON.stringify(t.description) +
            ',"input_schema":' +
            paramsJson +
            "}",
        );
      }
      fields.push('"tools":[' + tParts.join(",") + "]");
    }
    if (toolChoice !== null) {
      const tc = toolChoice!;
      if (typeof tc === "string") {
        if (tc === "required") fields.push('"tool_choice":{"type":"any"}');
        else if (tc === "auto") fields.push('"tool_choice":{"type":"auto"}');
        else if (tc === "none") fields.push('"tool_choice":{"type":"none"}');
      } else {
        fields.push(
          '"tool_choice":{"type":"tool","name":' +
            JSON.stringify(tc.name) +
            "}",
        );
      }
    }
  }

  return "{" + fields.join(",") + "}";
}

function __llmParseOpenAI(raw: string): LlmResponse throws LlmError {
  const obj = __llmParseJsonObject(raw);
  if (obj === null) {
    throw new LlmError(
      "invalid JSON response from OpenAI provider",
      0,
      "invalid_response",
      "openai",
    );
  }
  const model = __llmGetString(obj, "model");
  let text = "";
  let role = "assistant";
  let stopReason = "";
  let toolCalls: LlmToolCall[] = [];

  const choices = __llmGetArray(obj, "choices");
  if (choices !== null && choices.length > 0) {
    const first = __llmAsObject(choices[0]!);
    if (first !== null) {
      stopReason = __llmGetString(first, "finish_reason");
      const msg = __llmGetObject(first, "message");
      if (msg !== null) {
        const r = __llmGetString(msg, "role");
        if (r.length > 0) role = r;
        text = __llmGetString(msg, "content");
        const tcs = __llmGetArray(msg, "tool_calls");
        if (tcs !== null) {
          for (const tcVal of tcs) {
            const tcObj = __llmAsObject(tcVal);
            if (tcObj === null) continue;
            const id = __llmGetString(tcObj, "id");
            const fn = __llmGetObject(tcObj, "function");
            if (fn !== null) {
              const name = __llmGetString(fn, "name");
              const args = __llmGetString(fn, "arguments");
              toolCalls.push({ id, name, arguments: args });
            }
          }
        }
      }
    }
  }

  let inputTokens: i64 = 0;
  let outputTokens: i64 = 0;
  const usage = __llmGetObject(obj, "usage");
  if (usage !== null) {
    inputTokens = __llmGetInt(usage, "prompt_tokens");
    outputTokens = __llmGetInt(usage, "completion_tokens");
  }

  return {
    text,
    role,
    model,
    stopReason,
    usage: { inputTokens, outputTokens },
    toolCalls,
  };
}

function __llmParseAnthropic(raw: string): LlmResponse throws LlmError {
  const obj = __llmParseJsonObject(raw);
  if (obj === null) {
    throw new LlmError(
      "invalid JSON response from Anthropic provider",
      0,
      "invalid_response",
      "anthropic",
    );
  }
  const model = __llmGetString(obj, "model");
  const roleVal = __llmGetString(obj, "role");
  const role = roleVal.length > 0 ? roleVal : "assistant";
  const stopReason = __llmGetString(obj, "stop_reason");

  let textParts: string[] = [];
  let toolCalls: LlmToolCall[] = [];
  const content = __llmGetArray(obj, "content");
  if (content !== null) {
    for (const blockVal of content) {
      const block = __llmAsObject(blockVal);
      if (block === null) continue;
      const kind = __llmGetString(block, "type");
      if (kind === "text") {
        textParts.push(__llmGetString(block, "text"));
      } else if (kind === "tool_use") {
        const id = __llmGetString(block, "id");
        const name = __llmGetString(block, "name");
        const inputVal = block.get("input");
        const args =
          inputVal !== undefined ? JSON.stringify(inputVal) : "{}";
        toolCalls.push({ id, name, arguments: args });
      }
    }
  }

  let inputTokens: i64 = 0;
  let outputTokens: i64 = 0;
  const usage = __llmGetObject(obj, "usage");
  if (usage !== null) {
    inputTokens = __llmGetInt(usage, "input_tokens");
    outputTokens = __llmGetInt(usage, "output_tokens");
  }

  return {
    text: textParts.join(""),
    role,
    model,
    stopReason,
    usage: { inputTokens, outputTokens },
    toolCalls,
  };
}

function __llmParseTyped<T>(raw: string, provider: string): T throws LlmError {
  const trimmed = raw.trim();
  try {
    return JSON.parse<T>(trimmed);
  } catch (e) {
    const unfenced = __llmStripFence(trimmed);
    if (unfenced !== null) {
      try {
        return JSON.parse<T>(unfenced!);
      } catch (_e2) {}
    }
    throw new LlmError(
      "structured output failed to parse into declared type: " + e.message,
      0,
      "invalid_json",
      provider,
    );
  }
}

function __llmStripFence(text: string): string | null {
  if (!text.startsWith("```")) return null;
  const nl = text.indexOf("\n");
  if (nl < 0) return null;
  const rest = text.slice(nl + 1);
  const end = rest.lastIndexOf("```");
  if (end < 0) return null;
  return rest.slice(0, end).trim();
}

function __llmHttpError(
  status: i64,
  body: string,
  provider: string,
): LlmError {
  let message = "HTTP " + String(status);
  let code = "";
  const obj = __llmParseJsonObject(body);
  if (obj !== null) {
    const errObj = __llmGetObject(obj, "error");
    if (errObj !== null) {
      const m = __llmGetString(errObj, "message");
      if (m.length > 0) message = m;
      const c = __llmGetString(errObj, "code");
      const t = __llmGetString(errObj, "type");
      code = c.length > 0 ? c : t;
    } else {
      const m = __llmGetString(obj, "message");
      if (m.length > 0) message = m;
    }
  } else if (body.trim().length > 0) {
    message = body.trim();
  }
  return new LlmError(message, status, code, provider);
}

function __llmTrimSlash(url: string): string {
  let out = url;
  while (out.endsWith("/")) out = out.slice(0, (out.length - 1) as i64);
  return out;
}

function __llmRootType(schema: string): string {
  const obj = __llmParseJsonObject(schema);
  if (obj === null) return "";
  return __llmGetString(obj, "type");
}

function __llmRequireJsonObject(
  raw: string,
  label: string,
  provider: string,
): string throws LlmError {
  const obj = __llmParseJsonObject(raw);
  if (obj === null) {
    throw new LlmError(
      label + " must be a valid JSON object",
      0,
      "invalid_json",
      provider,
    );
  }
  return JSON.stringify(obj);
}

function __llmParseJsonObject(text: string): Map<string, Json> | null {
  try {
    const parsed = JSON.parse(text);
    if (parsed instanceof Map) return parsed;
    return null;
  } catch (_e) {
    return null;
  }
}

function __llmAsObject(val: Ref<Json>): Map<string, Json> | null {
  if (val instanceof Map) return val.clone();
  return null;
}

function __llmGetObject(
  obj: Ref<Map<string, Json>>,
  key: string,
): Map<string, Json> | null {
  const v = obj.get(key);
  if (v !== undefined && v instanceof Map) return v.clone();
  return null;
}

function __llmGetArray(
  obj: Ref<Map<string, Json>>,
  key: string,
): Json[] | null {
  const v = obj.get(key);
  if (v !== undefined && Array.isArray(v)) return v.clone();
  return null;
}

function __llmGetString(obj: Ref<Map<string, Json>>, key: string): string {
  const v = obj.get(key);
  if (v !== undefined && typeof v === "string") return v.clone();
  return "";
}

function __llmGetInt(obj: Ref<Map<string, Json>>, key: string): i64 {
  const v = obj.get(key);
  if (v !== undefined && typeof v === "number") return v as i64;
  return 0;
}
