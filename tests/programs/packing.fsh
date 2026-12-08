// @derive(MessagePack) and @derive(Cbor): a class as a map keyed by its field names.
// case: packing_round_trip
// expect: 115 70000 -100 true 2.5 0.5 hé 2 a,bc -5 513 -300 0 9
// expect: 114 70000 -100 true 2.5 0.5 hé 2 a,bc -5 513 -300 0 9
@derive(MessagePack, Cbor)
class Point {
  x: i32 = 0;
  y: u16 = 0;
}

@derive(MessagePack, Cbor)
class Msg {
  id: u64 = 0;
  n: i8 = 0;
  ok: boolean = false;
  score: f64 = 0;
  ratio: f32 = 0;
  name: string = "";
  blob: u8[] = [];
  tags: string[] = [];
  points: Point[] = [];
  grid: i16[][] = [];
  origin: Point = new Point();
}

function main(): void throws BinaryError {
  let p = new Point();
  p.x = -5;
  p.y = 513;
  let m = new Msg();
  m.id = 70000;
  m.n = -100;
  m.ok = true;
  m.score = 2.5;
  m.ratio = 0.5 as f32;
  m.name = "hé";
  m.blob = [1, 2];
  m.tags = ["a", "bc"];
  m.points = [p];
  m.grid = [[1, -300], []];
  m.origin.x = 9;
  const mp = m.toMessagePack();
  const b = Msg.fromMessagePack(mp);
  console.log(mp.length, b.id, b.n, b.ok, b.score, b.ratio, b.name, b.blob.length, b.tags.join(","), b.points[0].x, b.points[0].y, b.grid[0][1], b.grid[1].length, b.origin.x);
  const cb = m.toCbor();
  const c = Msg.fromCbor(cb);
  console.log(cb.length, c.id, c.n, c.ok, c.score, c.ratio, c.name, c.blob.length, c.tags.join(","), c.points[0].x, c.points[0].y, c.grid[0][1], c.grid[1].length, c.origin.x);
}
// case: packing_spec_bytes
// expect: 82a178fba179cd0201
// expect: a26178246179190201
// expect: 82a161d0dfa162cb3ff8000000000000
// expect: a2616139ffff6162fb3ff8000000000000
@derive(MessagePack, Cbor)
class Point {
  x: i32 = 0;
  y: u16 = 0;
}

@derive(MessagePack, Cbor)
class Pair {
  a: i64 = 0;
  b: f64 = 0;
}

function hex(b: Ref<u8[]>): string {
  let s = "";
  for (const x of b) s += (x < 16 ? "0" : "") + x.toString(16);
  return s;
}

function main() {
  let p = new Point();
  p.x = -5;
  p.y = 513;
  console.log(hex(p.toMessagePack()));
  console.log(hex(p.toCbor()));
  let q = new Pair();
  q.a = -33;
  q.b = 1.5;
  console.log(hex(q.toMessagePack()));
  q.a = -65536;
  console.log(hex(q.toCbor()));
}
// case: packing_foreign_bytes
// expect: -5 513
// expect: 7 1
// expect: 1 -4 100000
@derive(MessagePack, Cbor)
class Point {
  x: i32 = 0;
  y: u16 = 0;
}

@derive(Cbor)
class Floats {
  h: f64 = 0;
  n: f64 = 0;
  s: f32 = 0;
}

function main(): void throws BinaryError {
  // keys out of order, an unknown key holding an array, a 2-byte unsigned for y
  const q = Point.fromMessagePack([0x83, 0xa1, 0x7a, 0x92, 0x01, 0xc0, 0xa1, 0x79, 0xcd, 0x02, 0x01, 0xa1, 0x78, 0xfb]);
  console.log(q.x, q.y);
  // an unknown key holding a tagged item, and an 8-byte argument for a small integer
  const r = Point.fromCbor([0xa3, 0x61, 0x74, 0xc1, 0x1a, 0x00, 0x00, 0x00, 0x00, 0x61, 0x78, 0x1b, 0, 0, 0, 0, 0, 0, 0, 7, 0x61, 0x79, 0x01]);
  console.log(r.x, r.y);
  // a half float, an integer for a float field, a single float
  const f = Floats.fromCbor([0xa3, 0x61, 0x68, 0xf9, 0x3c, 0x00, 0x61, 0x6e, 0x23, 0x61, 0x73, 0xfa, 0x47, 0xc3, 0x50, 0x00]);
  console.log(f.h, f.n, f.s);
}
// case: packing_errors
// expect: the MessagePack map for 'Point' has no 'y'
// expect: the integer at offset 6 doesn't fit a 2-byte unsigned field
// expect: expected a map at offset 0
// expect: 1 bytes are left over at offset 7
// expect: the CBOR item at offset 0 has an indefinite length, which isn't read
// expect: needs 4 bytes at offset 4, but 1 are left
// expect: the CBOR value at offset 0 nests over 512 deep
@derive(MessagePack, Cbor)
class Point {
  x: i32 = 0;
  y: u16 = 0;
}

@derive(Cbor)
class Tree {
  kids: Tree[] = [];
}

function main() {
  try { Point.fromMessagePack([0x81, 0xa1, 0x78, 0x01]); } catch (e) { console.log(e.message); }
  try { Point.fromCbor([0xa2, 0x61, 0x78, 0x01, 0x61, 0x79, 0x1a, 0x00, 0x01, 0x00, 0x00]); } catch (e) { console.log(e.message); }
  try { Point.fromMessagePack([0x92, 0x01, 0x02]); } catch (e) { console.log(e.message); }
  try { Point.fromCbor([0xa2, 0x61, 0x78, 0x01, 0x61, 0x79, 0x02, 0x00]); } catch (e) { console.log(e.message); }
  try { Point.fromCbor([0xbf, 0xff]); } catch (e) { console.log(e.message); }
  try { Point.fromMessagePack([0x81, 0xa1, 0x78, 0xd2, 0x00]); } catch (e) { console.log(e.message); }
  let deep: u8[] = [];
  for (let i = 0; i < 600; i++) {
    deep.push(0xa1);
    deep.push(0x64);
    deep.push(0x6b);
    deep.push(0x69);
    deep.push(0x64);
    deep.push(0x73);
    deep.push(0x81);
  }
  try { Tree.fromCbor(deep); } catch (e) { console.log(e.message.replace(/offset \d+/, "offset 0")); }
}
// case: packing_field_type
// error: 'derive(MessagePack)' writes numbers, booleans, strings, 'u8[]', arrays of those, and classes deriving MessagePack
@derive(MessagePack)
class Bad {
  m: Map<string, i64> = new Map();
}
function main() {}
// case: packing_untyped
// error: 'derive(Cbor)' needs the type of 'n' written, such as 'u32', to know its encoding
@derive(Cbor)
class Bad {
  n = 1;
}
function main() {}
// case: packing_enum
// error: 'derive(Cbor)' applies to a class; an enum has no wire form yet
@derive(Cbor)
enum E { A, B }
function main() {}
