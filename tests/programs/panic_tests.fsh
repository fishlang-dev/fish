// case: panic_tests_written
// expect: 500
// expect: post-div-0-f914cc8f.fsh
// expect: import { testClient } from "std:testclient";
// expect: import { app } from "../../panic_tests_written.fsh";
// expect: test("POST /div/0 panics", async () => {
// expect:   headers.append("authorization", "[scrubbed]");
// expect:   const req = new Request("http://localhost/div/0?token=[scrubbed]", { method: "POST", headers, body: "{}" });
// expect:   const client = testClient(app());
// expect:   const panic = await client.panicOf(req);
// expect:   const expected = "attempt to divide by zero";
// stderr: serve: wrote tests/panics/post-div-0-f914cc8f.fsh to replay the request whose handler panicked
// A dev build's serve writes a test for a request whose handler panicked, beside the entry with no
// fish.toml above it: the request scrubbed, replayed through the entry's app(), expecting the panic.
import { readdir, readFile, rm } from "node:fs/promises";
export function app(): Router {
  let r = new Router();
  r.post("/div/:n", async (req) => {
    const n = parseInt(req.params.n) ?? 1;
    return new Response(String(10 / n));
  });
  return r;
}
async function main(): Promise<void> throws AbortError | IoError {
  const dir = import.meta.dir + "/tests/panics";
  await rm(dir, { recursive: true, force: true });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app().handler()));
  while (found.port.load() === 0) await sleep(1);
  let headers = new Headers();
  headers.set("authorization", "Bearer abc");
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/div/0?token=abc", { method: "POST", headers, body: "{}" });
  console.log(res.status);
  for (const name of await readdir(dir)) {
    console.log(name);
    const text = await readFile(dir + "/" + name, "utf8");
    for (const line of text.split("\n")) {
      const shown = line.startsWith("import") || line.startsWith("test(") || line.startsWith("  const") || line.includes("authorization");
      if (shown) console.log(line);
    }
  }
}
// case: panic_tests_release
// mode: release
// expect: 500
// expect: none
// A release build writes no test for a panicking handler. The cases share a directory, so each
// looks only for its own route's test.
import { readdir } from "node:fs/promises";
export function app(): Router {
  let r = new Router();
  r.get("/boom", async (_req) => {
    assert(false, "boom");
    return new Response("unreached");
  });
  return r;
}
async function main(): Promise<void> throws AbortError | IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app().handler()));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/boom");
  console.log(res.status);
  try {
    const names = (await readdir(import.meta.dir + "/tests/panics")).filter((n) => n.startsWith("get-boom-"));
    console.log(names.length === 0 ? "none" : names.join(","));
  } catch (_e) {
    console.log("none");
  }
}
// case: panic_tests_no_app
// expect: 500
// expect: none
// An entry that exports no app() has nothing a test could replay the request through, so none is
// written.
import { readdir } from "node:fs/promises";
async function main(): Promise<void> throws AbortError | IoError {
  let r = new Router();
  r.get("/boom", async (_req) => {
    assert(false, "boom");
    return new Response("unreached");
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, r.handler()));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/boom");
  console.log(res.status);
  try {
    const names = (await readdir(import.meta.dir + "/tests/panics")).filter((n) => n.startsWith("get-boom-"));
    console.log(names.length === 0 ? "none" : names.join(","));
  } catch (_e) {
    console.log("none");
  }
}
