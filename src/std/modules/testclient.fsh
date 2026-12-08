// Requests sent to a Router in process through its handle, with no socket: its middleware, routes
// and notFound answer as they would under serve, for tests. The client owns the router, since a
// Router can't be cloned.
export class TestClient {
  private router: Router;

  constructor(router: Router) {
    this.router = router;
  }

  // A path is sent to http://localhost; a full URL or a Request is sent as it is.
  async fetch(input: string | Request, init?: RequestInit): Promise<Response> {
    const req = input instanceof Request ? input : new Request(TestClient.url(input), init);
    const res = await this.router.handle(req);
    return res;
  }

  async get(path: string, init?: RequestInit): Promise<Response> {
    const res = await this.send("GET", path, init);
    return res;
  }

  async post(path: string, init?: RequestInit): Promise<Response> {
    const res = await this.send("POST", path, init);
    return res;
  }

  async put(path: string, init?: RequestInit): Promise<Response> {
    const res = await this.send("PUT", path, init);
    return res;
  }

  async patch(path: string, init?: RequestInit): Promise<Response> {
    const res = await this.send("PATCH", path, init);
    return res;
  }

  async delete(path: string, init?: RequestInit): Promise<Response> {
    const res = await this.send("DELETE", path, init);
    return res;
  }

  // The helper's method wins over one init gives.
  private async send(method: string, path: string, init?: RequestInit): Promise<Response> {
    let req = new Request(TestClient.url(path), init);
    req.method = method;
    const res = await this.router.handle(req);
    return res;
  }

  private static url(input: string): string {
    return input.startsWith("/") ? "http://localhost" + input : input;
  }
}

export function testClient(router: Router): TestClient {
  return new TestClient(router);
}
