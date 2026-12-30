// End-to-end tests for std:llm compiled via src/ and executed against a local
// std:http mock server on 127.0.0.1:0 under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-std-llm-"));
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
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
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
  "std:llm OpenAI and Anthropic messages, structured output, streaming, tools, and errors",
  () => {
    const src = `
import {
  createClient,
  defineTool,
  dispatchTool,
  LlmClient,
  LlmError,
  schemaOf,
  tool,
  toolSchemas,
  type LlmStreamEvent,
} from "std:llm";

type WeatherReport = {
  city: string;
  tempC: i64;
  sunny: boolean;
  tags: string[];
};

type AddArgs = {
  a: i64;
  b: i64;
};

type AddResult = {
  sum: i64;
};

async function* openaiStreamEvents(): AsyncGenerator<string | ServerSentEvent> {
  yield '{"id":"cmpl-1","choices":[{"index":0,"delta":{"role":"assistant","content":"Hello "},"finish_reason":null}]}';
  yield '{"id":"cmpl-1","choices":[{"index":0,"delta":{"content":"world!"},"finish_reason":null}]}';
  yield '{"id":"cmpl-1","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_s1","type":"function","function":{"name":"add","arguments":' + JSON.stringify('{"a":2') + '}}]},"finish_reason":null}]}';
  yield '{"id":"cmpl-1","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":' + JSON.stringify(',"b":5}') + '}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":11,"completion_tokens":7}}';
  yield "[DONE]";
}

async function* anthropicStreamEvents(): AsyncGenerator<string | ServerSentEvent> {
  yield {
    event: "message_start",
    data: '{"type":"message_start","message":{"id":"msg_1","usage":{"input_tokens":15}}}',
  };
  yield {
    event: "content_block_delta",
    data: '{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi "}}',
  };
  yield {
    event: "content_block_delta",
    data: '{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"from Claude"}}',
  };
  yield {
    event: "content_block_start",
    data: '{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_s1","name":"add","input":{}}}',
  };
  yield {
    event: "content_block_delta",
    data: '{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":' + JSON.stringify('{"a":10,') + '}}',
  };
  yield {
    event: "content_block_delta",
    data: '{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":' + JSON.stringify('"b":20}') + '}}',
  };
  yield {
    event: "content_block_stop",
    data: '{"type":"content_block_stop","index":1}',
  };
  yield {
    event: "message_delta",
    data: '{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}',
  };
  yield {
    event: "message_stop",
    data: '{"type":"message_stop"}',
  };
}

async function main(): Promise<void> throws LlmError | IoError | AbortError {
  const seen = shared({
    bodies: new Lock<string[]>([]),
    auths: new Lock<string[]>([]),
  });
  const s = seen.clone();

  const stopper = new AbortController();
  const server = await serve(
    { hostname: "127.0.0.1", port: 0, signal: stopper.signal },
    async (req: Request): Promise<Response> => {
      const body = await req.text();
      s.bodies.update((arr) => {
        arr.push(req.path + "|" + body);
      });
      const auth = req.headers.get("authorization") ?? "";
      const xApiKey = req.headers.get("x-api-key") ?? "";
      const antVer = req.headers.get("anthropic-version") ?? "";
      const custom = req.headers.get("x-custom") ?? "";
      s.auths.update((arr) => {
        arr.push(auth + "|" + xApiKey + "|" + antVer + "|" + custom);
      });

      if (req.path === "/err401/v1/chat/completions") {
        return new Response(
          '{"error":{"message":"invalid api key","code":"invalid_api_key"}}',
          { status: 401, headers: { "content-type": "application/json" } },
        );
      }
      if (req.path === "/err500/v1/messages") {
        return new Response(
          '{"type":"error","error":{"type":"overloaded_error","message":"overloaded"}}',
          { status: 500, headers: { "content-type": "application/json" } },
        );
      }
      if (req.path === "/err502/v1/chat/completions") {
        return new Response("Bad Gateway", { status: 502 });
      }
      if (req.path === "/badjson/v1/chat/completions") {
        return new Response(
          '{"model":"gpt-4o","choices":[{"message":{"role":"assistant","content":"not valid json"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":2}}',
          { status: 200, headers: { "content-type": "application/json" } },
        );
      }

      if (req.path === "/v1/chat/completions") {
        if (body.includes('"stream":true')) {
          return Response.sse(openaiStreamEvents());
        }
        if (body.includes('"response_format"')) {
          return new Response(
            '{"model":"gpt-4o","choices":[{"message":{"role":"assistant","content":' + JSON.stringify('{"city":"Lagos","tempC":30,"sunny":true,"tags":["warm","coastal"]}') + '},"finish_reason":"stop"}],"usage":{"prompt_tokens":20,"completion_tokens":12}}',
            { status: 200, headers: { "content-type": "application/json" } },
          );
        }
        if (body.includes('"tools"')) {
          return new Response(
            '{"model":"gpt-4o","choices":[{"message":{"role":"assistant","content":"","tool_calls":[{"id":"call_1","type":"function","function":{"name":"add","arguments":' + JSON.stringify('{"a":7,"b":35}') + '}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":14,"completion_tokens":8}}',
            { status: 200, headers: { "content-type": "application/json" } },
          );
        }
        return new Response(
          '{"model":"gpt-4o-mini","choices":[{"message":{"role":"assistant","content":"Hello from OpenAI"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":4}}',
          { status: 200, headers: { "content-type": "application/json" } },
        );
      }

      if (req.path === "/v1/messages") {
        if (body.includes('"stream":true')) {
          return Response.sse(anthropicStreamEvents());
        }
        if (body.includes('"name":"weather_report"')) {
          return new Response(
            '{"id":"msg_s","model":"claude-3-5-sonnet","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_w","name":"weather_report","input":{"city":"Tokyo","tempC":18,"sunny":false,"tags":["cloudy"]}}],"usage":{"input_tokens":25,"output_tokens":14}}',
            { status: 200, headers: { "content-type": "application/json" } },
          );
        }
        if (body.includes('"tools"')) {
          return new Response(
            '{"id":"msg_t","model":"claude-3-5-sonnet","role":"assistant","stop_reason":"tool_use","content":[{"type":"text","text":"Computing..."},{"type":"tool_use","id":"toolu_1","name":"add","input":{"a":100,"b":23}}],"usage":{"input_tokens":18,"output_tokens":11}}',
            { status: 200, headers: { "content-type": "application/json" } },
          );
        }
        return new Response(
          '{"id":"msg_1","model":"claude-3-5-sonnet","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Hello from Anthropic"}],"usage":{"input_tokens":12,"output_tokens":5}}',
          { status: 200, headers: { "content-type": "application/json" } },
        );
      }

      return new Response("not found", { status: 404 });
    },
  );

  const base = "http://127.0.0.1:" + String(server.port);

  // 1. OpenAI-compatible message
  const oai = createClient({
    provider: "openai",
    apiKey: "sk-test-123",
    baseUrl: base,
    model: "gpt-4o-mini",
    system: "Be concise.",
    headers: { "x-custom": "yes" },
  });
  const oaiRes = await oai.message({
    messages: [{ role: "user", content: "Say hi" }],
    maxTokens: 64,
    temperature: 0.2,
  });
  assert(oaiRes.text === "Hello from OpenAI", "oai text: " + oaiRes.text);
  assert(oaiRes.role === "assistant", "oai role");
  assert(oaiRes.model === "gpt-4o-mini", "oai model");
  assert(oaiRes.stopReason === "stop", "oai stopReason");
  assert(oaiRes.usage.inputTokens === 10 && oaiRes.usage.outputTokens === 4, "oai usage");

  // 2. Anthropic message
  const ant = new LlmClient({
    provider: "anthropic",
    apiKey: "ak-test-456",
    baseUrl: base,
    model: "claude-3-5-sonnet",
    system: "You are helpful.",
  });
  const antRes = await ant.messages({
    messages: [{ role: "user", content: "Hello" }],
  });
  assert(antRes.text === "Hello from Anthropic", "ant text: " + antRes.text);
  assert(antRes.stopReason === "end_turn", "ant stopReason");
  assert(antRes.usage.inputTokens === 12 && antRes.usage.outputTokens === 5, "ant usage");

  // 3. Structured typed output (OpenAI + Anthropic + error on invalid JSON)
  const reportSchema = schemaOf<WeatherReport>();
  assert(reportSchema.includes('"city"') && reportSchema.includes('"tempC"'), "schemaOf WeatherReport");

  const oaiStruct = await oai.structured<WeatherReport>({
    model: "gpt-4o",
    messages: [{ role: "user", content: "Weather in Lagos" }],
  });
  assert(oaiStruct.data.city === "Lagos", "oai struct city");
  assert(oaiStruct.data.tempC === 30, "oai struct tempC");
  assert(oaiStruct.data.sunny === true, "oai struct sunny");
  assert(oaiStruct.data.tags.length === 2 && oaiStruct.data.tags[0] === "warm", "oai struct tags");

  const antStruct = await ant.complete<WeatherReport>(
    { messages: [{ role: "user", content: "Weather in Tokyo" }] },
    "weather_report",
  );
  assert(antStruct.city === "Tokyo" && antStruct.tempC === 18 && antStruct.sunny === false, "ant struct");

  const badJsonClient = createClient({
    provider: "openai",
    baseUrl: base + "/badjson",
    model: "gpt-4o",
  });
  let badJsonCode = "";
  try {
    await badJsonClient.complete<WeatherReport>({
      messages: [{ role: "user", content: "bad" }],
    });
    assert(false, "expected invalid_json error");
  } catch (e) {
    if (e instanceof LlmError) badJsonCode = e.code;
  }
  assert(badJsonCode === "invalid_json", "expected invalid_json, got " + badJsonCode);

  // 4. Streaming with for await (OpenAI + Anthropic)
  let oaiStreamText = "";
  let oaiStreamTool = "";
  let oaiStreamDone = "";
  for await (const ev of oai.stream({
    messages: [{ role: "user", content: "Stream please" }],
  })) {
    if (ev.type === "text") {
      oaiStreamText = oaiStreamText + ev.text;
    } else if (ev.type === "tool_call") {
      oaiStreamTool = ev.call.id + ":" + ev.call.name + ":" + ev.call.arguments;
    } else if (ev.type === "done") {
      oaiStreamDone = ev.stopReason + ":" + String(ev.usage.inputTokens) + ":" + String(ev.usage.outputTokens);
    }
  }
  assert(oaiStreamText === "Hello world!", "oai stream text: " + oaiStreamText);
  assert(oaiStreamTool === 'call_s1:add:{"a":2,"b":5}', "oai stream tool: " + oaiStreamTool);
  assert(oaiStreamDone === "tool_calls:11:7", "oai stream done: " + oaiStreamDone);

  let antStreamText = "";
  let antStreamTool = "";
  let antStreamDone = "";
  for await (const ev of ant.stream({
    messages: [{ role: "user", content: "Stream please" }],
  })) {
    if (ev.type === "text") {
      antStreamText = antStreamText + ev.text;
    } else if (ev.type === "tool_call") {
      antStreamTool = ev.call.id + ":" + ev.call.name + ":" + ev.call.arguments;
    } else if (ev.type === "done") {
      antStreamDone = ev.stopReason + ":" + String(ev.usage.inputTokens) + ":" + String(ev.usage.outputTokens);
    }
  }
  assert(antStreamText === "Hi from Claude", "ant stream text: " + antStreamText);
  assert(antStreamTool === 'toolu_s1:add:{"a":10,"b":20}', "ant stream tool: " + antStreamTool);
  assert(antStreamDone === "tool_use:15:9", "ant stream done: " + antStreamDone);

  // 5. Tool definitions derived from Fish types + dispatch
  const schemaOnlyTool = tool<AddArgs>("add", "Adds two integers");
  assert(schemaOnlyTool.parameters.includes('"a"') && schemaOnlyTool.parameters.includes('"b"'), "tool schema");

  const addTool = defineTool<AddArgs, AddResult>(
    "add",
    "Adds two integers",
    async (args: AddArgs): Promise<AddResult> => ({ sum: args.a + args.b }),
  );
  const tools = [addTool];

  const oaiToolRes = await oai.message({
    messages: [{ role: "user", content: "What is 7 + 35?" }],
    tools: toolSchemas(tools),
    toolChoice: "auto",
  });
  assert(oaiToolRes.toolCalls.length === 1, "oai toolCalls len");
  assert(oaiToolRes.toolCalls[0]!.name === "add", "oai tool name");
  const oaiDispatched = await dispatchTool(tools, oaiToolRes.toolCalls[0]!);
  assert(oaiDispatched.role === "tool", "dispatched role");
  assert(oaiDispatched.toolCallId === "call_1", "dispatched id");
  assert(oaiDispatched.content === '{"sum":42}', "dispatched content: " + oaiDispatched.content);

  const antToolRes = await ant.message({
    messages: [{ role: "user", content: "What is 100 + 23?" }],
    tools: toolSchemas(tools),
    toolChoice: { name: "add" },
  });
  assert(antToolRes.text === "Computing...", "ant tool text");
  assert(antToolRes.toolCalls.length === 1, "ant toolCalls len");
  const antDispatched = await dispatchTool(tools, antToolRes.toolCalls[0]!);
  assert(antDispatched.toolCallId === "toolu_1", "ant dispatched id");
  assert(antDispatched.content === '{"sum":123}', "ant dispatched content: " + antDispatched.content);

  // Invalid tool args & unknown tool
  const badCall = { id: "c_bad", name: "add", arguments: '{"a":"not_an_int"}' };
  let invalidArgsCode = "";
  try {
    await dispatchTool(tools, badCall);
  } catch (e) {
    if (e instanceof LlmError) invalidArgsCode = e.code;
  }
  assert(invalidArgsCode === "invalid_tool_args", "invalid_tool_args: " + invalidArgsCode);

  const unkCall = { id: "c_unk", name: "nope", arguments: "{}" };
  let unknownToolCode = "";
  try {
    await dispatchTool(tools, unkCall);
  } catch (e) {
    if (e instanceof LlmError) unknownToolCode = e.code;
  }
  assert(unknownToolCode === "unknown_tool", "unknown_tool: " + unknownToolCode);

  // Multi-turn Anthropic tool call replay: valid JSON object arguments succeed,
  // malformed/injected arguments are rejected before sending.
  const replayRes = await ant.message({
    messages: [
      { role: "user", content: "What is 100 + 23?" },
      {
        role: "assistant",
        content: "Computing...",
        toolCalls: antToolRes.toolCalls.clone(),
      },
      antDispatched,
    ],
  });
  assert(replayRes.text === "Hello from Anthropic", "ant replay text: " + replayRes.text);

  let injectedErr = "";
  try {
    await ant.message({
      messages: [
        { role: "user", content: "Hi" },
        {
          role: "assistant",
          content: "",
          toolCalls: [
            {
              id: "toolu_bad",
              name: "add",
              arguments: '{"a":1},"injected":true',
            },
          ],
        },
      ],
    });
    assert(false, "expected invalid_json on injected toolCalls.arguments");
  } catch (e) {
    if (e instanceof LlmError) injectedErr = e.code + ":" + e.provider;
  }
  assert(injectedErr === "invalid_json:anthropic", "injectedErr: " + injectedErr);

  let badParamsErr = "";
  try {
    await oai.message({
      messages: [{ role: "user", content: "Hi" }],
      tools: [{ name: "bad", description: "bad", parameters: "not-json" }],
    });
    assert(false, "expected invalid_json on malformed tool parameters");
  } catch (e) {
    if (e instanceof LlmError) badParamsErr = e.code + ":" + e.provider;
  }
  assert(badParamsErr === "invalid_json:openai", "badParamsErr: " + badParamsErr);

  // 6. HTTP 4xx / 5xx error handling
  const err401 = createClient({ provider: "openai", baseUrl: base + "/err401", model: "gpt-4o" });
  let got401 = "";
  try {
    await err401.message({ messages: [{ role: "user", content: "hi" }] });
    assert(false, "expected 401");
  } catch (e) {
    if (e instanceof LlmError)
      got401 = String(e.status) + ":" + e.code + ":" + e.message + ":" + e.provider;
  }
  assert(got401 === "401:invalid_api_key:invalid api key:openai", "got401: " + got401);

  const err500 = createClient({ provider: "anthropic", baseUrl: base + "/err500", model: "claude-3-5-sonnet" });
  let got500 = "";
  try {
    await err500.message({ messages: [{ role: "user", content: "hi" }] });
    assert(false, "expected 500");
  } catch (e) {
    if (e instanceof LlmError)
      got500 = String(e.status) + ":" + e.code + ":" + e.message + ":" + e.provider;
  }
  assert(got500 === "500:overloaded_error:overloaded:anthropic", "got500: " + got500);

  const err502 = createClient({ provider: "openai", baseUrl: base + "/err502", model: "gpt-4o" });
  let got502 = "";
  try {
    await err502.message({ messages: [{ role: "user", content: "hi" }] });
    assert(false, "expected 502");
  } catch (e) {
    if (e instanceof LlmError)
      got502 = String(e.status) + ":" + e.message;
  }
  assert(got502 === "502:Bad Gateway", "got502: " + got502);

  // Verify captured request headers & bodies
  const auths = seen.auths.update((arr) => arr.clone());
  assert(auths[0] === "Bearer sk-test-123|||yes", "oai headers: " + auths[0]!);
  assert(auths[1] === "|ak-test-456|2023-06-01|", "ant headers: " + auths[1]!);

  const bodies = seen.bodies.update((arr) => arr.clone());
  assert(bodies[0]!.includes('"role":"system","content":"Be concise."'), "oai system message");
  assert(bodies[1]!.includes('"system":"You are helpful."'), "ant system field");
  assert(bodies[2]!.includes('"response_format":{"type":"json_schema"'), "oai structured response_format");
  assert(bodies[3]!.includes('"tool_choice":{"type":"tool","name":"weather_report"}'), "ant structured tool_choice");
  let sawReplay = false;
  for (const b of bodies) {
    if (b.includes('"type":"tool_use"') && b.includes('"type":"tool_result"')) sawReplay = true;
  }
  assert(sawReplay, "expected Anthropic tool_use + tool_result replay body");

  stopper.abort();
  await server.finished;
  console.log("ALL_OK");
}
`;
    const out = runCompiled("std_llm_e2e", src);
    same(out.trim(), "ALL_OK", "std_llm_e2e stdout");
  },
  { timeout: 180_000 },
);
