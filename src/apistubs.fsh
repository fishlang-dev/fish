// `fishc openapi import`: an OpenAPI 3.0 or 3.1 document made the Fish source of a server for it, a
// type per named schema and per operation's query, and a std Router with a typed handler per
// operation whose body is `todo()`, served from `main`.
import { member } from "./breaking.fsh";
import {
  answerOf,
  documentProblem,
  hasContent,
  jsonContent,
  key,
  parametersOf,
  resolved,
  schemaTypes,
  text,
  VERBS,
} from "./apiclient.fsh";
import { ident, methodName } from "./routeclient.fsh";

// `/pets/{petId}` as the router writes it, `/pets/:petId`; undefined for a param that is only part
// of a segment, which the router can't match.
function routePath(path: string): string | undefined {
  let out: string[] = [];
  for (const s of path.split("/")) {
    if (!s.includes("{") && !s.includes("}")) out.push(s);
    else if (/^\{[^{}]+\}$/.test(s)) out.push(`:${ident(s.slice(1, -1))}`);
    else return undefined;
  }
  return out.join("/");
}

function kindsOf(content: Ref<Json> | undefined): string[] {
  let out: string[] = [];
  if (content === undefined || !(content instanceof Map)) return out;
  for (const [kind, _c] of content) out.push(kind);
  return out;
}

function oneLine(s: string): string {
  return s.replace(/\s+/g, " ").trim();
}

// The server source for `doc`, read from the file `from`, or why it can't be made, said of the file.
export function stubsSource(
  doc: Json,
  from: string,
): { source: string } | { problem: string } {
  const problem = documentProblem(doc);
  const paths = member(doc, "paths");
  if (problem !== undefined || paths === undefined || !(paths instanceof Map))
    return { problem: problem ?? "" };
  const made = schemaTypes(doc);
  const types = made.types;
  let used = new Set<string>();
  for (const [_k, v] of types.names) used.add(v);
  let queries = "";
  let routes = "";
  for (const [path, item] of paths) {
    if (!(item instanceof Map)) continue;
    const route = routePath(path);
    for (const method of VERBS) {
      const op = member(item, method);
      if (op === undefined || !(op instanceof Map)) continue;
      const label = `${method.toUpperCase()} ${oneLine(path)}`;
      if (route === undefined) {
        routes += `  // left out: ${label}: the router matches a path param only as a whole segment\n`;
        continue;
      }
      const id = oneLine(text(member(op, "operationId")));
      const summary = oneLine(text(member(op, "summary")));
      routes += `  // ${id !== "" ? `${id}: ` : ""}${label}${summary !== "" ? ` - ${summary}` : ""}\n`;
      const params = parametersOf(types, item, op);
      if (params.path.length > 0)
        routes += `  // path: ${params.path.map((p) => `_req.params.${oneLine(ident(p.name))} (${oneLine(p.type)})`).join(", ")}\n`;
      if (params.query.length > 0) {
        const base =
          id !== "" ? ident(id) : methodName(method, path.replace(/[{}]/g, ""));
        let name = `${base.charAt(0).toUpperCase()}${base.slice(1)}Query`;
        while (used.has(name)) name = `${name}_`;
        used.add(name);
        let fields: string[] = [];
        for (const q of params.query)
          fields.push(`${key(q.name)}${q.optional ? "?" : ""}: ${q.type}`);
        queries += `export type ${name} = { ${fields.join("; ")} };\n`;
        routes += `  // query: _req.query<${name}>()\n`;
      }
      const request = member(op, "requestBody");
      const requested =
        request === undefined ? undefined : resolved(doc, request!);
      const content =
        requested === undefined ? undefined : member(requested!, "content");
      const json = jsonContent(content);
      let args = "_req";
      // A GET request carries no body, so its handler can't take one.
      if (json !== undefined && method !== "get") {
        const schema = member(json!, "schema");
        args += `, _body: ${schema === undefined ? "Json" : types.of(schema!, 0)}`;
      } else if (hasContent(content))
        routes += `  // body: ${kindsOf(content).map((k) => oneLine(k)).join(" or ")}, read from _req\n`;
      const answered = answerOf(types, op);
      const gives =
        answered.gives === "json"
          ? answered.answer!
          : answered.gives === "void"
            ? "void"
            : "Response";
      routes += `  app.${method}(${JSON.stringify(route!)}, async (${args}): Promise<${gives}> => {\n    todo();\n  });\n`;
    }
  }
  const info = member(doc, "info");
  const title = info === undefined ? "" : oneLine(text(member(info!, "title")));
  let out = `// The server ${title !== "" ? `for ${title}` : "its document describes"}, as \`fishc openapi import ${oneLine(from)}\` wrote it: a type per\n// schema, and a std Router with a handler per operation, each todo() until it is written.\n`;
  if (made.declared !== "" || queries !== "")
    out += `\n${made.declared}${queries}`;
  out += `\nfunction routes(): Router {\n  let app = new Router();\n${routes}  return app;\n}\n`;
  out += `\nasync function main(): Promise<void> throws IoError {\n  const app = routes();\n  await serve({ port: 3000 }, app.handler());\n}\n`;
  return { source: out };
}
