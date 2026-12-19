// SIMD vectors' load and store, which the checker turns f32x4.load(a, i) and v.store(a, i)
// into, so the array is borrowed as by any function. The rest are LLVM vector instructions.
// LLVM's optimizer turns these lane reads and writes into vector loads and stores.
function __simd_f32x4_load(a: Ref<f32[]>, i: usize): f32x4 {
  return [a[i + 0], a[i + 1], a[i + 2], a[i + 3]];
}
function __simd_f32x4_store(v: f32x4, a: Mut<f32[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
}
function __simd_f32x8_load(a: Ref<f32[]>, i: usize): f32x8 {
  return [
    a[i + 0],
    a[i + 1],
    a[i + 2],
    a[i + 3],
    a[i + 4],
    a[i + 5],
    a[i + 6],
    a[i + 7],
  ];
}
function __simd_f32x8_store(v: f32x8, a: Mut<f32[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
  a[i + 4] = v[4];
  a[i + 5] = v[5];
  a[i + 6] = v[6];
  a[i + 7] = v[7];
}
function __simd_f64x2_load(a: Ref<f64[]>, i: usize): f64x2 {
  return [a[i + 0], a[i + 1]];
}
function __simd_f64x2_store(v: f64x2, a: Mut<f64[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
}
function __simd_f64x4_load(a: Ref<f64[]>, i: usize): f64x4 {
  return [a[i + 0], a[i + 1], a[i + 2], a[i + 3]];
}
function __simd_f64x4_store(v: f64x4, a: Mut<f64[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
}
function __simd_i8x16_load(a: Ref<i8[]>, i: usize): i8x16 {
  return [
    a[i + 0],
    a[i + 1],
    a[i + 2],
    a[i + 3],
    a[i + 4],
    a[i + 5],
    a[i + 6],
    a[i + 7],
    a[i + 8],
    a[i + 9],
    a[i + 10],
    a[i + 11],
    a[i + 12],
    a[i + 13],
    a[i + 14],
    a[i + 15],
  ];
}
function __simd_i8x16_store(v: i8x16, a: Mut<i8[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
  a[i + 4] = v[4];
  a[i + 5] = v[5];
  a[i + 6] = v[6];
  a[i + 7] = v[7];
  a[i + 8] = v[8];
  a[i + 9] = v[9];
  a[i + 10] = v[10];
  a[i + 11] = v[11];
  a[i + 12] = v[12];
  a[i + 13] = v[13];
  a[i + 14] = v[14];
  a[i + 15] = v[15];
}
function __simd_u8x16_load(a: Ref<u8[]>, i: usize): u8x16 {
  return [
    a[i + 0],
    a[i + 1],
    a[i + 2],
    a[i + 3],
    a[i + 4],
    a[i + 5],
    a[i + 6],
    a[i + 7],
    a[i + 8],
    a[i + 9],
    a[i + 10],
    a[i + 11],
    a[i + 12],
    a[i + 13],
    a[i + 14],
    a[i + 15],
  ];
}
function __simd_u8x16_store(v: u8x16, a: Mut<u8[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
  a[i + 4] = v[4];
  a[i + 5] = v[5];
  a[i + 6] = v[6];
  a[i + 7] = v[7];
  a[i + 8] = v[8];
  a[i + 9] = v[9];
  a[i + 10] = v[10];
  a[i + 11] = v[11];
  a[i + 12] = v[12];
  a[i + 13] = v[13];
  a[i + 14] = v[14];
  a[i + 15] = v[15];
}
function __simd_i16x8_load(a: Ref<i16[]>, i: usize): i16x8 {
  return [
    a[i + 0],
    a[i + 1],
    a[i + 2],
    a[i + 3],
    a[i + 4],
    a[i + 5],
    a[i + 6],
    a[i + 7],
  ];
}
function __simd_i16x8_store(v: i16x8, a: Mut<i16[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
  a[i + 4] = v[4];
  a[i + 5] = v[5];
  a[i + 6] = v[6];
  a[i + 7] = v[7];
}
function __simd_i32x4_load(a: Ref<i32[]>, i: usize): i32x4 {
  return [a[i + 0], a[i + 1], a[i + 2], a[i + 3]];
}
function __simd_i32x4_store(v: i32x4, a: Mut<i32[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
}
function __simd_i32x8_load(a: Ref<i32[]>, i: usize): i32x8 {
  return [
    a[i + 0],
    a[i + 1],
    a[i + 2],
    a[i + 3],
    a[i + 4],
    a[i + 5],
    a[i + 6],
    a[i + 7],
  ];
}
function __simd_i32x8_store(v: i32x8, a: Mut<i32[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
  a[i + 4] = v[4];
  a[i + 5] = v[5];
  a[i + 6] = v[6];
  a[i + 7] = v[7];
}
function __simd_i64x2_load(a: Ref<i64[]>, i: usize): i64x2 {
  return [a[i + 0], a[i + 1]];
}
function __simd_i64x2_store(v: i64x2, a: Mut<i64[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
}
function __simd_u32x4_load(a: Ref<u32[]>, i: usize): u32x4 {
  return [a[i + 0], a[i + 1], a[i + 2], a[i + 3]];
}
function __simd_u32x4_store(v: u32x4, a: Mut<u32[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
  a[i + 2] = v[2];
  a[i + 3] = v[3];
}
function __simd_u64x2_load(a: Ref<u64[]>, i: usize): u64x2 {
  return [a[i + 0], a[i + 1]];
}
function __simd_u64x2_store(v: u64x2, a: Mut<u64[]>, i: usize): void {
  a[i + 0] = v[0];
  a[i + 1] = v[1];
}
