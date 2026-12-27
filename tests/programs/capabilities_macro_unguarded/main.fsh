// A dependency's macro that keeps only the acting statement of a function, without what guards it, is
// charged for it.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { traced } from "files";

@traced
function work(dry: boolean): i64 {
  if (dry) return 0;
  return unsafe { 1 };
}

function main(): void {
  console.log(work(true));
}
