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
  "URLSearchParams",
  "Uint8Array",
  "RequestInit",
  "Session",
  "URL",
  "Date",
  "Array",
  "Set",
  "Record",
  "Router",
  "RouterOptions",
  "ProblemDetails",
  "ValidationIssue",
  "ValidationErrorHandler",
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

export type SkippedOperation = {
  method: string;
  path: string;
  operationId: string;
  reason: string;
};

type FormFieldKind = "file" | "files" | "scalar" | "scalar_array" | "json";

type FormField = {
  name: string;
  type: string;
  optional: boolean;
  nullable: boolean;
  kind: FormFieldKind;
};

type RequestBody =
  | { kind: "none" }
  | { kind: "json"; type: string }
  | { kind: "multipart"; fields: FormField[] }
  | { kind: "multipart_raw" }
  | { kind: "form"; fields: FormField[] }
  | { kind: "form_raw" }
  | { kind: "binary"; mediaType: string };

// One operation's method as written: its name, parameters, and the lines of its body.
type Operation = {
  name: string;
  method: string;
  path: string;
  params: Field[];
  query: Field[];
  body: RequestBody;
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

function oneLine(s: string): string {
  return s.replace(/\s+/g, " ").trim();
}

function plainMediaType(kind: string): string {
  return kind.split(";")[0]!.trim().toLowerCase();
}

// The JSON content of a request body or response, by its media type: `application/json` or a
// `+json` one; undefined when it has none.
export function jsonContent(
  content: Ref<Json> | undefined,
): Ref<Json> | undefined {
  if (content === undefined || !(content instanceof Map)) return undefined;
  for (const [kind, c] of content) {
    const plain = plainMediaType(kind);
    if (plain === "application/json" || plain.endsWith("+json")) return c;
  }
  return undefined;
}

export function hasContent(content: Ref<Json> | undefined): boolean {
  return content !== undefined && content instanceof Map && content!.size > 0;
}

function contentOf(
  content: Ref<Json> | undefined,
  wanted: string,
): Ref<Json> | undefined {
  if (content === undefined || !(content instanceof Map)) return undefined;
  for (const [kind, c] of content) {
    if (plainMediaType(kind) === wanted) return c;
  }
  return undefined;
}

function isBinarySchema(doc: Ref<Json>, schema: Ref<Json>): boolean {
  const target = resolved(doc, schema);
  if (target === undefined || !(target instanceof Map)) return false;
  if (text(member(target, "format")) === "binary") return true;
  const media = text(member(target, "contentMediaType"));
  const encoding = text(member(target, "contentEncoding")).toLowerCase();
  return media !== "" && encoding !== "base64";
}

function isRawBinaryMediaType(plain: string): boolean {
  return (
    plain === "application/octet-stream" ||
    plain === "application/pdf" ||
    plain === "application/zip" ||
    plain === "application/gzip" ||
    plain === "application/wasm" ||
    plain.startsWith("image/") ||
    plain.startsWith("audio/") ||
    plain.startsWith("video/") ||
    plain.startsWith("font/")
  );
}

function rawBinaryContent(
  doc: Ref<Json>,
  content: Ref<Json> | undefined,
): string | undefined {
  if (content === undefined || !(content instanceof Map)) return undefined;
  for (const [kind, c] of content) {
    const plain = plainMediaType(kind);
    if (isRawBinaryMediaType(plain)) return plain;
    if (c instanceof Map) {
      const schema = member(c, "schema");
      if (schema !== undefined && isBinarySchema(doc, schema!)) return plain;
    }
  }
  return undefined;
}

function isNullableSchema(
  doc: Ref<Json>,
  schema: Ref<Json>,
  depth: usize,
): boolean {
  if (depth > 32 || !(schema instanceof Map)) return false;
  const own = member(schema, "nullable");
  if (own !== undefined && own! === true) return true;
  const target = resolved(doc, schema);
  if (target === undefined || !(target instanceof Map)) return false;
  const flag = member(target, "nullable");
  if (flag !== undefined && flag! === true) return true;
  const type = member(target, "type");
  if (type !== undefined && Array.isArray(type)) {
    for (const t of type) if (text(t) === "null") return true;
  }
  for (const word of ["anyOf", "oneOf"]) {
    const some = member(target, word);
    if (some !== undefined && Array.isArray(some)) {
      for (const m of some) {
        if (m instanceof Map && text(member(m, "type")) === "null") return true;
        if (isNullableSchema(doc, m, depth + 1)) return true;
      }
    }
  }
  return false;
}

function singleTypeName(target: Ref<Json>): string {
  const raw = member(target, "type");
  if (raw === undefined) return "";
  if (typeof raw === "string") return `${raw}`;
  if (Array.isArray(raw)) {
    let found = "";
    for (const t of raw) {
      const name = text(t);
      if (name === "null") continue;
      if (found !== "") return "";
      found = name;
    }
    return found;
  }
  return "";
}

function schemaKind(
  doc: Ref<Json>,
  schema: Ref<Json>,
  multipart: boolean,
  depth: usize,
): FormFieldKind {
  if (depth > 32) return "json";
  const target = resolved(doc, schema);
  if (target === undefined || !(target instanceof Map)) return "json";
  if (multipart && isBinarySchema(doc, target)) return "file";
  const kind = singleTypeName(target);
  if (
    kind === "string" ||
    kind === "integer" ||
    kind === "number" ||
    kind === "boolean"
  )
    return "scalar";
  if (
    kind === "array" ||
    (kind === "" && member(target, "items") !== undefined)
  ) {
    const items = member(target, "items");
    if (items === undefined || Array.isArray(items)) return "json";
    const elem = schemaKind(doc, items!, multipart, depth + 1);
    if (multipart && elem === "file") return "files";
    if (elem === "scalar") return "scalar_array";
    return "json";
  }
  const constant = member(target, "const");
  if (constant !== undefined) {
    return typeof constant! === "string" ||
      typeof constant! === "number" ||
      typeof constant! === "boolean"
      ? "scalar"
      : "json";
  }
  const values = member(target, "enum");
  if (values !== undefined && Array.isArray(values)) {
    let sawScalar = false;
    for (const v of values) {
      if (v === null) continue;
      if (
        typeof v === "string" ||
        typeof v === "number" ||
        typeof v === "boolean"
      )
        sawScalar = true;
      else return "json";
    }
    return sawScalar ? "scalar" : "json";
  }
  return "json";
}

function formFieldType(
  types: Ref<Types>,
  schema: Ref<Json>,
  kind: FormFieldKind,
  nullable: boolean,
): string {
  if (kind === "file") return nullable ? "Blob | File | null" : "Blob | File";
  if (kind === "files")
    return nullable ? "(Blob | File)[] | null" : "(Blob | File)[]";
  return types.of(schema, 0);
}

function gatherFormProperties(
  types: Ref<Types>,
  doc: Ref<Json>,
  target: Ref<Json>,
  multipart: boolean,
  fields: Mut<FormField[]>,
): void {
  const properties = member(target, "properties");
  let required: string[] = [];
  const listed = member(target, "required");
  if (listed !== undefined && Array.isArray(listed))
    for (const r of listed) if (typeof r === "string") required.push(`${r}`);
  if (properties !== undefined && properties instanceof Map) {
    for (const [name, s] of properties) {
      const kind = schemaKind(doc, s, multipart, 0);
      const nullable = isNullableSchema(doc, s, 0);
      const field: FormField = {
        name,
        type: formFieldType(types, s, kind, nullable),
        optional: !required.includes(name),
        nullable,
        kind,
      };
      const at = fields.findIndex((f) => f.name === name);
      if (at >= 0) fields[at as usize] = field;
      else fields.push(field);
    }
  }
}

function gatherFormFields(
  types: Ref<Types>,
  doc: Ref<Json>,
  schema: Ref<Json>,
  multipart: boolean,
  fields: Mut<FormField[]>,
  depth: usize,
): boolean {
  const target = resolved(doc, schema);
  if (target === undefined || !(target instanceof Map) || depth > 64)
    return false;
  const all = member(target, "allOf");
  if (all !== undefined && Array.isArray(all)) {
    for (const m of all)
      if (!gatherFormFields(types, doc, m, multipart, fields, depth + 1))
        return false;
    if (member(target, "properties") !== undefined)
      gatherFormProperties(types, doc, target, multipart, fields);
    return true;
  }
  const properties = member(target, "properties");
  const extra = member(target, "additionalProperties");
  const type = text(member(target, "type"));
  if (properties === undefined && extra === undefined && type !== "object")
    return false;
  gatherFormProperties(types, doc, target, multipart, fields);
  return true;
}

function requestBodyOf(
  types: Ref<Types>,
  doc: Ref<Json>,
  op: Ref<Json>,
): { body: RequestBody } | { skipped: string } {
  const request = member(op, "requestBody");
  if (request === undefined) return { body: { kind: "none" } };
  const requested = resolved(doc, request!);
  if (requested === undefined)
    return { skipped: "unresolved requestBody $ref" };
  const content = member(requested!, "content");
  if (!hasContent(content)) return { body: { kind: "none" } };
  const json = jsonContent(content);
  if (json !== undefined) {
    const schema = member(json!, "schema");
    return {
      body: {
        kind: "json",
        type: schema === undefined ? "Json" : types.of(schema!, 0),
      },
    };
  }
  const multipart = contentOf(content, "multipart/form-data");
  if (multipart !== undefined) {
    const schema = member(multipart!, "schema");
    if (schema === undefined) return { body: { kind: "multipart_raw" } };
    let fields: FormField[] = [];
    if (!gatherFormFields(types, doc, schema!, true, fields, 0))
      return {
        skipped: "multipart/form-data request body schema must be an object",
      };
    if (fields.length === 0) return { body: { kind: "multipart_raw" } };
    return { body: { kind: "multipart", fields } };
  }
  const form = contentOf(content, "application/x-www-form-urlencoded");
  if (form !== undefined) {
    const schema = member(form!, "schema");
    if (schema === undefined) return { body: { kind: "form_raw" } };
    let fields: FormField[] = [];
    if (!gatherFormFields(types, doc, schema!, false, fields, 0))
      return {
        skipped:
          "application/x-www-form-urlencoded request body schema must be an object",
      };
    if (fields.length === 0) return { body: { kind: "form_raw" } };
    return { body: { kind: "form", fields } };
  }
  const binary = rawBinaryContent(doc, content);
  if (binary !== undefined)
    return { body: { kind: "binary", mediaType: binary! } };
  let kinds: string[] = [];
  if (content !== undefined && content instanceof Map) {
    for (const [k, _v] of content!) kinds.push(oneLine(k));
  }
  return {
    skipped: `unsupported request body media type (${kinds.join(", ")})`,
  };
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

function formObjectType(fields: Ref<FormField[]>): string {
  let parts: string[] = [];
  for (const f of fields)
    parts.push(`${key(f.name)}${f.optional ? "?" : ""}: ${f.type}`);
  return `{ ${parts.join("; ")} }`;
}

function formAppendStmt(
  targetVar: string,
  f: Ref<FormField>,
  valExpr: string,
): string {
  const name = JSON.stringify(f.name);
  if (f.kind === "file")
    return `await fsh_append_file(${targetVar}, ${name}, ${valExpr});`;
  if (f.kind === "files")
    return `for (const fsh_item of ${valExpr}) await fsh_append_file(${targetVar}, ${name}, fsh_item);`;
  if (f.kind === "scalar_array")
    return `for (const fsh_item of ${valExpr}) ${targetVar}.append(${name}, \`\${fsh_item}\`);`;
  if (f.kind === "json")
    return `${targetVar}.append(${name}, JSON.stringify(${valExpr}));`;
  const textExpr = f.type === "string" ? valExpr : `\`\${${valExpr}}\``;
  return `${targetVar}.append(${name}, ${textExpr});`;
}

function formFieldLine(targetVar: string, f: Ref<FormField>): string {
  const prop = `body${key(f.name) === f.name ? `.${f.name}` : `[${JSON.stringify(f.name)}]`}`;
  if (!f.optional && !f.nullable)
    return `    ${formAppendStmt(targetVar, f, prop)}\n`;
  if (f.optional && !f.nullable)
    return `    if (${prop} !== undefined) { const fsh_v = ${prop}!; ${formAppendStmt(targetVar, f, "fsh_v")} }\n`;
  if (!f.optional && f.nullable)
    return `    { const fsh_v = ${prop}; if (fsh_v !== null) { ${formAppendStmt(targetVar, f, "fsh_v")} } }\n`;
  return `    if (${prop} !== undefined) { const fsh_v = ${prop}!; if (fsh_v !== null) { ${formAppendStmt(targetVar, f, "fsh_v")} } }\n`;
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
  if (o.body.kind === "json") params.push(`body: ${o.body.type}`);
  else if (o.body.kind === "multipart")
    params.push(`body: ${formObjectType(o.body.fields)}`);
  else if (o.body.kind === "multipart_raw") params.push("body: FormData");
  else if (o.body.kind === "form")
    params.push(`body: ${formObjectType(o.body.fields)}`);
  else if (o.body.kind === "form_raw") params.push("body: URLSearchParams");
  else if (o.body.kind === "binary")
    params.push("body: Uint8Array | Blob | File");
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
  const verb = JSON.stringify(o.method.toUpperCase());
  let sent: string;
  if (o.body.kind === "none")
    sent = `await fsh_send(this.base, ${verb}, ${target}, null)`;
  else if (o.body.kind === "json")
    sent = `await fsh_send(this.base, ${verb}, ${target}, JSON.stringify(body))`;
  else if (o.body.kind === "multipart") {
    lines += `    let fsh_form = new FormData();\n`;
    for (const f of o.body.fields) lines += formFieldLine("fsh_form", f);
    sent = `await fsh_send_body(this.base, ${verb}, ${target}, fsh_form, null)`;
  } else if (o.body.kind === "multipart_raw") {
    sent = `await fsh_send_body(this.base, ${verb}, ${target}, body, null)`;
  } else if (o.body.kind === "form") {
    lines += `    let fsh_params = new URLSearchParams();\n`;
    for (const f of o.body.fields) lines += formFieldLine("fsh_params", f);
    sent = `await fsh_send_body(this.base, ${verb}, ${target}, fsh_params, "application/x-www-form-urlencoded")`;
  } else if (o.body.kind === "form_raw") {
    sent = `await fsh_send_body(this.base, ${verb}, ${target}, body, "application/x-www-form-urlencoded")`;
  } else {
    const media = o.body.mediaType;
    if (media.includes("*")) {
      lines += `    const fsh_type = fsh_raw_type(body, "application/octet-stream");\n`;
      lines += `    const fsh_bytes = await fsh_raw_bytes(body);\n`;
      sent = `await fsh_send_body(this.base, ${verb}, ${target}, fsh_bytes, fsh_type)`;
    } else {
      lines += `    const fsh_bytes = await fsh_raw_bytes(body);\n`;
      sent = `await fsh_send_body(this.base, ${verb}, ${target}, fsh_bytes, ${JSON.stringify(media)})`;
    }
  }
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

function uploadHelpers(
  needsSendBody: boolean,
  needsAppendFile: boolean,
  needsRawBytes: boolean,
  needsRawType: boolean,
): string {
  let out = "";
  if (needsSendBody) {
    out +=
      `async function fsh_send_body(\n` +
      `  base: string,\n` +
      `  method: string,\n` +
      `  path: string,\n` +
      `  body: FormData | URLSearchParams | u8[],\n` +
      `  contentType: string | null,\n` +
      `): Promise<Response> throws ClientError {\n` +
      `  let headers = new Headers();\n` +
      `  if (contentType !== null) headers.set("content-type", contentType);\n` +
      `  const init: RequestInit = { method, headers, body };\n` +
      `  let res: Response;\n` +
      `  try {\n` +
      `    res = await fetch((base.endsWith("/") ? base.slice(0, -1) : base) + path, init);\n` +
      `  } catch (e) {\n` +
      `    throw new ClientError(0, e.message);\n` +
      `  }\n` +
      `  if (!res.ok) {\n` +
      `    const text = await res.text();\n` +
      `    const ct = (res.headers.get("content-type") ?? "").split(";")[0].trim().toLowerCase();\n` +
      `    let problem: ProblemDetails | null = null;\n` +
      `    if (ct === "application/problem+json") {\n` +
      `      try {\n` +
      `        problem = JSON.parse<ProblemDetails>(text);\n` +
      `      } catch (_e) {}\n` +
      `    }\n` +
      `    throw new ClientError(res.status, text, problem);\n` +
      `  }\n` +
      `  return res;\n` +
      `}\n`;
  }
  if (needsAppendFile) {
    out +=
      `async function fsh_append_file(\n` +
      `  form: Mut<FormData>,\n` +
      `  name: string,\n` +
      `  value: Ref<Blob | File>,\n` +
      `): Promise<void> {\n` +
      `  if (value instanceof File) form.append(name, value.clone());\n` +
      `  else {\n` +
      `    const bytes = await value.bytes();\n` +
      `    form.append(name, new File([bytes], "blob", { type: value.type.clone() }));\n` +
      `  }\n` +
      `}\n`;
  }
  if (needsRawBytes) {
    out +=
      `async function fsh_raw_bytes(value: Uint8Array | Blob | File): Promise<u8[]> {\n` +
      `  if (value instanceof Blob) return await value.bytes();\n` +
      `  if (value instanceof File) return await value.bytes();\n` +
      `  return value;\n` +
      `}\n`;
  }
  if (needsRawType) {
    out +=
      `function fsh_raw_type(value: Ref<Uint8Array | Blob | File>, fallback: string): string {\n` +
      `  if (value instanceof Blob && value.type !== "") return value.type;\n` +
      `  if (value instanceof File && value.type !== "") return value.type;\n` +
      `  return fallback;\n` +
      `}\n`;
  }
  return out;
}

// The Fish source of the client the document `doc` describes, along with any operations left out,
// or why it can't be made, said of the file.
export function clientSource(
  doc: Json,
): { source: string; skipped: SkippedOperation[] } | { problem: string } {
  const problem = documentProblem(doc);
  const paths = member(doc, "paths");
  if (problem !== undefined || paths === undefined || !(paths instanceof Map))
    return { problem: problem ?? "" };
  const made = schemaTypes(doc);
  const types = made.types;
  let out = made.declared;
  out += `export default class Client {\n  base: string;\n  constructor(base: string) {\n    this.base = base;\n  }\n`;
  let names = new Set<string>();
  let skipped: SkippedOperation[] = [];
  let needsSendBody = false;
  let needsAppendFile = false;
  let needsRawBytes = false;
  let needsRawType = false;
  for (const [path, item] of paths) {
    if (!(item instanceof Map)) continue;
    for (const method of VERBS) {
      const op = member(item, method);
      if (op === undefined || !(op instanceof Map)) continue;
      const id = oneLine(text(member(op, "operationId")));
      const req = requestBodyOf(types, doc, op);
      if ("skipped" in req) {
        const entry: SkippedOperation = {
          method: method.toUpperCase(),
          path: oneLine(path),
          operationId: id,
          reason: oneLine(req.skipped),
        };
        const tag = id !== "" ? ` (${id})` : "";
        out += `  // left out: ${entry.method} ${entry.path}${tag}: ${entry.reason}\n`;
        skipped.push(entry);
        continue;
      }
      const body = req.body;
      if (
        body.kind === "multipart" ||
        body.kind === "multipart_raw" ||
        body.kind === "form" ||
        body.kind === "form_raw" ||
        body.kind === "binary"
      )
        needsSendBody = true;
      if (body.kind === "multipart") {
        for (const f of body.fields) {
          if (f.kind === "file" || f.kind === "files") needsAppendFile = true;
        }
      }
      if (body.kind === "binary") {
        needsRawBytes = true;
        if (body.mediaType.includes("*")) needsRawType = true;
      }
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
        body,
        answer: answered.answer,
        gives: answered.gives,
      });
    }
  }
  const helpers = uploadHelpers(
    needsSendBody,
    needsAppendFile,
    needsRawBytes,
    needsRawType,
  );
  return { source: `${out}}\n${helpers}`, skipped };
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
