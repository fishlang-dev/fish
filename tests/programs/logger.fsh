// case: logger_elapsed
// expect: 0ms 999ms 1s 1s 2s 59s 1,000s 999,499s 1,234,568s
// A duration is milliseconds under a second, then rounded seconds with commas between thousands.
import { elapsed } from "std:logger";
function main() {
  console.log(elapsed(0), elapsed(999), elapsed(1000), elapsed(1499), elapsed(1500), elapsed(59_000), elapsed(999_900), elapsed(999_499_000), elapsed(1_234_567_890));
}
// case: logger_lines
// expect: <-- GET /hello
// expect: --> GET /hello 200 T
// expect: <-- GET /fail
// expect: --> GET /fail 500 T
// expect: <-- POST /nowhere
// expect: --> POST /nowhere 404 T
// Each request gives a line as it comes in and one with its status and duration as it goes out,
// the router's own 404 included, through the print function given; the path has no query.
import { logger } from "std:logger";
async function main(): Promise<void> {
  const lines = shared({ all: new Lock<string[]>([]) });
  const kept = lines.clone();
  let app = new Router();
  app.use(logger((line) => { kept.all.update((xs) => { xs.push(line.replace(/\d+m?s$/, "T")); }); }));
  app.get("/hello", async (_req) => new Response("hi"));
  app.get("/fail", async (_req) => new Response("no", { status: 500 }));
  await app.handle(new Request("http://h/hello?x=1"));
  await app.handle(new Request("http://h/fail"));
  await app.handle(new Request("http://h/nowhere", { method: "POST" }));
  lines.all.update((xs) => { for (const line of xs) console.log(line); });
}
