// expect: 3 hi 2 1
// warning: warning[W0013]: unused import 'mul'; remove it
// warning: warning[W0013]: unused import 'greet'; remove it
// An unused import of another file warns, a named or a default one; one exported again, one used
// only as a decorator's macro and one used only in a type don't.
import { add, mul, Point } from "./lib.fsh";
import greet from "./greeting.fsh";
import { withTwin } from "./macros.fsh";
import { hello } from "./again.fsh";
@withTwin function one(): i64 { return 1; }
function x(p: Point): i64 { return p.x; }
function main() {
  console.log(add(1, 2), hello(), twin(), x({ x: 1 }));
}
