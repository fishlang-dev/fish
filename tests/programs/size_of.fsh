// case: size_of_arguments
function main() {
  console.log(sizeOf<i64>(1));
}
// error: 'sizeOf' takes the type it measures and no arguments, like 'sizeOf<i64>()'
// case: size_of_interface
function main() {
  console.log(alignOf<Iterable<i64>>());
}
// error: 'Iterable<i64>' is an interface, which describes values rather than being laid out, so it has no alignment
// case: size_of_no_type
function main() {
  console.log(alignOf());
}
// error: 'alignOf' takes the type it measures and no arguments, like 'alignOf<i64>()'
// case: size_of_own_function
function sizeOf(s: string): usize {
  return s.length;
}

function main() {
  console.log(sizeOf("four"));
}
// expect: 4
// case: size_of_types
class Point {
  x: f64 = 0;
  y: f64 = 0;
}

type Pair = { a: u8; b: i32 };

function bytes<T>(): usize {
  return sizeOf<T>();
}

function main() {
  console.log(sizeOf<i64>(), alignOf<i64>());
  console.log(sizeOf<u8>(), sizeOf<i16>(), sizeOf<boolean>());
  console.log(sizeOf<Point>(), alignOf<Point>());
  console.log(sizeOf<Pair>(), alignOf<Pair>());
  console.log(sizeOf<string>(), sizeOf<i64[]>());
  console.log(bytes<u32>(), bytes<Point>());
  const twice = comptime sizeOf<Pair>() * 2;
  console.log(twice);
}
// expect: 8 8
// expect: 1 2 1
// expect: 16 8
// expect: 8 4
// expect: 8 24
// expect: 4 16
// expect: 16
