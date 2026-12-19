// A directory embedded with `{ embed: true }` is read while compiling, from the files fish.toml
// lists under [comptime] reads, and served from memory as Router.static serves one on disk: a
// type from the extension, a directory's index.html, a weak ETag of the contents answered with a
// 304, the options' Cache-Control and fallback, and a 404 for a hidden file or anything else.
// expect: /assets/app.js 200 text/javascript; charset=utf-8 run()
// expect: /assets/docs 200 text/html; charset=utf-8 <p>docs</p>
// expect: /assets/docs/ 200 text/html; charset=utf-8 <p>docs</p>
// expect: /assets 200 text/html; charset=utf-8 home
// expect: /assets/ 200 text/html; charset=utf-8 home
// expect: /assets/logo.png 200 image/png 4 bytes
// expect: /assets/.env 404
// expect: /assets/.private/key.txt 404
// expect: /assets/missing.txt 404
// expect: /assets/app.js/ 404
// expect: /assets/../fish.toml 404
// expect: /spa/some/route 200 text/html; charset=utf-8 home
// expect: weak etag true cache-control max-age=3600
// expect: if-none-match 304 0 bytes
// expect: other etag 200
function request(path: string, tag: string): Request {
  let req = new Request("http://h/");
  req.path = path;
  if (tag !== "") req.headers.set("if-none-match", tag);
  return req;
}

async function main() {
  let app = new Router();
  app.static("/assets", "public", { embed: true, cacheControl: "max-age=3600" });
  app.static("/spa", "public/", { embed: true, fallback: "index.html" });
  for (const path of ["/assets/app.js", "/assets/docs", "/assets/docs/", "/assets", "/assets/", "/assets/logo.png", "/assets/.env", "/assets/.private/key.txt", "/assets/missing.txt", "/assets/app.js/", "/assets/../fish.toml", "/spa/some/route"]) {
    const res = await app.handle(request(path, ""));
    if (res.status === 404) {
      console.log(path, res.status);
      continue;
    }
    const type = res.headers.get("content-type") ?? "-";
    const body = await res.bytes();
    console.log(path, res.status, type, type.includes("charset") ? new TextDecoder().decode(body) : String(body.length) + " bytes");
  }
  const first = await app.handle(request("/assets/app.js", ""));
  const tag = first.headers.get("etag") ?? "";
  console.log("weak etag", tag.startsWith("W/\"") && tag.endsWith("\""), "cache-control", first.headers.get("cache-control") ?? "-");
  const again = await app.handle(request("/assets/app.js", tag));
  const unsent = await again.bytes();
  console.log("if-none-match", again.status, unsent.length, "bytes");
  const other = await app.handle(request("/assets/app.js", "W/\"0\""));
  console.log("other etag", other.status);
}
