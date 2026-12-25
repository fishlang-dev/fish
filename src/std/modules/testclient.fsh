// Requests sent to a Router in process through its handle, with no socket: its middleware, routes
// and notFound answer as they would under serve, for tests. The client owns the router, as its
// handler, since a Router can't be cloned and a request run on a task of its own takes a clone.
export class TestClient {
  private handler: ServeHandler;

  constructor(router: Router) {
    this.handler = router.handler();
  }

  // A path is sent to http://localhost; a full URL or a Request is sent as it is.
  async fetch(
    input: string | Request,
    init?: RequestInit | Request,
  ): Promise<Response> {
    const req =
      input instanceof Request
        ? __requestWith(input, init)
        : new Request(TestClient.url(input), init);
    const res = await this.run(req);
    return res;
  }

  // The message of the panic the request ends in, or "" when the router answers it. The request
  // runs on a task of its own, as under serve, so its panic ends only that task.
  async panicOf(
    input: string | Request,
    init?: RequestInit | Request,
  ): Promise<string> {
    const req =
      input instanceof Request
        ? __requestWith(input, init)
        : new Request(TestClient.url(input), init);
    try {
      await spawn(__testClientSend(this.handler.clone(), req)).join();
      return "";
    } catch (e) {
      return e.message.clone();
    }
  }

  async get(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("GET", path, init);
    return res;
  }

  async post(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("POST", path, init);
    return res;
  }

  async put(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("PUT", path, init);
    return res;
  }

  async patch(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("PATCH", path, init);
    return res;
  }

  async delete(path: string, init?: RequestInit | Request): Promise<Response> {
    const res = await this.send("DELETE", path, init);
    return res;
  }

  // The helper's method wins over one init gives.
  private async send(
    method: string,
    path: string,
    init?: RequestInit | Request,
  ): Promise<Response> {
    let req = new Request(TestClient.url(path), init);
    req.method = method;
    const res = await this.run(req);
    return res;
  }

  // While tracing is on, the request runs under a server span as serve's requests do, so a test
  // sees the spans a served request would make.
  private async run(req: Request): Promise<Response> {
    let traced: __traceRecord[] = [];
    let outer: i64[] = [];
    if (__traceOn()) {
      outer = __traceWords();
      traced.push(__traceRequest(req));
    }
    const res = await __testClientSend(this.handler.clone(), req);
    if (traced.length > 0) {
      __traceEnter(outer);
      __traceServed(traced, res.status);
    }
    return res;
  }

  private static url(input: string): string {
    return input.startsWith("/") ? "http://localhost" + input : input;
  }
}

async function __testClientSend(
  handler: ServeHandler,
  req: Request,
): Promise<Response> {
  const res = await handler(req);
  return res;
}

export function testClient(router: Router): TestClient {
  return new TestClient(router);
}

// A route `fuzzRoutes` found panicking or answering 500 or above: its method and path as the
// program's OpenAPI document writes them, the request's path and body, and the status, or 0 with
// the panic's message.
export type RouteFailure = {
  method: string;
  route: string;
  path: string;
  body: string;
  status: i64;
  panic: string;
};
export type RouteFuzzReport = {
  routes: i64;
  requests: i64;
  failures: RouteFailure[];
};
export type RouteFuzzOptions = { runs?: i64; seed?: i64 };

// Sends `runs` requests (100 unless given) to each of the program's routes, made from their types
// as its OpenAPI document gives them, each in a task of its own, as `fishc fuzz routes` does. The
// same seed sends the same requests; the clock seeds it unless one is given.
export async function fuzzRoutes(
  router: Router,
  options?: RouteFuzzOptions,
): Promise<RouteFuzzReport> {
  const runs = options?.runs ?? 100;
  const seed = (options?.seed ?? Date.now()) as u64;
  const report = await __fuzzRoutes(router.handler(), runs, seed);
  return report;
}
