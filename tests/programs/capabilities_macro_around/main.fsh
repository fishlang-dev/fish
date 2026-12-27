// expect: in 2
// expect: out
// expect: 3
// expect: again again again
// A dependency stating nothing may write code around what a function of the program's does, so
// long as that runs as it was written, and may do as it likes with one that acts on nothing.
import { again, logged } from "files";

@logged
function risky(n: i64): i64 {
  return unsafe { n + 1 };
}

@again
function pure(n: i64): string {
  return "again";
}

function main(): void {
  console.log(risky(2));
  console.log(pure(0));
}
