// error: queue.fsh:1:10: error[E0903]: '__retryDelay' is internal to std:jobs
import { delay } from "./queue.fsh";
function main() { console.log(delay(1000, 1)); }
