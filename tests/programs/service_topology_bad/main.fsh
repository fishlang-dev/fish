// error: a service's table takes 'url' or 'linked', not 'port'
// A topology file names each service's place with 'url' or 'linked' alone.
function users(): Router {
  let app = new Router();
  app.get("/", async (_req) => new Response("hi"));
  return app;
}

async function main(): Promise<void> {
  const api = client<typeof users>();
  console.log(api.base);
}
