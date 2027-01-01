// expect: top 12 104 0 255 100
// expect: ref 12 104 100
// expect: slice 5 104 111
// expect: clone 12 65 104
// expect: local 12 104 255
// expect: mutated 65 104 13 42
// expect: ops 12 9 7 7 104
// expect: spread 12 104 100
// expect: with 12 65 104
// expect: set 9 true true
// expect: ptr 104
// expect: cap 12 12
// expect: empty 0
import { readBytes } from "std:comptime";

const TOP = readBytes("data.bin");
const EMPTY: u8[] = [];

function inspect(bytes: Ref<u8[]>): string {
  return `${bytes.length} ${bytes[0]} ${bytes[bytes.length - 1]}`;
}

function main() {
  console.log("top", TOP.length, TOP[0], TOP[5], TOP[6], TOP[11]);
  console.log("ref", inspect(TOP));

  const sub = TOP.slice(0, 5);
  console.log("slice", sub.length, sub[0], sub[4]);

  let cloned = TOP.clone();
  cloned[0] = 65;
  console.log("clone", cloned.length, cloned[0], TOP[0]);

  const local = comptime readBytes("data.bin");
  console.log("local", local.length, local[0], local[6]);

  let mutated = comptime readBytes("data.bin");
  mutated[0] = 65;
  mutated.push(42);
  console.log("mutated", mutated[0], TOP[0], mutated.length, mutated[12]);

  let ops = comptime readBytes("data.bin");
  ops.reverse();
  ops.sort();
  ops.fill(7, 0, 3);
  ops.splice(0, 1, 9);
  ops.shrinkToFit();
  console.log("ops", ops.length, ops[0], ops[1], ops[2], TOP[0]);

  const spread = [...(comptime readBytes("data.bin"))];
  console.log("spread", spread.length, spread[0], spread[11]);

  const replaced = (comptime readBytes("data.bin")).with(0, 65);
  console.log("with", replaced.length, replaced[0], TOP[0]);

  const unique = new Set<u8>(comptime readBytes("data.bin"));
  console.log("set", unique.size, unique.has(0), unique.has(255));

  const p = ptrOf(TOP[0]);
  const firstByte = unsafe { p.read() };
  console.log("ptr", firstByte);

  console.log("cap", TOP.capacity, local.capacity);

  console.log("empty", EMPTY.length);
}
