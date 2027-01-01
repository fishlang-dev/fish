// Response types inferred from `Response.json(value, init?)`, `new Response(null, { status: 204 })`,
// multi-status handlers, thrown `IntoResponse` errors with compile-time known statuses, and
// opaque/dynamic fallback to unknown in both OpenAPI documents and `fishc client`.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { clientOf } from "../../src/client.fsh";
import { analyze, indented } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { openapiOf } from "../../src/openapi.fsh";
import { removed, scratch } from "./support.fsh";

function inspect(src: string): { openapi: string; client: string } {
  const dir = scratch("fish-response-json-");
  let out = { openapi: "", client: "" };
  try {
    const file = join(dir, "main.fsh");
    writeFileSync(file, src);
    const made = analyze(cachedSession(), src, file);
    out.openapi = openapiOf(made.checked.tables, "demo", "1.0.0").document;
    out.client = clientOf(made.checked.tables, "main.fsh").code;
  } catch (e) {
    assert(false, `the check failed: ${e.message}`);
  }
  removed(dir);
  return out;
}

test(
  "Response.json with default 200, explicit 201, and 204 no content are described in OpenAPI and typed in fishc client",
  () => {
    const src = `@derive(Json)
class User {
  id: i64 = 0;
  name: string = "";
}
type NewUser = { name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.get("/health", async (_req) => Response.json({ ok: true }));
  app.get("/users/:id", async (_req) => Response.json(new User()));
  app.post("/users", async (_req, body: NewUser) => {
    return Response.json({ id: 1, name: body.name }, { status: 201 });
  });
  app.delete("/users/:id", async (_req) => new Response(null, { status: 204 }));
  const res = await app.handle(new Request("http://h/health"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    assert(
      got.openapi.includes(
        `"/health":{"get":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}}}}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"/users/{id}":{"get":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"$ref":"#/components/schemas/User"}}}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"201":{"description":"Created","content":{"application/json":{"schema":{"type":"object","properties":{"id":{"type":"integer"},"name":{"type":"string"}},"required":["id","name"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"delete":{"parameters":[{"name":"id","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"204":{"description":"No Content"}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      !got.openapi.includes("the handler's own response"),
      indented(got.openapi),
    );
    for (const part of [
      "async getHealth(): Promise<{ ok: boolean }> {",
      "async getUsersId(id: string): Promise<User> {",
      "async postUsers(body: { name: string }): Promise<{ id: number; name: string }> {",
      "async deleteUsersId(id: string): Promise<void> {",
    ])
      assert(got.client.includes(part), `missing ${part}\nin:\n${got.client}`);
  },
  { timeout: 60_000 },
);

test(
  "multi-status handlers emit each status in OpenAPI and discriminated unions for multiple 2xx in fishc client",
  () => {
    const src = `type Existing = { id: i64; updated: boolean };
type Created = { id: i64; created: boolean };
type Err = { error: string };
async function main(): Promise<void> {
  let app = new Router();
  app.put("/items/:id", async (req) => {
    if (req.param("id") === "new") {
      const c: Created = { id: 2, created: true };
      return Response.json(c, { status: 201 });
    }
    const e: Existing = { id: 1, updated: true };
    return Response.json(e, { status: 200 });
  });
  app.get("/items/:id", async (req) => {
    if (req.param("id") === "0") {
      const err: Err = { error: "not found" };
      return Response.json(err, { status: 404 });
    }
    const e: Existing = { id: 1, updated: false };
    return Response.json(e, { status: 200 });
  });
  const res = await app.handle(new Request("http://h/items/1"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    assert(
      got.openapi.includes(
        `"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"id":{"type":"integer"},"updated":{"type":"boolean"}},"required":["id","updated"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"201":{"description":"Created","content":{"application/json":{"schema":{"type":"object","properties":{"created":{"type":"boolean"},"id":{"type":"integer"}},"required":["created","id"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"404":{"description":"Not Found","content":{"application/json":{"schema":{"type":"object","properties":{"error":{"type":"string"}},"required":["error"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.client.includes(
        "async putItemsId(id: string): Promise<{ status: 200; body: { id: number; updated: boolean } } | { status: 201; body: { created: boolean; id: number } }> {",
      ),
      got.client,
    );
    assert(
      got.client.includes(
        "async getItemsId(id: string): Promise<{ id: number; updated: boolean }> {",
      ),
      got.client,
    );
  },
  { timeout: 60_000 },
);

test(
  "thrown IntoResponse errors with known statuses appear in OpenAPI, including constructor-param statuses like ApiError",
  () => {
    const src = `class NotFound extends Error implements IntoResponse {
  intoResponse(): Response {
    return Response.json({ missing: this.message }, { status: 404 });
  }
}

class BadInput extends Error implements IntoResponse {
  intoResponse(): Response {
    return new Response(this.message, { status: 400 });
  }
}

class ApiError extends Error implements IntoResponse {
  status: i64;
  constructor(status: i64, message: string) {
    super(message);
    this.status = status;
  }
  intoResponse(): Response {
    return Response.json({ error: this.message }, { status: this.status });
  }
}

function checkToken(req: Ref<Request>): i64 throws ApiError {
  if (!req.headers.has("authorization")) throw new ApiError(401, "sign in first");
  return 1;
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => {
    if (req.param("id") === "bad") throw new BadInput("bad id");
    if (req.param("id") === "0") throw new NotFound("no user");
    return Response.json({ id: 1, name: "ada" });
  });
  app.get("/me", async (req) => {
    const id = checkToken(req);
    if (id === 0) throw new ApiError(404, "no such user");
    return Response.json({ id, email: "a@b.c" });
  });
  const res = await app.handle(new Request("http://h/me"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    assert(
      got.openapi.includes(
        `"400":{"description":"Bad Request","content":{"text/plain":{"schema":{"type":"string"}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"404":{"description":"Not Found","content":{"application/json":{"schema":{"type":"object","properties":{"missing":{"type":"string"}},"required":["missing"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"401":{"description":"Unauthorized","content":{"application/json":{"schema":{"type":"object","properties":{"error":{"type":"string"}},"required":["error"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"404":{"description":"Not Found","content":{"application/json":{"schema":{"type":"object","properties":{"error":{"type":"string"}},"required":["error"]}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.client.includes(
        "async getMe(): Promise<{ email: string; id: number }> {",
      ),
      got.client,
    );
  },
  { timeout: 60_000 },
);

test(
  "opaque helpers and dynamic statuses fall back to unknown in OpenAPI and Promise<Response> in fishc client",
  () => {
    const src = `function opaque(): Response {
  return Response.json({ hidden: true });
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/opaque", async (_req) => opaque());
  app.get("/dynamic/:code", async (req) => {
    const code: i64 = req.param("code") === "1" ? 200 : 201;
    return Response.json({ ok: true }, { status: code });
  });
  app.get("/mixed/:flag", async (req) => {
    if (req.param("flag") === "1") return Response.json({ ok: true });
    return opaque();
  });
  const res = await app.handle(new Request("http://h/opaque"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    assert(
      got.openapi.includes(
        `"/opaque":{"get":{"responses":{"default":{"description":"the handler's own response"}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"/dynamic/{code}":{"get":{"parameters":[{"name":"code","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"default":{"description":"the handler's own response"}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"/mixed/{flag}":{"get":{"parameters":[{"name":"flag","in":"path","required":true,"schema":{"type":"string"}}],"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}}}},"default":{"description":"the handler's own response"}}}}`,
      ),
      indented(got.openapi),
    );
    for (const part of [
      "async getOpaque(): Promise<Response> {",
      "async getDynamicCode(code: string): Promise<Response> {",
      "async getMixedFlag(flag: string): Promise<Response> {",
    ])
      assert(got.client.includes(part), `missing ${part}\nin:\n${got.client}`);
  },
  { timeout: 60_000 },
);

test(
  "api template routes (StateRouter + Response.json + ApiError) are typed in OpenAPI and fishc client",
  () => {
    const src = `class ApiError extends Error implements IntoResponse {
  status: i64;
  constructor(status: i64, message: string) {
    super(message);
    this.status = status;
  }
  intoResponse(): Response {
    return Response.json({ error: this.message }, { status: this.status });
  }
}

class App {
  secret: string;
  constructor(secret: string) {
    this.secret = secret;
  }
  clone(): App {
    return new App(this.secret.clone());
  }
}

type Credentials = { email: string; password: string };

function register(email: string, password: string): i64 throws ApiError {
  if (!email.includes("@") || password.length < 8)
    throw new ApiError(400, "invalid");
  if (email === "taken@example.com") throw new ApiError(409, "taken");
  return 1;
}

function login(email: string, password: string): string throws ApiError {
  if (email === "" || password === "") throw new ApiError(401, "unauthorized");
  return "tok";
}

function userOf(req: Ref<Request>): i64 throws ApiError {
  if (!req.headers.has("authorization")) throw new ApiError(401, "sign in");
  return 1;
}

function routes(state: App): StateRouter<App> {
  let router = new Router();
  let app = router.state(state);
  app.get("/health", async (_req, _state) => Response.json({ ok: true }));
  app.post("/users", async (_req, _state, body: Credentials) => {
    const id = register(body.email, body.password);
    return Response.json({ id }, { status: 201 });
  });
  app.post("/sessions", async (_req, _state, body: Credentials) => {
    const token = login(body.email, body.password);
    return Response.json({ token });
  });
  app.get("/me", async (req, _state) => {
    const id = userOf(req);
    if (id === 0) throw new ApiError(404, "no such user");
    return Response.json({ id, email: "a@b.c" });
  });
  return app;
}

async function main(): Promise<void> {
  const app = routes(new App("secret"));
  const res = await app.handle(new Request("http://h/health"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    assert(
      !got.openapi.includes("the handler's own response"),
      indented(got.openapi),
    );
    assert(got.openapi.includes(`"201":{"description":"Created"`), got.openapi);
    assert(
      got.openapi.includes(`"409":{"description":"Conflict"`),
      got.openapi,
    );
    assert(
      got.openapi.includes(`"401":{"description":"Unauthorized"`),
      got.openapi,
    );
    assert(
      got.openapi.includes(`"404":{"description":"Not Found"`),
      got.openapi,
    );
    for (const part of [
      "async getHealth(): Promise<{ ok: boolean }> {",
      "async postUsers(body: { email: string; password: string }): Promise<{ id: number }> {",
      "async postSessions(body: { email: string; password: string }): Promise<{ token: string }> {",
      "async getMe(): Promise<{ email: string; id: number }> {",
    ])
      assert(got.client.includes(part), `missing ${part}\nin:\n${got.client}`);
  },
  { timeout: 60_000 },
);

test(
  "out-of-range status codes fall back to unknown, subclassed IntoResponse errors do not misread base constructor params, and shared const locals work across branches",
  () => {
    const src = `class BaseErr extends Error implements IntoResponse {
  status: i64;
  constructor(status: i64, message: string) {
    super(message);
    this.status = status;
  }
  intoResponse(): Response {
    return Response.json({ error: this.message }, { status: this.status });
  }
}

class SubErr extends BaseErr {
  code: i64;
  constructor(code: i64, message: string) {
    super(422, message);
    this.code = code;
  }
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/zero", async (_req) => Response.json({ ok: true }, { status: 0 }));
  app.get("/high", async (_req) => Response.json({ ok: true }, { status: 999 }));
  app.get("/sub", async (req) => {
    if (req.headers.has("x-fail")) throw new SubErr(418, "teapot");
    return Response.json({ ok: true });
  });
  app.get("/shared", async (req) => {
    const res = Response.json({ ok: true });
    return req.headers.has("x-alt") ? res : res;
  });
  const res = await app.handle(new Request("http://h/shared"));
  console.log(res.status);
}
`;
    const got = inspect(src);
    assert(
      got.openapi.includes(
        `"/zero":{"get":{"responses":{"default":{"description":"the handler's own response"}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.openapi.includes(
        `"/high":{"get":{"responses":{"default":{"description":"the handler's own response"}}}}`,
      ),
      indented(got.openapi),
    );
    assert(!got.openapi.includes(`"418":`), indented(got.openapi));
    assert(
      got.openapi.includes(
        `"/shared":{"get":{"responses":{"200":{"description":"OK","content":{"application/json":{"schema":{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}}}}}}}`,
      ),
      indented(got.openapi),
    );
    assert(
      got.client.includes("async getZero(): Promise<Response> {"),
      got.client,
    );
    assert(
      got.client.includes("async getHigh(): Promise<Response> {"),
      got.client,
    );
    assert(
      got.client.includes("async getShared(): Promise<{ ok: boolean }> {"),
      got.client,
    );
  },
  { timeout: 60_000 },
);
