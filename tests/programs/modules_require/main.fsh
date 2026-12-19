// expect: hello fish
// expect: 42 a/b
// TypeScript's CommonJS forms: `import x = require()` reads as a default import, of a file's
// `export =` value or of a std module bound whole, and `export =` as a default export.
import greet = require("./greet");
import answer = require("./answer");
import path = require("node:path");
function main() {
  console.log(greet("fish"));
  console.log(answer, path.join("a", "b"));
}
