// case: service_client_linked
// expect: 1 ann
// expect: 2 bob
// expect: failed 500 {"error":"Internal Server Error"}
// expect: gone 404 gone
// A service is a top-level function taking nothing that declares a router and returns it. With no
// topology file, its client calls that router linked into this binary, answering as a server would:
// a handler's throw is a 500 and an answer that isn't ok throws a ClientError.
type User = { id: i64; name: string };
type NewUser = { name: string };
function users(): Router {
  let app = new Router();
  app.get("/users/:id", async (req): Promise<User> => {
    if (req.param("id") === "0") throw new Error("no such user");
    return { id: 1, name: req.param("id") };
  });
  app.post("/users", async (_req, body: NewUser): Promise<User> => ({ id: 2, name: body.name }));
  app.get("/gone", async (_req) => new Response("gone", { status: 404 }));
  return app;
}
async function main(): Promise<void> {
  const api = client<typeof users>();
  try {
    const u = await api.getUsersId("ann");
    console.log(u.id, u.name);
    const m = await api.postUsers({ name: "bob" });
    console.log(m.id, m.name);
  } catch (e) {
    console.log("unexpected", e.message);
  }
  try {
    await api.getUsersId("0");
  } catch (e) {
    console.log("failed", e.status, e.body);
  }
  try {
    await api.getGone();
  } catch (e) {
    console.log("gone", e.status, e.body);
  }
}
// case: service_client_timeout
// expect: timeout 0 no answer came within 50 ms
// expect: slow finished, aborted: true
// expect: 1 ann
// A service client's timeout gives up on a call; the handler runs on with its request's signal
// aborted, as a server's does when its client hangs up.
type User = { id: i64; name: string };
function users(): Router {
  let app = new Router();
  app.get("/slow", async (req): Promise<void> => {
    await sleep(200);
    console.log("slow finished, aborted:", req.signal.aborted);
  });
  app.get("/users/:id", async (req): Promise<User> => ({ id: 1, name: req.param("id") }));
  return app;
}
async function main(): Promise<void> {
  let api = client<typeof users>();
  api.timeout = 50;
  try {
    await api.getSlow();
  } catch (e) {
    console.log("timeout", e.status, e.message);
  }
  await sleep(300);
  api.timeout = 0;
  try {
    const u = await api.getUsersId("ann");
    console.log(u.id, u.name);
  } catch (e) {
    console.log("unexpected", e.message);
  }
}
// case: service_client_args
// error: 'client<typeof users>()' takes no arguments: the topology file says whether 'users' is linked into this binary or reached at a URL
// A service's client is made with nothing: where its calls go is the topology's to say.
function users(): Router {
  let app = new Router();
  app.get("/", async (_req) => new Response("hi"));
  return app;
}
async function main(): Promise<void> {
  const api = client<typeof users>("http://localhost:3000");
  console.log(api.base);
}
// case: service_client_not_service
// error: makes a client of a service, a top-level function taking nothing that declares a router as 'new Router()' and returns it; 'count' isn't one
// A client made with nothing is a service's.
function count(): i64 {
  return 1;
}
async function main(): Promise<void> {
  const api = client<typeof count>();
  console.log(api);
}
