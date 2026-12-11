// error: has no export named 'Missing'
function main() {
  const p: import("./other").Missing = 1;
}
