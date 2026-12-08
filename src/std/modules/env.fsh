// Typed configuration from the environment: loadEnv<T>() reads each of T's fields from the
// variable of the same name, the process's own first and then .env's in the working directory.
import { readFileSyncText } from "std:fs";

// dotenv 16's line pattern: `export` and `KEY: value` allowed, a quoted value may span lines,
// an unquoted one ends at a comment.
const LINE = /(?:^|^)\s*(?:export\s+)?([\w.-]+)(?:\s*=\s*?|:\s+?)(\s*'(?:\\'|[^'])*'|\s*"(?:\\"|[^"])*"|\s*`(?:\\`|[^`])*`|[^#\r\n]+)?\s*(?:#.*)?(?:$|$)/gm;

// A .env file's variables as dotenv reads them; a later line wins, and lines it can't read are skipped.
export function parseDotenv(text: string): Map<string, string> {
  let out = new Map<string, string>();
  for (const m of text.replace(/\r\n?/g, "\n").matchAll(LINE)) {
    let value = (m[2] ?? "").trim();
    const quote = value.length >= 2 ? value.charAt(0) : "";
    if ((quote === "'" || quote === "\"" || quote === "`") && value.endsWith(quote)) {
      value = value.slice(1, -1);
      if (quote === "\"") value = value.replaceAll("\\n", "\n").replaceAll("\\r", "\r");
    }
    out.set(m[1]!, value);
  }
  return out;
}

// A field of loadEnv<T>()'s type as the checker gives it: its variable, what it reads as
// ("string", "boolean", "integer" or "float"), whether it may be unset, and an integer's range.
type EnvSpec = { name: string; kind: string; optional: boolean; min: i64; max: i64 };

// The variables loadEnv<T>() reads: the process's, then the .env file's.
export class EnvValues {
  file: Map<string, string>;

  constructor(file: Map<string, string>) {
    this.file = file;
  }

  text(name: string): string | null {
    return process.env[name] ?? this.file.get(name) ?? null;
  }

  integer(name: string): i64 | null {
    const t = this.text(name);
    return t !== null && /^[+-]?[0-9]+$/.test(t) ? parseInt(t) : null;
  }

  float(name: string): f64 | null {
    const t = this.text(name);
    if (t === null || t.trim() === "") return null;
    const n = Number(t);
    return n === null || Number.isNaN(n!) ? null : n;
  }

  flag(name: string): boolean | null {
    const t = this.text(name);
    if (t === null) return null;
    const lower = t.toLowerCase();
    if (lower === "true" || lower === "1" || lower === "yes" || lower === "on") return true;
    if (lower === "false" || lower === "0" || lower === "no" || lower === "off") return false;
    return null;
  }
}

// What's wrong with each variable the specs read, one line each, in the specs' order.
export function envProblems(specs: Ref<EnvSpec[]>, values: Ref<EnvValues>): string[] {
  let out: string[] = [];
  for (const s of specs) {
    const given = values.text(s.name);
    if (given === null) {
      if (!s.optional) out.push(s.name + ": missing");
      continue;
    }
    const shown = JSON.stringify(given);
    if (s.kind === "boolean" && values.flag(s.name) === null) out.push(s.name + ": expected true or false, got " + shown);
    if (s.kind === "float" && values.float(s.name) === null) out.push(s.name + ": expected a number, got " + shown);
    if (s.kind === "integer") {
      const n = values.integer(s.name);
      if (n === null || n! < s.min || n! > s.max) out.push(s.name + ": expected an integer from " + String(s.min) + " to " + String(s.max) + ", got " + shown);
    }
  }
  return out;
}

// The .env file in the working directory, or nothing when there is none or it can't be read.
function dotenvFile(): Map<string, string> {
  try {
    return parseDotenv(readFileSyncText(".env"));
  } catch (e) {
    return new Map<string, string>();
  }
}

// What loadEnv<T>() is rewritten to: every bad variable on stderr and exit code 1, or T built.
// Blocking, as it reads .env: an async main may call it, as it runs before any other task.
@blocking
function __loadEnv<V>(specs: EnvSpec[], build: (v: Ref<EnvValues>) => V): V {
  const values = new EnvValues(dotenvFile());
  const problems = envProblems(specs, values);
  if (problems.length > 0) {
    console.error("error: invalid environment\n  " + problems.join("\n  "));
    process.exit(1);
  }
  return build(values);
}

// T read from the environment. The checker rewrites each call, so this body never runs.
export function loadEnv<T>(): T {
  assert(false, "loadEnv<T>() is rewritten while compiling");
  while (true) {}
}
