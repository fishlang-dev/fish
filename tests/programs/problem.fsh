// case: problem_thrown
// expect: 404 application/problem+json [{"type":"about:blank","title":"Not Found","status":404,"detail":"no user 7"}]
// expect: 200 text/plain;charset=UTF-8 [user 1]
// expect: 409 application/problem+json [{"type":"https://example.com/probs/taken","title":"Name taken","status":409,"instance":"/users/ada","name":"ada","tries":2}]
// expect: 422 application/problem+json [{"type":"about:blank","title":"Unprocessable Content","status":422}]
// A Problem a handler throws or gives answers as RFC 9457 problem details: the standard members
// first, about:blank's title the status's reason phrase, then the extensions, leaving out one
// that names a standard member.
import { Problem } from "std:problem";

function find(id: string): string throws Problem {
  if (id !== "1") throw new Problem(404, { detail: "no user " + id });
  return "user " + id;
}

async function show(app: Ref<Router>, method: string, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path, { method }));
  const type = res.headers.get("content-type") ?? "none";
  const text = await res.text();
  console.log(res.status, type, "[" + text + "]");
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response(find(req.param("id"))));
  app.post("/users/:name", async (req) => {
    let more = new Map<string, Json>();
    more.set("name", req.param("name"));
    more.set("tries", 2.0);
    more.set("status", 500.0);
    throw new Problem(409, { type: "https://example.com/probs/taken", title: "Name taken", instance: req.path.clone(), extensions: more });
  });
  app.put("/check", async (_req): Promise<Problem> => new Problem(422));
  await show(app, "GET", "/users/7");
  await show(app, "GET", "/users/1");
  await show(app, "POST", "/users/ada");
  await show(app, "PUT", "/check");
}
