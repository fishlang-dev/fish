// The entry fish.toml names under [frontend] is read while compiling, so one that isn't there is refused.
// error: the frontend entry 'web/nope.ts' that fish.toml names under [frontend] can't be read
function main() {
  let app = new Router();
  app.frontend("/");
}
