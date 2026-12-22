// expect: 6 7 true
// expect: ok 3
// A dependency stating nothing builds: a class of its own named as a type, pure members of a mixed
// module, a shorthand, and a macro given code of the program's.
import { count, logged, size, type Disk } from "files";

@logged
function risky(): i64 {
  return unsafe { 3 };
}

function show(d: Disk | null): string {
  return d === null ? "ok" : "disk";
}

function main(): void {
  console.log(count({ a: 6 }), size(null), twice() === 2);
  console.log(show(null), risky());
}
