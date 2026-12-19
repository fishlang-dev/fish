type __LambdaHttp = { method: string };
type __LambdaContext = { http: __LambdaHttp; domainName?: string };
type __LambdaEvent = {
  rawPath: string;
  rawQueryString?: string;
  headers?: Map<string, string>;
  cookies?: string[];
  body?: string;
  isBase64Encoded?: boolean;
  requestContext: __LambdaContext;
};
// Read through the runtime, since std's own source has no 'process' to name.
function __lambdaApi(): string | null {
  const value = unsafe { fsh_rt_getenv(cString("AWS_LAMBDA_RUNTIME_API")) };
  if (unsafe { value.isNull() }) return null;
  return unsafe { fromCString(value) };
}
function __platformServes(): boolean {
  return __lambdaApi() !== null;
}
function __lambdaRequest(event: string): Request throws JsonError | TypeError {
  const e = JSON.parse<__LambdaEvent>(event);
  const query = e.rawQueryString ?? "";
  const host = e.requestContext.domainName ?? "localhost";
  let headers = new Headers();
  const given: Ref<Map<string, string> | null> = e.headers;
  if (given !== null)
    for (const [name, value] of given)
      headers.append(name.clone(), value.clone());
  const cookies: Ref<string[] | null> = e.cookies;
  if (cookies !== null && cookies.length > 0)
    headers.set("cookie", cookies.join("; "));
  const text = e.body ?? "";
  const body: u8[] =
    e.isBase64Encoded === true
      ? u8.fromBase64(text)
      : new TextEncoder().encode(text);
  return new Request(
    "https://" + host + e.rawPath + (query.length > 0 ? "?" + query : ""),
    { method: e.requestContext.http.method, headers, body },
  );
}
// The response in payload format 2.0, its body always base64 so bytes pass as they are.
// ponytail: a header named twice keeps its last value, as a JSON object can hold one.
async function __lambdaReply(res: Response): Promise<string> {
  const bytes = await res.bytes();
  let headers = "";
  let cookies = "";
  for (let i: usize = 0; i < res.headers.names.length; i++) {
    const name = res.headers.names[i]!;
    const value = res.headers.__values[i]!;
    if (name === "set-cookie")
      cookies += (cookies.length > 0 ? "," : "") + JSON.stringify(value);
    else
      headers +=
        (headers.length > 0 ? "," : "") +
        JSON.stringify(name) +
        ":" +
        JSON.stringify(value);
  }
  return (
    '{"statusCode":' +
    String(res.status) +
    ',"headers":{' +
    headers +
    '},"cookies":[' +
    cookies +
    '],"body":' +
    JSON.stringify(bytes.toBase64()) +
    ',"isBase64Encoded":true}'
  );
}
// An event the handler can't be given is the invocation's error; a runtime API that stops
// answering is the sandbox going away, so serve returns.
async function __platformServe(
  _options: Ref<ServeOptions>,
  handler: ServeHandler,
): Promise<void> {
  const base =
    "http://" + (__lambdaApi() ?? "") + "/2018-06-01/runtime/invocation/";
  while (true) {
    try {
      const next = await fetch(base + "next");
      const id = next.headers.get("lambda-runtime-aws-request-id") ?? "";
      const event = await next.text();
      let reply = "";
      let failure = "";
      try {
        const req = __lambdaRequest(event);
        const res = await handler(req);
        reply = await __lambdaReply(res);
      } catch (e) {
        failure = e.message;
      }
      if (failure.length > 0)
        await fetch(base + id + "/error", {
          method: "POST",
          body:
            '{"errorMessage":' +
            JSON.stringify(failure) +
            ',"errorType":"InvalidEvent"}',
        });
      else
        await fetch(base + id + "/response", { method: "POST", body: reply });
    } catch (e) {
      console.error(
        "serve: Lambda's runtime API stopped answering: " + e.message,
      );
      return;
    }
  }
}
