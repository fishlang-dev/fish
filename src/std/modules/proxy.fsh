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

// A handler answering every request from the service at `url`, as proxyTo does, that also runs each
// read-only one (GET, HEAD, OPTIONS) through `router`, the port, and gives `report` a line for each
// difference in status, content type or body, JSON bodies compared by value; stderr unless given.
// The port's answers are never sent, and requests that change something reach only the service.
export function shadowTo(
  router: Router,
  url: string,
  report?: (line: string) => void,
): ServeHandler {
  const ours = router.handler();
  let say: (line: string) => void = (line: string) => {
    console.error("shadow: " + line);
  };
  if (report !== undefined) say = report!;
  return async (req: Request) => {
    const res = await __proxyShadow(
      url.clone(),
      ours.clone(),
      req,
      say.clone(),
    );
    return res;
  };
}
