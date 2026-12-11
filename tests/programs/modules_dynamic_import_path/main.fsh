// error: a dynamic import's path must be a string literal
async function main() {
  const name = "./other";
  const m = await import(name);
}
