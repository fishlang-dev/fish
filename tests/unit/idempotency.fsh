// std:idempotency behind serve: a retried POST over TCP gets the stored response.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { idempotency } from "std:idempotency";
async function main(): Promise<void> throws IoError | AbortError {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let app = new Router();
  app.use(idempotency());
  app.post("/", async (_req) => new Response("charge " + String(seen.n.add(1) + 1), { status: 201 }));
  const found = shared({ port: new Atomic(0) });
  const kept = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { kept.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  for (let i = 0; i < 2; i++) {
    let headers = new Headers();
    headers.set("idempotency-key", "retry-me");
    const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/", { method: "POST", headers, body: "{}" });
    const replayed = res.headers.get("idempotent-replayed") ?? "-";
    const body = await res.text();
    console.log(res.status, replayed, body);
  }
}
`;

test(
  "std:idempotency replays a retried POST's stored response over TCP",
  () => {
    const dir = scratch("fish-idempotency-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(text(ran.stdout), "201 - charge 1\n201 true charge 1\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
