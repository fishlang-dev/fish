// case: problem_json_all_errors
// expect: 415 application/problem+json Unsupported Media Type
// expect: 400 application/problem+json 3 [email:string, age:i64, active:boolean] false
// expect: 400 application/problem+json 3 [email:string, age:i64, active:boolean] false
// expect: 400 application/problem+json 4 [address.city:string, address.zip:string, items[0].price:f64, items[1].qty:i64] false
// expect: 400 application/problem+json 2 [a:string, b:string] true
// expect: 422 application/json custom|400|/users|3
// expect: openapi true true true
// expect: client 400 3 email
// A typed route answers 400 and 415 with RFC 9457 application/problem+json, collects every
// missing and mistyped field (including nested objects and arrays) up to maxValidationErrors with
// truncated: true when more exist, lets Router.onValidationError customize the response shape,
// describes ProblemDetails in OpenAPI, and parses it into ClientError.problem on generated clients.
type UserBody = { email: string; age: i64; active: boolean };
type Address = { city: string; zip: string };
type LineItem = { price: f64; qty: i64 };
type OrderBody = { address: Address; items: LineItem[] };
type FiveFields = { a: string; b: string; c: string; d: string; e: string };

function summarize(p: Ref<ProblemDetails>): string {
  const errs = p.errors ?? [];
  let parts: string[] = [];
  for (const e of errs) parts.push(e.path + ":" + e.expected);
  return (
    String(errs.length) +
    " [" +
    parts.join(", ") +
    "] " +
    (p.truncated === true ? "true" : "false")
  );
}

async function main(): Promise<void> {
  let app = new Router();
  app.post(
    "/users",
    async (_req, body: UserBody): Promise<string> => body.email,
  );
  app.post(
    "/orders",
    async (_req, body: OrderBody): Promise<i64> => body.items.length as i64,
  );
  app.openapi("/openapi.json");

  // 415 Unsupported Media Type as application/problem+json
  let h415 = new Headers();
  h415.set("content-type", "text/plain");
  const r415 = await app.handle(
    new Request("http://h/users", {
      method: "POST",
      body: "hi",
      headers: h415,
    }),
  );
  const p415 = await r415.json<ProblemDetails>();
  console.log(r415.status, r415.headers.get("content-type") ?? "", p415.title);

  // 400 with {} reports every missing field at once
  const rEmpty = await app.handle(
    new Request("http://h/users", { method: "POST", body: "{}" }),
  );
  const pEmpty = await rEmpty.json<ProblemDetails>();
  console.log(
    rEmpty.status,
    rEmpty.headers.get("content-type") ?? "",
    summarize(pEmpty),
  );

  // 400 with mistyped fields reports every mistyped and missing field at once
  const rMixed = await app.handle(
    new Request("http://h/users", {
      method: "POST",
      body: '{"email":123,"age":"old"}',
    }),
  );
  const pMixed = await rMixed.json<ProblemDetails>();
  console.log(
    rMixed.status,
    rMixed.headers.get("content-type") ?? "",
    summarize(pMixed),
  );

  // Nested object and array element paths
  const rNested = await app.handle(
    new Request("http://h/orders", {
      method: "POST",
      body: '{"address":{"city":42},"items":[{"price":"free","qty":1},{"price":9.5}]}',
    }),
  );
  const pNested = await rNested.json<ProblemDetails>();
  console.log(
    rNested.status,
    rNested.headers.get("content-type") ?? "",
    summarize(pNested),
  );

  // Truncation cap via RouterOptions.maxValidationErrors
  let capped = new Router({ maxValidationErrors: 2 });
  capped.post(
    "/five",
    async (_req, body: FiveFields): Promise<string> => body.a,
  );
  const rCap = await capped.handle(
    new Request("http://h/five", { method: "POST", body: "{}" }),
  );
  const pCap = await rCap.json<ProblemDetails>();
  console.log(
    rCap.status,
    rCap.headers.get("content-type") ?? "",
    summarize(pCap),
  );

  // Custom Router.onValidationError hook
  let custom = new Router();
  custom.post(
    "/users",
    async (_req, body: UserBody): Promise<string> => body.email,
  );
  custom.onValidationError((problem, req) => {
    const count = (problem.errors ?? []).length;
    return Response.json(
      {
        custom:
          "custom|" +
          String(problem.status) +
          "|" +
          req.path +
          "|" +
          String(count),
      },
      { status: 422 },
    );
  });
  const rCustom = await custom.handle(
    new Request("http://h/users", { method: "POST", body: "{}" }),
  );
  const customBody = await rCustom.json<{ custom: string }>();
  console.log(
    rCustom.status,
    rCustom.headers.get("content-type") ?? "",
    customBody.custom,
  );

  // OpenAPI document describes ProblemDetails and ValidationIssue for 400 and 415
  const rDoc = await app.handle(new Request("http://h/openapi.json"));
  const docText = await rDoc.text();
  console.log(
    "openapi",
    docText.includes('"application/problem+json"'),
    docText.includes('"ProblemDetails"'),
    docText.includes('"ValidationIssue"'),
  );

  // Generated client parses ProblemDetails into ClientError.problem
  let api = client<typeof app>("http://127.0.0.1:0");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  api.base = "http://127.0.0.1:" + String(found.port.load());
  // Send a raw invalid request through __routerClientSend via a mismatched server route
  let badServer = new Router();
  badServer.post(
    "/users",
    async (_req, body: UserBody): Promise<string> => body.email,
  );
  const badPort = shared({ port: new Atomic(0) });
  const badSeen = badPort.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          badSeen.port.store(info.port);
        },
      },
      badServer.handler(),
    ),
  );
  while (badPort.port.load() === 0) await sleep(1);
  let rawClient = new Router();
  rawClient.post("/users", async (_req, _body: {}): Promise<string> => "");
  let rawApi = client<typeof rawClient>(
    "http://127.0.0.1:" + String(badPort.port.load()),
  );
  try {
    await rawApi.postUsers({});
  } catch (e) {
    const p = e.problem;
    const errs = p !== null ? (p.errors ?? []) : [];
    console.log(
      "client",
      e.status,
      errs.length,
      errs.length > 0 ? errs[0].path : "",
    );
  }
}
