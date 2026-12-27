// A dependency's macro that declares a global's name changes what every use in the file means, so it is
// charged for the file.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { traced } from "files";

@traced
function work(): void {
  console.log("work");
}

function save(): string {
  return unsafe { decodeURI("own") };
}

function main(): void {
  work();
  console.log(save());
}
