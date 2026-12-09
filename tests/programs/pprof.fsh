// case: pprof_off_by_default
// expect: 404 404
// With FISH_PPROF_TOKEN unset the endpoints answer as though nothing were there.
import { cpuProfile, heapProfile } from "std:pprof";
import { testClient } from "std:testclient";
async function main(): Promise<void> {
  let app = new Router();
  app.get("/debug/pprof/heap", heapProfile);
  app.get("/debug/pprof/profile", cpuProfile);
  const client = testClient(app);
  const heap = await client.get("/debug/pprof/heap");
  const cpu = await client.get("/debug/pprof/profile?seconds=1");
  console.log(heap.status, cpu.status);
}
// case: pprof_token_and_build
// env: FISH_PPROF_TOKEN=s3cret
// expect: no token: 401 Bearer
// expect: wrong token: 401 Bearer
// expect: heap: 501 heap profiles come from a build made with 'fishc build --heap-profile'
// expect: cpu: 501 CPU profiles come from a build made with 'fishc build --profile'
// expect: bad seconds: 400 seconds is a whole number from 1 to 3600
// Only a request bearing the token is answered; a build without the profilers says how to get one.
import { cpuProfile, heapProfile } from "std:pprof";
import { testClient, type TestClient } from "std:testclient";
function bearing(path: string, token: string): Request {
  let req = new Request("http://localhost" + path);
  if (token !== "") req.headers.set("authorization", "Bearer " + token);
  return req;
}
async function show(client: Ref<TestClient>, what: string, req: Request): Promise<void> {
  const res = await client.fetch(req);
  const status = res.status;
  const challenge = res.headers.get("www-authenticate");
  const body = await res.text();
  console.log(what + ":", status, status === 401 ? challenge ?? "" : body.trimEnd());
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/debug/pprof/heap", heapProfile);
  app.get("/debug/pprof/profile", cpuProfile);
  const client = testClient(app);
  await show(client, "no token", bearing("/debug/pprof/heap", ""));
  await show(client, "wrong token", bearing("/debug/pprof/heap", "s3cre"));
  await show(client, "heap", bearing("/debug/pprof/heap", "s3cret"));
  await show(client, "cpu", bearing("/debug/pprof/profile?seconds=1", "s3cret"));
  await show(client, "bad seconds", bearing("/debug/pprof/profile?seconds=x", "s3cret"));
}
