// Each file's start-up code runs after that of the files it imports, a cycle cut where it
// closes, as ES modules evaluate.
// expect: b
// expect: a
// expect: entry
// expect: 3
import { viaA } from "./a.fsh";
import { viaB } from "./b.fsh";
console.log("entry");
function main() {
  console.log(viaA() + viaB());
}
