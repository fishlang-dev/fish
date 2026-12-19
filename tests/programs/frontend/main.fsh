// `[frontend] entry` in fish.toml names the browser code `router.frontend` serves: bundled while
// compiling, under the browser's conditions, as native ES modules whose imports are rewritten to
// the modules' URLs, a CommonJS package through the registry, and served from memory with the
// other files of the entry's directory. Source and hidden files aren't served, and a path no
// file answers is given index.html, for a single-page app's routes.
// expect: /main.js 200 text/javascript; charset=utf-8
// expect: import "./_fish/globals.js";
// expect: import { greet } from "./_fish/1.js";
// expect: import kit from "./_fish/2.js";
// expect: /_fish/1.js exports greet true
// expect: /_fish/2.js import { load } from "./cjs.js";
// expect: /_fish/cjs.js browser true node false
// expect: /_fish/globals.js globalThis.process ??= { env: { NODE_ENV: "production" } };
// expect: / 200 text/html; charset=utf-8 <script type="module" src="/main.js"></script>
// expect: /style.css 200 text/css; charset=utf-8 body { margin: 0; }
// expect: /img/logo.png 200 image/png 4 bytes
// expect: /greet.ts 200 text/html; charset=utf-8 <script type="module" src="/main.js"></script>
// expect: /some/route 200 text/html; charset=utf-8 <script type="module" src="/main.js"></script>
// expect: /.env 200 text/html; charset=utf-8 <script type="module" src="/main.js"></script>
async function body(app: Ref<Router>, path: string): Promise<string> {
  let req = new Request("http://h/");
  req.path = path;
  const res = await app.handle(req);
  const bytes = await res.bytes();
  return new TextDecoder().decode(bytes);
}

async function main() {
  let app = new Router();
  app.frontend("/");
  let req = new Request("http://h/");
  req.path = "/main.js";
  const entry = await app.handle(req);
  console.log("/main.js", entry.status, entry.headers.get("content-type") ?? "-");
  const entryBytes = await entry.bytes();
  const lines = new TextDecoder().decode(entryBytes).split("\n");
  for (let i: usize = 0; i < 3; i++) console.log(lines[i]);
  console.log("/_fish/1.js exports greet", (await body(app, "/_fish/1.js")).includes("export function greet"));
  console.log("/_fish/2.js", (await body(app, "/_fish/2.js")).split("\n")[0]);
  const registry = await body(app, "/_fish/cjs.js");
  console.log("/_fish/cjs.js browser", registry.includes("browser.js"), "node", registry.includes("node.js"));
  console.log("/_fish/globals.js", (await body(app, "/_fish/globals.js")).trim());
  for (const path of ["/", "/style.css", "/img/logo.png", "/greet.ts", "/some/route", "/.env"]) {
    let r = new Request("http://h/");
    r.path = path;
    const res = await app.handle(r);
    if (res.status === 404) {
      console.log(path, res.status);
      continue;
    }
    const type = res.headers.get("content-type") ?? "-";
    const bytes = await res.bytes();
    console.log(path, res.status, type, type.includes("charset") ? new TextDecoder().decode(bytes).trim() : String(bytes.length) + " bytes");
  }
}
