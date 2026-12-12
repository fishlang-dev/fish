// error: has no export named 'ad'
async function main() {
  const { ad } = await import("./other");
  console.log(ad(1, 2));
}
