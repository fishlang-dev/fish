// error: this file is in the TS-compat edition
// A .ts file with no edition directive is TypeScript not yet migrated, and isn't compiled.
import { two } from "./two.ts";
function main() {
  console.log(two());
}
