// Typed routes: the route table a check fills in, the OpenAPI document made from it, and
// `fishc openapi` run as the native fishc.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze, indented } from "../../src/main.fsh";
import { docsPage } from "../../src/apidocs.fsh";
import { breakingChanges } from "../../src/breaking.fsh";
import { leftOutWarning, openapiOf } from "../../src/openapi.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { fishc, ran, read, removed, same, scratch } from "./support.fsh";

// The routes a check of `src` records, in the order they are written, each as a line.
function routesOf(src: string): string {
  const dir = scratch("fish-openapi-");
  let found: { start: usize; line: string }[] = [];
  try {
    const file = join(dir, "main.fsh");
    writeFileSync(file, src);
    const made = analyze(cachedSession(), src, file);
    for (const [node, r] of [...made.checked.tables.routes]) {
      const on =
        r.router === undefined
          ? "?"
          : made.checked.tables.arenas.localOf(r.router!).name;
      const child =
        r.child === undefined
          ? "?"
          : made.checked.tables.arenas.localOf(r.child!).name;
      const body =
        r.body === undefined ? "-" : made.checked.tables.typing.show(r.body!);
      const response =
        r.response === undefined
          ? "-"
          : made.checked.tables.typing.show(r.response!);
      const line = r.mount
        ? `mount ${r.path ?? "?"} on ${on}: ${child}`
        : `${r.method ?? "?"} ${r.path ?? "?"} on ${on}: ${body} -> ${response}`;
      found.push({ start: node.start, line });
    }
  } catch (e) {
    assert(false, `the check failed: ${e.message}`);
  }
  removed(dir);
  found.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return found.map((f) => f.line).join("\n");
}

test(
  "a check records the routes an openapi document is made from: typed, untyped and mounted",
  () => {
    const src = `async function main(): Promise<void> {
  let api = new Router();
  api.post("/users", async (_req, body: string[]): Promise<boolean> => body.length > 0);
  api.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  api.all("/health", async (_req): Promise<boolean> => true);
  let app = new Router();
  app.route("/api", api);
  app.route("delete", "/sessions", async (_req): Promise<void> => {});
  const path = "/computed";
  app.get(path, async (_req) => new Response("x"));
  const res = await app.handle(new Request("http://h/api/health"));
  console.log(res.status);
}
`;
    same(
      routesOf(src),
      `POST /users on api: string[] -> boolean
GET /users/:id on api: - -> -
ALL /health on api: - -> boolean
mount /api on app: api
DELETE /sessions on app: - -> void
GET ? on app: - -> -`,
      "the routes",
    );
  },
  { timeout: 60_000 },
);

// The document of `src`'s routes laid out as `fishc openapi` prints it, and the routes it
// leaves out, each as its call's text and why.
function documented(src: string): { document: string; left: string[] } {
  const dir = scratch("fish-openapi-");
  let out: { document: string; left: string[] } = { document: "", left: [] };
  try {
    const file = join(dir, "main.fsh");
    writeFileSync(file, src);
    const made = analyze(cachedSession(), src, file);
    const got = openapiOf(made.checked.tables, "shop", "1.2.0");
    out.document = indented(got.document);
    for (const l of got.left)
      out.left.push(
        `${src.slice(l.start as i64, l.end as i64)}: ${leftOutWarning(l, false).message}`,
      );
  } catch (e) {
    assert(false, `the check failed: ${e.message}`);
  }
  removed(dir);
  return out;
}

// A document titled as `documented` titles one, of `paths` and the schemas kept by name.
function document(paths: string, schemas: string = ""): string {
  return indented(
    `{"openapi":"3.1.0","info":{"title":"shop","version":"1.2.0"},"paths":{${paths}}${schemas === "" ? "" : `,"components":{"schemas":{${schemas}}}`}}`,
  );
}

// The responses of a handler answering with `schema`, of one that reads a body, and of one that
// says nothing of what it answers with; and a request body of `schema` read from JSON or a form.
function ok(schema: string): string {
  return `"200":{"description":"OK","content":{"application/json":{"schema":${schema}}}}`;
}
const PROBLEM_SCHEMAS = `"ProblemDetails":{"type":"object","properties":{"detail":{"type":"string"},"errors":{"type":"array","items":{"$ref":"#/components/schemas/ValidationIssue"}},"status":{"type":"integer"},"title":{"type":"string"},"truncated":{"type":"boolean"},"type":{"type":"string"}},"required":["detail","status","title","type"]},"ValidationIssue":{"type":"object","properties":{"expected":{"type":"string"},"message":{"type":"string"},"path":{"type":"string"}},"required":["expected","message","path"]}`;
const REFUSED = `"400":{"description":"Bad Request","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}},"415":{"description":"Unsupported Media Type","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}}`;
function formed(schema: string): string {
  return `"requestBody":{"required":true,"content":{"application/json":{"schema":${schema}},"application/x-www-form-urlencoded":{"schema":${schema}},"multipart/form-data":{"schema":${schema}}}}`;
}
const UNTYPED = `"responses":{"default":{"description":"the handler's own response"}}`;

// A program whose main adds `routes` to a router `app`, after `declarations`.
function program(declarations: string, routes: string): string {
  return `${declarations}async function main(): Promise<void> {
  let app = new Router();
${routes}  const res = await app.handle(new Request("http://h/"));
  console.log(res.status);
}
`;
}

test(
  "an openapi schema describes an object as JSON writes it: numbers, optional fields, literals and a C-like enum",
  () => {
    const made = documented(
      program(
        `enum Color { Red, Green }
type NewItem = { price: f64; note?: string };
type Item = { id: u32; price: f64; note?: string; color: Color; size: "s" | "m"; live: boolean };
`,
        `  app.post("/items", async (_req, body: NewItem): Promise<Item> => ({ id: 1, price: body.price, color: Color.Red, size: "s", live: true }));
`,
      ),
    );
    const taken = `{"type":"object","properties":{"note":{"type":"string"},"price":{"type":"number"}},"required":["price"]}`;
    const given = `{"type":"object","properties":{"color":{"enum":[0,1]},"id":{"type":"integer"},"live":{"type":"boolean"},"note":{"type":"string"},"price":{"type":"number"},"size":{"enum":["m","s"]}},"required":["color","id","live","price","size"]}`;
    same(
      made.document,
      document(
        `"/items":{"post":{${formed(taken)},"responses":{${ok(given)},${REFUSED}}}}`,
        PROBLEM_SCHEMAS,
      ),
      "the document",
    );
    same(made.left.join("\n"), "", "the routes left out");
  },
  { timeout: 60_000 },
);

test(
  "an openapi schema describes arrays, tuples, a value or null, and a Map with string keys",
  () => {
    const made = documented(
      program(
        "",
        `  app.get("/names", async (_req): Promise<string[]> => ["a"]);
  app.get("/pair", async (_req): Promise<[i64, string]> => [1, "a"]);
  app.get("/next", async (_req): Promise<string | null> => null);
  app.get("/counts", async (_req): Promise<Map<string, i64>> => new Map<string, i64>());
`,
      ),
    );
    const names = `{"type":"array","items":{"type":"string"}}`;
    const pair = `{"type":"array","prefixItems":[{"type":"integer"},{"type":"string"}],"minItems":2,"items":false}`;
    const next = `{"anyOf":[{"type":"string"},{"type":"null"}]}`;
    const counts = `{"type":"object","additionalProperties":{"type":"integer"}}`;
    same(
      made.document,
      document(
        `"/names":{"get":{"responses":{${ok(names)}}}},"/pair":{"get":{"responses":{${ok(pair)}}}},"/next":{"get":{"responses":{${ok(next)}}}},"/counts":{"get":{"responses":{${ok(counts)}}}}`,
      ),
      "the document",
    );
  },
  { timeout: 60_000 },
);

test(
  "an openapi schema describes a data enum as the shapes its members are written in, and a handler giving nothing as 204",
  () => {
    const made = documented(
      program(
        `@derive(Json)
enum Cmd { Move(i64, i64), Say(string), Stop }
`,
        `  app.post("/run", async (_req, body: Cmd): Promise<void> => {
    console.log(JSON.stringify(body));
  });
`,
      ),
    );
    const move = `{"type":"object","properties":{"Move":{"type":"array","prefixItems":[{"type":"integer"},{"type":"integer"}],"minItems":2,"items":false}},"required":["Move"]}`;
    const say = `{"type":"object","properties":{"Say":{"type":"string"}},"required":["Say"]}`;
    const cmd = `{"anyOf":[${move},${say},{"const":"Stop"}]}`;
    same(
      made.document,
      document(
        `"/run":{"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":${cmd}}}},"responses":{"204":{"description":"No Content"},${REFUSED}}}}`,
        PROBLEM_SCHEMAS,
      ),
      "the document",
    );
  },
  { timeout: 60_000 },
);

test(
  "an openapi document keeps a class and a type that holds itself under components, referred to where they are used",
  () => {
    const made = documented(
      program(
        `type Tree = { v: i64; kids: Tree[] };
@derive(Json)
class Tag {
  constructor(public name: string, public parent: Tag | null) {}
}
`,
        `  app.get("/tree", async (_req): Promise<Tree> => ({ v: 1, kids: [] }));
  app.get("/tags/:tag", async (req): Promise<Tag> => new Tag(req.param("tag"), null));
`,
      ),
    );
    const tree = `{"type":"object","properties":{"kids":{"type":"array","items":{"$ref":"#/components/schemas/Tree"}},"v":{"type":"integer"}},"required":["kids","v"]}`;
    const tag = `{"type":"object","properties":{"name":{"type":"string"},"parent":{"anyOf":[{"$ref":"#/components/schemas/Tag"},{"type":"null"}]}},"required":["name","parent"]}`;
    const named = `"parameters":[{"name":"tag","in":"path","required":true,"schema":{"type":"string"}}]`;
    same(
      made.document,
      document(
        `"/tree":{"get":{"responses":{${ok(`{"$ref":"#/components/schemas/Tree"}`)}}}},"/tags/{tag}":{"get":{${named},"responses":{${ok(`{"$ref":"#/components/schemas/Tag"}`)}}}}`,
        `"Tag":${tag},"Tree":${tree}`,
      ),
      "the document",
    );
  },
  { timeout: 60_000 },
);

test(
  "an openapi schema describes a class's fields as its JSON attributes write them: renamed, skipped and defaulted",
  () => {
    const made = documented(
      program(
        `@derive(Json)
class Account {
  @json.rename("user_id") id: i64 = 0;
  @json.skip note: string | null = null;
  @json.default(1) age: i64 = 0;
}
`,
        `  app.get("/me", async (_req): Promise<Account> => new Account());
`,
      ),
    );
    const account = `{"type":"object","properties":{"age":{"type":"integer"},"user_id":{"type":"integer"}},"required":["user_id"]}`;
    same(
      made.document,
      document(
        `"/me":{"get":{"responses":{${ok(`{"$ref":"#/components/schemas/Account"}`)}}}}`,
        `"Account":${account}`,
      ),
      "the document",
    );
  },
  { timeout: 60_000 },
);

test(
  "an openapi document puts a mounted router's routes under its prefixes, a route for every method under each, and leaves out what it can't place",
  () => {
    const src = `async function main(): Promise<void> {
  let users = new Router();
  users.get("/", async (_req) => new Response("all"));
  users.get("/:id", async (_req): Promise<boolean> => true);
  let api = new Router();
  api.route("/users", users);
  let app = new Router();
  app.route("/api", api);
  app.get("/ping", async (_req): Promise<boolean> => true);
  app.all("/ping", async (_req) => new Response("pong"));
  app.route("PURGE", "/cache", async (_req) => new Response("gone"));
  const computed = "/computed";
  app.get(computed, async (_req) => new Response("x"));
  let other = new Router();
  other.get("/x", async (_req) => new Response("x"));
  app.route(computed, other);
  const res = await app.handle(new Request("http://h/ping"));
  console.log(res.status);
}
`;
    const made = documented(src);
    const id = `"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}]`;
    const every = ["post", "put", "patch", "delete"]
      .map((m) => `"${m}":{${UNTYPED}}`)
      .join(",");
    same(
      made.document,
      document(
        `"/api/users":{"get":{${UNTYPED}}},"/api/users/{id}":{"get":{${id},"responses":{${ok(`{"type":"boolean"}`)}}}},"/ping":{"get":{"responses":{${ok(`{"type":"boolean"}`)}}},${every}}`,
      ),
      "the document",
    );
    same(
      made.left.join("\n"),
      `app.route("PURGE", "/cache", async (_req) => new Response("gone")): this route is left out of the document: OpenAPI has no operation for the method 'PURGE'
app.get(computed, async (_req) => new Response("x")): this route is left out of the document: its path isn't written as a string
other.get("/x", async (_req) => new Response("x")): this route is left out of the document: its router is mounted under a prefix that isn't written as a string, or in a router that isn't held in a local variable`,
      "the routes left out",
    );
  },
  { timeout: 60_000 },
);

const BEFORE = `{"openapi":"3.1.0","info":{"title":"t","version":"1"},"paths":{"/users":{"get":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"array","items":{"$ref":"#/components/schemas/User"}}}}}}},"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"$ref":"#/components/schemas/NewUser"}}}},"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}}},"/users/{id}":{"delete":{"responses":{"204":{"description":"No Content"}}}},"/ping":{"put":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"boolean"}}}}}}}},"components":{"schemas":{"NewUser":{"type":"object","properties":{"age":{"type":"number"},"count":{"type":"integer"},"name":{"type":"string"},"role":{"enum":["admin","user"]}},"required":["name"]},"User":{"type":"object","properties":{"email":{"type":"string"},"id":{"type":"integer"},"name":{"type":"string"},"next":{"anyOf":[{"$ref":"#/components/schemas/User"},{"type":"null"}]}},"required":["email","id","name","next"]}}}}`;

test("an openapi diff reports what breaks a client: removed routes and response fields, newly required and narrowed request fields", () => {
  const after = BEFORE.replace(
    `,"/users/{id}":{"delete":{"responses":{"204":{"description":"No Content"}}}}`,
    "",
  )
    .replace(
      `"age":{"type":"number"},"count":{"type":"integer"}`,
      `"age":{"type":"integer"},"count":{"type":"number"},"email":{"type":"string"}`,
    )
    .replace(
      `"role":{"enum":["admin","user"]}},"required":["name"]`,
      `"role":{"enum":["admin"]}},"required":["email","name"]`,
    )
    .replace(
      `"properties":{"email":{"type":"string"},"id"`,
      `"properties":{"id"`,
    )
    .replace(
      `"required":["email","id","name","next"]`,
      `"required":["id","name","next"]`,
    )
    .replace(
      `"/ping":{"put":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"boolean"}}}}}}}`,
      `"/ping":{"put":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"type":"string"}}}},"responses":{"204":{"description":"No Content"}}}}`,
    );
  try {
    same(
      breakingChanges(BEFORE, after).join("\n"),
      [
        "removed route: DELETE /users/{id}",
        "newly required request body: PUT /ping",
        "removed response body: PUT /ping",
        "removed response field: GET /users response[].email",
        "narrowed request type: POST /users body.age accepted number, now integer",
        'narrowed request type: POST /users body.role accepted "admin" | "user", now "admin"',
        "newly required request field: POST /users body.email",
        "removed response field: POST /users response.email",
      ].join("\n"),
      "the breaking changes",
    );
    same(breakingChanges(BEFORE, BEFORE).join("\n"), "", "the same document");
  } catch (e) {
    assert(false, `a document doesn't read: ${e.message}`);
  }
});

const SERVICE = `type NewUser = { name: string };
type User = { id: i64; name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<User> => ({ id: 1, name: body.name }));
  const path = "/computed";
  app.get(path, async (_req) => new Response("x"));
  const res = await app.handle(new Request("http://h/computed"));
  console.log(res.status);
}
`;

const SERVICE_DOCUMENT = `{"openapi":"3.1.0","info":{"title":"main.fsh","version":"0.0.0"},"paths":{"/users":{"post":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}},"application/x-www-form-urlencoded":{"schema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}},"multipart/form-data":{"schema":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}}}},"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"id":{"type":"integer"},"name":{"type":"string"}},"required":["id","name"]}}}},"400":{"description":"Bad Request","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}},"415":{"description":"Unsupported Media Type","content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/ProblemDetails"}}}}}}}},"components":{"schemas":{${PROBLEM_SCHEMAS}}}}`;

// A directory holding `files`, each a name and its text.
function project(files: Ref<[string, string][]>): string {
  const dir = scratch("fish-openapi-");
  try {
    for (const [name, text] of files) writeFileSync(join(dir, name), text);
  } catch (e) {
    assert(false, `can't write the fixture: ${e.message}`);
  }
  return dir;
}

// The warning `fishc openapi` gives for SERVICE's route with a computed path.
function serviceLeftOut(): string {
  const call = `app.get(path, async (_req) => new Response("x"))`;
  return `main.fsh:7:3: warning[W0003]: this route is left out of the document: its path isn't written as a string\n 7 |   ${call};\n   |   ${"^".repeat(call.length)}\n`;
}

test(
  "fishc openapi prints a program's document, names a route it leaves out, and -o writes the same text",
  () => {
    const dir = project([["main.fsh", SERVICE]]);
    const left = serviceLeftOut();
    ran(
      fishc(dir, ["openapi", "main.fsh"]),
      0,
      `${SERVICE_DOCUMENT}\n`,
      left,
      "the compact document on stdout",
    );
    const document = `${indented(SERVICE_DOCUMENT)}\n`;
    ran(
      fishc(dir, ["openapi", "main.fsh", "--pretty"]),
      0,
      document,
      left,
      "--pretty",
    );
    ran(
      fishc(dir, ["openapi", "main.fsh", "--pretty", "-o", "api.json"]),
      0,
      "",
      left,
      "the document written to a file",
    );
    same(read(join(dir, "api.json")), document, "the file -o wrote");
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "fishc openapi --strict exits 1 when a route is left out, after writing the document",
  () => {
    const dir = project([["main.fsh", SERVICE]]);
    ran(
      fishc(dir, ["openapi", "main.fsh", "--strict", "-o", "api.json"]),
      1,
      "",
      `${serviceLeftOut()}fishc openapi: --strict: 1 route is left out of the document\n`,
      "--strict with a route left out",
    );
    same(
      read(join(dir, "api.json")),
      `${SERVICE_DOCUMENT}\n`,
      "the file --strict still wrote",
    );
    removed(dir);
    const typed = project([
      [
        "main.fsh",
        SERVICE.replace(
          `  const path = "/computed";\n  app.get(path, async (_req) => new Response("x"));\n`,
          "",
        ),
      ],
    ]);
    const kept = fishc(typed, ["openapi", "main.fsh", "--strict"]);
    assert(
      kept.code === 0 && kept.err === "",
      `--strict with every route described:\ncode ${kept.code}\nstderr:\n${kept.err}`,
    );
    removed(typed);
  },
  { timeout: 120_000 },
);

test(
  "fishc openapi takes its title and version from the package's manifest",
  () => {
    const dir = project([
      [
        "fish.toml",
        `[package]\nname = "shop"\nversion = "1.2.0"\nentry = "main.fsh"\n`,
      ],
      ["main.fsh", SERVICE],
    ]);
    const got = fishc(dir, ["openapi", "main.fsh"]);
    same(
      got.out,
      `${SERVICE_DOCUMENT.replace(`"title":"main.fsh","version":"0.0.0"`, `"title":"shop","version":"1.2.0"`)}\n`,
      "the document of a package's entry",
    );
    const named = fishc(dir, [
      "openapi",
      "main.fsh",
      "--title",
      "Shop API",
      "--version",
      "2.0.0",
    ]);
    same(
      named.out,
      `${SERVICE_DOCUMENT.replace(`"title":"main.fsh","version":"0.0.0"`, `"title":"Shop API","version":"2.0.0"`)}\n`,
      "--title and --version over the manifest's",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "fishc openapi prints a compile error as fishc check does, and its usage for no file or a flag it doesn't take",
  () => {
    const dir = project([
      [
        "main.fsh",
        `async function main(): Promise<void> {\n  let app = new Router();\n  app.get("/n", async (_req): Promise<i64> => "one");\n}\n`,
      ],
    ]);
    const bad = fishc(dir, ["openapi", "main.fsh"]);
    const checked = fishc(dir, ["check", "main.fsh"]);
    assert(
      bad.code === 1 && bad.out === "" && bad.err.includes("error[E0"),
      `a program that doesn't check:\ncode ${bad.code}\nstdout:\n${bad.out}\nstderr:\n${bad.err}`,
    );
    same(bad.err, checked.err, "the error as fishc check prints it");
    ran(
      fishc(dir, ["openapi"]),
      2,
      "",
      "usage: fishc openapi <file.fsh> [--pretty] [--title <title>] [--version <version>] [--strict] [-o <out>] [--diff <baseline.json>]\n       fishc openapi diff <old> <new> [--json]\n       fishc openapi import <api.yaml|api.json> [-o <out.fsh>]\n",
      "no file",
    );
    ran(
      fishc(dir, ["openapi", "main.fsh", "--release"]),
      2,
      "",
      "usage: fishc openapi <file.fsh> [--pretty] [--title <title>] [--version <version>] [--strict] [-o <out>] [--diff <baseline.json>]\n       fishc openapi diff <old> <new> [--json]\n       fishc openapi import <api.yaml|api.json> [-o <out.fsh>]\n",
      "a flag it doesn't take",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "fishc openapi --diff passes a program against its own saved document and fails one whose contract broke",
  () => {
    const dir = project([
      ["main.fsh", SERVICE],
      ["base.json", SERVICE_DOCUMENT],
    ]);
    const left = fishc(dir, ["openapi", "main.fsh"]).err;
    ran(
      fishc(dir, ["openapi", "main.fsh", "--diff", "base.json"]),
      0,
      "no breaking changes from base.json\n",
      left,
      "the same contract",
    );
    try {
      writeFileSync(
        join(dir, "main.fsh"),
        SERVICE.replace(
          "type NewUser = { name: string };",
          "type NewUser = { name: string; email: string };",
        )
          .replace(
            "type User = { id: i64; name: string };",
            "type User = { id: i64 };",
          )
          .replace("name: body.name", ""),
      );
    } catch (e) {
      assert(false, `can't edit the program: ${e.message}`);
    }
    const broke = fishc(dir, [
      "openapi",
      "main.fsh",
      "--diff",
      "base.json",
      "-o",
      "next.json",
    ]);
    same(
      `${broke.code}\n${broke.out}`,
      "1\nnewly required request field: POST /users body.email\nremoved response field: POST /users response.name\n",
      "a broken contract",
    );
    assert(
      read(join(dir, "next.json")).includes(`"email"`),
      "-o still writes the document",
    );
    const missing = fishc(dir, ["openapi", "main.fsh", "--diff", "nope.json"]);
    assert(
      missing.code === 2 && missing.err.includes("can't read 'nope.json'"),
      `a missing baseline:\n${missing.err}`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

const TYPES = `export class User {
  name: string;
  age: i64;
  constructor(name: string, age: i64) {
    this.name = name;
    this.age = age;
  }
}
export type Page<T> = { items: T[]; next?: string };
function main() {}
`;

const USER = `{"type":"object","properties":{"age":{"type":"integer"},"name":{"type":"string"}},"required":["age","name"]}`;
const DRAFT = `"$schema":"https://json-schema.org/draft/2020-12/schema"`;

test(
  "fishc schema prints a type's standalone JSON Schema, its classes under $defs",
  () => {
    const dir = project([["main.fsh", TYPES]]);
    const user = `{${DRAFT},"title":"User","$ref":"#/$defs/User","$defs":{"User":${USER}}}`;
    ran(
      fishc(dir, ["schema", "main.fsh", "User"]),
      0,
      `${user}\n`,
      "",
      "a class",
    );
    const page = `{${DRAFT},"title":"Page<User>","type":"object","properties":{"items":{"type":"array","items":{"$ref":"#/$defs/User"}},"next":{"anyOf":[{"type":"string"},{"type":"null"}]}},"required":["items","next"],"$defs":{"User":${USER}}}`;
    ran(
      fishc(dir, ["schema", "main.fsh", "Page<User>"]),
      0,
      `${page}\n`,
      "",
      "a generic alias given its argument",
    );
    ran(
      fishc(dir, ["schema", "main.fsh", "i64"]),
      0,
      `{${DRAFT},"title":"i64","type":"integer"}\n`,
      "",
      "a primitive",
    );
    ran(
      fishc(dir, ["schema", "main.fsh", "User", "--pretty"]),
      0,
      `${indented(user)}\n`,
      "",
      "--pretty",
    );
    ran(
      fishc(dir, ["schema", "main.fsh", "User", "--pretty", "-o", "user.json"]),
      0,
      "",
      "",
      "-o",
    );
    same(
      read(join(dir, "user.json")),
      `${indented(user)}\n`,
      "the file -o wrote",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "fishc schema refuses a generic type with no arguments, a type it can't find, and wrong usage",
  () => {
    const dir = project([["main.fsh", TYPES]]);
    ran(
      fishc(dir, ["schema", "main.fsh", "Page"]),
      2,
      "",
      "fishc schema: 'Page' is generic, so it has no schema until its type arguments are given; name it with them, as in 'Page<string>'\n",
      "a generic alias",
    );
    const missing = fishc(dir, ["schema", "main.fsh", "Nope"]);
    assert(
      missing.code === 1 &&
        missing.out === "" &&
        missing.err.includes("error[E0105]: cannot find type 'Nope'"),
      `a type the file lacks:\ncode ${missing.code}\nstderr:\n${missing.err}`,
    );
    ran(
      fishc(dir, ["schema", "main.fsh"]),
      2,
      "",
      "usage: fishc schema <file.fsh> <TypeName> [--pretty] [-o <out>]\n",
      "no type",
    );
    ran(
      fishc(dir, ["schema", "main.fsh", "User", "--release"]),
      2,
      "",
      "usage: fishc schema <file.fsh> <TypeName> [--pretty] [-o <out>]\n",
      "a flag it doesn't take",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test("the docs page renders each operation and named schema of a document as markup with no script", () => {
  const doc = `{"openapi":"3.1.0","info":{"title":"shop <api>","version":"1.2.0"},"paths":{"/users/{id}":{"get":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}}},"/tags":{"put":{"requestBody":{"required":true,"content":{"application/json":{"schema":{"type":"array","items":{"anyOf":[{"type":"string"},{"type":"null"}]}}}}},"responses":{"204":{"description":"No Content"}}}}},"components":{"schemas":{"User":{"type":"object","properties":{"id":{"type":"integer"},"role":{"enum":["admin","user"]},"tags":{"type":"object","additionalProperties":{"type":"boolean"}}},"required":["id","role"]}}}}`;
  const page = docsPage(doc);
  assert(
    page.startsWith("<!DOCTYPE html>") && !page.includes("<script"),
    "a static page",
  );
  assert(
    page.includes("<title>shop &lt;api&gt;</title>") &&
      page.includes("<small>1.2.0</small>"),
    "the escaped title and the version",
  );
  assert(
    page.includes(`<span class="method">get</span> <code>/users/{id}</code>`),
    "the operation's heading",
  );
  assert(
    page.includes(
      "<tr><td><code>id</code></td><td>path</td><td><code>string</code></td><td>required</td></tr>",
    ),
    "the path parameter",
  );
  assert(
    page.includes(
      `<code>application/json</code> <code><a href="#schema-User">User</a></code>`,
    ),
    "the response linking its schema",
  );
  assert(
    page.includes("<pre>(string | null)[]</pre>"),
    "the request body's type",
  );
  assert(
    page.includes("<tr><td>204</td><td>No Content</td><td></td></tr>"),
    "a response with no body",
  );
  assert(
    page.includes(`<section id="schema-User">`) &&
      page.includes(
        "{ id: integer; role: &quot;admin&quot; | &quot;user&quot;; tags?: Record&lt;string, boolean&gt; }",
      ),
    "the named schema",
  );
  assert(
    docsPage("not json").includes("The OpenAPI document doesn't read"),
    "a document that doesn't read",
  );
  assert(
    docsPage(
      `{"openapi":"3.1.0","info":{"title":"t","version":"0.0.0"},"paths":{}}`,
    ).includes("<p>No routes.</p>"),
    "no routes",
  );
});
