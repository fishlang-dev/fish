// @derive(Binary): wire codecs written for a class, and length-prefixed frames.
// case: binary_round_trip
// expect: 79
// expect: 7 true 2.5 0.5 hé 2 a,bc -5 513 -2 0 30 9
// expect: 0 0 0 7 1
@derive(Binary)
class Point {
  x: i32 = 0;
  @binary({ endian: "little" })
  y: u16 = 0;
}

@derive(Binary)
class Msg {
  id: u64 = 0;
  ok: boolean = false;
  score: f64 = 0;
  ratio: f32 = 0;
  @binary({ length: "u8" })
  name: string = "";
  blob: u8[] = [];
  tags: string[] = [];
  points: Point[] = [];
  grid: i8[][] = [];
  rgb: FixedArray<u8, 3> = [0, 0, 0];
  origin: Point = new Point();
}

function main(): void throws BinaryError {
  let m = new Msg();
  m.id = 7;
  m.ok = true;
  m.score = 2.5;
  m.ratio = 0.5 as f32;
  m.name = "hé";
  m.blob = [1, 2];
  m.tags = ["a", "bc"];
  let p = new Point();
  p.x = -5;
  p.y = 513;
  m.points = [p];
  m.grid = [[1, -2], []];
  m.rgb = [10, 20, 30];
  m.origin.x = 9;
  const bytes = m.toBinary();
  console.log(bytes.length);
  const back = Msg.fromBinary(bytes);
  console.log(back.id, back.ok, back.score, back.ratio, back.name, back.blob.length, back.tags.join(","), back.points[0].x, back.points[0].y, back.grid[0][1], back.grid[1].length, back.rgb[2], back.origin.x);
  console.log(bytes[0], bytes[5], bytes[6], bytes[7], bytes[8]);
}
// case: binary_frames
// expect: -5 17
// expect: true 10
// expect: hé 0
@derive(Binary)
class Point {
  x: i32 = 0;
  y: u16 = 0;
}

@derive(Binary)
class Named {
  name: string = "";
  at: Point = new Point();
}

function main(): void throws BinaryError {
  let p = new Point();
  p.x = -5;
  let n = new Named();
  n.name = "hé";
  let stream: u8[] = [];
  for (const b of p.toFrame()) stream.push(b);
  for (const b of n.toFrame()) stream.push(b);
  const one = Point.readFrame(stream);
  console.log(one !== undefined ? one.x : 0, stream.length);
  let half = stream.slice(0, 10);
  console.log(Named.readFrame(half) === undefined, half.length);
  const two = Named.readFrame(stream);
  console.log(two !== undefined ? two.name : "", stream.length);
}
// case: binary_errors
// expect: needs 4 bytes at offset 0, but 3 are left
// expect: 1 bytes are left over at offset 5
// expect: a boolean is 0 or 1, not 2, at offset 4
// expect: the string at offset 0 isn't UTF-8
// expect: a frame of 16777216 bytes is over the limit of 16
// expect: 1 bytes are left over at offset 9 1
@derive(Binary)
class Flag {
  n: u32 = 0;
  on: boolean = false;
}

@derive(Binary)
class Text {
  s: string = "";
}

function main() {
  try { Flag.fromBinary([0, 0, 1]); } catch (e) { console.log(e.message); }
  try { Flag.fromBinary([0, 0, 0, 1, 1, 9]); } catch (e) { console.log(e.message); }
  try { Flag.fromBinary([0, 0, 0, 1, 2]); } catch (e) { console.log(e.message); }
  try { Text.fromBinary([0, 0, 0, 2, 255, 254]); } catch (e) { console.log(e.message); }
  let big: u8[] = [1, 0, 0, 0];
  try { Flag.readFrame(big, 16); } catch (e) { console.log(e.message); }
  let bad: u8[] = [0, 0, 0, 6, 0, 0, 0, 1, 1, 0, 9];
  try { Flag.readFrame(bad); } catch (e) { console.log(e.message, bad.length); }
}
// case: binary_field_type
// error: 'derive(Binary)' writes numbers, booleans, strings, 'u8[]', arrays of those, fixed arrays of numbers or booleans, and classes deriving Binary
@derive(Binary)
class Bad {
  m: Map<string, i64> = new Map();
}
function main() {}
// case: binary_untyped
// error: 'derive(Binary)' needs the type of 'n' written, such as 'u32', to know its bytes
@derive(Binary)
class Bad {
  n = 1;
}
function main() {}
// case: binary_without_derive
// error: '@binary' sets a field's byte order and length prefixes in a class with '@derive(Binary)'
class Bad {
  @binary({ endian: "little" })
  n: u32 = 0;
}
function main() {}
// case: binary_bad_option
// error: '@binary' knows 'endian', "little" or "big", and 'length', "u8", "u16" or "u32"
@derive(Binary)
class Bad {
  @binary({ endian: "middle" })
  n: u32 = 0;
}
function main() {}
// case: binary_enum
// error: 'derive(Binary)' applies to a class; an enum has no wire form yet
@derive(Binary)
enum E { A, B }
function main() {}
// case: binary_length_overflow
// panic: a length of 300 doesn't fit a 1-byte prefix
@derive(Binary)
class Short {
  @binary({ length: "u8" })
  s: string = "";
}
function main() {
  let v = new Short();
  v.s = "x".repeat(300);
  console.log(v.toBinary().length);
}
