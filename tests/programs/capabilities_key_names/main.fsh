// expect: a true
// expect: 1
// expect: 2
// expect: made
// Keys that name nothing of std's use nothing: a const's property, a well-known symbol and a static
// method of the package's own.
import { listed, make, shown } from "files";

function main(): void {
  console.log(shown());
  listed();
  console.log(make());
}
