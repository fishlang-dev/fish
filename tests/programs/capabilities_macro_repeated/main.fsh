// A dependency's macro that decides how often a function's acting body runs is charged for it.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { traced } from "files";

@traced
function work(): void {
  console.log(unsafe { 1 });
}

function main(): void {
  work();
}
