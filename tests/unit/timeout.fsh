// std:timeout behind serve: a request over TCP past its deadline gets 503.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { timeout } from "std:timeout";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.use(timeout(100));
  app.get("/fast", async (_req) => new Response("ok"));
  app.get("/slow", async (_req) => {
    await sleep(10000);
    return new Response("late");
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  for (const path of ["/fast", "/slow"]) {
    const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + path);
    const status = res.status;
    console.log(status, await res.text());
  }
}
`;

test(
  "std:timeout answers 503 once a request runs past its deadline",
  () => {
    const dir = scratch("fish-timeout-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(text(ran.stdout), "200 ok\n503 Service Unavailable\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
