// What a dependency's macro writes into the program's file is the dependency's use.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { traced } from "files";

@traced
function work(): i64 {
  return 1;
}

function main(): void {
  console.log(extra());
}
