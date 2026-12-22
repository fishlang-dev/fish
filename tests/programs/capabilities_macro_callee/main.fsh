// A dependency's macro calling the program's own function with what it chose is the dependency's use.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { traced } from "files";

function read(at: i64): i64 {
  return unsafe { at };
}

@traced
function work(): i64 {
  return read(1);
}

function main(): void {
  console.log(work(), extra());
}
