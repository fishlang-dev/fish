// std:session behind serve: the session cookie a response sets brings the session back over TCP.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { session } from "std:session";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.use(session({ secret: "s" }));
  app.get("/", async (req) => {
    const n = (parseInt(req.session.get("n") ?? "0") ?? 0) + 1;
    req.session.set("n", String(n));
    return new Response(String(n));
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  let cookie = "";
  for (let i = 0; i < 3; i++) {
    let headers = new Headers();
    if (cookie !== "") headers.set("cookie", cookie);
    const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/", { headers: headers });
    const set = res.headers.getSetCookie();
    if (set.length > 0) cookie = set[0].split(";")[0];
    console.log(await res.text(), set.length);
  }
}
`;

test(
  "std:session keeps a session across requests over TCP by its signed cookie",
  () => {
    const dir = scratch("fish-session-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(text(ran.stdout), "1 1\n2 1\n3 1\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
