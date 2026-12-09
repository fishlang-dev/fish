
// What a Router answers for a request no route takes, outside `fishc proxy`: nothing is forwarded.
function __routerForwarding(): boolean {
  return false;
}
async function __routerForward(_req: Request): Promise<Response> {
  return new Response("Not Found\n", { status: 404 });
}
function __proxyServed(handler: ServeHandler): ServeHandler {
  return handler;
}
