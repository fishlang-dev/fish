// A handler forwarding each request to the service at `url`, the same path and query, method,
// headers and body, with X-Forwarded-For, -Host and -Proto added, and giving back its answer,
// redirects included; 502 when the service can't be reached. Given to a Router's notFound, the
// routes ported so far are served here and everything else by the service being replaced.
export function proxyTo(url: string): ServeHandler {
  return async (req: Request) => {
    const res = await __proxyForward(url.clone(), req);
    return res;
  };
}
