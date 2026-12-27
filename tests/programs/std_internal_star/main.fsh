// error: main.fsh:2:10: error[E0903]: '__retryDelay' is internal to std:jobs
import { __retryDelay } from "./all.fsh";
function main() { console.log(__retryDelay(1000, 1)); }
