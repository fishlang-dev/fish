// A debug build checks that a package's export is the function its declaration says before
// calling it, naming the declaration file that lied rather than failing inside the JS engine.
// expect: hi fish
// panic: 'farewell' from 'stale' is undefined, where its declaration at node_modules/stale/index.d.ts:2:1 says it is a function
import { greet, farewell } from "stale";

function main() {
  console.log(greet("fish"));
  console.log(farewell("fish"));
}
