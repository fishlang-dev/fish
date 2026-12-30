// An OpenAPI 3.0 or 3.1 JSON document imported `with { type: "openapi" }`, made Fish source while
// compiling: a type alias per named schema, exported under its name, and a client class as the
// default export, shaped as `client<typeof router>` makes one: `new Client(baseUrl)`, one async
// method per operation answering with its JSON read as its type, nothing, or its own response, and
// a request not answered ok thrown as std's ClientError.
import { dig, member } from "./breaking.fsh";
import { ident, methodName } from "./routeclient.fsh";
import type { CompileError } from "./diag.fsh";
import { Rewrites, walk, type Ids } from "./nodes.fsh";
import { parse, type Stmt } from "./parser.fsh";
import { rebuiltStmts } from "./rebuild.fsh";

const SCHEMAS = "#/components/schemas/";
export const VERBS = ["get", "post", "put", "patch", "delete"];
// Names the client's own code reads, or std's HTTP library declares, which a schema's type would
// take from it; such a schema's type is named with `Schema` after.
export const TAKEN = new Set<string>([
  "Client",
  "ClientError",
  "Promise",
  "Map",
  "Json",
  "JSON",
  "String",
  "Error",
  "Response",
  "Request",
  "Headers",
  "Blob",
  "File",
  "FormData",
  "Session",
  "URL",
  "Date",
  "Array",
  "Set",
  "Record",
  "Router",
  "fetch",
]);
export const KEYWORDS = new Set<string>([
  "break",
  "case",
  "catch",
  "class",
  "const",
  "continue",
  "debugger",
  "default",
  "delete",
  "do",
  "else",
  "enum",
  "export",
  "extends",
  "false",
  "finally",
  "for",
  "function",
  "if",
  "import",
  "in",
  "instanceof",
  "new",
  "null",
  "return",
  "super",
  "switch",
  "this",
  "throw",
  "true",
  "try",
  "typeof",
  "var",
  "void",
  "while",
  "with",
  "yield",
  "let",
  "static",
  "await",
  "async",
  "type",
  "match",
  "comptime",
  "body",
  "query",
]);

export type Field = {
  name: string;
  type: string;
  optional: boolean;
  doc?: string;
};
// One operation's method as written: its name, parameters, and the lines of its body.
type Operation = {
  name: string;
  method: string;
  path: string;
  params: Field[];
  query: Field[];
  body: string | undefined;
  answer: string | undefined;
  gives: "json" | "void" | "response";
};

export function text(v: Ref<Json> | undefined): string {
  return v !== undefined && typeof v === "string" ? `${v}` : "";
}

export function safe(name: string): string {
  const id = ident(name);
  return KEYWORDS.has(id) ? `${id}_` : id;
}

export function key(name: string): string {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : JSON.stringify(name);
}

// Formats a schema description as a Fish doc comment, escaping any closing comment delimiter.
export function docComment(raw: string, indent: string = ""): string {
  const cleaned = raw.replaceAll("*/", "* /").trim();
  const lines = cleaned.split(/\r?\n/);
  if (lines.length === 1) return `${indent}/** ${lines[0]!} */`;
  let out = `${indent}/**\n`;
  for (const line of lines) {
    const t = line.trimEnd();
    out += t === "" ? `${indent} *\n` : `${indent} * ${t}\n`;
  }
  return `${out}${indent} */`;
}

// The value at a JSON pointer's `/`-separated path, its `~1` and `~0` escapes read.
export function pointer(v: Ref<Json>, path: string): Ref<Json> | undefined {
  const slash = path.indexOf("/");
  const part = (slash < 0 ? path : path.slice(0, slash))
    .replaceAll("~1", "/")
    .replaceAll("~0", "~");
  const next = member(v, part);
  if (next === undefined || slash < 0) return next;
  return pointer(next, path.slice(slash + 1));
}

// The value a local JSON pointer (`#` or `#/...`) targets inside `doc`, or undefined.
export function pointerAt(doc: Ref<Json>, ref: string): Ref<Json> | undefined {
  if (ref === "#") return doc;
  if (!ref.startsWith("#/")) return undefined;
  return pointer(doc, ref.slice(2));
}

// A copy of what a local `$ref` such as `#/components/parameters/limit` points at, followed until
// it is not one, or of `v` when it is none; undefined for a reference outside the document or one
// going round.
export function resolved(doc: Ref<Json>, v: Ref<Json>): Json | undefined {
  let ref = text(member(v, "$ref"));
  if (ref === "") return v.clone();
  for (let hops = 0; hops < 32; hops++) {
    const found = pointerAt(doc, ref);
    if (found === undefined) return undefined;
    const next = text(member(found, "$ref"));
    if (next === "") return found.clone();
    ref = next;
  }
  return undefined;
}

// A JSON value written as a Fish literal type when Fish supports it, else a widening type.
function literalType(v: Ref<Json>): string {
  if (v === null) return "null";
  if (typeof v === "string" || typeof v === "boolean") return JSON.stringify(v);
  if (typeof v === "number") {
    const s = JSON.stringify(v);
    return /^-?[0-9]+$/.test(s) ? s : "f64";
  }
  return "Json";
}

function joined(parts: Ref<string[]>): string {
  let out: string[] = [];
  for (const p of parts) if (!out.includes(p)) out.push(p);
  if (out.includes("Json")) return "Json";
  return out.length === 0 ? "never" : out.join(" | ");
}

function element(t: string): string {
  return t.includes(" | ") ? `(${t})[]` : `${t}[]`;
}

export class Types {
  doc: Json;
  // Each named OpenAPI schema's type name (under `#/components/schemas/`).
  names = new Map<string, string>();
  // Exact local JSON pointer (`#`, `#/$defs/...`, `#/definitions/...`) -> Fish type name.
  refs = new Map<string, string>();
  // When true, emit field `description` values as doc comments in object types.
  docs: boolean = false;

  constructor(doc: Json) {
    this.doc = doc;
  }

  // The Fish type of the JSON `schema` describes; `Json` for one Fish can't say more of.
  of(this: Ref<this>, schema: Ref<Json>, depth: usize): string {
    if (!(schema instanceof Map)) return schema === false ? "never" : "Json";
    if (depth > 64) return "Json";
    const ref = text(member(schema, "$ref"));
    if (ref !== "") {
      let named = this.refs.get(ref);
      if (named === undefined && ref.startsWith(SCHEMAS))
        named = this.names.get(
          ref
            .slice(SCHEMAS.length as i64)
            .replaceAll("~1", "/")
            .replaceAll("~0", "~"),
        );
      if (named !== undefined) {
        const nullable = member(schema, "nullable");
        return nullable !== undefined && nullable! === true
          ? joined([named!, "null"])
          : named!;
      }
      const target = resolved(this.doc, schema);
      const t = target === undefined ? "Json" : this.of(target!, depth + 1);
      const nullable = member(schema, "nullable");
      return nullable !== undefined && nullable! === true && t !== "Json"
        ? joined([t, "null"])
        : t;
    }
    let t = this.shape(schema, depth);
    const nullable = member(schema, "nullable");
    if (nullable !== undefined && nullable! === true && t !== "Json")
      t = joined([t, "null"]);
    return t;
  }

  shape(this: Ref<this>, schema: Ref<Json>, depth: usize): string {
    const all = member(schema, "allOf");
    if (all !== undefined && Array.isArray(all)) {
      const ownProps = member(schema, "properties");
      if (all.length === 1 && ownProps === undefined)
        return this.of(all[0]!, depth + 1);
      let fields: Field[] = [];
      for (const m of all)
        if (!this.gather(m, fields, depth + 1)) return "Json";
      if (ownProps !== undefined) this.gatherProperties(schema, fields, depth);
      return this.objectText(fields);
    }
    for (const word of ["anyOf", "oneOf"]) {
      const some = member(schema, word);
      if (some !== undefined && Array.isArray(some)) {
        let parts: string[] = [];
        for (const m of some) parts.push(this.of(m, depth + 1));
        return joined(parts);
      }
    }
    const constant = member(schema, "const");
    if (constant !== undefined) return literalType(constant!);
    const values = member(schema, "enum");
    if (values !== undefined && Array.isArray(values)) {
      let parts: string[] = [];
      for (const v of values) parts.push(literalType(v));
      return joined(parts);
    }
    const type = member(schema, "type");
    if (type !== undefined && Array.isArray(type)) {
      let parts: string[] = [];
      for (const t of type) parts.push(this.typed(schema, text(t), depth));
      return joined(parts);
    }
    if (
      type === undefined &&
      (member(schema, "properties") !== undefined ||
        member(schema, "additionalProperties") !== undefined)
    )
      return this.typed(schema, "object", depth);
    if (
      type === undefined &&
      (member(schema, "items") !== undefined ||
        member(schema, "prefixItems") !== undefined)
    )
      return this.typed(schema, "array", depth);
    return this.typed(schema, text(member(schema, "type")), depth);
  }

  typed(
    this: Ref<this>,
    schema: Ref<Json>,
    type: string,
    depth: usize,
  ): string {
    if (type === "string" || type === "boolean" || type === "null") return type;
    if (type === "integer") return "i64";
    if (type === "number") return "f64";
    if (type === "array") {
      const prefixed = member(schema, "prefixItems");
      if (prefixed !== undefined && Array.isArray(prefixed)) {
        let parts: string[] = [];
        for (const s of prefixed) parts.push(this.of(s, depth + 1));
        return `[${parts.join(", ")}]`;
      }
      const items = member(schema, "items");
      if (items !== undefined && Array.isArray(items)) {
        let parts: string[] = [];
        for (const s of items) parts.push(this.of(s, depth + 1));
        return `[${parts.join(", ")}]`;
      }
      return element(items === undefined ? "Json" : this.of(items!, depth + 1));
    }
    if (type !== "object") return "Json";
    let fields: Field[] = [];
    this.gather(schema, fields, depth);
    if (fields.length > 0) return this.objectText(fields);
    const rest = member(schema, "additionalProperties");
    return `Map<string, ${rest === undefined || rest! === true ? "Json" : this.of(rest!, depth + 1)}>`;
  }

  // Adds `target`'s own `properties` and `required` fields into `fields`.
  gatherProperties(
    this: Ref<this>,
    target: Ref<Json>,
    fields: Mut<Field[]>,
    depth: usize,
  ): void {
    const properties = member(target, "properties");
    let required: string[] = [];
    const listed = member(target, "required");
    if (listed !== undefined && Array.isArray(listed))
      for (const r of listed) if (typeof r === "string") required.push(`${r}`);
    if (properties !== undefined && properties instanceof Map) {
      for (const [name, s] of properties) {
        const desc = this.docs ? text(member(s, "description")).trim() : "";
        const field: Field =
          desc !== ""
            ? {
                name,
                type: this.of(s, depth + 1),
                optional: !required.includes(name),
                doc: desc,
              }
            : {
                name,
                type: this.of(s, depth + 1),
                optional: !required.includes(name),
              };
        const at = fields.findIndex((f) => f.name === name);
        if (at >= 0) fields[at as usize] = field;
        else fields.push(field);
      }
    }
  }

  // Adds the properties of the object `schema` describes, through `$ref`s and `allOf`, to `fields`;
  // false when it doesn't describe an object.
  gather(
    this: Ref<this>,
    schema: Ref<Json>,
    fields: Mut<Field[]>,
    depth: usize,
  ): boolean {
    const target = resolved(this.doc, schema);
    if (target === undefined || !(target! instanceof Map) || depth > 64)
      return false;
    const all = member(target!, "allOf");
    if (all !== undefined && Array.isArray(all)) {
      for (const m of all) if (!this.gather(m, fields, depth + 1)) return false;
      if (member(target!, "properties") !== undefined)
        this.gatherProperties(target!, fields, depth);
      return true;
    }
    const properties = member(target!, "properties");
    const type = text(member(target!, "type"));
    if (properties === undefined && type !== "object") return false;
    this.gatherProperties(target!, fields, depth);
    return true;
  }

  objectText(this: Ref<this>, fields: Ref<Field[]>): string {
    if (fields.length === 0) return "Map<string, Json>";
    const multiline =
      this.docs &&
      fields.some(
        (f) =>
          (f.doc !== undefined && f.doc!.trim() !== "") ||
          f.type.includes("\n"),
      );
    if (!multiline) {
      let parts: string[] = [];
      for (const f of fields)
        parts.push(`${key(f.name)}${f.optional ? "?" : ""}: ${f.type}`);
      return `{ ${parts.join("; ")} }`;
    }
    let lines: string[] = [];
    for (const f of fields) {
      if (f.doc !== undefined && f.doc!.trim() !== "")
        lines.push(docComment(f.doc!, "  "));
      const rendered = f.type.replaceAll("\n", "\n  ");
      lines.push(`  ${key(f.name)}${f.optional ? "?" : ""}: ${rendered};`);
    }
    return `{\n${lines.join("\n")}\n}`;
  }
}

// The JSON content of a request body or response, by its media type: `application/json` or a
// `+json` one; undefined when it has none.
export function jsonContent(
  content: Ref<Json> | undefined,
): Ref<Json> | undefined {
  if (content === undefined || !(content instanceof Map)) return undefined;
  for (const [kind, c] of content) {
    const plain = kind.split(";")[0]!.trim().toLowerCase();
    if (plain === "application/json" || plain.endsWith("+json")) return c;
  }
  return undefined;
}

export function hasContent(content: Ref<Json> | undefined): boolean {
  return content !== undefined && content instanceof Map && content!.size > 0;
}

// What an operation answers with: the first 2xx response, else `default`, read as JSON of its
// schema's type, nothing when it has no content, or its own response for other content.
export function answerOf(
  types: Ref<Types>,
  op: Ref<Json>,
): { answer: string | undefined; gives: "json" | "void" | "response" } {
  const responses = member(op, "responses");
  let chosen: Ref<Json> | undefined = undefined;
  if (responses !== undefined && responses instanceof Map) {
    let best = "";
    for (const [status, r] of responses) {
      if (status.startsWith("2") && (best === "" || status < best)) {
        best = status;
        chosen = r;
      }
    }
    if (chosen === undefined) chosen = member(responses, "default");
  }
  const response =
    chosen === undefined ? undefined : resolved(types.doc, chosen!);
  const content =
    response === undefined ? undefined : member(response!, "content");
  if (!hasContent(content)) return { answer: undefined, gives: "void" };
  const json = jsonContent(content);
  if (json === undefined) return { answer: undefined, gives: "response" };
  const schema = member(json!, "schema");
  return {
    answer: schema === undefined ? "Json" : types.of(schema!, 0),
    gives: "json",
  };
}

// The parameters an operation takes, its path's first, each overridden by the operation's own of
// the same name and place.
export function parametersOf(
  types: Ref<Types>,
  item: Ref<Json>,
  op: Ref<Json>,
): { path: Field[]; query: Field[] } {
  let seen: { name: string; place: string; type: string; required: boolean }[] =
    [];
  for (const list of [member(item, "parameters"), member(op, "parameters")]) {
    if (list === undefined || !Array.isArray(list)) continue;
    for (const p of list) {
      const param = resolved(types.doc, p);
      if (param === undefined) continue;
      const name = text(member(param!, "name"));
      const place = text(member(param!, "in"));
      const schema = member(param!, "schema");
      const flag = member(param!, "required");
      const entry = {
        name,
        place,
        type: schema === undefined ? "string" : types.of(schema!, 0),
        required: place === "path" || (flag !== undefined && flag! === true),
      };
      const at = seen.findIndex((s) => s.name === name && s.place === place);
      if (at >= 0) seen[at as usize] = entry;
      else seen.push(entry);
    }
  }
  let path: Field[] = [];
  let query: Field[] = [];
  for (const s of seen) {
    if (s.place === "path")
      path.push({ name: s.name, type: s.type, optional: false });
    else if (s.place === "query")
      query.push({ name: s.name, type: s.type, optional: !s.required });
  }
  return { path, query };
}

// A path with `{params}` as the expression a method sends, each param one segment.
function pathText(path: string, params: Ref<Field[]>): string {
  let parts: string[] = [];
  let literal = "";
  for (const s of path.split("/")) {
    if (s === "") continue;
    literal += "/";
    const open = s.indexOf("{");
    const close = s.indexOf("}");
    if (open < 0 || close < open) {
      literal += s;
      continue;
    }
    literal += s.slice(0, open);
    parts.push(JSON.stringify(literal));
    literal = s.slice(close + 1);
    const name = s.slice(open + 1, close);
    const p = params.find((f) => f.name === name);
    parts.push(
      p !== undefined && p.type === "string"
        ? `fsh_segment(${safe(name)})`
        : `fsh_segment(\`\${${safe(name)}}\`)`,
    );
  }
  if (literal !== "" || parts.length === 0)
    parts.push(JSON.stringify(literal === "" ? "/" : literal));
  return parts.join(" + ");
}

function methodText(o: Ref<Operation>): string {
  let params: string[] = [];
  let ordered: Field[] = [];
  // A path's params in the order the path names them, then any it declares but doesn't name.
  for (const m of o.path.matchAll(/\{([^}]+)\}/g)) {
    const name = String(m[1]);
    if (!ordered.some((f) => f.name === name)) {
      const declared = o.params.find((f) => f.name === name);
      ordered.push(
        declared !== undefined
          ? { name, type: declared.type, optional: false }
          : { name, type: "string", optional: false },
      );
    }
  }
  for (const p of ordered) params.push(`${safe(p.name)}: ${p.type}`);
  if (o.body !== undefined) params.push(`body: ${o.body!}`);
  let lines = "";
  let target = pathText(o.path, ordered);
  if (o.query.length > 0) {
    let fields: string[] = [];
    for (const q of o.query)
      fields.push(`${key(q.name)}${q.optional ? "?" : ""}: ${q.type}`);
    params.push(
      `query: { ${fields.join("; ")} }${o.query.every((q) => q.optional) ? " = {}" : ""}`,
    );
    lines += `    let fsh_query = "";\n`;
    for (const q of o.query) {
      const read = `query${key(q.name) === q.name ? `.${q.name}` : `[${JSON.stringify(q.name)}]`}${q.optional ? "!" : ""}`;
      const name = `"&" + fsh_segment(${JSON.stringify(q.name)}) + "="`;
      const add = q.type.endsWith("[]")
        ? `for (const fsh_v of ${read}) fsh_query += ${name} + fsh_segment(\`\${fsh_v}\`);`
        : `fsh_query += ${name} + fsh_segment(\`\${${read}}\`);`;
      lines += q.optional
        ? `    if (${read.slice(0, -1)} !== undefined) ${add}\n`
        : `    ${add}\n`;
    }
    target = `${target} + (fsh_query === "" ? "" : "?" + fsh_query.slice(1))`;
  }
  const sent = `await fsh_send(this.base, ${JSON.stringify(o.method.toUpperCase())}, ${target}, ${o.body !== undefined ? "JSON.stringify(body)" : "null"})`;
  const head = `  async ${o.name}(${params.join(", ")}): Promise<${o.gives === "json" ? o.answer! : o.gives === "void" ? "void" : "Response"}> throws ClientError {\n${lines}`;
  if (o.gives === "void") return `${head}    ${sent};\n  }\n`;
  if (o.gives === "response") return `${head}    return ${sent};\n  }\n`;
  return `${head}    const fsh_res = ${sent};\n    try {\n      return await fsh_res.json<${o.answer!}>();\n    } catch (fsh_e) {\n      throw new ClientError(0, "the response isn't the JSON its type reads: " + fsh_e.message);\n    }\n  }\n`;
}

// Why `doc` isn't an OpenAPI 3.0 or 3.1 document, said of its file; undefined when it is one.
export function documentProblem(doc: Ref<Json>): string | undefined {
  if (!(doc instanceof Map))
    return "isn't an OpenAPI document: it isn't a JSON object";
  if (text(member(doc, "swagger")) !== "")
    return "is a Swagger 2.0 document; Fish reads OpenAPI 3.0 and 3.1, which converters such as swagger2openapi write";
  const paths = member(doc, "paths");
  if (
    text(member(doc, "openapi")) === "" ||
    paths === undefined ||
    !(paths instanceof Map)
  )
    return "isn't an OpenAPI document: it needs an 'openapi' version and a 'paths' object";
  return undefined;
}

// The types of a document's named schemas, and their declarations, each exported under its name.
export function schemaTypes(doc: Ref<Json>): {
  types: Types;
  declared: string;
} {
  let types = new Types(doc.clone());
  const schemas = dig(doc, "components schemas");
  let declared: string[] = [];
  if (schemas !== undefined && schemas instanceof Map) {
    let used = new Set<string>();
    for (const [name, _s] of schemas) {
      let id = safe(name);
      if (TAKEN.has(id)) id = `${id}Schema`;
      while (used.has(id)) id = `${id}_`;
      used.add(id);
      types.names.set(name, id);
    }
    for (const [name, s] of schemas)
      declared.push(
        `export type ${types.names.get(name)!} = ${types.of(s, 0)};\n`,
      );
  }
  return { types, declared: declared.join("") };
}

// The Fish source of the client the document `doc` describes, or why it can't be made, said of the
// file.
export function clientSource(
  doc: Json,
): { source: string } | { problem: string } {
  const problem = documentProblem(doc);
  const paths = member(doc, "paths");
  if (problem !== undefined || paths === undefined || !(paths instanceof Map))
    return { problem: problem ?? "" };
  const made = schemaTypes(doc);
  const types = made.types;
  let out = made.declared;
  out += `export default class Client {\n  base: string;\n  constructor(base: string) {\n    this.base = base;\n  }\n`;
  let names = new Set<string>();
  for (const [path, item] of paths) {
    if (!(item instanceof Map)) continue;
    for (const method of VERBS) {
      const op = member(item, method);
      if (op === undefined || !(op instanceof Map)) continue;
      const request = member(op, "requestBody");
      const requested =
        request === undefined ? undefined : resolved(doc, request!);
      const content =
        requested === undefined ? undefined : member(requested!, "content");
      // ponytail: an operation whose body isn't JSON, such as a file upload, is left out; send it with fetch.
      const json = jsonContent(content);
      if (hasContent(content) && json === undefined) continue;
      const schema = json === undefined ? undefined : member(json!, "schema");
      const id = text(member(op, "operationId"));
      const base =
        id !== "" ? ident(id) : methodName(method, path.replace(/[{}]/g, ""));
      let name = base;
      let k = 2;
      while (names.has(name) || name === "constructor" || name === "base") {
        name = `${base}${k}`;
        k++;
      }
      names.add(name);
      const params = parametersOf(types, item, op);
      const answered = answerOf(types, op);
      out += methodText({
        name,
        method,
        path,
        params: params.path,
        query: params.query,
        body:
          json === undefined
            ? undefined
            : schema === undefined
              ? "Json"
              : types.of(schema!, 0),
        answer: answered.answer,
        gives: answered.gives,
      });
    }
  }
  return { source: `${out}}\n` };
}

// The client's source parsed, its placeholders made the names std gives its router client's
// request helpers, which no program can write.
/** @throws {CompileError} */
export function clientStatements(ids: Mut<Ids>, source: string): Stmt[] {
  let out = parse(source, ids);
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: out }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident") {
      const e = n.node;
      if (e.kind !== "ident") return;
      if (e.name === "fsh_send")
        rewrites.replace(e, { ...e, name: "router client send" });
      else if (e.name === "fsh_segment")
        rewrites.replace(e, { ...e, name: "router client segment" });
    }
  });
  rebuiltStmts(out, rewrites);
  return out;
}
