// `fishc routes`: the routes a program's routers serve, in the order each tries them, and a route
// that never runs refused.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, ran, removed, scratch } from "./support.fsh";

const SERVICE = `async function main(): Promise<void> {
  let users = new Router();
  users.get("/me", async (_req) => new Response("me"));
  users.get("/:id", async (_req) => new Response("user"));
  let app = new Router();
  app.get("/", async (_req) => new Response("home"));
  app.route("/users", users);
  app.all("/*", async (_req) => new Response("anything"));
  const res = await app.handle(new Request("http://h/"));
  console.log(res.status);
}
`;

const SHADOWED = `function main() {
  let app = new Router();
  app.get("/users/:id", async (_req) => new Response("user"));
  app.get("/users/me", async (_req) => new Response("me"));
}
`;

test(
  "fishc routes lists a router's table with mounted routes under their prefix, and refuses a route that never runs",
  () => {
    const dir = scratch("fish-routes-");
    try {
      writeFileSync(join(dir, "main.fsh"), SERVICE);
      writeFileSync(join(dir, "shadowed.fsh"), SHADOWED);
    } catch (e) {
      assert(false, e.message);
    }
    ran(
      fishc(dir, ["routes", "main.fsh"]),
      0,
      `GET  /           main.fsh:6:3
GET  /users/me   main.fsh:3:3
GET  /users/:id  main.fsh:4:3
ALL  /*          main.fsh:8:3
`,
      "",
      "the table",
    );
    const refused = fishc(dir, ["routes", "shadowed.fsh"]);
    assert(
      refused.code === 1 &&
        refused.out === "" &&
        refused.err.includes(
          "error[E0513]: this route never runs: the route for 'GET /users/:id' is tried first",
        ),
      refused.err,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
