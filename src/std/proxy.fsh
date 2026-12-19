// Under `fishc proxy`, a request no route takes, whatever its method, is forwarded to the service
// FISH_PROXY_FALLBACK names, and its answer given back: the routes ported so far are served here,
// the rest by the service being replaced.
function __proxyFallback(): string {
  let given = "";
  unsafe {
    const p = fsh_rt_getenv(cString("FISH_PROXY_FALLBACK"));
    if (!p.isNull()) given = fromCString(p);
  }
  return given;
}
function __routerForwarding(): boolean {
  return __proxyFallback() !== "";
}
async function __routerForward(req: Request): Promise<Response> {
  const res = await __proxyForward(__proxyFallback(), req);
  return res;
}
// With FISH_PROXY_SHADOW set as well, `fishc proxy --shadow`'s, serve answers every request from the
// service and runs the read-only ones through the program too, each difference a line on stderr.
function __proxyServed(handler: ServeHandler): ServeHandler {
  let shadow = "";
  unsafe {
    const p = fsh_rt_getenv(cString("FISH_PROXY_SHADOW"));
    if (!p.isNull()) shadow = fromCString(p);
  }
  if (shadow === "" || __proxyFallback() === "") return handler;
  return async (req: Request) => {
    const res = await __proxyShadow(
      __proxyFallback(),
      handler.clone(),
      req,
      (line: string) => {
        console.error("shadow: " + line);
      },
    );
    return res;
  };
}
