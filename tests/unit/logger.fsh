// std:logger behind serve: with no print function the lines go to stdout, uncolored off a terminal.
import { spawnSync } from "node:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { logger } from "std:logger";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.use(logger());
  app.get("/items/:id", async (_req) => new Response("item"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/items/7?full=1");
  const body = await res.text();
  console.log(body);
}
`;

test(
  "std:logger prints each request served to stdout",
  () => {
    const dir = scratch("fish-logger-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(
      text(ran.stdout).replace(/\d+ms\n/, "Tms\n"),
      "<-- GET /items/7\n--> GET /items/7 200 Tms\nitem\n",
      "stdout",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
