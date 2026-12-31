// OpenAPI auth metadata: built-in auth middleware (bearerAuth, basicAuth, apiKeyAuth, session),
// role/permission guards, non-auth std middleware, manual security marking on custom middleware,
// opaque middleware warnings naming affected routes, and docsPage rendering.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze, indented } from "../../src/main.fsh";
import { docsPage } from "../../src/apidocs.fsh";
import { opaqueAuthWarning, openapiOf } from "../../src/openapi.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function documented(src: string): {
  document: string;
  compact: string;
  opaque: string[];
} {
  const dir = scratch("fish-openapi-auth-");
  let out: { document: string; compact: string; opaque: string[] } = {
    document: "",
    compact: "",
    opaque: [],
  };
  try {
    const file = join(dir, "main.fsh");
    writeFileSync(file, src);
    const made = analyze(cachedSession(), src, file);
    const got = openapiOf(made.checked.tables, "shop", "1.0.0");
    out.compact = got.document;
    out.document = indented(got.document);
    for (const o of got.opaque) out.opaque.push(opaqueAuthWarning(o).message);
  } catch (e) {
    assert(false, `the check failed: ${e.message}`);
  }
  removed(dir);
  return out;
}

const OK_BOOL = `"200":{"description":"OK","content":{"application/json":{"schema":{"type":"boolean"}}}}`;
const AUTH_ERRORS = `"401":{"description":"Unauthorized","content":{"text/plain":{"schema":{"type":"string"}}}},"403":{"description":"Forbidden","content":{"text/plain":{"schema":{"type":"string"}}}}`;

function docWith(paths: string, schemes: string = ""): string {
  return indented(
    `{"openapi":"3.1.0","info":{"title":"shop","version":"1.0.0"},"paths":{${paths}}${schemes === "" ? "" : `,"components":{"securitySchemes":{${schemes}}}`}}`,
  );
}

test(
  "bearerAuth and basicAuth emit securitySchemes, operation security, and 401/403 while unprotected routes omit them",
  () => {
    const src = `import { basicAuth, bearerAuth } from "std:auth";

type User = { name: string };

async function main(): Promise<void> {
  let app = new Router();
  app.get("/health", async (_req): Promise<boolean> => true);

  let api = new Router();
  api.use(bearerAuth<User>({
    async verifyToken(_t: string): Promise<User | null> { return { name: "ada" }; },
  }));
  api.get("/me", async (_req): Promise<boolean> => true);

  let admin = new Router();
  admin.use(basicAuth<User>({
    async verifyLogin(_u: string, _p: string): Promise<User | null> { return { name: "root" }; },
  }, { realm: "admin" }));
  admin.get("/stats", async (_req): Promise<boolean> => true);

  app.route("/api", api);
  app.route("/admin", admin);
  const res = await app.handle(new Request("http://h/health"));
  console.log(res.status);
}
`;
    const made = documented(src);
    same(
      made.document,
      docWith(
        `"/health":{"get":{"responses":{${OK_BOOL}}}},"/api/me":{"get":{"security":[{"bearerAuth":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/admin/stats":{"get":{"security":[{"basicAuth":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}}`,
        `"basicAuth":{"type":"http","scheme":"basic"},"bearerAuth":{"type":"http","scheme":"bearer"}`,
      ),
      "bearer and basic auth document",
    );
    same(made.opaque.join("\n"), "", "no opaque warnings");
  },
  { timeout: 60_000 },
);

test(
  "apiKeyAuth supports default header, custom header, query parameter, and combined header/query",
  () => {
    const src = `import { apiKeyAuth } from "std:auth";

type User = { name: string };

class Keys {
  async verifyKey(_k: string): Promise<User | null> { return { name: "svc" }; }
}

async function main(): Promise<void> {
  let app = new Router();

  let def = new Router();
  def.use(apiKeyAuth<User>(new Keys()));
  def.get("/default", async (_req): Promise<boolean> => true);

  let hdr = new Router();
  hdr.use(apiKeyAuth<User>(new Keys(), { header: "X-Service-Key" }));
  hdr.get("/header", async (_req): Promise<boolean> => true);

  let qry = new Router();
  qry.use(apiKeyAuth<User>(new Keys(), { query: "api_key" }));
  qry.get("/query", async (_req): Promise<boolean> => true);

  let both = new Router();
  both.use(apiKeyAuth<User>(new Keys(), { header: "X-Key", query: "key" }));
  both.get("/both", async (_req): Promise<boolean> => true);

  app.route("/a", def);
  app.route("/b", hdr);
  app.route("/c", qry);
  app.route("/d", both);
  const res = await app.handle(new Request("http://h/a/default"));
  console.log(res.status);
}
`;
    const made = documented(src);
    same(
      made.document,
      docWith(
        `"/a/default":{"get":{"security":[{"apiKeyAuth":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/b/header":{"get":{"security":[{"apiKeyAuth2":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/c/query":{"get":{"security":[{"apiKeyQuery":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/d/both":{"get":{"security":[{"apiKeyAuth3":[]},{"apiKeyQuery2":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}}`,
        `"apiKeyAuth":{"type":"apiKey","in":"header","name":"X-API-Key"},"apiKeyAuth2":{"type":"apiKey","in":"header","name":"X-Service-Key"},"apiKeyAuth3":{"type":"apiKey","in":"header","name":"X-Key"},"apiKeyQuery":{"type":"apiKey","in":"query","name":"api_key"},"apiKeyQuery2":{"type":"apiKey","in":"query","name":"key"}`,
      ),
      "apiKeyAuth schemes",
    );
    same(made.opaque.join("\n"), "", "no opaque warnings");
  },
  { timeout: 60_000 },
);

test(
  "session middleware emits cookie apiKey scheme with default or custom cookie name",
  () => {
    const src = `import { session } from "std:session";

async function main(): Promise<void> {
  let app = new Router();

  let s1 = new Router();
  s1.use(session({ secret: "s1" }));
  s1.get("/profile", async (_req): Promise<boolean> => true);

  let s2 = new Router();
  s2.use(session({ secret: "s2", name: "app_sid" }));
  s2.get("/settings", async (_req): Promise<boolean> => true);

  app.route("/v1", s1);
  app.route("/v2", s2);
  const res = await app.handle(new Request("http://h/v1/profile"));
  console.log(res.status);
}
`;
    const made = documented(src);
    same(
      made.document,
      docWith(
        `"/v1/profile":{"get":{"security":[{"sessionAuth":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/v2/settings":{"get":{"security":[{"sessionAuth2":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}}`,
        `"sessionAuth":{"type":"apiKey","in":"cookie","name":"sid"},"sessionAuth2":{"type":"apiKey","in":"cookie","name":"app_sid"}`,
      ),
      "session schemes",
    );
    same(made.opaque.join("\n"), "", "no opaque warnings");
  },
  { timeout: 60_000 },
);

test(
  "local auth bindings, requireRole, Permissions.require, and non-auth std middleware work without opaque warnings",
  () => {
    const src = `import { bearerAuth, Permissions, requireRole } from "std:auth";
import { cors } from "std:cors";

type Role = "admin" | "member";
type Action = "read" | "write";
type User = { name: string; roles: Role[] };

async function main(): Promise<void> {
  let app = new Router();
  app.use(cors());
  app.get("/open", async (_req): Promise<boolean> => true);

  const auth = bearerAuth<User>({
    async verifyToken(_t: string): Promise<User | null> { return { name: "ada", roles: ["admin"] }; },
  });
  const perms = new Permissions<Role, Action>({ admin: ["read", "write"], member: ["read"] });

  let api = new Router();
  api.use(auth);
  api.use(requireRole<Role>(["admin"]));
  api.use(perms.require("write"));
  api.post("/items", async (_req): Promise<boolean> => true);

  app.route("/api", api);
  const res = await app.handle(new Request("http://h/open"));
  console.log(res.status);
}
`;
    const made = documented(src);
    same(
      made.document,
      docWith(
        `"/open":{"get":{"responses":{${OK_BOOL}}}},"/api/items":{"post":{"security":[{"bearerAuth":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}}`,
        `"bearerAuth":{"type":"http","scheme":"bearer"}`,
      ),
      "local binding and guards",
    );
    same(made.opaque.join("\n"), "", "no opaque warnings");
  },
  { timeout: 60_000 },
);

test(
  "manual security marking works on custom middleware and unmarked opaque middleware names each affected route",
  () => {
    const src = `async function main(): Promise<void> {
  let app = new Router();

  let markedBearer = new Router();
  markedBearer.use(async (req, next) => await next(req), { security: "bearer" });
  markedBearer.get("/token", async (_req): Promise<boolean> => true);

  let markedKey = new Router();
  markedKey.use(async (req, next) => await next(req), {
    security: { type: "apiKey", in: "header", name: "X-Internal", scheme: "internalKey" },
  });
  markedKey.get("/internal", async (_req): Promise<boolean> => true);

  let markedNone = new Router();
  markedNone.use(async (req, next) => await next(req), { security: "none" });
  markedNone.get("/public", async (_req): Promise<boolean> => true);

  let unmarked = new Router();
  unmarked.use(async (req, next) => await next(req));
  unmarked.get("/secret", async (_req): Promise<boolean> => true);
  unmarked.post("/secret", async (_req): Promise<boolean> => true);

  app.route("/m1", markedBearer);
  app.route("/m2", markedKey);
  app.route("/m3", markedNone);
  app.route("/raw", unmarked);
  const res = await app.handle(new Request("http://h/m3/public"));
  console.log(res.status);
}
`;
    const made = documented(src);
    same(
      made.document,
      docWith(
        `"/m1/token":{"get":{"security":[{"bearerAuth":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/m2/internal":{"get":{"security":[{"internalKey":[]}],"responses":{${OK_BOOL},${AUTH_ERRORS}}}},"/m3/public":{"get":{"responses":{${OK_BOOL}}}},"/raw/secret":{"get":{"responses":{${OK_BOOL}}},"post":{"responses":{${OK_BOOL}}}}`,
        `"bearerAuth":{"type":"http","scheme":"bearer"},"internalKey":{"type":"apiKey","in":"header","name":"X-Internal"}`,
      ),
      "manual marking and unmarked opaque routes",
    );
    same(
      made.opaque.join("\n"),
      `'GET /raw/secret' sits behind a middleware the compiler can't inspect for auth; mark its security with router.use(mw, { security: ... }) or { security: "none" }
'POST /raw/secret' sits behind a middleware the compiler can't inspect for auth; mark its security with router.use(mw, { security: ... }) or { security: "none" }`,
      "opaque middleware warnings",
    );
  },
  { timeout: 60_000 },
);

test("docsPage renders operation security and securitySchemes", () => {
  const doc = `{"openapi":"3.1.0","info":{"title":"shop","version":"1.0.0"},"paths":{"/me":{"get":{"security":[{"bearerAuth":[]}],"responses":{"200":{"description":"OK"},"401":{"description":"Unauthorized"},"403":{"description":"Forbidden"}}}}},"components":{"securitySchemes":{"bearerAuth":{"type":"http","scheme":"bearer"},"sessionAuth":{"type":"apiKey","in":"cookie","name":"sid"}}}}`;
  const page = docsPage(doc);
  assert(
    page.includes(
      `<h3>Security</h3>\n<p><code><a href="#scheme-bearerAuth">bearerAuth</a></code></p>`,
    ),
    "operation security link",
  );
  assert(
    page.includes("<tr><td>401</td><td>Unauthorized</td><td></td></tr>") &&
      page.includes("<tr><td>403</td><td>Forbidden</td><td></td></tr>"),
    "401 and 403 responses",
  );
  assert(
    page.includes("<h2>Security Schemes</h2>") &&
      page.includes(
        `<section id="scheme-bearerAuth">\n<h3><code>bearerAuth</code></h3>\n<p>http (bearer)</p>\n</section>`,
      ) &&
      page.includes(
        `<section id="scheme-sessionAuth">\n<h3><code>sessionAuth</code></h3>\n<p>apiKey (cookie: <code>sid</code>)</p>\n</section>`,
      ),
    "security schemes section",
  );
});
