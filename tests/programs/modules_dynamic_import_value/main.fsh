// error: namespace 'm' isn't a value
async function main() {
  const m = await import("./other");
  const x = m;
}
