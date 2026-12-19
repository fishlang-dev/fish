// case: dataview_float_bits
// expect: 0x3FF8000000000000 0x3FB999999999999A
// A float's bits read back as an integer, as the compiler writes an LLVM float constant.
function floatConstant(value: f64): string {
  let view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, value);
  return `0x${view.getBigUint64(0).toString(16).toUpperCase().padStart(16, "0")}`;
}
function main() {
  console.log(floatConstant(1.5), floatConstant(0.1));
}
// case: dataview_widths
// expect: 3452750909 1036831949 -559038737 -2 -2 65279 -1 200 0.10000000149011612
// expect: -5n 18446744073709551611n -288230376151711745n
// expect: -2.5 16 0
// expect: DataView {
// expect:   byteLength: 2,
// expect:   byteOffset: 0,
// expect:   buffer: ArrayBuffer { [Uint8Contents]: <00 00>, byteLength: 2 }
// expect: }
// expect: 3 1 Uint8Array(4) [ 0, 0, 0, 7 ]
// Each width in either byte order, big-endian unless told otherwise, matching Node.
function main() {
  let v = new DataView(new ArrayBuffer(16), 0, 16);
  v.setUint32(0, 0xdeadbeef);
  v.setUint32(4, 0xdeadbeef, true);
  v.setInt16(8, -2);
  v.setInt16(10, -2, true);
  v.setInt8(12, -1);
  v.setUint8(13, 200);
  v.setFloat32(0, 0.1, true);
  console.log(v.getUint32(0), v.getUint32(0, true), v.getInt32(4, true), v.getInt16(8), v.getInt16(10, true), v.getUint16(10), v.getInt8(12), v.getUint8(13), v.getFloat32(0, true));
  v.setBigInt64(8, -5n, true);
  console.log(v.getBigInt64(8, true), v.getBigUint64(8, true), v.getBigInt64(8));
  v.setFloat64(0, -2.5, true);
  console.log(v.getFloat64(0, true), v.byteLength, v.byteOffset);
  console.log(new DataView(new ArrayBuffer(2)));
  let w = new DataView(new ArrayBuffer(4), 1);
  w.setUint8(2, 7);
  console.log(w.byteLength, w.byteOffset, new Uint8Array(w.buffer));
}
// case: dataview_out_of_bounds
// panic: RangeError: Offset is outside the bounds of the DataView
function main() {
  const w = new DataView(new ArrayBuffer(4), 1);
  console.log(w.getUint32(0));
}
// case: dataview_bad_offset
// panic: RangeError: Start offset 5 is outside the bounds of the buffer
function main() {
  const w = new DataView(new ArrayBuffer(4), 5);
  console.log(w.byteLength);
}
// case: dataview_unaligned_and_edges
// expect: 8 3 84281096 2
// A byte offset needn't be aligned, and a view may end exactly at the buffer's end.
function main() {
  let v = new DataView(new ArrayBuffer(8), 3);
  v.setUint32(1, 0x05060708);
  const end = new DataView(new ArrayBuffer(8), 6, 2);
  console.log(v.getUint8(4), v.byteOffset, v.getUint32(1), end.byteLength);
}
// case: dataview_negative_offset
// panic: RangeError: Offset is outside the bounds of the DataView
function main() {
  const v = new DataView(new ArrayBuffer(8));
  console.log(v.getInt8(-1));
}
// case: dataview_negative_length
// panic: RangeError: Invalid DataView length -1
function main() {
  const v = new DataView(new ArrayBuffer(8), 0, -1);
  console.log(v.byteLength);
}
// case: dataview_negative_start
// panic: RangeError: Start offset -1 is outside the bounds of the buffer
function main() {
  const v = new DataView(new ArrayBuffer(8), -1);
  console.log(v.byteLength);
}
// case: dataview_set_out_of_bounds
// panic: RangeError: Offset is outside the bounds of the DataView
function main() {
  let v = new DataView(new ArrayBuffer(8));
  v.setFloat64(1, 2.5);
}
// case: dataview_length_huge
// panic: RangeError: Invalid DataView length 9223372036854775807
// A length whose end past the offset would overflow i64 is refused, not an overflow panic.
function main() {
  const v = new DataView(new ArrayBuffer(4), 2, 9223372036854775807);
  console.log(v.byteLength);
}
// case: dataview_length_wraps_release
// mode: release
// panic: RangeError: Invalid DataView length 9223372036854775807
// A length whose end past the offset wraps i64 is still refused in a release build.
function main() {
  const v = new DataView(new ArrayBuffer(4), 2, 9223372036854775807);
  console.log(v.byteLength);
}
// case: dataview_get_wraps_release
// mode: release
// panic: RangeError: Offset is outside the bounds of the DataView
function main() {
  const v = new DataView(new ArrayBuffer(8));
  console.log(v.getUint32(9223372036854775806));
}
// case: dataview_set_wraps_release
// mode: release
// panic: RangeError: Offset is outside the bounds of the DataView
function main() {
  let v = new DataView(new ArrayBuffer(8));
  v.setUint16(9223372036854775807, 1);
}
// case: dataview_negative_offset_release
// mode: release
// panic: RangeError: Offset is outside the bounds of the DataView
function main() {
  let v = new DataView(new ArrayBuffer(8));
  v.setBigInt64(-9223372036854775807, 1n);
}
