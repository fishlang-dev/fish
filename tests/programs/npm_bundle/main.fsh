// An ES module package importing a CommonJS one and a JSON file, and a local .ts file with an
// enum and types, bundled while compiling with Node's resolution and run in the JS engine.
// expect: CJS 2 3
// expect: AB!
import { describe } from "mixed";
import { shout } from "./util.ts";

function main() {
  console.log(describe());
  console.log(shout("ab"));
}
