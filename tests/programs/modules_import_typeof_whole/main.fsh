// error: a module isn't a value in Fish, so 'typeof' reads one of its exports
function main() {
  const m: typeof import("./other") = 1;
}
