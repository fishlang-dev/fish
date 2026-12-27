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
// case: binary_nesting_limit
// expect: the binary value at offset 2565 nests over 512 deep
// expect: 512
// expect: 600
// A recursive class nested past the limit is refused, where decoding would otherwise run out of
// stack; many values beside one another aren't nested.
@derive(Binary)
class Tree {
  id: u8 = 0;
  kids: Tree[] = [];
}
function nested(n: i64): u8[] {
  let b: u8[] = [];
  for (let i = 0; i < n; i++) for (const x of [1, 0, 0, 0, 1]) b.push(x as u8);
  for (let i = 0; i < 5; i++) b.push(0);
  return b;
}
function depth(t: Ref<Tree>): i64 {
  return t.kids.length === 0 ? 0 : 1 + depth(t.kids[0]);
}
function main(): void throws BinaryError {
  try {
    console.log(depth(Tree.fromBinary(nested(2000000))));
  } catch (e) {
    console.log(e.message);
  }
  console.log(depth(Tree.fromBinary(nested(512))));
  let wide = new Tree();
  for (let i = 0; i < 600; i++) wide.kids.push(new Tree());
  console.log(Tree.fromBinary(wide.toBinary()).kids.length);
}
// case: binary_wide_nesting
// expect: 20
// expect: nests deeper than the stack holds
// expect: nests deeper than the stack holds
// A class of many fields fills a sync main's stack before its values nest 512 deep.
@derive(Binary, Cbor)
class Head { a: i64 = 0; b: string = ""; c: string = ""; d: u8[] = []; }
@derive(Binary, Cbor)
class Tree { id: u8 = 0; s0: string = ""; h0: Head = new Head(); a0: i64[] = []; s1: string = ""; h1: Head = new Head(); a1: i64[] = []; s2: string = ""; h2: Head = new Head(); a2: i64[] = []; s3: string = ""; h3: Head = new Head(); a3: i64[] = []; s4: string = ""; h4: Head = new Head(); a4: i64[] = []; s5: string = ""; h5: Head = new Head(); a5: i64[] = []; s6: string = ""; h6: Head = new Head(); a6: i64[] = []; s7: string = ""; h7: Head = new Head(); a7: i64[] = []; s8: string = ""; h8: Head = new Head(); a8: i64[] = []; s9: string = ""; h9: Head = new Head(); a9: i64[] = []; s10: string = ""; h10: Head = new Head(); a10: i64[] = []; s11: string = ""; h11: Head = new Head(); a11: i64[] = []; s12: string = ""; h12: Head = new Head(); a12: i64[] = []; s13: string = ""; h13: Head = new Head(); a13: i64[] = []; s14: string = ""; h14: Head = new Head(); a14: i64[] = []; s15: string = ""; h15: Head = new Head(); a15: i64[] = []; s16: string = ""; h16: Head = new Head(); a16: i64[] = []; s17: string = ""; h17: Head = new Head(); a17: i64[] = []; s18: string = ""; h18: Head = new Head(); a18: i64[] = []; s19: string = ""; h19: Head = new Head(); a19: i64[] = []; s20: string = ""; h20: Head = new Head(); a20: i64[] = []; s21: string = ""; h21: Head = new Head(); a21: i64[] = []; s22: string = ""; h22: Head = new Head(); a22: i64[] = []; s23: string = ""; h23: Head = new Head(); a23: i64[] = []; s24: string = ""; h24: Head = new Head(); a24: i64[] = []; s25: string = ""; h25: Head = new Head(); a25: i64[] = []; s26: string = ""; h26: Head = new Head(); a26: i64[] = []; s27: string = ""; h27: Head = new Head(); a27: i64[] = []; s28: string = ""; h28: Head = new Head(); a28: i64[] = []; s29: string = ""; h29: Head = new Head(); a29: i64[] = []; s30: string = ""; h30: Head = new Head(); a30: i64[] = []; s31: string = ""; h31: Head = new Head(); a31: i64[] = []; s32: string = ""; h32: Head = new Head(); a32: i64[] = []; s33: string = ""; h33: Head = new Head(); a33: i64[] = []; s34: string = ""; h34: Head = new Head(); a34: i64[] = []; s35: string = ""; h35: Head = new Head(); a35: i64[] = []; s36: string = ""; h36: Head = new Head(); a36: i64[] = []; s37: string = ""; h37: Head = new Head(); a37: i64[] = []; s38: string = ""; h38: Head = new Head(); a38: i64[] = []; s39: string = ""; h39: Head = new Head(); a39: i64[] = []; s40: string = ""; h40: Head = new Head(); a40: i64[] = []; s41: string = ""; h41: Head = new Head(); a41: i64[] = []; s42: string = ""; h42: Head = new Head(); a42: i64[] = []; s43: string = ""; h43: Head = new Head(); a43: i64[] = []; s44: string = ""; h44: Head = new Head(); a44: i64[] = []; s45: string = ""; h45: Head = new Head(); a45: i64[] = []; s46: string = ""; h46: Head = new Head(); a46: i64[] = []; s47: string = ""; h47: Head = new Head(); a47: i64[] = []; s48: string = ""; h48: Head = new Head(); a48: i64[] = []; s49: string = ""; h49: Head = new Head(); a49: i64[] = []; s50: string = ""; h50: Head = new Head(); a50: i64[] = []; s51: string = ""; h51: Head = new Head(); a51: i64[] = []; s52: string = ""; h52: Head = new Head(); a52: i64[] = []; s53: string = ""; h53: Head = new Head(); a53: i64[] = []; s54: string = ""; h54: Head = new Head(); a54: i64[] = []; s55: string = ""; h55: Head = new Head(); a55: i64[] = []; s56: string = ""; h56: Head = new Head(); a56: i64[] = []; s57: string = ""; h57: Head = new Head(); a57: i64[] = []; s58: string = ""; h58: Head = new Head(); a58: i64[] = []; s59: string = ""; h59: Head = new Head(); a59: i64[] = []; kids: Tree[] = []; }
// `n` values one inside another, written from one of them holding a leaf.
function nested(one: Ref<u8[]>, leaf: Ref<u8[]>, n: i64): u8[] {
  const head = one.slice(0, (one.length - leaf.length) as i64);
  let out: u8[] = [];
  for (let i = 0; i < n; i++) for (const b of head) out.push(b);
  for (const b of leaf) out.push(b);
  return out;
}
function depth(t: Ref<Tree>): i64 { return t.kids.length === 0 ? 0 : 1 + depth(t.kids[0]); }
function reason(m: Ref<string>): string { return m.slice(m.indexOf("nests")); }
function main(): void {
  let one = new Tree();
  one.kids.push(new Tree());
  const binary = one.toBinary();
  const leaf = new Tree().toBinary();
  try { console.log(depth(Tree.fromBinary(nested(binary, leaf, 20)))); } catch (e) { console.log(e.message); }
  try { console.log(depth(Tree.fromBinary(nested(binary, leaf, 500)))); } catch (e) { console.log(reason(e.message)); }
  const cbor = one.toCbor();
  const small = new Tree().toCbor();
  try { console.log(depth(Tree.fromCbor(nested(cbor, small, 500)))); } catch (e) { console.log(reason(e.message)); }
}
// case: binary_empty_values
// expect: 5
// expect: over 1048576 values that take no bytes, at offset 4
// timeout: 5
// A class with nothing to read takes no bytes, so four bytes can ask for four billion of them.
@derive(Binary)
class Mark {}
@derive(Binary)
class Marks { all: Mark[] = []; }
function read(bytes: Ref<u8[]>) {
  try { console.log(Marks.fromBinary(bytes).all.length); } catch (e) { console.log(e.message); }
}
function main(): void {
  let five = new Marks();
  for (let i = 0; i < 5; i++) five.all.push(new Mark());
  read(five.toBinary());
  read([255, 255, 255, 255]);
}
