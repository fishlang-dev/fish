// A small HTTP service for the FROM scratch image. serve listens on 0.0.0.0, every interface, so
// the container's published port reaches it. Written for the release the builder installs, 0.1.4,
// whose serve runs until the server stops.
async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.get("/", async (_req) => new Response("hello from Fish in a scratch image\n"));
  app.get("/hello/:name", async (req) => new Response(`hello, ${req.param("name")}\n`));
  await serve({ port: 8080 }, app.handler());
}
