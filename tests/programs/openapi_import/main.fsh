// An OpenAPI document imported with { type: "openapi" } is a typed client made while compiling:
// the default export a class taking the base URL, a method per operation named by its operationId
// or its method and path, path params typed and sent as one segment each, query params in an
// object after the body, and each schema's type exported by name, `Error` as `ErrorSchema`.
// expect: 1 rex
// expect: rex?limit=1&tag=a%20b%26c
// expect: 7 tom -
// expect: 7 tom null
// expect: gone 7
// expect: 200 ok
// expect: missing 404 none
import Pets, { type NewPet, type Pet } from "./pets.json" with { type: "openapi" };

function describe(p: Pet): string {
  return String(p.id) + " " + p.name + " " + (p.tag ?? "-");
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/pets", async (req): Promise<Pet[]> => [{ id: 1, name: "rex" + new URL(req.url).search, kind: "dog" }]);
  app.post("/pets", async (_req, body: NewPet): Promise<Pet> => ({ id: 7, name: body.name, kind: body.kind, owner: null }));
  app.get("/pets/:petId", async (req) => {
    if (req.param("petId") === "404") return new Response("none", { status: 404 });
    return Response.json({ id: 7, name: "tom", kind: "cat", owner: null });
  });
  app.delete("/pets/:petId", async (req) => {
    console.log("gone", req.param("petId"));
    return new Response(null, { status: 204 });
  });
  app.get("/health", async (_req) => new Response("ok"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const api = new Pets("http://127.0.0.1:" + String(found.port.load()));
  try {
    const all = await api.listPets();
    const some = await api.listPets({ tag: "a b&c", limit: 1 });
    console.log(all.length, all[0]!.name);
    console.log(some[0]!.name);
    const made = await api.postPets({ name: "tom", kind: "cat" });
    console.log(describe(made));
    const shown = await api.showPet(7);
    console.log(shown.id, shown.name, shown.owner ?? "null");
    await api.deletePet(7);
    const health = await api.getHealth();
    const said = await health.text();
    console.log(health.status, said);
    await api.showPet(404);
  } catch (e) {
    console.log("missing", e.status, e.body);
  }
}
