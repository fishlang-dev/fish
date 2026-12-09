// case: fuzz_routes_found
// expect: 2 routes, 200 requests
// expect: POST /users panic
// expect: GET /items/{id} 503 /items/-1
// expect: same seed, same failures: true
// Requests are made from the routes' types; an empty name panics the typed handler and a path
// parameter of -1 answers 503, each reported once with the request that did it.
import { fuzzRoutes, type RouteFuzzReport } from "std:testclient";
type NewUser = { name: string; age?: i64; tags: string[] };
type User = { id: i64; name: string };
async function fuzzed(seed: i64): Promise<RouteFuzzReport> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<User> => {
    const ids = [1];
    return { id: body.name === "" ? ids[3] : ids[0], name: body.name };
  });
  app.get("/items/:id", async (req) => req.params.id === "-1" ? new Response("down", { status: 503 }) : new Response("ok"));
  const report = await fuzzRoutes(app, { runs: 100, seed });
  return report;
}
async function main(): Promise<void> {
  const report = await fuzzed(7);
  console.log(`${report.routes} routes, ${report.requests} requests`);
  for (const f of report.failures) console.log(f.method, f.route, f.panic !== "" ? "panic" : `${f.status} ${f.path}`);
  const again = await fuzzed(7);
  console.log("same seed, same failures:", JSON.stringify(report.failures) === JSON.stringify(again.failures));
}
// case: fuzz_routes_sound
// expect: 1 routes, 50 requests, 0 failing
// A typed handler answers a body that isn't its type with 400, which isn't a failure.
import { fuzzRoutes } from "std:testclient";
type Point = { x: i64; y: i64; label?: string; kind: "a" | "b" };
async function main(): Promise<void> {
  let app = new Router();
  app.put("/points/:at", async (req, body: Point): Promise<Point> => ({ x: body.x, y: body.y, label: req.params.at, kind: body.kind }));
  const report = await fuzzRoutes(app, { runs: 50, seed: 3 });
  console.log(`${report.routes} routes, ${report.requests} requests, ${report.failures.length} failing`);
}
