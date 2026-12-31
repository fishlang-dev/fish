// The HTML page `router.docs(path)` serves, rendered from the program's OpenAPI document while it
// is compiled: each route with its path parameters, request body and responses, their schemas
// written as types, then the named schemas they refer to. Markup and a stylesheet, no script.
import { dig, member } from "./breaking.fsh";

const STYLE = `body{font-family:system-ui,sans-serif;max-width:60rem;margin:2rem auto;padding:0 1rem;color:#1f2328;line-height:1.5}
h1 small{color:#59636e;font-weight:normal}
section{border:1px solid #d1d9e0;border-radius:6px;padding:0 1rem 1rem;margin:1rem 0}
h2 code,h3 code{font-size:1em}
.method{display:inline-block;min-width:4.5rem;font-family:ui-monospace,monospace;text-transform:uppercase}
pre{background:#f6f8fa;padding:.5rem;border-radius:6px;white-space:pre-wrap;word-break:break-word}
table{border-collapse:collapse}
td,th{text-align:left;padding:.25rem 1rem .25rem 0;vertical-align:top}`;

const SCHEMAS = "#/components/schemas/";

function escaped(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function text(v: Ref<Json> | undefined): string {
  return v !== undefined && typeof v === "string" ? `${v}` : "";
}

// The id a named schema's entry has, which a reference to it links to.
const schemaId = (name: string): string => `schema-${escaped(name)}`;

// `schema` written as the type it stands for, in markup: a named schema links to its entry, an
// object lists its properties with `?` on those it doesn't require.
export function typeOf(schema: Ref<Json>): string {
  if (!(schema instanceof Map)) return schema === true ? "unknown" : "never";
  const ref = text(member(schema, "$ref"));
  if (ref !== "") {
    const name = ref.startsWith(SCHEMAS)
      ? ref.slice(SCHEMAS.length as i64)
      : ref;
    return `<a href="#${schemaId(name)}">${escaped(name)}</a>`;
  }
  const anyOf = member(schema, "anyOf");
  if (anyOf !== undefined && Array.isArray(anyOf)) {
    let parts: string[] = [];
    for (const m of anyOf) parts.push(typeOf(m));
    return parts.join(" | ");
  }
  const constant = member(schema, "const");
  if (constant !== undefined) return escaped(JSON.stringify(constant));
  const values = member(schema, "enum");
  if (values !== undefined && Array.isArray(values)) {
    let parts: string[] = [];
    for (const v of values) parts.push(escaped(JSON.stringify(v)));
    return parts.join(" | ");
  }
  const type = text(member(schema, "type"));
  if (type === "object") return objectOf(schema);
  if (type === "array") {
    const prefixed = member(schema, "prefixItems");
    if (prefixed !== undefined && Array.isArray(prefixed)) {
      let parts: string[] = [];
      for (const s of prefixed) parts.push(typeOf(s));
      return `[${parts.join(", ")}]`;
    }
    const items = member(schema, "items");
    if (items === undefined) return "unknown[]";
    const item = typeOf(items);
    return item.includes(" | ") ? `(${item})[]` : `${item}[]`;
  }
  return type === "" ? "unknown" : escaped(type);
}

function objectOf(schema: Ref<Json>): string {
  let required: string[] = [];
  const listed = member(schema, "required");
  if (listed !== undefined && Array.isArray(listed))
    for (const r of listed) if (typeof r === "string") required.push(`${r}`);
  let fields: string[] = [];
  const properties = member(schema, "properties");
  if (properties !== undefined && properties instanceof Map) {
    for (const [name, s] of properties)
      fields.push(
        `${escaped(name)}${required.includes(name) ? "" : "?"}: ${typeOf(s)}`,
      );
  }
  const rest = member(schema, "additionalProperties");
  if (rest !== undefined && rest! !== false) {
    if (fields.length === 0) return `Record&lt;string, ${typeOf(rest)}&gt;`;
    fields.push(`[key: string]: ${typeOf(rest)}`);
  }
  return fields.length === 0 ? "{}" : `{ ${fields.join("; ")} }`;
}

// One operation's section: its method and path, security requirements, then what it reads and
// answers with.
function operationOf(method: string, path: string, op: Ref<Json>): string {
  let out = `<section id="${escaped(`${method}-${path}`)}">\n<h2><span class="method">${escaped(method)}</span> <code>${escaped(path)}</code></h2>\n`;
  const security = member(op, "security");
  if (security !== undefined && Array.isArray(security) && security.length > 0) {
    let reqs: string[] = [];
    for (const req of security) {
      if (!(req instanceof Map)) continue;
      let names: string[] = [];
      for (const [name, _scopes] of req)
        names.push(
          `<code><a href="#scheme-${escaped(name)}">${escaped(name)}</a></code>`,
        );
      if (names.length > 0) reqs.push(names.join(" + "));
    }
    if (reqs.length > 0)
      out += `<h3>Security</h3>\n<p>${reqs.join(" or ")}</p>\n`;
  }
  const params = member(op, "parameters");
  if (params !== undefined && Array.isArray(params) && params.length > 0) {
    out += "<h3>Parameters</h3>\n<table>\n";
    for (const p of params) {
      const schema = member(p, "schema");
      const flag = member(p, "required");
      const required =
        flag !== undefined && flag! === true ? "required" : "optional";
      out += `<tr><td><code>${escaped(text(member(p, "name")))}</code></td><td>${escaped(text(member(p, "in")))}</td><td><code>${schema === undefined ? "unknown" : typeOf(schema)}</code></td><td>${required}</td></tr>\n`;
    }
    out += "</table>\n";
  }
  const body = dig(op, "requestBody content application/json schema");
  if (body !== undefined)
    out += `<h3>Request body</h3>\n<p><code>application/json</code></p>\n<pre>${typeOf(body)}</pre>\n`;
  const responses = member(op, "responses");
  if (responses !== undefined && responses instanceof Map) {
    out += "<h3>Responses</h3>\n<table>\n";
    for (const [status, r] of responses) {
      let answer = "";
      const content = member(r, "content");
      if (content !== undefined && content instanceof Map) {
        for (const [kind, c] of content) {
          const schema = member(c, "schema");
          answer += `<code>${escaped(kind)}</code> <code>${schema === undefined ? "unknown" : typeOf(schema)}</code>`;
        }
      }
      out += `<tr><td>${escaped(status)}</td><td>${escaped(text(member(r, "description")))}</td><td>${answer}</td></tr>\n`;
    }
    out += "</table>\n";
  }
  return `${out}</section>\n`;
}

// The page for the OpenAPI document `document`, as compact JSON; a document that doesn't read
// gives a page saying so.
export function docsPage(document: string): string {
  let doc: Json = null;
  try {
    doc = JSON.parse(document);
  } catch (e) {
    return page(
      "API",
      "",
      `<p>The OpenAPI document doesn't read: ${escaped(e.message)}</p>\n`,
    );
  }
  const title = text(dig(doc, "info title"));
  const version = text(dig(doc, "info version"));
  let body = "";
  const paths = member(doc, "paths");
  if (paths !== undefined && paths instanceof Map) {
    for (const [path, item] of paths) {
      if (!(item instanceof Map)) continue;
      for (const [method, op] of item) body += operationOf(method, path, op);
    }
  }
  if (body === "") body = "<p>No routes.</p>\n";
  const schemas = dig(doc, "components schemas");
  if (schemas !== undefined && schemas instanceof Map) {
    body += "<h2>Schemas</h2>\n";
    for (const [name, s] of schemas)
      body += `<section id="${schemaId(name)}">\n<h3><code>${escaped(name)}</code></h3>\n<pre>${typeOf(s)}</pre>\n</section>\n`;
  }
  const schemes = dig(doc, "components securitySchemes");
  if (schemes !== undefined && schemes instanceof Map && schemes.size > 0) {
    body += "<h2>Security Schemes</h2>\n";
    for (const [name, s] of schemes) {
      const kind = text(member(s, "type"));
      let detail = escaped(kind);
      if (kind === "http") {
        const scheme = text(member(s, "scheme"));
        if (scheme !== "") detail += ` (${escaped(scheme)})`;
      } else if (kind === "apiKey") {
        const where = text(member(s, "in"));
        const keyName = text(member(s, "name"));
        detail += ` (${escaped(where)}: <code>${escaped(keyName)}</code>)`;
      }
      body += `<section id="scheme-${escaped(name)}">\n<h3><code>${escaped(name)}</code></h3>\n<p>${detail}</p>\n</section>\n`;
    }
  }
  return page(title === "" ? "API" : title, version, body);
}

function page(title: string, version: string, body: string): string {
  const heading =
    version === ""
      ? escaped(title)
      : `${escaped(title)} <small>${escaped(version)}</small>`;
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escaped(title)}</title>
<style>
${STYLE}
</style>
</head>
<body>
<h1>${heading}</h1>
${body}</body>
</html>
`;
}
