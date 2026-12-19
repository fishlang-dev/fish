// case: security_defaults
// expect: GET 200 [hello]
// expect: strict-transport-security: max-age=31536000; includeSubDomains
// expect: x-content-type-options: nosniff
// expect: referrer-policy: no-referrer
// expect: x-frame-options: SAMEORIGIN
// expect: content-security-policy: -
// expect: GET 404
// expect: x-frame-options: SAMEORIGIN
// expect: GET 200 [framed]
// expect: x-frame-options: DENY
// With no options every response gets helmet's defaults and no CSP, the router's 404 included; a
// header the route set itself is kept.
import { securityHeaders } from "std:security";
async function show(app: Ref<Router>, path: string, names: string[]): Promise<void> {
  const res = await app.handle(new Request("http://h" + path));
  const body = await res.text();
  if (res.status === 200) console.log("GET", res.status, "[" + body + "]");
  else console.log("GET", res.status);
  for (const name of names) console.log(name + ":", res.headers.get(name) ?? "-");
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(securityHeaders());
  app.get("/hello", async (_req) => new Response("hello"));
  app.get("/framed", async (_req) => {
    let res = new Response("framed");
    res.headers.set("x-frame-options", "DENY");
    return res;
  });
  await show(app, "/hello", ["strict-transport-security", "x-content-type-options", "referrer-policy", "x-frame-options", "content-security-policy"]);
  await show(app, "/nowhere", ["x-frame-options"]);
  await show(app, "/framed", ["x-frame-options"]);
}
// case: security_options
// expect: strict-transport-security=max-age=600; preload
// expect: referrer-policy=strict-origin-when-cross-origin
// expect: content-security-policy=default-src 'none'
// expect: -
// expect: x-content-type-options=nosniff
// expect: content-security-policy=default-src 'self';base-uri 'self';font-src 'self' https: data:;form-action 'self';frame-ancestors 'self';img-src 'self' data:;object-src 'none';script-src 'self';script-src-attr 'none';style-src 'self' https: 'unsafe-inline';upgrade-insecure-requests
// Each option changes or drops its header, "" drops a string one, and the CSP is sent only when
// given, DEFAULT_CSP being helmet's.
import { securityHeaderList, DEFAULT_CSP, SecurityHeader } from "std:security";
function print(list: Ref<SecurityHeader[]>): void {
  if (list.length === 0) console.log("-");
  for (const h of list) console.log(h.name + "=" + h.value);
}

function main() {
  print(securityHeaderList({ maxAge: 600, includeSubDomains: false, preload: true, noSniff: false, referrerPolicy: "strict-origin-when-cross-origin", frameOptions: "", contentSecurityPolicy: "default-src 'none'" }));
  print(securityHeaderList({ hsts: false, noSniff: false, referrerPolicy: "", frameOptions: "" }));
  print(securityHeaderList({ hsts: false, referrerPolicy: "", frameOptions: "", contentSecurityPolicy: DEFAULT_CSP }));
}
