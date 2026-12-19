// `fishc mock`: a deterministic mock HTTP server for a program's typed routes or an OpenAPI
// document. The server is a Fish program of its own, below as text, built once per fishc through the
// script cache and run with the document's path, the port and the seed; it validates each request
// against the document and answers with JSON its response schema accepts.
import { createHash } from "std:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { cacheDir } from "./target.fsh";

// The server's source. It holds no backtick, backslash or dollar-brace, so it is kept here as written.
const SERVER = `// The mock server 'fishc mock' runs: an OpenAPI 3.1 document's routes answered with JSON made up
// from their response schemas, after the path, the required query parameters and the JSON body
// are checked against the document. The same seed, method and path give the same answer.
//   server <document.json> <port> <seed>
import { readFileSync } from "std:fs";

// A linear congruential generator over 31 bits, small enough that no step overflows an i64.
type Rng = { state: i64 };

function next(r: Mut<Rng>): i64 {
  r.state = (r.state * 1103515245 + 12345) % 2147483648;
  return r.state >> 8;
}

function pick(r: Mut<Rng>, n: usize): usize {
  return (next(r) % (n as i64)) as usize;
}

// FNV-1a over a string's UTF-16 units, kept to 32 bits.
function hashed(text: string): i64 {
  let h: i64 = 2166136261;
  for (let i: usize = 0; i < text.length; i++) h = ((h ^ (text.charCodeAt(i) as i64)) * 16777619) % 4294967296;
  return h;
}

function member(v: Ref<Json>, key: string): Ref<Json> | undefined {
  if (!(v instanceof Map)) return undefined;
  for (const [k, x] of v) if (k === key) return x;
  return undefined;
}

function textOf(v: Ref<Json> | undefined): string | undefined {
  if (v !== undefined && typeof v === "string") return String(v);
  return undefined;
}

function isTrue(v: Ref<Json> | undefined): boolean {
  return v !== undefined && typeof v === "boolean" && v;
}

function numberOf(v: Ref<Json> | undefined): f64 | undefined {
  if (v !== undefined && typeof v === "number") return v;
  return undefined;
}

// The schema a '#/components/schemas/<name>' reference names.
function component(doc: Ref<Json>, ref: string): Ref<Json> | undefined {
  const prefix = "#/components/schemas/";
  if (!ref.startsWith(prefix)) return undefined;
  const all = member(doc, "components");
  if (all === undefined) return undefined;
  const schemas = member(all, "schemas");
  if (schemas === undefined) return undefined;
  return member(schemas, ref.slice(prefix.length as i64));
}

// The JSON types a schema allows, as its 'type' names them or its keywords imply; none for any.
function typesOf(schema: Ref<Json>): string[] {
  const named = member(schema, "type");
  let out: string[] = [];
  if (named !== undefined && typeof named === "string") out.push(String(named));
  else if (named !== undefined && Array.isArray(named)) {
    for (const t of named) if (typeof t === "string") out.push(String(t));
  } else if (member(schema, "properties") !== undefined || member(schema, "additionalProperties") !== undefined) out.push("object");
  else if (member(schema, "items") !== undefined || member(schema, "prefixItems") !== undefined) out.push("array");
  return out;
}

function two(n: i64): string {
  return n < 10 ? "0" + String(n) : String(n);
}

function madeString(schema: Ref<Json>, r: Mut<Rng>): string {
  const format = textOf(member(schema, "format")) ?? "";
  const n = next(r) % 10000;
  let s = "string-" + String(n);
  if (format === "date-time") s = "2026-01-" + two(1 + (n % 28)) + "T" + two(n % 24) + ":" + two(n % 60) + ":00Z";
  else if (format === "date") s = "2026-01-" + two(1 + (n % 28));
  else if (format === "email") s = "user" + String(n) + "@example.com";
  else if (format === "uri" || format === "url") s = "https://example.com/" + String(n);
  else if (format === "uuid") {
    const digits = "0123456789abcdef";
    s = "";
    for (let i = 0; i < 32; i++) {
      if (i === 8 || i === 12 || i === 16 || i === 20) s += "-";
      s += digits.charAt(next(r) % 16);
    }
  }
  const least = numberOf(member(schema, "minLength"));
  const most = numberOf(member(schema, "maxLength"));
  while (least !== undefined && (s.length as f64) < least!) s += "x";
  if (most !== undefined && (s.length as f64) > most!) s = s.slice(0, most! as i64);
  return JSON.stringify(s);
}

function madeNumber(schema: Ref<Json>, r: Mut<Rng>, integer: boolean): string {
  const low = numberOf(member(schema, "minimum")) ?? 0.0;
  const high = numberOf(member(schema, "maximum")) ?? low + 1000.0;
  const span = Math.floor(high - low) as i64;
  const whole = Math.ceil(low) as i64 + (span > 0 ? next(r) % (span + 1) : 0);
  if (integer || span <= 0) return String(whole > (Math.floor(high) as i64) ? Math.floor(high) as i64 : whole);
  return String((whole as f64) + ((next(r) % 100) as f64) / 100.0 > high ? high : (whole as f64) + ((next(r) % 100) as f64) / 100.0);
}

// JSON text that 'schema' accepts, made up from 'r'. Past a depth, as a type holding itself
// reaches, it gives null.
function made(doc: Ref<Json>, schema: Ref<Json>, r: Mut<Rng>, depth: i64): string {
  if (depth > 12 || !(schema instanceof Map)) return "null";
  const ref = textOf(member(schema, "$ref"));
  if (ref !== undefined) {
    const target = component(doc, ref!);
    return target === undefined ? "null" : made(doc, target, r, depth + 1);
  }
  const constant = member(schema, "const");
  if (constant !== undefined) return JSON.stringify(constant);
  const values = member(schema, "enum");
  if (values !== undefined && Array.isArray(values) && values.length > 0) return JSON.stringify(values[pick(r, values.length)]!);
  for (const key of ["anyOf", "oneOf", "allOf"]) {
    const options = member(schema, key);
    // ponytail: allOf takes its first member; merge the members when documents use it for more than one object.
    if (options !== undefined && Array.isArray(options) && options.length > 0) return made(doc, options[key === "allOf" ? 0 : pick(r, options.length)]!, r, depth + 1);
  }
  const types = typesOf(schema);
  let kind = types.length === 0 ? "null" : types[0]!;
  for (const t of types) if (kind === "null" && t !== "null") kind = t;
  if (kind === "boolean") return next(r) % 2 === 0 ? "true" : "false";
  if (kind === "integer" || kind === "number") return madeNumber(schema, r, kind === "integer");
  if (kind === "string") return madeString(schema, r);
  if (kind === "array") {
    let items: string[] = [];
    const prefix = member(schema, "prefixItems");
    if (prefix !== undefined && Array.isArray(prefix)) for (const p of prefix) items.push(made(doc, p, r, depth + 1));
    const rest = member(schema, "items");
    const least = numberOf(member(schema, "minItems")) ?? 0.0;
    const most = numberOf(member(schema, "maxItems")) ?? least + 3.0;
    if (rest !== undefined && rest instanceof Map) {
      const count = Math.max(least, Math.min(most, ((items.length as i64) + (next(r) % 3) + 1) as f64));
      while ((items.length as f64) < count) items.push(made(doc, rest, r, depth + 1));
    }
    return "[" + items.join(",") + "]";
  }
  if (kind === "object") {
    let fields: string[] = [];
    const properties = member(schema, "properties");
    if (properties !== undefined && properties instanceof Map) for (const [k, p] of properties) fields.push(JSON.stringify(k) + ":" + made(doc, p, r, depth + 1));
    const extra = member(schema, "additionalProperties");
    if (fields.length === 0 && extra !== undefined && extra instanceof Map) for (let i = 1; i <= 2; i++) fields.push(JSON.stringify("key" + String(i)) + ":" + made(doc, extra, r, depth + 1));
    return "{" + fields.join(",") + "}";
  }
  return "null";
}

// The JSON type of a value, 'integer' for a whole number.
function kindOf(v: Ref<Json>): string {
  if (v === null) return "null";
  if (typeof v === "boolean") return "boolean";
  if (typeof v === "number") return v === Math.floor(v) ? "integer" : "number";
  if (typeof v === "string") return "string";
  if (Array.isArray(v)) return "array";
  return "object";
}

// Why 'value' doesn't fit 'schema', naming where in the body as 'at', or "" when it fits.
function wrong(doc: Ref<Json>, schema: Ref<Json>, value: Ref<Json>, at: string, depth: i64): string {
  if (depth > 32) return "";
  if (!(schema instanceof Map)) return schema === false ? at + ": no value is allowed here" : "";
  const ref = textOf(member(schema, "$ref"));
  if (ref !== undefined) {
    const target = component(doc, ref!);
    return target === undefined ? "" : wrong(doc, target, value, at, depth + 1);
  }
  const constant = member(schema, "const");
  if (constant !== undefined) return JSON.stringify(constant) === JSON.stringify(value) ? "" : at + ": expected " + JSON.stringify(constant);
  const values = member(schema, "enum");
  if (values !== undefined && Array.isArray(values)) {
    for (const v of values) if (JSON.stringify(v) === JSON.stringify(value)) return "";
    let listed: string[] = [];
    for (const v of values) listed.push(JSON.stringify(v));
    return at + ": expected one of " + listed.join(", ");
  }
  for (const key of ["anyOf", "oneOf"]) {
    const options = member(schema, key);
    if (options === undefined || !Array.isArray(options)) continue;
    let first = "";
    for (const o of options) {
      const why = wrong(doc, o, value, at, depth + 1);
      if (why === "") return "";
      if (first === "") first = why;
    }
    return first;
  }
  const all = member(schema, "allOf");
  if (all !== undefined && Array.isArray(all)) {
    for (const o of all) {
      const why = wrong(doc, o, value, at, depth + 1);
      if (why !== "") return why;
    }
  }
  const types = typesOf(schema);
  const kind = kindOf(value);
  if (types.length > 0 && !types.includes(kind) && !(kind === "integer" && types.includes("number"))) return at + ": expected " + types.join(" or ") + ", got " + kind;
  if (value instanceof Map) {
    const required = member(schema, "required");
    if (required !== undefined && Array.isArray(required)) {
      for (const name of required) if (typeof name === "string" && member(value, String(name)) === undefined) return at + "." + String(name) + ": required, and missing";
    }
    const properties = member(schema, "properties");
    const extra = member(schema, "additionalProperties");
    for (const [k, v] of value) {
      const own = properties === undefined ? undefined : member(properties, k);
      if (own !== undefined) {
        const why = wrong(doc, own, v, at + "." + k, depth + 1);
        if (why !== "") return why;
      } else if (extra !== undefined) {
        const why = wrong(doc, extra, v, at + "." + k, depth + 1);
        if (why !== "") return why;
      }
    }
  }
  if (Array.isArray(value)) {
    const prefix = member(schema, "prefixItems");
    let held: usize = 0;
    if (prefix !== undefined && Array.isArray(prefix)) held = prefix.length;
    const least = numberOf(member(schema, "minItems"));
    const most = numberOf(member(schema, "maxItems"));
    if (least !== undefined && (value.length as f64) < least!) return at + ": expected at least " + String(least!) + " items";
    if (most !== undefined && (value.length as f64) > most!) return at + ": expected at most " + String(most!) + " items";
    const rest = member(schema, "items");
    for (let i: usize = 0; i < value.length; i++) {
      const place = at + "[" + String(i) + "]";
      let why = "";
      if (prefix !== undefined && Array.isArray(prefix) && i < held) why = wrong(doc, prefix[i]!, value[i]!, place, depth + 1);
      else if (rest !== undefined) why = wrong(doc, rest, value[i]!, place, depth + 1);
      if (why !== "") return why;
    }
  }
  if (typeof value === "string") {
    const least = numberOf(member(schema, "minLength"));
    const most = numberOf(member(schema, "maxLength"));
    if (least !== undefined && (value.length as f64) < least!) return at + ": expected at least " + String(least!) + " characters";
    if (most !== undefined && (value.length as f64) > most!) return at + ": expected at most " + String(most!) + " characters";
  }
  if (typeof value === "number") {
    const low = numberOf(member(schema, "minimum"));
    const high = numberOf(member(schema, "maximum"));
    if (low !== undefined && value < low!) return at + ": expected at least " + String(low!);
    if (high !== undefined && value > high!) return at + ": expected at most " + String(high!);
  }
  return "";
}

// The path parameters a template such as '/users/{id}' takes from 'path', or undefined when the
// path doesn't match it.
function matched(template: string, path: string): Map<string, string> | undefined {
  const want = template.split("/").filter((s) => s !== "");
  const got = path.split("/").filter((s) => s !== "");
  if (want.length !== got.length) return undefined;
  let params = new Map<string, string>();
  for (let i: usize = 0; i < want.length; i++) {
    const w = want[i]!;
    if (w.startsWith("{") && w.endsWith("}")) params.set(w.slice(1, -1), got[i]!);
    else if (w !== got[i]!) return undefined;
  }
  return params;
}

function answer(status: i64, kind: string, body: string): Response {
  let headers = new Headers();
  if (status !== 204) headers.set("content-type", kind);
  return new Response(status === 204 ? null : body, { status, headers });
}

function refused(status: i64, message: string): Response {
  return answer(status, "text/plain; charset=utf-8", message + String.fromCharCode(10));
}

// Why a request's parameters, as the operation lists them, don't fit, or "".
function wrongParameters(doc: Ref<Json>, operation: Ref<Json>, params: Ref<Map<string, string>>, url: Ref<URL>): string {
  const listed = member(operation, "parameters");
  if (listed === undefined || !Array.isArray(listed)) return "";
  for (const p of listed) {
    const name = textOf(member(p, "name")) ?? "";
    const place = textOf(member(p, "in")) ?? "";
    const given = place === "path" ? params.get(name) : place === "query" ? url.searchParams.get(name) ?? undefined : undefined;
    if (given === undefined) {
      if (isTrue(member(p, "required")) && place === "query") return "the query parameter '" + name + "' is required";
      continue;
    }
    const schema = member(p, "schema");
    if (schema === undefined) continue;
    const types = typesOf(schema);
    // A parameter arrives as text; one a schema types as a number is read as JSON first.
    let why = "";
    if (types.includes("integer") || types.includes("number")) {
      try {
        const read = JSON.parse(given!);
        why = wrong(doc, schema, read, place + " parameter '" + name + "'", 0);
      } catch (_e) {
        why = place + " parameter '" + name + "': expected " + types.join(" or ") + ", got " + JSON.stringify(given!);
      }
    } else {
      const read: Json = given!;
      why = wrong(doc, schema, read, place + " parameter '" + name + "'", 0);
    }
    if (why !== "") return why;
  }
  return "";
}

// The status and JSON schema of the answer an operation gives: its lowest 2xx, else 'default'
// as 200.
function success(operation: Ref<Json>): { status: i64; key: string } {
  const responses = member(operation, "responses");
  let best = "";
  if (responses !== undefined && responses instanceof Map) {
    for (const [k, _v] of responses) if (k.length === 3 && k.startsWith("2") && (best === "" || k < best)) best = k;
    if (best === "" && member(responses, "default") !== undefined) return { status: 200, key: "default" };
  }
  return best === "" ? { status: 200, key: "" } : { status: parseInt(best) ?? 200, key: best };
}

async function handle(text: string, seed: i64, req: Request): Promise<Response> {
  const raw = await req.text();
  try {
    const doc = JSON.parse(text);
    const url = new URL(req.url, "http://localhost");
    return respond(doc, seed, req.method, url, raw);
  } catch (_e) {
    return refused(400, "the request's URL doesn't parse");
  }
}

// The answer to a request, from the operation in 'doc' its method and path name; 'raw' is its body.
function respond(doc: Ref<Json>, seed: i64, verb: string, url: Ref<URL>, raw: string): Response {
  const method = verb.toLowerCase();
  const paths = member(doc, "paths");
  let allowed: string[] = [];
  if (paths !== undefined && paths instanceof Map) {
    for (const [template, item] of paths) {
      const params = matched(template, url.pathname);
      if (params === undefined) continue;
      const operation = member(item, method);
      if (operation === undefined) {
        if (item instanceof Map) for (const [k, _v] of item) if (k !== "parameters" && k !== "summary" && k !== "description" && k !== "servers") allowed.push(k.toUpperCase());
        continue;
      }
      const why = wrongParameters(doc, operation, params!, url);
      if (why !== "") return refused(400, why);
      const body = member(operation, "requestBody");
      if (body !== undefined) {
        const schema = member(body, "content") === undefined ? undefined : member(member(body, "content")!, "application/json");
        if (raw === "") {
          if (isTrue(member(body, "required"))) return refused(400, "the request needs a JSON body");
        } else if (schema !== undefined) {
          try {
            const read = JSON.parse(raw);
            const inner = member(schema!, "schema");
            const wrongBody = inner === undefined ? "" : wrong(doc, inner, read, "body", 0);
            if (wrongBody !== "") return refused(400, wrongBody);
          } catch (_e) {
            return refused(400, "the request body isn't JSON");
          }
        }
      }
      const ok = success(operation);
      let r: Rng = { state: (seed + hashed(verb + " " + url.pathname)) % 2147483648 };
      const responses = member(operation, "responses");
      const described = ok.key === "" || responses === undefined ? undefined : member(responses!, ok.key);
      const content = described === undefined ? undefined : member(described!, "content");
      if (content !== undefined) {
        const json = member(content!, "application/json");
        if (json !== undefined) {
          const schema = member(json!, "schema");
          return answer(ok.status, "application/json", schema === undefined ? "null" : made(doc, schema!, r, 0));
        }
        if (member(content!, "text/plain") !== undefined) return answer(ok.status, "text/plain; charset=utf-8", "string-" + String(next(r) % 10000));
      }
      return answer(ok.status, "text/plain; charset=utf-8", "");
    }
  }
  if (allowed.length > 0) {
    let res = refused(405, verb + " isn't one of " + allowed.join(", ") + " for " + url.pathname);
    res.headers.set("allow", allowed.join(", "));
    return res;
  }
  return refused(404, "no route in the document matches " + verb + " " + url.pathname);
}

async function main(): Promise<void> throws IoError {
  const args = process.argv.slice(2);
  const text = readFileSync(args[0]!, "utf8");
  const port = parseInt(args[1]!) ?? 4010;
  const seed = (parseInt(args[2]!) ?? 1) % 2147483648;
  const server = await serve({ port, hostname: "127.0.0.1", onListen: (info: ServeInfo) => console.error("mock server on http://127.0.0.1:" + String(info.port)) }, async (req: Request) => await handle(text, seed, req));
  await server.finished;
}
`;

function mockDir(): string {
  return join(cacheDir(), "mock");
}

// The server's source where the script cache builds and keeps it, written only when it changed.
/** @throws {IoError} */
export function mockServer(): string {
  mkdirSync(mockDir(), { recursive: true });
  const path = join(mockDir(), "server.fsh");
  if (!existsSync(path) || readFileSync(path, "utf8") !== SERVER)
    writeFileSync(path, SERVER);
  return path;
}

// `document` kept beside the server under its hash, for the server to read.
/** @throws {IoError} */
export function mockDocument(document: string): string {
  let hash = createHash("sha256");
  hash.update(document);
  mkdirSync(mockDir(), { recursive: true });
  const path = join(mockDir(), `${hash.digest("hex").slice(0, 16)}.json`);
  writeFileSync(path, document);
  return path;
}

// Why `text` isn't an OpenAPI document the server can answer from, or undefined when it is: JSON
// whose `paths` is an object.
export function unservable(text: string): string | undefined {
  try {
    const doc = JSON.parse(text);
    if (!(doc instanceof Map)) return "it isn't a JSON object";
    for (const [k, v] of doc)
      if (k === "paths")
        return v instanceof Map ? undefined : "its 'paths' isn't an object";
    return "it has no 'paths'";
  } catch (e) {
    return `it isn't JSON: ${e.message}`;
  }
}
