export type User = { id: i64; name: string };

export function users(): Router {
  let app = new Router();
  app.get("/users/:id", async (req): Promise<User> => ({ id: 1, name: req.param("id") }));
  return app;
}
