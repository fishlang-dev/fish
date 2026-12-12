// A directory embedded with `{ embed: true }` is read while compiling, so it is named with a
// string written in place, the option is written as true or false, and the package lists its
// files under [comptime] reads. Embedding with `embed: false` serves the directory from disk.
// case: static_embed_no_reads
// error: 'public' is embedded from the files fish.toml lists under [comptime] reads, and this package lists none
function main() {
  let app = new Router();
  app.static("/", "public", { embed: true });
}
// case: static_embed_root_in_place
// error: a directory embedded with '{ embed: true }' is read while compiling, so name it with a string written in place
function main() {
  const dir = "public";
  let app = new Router();
  app.static("/", dir, { embed: true });
}
// case: static_embed_flag_in_place
// error: 'embed' is written in place as true or false
function main() {
  const on = true;
  let app = new Router();
  app.static("/", "public", { embed: on });
}
// case: static_embed_false
// expect: 404
async function main() {
  let app = new Router();
  app.static("/", "/nowhere-at-all", { embed: false, cacheControl: "no-store" });
  let req = new Request("http://h/");
  req.path = "/a.txt";
  const res = await app.handle(req);
  console.log(res.status);
}
