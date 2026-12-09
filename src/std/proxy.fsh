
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
