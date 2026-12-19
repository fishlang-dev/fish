// std:ratelimit behind serve: requests over TCP are keyed by the peer's address.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { rateLimit } from "std:ratelimit";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.use(rateLimit({ limit: 2, windowMs: 60000 }));
  app.get("/", async (req) => new Response(req.remoteAddr));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  for (let i = 0; i < 3; i++) {
    const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/");
    const wait = res.headers.get("retry-after") ?? "-";
    console.log(res.status, wait, await res.text());
  }
}
`;

test(
  "std:ratelimit answers 429 with Retry-After once a client address spends its limit",
  () => {
    const dir = scratch("fish-ratelimit-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(
      text(ran.stdout),
      "200 - 127.0.0.1\n200 - 127.0.0.1\n429 30 Too Many Requests\n",
      "stdout",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
