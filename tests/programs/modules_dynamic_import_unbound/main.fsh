// error: a dynamic import is awaited and bound by a declaration
async function main() {
  (await import("./other")).f();
}
