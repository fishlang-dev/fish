// Requests made from the program's OpenAPI document and sent to a handler, each in a task of its
// own, as `fishc fuzz routes` and std:testclient's fuzzRoutes run them. What panics or answers 500
// or above is reported, once per route and outcome, with the request that did it.
type __FuzzFailure = {
  method: string;
  route: string;
  path: string;
  body: string;
  status: i64;
  panic: string;
};
type __FuzzReport = { routes: i64; requests: i64; failures: __FuzzFailure[] };
type __FuzzOperation = { method: string; route: string; body: JsonValue };

// The operations of the document, in its order; `body` is the request body's schema, or null.
function __fuzzOperations(doc: Ref<JsonValue>): __FuzzOperation[] {
  let out: __FuzzOperation[] = [];
  if (!(doc instanceof Map)) return out;
  const paths = doc.get("paths");
  if (!(paths instanceof Map)) return out;
  for (const [route, item] of paths) {
    if (!(item instanceof Map)) continue;
    for (const [method, op] of item) {
      let body: JsonValue = null;
      if (op instanceof Map) {
        const requestBody = op.get("requestBody");
        if (requestBody instanceof Map) {
          const content = requestBody.get("content");
          if (content instanceof Map) {
            const json = content.get("application/json");
            if (json instanceof Map) {
              const schema = json.get("schema");
              if (schema !== undefined) body = schema;
            }
          }
        }
      }
      out.push({ method: method.toUpperCase(), route: route.clone(), body });
    }
  }
  return out;
}

// The document's named schemas, which a `$ref` names.
function __fuzzSchemas(doc: Ref<JsonValue>): Map<string, JsonValue> {
  if (doc instanceof Map) {
    const components = doc.get("components");
    if (components instanceof Map) {
      const schemas = components.get("schemas");
      if (schemas instanceof Map) return schemas;
    }
  }
  return new Map<string, JsonValue>();
}

function __fuzzPick(rng: Mut<PropRandom>, n: i64): i64 {
  return rng.below(n);
}

// Strings a handler reading text gets wrong: empty, blank, numeric-looking, escapes, non-ASCII,
// long, and a few injection shapes.
function __fuzzString(rng: Mut<PropRandom>): string {
  switch (__fuzzPick(rng, 16)) {
    case 0:
      return "";
    case 1:
      return " ";
    case 2:
      return "0";
    case 3:
      return "-1";
    case 4:
      return "9223372036854775808";
    case 5:
      return "null";
    case 6:
      return "\u0000";
    case 7:
      return "é";
    case 8:
      return "😀";
    case 9:
      return "a".repeat(1000);
    case 10:
      return "../../etc/passwd";
    case 11:
      return "' OR 1=1 --";
    case 12:
      return "<script>";
    case 13:
      return "%";
    default: {
      let s = "";
      const n = __fuzzPick(rng, 12);
      for (let i = 0; i < n; i++)
        s += String.fromCharCode((32 + __fuzzPick(rng, 95)) as u16);
      return s;
    }
  }
}

function __fuzzInteger(rng: Mut<PropRandom>): string {
  switch (__fuzzPick(rng, 10)) {
    case 0:
      return "0";
    case 1:
      return "1";
    case 2:
      return "-1";
    case 3:
      return "9223372036854775807";
    case 4:
      return "-9223372036854775808";
    case 5:
      return "2147483648";
    case 6:
      return "9007199254740993";
    default:
      return String(__fuzzPick(rng, 2001) - 1000);
  }
}

function __fuzzNumber(rng: Mut<PropRandom>): string {
  switch (__fuzzPick(rng, 8)) {
    case 0:
      return "0";
    case 1:
      return "-0.5";
    case 2:
      return "1e308";
    case 3:
      return "-1e308";
    case 4:
      return "5e-324";
    default:
      return (
        String(__fuzzPick(rng, 2001) - 1000) +
        "." +
        String(__fuzzPick(rng, 100))
      );
  }
}

// A value of `schema` as JSON text. Past a depth, a reference gives null, so a recursive type ends.
function __fuzzValue(
  schema: Ref<JsonValue>,
  schemas: Ref<Map<string, JsonValue>>,
  rng: Mut<PropRandom>,
  depth: i64,
): string {
  if (!(schema instanceof Map) || depth > 8) return "null";
  const ref = schema.get("$ref");
  if (typeof ref === "string") {
    const named = schemas.get(ref.slice("#/components/schemas/".length as i64));
    return named === undefined
      ? "null"
      : __fuzzValue(named, schemas, rng, depth + 1);
  }
  const fixed = schema.get("const");
  if (fixed !== undefined) return JSON.stringify(fixed);
  const listed = schema.get("enum");
  if (Array.isArray(listed) && listed.length > 0)
    return JSON.stringify(
      listed[__fuzzPick(rng, listed.length as i64) as usize],
    );
  const any = schema.get("anyOf");
  if (Array.isArray(any) && any.length > 0)
    return __fuzzValue(
      any[__fuzzPick(rng, any.length as i64) as usize],
      schemas,
      rng,
      depth + 1,
    );
  const t = schema.get("type");
  if (t === "string") return JSON.stringify(__fuzzString(rng));
  if (t === "integer") return __fuzzInteger(rng);
  if (t === "number") return __fuzzNumber(rng);
  if (t === "boolean") return __fuzzPick(rng, 2) === 0 ? "true" : "false";
  if (t === "array") return __fuzzArray(schema, schemas, rng, depth);
  if (t === "object") return __fuzzObject(schema, schemas, rng, depth);
  return "null";
}

function __fuzzArray(
  schema: Ref<Map<string, JsonValue>>,
  schemas: Ref<Map<string, JsonValue>>,
  rng: Mut<PropRandom>,
  depth: i64,
): string {
  let parts: string[] = [];
  const prefix = schema.get("prefixItems");
  if (Array.isArray(prefix)) {
    for (const p of prefix) parts.push(__fuzzValue(p, schemas, rng, depth + 1));
    return "[" + parts.join(",") + "]";
  }
  const items = schema.get("items");
  if (items === undefined) return "[]";
  let least: i64 = 0;
  const min = schema.get("minItems");
  if (typeof min === "number") least = min as i64;
  let most = least + 3;
  const max = schema.get("maxItems");
  if (typeof max === "number") most = max as i64;
  const n = least + __fuzzPick(rng, most - least + 1);
  for (let i: i64 = 0; i < n; i++)
    parts.push(__fuzzValue(items, schemas, rng, depth + 1));
  return "[" + parts.join(",") + "]";
}

// Every required property, each optional one half the time, and for a record a few made-up keys.
function __fuzzObject(
  schema: Ref<Map<string, JsonValue>>,
  schemas: Ref<Map<string, JsonValue>>,
  rng: Mut<PropRandom>,
  depth: i64,
): string {
  let parts: string[] = [];
  let required: string[] = [];
  const listed = schema.get("required");
  if (Array.isArray(listed))
    for (const r of listed) if (typeof r === "string") required.push(r.clone());
  const props = schema.get("properties");
  if (props instanceof Map) {
    for (const [name, p] of props) {
      if (!required.includes(name) && __fuzzPick(rng, 2) === 0) continue;
      parts.push(
        JSON.stringify(name) + ":" + __fuzzValue(p, schemas, rng, depth + 1),
      );
    }
  }
  const extra = schema.get("additionalProperties");
  if (extra instanceof Map) {
    const n = __fuzzPick(rng, 3);
    for (let i: i64 = 0; i < n; i++)
      parts.push(
        JSON.stringify(__fuzzString(rng)) +
          ":" +
          __fuzzValue(extra, schemas, rng, depth + 1),
      );
  }
  return "{" + parts.join(",") + "}";
}

// A body that isn't the type: a typed handler answers each with 400.
function __fuzzMalformed(rng: Mut<PropRandom>): string {
  switch (__fuzzPick(rng, 8)) {
    case 0:
      return "";
    case 1:
      return "{";
    case 2:
      return "null";
    case 3:
      return "[]";
    case 4:
      return '"x"';
    case 5:
      return "1e999";
    case 6:
      return '{"a":' + "[".repeat(200);
    default:
      return "{}";
  }
}

// A path segment percent-encoded as encodeURIComponent would, so the router decodes it back.
function __fuzzSegment(s: string): string {
  let out = "";
  const hex = "0123456789ABCDEF";
  for (const b of new TextEncoder().encode(s)) {
    const c = b as i64;
    const plain =
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c === 45 ||
      c === 46 ||
      c === 95 ||
      c === 126;
    if (plain) out += String.fromCharCode(c as u16);
    else out += "%" + hex[(c >> 4) as usize] + hex[(c & 15) as usize];
  }
  return out;
}

// The route's path with each {param} filled; an empty value would match no route, so it gets one.
function __fuzzPath(route: string, rng: Mut<PropRandom>): string {
  let parts: string[] = [];
  for (const seg of route.split("/")) {
    if (!seg.startsWith("{") || !seg.endsWith("}")) {
      parts.push(seg.clone());
      continue;
    }
    let value =
      __fuzzPick(rng, 3) === 0 ? __fuzzInteger(rng) : __fuzzString(rng);
    if (value === "") value = "x";
    parts.push(__fuzzSegment(value));
  }
  return parts.join("/");
}

async function __fuzzSend(
  handler: ServeHandler,
  req: Request,
): Promise<Response> {
  const res = await handler(req);
  return res;
}

async function __fuzzRoutes(
  handler: ServeHandler,
  runs: i64,
  seed: u64,
): Promise<__FuzzReport> {
  let doc: JsonValue = null;
  try {
    doc = JSON.parse(__openapiDocument());
  } catch (_e) {
    doc = null;
  }
  const ops = __fuzzOperations(doc);
  const schemas = __fuzzSchemas(doc);
  let rng = new PropRandom(seed);
  let failures: __FuzzFailure[] = [];
  let seen: string[] = [];
  let requests: i64 = 0;
  for (const op of ops) {
    for (let run: i64 = 0; run < runs; run++) {
      const path = __fuzzPath(op.route, rng);
      let body = "";
      const typed = op.body !== null;
      if (typed)
        body =
          __fuzzPick(rng, 8) === 0
            ? __fuzzMalformed(rng)
            : __fuzzValue(op.body, schemas, rng, 0);
      let headers = new Headers();
      if (typed) headers.set("content-type", "application/json");
      const req = typed
        ? new Request("http://localhost" + path, {
            method: op.method.clone(),
            headers,
            body: body.clone(),
          })
        : new Request("http://localhost" + path, {
            method: op.method.clone(),
            headers,
          });
      requests += 1;
      let status: i64 = 0;
      let panic = "";
      try {
        const res = await spawn(__fuzzSend(handler.clone(), req)).join();
        status = res.status;
      } catch (e) {
        panic = e.message.clone();
      }
      if (panic === "" && status < 500) continue;
      const key =
        op.method +
        " " +
        op.route +
        " " +
        (panic === "" ? String(status) : "panic");
      if (seen.includes(key)) continue;
      seen.push(key);
      failures.push({
        method: op.method.clone(),
        route: op.route.clone(),
        path,
        body,
        status,
        panic,
      });
    }
  }
  return { routes: ops.length as i64, requests, failures };
}

// The report as `fishc fuzz routes` prints it.
function __fuzzReportText(report: Ref<__FuzzReport>, seed: u64): string {
  let out =
    "fuzzed " +
    String(report.routes) +
    " routes with " +
    String(report.requests) +
    " requests (seed " +
    String(seed) +
    ")\n";
  for (const f of report.failures) {
    out +=
      f.method +
      " " +
      f.route +
      ": " +
      (f.panic === ""
        ? "answered " + String(f.status)
        : "panicked: " + f.panic) +
      "\n";
    out += "  " + f.method + " " + f.path + "\n";
    if (f.body !== "")
      out +=
        "  body: " +
        (f.body.length > 200 ? f.body.slice(0, 200) + "..." : f.body) +
        "\n";
  }
  out +=
    report.failures.length === 0
      ? "no route panicked or answered 500"
      : String(report.failures.length) + " failing";
  return out;
}
