// `debugger` traps for a debugger in a debug build and is left out of a release build.
// case: debugger_traps_in_debug
// mode: llvm
// ir: call void @llvm.debugtrap()
// ir: declare void @llvm.debugtrap()
function main() {
  console.log("before");
  debugger;
  console.log("after");
}
// case: debugger_dropped_in_release_ir
// mode: llvm
// mode: release
// ir-not: @llvm.debugtrap
function main() {
  debugger;
  console.log("after");
}
// case: debugger_release_runs_past
// mode: release
// expect: before
// expect: inside
// expect: after
function step(n: i64): i64 {
  debugger;
  return n + 1;
}
function main() {
  console.log("before");
  if (step(1) === 2) {
    debugger;
    console.log("inside");
  }
  console.log("after");
}
