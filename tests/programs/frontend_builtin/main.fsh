// A frontend runs in a browser, which has none of Node's own modules, so importing one is refused.
// error: 'main.ts' imports 'node:fs', one of Node's own modules, which a browser doesn't have
function main() {
  let app = new Router();
  app.frontend("/");
}
