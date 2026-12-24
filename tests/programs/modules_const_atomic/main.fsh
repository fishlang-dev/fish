// expect: 7
// A constant's field changed from two files is the same one.
import { hit, hits } from "./hits";

function main() {
  hits.a.add(2);
  hit();
  console.log(hits.a.load());
}
