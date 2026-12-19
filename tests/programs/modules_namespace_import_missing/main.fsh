// error: has no export named 'ad'
import * as m from "./other";
function main() {
  console.log(m.ad(1, 2));
}
