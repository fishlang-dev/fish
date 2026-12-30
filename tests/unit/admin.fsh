// Admin UI derived from table types (`std:admin`): schema derivation from @table and
// comptime fieldsOf<T>(), auth and role enforcement, CRUD over SQLite, XSS escaping,
// CSRF protection, input validation, and Router mounting.
import { fieldsOf } from "std:comptime";
import { exec, query } from "std:db";
import { Database as Sqlite } from "std:sqlite";
import { testClient } from "std:testclient";
import {
  adminRouter,
  adminTableFromFields,
  escapeHtml,
  mountAdmin,
  table,
  type AdminUser,
} from "../../src/std/modules/admin.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, STD_ONLY } from "../../src/std.fsh";

@table("users")
type User = {
  id: i64;
  name: string;
  email: string;
  age: i64;
  score: f64;
  role: "member" | "moderator" | "admin";
  active: boolean;
  bio: string | null;
};

@table("blog_posts")
class BlogPost {
  id: i64 = 0;
  title: string = "";
  body: string = "";
  published: boolean = false;
  private internalNote: string = "";
}

@table
interface AuditLog {
  id: i64;
  action: string;
}

type Product = {
  sku: string;
  title: string;
  price: f64;
  in_stock: boolean;
  notes: string | null;
};

function extractCsrfCookie(res: Ref<Response>): string {
  const cookies = res.cookies.toSetCookieHeaders();
  for (const c of cookies) {
    if (c.startsWith("admin_csrf=")) return c.split(";")[0]!;
  }
  return "";
}

function extractCsrfToken(html: Ref<string>): string {
  const marker = 'name="_csrf" value="';
  const at = html.indexOf(marker);
  if (at < 0) return "";
  const start = at + (marker.length as i64);
  const end = html.indexOf('"', start);
  if (end < 0) return "";
  return html.slice(start, end);
}

async function headerAuth(req: Request): Promise<AdminUser | null> {
  const who = req.headers.get("x-test-user");
  if (who === null || who === "") return null;
  const rawRoles = req.headers.get("x-test-roles") ?? "";
  let roles: string[] = [];
  if (rawRoles !== "") {
    for (const r of rawRoles.split(",")) {
      const trimmed = r.trim();
      if (trimmed.length > 0) roles.push(trimmed);
    }
  }
  return { id: who.clone(), name: who, roles };
}

function formHeaders(
  user: string,
  roles: string,
  cookie: string,
): Headers {
  let h = new Headers();
  if (user !== "") h.set("x-test-user", user);
  if (roles !== "") h.set("x-test-roles", roles);
  if (cookie !== "") h.set("cookie", cookie);
  h.set("content-type", "application/x-www-form-urlencoded");
  return h;
}

function authHeaders(user: string, roles: string, cookie: string = ""): Headers {
  let h = new Headers();
  if (user !== "") h.set("x-test-user", user);
  if (roles !== "") h.set("x-test-roles", roles);
  if (cookie !== "") h.set("cookie", cookie);
  return h;
}

test("std:admin is registered in STD_MODULES, STD_ONLY, and capabilities", () => {
  assert(STD_MODULES["admin"] !== undefined, "admin must be in STD_MODULES");
  assert(STD_ONLY.has("admin"), "admin must be in STD_ONLY");
  const needs = moduleNeeds("admin", "*");
  assert(needs !== undefined && needs.length === 0, "admin needs no extra capabilities");
});

test("@table macro and adminTableFromFields derive schemas accurately", () => {
  const users = UserTable({ textFields: ["bio"] });
  assert(users.name === "users", "table name");
  assert(users.label === "Users", "table label");
  assert(users.primaryKey === "id", "primary key");
  assert(users.columns.length === 8, "8 columns");

  assert(users.columns[0]!.name === "id" && users.columns[0]!.type === "integer" && users.columns[0]!.primaryKey && users.columns[0]!.autoIncrement, "id col");
  assert(users.columns[1]!.name === "name" && users.columns[1]!.type === "string" && users.columns[1]!.searchable, "name col");
  assert(users.columns[4]!.name === "score" && users.columns[4]!.type === "float", "score col");
  assert(users.columns[5]!.name === "role" && users.columns[5]!.options.join(",") === "member,moderator,admin", "role enum options");
  assert(users.columns[6]!.name === "active" && users.columns[6]!.type === "boolean", "active col");
  assert(users.columns[7]!.name === "bio" && users.columns[7]!.type === "text" && users.columns[7]!.nullable, "bio nullable text col");

  const posts = BlogPost.adminTable({ textFields: ["body"], label: "Articles" });
  assert(posts.name === "blog_posts", "class table name");
  assert(posts.label === "Articles", "override label");
  assert(posts.columns.length === 4, "private field skipped");
  assert(posts.columns[2]!.type === "text", "body is text");

  const logs = AuditLogTable();
  assert(logs.name === "audit_log", "default snake_case name");
  assert(logs.columns.length === 2, "interface columns");

  const products = adminTableFromFields(
    "products",
    comptime fieldsOf<Product>(),
    { primaryKey: "sku" },
  );
  assert(products.primaryKey === "sku", "custom string primary key");
  assert(!products.columns[0]!.autoIncrement, "string pk not autoIncrement");
  assert(products.columns.length === 5, "fieldsOf columns");
});

test("auth and role checks protect every admin route", async () => {
  try {
    const db = await Sqlite.open(":memory:");
    await exec(
      db,
      "CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, email TEXT NOT NULL, age INTEGER NOT NULL, score REAL NOT NULL, role TEXT NOT NULL, active INTEGER NOT NULL, bio TEXT)",
    );

    const router = adminRouter(db, [UserTable()], {
      basePath: "/admin",
      auth: async (req: Request) => await headerAuth(req),
      roles: ["admin"],
      csrfSecret: "test-secret-key",
    });
    const client = testClient(router);

    // Unauthenticated -> 401 on GET and POST
    const r1 = await client.get("/admin");
    assert(r1.status === 401, "index unauth 401");
    const r2 = await client.get("/admin/users");
    assert(r2.status === 401, "list unauth 401");
    const r3 = await client.get("/admin/users/new");
    assert(r3.status === 401, "new unauth 401");
    const r4 = await client.post("/admin/users/new", {
      headers: formHeaders("", "", ""),
      body: "name=Mallory",
    });
    assert(r4.status === 401, "post new unauth 401");
    const r5 = await client.get("/admin/users/1/edit");
    assert(r5.status === 401, "edit unauth 401");
    const r6 = await client.get("/admin/users/1/delete");
    assert(r6.status === 401, "delete unauth 401");

    // Wrong role -> 403 on GET and POST
    const viewer = authHeaders("bob", "viewer");
    const f1 = await client.get("/admin", { headers: viewer.clone() });
    assert(f1.status === 403, "index wrong role 403");
    const f2 = await client.get("/admin/users", { headers: viewer.clone() });
    assert(f2.status === 403, "list wrong role 403");
    const f3 = await client.post("/admin/users/new", {
      headers: formHeaders("bob", "viewer", ""),
      body: "name=Mallory",
    });
    assert(f3.status === 403, "post wrong role 403");

    // Login redirect when loginUrl is configured
    const db2 = await Sqlite.open(":memory:");
    await exec(db2, "CREATE TABLE audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, action TEXT NOT NULL)");
    const withLogin = testClient(
      adminRouter(db2, [AuditLogTable()], {
        basePath: "/admin",
        auth: async (req: Request) => await headerAuth(req),
        roles: ["admin"],
        loginUrl: "/login",
      }),
    );
    const redir = await withLogin.get("/admin");
    assert(redir.status === 302, "unauth GET redirects");
    assert(redir.headers.get("location") === "/login", "redirect location");
    const postUnauth = await withLogin.post("/admin/audit_log/new");
    assert(postUnauth.status === 401, "unauth POST returns 401 even with loginUrl");

    // Empty roles fails closed with 403
    const db3 = await Sqlite.open(":memory:");
    await exec(db3, "CREATE TABLE audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, action TEXT NOT NULL)");
    const closed = testClient(
      adminRouter(db3, [AuditLogTable()], {
        basePath: "/admin",
        auth: async (req: Request) => await headerAuth(req),
        roles: [],
      }),
    );
    const closedRes = await closed.get("/admin", {
      headers: authHeaders("alice", "admin"),
    });
    assert(closedRes.status === 403, "empty roles must fail closed");
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("full CRUD, search, pagination, validation, XSS escaping, and CSRF in SQLite", async () => {
  try {
    const db = await Sqlite.open(":memory:");
    await exec(
      db,
      "CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, email TEXT NOT NULL, age INTEGER NOT NULL, score REAL NOT NULL, role TEXT NOT NULL, active INTEGER NOT NULL, bio TEXT)",
    );

    let app = new Router();
    app.get("/health", async (_req) => new Response("ok"));
    mountAdmin(app, db, [UserTable({ textFields: ["bio"], pageSize: 2 })], {
      basePath: "/admin",
      title: "Fish Admin",
      auth: async (req: Request) => await headerAuth(req),
      roles: ["admin", "superadmin"],
      csrfSecret: "fixed-test-secret",
    });
    const client = testClient(app);

    // Regular route still works
    const health = await client.get("/health");
    const healthText = await health.text();
    assert(health.status === 200 && healthText === "ok", "health route works");

    // Index page & CSRF cookie issuance
    const idx = await client.get("/admin", {
      headers: authHeaders("alice", "admin"),
    });
    assert(idx.status === 200, "index 200");
    const csrfCookie = extractCsrfCookie(idx);
    assert(csrfCookie.startsWith("admin_csrf="), "csrf cookie set");
    const idxHtml = await idx.text();
    assert(idxHtml.includes("Fish Admin") && idxHtml.includes("Users"), "index renders table");
    assert(idx.headers.get("x-frame-options") === "DENY", "security header");

    // Create form gives CSRF token
    const newForm = await client.get("/admin/users/new", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(newForm.status === 200, "new form 200");
    const newFormHtml = await newForm.text();
    const csrfToken = extractCsrfToken(newFormHtml);
    assert(csrfToken.length > 10, "csrf token embedded");

    // POST without CSRF -> 403
    const noCsrf = await client.post("/admin/users/new", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body: "name=NoCsrf&email=a@b.c&age=20&score=1.5&role=member&active=true",
    });
    assert(noCsrf.status === 403, "missing csrf token rejected");

    // POST with wrong CSRF -> 403
    const badCsrf = await client.post("/admin/users/new", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body: "_csrf=wrong&name=Bad&email=a@b.c&age=20&score=1.5&role=member&active=true",
    });
    assert(badCsrf.status === 403, "wrong csrf token rejected");

    // POST with tampered cookie -> 403
    const badCookie = await client.post("/admin/users/new", {
      headers: formHeaders("alice", "admin", "admin_csrf=" + csrfToken + ".tampered"),
      body: "_csrf=" + encodeURIComponent(csrfToken.clone()) + "&name=Bad&email=a@b.c&age=20&score=1.5&role=member&active=true",
    });
    assert(badCookie.status === 403, "tampered csrf cookie rejected");

    // Validation error: invalid integer & invalid enum -> 400
    const badInput = await client.post("/admin/users/new", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body:
        "_csrf=" +
        encodeURIComponent(csrfToken.clone()) +
        "&name=Test&email=t@e.st&age=notanint&score=9.5&role=hacker&active=true",
    });
    assert(badInput.status === 400, "invalid input returns 400");
    const badHtml = await badInput.text();
    assert(badHtml.includes("Age must be an integer"), "integer validation error");
    assert(badHtml.includes("Role must be one of"), "enum validation error");

    // Create record 1 (with XSS payload in name and bio!)
    const xssName = '<script>alert("xss")</script>';
    const xssBio = '"><img src=x onerror=alert(1)>';
    const create1 = await client.post("/admin/users/new", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body:
        "_csrf=" +
        encodeURIComponent(csrfToken.clone()) +
        "&name=" +
        encodeURIComponent(xssName.clone()) +
        "&email=xss@example.com&age=30&score=4.5&role=admin&active=true&bio=" +
        encodeURIComponent(xssBio.clone()),
    });
    assert(create1.status === 303, "create1 303");
    assert(create1.headers.get("location") === "/admin/users", "create1 redirect");

    // Create records 2 and 3 (using x-csrf-token header for record 2)
    let hdr2 = formHeaders("alice", "admin", csrfCookie.clone());
    hdr2.set("x-csrf-token", csrfToken.clone());
    const create2 = await client.post("/admin/users/new", {
      headers: hdr2,
      body: "name=Bob&email=bob@example.com&age=25&score=3.25&role=member&active=true&bio=",
    });
    assert(create2.status === 303, "create2 with header csrf 303");

    const create3 = await client.post("/admin/users/new", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body:
        "_csrf=" +
        encodeURIComponent(csrfToken.clone()) +
        "&name=Charlie&email=charlie@example.com&age=40&score=5.0&role=moderator&bio=hello",
    });
    assert(create3.status === 303, "create3 303");

    // List page 1 (perPage=2): XSS must be escaped, pagination shows Page 1 of 2
    const list1 = await client.get("/admin/users", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(list1.status === 200, "list1 200");
    const list1Html = await list1.text();
    assert(!list1Html.includes("<script>alert"), "raw script tag must not appear");
    assert(list1Html.includes(escapeHtml(xssName)), "escaped xss name appears");
    assert(list1Html.includes(escapeHtml(xssBio)), "escaped xss bio appears");
    assert(list1Html.includes("Page 1 of 2 (3 total)"), "pagination summary");
    assert(list1Html.includes("Next"), "next page link");

    // List page 2
    const list2 = await client.get("/admin/users?page=2", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    const list2Html = await list2.text();
    assert(list2Html.includes("Charlie") && list2Html.includes("Previous"), "page 2 shows Charlie");

    // Search (including SQL injection probe + XSS in query)
    const searchBob = await client.get("/admin/users?q=bob", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    const searchBobHtml = await searchBob.text();
    assert(searchBobHtml.includes("Bob") && !searchBobHtml.includes("Charlie"), "search filters rows");

    const sqli = await client.get(
      "/admin/users?q=" + encodeURIComponent("' OR 1=1 -- <script>"),
      { headers: authHeaders("alice", "admin", csrfCookie.clone()) },
    );
    assert(sqli.status === 200, "sqli search safe");
    const sqliHtml = await sqli.text();
    assert(sqliHtml.includes("No records found."), "sqli does not bypass filter");
    assert(!sqliHtml.includes("<script>"), "search input escaped");

    // Edit GET & POST
    const editPage = await client.get("/admin/users/2/edit", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(editPage.status === 200, "edit page 200");
    const editHtml = await editPage.text();
    assert(editHtml.includes('value="Bob"'), "edit pre-populates name");

    const editPost = await client.post("/admin/users/2/edit", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body:
        "_csrf=" +
        encodeURIComponent(csrfToken.clone()) +
        "&name=Bobby&email=bobby@example.com&age=26&score=4.0&role=moderator&bio=Updated",
    });
    assert(editPost.status === 303, "edit post 303");

    const afterEdit = await client.get("/admin/users/2/edit", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    const afterEditHtml = await afterEdit.text();
    assert(afterEditHtml.includes('value="Bobby"'), "updated name persisted");
    assert(afterEditHtml.includes(">Updated</textarea>"), "updated bio persisted");

    // Delete confirmation GET & POST
    const delPage = await client.get("/admin/users/2/delete", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(delPage.status === 200, "delete confirm 200");
    const delHtml = await delPage.text();
    assert(delHtml.includes("Bobby") && delHtml.includes("Confirm Delete"), "delete confirm shows record");

    // Delete without CSRF -> 403
    const delNoCsrf = await client.post("/admin/users/2/delete", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body: "",
    });
    assert(delNoCsrf.status === 403, "delete without csrf 403");

    // Delete with CSRF -> 303
    const delPost = await client.post("/admin/users/2/delete", {
      headers: formHeaders("alice", "admin", csrfCookie.clone()),
      body: "_csrf=" + encodeURIComponent(csrfToken.clone()),
    });
    assert(delPost.status === 303, "delete post 303");

    // Deleted record now 404
    const gone = await client.get("/admin/users/2/edit", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(gone.status === 404, "deleted record 404");

    // Unknown table -> 404, invalid id -> 400
    const unknownTbl = await client.get("/admin/missing", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(unknownTbl.status === 404, "unknown table 404");
    const badId = await client.get("/admin/users/not-a-number/edit", {
      headers: authHeaders("alice", "admin", csrfCookie.clone()),
    });
    assert(badId.status === 400, "invalid integer pk 400");
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});
