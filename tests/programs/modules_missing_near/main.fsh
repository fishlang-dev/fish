// error: can't find the file './helpr' imports from; looked for 'helpr.fsh' and 'helpr/index.fsh'; did you mean './helper'?
import { help } from "./helpr";
function main() {
  console.log(help());
}
