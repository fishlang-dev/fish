// The shape `fishc openapi import` writes compiles as it is: typed handlers whose bodies are
// todo(), a JSON body as the second parameter, and a request reaching a stub panics.
// expect: 200 [[]]
// panic: not yet implemented
export type Pet = { id: i64; kind?: "cat" | "dog"; name: string; tag?: string | null };
export type NewPet = { kind?: "cat" | "dog"; name: string };
export type Pets = Pet[];
export type ListPetsQuery = { limit?: i64; tags?: string[] };

function routes(): Router {
  let app = new Router();
  // listPets: GET /pets - List all pets
  // query: _req.query<ListPetsQuery>()
  app.get("/pets", async (_req): Promise<Pets> => []);
  // POST /pets - Create a pet
  app.post("/pets", async (_req, _body: NewPet): Promise<Pet> => {
    todo();
  });
  // showPetById: GET /pets/{petId}
  // path: _req.params.petId (i64)
  app.get("/pets/:petId", async (_req): Promise<Pet> => {
    todo();
  });
  // deletePet: DELETE /pets/{petId}
  app.delete("/pets/:petId", async (_req): Promise<void> => {
    todo();
  });
  // uploadPhoto: PUT /pets/{petId}/photo
  // body: image/png, read from _req
  app.put("/pets/:petId/photo", async (_req): Promise<Response> => {
    todo();
  });
  return app;
}

async function main(): Promise<void> {
  const app = routes();
  const listed = await app.handle(new Request("http://h/pets"));
  console.log(listed.status, "[" + (await listed.text()) + "]");
  await app.handle(new Request("http://h/pets", { method: "POST", body: "{\"name\":\"tom\"}" }));
}
