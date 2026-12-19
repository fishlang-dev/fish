// expect: 2 3 40 5
// TypeScript files imported where no Fish file has the name, so a project ports in place: by
// their `.ts` name, with the extension left out, written as `.js`, or through a directory's
// index.ts. A `.fsh` file of the same name is preferred.
import { two } from "./two.ts";
import { three } from "./three";
import { four } from "./four.js";
import { five } from "./five";
function main() {
  console.log(two(), three(), four(), five());
}
