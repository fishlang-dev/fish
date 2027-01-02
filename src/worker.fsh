// Long-lived batch-worker JSON-lines protocol for `fishc worker` and `fishc build --batch`.
// Reads one JSON request per line on stdin and writes one JSON response per line on stdout,
// keeping parsed std sections and runtime object digests warm across sequential compilations
// while resetting all per-program state between requests.
import { readSync } from "std:fs";
import type { BuildFlag } from "./compilation.fsh";

// One build, check, parse, ping, or quit request sent over stdin as a single JSON line.
export type WorkerRequest = {
  id: string;
  command: string;
  file: string;
  cwd?: string;
  out?: string;
  emitLlvm?: boolean;
  release?: boolean;
  overflowChecks?: boolean;
  panic?: string;
  allErrors?: boolean;
  noCache?: boolean;
  target?: string;
  sysroot?: string;
  links?: string[];
  flags?: string[];
  runtimeUnits?: string[];
  leaks?: boolean;
  sim?: boolean;
  debug?: boolean;
  locked?: boolean;
  offline?: boolean;
  colour?: boolean;
  errorFormat?: string;
  explain?: boolean;
  denyWarnings?: boolean;
  env?: Record<string, string>;
};

// One response written over stdout as a single JSON line.
export type WorkerResponse = {
  id: string;
  exitCode: i64;
  stdout: string;
  stderr: string;
  reached?: string[];
};

export type ParsedWorkerRequest = {
  ok: boolean;
  request?: WorkerRequest;
  error: string;
};

export type ParsedWorkerFlags = {
  ok: boolean;
  flags: BuildFlag[];
  error: string;
};

const VALID_WORKER_COMMANDS = ["build", "check", "parse", "ping", "quit"];

// Parses one JSON-lines request, returning a structured error instead of throwing on bad input.
export function parseWorkerRequest(line: string): ParsedWorkerRequest {
  const trimmed = line.trim();
  if (trimmed === "") return { ok: false, error: "empty worker request" };
  try {
    const req = JSON.parse<WorkerRequest>(trimmed);
    if (!VALID_WORKER_COMMANDS.includes(req.command))
      return {
        ok: false,
        error: `unknown worker command '${req.command}'; expected one of ${VALID_WORKER_COMMANDS.join(", ")}`,
      };
    if (
      (req.command === "build" ||
        req.command === "check" ||
        req.command === "parse") &&
      req.file.trim() === ""
    )
      return {
        ok: false,
        error: `worker command '${req.command}' requires a non-empty 'file' path`,
      };
    if (
      req.panic !== undefined &&
      req.panic !== "" &&
      req.panic !== "unwind" &&
      req.panic !== "abort"
    )
      return {
        ok: false,
        error: `worker panic mode must be 'unwind' or 'abort', not '${req.panic!}'`,
      };
    if (
      req.errorFormat !== undefined &&
      req.errorFormat !== "" &&
      req.errorFormat !== "human" &&
      req.errorFormat !== "github"
    )
      return {
        ok: false,
        error: `worker errorFormat must be 'human' or 'github', not '${req.errorFormat!}'`,
      };
    return { ok: true, request: req, error: "" };
  } catch (e) {
    return {
      ok: false,
      error: `invalid worker request JSON: ${(e as { message: string }).message}`,
    };
  }
}

// Formats a worker response as a single newline-terminated JSON line.
export function formatWorkerResponse(resp: Ref<WorkerResponse>): string {
  return `${JSON.stringify(resp)}\n`;
}

// Parses a single JSON line from a worker's stdout, or returns undefined if malformed.
export function parseWorkerResponse(line: string): WorkerResponse | undefined {
  const trimmed = line.trim();
  if (trimmed === "") return undefined;
  try {
    return JSON.parse<WorkerResponse>(trimmed);
  } catch (_e) {
    return undefined;
  }
}

// Formats a worker request as a single newline-terminated JSON line.
export function formatWorkerRequest(req: Ref<WorkerRequest>): string {
  return `${JSON.stringify(req)}\n`;
}

// Parses `--flag name` or `--flag name=value` strings without calling process.exit.
export function parseWorkerBuildFlags(
  given: Ref<string[]>,
): ParsedWorkerFlags {
  let flags: BuildFlag[] = [];
  for (const raw of given) {
    const eq = raw.indexOf("=");
    const name = eq < 0 ? raw : raw.slice(0, eq);
    const value: string | null = eq < 0 ? null : raw.slice(eq + 1);
    if (name === "" || !/^[A-Za-z_][A-Za-z0-9_-]*$/.test(name))
      return {
        ok: false,
        flags: [],
        error: `invalid --flag name '${name}'`,
      };
    let replaced = false;
    for (let i: usize = 0; i < flags.length; i++) {
      if (flags[i]!.name === name) {
        flags[i] = { name, value };
        replaced = true;
        break;
      }
    }
    if (!replaced) flags.push({ name, value });
  }
  return { ok: true, flags, error: "" };
}

// Buffered line reader for file descriptor 0 (stdin), returning undefined on EOF.
export class StdinLineReader {
  #buf: u8[];
  #eof: boolean;

  constructor() {
    this.#buf = [];
    this.#eof = false;
  }

  readLine(this: Mut<this>): string | undefined {
    const decoder = new TextDecoder();
    let chunk = new Uint8Array(4096);
    while (true) {
      let nl: i64 = -1;
      for (let i: usize = 0; i < this.#buf.length; i++) {
        if (this.#buf[i]! === 10) {
          nl = i as i64;
          break;
        }
      }
      if (nl >= 0) {
        let end = nl as usize;
        if (end > 0 && this.#buf[end - 1]! === 13) end = end - 1;
        let lineBytes: u8[] = [];
        for (let i: usize = 0; i < end; i++) lineBytes.push(this.#buf[i]!);
        let rest: u8[] = [];
        for (let i: usize = (nl as usize) + 1; i < this.#buf.length; i++)
          rest.push(this.#buf[i]!);
        this.#buf = rest;
        return decoder.decode(lineBytes);
      }
      if (this.#eof) {
        if (this.#buf.length === 0) return undefined;
        let end = this.#buf.length;
        if (end > 0 && this.#buf[end - 1]! === 13) end = end - 1;
        let lineBytes: u8[] = [];
        for (let i: usize = 0; i < end; i++) lineBytes.push(this.#buf[i]!);
        this.#buf = [];
        return decoder.decode(lineBytes);
      }
      let n: i64;
      try {
        n = readSync(0, chunk, 0, 4096, null);
      } catch (_e) {
        n = 0;
      }
      if (n <= 0) {
        this.#eof = true;
      } else {
        for (let i: usize = 0; i < (n as usize); i++)
          this.#buf.push(chunk[i]!);
      }
    }
  }
}
