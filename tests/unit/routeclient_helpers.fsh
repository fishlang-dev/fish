// Route analysis through helpers, branches, loops, recursive helpers, and unknown runtime paths:
// feeds `routeTables` (and conflict checking), OpenAPI documents, and generated clients alike.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { clientOf } from "../../src/client.fsh";
import { analyze } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { leftOutWarning, openapiOf } from "../../src/openapi.fsh";
import { removed, same, scratch } from "./support.fsh";

function inspect(src: string): {
  rows: string[];
  document: string;
  openapiLeft: string[];
  client: string;
  clientLeft: string[];
} {
  const dir = scratch("fish-route-helpers-");
  let out: {
    rows: string[];
    document: string;
    openapiLeft: string[];
    client: string;
    clientLeft: string[];
  } = {
    rows: [],
    document: "",
    openapiLeft: [],
    client: "",
    clientLeft: [],
  };
  try {
    const file = join(dir, "main.fsh");
    writeFileSync(file, src);
    const made = analyze(cachedSession(), src, file);
    for (const r of made.checked.tables.routeTable) {
      out.rows.push(
        `${r.router} ${r.method} ${r.path}${r.unknown === true ? " [unknown]" : ""}`,
      );
    }
    const doc = openapiOf(made.checked.tables, "test", "1.0.0");
    out.document = doc.document;
    for (const l of doc.left)
      out.openapiLeft.push(leftOutWarning(l, false).message);
    const cli = clientOf(made.checked.tables, "main.fsh");
    out.client = cli.code;
    for (const l of cli.left)
      out.clientLeft.push(leftOutWarning(l, true).message);
  } catch (e) {
    removed(dir);
    assert(false, `unexpected check failure: ${e.message}`);
  }
  removed(dir);
  return out;
}

function checkError(src: string): string {
  const dir = scratch("fish-route-helpers-err-");
  let message = "";
  try {
    const file = join(dir, "main.fsh");
    writeFileSync(file, src);
    analyze(cachedSession(), src, file);
  } catch (e) {
    message = e.message;
  }
  removed(dir);
  return message;
}

test(
  "routes registered in helpers and nested helpers with prefixes appear in routeTables, OpenAPI, and client",
  () => {
    const src = `type User = { id: u32; name: string };

function mountItemRoutes(r: Router, prefix: string): void {
  r.get(\`\${prefix}/items\`, async (_req): Promise<string[]> => []);
  r.get(\`\${prefix}/items/:id\`, async (_req): Promise<string> => "one");
}

function registerUsers(r: Router): void {
  r.get("/users", async (_req): Promise<User[]> => []);
  mountItemRoutes(r, "/api");
}

async function main(): Promise<void> {
  let app = new Router();
  registerUsers(app);
  const res = await app.handle(new Request("http://h/users"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    same(
      got.rows.join("\n"),
      `app GET /users
app GET /api/items
app GET /api/items/:id`,
      "helper routes in routeTable",
    );
    assert(got.document.includes('"/users":{"get":'), got.document);
    assert(got.document.includes('"/api/items":{"get":'), got.document);
    assert(got.document.includes('"/api/items/{id}":{"get":'), got.document);
    same(got.openapiLeft.join("\n"), "", "no openapi routes left out");
    assert(
      got.client.includes("async getUsers(): Promise<User[]>"),
      got.client,
    );
    assert(
      got.client.includes("async getApiItems(): Promise<string[]>"),
      got.client,
    );
    assert(
      got.client.includes("async getApiItemsId(id: string): Promise<string>"),
      got.client,
    );
    same(got.clientLeft.join("\n"), "", "no client routes left out");
  },
  { timeout: 60_000 },
);

test(
  "route conflict check catches shadowing across helper functions",
  () => {
    const src = `function registerUsers(r: Router, prefix: string): void {
  r.get(\`\${prefix}/:id\`, async (_req) => new Response("user"));
}

function main(): void {
  let app = new Router();
  registerUsers(app, "/users");
  app.get("/users/me", async (_req) => new Response("me"));
}
`;
    const err = checkError(src);
    assert(
      err.includes(
        "this route never runs: the route for 'GET /users/:id' is tried first",
      ),
      `expected E0513 conflict across helper, got: ${err}`,
    );
  },
  { timeout: 60_000 },
);

test(
  "routes inside if/else, switch, and match branches are collected without false conflicts between exclusive arms",
  () => {
    const src = `enum Mode { Fast, Safe }

async function main(): Promise<void> {
  let app = new Router();
  const flag = Date.now() > 0;
  if (flag) {
    app.get("/status", async (_req): Promise<string> => "v2");
    app.get("/only-if", async (_req): Promise<boolean> => true);
  } else {
    app.get("/status", async (_req): Promise<string> => "v1");
    app.get("/only-else", async (_req): Promise<boolean> => false);
  }
  const kind: i64 = flag ? 1 : 2;
  switch (kind) {
    case 1:
      app.get("/case-one", async (_req): Promise<string> => "1");
      break;
    default:
      app.get("/case-default", async (_req): Promise<string> => "d");
      break;
  }
  const mode = flag ? Mode.Fast : Mode.Safe;
  match (mode) {
    Mode.Fast => {
      app.get("/fast", async (_req): Promise<string> => "fast");
    }
    Mode.Safe => app.get("/safe", async (_req): Promise<string> => "safe"),
  }
  const res = await app.handle(new Request("http://h/status"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    same(
      got.rows.join("\n"),
      `app GET /status
app GET /only-if
app GET /status
app GET /only-else
app GET /case-one
app GET /case-default
app GET /fast
app GET /safe`,
      "branch routes in routeTable",
    );
    for (const p of [
      "/status",
      "/only-if",
      "/only-else",
      "/case-one",
      "/case-default",
      "/fast",
      "/safe",
    ]) {
      assert(
        got.document.includes(`"${p}":{"get":`),
        `missing ${p} in openapi`,
      );
    }
    assert(
      got.client.includes("async getOnlyIf(): Promise<boolean>"),
      got.client,
    );
    assert(
      got.client.includes("async getOnlyElse(): Promise<boolean>"),
      got.client,
    );
    assert(got.client.includes("async getFast(): Promise<string>"), got.client);
    assert(got.client.includes("async getSafe(): Promise<string>"), got.client);
    same(got.openapiLeft.join("\n"), "", "no openapi routes left out");
  },
  { timeout: 60_000 },
);

test(
  "routes in for-of loops (string literals, const object arrays) and counted for loops are unrolled",
  () => {
    const src = `const SPECS = [
  { path: "/health", label: "h" },
  { path: "/ready", label: "r" },
];

async function main(): Promise<void> {
  let app = new Router();
  for (const name of ["users", "posts"]) {
    app.get(\`/items/\${name}\`, async (_req): Promise<string> => name);
  }
  for (const spec of SPECS) {
    app.get(spec.path, async (_req): Promise<string> => spec.label);
  }
  for (let i: i64 = 0; i < 3; i++) {
    app.get(\`/v\${i}/ping\`, async (_req): Promise<boolean> => true);
  }
  const res = await app.handle(new Request("http://h/health"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    same(
      got.rows.join("\n"),
      `app GET /items/users
app GET /items/posts
app GET /health
app GET /ready
app GET /v0/ping
app GET /v1/ping
app GET /v2/ping`,
      "loop routes in routeTable",
    );
    for (const p of [
      "/items/users",
      "/items/posts",
      "/health",
      "/ready",
      "/v0/ping",
      "/v1/ping",
      "/v2/ping",
    ]) {
      assert(
        got.document.includes(`"${p}":{"get":`),
        `missing ${p} in openapi`,
      );
    }
    assert(
      got.client.includes("async getItemsUsers(): Promise<string>"),
      got.client,
    );
    assert(
      got.client.includes("async getItemsPosts(): Promise<string>"),
      got.client,
    );
    assert(
      got.client.includes("async getHealth(): Promise<string>"),
      got.client,
    );
    assert(
      got.client.includes("async getReady(): Promise<string>"),
      got.client,
    );
    assert(
      got.client.includes("async getV2Ping(): Promise<boolean>"),
      got.client,
    );
    same(got.openapiLeft.join("\n"), "", "no openapi routes left out");
    same(got.clientLeft.join("\n"), "", "no client routes left out");
  },
  { timeout: 60_000 },
);

test(
  "route conflict check catches shadowing inside an unrolled loop",
  () => {
    const src = `function main(): void {
  let app = new Router();
  for (const seg of [":id", "me"]) {
    app.get(\`/users/\${seg}\`, async (_req) => new Response("x"));
  }
}
`;
    const err = checkError(src);
    assert(
      err.includes(
        "this route never runs: the route for 'GET /users/:id' is tried first",
      ),
      `expected E0513 conflict in loop, got: ${err}`,
    );
  },
  { timeout: 60_000 },
);

test(
  "mutually recursive and self-recursive helpers terminate cleanly without infinite loops",
  () => {
    const src = `function helperA(r: Router): void {
  r.get("/from-a", async (_req): Promise<string> => "a");
  helperB(r);
}

function helperB(r: Router): void {
  r.get("/from-b", async (_req): Promise<string> => "b");
  helperA(r);
}

function addLevels(r: Router, n: i64): void {
  if (n <= 0) return;
  r.get(\`/level/\${n}\`, async (_req): Promise<string> => "lvl");
  addLevels(r, n - 1);
}

async function main(): Promise<void> {
  let app = new Router();
  helperA(app);
  addLevels(app, 2);
  const res = await app.handle(new Request("http://h/from-a"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    same(
      got.rows.join("\n"),
      `app GET /from-a
app GET /from-b
app GET /level/2
app GET /level/1`,
      "recursive helper routes",
    );
    assert(got.document.includes('"/from-a":{"get":'), got.document);
    assert(got.document.includes('"/from-b":{"get":'), got.document);
    assert(got.document.includes('"/level/2":{"get":'), got.document);
    assert(got.document.includes('"/level/1":{"get":'), got.document);
  },
  { timeout: 60_000 },
);

test(
  "dynamic runtime paths are reported as unknown rather than silently omitted",
  () => {
    const src = `function runtimePath(): string {
  return "/dyn";
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/known", async (_req): Promise<string> => "ok");
  app.get(runtimePath(), async (_req): Promise<string> => "dyn");
  const res = await app.handle(new Request("http://h/known"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    same(
      got.rows.join("\n"),
      `app GET /known
app GET <unknown> [unknown]`,
      "unknown path reported in routeTable",
    );
    assert(got.document.includes('"/known":{"get":'), got.document);
    same(
      got.openapiLeft.join("\n"),
      "this route is left out of the document: its path isn't written as a string",
      "unknown path reported in openapi warnings",
    );
    same(
      got.clientLeft.join("\n"),
      "this route is left out of the client: its path isn't written as a string",
      "unknown path reported in client warnings",
    );
  },
  { timeout: 60_000 },
);
