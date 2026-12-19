// error: 'lib.fsh' has no export named 'greting'; did you mean 'greeting'?
import { greting } from "./lib.fsh";
function main() {
  console.log(greting());
}
