// origins are the origins allowed, "*" for any; methods are those a preflight allows; credentials
// lets a browser send cookies and read the response.
export type CorsOptions = {
  origins?: string[];
  methods?: string[];
  credentials?: boolean;
};

// The Access-Control-Allow-Origin a request from origin gets, or "" for none. With credentials a
// "*" is refused.
export function allowedOrigin(
  origins: Ref<string[]>,
  origin: string,
  credentials: boolean,
): string {
  if (origins.includes("*")) return credentials ? "" : "*";
  return origins.includes(origin) ? origin : "";
}

// A Router middleware answering preflight requests itself and adding the Access-Control headers
// to every other response, the router's 404 and 405 included.
export function cors(
  options: CorsOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const origins = options.origins ?? ["*"];
  const methods = (
    options.methods ?? ["GET", "HEAD", "PUT", "POST", "DELETE", "PATCH"]
  ).join(", ");
  const credentials = options.credentials ?? false;
  assert(
    !(credentials && origins.includes("*")),
    'cors: credentials: true cannot be combined with wildcard origin "*"; list the allowed origins explicitly',
  );
  const varies = credentials || !origins.includes("*");
  return async (req, next) => {
    const allow = allowedOrigin(
      origins,
      req.headers.get("origin") ?? "",
      credentials,
    );
    let res: Response;
    if (
      req.method === "OPTIONS" &&
      req.headers.has("access-control-request-method")
    ) {
      res = new Response(null, { status: 204 });
      if (allow !== "") {
        res.headers.set("access-control-allow-methods", methods.clone());
        const asked = req.headers.get("access-control-request-headers");
        if (asked !== null)
          res.headers.set("access-control-allow-headers", asked);
      }
    } else {
      res = await next(req);
    }
    if (allow !== "") {
      res.headers.set("access-control-allow-origin", allow);
      if (credentials)
        res.headers.set("access-control-allow-credentials", "true");
    }
    if (varies) {
      const had = res.headers.get("vary");
      res.headers.set("vary", had === null ? "Origin" : had + ", Origin");
    }
    return res;
  };
}
