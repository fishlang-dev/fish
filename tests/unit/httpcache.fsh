// std:httpcache behind serve: a repeated GET over TCP is answered from the cache, with an Age.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { cache } from "std:httpcache";
async function main(): Promise<void> throws IoError | AbortError {
  const hits = shared({ n: new Atomic(0) });
  let app = new Router();
  app.use(cache({ ttl: 60000 }));
  const h = hits.clone();
  app.get("/", async (_req) => new Response("hit " + h.n.add(1).toString()));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load()) + "/";
  for (let i = 0; i < 2; i++) {
    const res = await fetch(url);
    const age = res.headers.get("age");
    const body = await res.text();
    console.log(age, body);
  }
  console.log(hits.n.load());
}
`;

test(
  "std:httpcache answers a repeated GET from the cache",
  () => {
    const dir = scratch("fish-httpcache-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(text(ran.stdout), "null hit 0\n0 hit 0\n1\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
