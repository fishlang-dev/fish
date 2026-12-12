// case: const_init_data
// expect: 9 2 c
// expect: localhost 443 2
// expect: p 3 0
// expect: 1.5 true 7
// Values computed while compiling are read back from the binary's data.
class Point {
  x: i64;
  y: i64;
  label: string;
  constructor(x: i64, y: i64, label: string) {
    this.x = x;
    this.y = y;
    this.label = label;
  }
}
const SQUARES = [1, 4, 9, 16];
const NAMES = ["a", "b", "c"];
const GRID = [[1, 2], [3, 4, 5]];
const CONFIG = { host: "localhost", ports: [80, 443] };
const ORIGIN = new Point(3, 0, "p");
const MIXED = { ratio: 1.5, on: true, big: 7n };
const COUNTER = new Atomic(0);
function main() {
  console.log(SQUARES[2]!, GRID[0]!.length, NAMES[2]!);
  console.log(CONFIG.host, CONFIG.ports[1]!, CONFIG.ports.length);
  console.log(ORIGIN.label, ORIGIN.x, ORIGIN.y);
  COUNTER.add(7);
  console.log(MIXED.ratio, MIXED.on, COUNTER.load());
}
// case: const_init_data_ir
// mode: llvm
// ir: @"fsh.const.TABLE" = internal global { ptr, i64, i64 } { ptr @.data.
// ir: [5 x i64] [i64 2, i64 3, i64 5, i64 7, i64 11]
// ir: @"fsh.const.ORIGIN" = internal global
// ir: { i64 3, i64 4 }
// A const whose value is all data is a global the binary holds filled.
const TABLE = [2, 3, 5, 7, 11];
const ORIGIN = { x: 3, y: 4 };
function main() {
  let total = 0;
  for (const t of TABLE) total += t;
  console.log(total, ORIGIN);
}
// case: const_init_env
// env: GREETING=hello
// expect: hello
// expect: hello, world 2
// expect: fallback
// A const comptime can't compute, as one reading the environment, is made on its first read,
// or as the program starts when its initializer calls something, as PARTS's does.
const GREETING = process.env["GREETING"] ?? "none";
const LINE = GREETING + ", world";
const PARTS = LINE.split(" ");
const MISSING = process.env["FISH_CONST_INIT_UNSET"] ?? "fallback";
function main() {
  console.log(GREETING);
  console.log(LINE, PARTS.length);
  console.log(MISSING);
}
// case: const_init_args
// args: "one"
// args: "two"
// expect: 2 two
const ARGS = process.argv.slice(2);
function main() {
  console.log(ARGS.length, ARGS[1]!);
}
// case: const_init_clock
// expect: true true
// The clock is read when the program runs, never baked in while compiling.
const STARTED = Date.now();
class Build {
  static readonly at = Date.now();
}
function main() {
  console.log(STARTED > 0, Build.at >= STARTED);
}
// case: const_init_throws
// panic: ENOENT: no such file or directory, open '/fish-const-init-missing'
// A const whose initializer can throw is made as the program starts, where an error it lets out
// panics: nothing calls the start-up code to take it.
import { readFileSync } from "node:fs";
const BYTES = readFileSync("/fish-const-init-missing");
function main() {
  console.log(BYTES.length);
}
// case: const_init_comptime
// error: 'now' can't run while compiling
// A const written `comptime` asks for its value while compiling.
const STAMP = comptime Date.now();
function main() {
  console.log(STAMP);
}
// case: const_init_panic
// error: this comptime code panicked: attempt to add with overflow
// A panic fails every run, so it fails the build.
const BIG: i64 = 9223372036854775807;
const OVER = BIG + 1;
function main() {
  console.log(OVER);
}
// case: const_init_effects
// expect: one
// expect: two
// expect: three
// expect: main 1
// A const whose initializer may do more than compute runs as the program starts, in source order,
// read or not, as JavaScript runs a module's top level; a destructuring one too.
function loud(text: string): i64 {
  console.log(text);
  return 1;
}
const FIRST = loud("one");
const UNREAD = loud("two");
const { left, right } = { left: loud("three"), right: 2 };
function main() {
  console.log("main", FIRST);
}
// case: const_init_pure_lazy
// mode: llvm
// ir: @"fsh.lazy.STAMPED" = internal global
// ir: store atomic i32 2, ptr @"fsh.lazy.STAMPED.state" release
// ir-not: @"fsh.lazy.HOME"
// A const that only reads and computes stays unmade until read, so one never read is never made;
// one calling something is made as the program starts.
const HOME = process.env["HOME"] ?? "/";
const STAMPED = Date.now();
function main() {
  console.log("main");
}
