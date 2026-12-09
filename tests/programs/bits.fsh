// case: bits_counts
// expect: 8 64 3
// expect: 63 64 7 32
// expect: 3 64 16
// expect: 128 127
import { countOnes, leadingZeros, trailingZeros } from "std:math";

function main(): void {
  const b: u8 = 11;
  console.log(`${countOnes(255)} ${countOnes(-1)} ${countOnes(b)}`);
  const one: u8 = 1;
  const none: u32 = 0;
  console.log(`${leadingZeros(1)} ${leadingZeros(0)} ${leadingZeros(one)} ${leadingZeros(none)}`);
  const empty: u16 = 0;
  console.log(`${trailingZeros(8)} ${trailingZeros(0)} ${trailingZeros(empty)}`);
  const wide: i128 = -1;
  const low: i128 = 1;
  console.log(`${countOnes(wide)} ${leadingZeros(low)}`);
}

// case: bits_rotate
// expect: 3 129
// expect: 2
// expect: -9223372036854775808
// expect: 1
import { rotateLeft, rotateRight } from "std:math";

function main(): void {
  const b: u8 = 129;
  const c: u8 = 3;
  console.log(`${rotateLeft(b, 1)} ${rotateRight(c, 1)}`);
  const w: u32 = 1;
  console.log(rotateLeft(w, 33));
  console.log(rotateRight(1, 1));
  console.log(rotateLeft(rotateRight(1, 7), 7));
}

// case: bits_swap_bytes
// expect: 2018915346 13330 7
// expect: 72057594037927936
import { swapBytes } from "std:math";

function main(): void {
  const w: u32 = 0x12345678;
  const h: u16 = 0x1234;
  const b: u8 = 7;
  console.log(`${swapBytes(w)} ${swapBytes(h)} ${swapBytes(b)}`);
  console.log(swapBytes(1));
}

// case: bits_count_is_u32
// expect: 5
import { countOnes } from "std:math";

function main(): void {
  const n: u32 = countOnes(31);
  console.log(n);
}

// case: bits_float_refused
// error: 'countOnes' takes an integer, not 'number'
import { countOnes } from "std:math";

function main(): void {
  console.log(countOnes(1.5));
}

// case: bits_rotate_arity
// error: 'rotateLeft' takes an integer and the bits to rotate it by, a 'u32'
import { rotateLeft } from "std:math";

function main(): void {
  console.log(rotateLeft(1));
}
