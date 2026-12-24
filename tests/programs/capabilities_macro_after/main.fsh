// A dependency's macro that throws once a function has acted has the program's own loop run it again, so
// it is charged for it, and the error says which function it decides about.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
// error: the macro 'failing' decides whether or how often 'work' runs
import { failing } from "files";

@failing
function work(): void throws Error {
  console.log(unsafe { 1 });
}

function main(): void {
  for (let i = 0; i < 3; i++) {
    try {
      work();
      return;
    } catch (e) {
      console.log(e.message);
    }
  }
}
