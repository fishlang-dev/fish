// Integer and float math beyond JavaScript's Math, imported as std:math.

// Bit operations on any integer type, as Rust's methods of the same names: the checker recognises
// each call and codegen gives it LLVM's intrinsic, so these bodies never run. The counts give a
// u32, and a rotation's amount is taken modulo the type's width.
export function countOnes<T>(x: T): u32 {
  while (true) {}
}
export function leadingZeros<T>(x: T): u32 {
  while (true) {}
}
export function trailingZeros<T>(x: T): u32 {
  while (true) {}
}
export function rotateLeft<T>(x: T, n: u32): T {
  while (true) {}
}
export function rotateRight<T>(x: T, n: u32): T {
  while (true) {}
}
export function swapBytes<T>(x: T): T {
  while (true) {}
}
