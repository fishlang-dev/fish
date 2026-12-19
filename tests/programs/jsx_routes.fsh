// case: jsx_routes_links
// expect: <a href="/users/7?tab=posts#top">7</a><a href="/users/new">new</a><a href="https://example.com/x">out</a><a href="/assets/app.css">css</a>
// expect: <form action="/users" method="post"><input name="name"><input type="hidden" name="_csrf" value="t"><button>add</button></form>
// expect: 200 user 7
// Links and forms whose paths reach the program's routes, a template's values standing for any
// segment, a query and fragment left out, a path elsewhere unchecked, and a static prefix counted.
type NewUser = { name: string; age?: i64 };
function page(id: i64): Html {
  return <>
    <a href={`/users/${id}?tab=posts#top`}>{id}</a>
    <a href="/users/new">new</a>
    <a href="https://example.com/x">out</a>
    <a href="/assets/app.css">css</a>
  </>;
}
function form(): Html {
  return <form action="/users" method="post"><input name="name" /><input type="hidden" name="_csrf" value="t" /><button>add</button></form>;
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  app.post("/users", async (_req, body: NewUser): Promise<NewUser> => body);
  app.static("/assets", ".");
  console.log(page(7).toString());
  console.log(form().toString());
  const res = await app.handle(new Request("http://h/users/7"));
  console.log(res.status, await res.text());
}
// case: jsx_routes_mounted
// expect: <a href="/api/items/3">item</a>
// A mounted router's routes are reached under its prefix.
function main() {
  let items = new Router();
  items.get("/items/:id", async (req) => new Response(req.param("id")));
  let app = new Router();
  app.route("/api", items);
  console.log(<a href="/api/items/3">item</a>.toString());
}
// case: jsx_routes_no_route
// error: the link to '/user/1' reaches no route the program adds
function main() {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response(req.param("id")));
  console.log(<a href="/user/1">me</a>.toString());
}
// case: jsx_routes_param_missing
// error: the link to '/users' reaches no route the program adds
function main() {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response(req.param("id")));
  console.log(<a href="/users">all</a>.toString());
}
// case: jsx_routes_method
// error: no route serves POST '/users/${...}': the routes for this path answer GET
function main() {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response(req.param("id")));
  const id: i64 = 2;
  console.log(<form action={`/users/${id}`} method="post"></form>.toString());
}
// case: jsx_routes_unknown_field
// errors: 2
// error: the form posting to '/users' submits no field 'name', which its handler's '{ name: string }' requires
// error: the form posting to '/users' submits a field 'nmae', but its handler reads a '{ name: string }'
type NewUser = { name: string };
function main() {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<NewUser> => body);
  console.log(<form action="/users" method="post"><input name="nmae" /></form>.toString());
}
// case: jsx_routes_missing_field
// error: the form posting to '/users' submits no field 'email', which its handler's '{ email: string; name: string }' requires
type Signup = { name: string; email: string };
function main() {
  let app = new Router();
  app.post("/users", async (_req, body: Signup): Promise<Signup> => body);
  console.log(<form action="/users" method="post"><input name="name" /></form>.toString());
}
// case: jsx_routes_unplaced
// expect: <a href="/nowhere">x</a>
// A route added to a router a parameter holds can't be placed, so no link is checked.
function routes(r: Mut<Router>) {
  r.get("/users/:id", async (req) => new Response(req.param("id")));
}
function main() {
  let app = new Router();
  routes(app);
  console.log(<a href="/nowhere">x</a>.toString());
}
