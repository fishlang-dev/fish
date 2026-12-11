// std:etag behind serve: a repeated GET over TCP sending the ETag back gets an empty 304.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { etag } from "std:etag";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.use(etag());
  app.get("/", async (_req) => new Response("hello world"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load()) + "/";
  const first = await fetch(url);
  const tag = first.headers.get("etag") ?? "";
  const status = first.status;
  const body = await first.text();
  console.log(status, tag, body);
  let headers = new Headers();
  headers.set("if-none-match", tag);
  const again = await fetch(url, { headers });
  const code = again.status;
  const rest = await again.text();
  console.log(code, JSON.stringify(rest));
}
`;

test(
  "std:etag answers 304 to a request naming the body's tag",
  () => {
    const dir = scratch("fish-etag-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(
      text(ran.stdout),
      '200 W/"b-Kq5sNclPz7QV2+lfQIuc6R7oRu0" hello world\n304 ""\n',
      "stdout",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
