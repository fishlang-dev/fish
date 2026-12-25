// Awaiting consts of imported files are made in the order the files run.
// expect: say 1
// expect: say 2
// expect: say 3
// expect: second made
// expect: say 4
// expect: [ 2, 3 ] 2 2 6
import { second } from "./second.fsh";
import { first, high, low } from "./first.fsh";
import { say } from "./say.fsh";

const last = first + (await say(4));
function main(): void {
  console.log(second, low, high, last);
}
