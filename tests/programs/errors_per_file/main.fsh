// Errors in several files end with a line counting them per file, in the order they are shown.
// errors: 3
// error: main.fsh:9:
// error: main.fsh:10:
// error: helper.fsh:2:
// error: could not compile due to 3 previous errors: 2 in main.fsh, 1 in 
// error: helper.fsh
import { twice } from "./helper";
function a(): string { return 1; }
function b(): boolean { return 2; }
function main() { console.log(twice(2)); console.log(a()); console.log(b()); }
