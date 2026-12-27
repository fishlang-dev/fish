// expect: log first log
// expect: close log
// expect: close first
// Parts holding a disposer are imported by name or through a namespace, each closed once.
import * as held from "./held.fsh";
import { first as f, log } from "./held.fsh";
function main() {
  console.log(log.name, f.name, held.log.name);
}
