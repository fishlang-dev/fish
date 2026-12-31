// Bit intrinsics (clz, ctz, popcount, bswap, rotl, rotr) on every integer width and branch hints
// (likely, unlikely, assume), as both free functions and integer methods.

// case: bit_intrinsics_all_widths
// expect: i8: 8 8 0 | 7 0 1 | 0 7 1 | 0 0 8 | -128 1
// expect: i16: 16 16 0 | 15 0 1 | 0 15 1 | 0 0 16 | 4660 13330
// expect: i32: 32 32 0 | 31 0 1 | 0 31 1 | 0 0 32 | 305419896 2018915346
// expect: i64: 64 64 0 | 63 0 1 | 0 63 1 | 0 0 64 | 72057594037927936
// expect: u8: 8 8 0 | 7 0 1 | 0 7 1 | 0 0 8 | 171 171
// expect: u16: 16 16 0 | 15 0 1 | 0 15 1 | 0 0 16 | 13330
// expect: u32: 32 32 0 | 31 0 1 | 0 31 1 | 0 0 32 | 2018915346
// expect: u64: 64 64 0 | 63 0 1 | 0 63 1 | 0 0 64 | 72057594037927936
// expect: isize: 64 64 0 | 63 0 1 | 0 0 64 | 72057594037927936
// expect: usize: 64 64 0 | 63 0 1 | 0 0 64 | 72057594037927936
function main(): void {
  const z_i8: i8 = 0;
  const one_i8: i8 = 1;
  const msb_i8: i8 = -128;
  const all_i8: i8 = -1;
  console.log(
    `i8: ${clz(z_i8)} ${ctz(z_i8)} ${popcount(z_i8)} | ${clz(one_i8)} ${ctz(one_i8)} ${popcount(one_i8)} | ${clz(msb_i8)} ${ctz(msb_i8)} ${popcount(msb_i8)} | ${clz(all_i8)} ${ctz(all_i8)} ${popcount(all_i8)} | ${bswap(msb_i8)} ${bswap(one_i8)}`,
  );

  const z_i16: i16 = 0;
  const one_i16: i16 = 1;
  const msb_i16: i16 = -32768;
  const all_i16: i16 = -1;
  const v_i16: i16 = 0x1234;
  console.log(
    `i16: ${clz(z_i16)} ${ctz(z_i16)} ${popcount(z_i16)} | ${clz(one_i16)} ${ctz(one_i16)} ${popcount(one_i16)} | ${clz(msb_i16)} ${ctz(msb_i16)} ${popcount(msb_i16)} | ${clz(all_i16)} ${ctz(all_i16)} ${popcount(all_i16)} | ${v_i16} ${bswap(v_i16)}`,
  );

  const z_i32: i32 = 0;
  const one_i32: i32 = 1;
  const msb_i32: i32 = -2147483648;
  const all_i32: i32 = -1;
  const v_i32: i32 = 0x12345678;
  console.log(
    `i32: ${clz(z_i32)} ${ctz(z_i32)} ${popcount(z_i32)} | ${clz(one_i32)} ${ctz(one_i32)} ${popcount(one_i32)} | ${clz(msb_i32)} ${ctz(msb_i32)} ${popcount(msb_i32)} | ${clz(all_i32)} ${ctz(all_i32)} ${popcount(all_i32)} | ${v_i32} ${bswap(v_i32)}`,
  );

  const z_i64: i64 = 0;
  const one_i64: i64 = 1;
  const msb_i64: i64 = -9223372036854775808;
  const all_i64: i64 = -1;
  console.log(
    `i64: ${clz(z_i64)} ${ctz(z_i64)} ${popcount(z_i64)} | ${clz(one_i64)} ${ctz(one_i64)} ${popcount(one_i64)} | ${clz(msb_i64)} ${ctz(msb_i64)} ${popcount(msb_i64)} | ${clz(all_i64)} ${ctz(all_i64)} ${popcount(all_i64)} | ${bswap(one_i64)}`,
  );

  const z_u8: u8 = 0;
  const one_u8: u8 = 1;
  const msb_u8: u8 = 0x80;
  const all_u8: u8 = 0xff;
  const v_u8: u8 = 0xab;
  console.log(
    `u8: ${clz(z_u8)} ${ctz(z_u8)} ${popcount(z_u8)} | ${clz(one_u8)} ${ctz(one_u8)} ${popcount(one_u8)} | ${clz(msb_u8)} ${ctz(msb_u8)} ${popcount(msb_u8)} | ${clz(all_u8)} ${ctz(all_u8)} ${popcount(all_u8)} | ${v_u8} ${bswap(v_u8)}`,
  );

  const z_u16: u16 = 0;
  const one_u16: u16 = 1;
  const msb_u16: u16 = 0x8000;
  const all_u16: u16 = 0xffff;
  const v_u16: u16 = 0x1234;
  console.log(
    `u16: ${clz(z_u16)} ${ctz(z_u16)} ${popcount(z_u16)} | ${clz(one_u16)} ${ctz(one_u16)} ${popcount(one_u16)} | ${clz(msb_u16)} ${ctz(msb_u16)} ${popcount(msb_u16)} | ${clz(all_u16)} ${ctz(all_u16)} ${popcount(all_u16)} | ${bswap(v_u16)}`,
  );

  const z_u32: u32 = 0;
  const one_u32: u32 = 1;
  const msb_u32: u32 = 0x80000000;
  const all_u32: u32 = 0xffffffff;
  const v_u32: u32 = 0x12345678;
  console.log(
    `u32: ${clz(z_u32)} ${ctz(z_u32)} ${popcount(z_u32)} | ${clz(one_u32)} ${ctz(one_u32)} ${popcount(one_u32)} | ${clz(msb_u32)} ${ctz(msb_u32)} ${popcount(msb_u32)} | ${clz(all_u32)} ${ctz(all_u32)} ${popcount(all_u32)} | ${bswap(v_u32)}`,
  );

  const z_u64: u64 = 0;
  const one_u64: u64 = 1;
  const msb_u64: u64 = 0x8000000000000000;
  const all_u64: u64 = 0xffffffffffffffff;
  console.log(
    `u64: ${clz(z_u64)} ${ctz(z_u64)} ${popcount(z_u64)} | ${clz(one_u64)} ${ctz(one_u64)} ${popcount(one_u64)} | ${clz(msb_u64)} ${ctz(msb_u64)} ${popcount(msb_u64)} | ${clz(all_u64)} ${ctz(all_u64)} ${popcount(all_u64)} | ${bswap(one_u64)}`,
  );

  const z_isize: isize = 0;
  const one_isize: isize = 1;
  const all_isize: isize = -1;
  console.log(
    `isize: ${clz(z_isize)} ${ctz(z_isize)} ${popcount(z_isize)} | ${clz(one_isize)} ${ctz(one_isize)} ${popcount(one_isize)} | ${clz(all_isize)} ${ctz(all_isize)} ${popcount(all_isize)} | ${bswap(one_isize)}`,
  );

  const z_usize: usize = 0;
  const one_usize: usize = 1;
  const all_usize: usize = 0xffffffffffffffff;
  console.log(
    `usize: ${clz(z_usize)} ${ctz(z_usize)} ${popcount(z_usize)} | ${clz(one_usize)} ${ctz(one_usize)} ${popcount(one_usize)} | ${clz(all_usize)} ${ctz(all_usize)} ${popcount(all_usize)} | ${bswap(one_usize)}`,
  );
}

// case: bit_intrinsics_rotate_and_methods
// expect: 129 129 3 3 129
// expect: 2 1 1 2
// expect: 16 0 4 4660 2018915346
// expect: 1 1
function main(): void {
  const b: u8 = 0x81;
  console.log(
    `${rotl(b, 0)} ${rotl(b, 8)} ${rotl(b, 1)} ${rotl(b, 9)} ${rotr(rotl(b, 3), 3)}`,
  );

  const w: u32 = 1;
  console.log(`${w.rotl(1)} ${w.rotl(32)} ${w.rotr(0)} ${w.rotl(33)}`);

  const h: u16 = 0x1234;
  const x: u32 = 0x12345678;
  const z: u16 = 0;
  console.log(
    `${z.clz()} ${h.ctz() - 2} ${((0xf0 as u8).popcount())} ${h.bswap().bswap()} ${x.bswap()}`,
  );

  const big: usize = 1;
  console.log(`${big.rotl(64)} ${big.rotr(64)}`);
}

// case: branch_hints_runtime
// expect: hot 10
// expect: cold 0
// expect: assumed 42
function classify(x: i64): i64 {
  if (likely(x > 0)) return x * 2;
  if (unlikely(x < -100)) return -1;
  return 0;
}

function divChecked(a: i64, b: i64): i64 {
  unsafe {
    assume(b > 0);
  }
  return a / b;
}

function main(): void {
  console.log(`hot ${classify(5)}`);
  console.log(`cold ${classify(0)}`);
  console.log(`assumed ${divChecked(84, 2)}`);
}

// case: bit_intrinsics_comptime
// expect: 3 4 2 13330 3 129 true false
function main(): void {
  const a: u32 = comptime clz(0x10 as u8);
  const b: u32 = comptime ctz(0x10 as u8);
  const c: u32 = comptime popcount(0x05 as u8);
  const d: u16 = comptime bswap(0x1234 as u16);
  const e: u8 = comptime rotl(0x81 as u8, 1);
  const f: u8 = comptime rotr(0x03 as u8, 1);
  const g: boolean = comptime likely(true);
  const h: boolean = comptime unlikely(false);
  console.log(`${a} ${b} ${c} ${d} ${e} ${f} ${g} ${h}`);
}

// case: assume_requires_unsafe
// error: 'assume' can only happen inside 'unsafe { }'
function main(): void {
  assume(true);
}

// case: likely_requires_boolean
// error: 'likely' takes a 'boolean', not 'i64'
function main(): void {
  const x = likely(1);
  console.log(x);
}

// case: clz_requires_integer
// error: 'clz' takes an integer, not 'number'
function main(): void {
  const x: f64 = 1.5;
  console.log(clz(x));
}
