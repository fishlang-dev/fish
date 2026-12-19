// expect: from the file
// expect: ours x
// expect: 4
// Another file's own readText leaves the one this file imports from std:comptime.
import { readBytes, readText } from "std:comptime";
import { other } from "./other.fsh";
const TEXT = readText("data.txt");
const BYTES = readBytes("four.txt");
function main() {
  console.log(TEXT);
  console.log(other());
  console.log(BYTES.length);
}
