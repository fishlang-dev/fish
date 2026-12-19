// expect: 4
// expect: TWO
// A .ts file with no edition directive is TypeScript not yet migrated: it isn't compiled, and
// runs in the JS engine, typed from its source.
import { two, loud } from "./two.ts";
function main() {
  console.log(two() * 2);
  console.log(loud("two"));
}
