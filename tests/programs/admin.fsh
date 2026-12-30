// case: admin_table_crud
// expect: 401 403 200 403 303 200 true false 303 303 404
// Admin UI derived from a @table type over SQLite: enforces auth, roles, CSRF, and HTML escaping.
import { exec } from "std:db";
import { Database as Sqlite } from "std:sqlite";
import { testClient } from "std:testclient";
import { adminRouter, table, type AdminUser } from "std:admin";

@table("items")
type Item = {
  id: i64;
  title: string;
  count: i64;
  active: boolean;
};

async function authFromHeader(req: Request): Promise<AdminUser | null> {
  const user = req.headers.get("x-user");
  if (user === null) return null;
  const role = req.headers.get("x-role") ?? "";
  return { id: user.clone(), name: user, roles: role === "" ? [] : [role] };
}

function getCookie(res: Ref<Response>): string {
  for (const c of res.cookies.toSetCookieHeaders()) {
    if (c.startsWith("admin_csrf=")) return c.split(";")[0]!;
  }
  return "";
}

function getCsrf(html: Ref<string>): string {
  const m = 'name="_csrf" value="';
  const i = html.indexOf(m);
  if (i < 0) return "";
  const s = i + (m.length as i64);
  const e = html.indexOf('"', s);
  return e < 0 ? "" : html.slice(s, e);
}

async function main(): Promise<void> {
  try {
    const db = await Sqlite.open(":memory:");
    await exec(
      db,
      "CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, count INTEGER NOT NULL, active INTEGER NOT NULL)",
    );
    const client = testClient(
      adminRouter(db, [ItemTable()], {
        basePath: "/admin",
        auth: async (req: Request) => await authFromHeader(req),
        roles: ["admin"],
        csrfSecret: "golden-secret",
      }),
    );

    const unauth = await client.get("/admin");
    let viewerHdr = new Headers();
    viewerHdr.set("x-user", "bob");
    viewerHdr.set("x-role", "viewer");
    const forbidden = await client.get("/admin", { headers: viewerHdr });

    let adminHdr = new Headers();
    adminHdr.set("x-user", "alice");
    adminHdr.set("x-role", "admin");
    const formRes = await client.get("/admin/items/new", { headers: adminHdr.clone() });
    const cookie = getCookie(formRes);
    const token = getCsrf(await formRes.text());

    let postHdr = adminHdr.clone();
    postHdr.set("cookie", cookie.clone());
    postHdr.set("content-type", "application/x-www-form-urlencoded");
    const noCsrf = await client.post("/admin/items/new", {
      headers: postHdr.clone(),
      body: "title=Widget&count=3&active=true",
    });
    const created = await client.post("/admin/items/new", {
      headers: postHdr.clone(),
      body:
        "_csrf=" +
        encodeURIComponent(token.clone()) +
        "&title=" +
        encodeURIComponent("<script>x</script>") +
        "&count=5&active=true",
    });

    const listRes = await client.get("/admin/items", { headers: adminHdr.clone() });
    const listHtml = await listRes.text();
    const escaped = listHtml.includes("&lt;script&gt;x&lt;/script&gt;");
    const raw = listHtml.includes("<script>x</script>");

    const edited = await client.post("/admin/items/1/edit", {
      headers: postHdr.clone(),
      body: "_csrf=" + encodeURIComponent(token.clone()) + "&title=Updated&count=9&active=true",
    });
    const deleted = await client.post("/admin/items/1/delete", {
      headers: postHdr.clone(),
      body: "_csrf=" + encodeURIComponent(token.clone()),
    });
    const afterDel = await client.get("/admin/items/1/edit", { headers: adminHdr });

    console.log(
      unauth.status,
      forbidden.status,
      formRes.status,
      noCsrf.status,
      created.status,
      listRes.status,
      escaped,
      raw,
      edited.status,
      deleted.status,
      afterDel.status,
    );
  } catch (e) {
    console.log("error:", e.message);
  }
}
