// case: csrf_router
// expect: GET /form 200
// expect: POST /save 403 -
// expect: POST /save 403 -
// expect: POST /save 403 -
// expect: POST /save 200 saved
// expect: POST /save 200 saved n=1
// expect: POST /save 403 -
// expect: POST /save 200 saved
// expect: PUT /save 403 -
// expect: same token true
// A GET passes and hands out the session's token; an unsafe request passes only with that token
// in the X-CSRF-Token header or a _csrf form field, which the route can still read; a wrong token,
// or a token with no session, is refused, and a bearer-token request is exempt.
import { session } from "std:session";
import { csrf, csrfToken } from "std:csrf";
async function ask(app: Ref<Router>, method: string, cookie: string, headers: Ref<Headers>, body: string | null): Promise<void> {
  let h = headers.clone();
  if (cookie !== "") h.set("cookie", cookie);
  const req = body === null ? new Request("http://h/save", { method, headers: h }) : new Request("http://h/save", { method, headers: h, body });
  const res = await app.handle(req);
  const status = res.status;
  const text = await res.text();
  console.log(method, "/save", status, status === 200 ? text : "-");
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(session({ secret: "keyboard cat" }));
  app.use(csrf());
  app.get("/form", async (req) => new Response(csrfToken(req)));
  app.get("/again", async (req) => new Response(csrfToken(req)));
  app.post("/save", async (req) => {
    if (!req.headers.has("content-type")) return new Response("saved");
    try {
      const form = await req.formData();
      const n = form.get("n");
      return new Response(typeof n === "string" ? "saved n=" + n : "saved");
    } catch (e) {
      return new Response("bad form", { status: 400 });
    }
  });
  app.put("/save", async (_req) => new Response("saved"));
  const first = await app.handle(new Request("http://h/form"));
  const cookie = first.cookies.toSetCookieHeaders()[0].split(";")[0];
  const token = await first.text();
  console.log("GET /form", first.status);
  const none = new Headers();
  await ask(app, "POST", cookie, none, null);
  let wrong = new Headers();
  wrong.set("x-csrf-token", "nope");
  await ask(app, "POST", cookie, wrong, null);
  let wrongFirst = new Headers();
  wrongFirst.set("x-csrf-token", (token[0] === "A" ? "B" : "A") + token.slice(1));
  await ask(app, "POST", cookie, wrongFirst, null);
  let right = new Headers();
  right.set("x-csrf-token", token.clone());
  await ask(app, "POST", cookie, right, null);
  let form = new Headers();
  form.set("content-type", "application/x-www-form-urlencoded");
  await ask(app, "POST", cookie, form, "_csrf=" + token.clone() + "&n=1");
  await ask(app, "POST", "", right, null);
  let api = new Headers();
  api.set("authorization", "Bearer abc");
  await ask(app, "POST", "", api, null);
  await ask(app, "PUT", cookie, none, null);
  let h = new Headers();
  h.set("cookie", cookie.clone());
  const again = await app.handle(new Request("http://h/again", { headers: h }));
  const second = await again.text();
  console.log("same token", second === token);
}
// case: csrf_options
// expect: 403 200 200 200
// The header and the form field can be renamed, and the bearer scheme is matched in any case.
import { session } from "std:session";
import { csrf, csrfToken } from "std:csrf";
async function main(): Promise<void> {
  let app = new Router();
  app.use(session({ secret: "s" }));
  app.use(csrf({ header: "x-xsrf-token", field: "token" }));
  app.get("/t", async (req) => new Response(csrfToken(req)));
  app.delete("/x", async (_req) => new Response("gone"));
  const first = await app.handle(new Request("http://h/t"));
  const cookie = first.cookies.toSetCookieHeaders()[0].split(";")[0];
  const token = await first.text();
  let old = new Headers();
  old.set("cookie", cookie.clone());
  old.set("x-csrf-token", token.clone());
  let renamed = new Headers();
  renamed.set("cookie", cookie.clone());
  renamed.set("x-xsrf-token", token.clone());
  let api = new Headers();
  api.set("authorization", "bearer abc");
  const a = await app.handle(new Request("http://h/x", { method: "DELETE", headers: old }));
  const b = await app.handle(new Request("http://h/x", { method: "DELETE", headers: renamed }));
  const c = await app.handle(new Request("http://h/x", { method: "DELETE", headers: api }));
  let form = new Headers();
  form.set("cookie", cookie.clone());
  form.set("content-type", "application/x-www-form-urlencoded");
  const d = await app.handle(new Request("http://h/x", { method: "DELETE", headers: form, body: "token=" + token.clone() }));
  console.log(a.status, b.status, c.status, d.status);
}
// case: csrf_bearer_only_exemption
// Only a non-empty Bearer authorization header is exempt from CSRF checks; Basic or bare "Bearer "
// still requires a valid CSRF token.
// expect: basic 403 empty-bearer 403 bearer 200
import { session } from "std:session";
import { csrf } from "std:csrf";

async function main(): Promise<void> {
  let app = new Router();
  app.use(session({ secret: "s" }));
  app.use(csrf());
  app.post("/save", async (_req) => new Response("ok"));

  let hBasic = new Headers();
  hBasic.set("authorization", "Basic dXNlcjpwYXNz");
  const rBasic = await app.handle(new Request("http://h/save", { method: "POST", headers: hBasic }));

  let hEmpty = new Headers();
  hEmpty.set("authorization", "Bearer ");
  const rEmpty = await app.handle(new Request("http://h/save", { method: "POST", headers: hEmpty }));

  let hBearer = new Headers();
  hBearer.set("authorization", "Bearer tok");
  const rBearer = await app.handle(new Request("http://h/save", { method: "POST", headers: hBearer }));

  console.log("basic", rBasic.status, "empty-bearer", rEmpty.status, "bearer", rBearer.status);
}
