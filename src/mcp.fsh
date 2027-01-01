// `fishc mcp`: the compiler as a Model Context Protocol server over stdio, for coding agents.
// Messages are JSON-RPC, one per line each way. Each tool answers with what the command of its
// name computes: `fishc check`'s diagnostics as `fishc build --json` writes them, `fishc type`,
// `fishc explain-borrows`, `fishc survey --json` and `fishc fix`.
import { existsSync, readFileSync, realpathSync, statSync } from "std:fs";
import { dirname, relative, resolve } from "std:path";
import { VERSION } from "./commands.fsh";
import { CompileError, diagnosticsJson, formatError } from "./diag.fsh";
import { functionsIn, lineRange } from "./explain.fsh";
import { displayFixPath, fixProgram } from "./fix.fsh";
import { rewrite } from "./fmt.fsh";
import { explainChecked, typeAt } from "./lsp.fsh";
import { findManifest } from "./manifest.fsh";
import { cachedSession } from "./mathlib.fsh";
import { parse } from "./parser.fsh";
import { Queries } from "./queries.fsh";
import { sources, survey } from "./survey.fsh";

// The protocol versions served, newest first: a client asking for one of them gets it, and any
// other client the newest, as the protocol's version negotiation says. The tools use nothing the
// older versions lack.
const VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

const NAMES = ["check", "type", "explain_borrows", "survey", "fix"];

type Args = {
  file?: string;
  line?: i64;
  column?: i64;
  function?: string;
  lines?: string;
  format?: string;
  dir?: string;
  write?: boolean;
};
type Params = { protocolVersion?: string; name?: string; arguments?: Args };
type Message = { id?: i64 | string | null; method?: string; params?: Params };
type Reply = { result: string } | { code: i64; message: string };
// A tool's text, and whether it is the reason the tool couldn't do what it was asked.
type Answer = { text: string; error: boolean };

function property(name: string, type: string, description: string): string {
  return `${JSON.stringify(name)}:{"type":${JSON.stringify(type)},"description":${JSON.stringify(description)}}`;
}

function tool(
  name: string,
  title: string,
  description: string,
  properties: string[],
  required: string[],
  readOnly: boolean,
): string {
  const schema = `{"type":"object","properties":{${properties.join(",")}},"required":${JSON.stringify(required)}}`;
  return `{"name":${JSON.stringify(name)},"title":${JSON.stringify(title)},"description":${JSON.stringify(description)},"inputSchema":${schema},"annotations":{"readOnlyHint":${readOnly ? "true" : "false"},"openWorldHint":false}}`;
}

// `tools/list`'s result.
function tools(): string {
  const file = property(
    "file",
    "string",
    "The .fsh file, relative to the directory fishc mcp runs in or absolute",
  );
  const list = [
    tool(
      "check",
      "Check a Fish program",
      "Checks a Fish program without building it, from the .fsh file given, and gives its errors, or its warnings when it checks, as JSON: {version, diagnostics: [{severity, code, message, file, line, column, endLine, endColumn, note?}]}, lines and columns counting from 1. `fishc explain <code>` explains a code.",
      [file],
      ["file"],
      true,
    ),
    tool(
      "type",
      "Type at a position",
      "The type of the expression at a line and column of a .fsh file, then where the name there is declared, as `fishc type` prints them. The file is checked as an editor checks it.",
      [
        file,
        property("line", "integer", "The line, from 1"),
        property(
          "column",
          "integer",
          "The column, from 1, in UTF-16 code units",
        ),
      ],
      ["file", "line", "column"],
      true,
    ),
    tool(
      "explain_borrows",
      "Explain ownership",
      "Where ownership moves, lends and drops values in a .fsh file, written under each line, as `fishc explain-borrows` prints it. Give `function` or `lines` to explain only part of the file. When the check stops on anything but an ownership error, that error is the answer instead.",
      [
        file,
        property("function", "string", "Only this function's lines"),
        property(
          "lines",
          "string",
          "Only these lines: one, as 12, or a range, as 3-7",
        ),
        property("format", "string", "text (the default) or json"),
      ],
      ["file"],
      true,
    ),
    tool(
      "survey",
      "Survey a TypeScript project",
      "How much of a TypeScript project ports to Fish, as `fishc survey --json` reports it: its grade, the files and lines read, each TypeScript feature and Node built-in it uses with whether Fish has it, and its dependencies.",
      [property("dir", "string", "The project's directory")],
      ["dir"],
      true,
    ),
    tool(
      "fix",
      "Fix ownership errors",
      "Applies the fixes the compiler suggests for borrow, move and mutability errors in a Fish program, each kept only when a fresh check of the result accepts it, as `fishc fix` does, and lists them with the errors left. Writes the files only when `write` is true; otherwise says what it would fix.",
      [file, property("write", "boolean", "Write the fixed files")],
      ["file"],
      false,
    ),
  ];
  return `{"tools":[${list.join(",")}]}`;
}

function ok(text: string): Answer {
  return { text, error: false };
}

function refused(text: string): Answer {
  return { text, error: true };
}

// The .fsh file `args` names, from `cwd`, with its text, or why it can't be read.
function source(
  args: Ref<Args>,
  cwd: string,
): { path: string; src: string } | string {
  const given = args.file;
  if (given === undefined) return "give 'file', the path of a .fsh file";
  const path = resolve(cwd, given!);
  try {
    if (!existsSync(path) || !statSync(path).isFile())
      return `'${given!}' isn't a file`;
    return { path, src: readFileSync(path, "utf8") };
  } catch (e) {
    return `can't read '${given!}': ${(e as { message: string }).message}`;
  }
}

/** @throws {Error | IoError} */
function check(args: Ref<Args>, cwd: string): Answer {
  const read = source(args, cwd);
  if (typeof read === "string") return refused(read);
  const shown = relative(cwd, read.path);
  let looked: string[] = [];
  try {
    const made = new Queries(
      read.path,
      undefined,
      new Map<string, string>(),
      true,
    ).checked(cachedSession(), looked, undefined);
    return ok(
      diagnosticsJson(made.checked.warnings, "warning", shown, read.src),
    );
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    return ok(diagnosticsJson([e], "error", shown, read.src));
  }
}

/** @throws {Error | IoError | TypeError} */
function typed(args: Ref<Args>, cwd: string): Answer {
  const read = source(args, cwd);
  if (typeof read === "string") return refused(read);
  const line = args.line ?? 0;
  const column = args.column ?? 0;
  if (line < 1 || column < 1)
    return refused("give 'line' and 'column', each counting from 1");
  const shown = relative(cwd, read.path);
  try {
    const out = typeAt(
      cachedSession(),
      read.path,
      read.src,
      line as usize,
      column as usize,
      cwd,
    );
    return out === ""
      ? refused(`nothing at ${shown}:${line}:${column} has a type`)
      : ok(out);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    return refused(formatError(e, shown, read.src));
  }
}

/** @throws {Error | IoError} */
function explained(args: Ref<Args>, cwd: string): Answer {
  const read = source(args, cwd);
  if (typeof read === "string") return refused(read);
  const shown = relative(cwd, read.path);
  const format = args.format ?? "text";
  if (format !== "text" && format !== "json")
    return refused(`'format' is text or json, not '${format}'`);
  if (args.function !== undefined && args.lines !== undefined)
    return refused("give 'function' or 'lines', not both");
  let range: { start: usize; end: usize } | undefined = undefined;
  if (args.lines !== undefined) {
    const parts = /^(\d+)(?:-(\d+))?$/.exec(args.lines!);
    if (parts === null)
      return refused(
        `'${args.lines!}' isn't a line or a range of lines; give one as 12 or 3-7`,
      );
    const first = (parseInt(parts![1]!) ?? 0) as usize;
    const found = lineRange(
      read.src,
      first,
      parts![2] === undefined ? first : ((parseInt(parts![2]!) ?? 0) as usize),
    );
    if (typeof found === "string") return refused(found);
    else range = found;
  }
  try {
    if (args.function !== undefined) {
      const name = args.function!;
      const functions = functionsIn(parse(read.src, { last: 0 }));
      const found = functions.find((f) => f.name === name);
      if (found === undefined)
        return refused(
          `'${shown}' has no function '${name}'; it has ${functions.length === 0 ? "none" : functions.map((f) => f.name).join(", ")}`,
        );
      range = { start: found!.start, end: found!.end };
    }
    const made = explainChecked(
      cachedSession(),
      read.path,
      shown,
      read.src,
      new Map<string, string>(),
      range,
      format === "json" ? "json" : "text",
    );
    return made.error !== undefined
      ? refused(formatError(made.error!, shown, read.src))
      : ok(made.text);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    return refused(formatError(e, shown, read.src));
  }
}

/** @throws {Error | IoError} */
function surveyed(args: Ref<Args>, cwd: string): Answer {
  const given = args.dir;
  if (given === undefined)
    return refused("give 'dir', the directory of a TypeScript project");
  const dir = resolve(cwd, given!);
  if (!existsSync(dir) || !statSync(dir).isDirectory())
    return refused(`'${given!}' isn't a directory`);
  if (sources(dir).length === 0)
    return refused(
      `'${given!}' holds no TypeScript files (.ts, .tsx or .mts, outside node_modules)`,
    );
  return ok(JSON.stringify(survey(dir, [], true)));
}

/** @throws {Error | IoError} */
function fixed(args: Ref<Args>, cwd: string): Answer {
  const read = source(args, cwd);
  if (typeof read === "string") return refused(read);
  const manifest = findManifest(dirname(read.path));
  const report = fixProgram(
    read.path,
    manifest,
    manifest === undefined ? dirname(read.path) : dirname(manifest!),
  );
  const write = args.write === true;
  let out: string[] = [];
  let unwritten = new Set<string>();
  if (write) {
    for (const [path, text] of report.edited) {
      const failed = rewrite(
        path,
        text,
        Buffer.from(report.originals.get(path) ?? ""),
      );
      if (failed !== undefined) {
        out.push(`can't write '${displayFixPath(path, cwd)}': ${failed!}`);
        unwritten.add(path);
      }
    }
  }
  for (const a of report.applied)
    if (!unwritten.has(a.file))
      out.push(
        `${write ? "fixed" : "would fix"} [${a.kind}] ${displayFixPath(a.file, cwd)}:${a.line}: ${a.message}`,
      );
  for (const s of report.skipped)
    out.push(
      `skipped [${s.kind}] ${displayFixPath(s.file, cwd)}:${s.line}: ${s.message}`,
    );
  const entry = realpathSync(read.path);
  const text =
    report.edited.get(entry) ?? report.originals.get(entry) ?? read.src;
  for (const e of report.remaining)
    out.push(formatError(e, displayFixPath(entry, cwd), text));
  if (out.length === 0) out.push("nothing to fix");
  return { text: out.join("\n"), error: unwritten.size > 0 };
}

// The tool `name` run with `args`, or undefined when there is no such tool. A tool that fails
// answers with why, so the agent reads it as it would read any other answer.
function called(
  name: string,
  args: Ref<Args>,
  cwd: string,
): Answer | undefined {
  try {
    if (name === "check") return check(args, cwd);
    if (name === "type") return typed(args, cwd);
    if (name === "explain_borrows") return explained(args, cwd);
    if (name === "survey") return surveyed(args, cwd);
    if (name === "fix") return fixed(args, cwd);
  } catch (e) {
    return refused(
      `fishc couldn't run '${name}': ${(e as { message: string }).message}`,
    );
  }
  return undefined;
}

function request(method: string, params: Ref<Params>, cwd: string): Reply {
  if (method === "initialize") {
    const asked = params.protocolVersion ?? "";
    const version = VERSIONS.includes(asked) ? asked : VERSIONS[0]!;
    return {
      result: `{"protocolVersion":${JSON.stringify(version)},"capabilities":{"tools":{}},"serverInfo":{"name":"fishc","version":${JSON.stringify(VERSION)}}}`,
    };
  }
  if (method === "ping") return { result: "{}" };
  if (method === "tools/list") return { result: tools() };
  if (method === "tools/call") {
    const name = params.name ?? "";
    const given: Ref<Args | undefined> = params.arguments;
    const none: Args = {};
    const answer =
      given === undefined ? called(name, none, cwd) : called(name, given!, cwd);
    if (answer === undefined)
      return {
        code: -32602,
        message: `'${name}' isn't a tool; the tools are ${NAMES.join(", ")}`,
      };
    return {
      result: JSON.stringify({
        content: [{ type: "text", text: answer!.text }],
        isError: answer!.error,
      }),
    };
  }
  return { code: -32601, message: `'${method}' isn't supported` };
}

function send(body: string) {
  process.stdout.write(`${body}\n`);
}

// Answers one message; a notification, such as `notifications/initialized`, needs nothing.
function receive(body: string, cwd: string) {
  let message: Message | undefined;
  try {
    message = JSON.parse<Message>(body);
  } catch (e) {
    send(
      `{"jsonrpc":"2.0","id":null,"error":${JSON.stringify({ code: -32700, message: (e as { message: string }).message })}}`,
    );
    return;
  }
  const got = message!;
  const method = got.method;
  if (method === undefined || got.id === undefined) return;
  const id = JSON.stringify(got.id);
  const none: Params = {};
  const params = got.params ?? none;
  const reply = request(method, params, cwd);
  if ("result" in reply)
    send(`{"jsonrpc":"2.0","id":${id},"result":${reply.result}}`);
  else
    send(
      `{"jsonrpc":"2.0","id":${id},"error":${JSON.stringify({ code: reply.code, message: reply.message })}}`,
    );
}

// Serves the protocol over stdin and stdout until input ends. Paths in tool arguments are read
// from the directory it runs in. Processes stdin JSON-RPC requests sequentially.
@allow("blocking")
export async function serveMcp(): Promise<void> {
  const cwd = process.cwd();
  let pending: Buffer = Buffer.alloc(0);
  for await (const chunk of process.stdin) {
    const buffer = Buffer.concat([pending, chunk]);
    let at: usize = 0;
    for (let i: usize = 0; i < buffer.length; i++) {
      if (buffer[i] !== 10) continue;
      const line = new TextDecoder()
        .decode(buffer.slice(at as i64, i as i64))
        .trim();
      if (line !== "") receive(line, cwd);
      at = i + 1;
    }
    pending = buffer.slice(at as i64);
  }
  const last = new TextDecoder().decode(pending).trim();
  if (last !== "") receive(last, cwd);
  process.exit(0);
}
