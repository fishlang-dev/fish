// A small HTTP service: a greeting by name and a JSON health check, on the port PORT names, or
// 8080. With PORT=0 the system picks a free port, which the line it writes to stderr names.
async function main(): Promise<void> throws IoError {
  const port = parseInt(process.env.PORT ?? "8080") ?? 8080;
  let app = new Router();
  app.get("/hello/:name", async (req) => new Response(`hello, ${req.param("name")}\n`));
  app.get("/health", async (_req) => Response.json({ ok: true }));
  const server = await serve({ port, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { console.error(`listening on http://127.0.0.1:${info.port}`); } }, app.handler());
  await server.finished;
}
