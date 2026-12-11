// std:webhook behind serve: a signed body sent over TCP verifies, and the route still reads it.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { createHmac } from "crypto";
import { webhook } from "std:webhook";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.use(webhook({ secret: "s", provider: "github" }));
  app.post("/", async (req) => {
    const body = await req.text();
    return new Response(body);
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load()) + "/";
  for (const body of ["{\\"ok\\":true}", "tampered"]) {
    let headers = new Headers();
    headers.set("x-hub-signature-256", "sha256=" + createHmac("sha256", "s").update("{\\"ok\\":true}").digest("hex"));
    const res = await fetch(url, { method: "POST", headers, body });
    const got = await res.text();
    console.log(res.status, got);
  }
}
`;

test(
  "std:webhook verifies a body sent over TCP and leaves it for the route",
  () => {
    const dir = scratch("fish-webhook-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(
      text(ran.stdout),
      '200 {"ok":true}\n401 Invalid signature\n',
      "stdout",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
