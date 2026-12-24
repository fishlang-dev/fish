// expect: 2
// expect: n is negative
// expect: 0
// expect: 6
// expect: wrapped: n is zero
// expect: 11
// A dependency stating nothing may check what a function of the program's is given, return before it
// runs, and answer for what it throws.
import { checked, skipped, wrapped } from "files";

@checked
function risky(n: i64): i64 {
  return unsafe { n + 1 };
}

@skipped
function sometimes(n: i64): i64 {
  return unsafe { n + 1 };
}

@wrapped
function thrown(n: i64): i64 throws Error {
  if (n === 0) throw new Error("n is zero");
  return unsafe { n + 1 };
}

function main(): void {
  try {
    console.log(risky(1));
    console.log(risky(-1));
  } catch (e) {
    console.log(e.message);
  }
  console.log(sometimes(0));
  console.log(sometimes(5));
  try {
    console.log(thrown(0));
  } catch (e) {
    console.log(e.message);
  }
  try {
    console.log(thrown(10));
  } catch (e) {
    console.log(e.message);
  }
}
