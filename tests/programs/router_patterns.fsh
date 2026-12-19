// case: router_pattern_falls_through
// expect: 200 post 12
// expect: 200 slug hello
// expect: 200 slug 12a
// A ':name{pattern}' segment matches only a value its whole pattern matches; any other passes on
// to the routes after it, as Hono's do.
async function main(): Promise<void> {
  let app = new Router();
  app.get("/posts/:id{[0-9]+}", async (req) => new Response("post " + req.param("id")));
  app.get("/posts/:slug", async (req) => new Response("slug " + req.param("slug")));
  for (const p of ["/posts/12", "/posts/hello", "/posts/12a"]) {
    const res = await app.handle(new Request("http://h" + p));
    const body = await res.text();
    console.log(res.status, body);
  }
}
// case: router_pattern_misses
// expect: 200 2024 hello
// expect: 404
// expect: 404
// expect: 405
// Patterns may hold braces of their own, every patterned segment must match, and a path no route
// takes for its method is still answered 405.
async function main(): Promise<void> {
  let app = new Router();
  app.get("/archive/:year{[0-9]{4}}/:title{[a-z]+}", async (req) => new Response(req.params.year + " " + req.params.title));
  app.post("/items/:id{[0-9]+}", async (_req) => new Response("made"));
  for (const p of ["/archive/2024/hello", "/archive/24/hello", "/archive/2024/Hello"]) {
    const res = await app.handle(new Request("http://h" + p));
    const body = await res.text();
    console.log(res.status === 200 ? "200 " + body : String(res.status));
  }
  const res = await app.handle(new Request("http://h/items/3"));
  console.log(res.status);
}
// case: router_pattern_decoded
// expect: 200 tag a b
// expect: 404
// The pattern is matched against the segment's percent-decoded value.
async function main(): Promise<void> {
  let app = new Router();
  app.get("/tags/:tag{[a-z ]+}", async (req) => new Response("tag " + req.param("tag")));
  for (const p of ["/tags/a%20b", "/tags/a%2Fb"]) {
    const res = await app.handle(new Request("http://h" + p));
    const body = await res.text();
    console.log(res.status === 200 ? "200 " + body : String(res.status));
  }
}
// case: router_pattern_mounted
// expect: 200 user 7
// expect: 404
// expect: 200 team 3
// A mounted router's routes keep their patterns, as do a StateRouter's.
async function main(): Promise<void> {
  let users = new Router();
  users.get("/:id{[0-9]+}", async (req) => new Response("user " + req.param("id")));
  let app = new Router();
  app.route("/users", users);
  let teams = new Router().state({ word: "team" });
  teams.get("/teams/:id{[0-9]+}", async (req, state) => new Response(state.word + " " + req.param("id")));
  for (const p of ["/users/7", "/users/me"]) {
    const res = await app.handle(new Request("http://h" + p));
    const body = await res.text();
    console.log(res.status === 200 ? "200 " + body : String(res.status));
  }
  const res = await teams.handle(new Request("http://h/teams/3"));
  const body = await res.text();
  console.log(res.status, body);
}
// case: router_pattern_listed
// expect: GET /posts/:id{[0-9]+}
// The routes list a path as it was written.
function main() {
  let app = new Router();
  app.get("/posts/:id{[0-9]+}", async (_req) => new Response("post"));
  const listed = app.routes();
  console.log(listed[0].method, listed[0].path);
}
// case: router_pattern_invalid
// error: invalid regular expression
// A pattern is compiled while compiling, so one that isn't a regex is refused.
function main() {
  let app = new Router();
  app.get("/posts/:id{[0-9}", async (_req) => new Response("post"));
}
// case: router_pattern_slash
// error: the pattern of ':id' matches within one segment of the path, so it can't hold '/'
function main() {
  let app = new Router();
  app.get("/posts/:id{[0-9]+/[a-z]+}", async (_req) => new Response("post"));
}
// case: router_pattern_route_method
// error: a route parameter's pattern is taken by 'get', 'post', 'put', 'patch', 'delete' and 'all'
function main() {
  let app = new Router();
  app.route("GET", "/posts/:id{[0-9]+}", async (_req) => new Response("post"));
}
// case: router_pattern_shadowed
// error: this route never runs: the route for 'GET /posts/:slug' is tried first and takes every request it would
// A plain ':param' takes every request a patterned one would.
function main() {
  let app = new Router();
  app.get("/posts/:slug", async (_req) => new Response("slug"));
  app.get("/posts/:id{[0-9]+}", async (_req) => new Response("post"));
}
