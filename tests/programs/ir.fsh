// What the compiler emits, checked in its LLVM IR: `// mode: llvm` builds with --emit-llvm and runs
// nothing, `// ir:` text must appear in the IR and `// ir-not:` text must not.

// case: ir_symbols
// mode: llvm
// ir: define internal i64 @"fsh.add"(i64 %"a.arg", i64 %"b.arg")
// ir: define internal void @"fsh.main"()
// ir: call i64 @"fsh.add"(i64 1, i64 2)
function add(a: i64, b: i64): i64 { return a + b; }
function main() { console.log(add(1, 2)); }

// case: ir_overflow_checked
// A dev build checks `+` for overflow and panics at its location.
// mode: llvm
// ir: @llvm.sadd.with.overflow.i64
// ir: panicked at ir_overflow_checked.fsh:5:44:\0Aattempt to add with overflow
function add(a: i64, b: i64): i64 { return a + b; }
function main() { console.log(add(1, 2)); }

// case: ir_overflow_wraps
// A release build wraps instead, so neither the check nor its panic is emitted.
// mode: llvm
// mode: release
// ir-not: @llvm.sadd.with.overflow.i64
// ir-not: ir_overflow_wraps.fsh:7:44:\0Aattempt to add with overflow
// ir: ir_overflow_wraps.fsh:8:44:\0Aattempt to divide by zero
function add(a: i64, b: i64): i64 { return a + b; }
function div(a: i64, b: i64): i64 { return a / b; }
function main() { console.log(add(1, 2), div(6, 3)); }

// case: ir_error
// A program that doesn't compile states its error as any other does.
// mode: llvm
// error: cannot find name 'missing'
function main() { console.log(missing); }
