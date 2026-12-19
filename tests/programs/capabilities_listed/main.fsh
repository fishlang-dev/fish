// A dependency stating what it uses in its capabilities list, and granted it, builds.
// expect: 1
import { one } from "files";

function main(): void {
  console.log(one());
}
