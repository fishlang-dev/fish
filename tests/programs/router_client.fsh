// case: router_client_typed
// expect: 3 a b/c%é
// expect: 4 ann POST -
// expect: gone 7
// expect: 200 plain
// expect: GET any
// expect: PUT any
// expect: post 9 of 2
// expect: missing 404 gone
// A client of a router has a method per route added before it, named from its method and path,
// taking the path's params as strings, each sent as one segment, and the body as its handler's
// type, answering with what the handler answers: JSON read as its type, nothing, or the response
// itself; a mounted router's routes are below its prefix, and an answer that isn't ok throws.
type NewUser = { name: string; age?: i64 };
type User = { id: i64; name: string; nick?: string };
type Post = { id: i64; title: string };
async function main(): Promise<void> {
  let posts = new Router();
  posts.get("/:post", async (req): Promise<Post> => ({ id: 9, title: "post " + req.param("post") + " of " + req.param("user") }));
  let app = new Router();
  app.get("/users/:id", async (req): Promise<User> => ({ id: 3, name: req.param("id") }));
  app.post("/users", async (req, body: NewUser): Promise<User> => ({ id: 4, name: body.name + " " + req.method }));
  app.delete("/users/:id", async (req: Request): Promise<void> => {
    console.log("gone", req.param("id"));
  });
  app.get("/plain", async (_req) => new Response("plain"));
  app.all("/any", async (req) => new Response(req.method + " any"));
  app.route("/users/:user/posts", posts);
  app.get("/missing", async (_req) => new Response("gone", { status: 404 }));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let api = client<typeof app>("http://127.0.0.1:" + String(0));
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  api.base = "http://127.0.0.1:" + String(found.port.load()) + "/";
  try {
    const u = await api.getUsersId("a b/c%é");
    console.log(u.id, u.name);
    const m = await api.postUsers({ name: "ann" });
    console.log(m.id, m.name, m.nick ?? "-");
    await api.deleteUsersId("7");
    const r = await api.getPlain();
    const t = await r.text();
    console.log(r.status, t);
    const g = await api.getAny();
    const gt = await g.text();
    console.log(gt);
    const p = await api.putAny();
    const pt = await p.text();
    console.log(pt);
    const post = await api.getUsersUserPostsPost("2", "9");
    console.log(post.title);
    await api.getMissing();
  } catch (e) {
    console.log("missing", e.status, e.body);
  }
}
// case: router_client_state
// expect: 0 ann
// expect: 1 bob
// expect: down 0 ClientError
// A StateRouter's client takes the body its handlers read after the state, named functions typed
// by their declarations; a request no server answers throws with status 0.
type NewUser = { name: string };
type User = { id: i64; name: string };
type App = shared<{ hits: Atomic<i64> }>;
async function create(_req: Request, state: App, body: NewUser): Promise<User> {
  return { id: state.hits.add(1), name: body.name };
}
async function main(): Promise<void> {
  const initial: App = shared({ hits: new Atomic(0) });
  let app = new Router().state(initial);
  app.post("/users", create);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let api = client<typeof app>("");
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  api.base = "http://127.0.0.1:" + String(found.port.load());
  try {
    const a = await api.postUsers({ name: "ann" });
    console.log(a.id, a.name);
    const b = await api.postUsers({ name: "bob" });
    console.log(b.id, b.name);
  } catch (e) {
    console.log("failed", e.message);
  }
  api.base = "http://127.0.0.1:1";
  try {
    await api.postUsers({ name: "cy" });
  } catch (e) {
    console.log("down", e.status, e.name);
  }
}
// case: router_client_typed_body
// error: is not assignable
// A client's method takes the body its route's handler reads.
type NewUser = { name: string; age: i64 };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<NewUser> => body);
  const api = client<typeof app>("http://localhost:3000");
  const made = await api.postUsers({ name: "ann", age: "3" });
  console.log(made.name);
}
// case: router_client_not_router
// error: 'client<typeof app>' makes a client of a router declared in this function
// A client is made of a router in sight.
async function main(): Promise<void> {
  const app = "http://localhost:3000";
  const api = client<typeof app>(app);
  console.log(api);
}
