// error: a module isn't a type; name one of its exports, as in 'import("./other").Name'
function main() {
  const p: import("./other") = 1;
}
