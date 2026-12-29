// The server scripts/interop.fsh puts through Autobahn and h2spec: a WebSocket route echoing each
// message on /ws, and any request on / answered with its body's length, so h2spec's frames carry
// a body the server reads. Listens on 127.0.0.1 at the port its one argument names.
async function main(): Promise<void> throws IoError {
  const port = process.argv.length > 2 ? parseInt(process.argv[2])! : 9001;
  let app = new Router();
  app.ws("/ws", async (ws, _req) => {
    for await (const m of ws) ws.send(m);
  });
  app.all("/", async (req) => {
    const body = await req.bytes();
    return new Response(String(body.length));
  });
  const server = await serve({ port, hostname: "127.0.0.1" }, app.handler());
  await server.finished;
}
