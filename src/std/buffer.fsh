type BufferEncoding =
  | "utf8"
  | "utf-8"
  | "hex"
  | "base64"
  | "base64url"
  | "latin1"
  | "binary"
  | "ascii";
// Node decodes leniently: hex up to the first pair that isn't hex, and base64 in either alphabet,
// skipping what isn't in it and stopping at padding.
function __arrayBufferFrom(s: string, encoding: BufferEncoding): u8[] {
  if (encoding === "utf8" || encoding === "utf-8")
    return new TextEncoder().encode(s);
  let out: u8[] = [];
  if (encoding === "latin1" || encoding === "binary" || encoding === "ascii") {
    for (let i: usize = 0; i < s.length; i++)
      out.push((s.charCodeAt(i) & 255) as u8);
    return out;
  }
  const text = new TextEncoder().encode(s);
  if (encoding === "hex") {
    let i: usize = 0;
    while (i + 1 < text.length) {
      const high = __arrayHexValue(text[i] as i64);
      const low = __arrayHexValue(text[i + 1] as i64);
      if (high < 0 || low < 0) break;
      out.push((high * 16 + low) as u8);
      i += 2;
    }
    return out;
  }
  let bits = 0;
  let count = 0;
  for (const c of text) {
    if (c === 61) break;
    let v = __arrayBase64Value(c as i64, false);
    if (v < 0) v = __arrayBase64Value(c as i64, true);
    if (v < 0) continue;
    bits = (bits << 6) | v;
    count++;
    if (count === 4) {
      __arrayBufferPushBits(out, bits, 4);
      bits = 0;
      count = 0;
    }
  }
  if (count > 1) __arrayBufferPushBits(out, bits << ((4 - count) * 6), count);
  return out;
}
function __arrayBufferPushBits(out: Mut<u8[]>, bits: i64, count: i64): void {
  out.push(((bits >> 16) & 255) as u8);
  if (count > 2) out.push(((bits >> 8) & 255) as u8);
  if (count > 3) out.push((bits & 255) as u8);
}
// buf.toString(encoding, start, end), the range clamped to the buffer as Node clamps it.
function __arrayBufferText(
  bytes: Ref<u8[]>,
  encoding: BufferEncoding,
  start: i64,
  end: i64,
): string {
  const n = bytes.length as i64;
  const from = start < 0 ? 0 : start > n ? n : start;
  const to = end > n ? n : end < from ? from : end;
  if (from === 0 && to === n) return __arrayBufferTextSlice(bytes, encoding);
  const part = bytes.slice(from, to);
  return __arrayBufferTextSlice(part, encoding);
}
function __arrayBufferTextSlice(
  part: Ref<u8[]>,
  encoding: BufferEncoding,
): string {
  if (encoding === "hex") return part.toHex();
  if (encoding === "base64") return __arrayBase64Text(part, false, true);
  if (encoding === "base64url") return __arrayBase64Text(part, true, false);
  if (encoding === "utf8" || encoding === "utf-8")
    return new TextDecoder().decode(part);
  let out: u8[] = [];
  out.reserve(part.length as i64);
  for (const b of part) {
    const c = encoding === "ascii" ? b & 127 : b;
    if (c < 128) out.push(c);
    else {
      out.push(192 | (c >> 6));
      out.push(128 | (c & 63));
    }
  }
  return new TextDecoder().decode(out);
}
function __arrayBufferAlloc(size: i64, fill: i64): u8[] {
  return new Array(size).fill((fill & 255) as u8);
}
// Buffer.concat(list, totalLength), cut or padded with zeros to totalLength when it is given.
function __arrayBufferConcat(list: Ref<u8[][]>, total: i64): u8[] {
  let target = total;
  if (target < 0) {
    target = 0;
    for (const b of list) target += b.length as i64;
  }
  let out: u8[] = [];
  out.reserve(target);
  for (const b of list) {
    const room = target - (out.length as i64);
    if (room <= 0) break;
    const take = (b.length as i64) < room ? b.length : (room as usize);
    for (let i: usize = 0; i < take; i++) out.push(b[i]);
  }
  while ((out.length as i64) < target) out.push(0);
  return out;
}
function __arrayBufferByteLength(s: string): usize {
  let bytes: usize = 0;
  const n = s.length;
  for (let i: usize = 0; i < n; i++) {
    const c = s.charCodeAt(i);
    if (c < 0x80) bytes += 1;
    else if (c < 0x800) bytes += 2;
    else if (c >= 0xd800 && c <= 0xdbff && i + 1 < n) {
      const lo = s.charCodeAt(i + 1);
      if (lo >= 0xdc00 && lo <= 0xdfff) {
        bytes += 4;
        i += 1;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}
// -1, 0 or 1 as a sorts before, with or after b, byte by byte and then by length.
function __arrayBufferCompare(a: Ref<u8[]>, b: Ref<u8[]>): i64 {
  const n = a.length < b.length ? a.length : b.length;
  for (let i: usize = 0; i < n; i++)
    if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1;
  return a.length === b.length ? 0 : a.length < b.length ? -1 : 1;
}
function __arrayBufferEquals(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  return __arrayBufferCompare(a, b) === 0;
}
// Where the UTF-8 of s first appears in bytes at or after from, which counts from the end when
// negative, or -1.
function __arrayBufferIndexOf(bytes: Ref<u8[]>, s: string, from: i64): i64 {
  const needle = new TextEncoder().encode(s);
  const n = bytes.length as i64;
  const m = needle.length as i64;
  let i = from >= 0 ? from : n + from < 0 ? 0 : n + from;
  for (; i + m <= n; i++) {
    let j = 0;
    while (j < m && bytes[(i + j) as usize] === needle[j as usize]) j++;
    if (j === m) return i;
  }
  return -1;
}
function __arrayBufferIncludes(
  bytes: Ref<u8[]>,
  s: string,
  from: i64,
): boolean {
  return __arrayBufferIndexOf(bytes, s, from) >= 0;
}
// Where size bytes from offset fall in bytes, or the RangeError Node throws.
function __arrayBufferAt(
  bytes: Ref<u8[]>,
  offset: i64,
  size: i64,
): void throws RangeError {
  const last = (bytes.length as i64) - size;
  if (last < 0) {
    let e = new RangeError("Attempt to access memory outside buffer bounds");
    e.code = "ERR_BUFFER_OUT_OF_BOUNDS";
    throw e;
  }
  if (offset < 0 || offset > last) {
    let e = new RangeError(
      'The value of "offset" is out of range. It must be >= 0 and <= ' +
        String(last) +
        ". Received " +
        String(offset),
    );
    e.code = "ERR_OUT_OF_RANGE";
    throw e;
  }
}
function __arrayBufferRead(
  bytes: Ref<u8[]>,
  offset: i64,
  size: i64,
  little: boolean,
): u64 throws RangeError {
  __arrayBufferAt(bytes, offset, size);
  let v: u64 = 0;
  for (let i = 0; i < size; i++)
    v =
      (v << 8) |
      (bytes[(offset + (little ? size - 1 - i : i)) as usize] as u64);
  return v;
}
function __arrayBufferReadU8(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): u8 throws RangeError {
  return __arrayBufferRead(b, o, 1, little) as u8;
}
function __arrayBufferReadI8(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): i8 throws RangeError {
  return __arrayBufferRead(b, o, 1, little) as i8;
}
function __arrayBufferReadU16(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): u16 throws RangeError {
  return __arrayBufferRead(b, o, 2, little) as u16;
}
function __arrayBufferReadI16(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): i16 throws RangeError {
  return __arrayBufferRead(b, o, 2, little) as i16;
}
function __arrayBufferReadU32(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): u32 throws RangeError {
  return __arrayBufferRead(b, o, 4, little) as u32;
}
function __arrayBufferReadI32(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): i32 throws RangeError {
  return __arrayBufferRead(b, o, 4, little) as i32;
}
function __arrayBufferReadU64(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): bigint throws RangeError {
  return BigInt(__arrayBufferRead(b, o, 8, little));
}
function __arrayBufferReadI64(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): bigint throws RangeError {
  return BigInt(__arrayBufferRead(b, o, 8, little) as i64);
}
function __arrayBufferReadF32(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): f64 throws RangeError {
  const bits = __arrayBufferRead(b, o, 4, little) as u32;
  let x: f32 = 0;
  unsafe {
    fsh_rt_bytes_copy(mutPtrOf(x) as MutPtr<u8>, ptrOf(bits) as Ptr<u8>, 4);
  }
  return x as f64;
}
function __arrayBufferReadF64(
  b: Ref<u8[]>,
  o: i64,
  little: boolean,
): f64 throws RangeError {
  const bits = __arrayBufferRead(b, o, 8, little);
  let x: f64 = 0;
  unsafe {
    fsh_rt_bytes_copy(mutPtrOf(x) as MutPtr<u8>, ptrOf(bits) as Ptr<u8>, 8);
  }
  return x;
}
function __arrayBufferValueRange(
  value: string,
  min: string,
  max: string,
): RangeError {
  let e = new RangeError(
    'The value of "value" is out of range. It must be >= ' +
      min +
      " and <= " +
      max +
      ". Received " +
      value,
  );
  e.code = "ERR_OUT_OF_RANGE";
  return e;
}
// Writes v's low size bytes at offset, in the order asked, and gives the offset past them.
function __arrayBufferWrite(
  bytes: Mut<u8[]>,
  v: u64,
  offset: i64,
  size: i64,
  little: boolean,
): i64 throws RangeError {
  __arrayBufferAt(bytes, offset, size);
  let rest = v;
  for (let i = 0; i < size; i++) {
    bytes[(offset + (little ? i : size - 1 - i)) as usize] = (rest & 255) as u8;
    rest = rest >> 8;
  }
  return offset + size;
}
// An integer of size bytes, checked against the range Node checks it against.
function __arrayBufferWriteInt(
  bytes: Mut<u8[]>,
  value: i64,
  offset: i64,
  size: i64,
  little: boolean,
  signed: boolean,
): i64 throws RangeError {
  const bits = size * 8;
  const min: i64 = signed ? -(1 << (bits - 1)) : 0;
  const max: i64 = signed ? (1 << (bits - 1)) - 1 : (1 << bits) - 1;
  if (value < min || value > max)
    throw __arrayBufferValueRange(String(value), String(min), String(max));
  return __arrayBufferWrite(
    bytes,
    (value & ((1 << bits) - 1)) as u64,
    offset,
    size,
    little,
  );
}
function __arrayBufferWriteU8(
  b: Mut<u8[]>,
  v: i64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  return __arrayBufferWriteInt(b, v, o, 1, little, false);
}
function __arrayBufferWriteI8(
  b: Mut<u8[]>,
  v: i64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  return __arrayBufferWriteInt(b, v, o, 1, little, true);
}
function __arrayBufferWriteU16(
  b: Mut<u8[]>,
  v: i64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  return __arrayBufferWriteInt(b, v, o, 2, little, false);
}
function __arrayBufferWriteI16(
  b: Mut<u8[]>,
  v: i64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  return __arrayBufferWriteInt(b, v, o, 2, little, true);
}
function __arrayBufferWriteU32(
  b: Mut<u8[]>,
  v: i64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  return __arrayBufferWriteInt(b, v, o, 4, little, false);
}
function __arrayBufferWriteI32(
  b: Mut<u8[]>,
  v: i64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  return __arrayBufferWriteInt(b, v, o, 4, little, true);
}
function __arrayBufferWriteU64(
  b: Mut<u8[]>,
  v: bigint,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  if (v < 0n || v > 18446744073709551615n)
    throw __arrayBufferValueRange(String(v) + "n", "0n", "2n ** 64n - 1n");
  return __arrayBufferWrite(b, v as u64, o, 8, little);
}
function __arrayBufferWriteI64(
  b: Mut<u8[]>,
  v: bigint,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  if (v < -9223372036854775808n || v > 9223372036854775807n)
    throw __arrayBufferValueRange(
      String(v) + "n",
      "-(2n ** 63n)",
      "2n ** 63n - 1n",
    );
  return __arrayBufferWrite(
    b,
    ((v + 18446744073709551616n) % 18446744073709551616n) as u64,
    o,
    8,
    little,
  );
}
function __arrayBufferWriteF32(
  b: Mut<u8[]>,
  v: f64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  const x = v as f32;
  let bits: u32 = 0;
  unsafe {
    fsh_rt_bytes_copy(mutPtrOf(bits) as MutPtr<u8>, ptrOf(x) as Ptr<u8>, 4);
  }
  return __arrayBufferWrite(b, bits as u64, o, 4, little);
}
function __arrayBufferWriteF64(
  b: Mut<u8[]>,
  v: f64,
  o: i64,
  little: boolean,
): i64 throws RangeError {
  let bits: u64 = 0;
  unsafe {
    fsh_rt_bytes_copy(mutPtrOf(bits) as MutPtr<u8>, ptrOf(v) as Ptr<u8>, 8);
  }
  return __arrayBufferWrite(b, bits, o, 8, little);
}
// buf.write(s, offset, length, encoding): as many of s's bytes as fit from offset, a UTF-8
// character that doesn't fit whole left out, as Node leaves it; the count written.
function __arrayBufferWriteText(
  b: Mut<u8[]>,
  s: string,
  offset: i64,
  length: i64,
  encoding: BufferEncoding,
): i64 throws RangeError {
  const size = b.length as i64;
  if (offset < 0 || offset > size) {
    let e = new RangeError(
      'The value of "offset" is out of range. It must be >= 0 && <= ' +
        String(size) +
        ". Received " +
        String(offset),
    );
    e.code = "ERR_OUT_OF_RANGE";
    throw e;
  }
  const bytes = __arrayBufferFrom(s, encoding);
  let n = bytes.length as i64;
  if (n > size - offset) n = size - offset;
  if (length >= 0 && n > length) n = length;
  if (
    (encoding === "utf8" || encoding === "utf-8") &&
    n < (bytes.length as i64)
  ) {
    while (n > 0 && (bytes[n as usize] & 0xc0) === 0x80) n--;
  }
  for (let i: i64 = 0; i < n; i++) b[(offset + i) as usize] = bytes[i as usize];
  return n;
}
// buf.copy(target, targetStart, sourceStart, sourceEnd): the bytes that fit copied into target,
// and their count.
function __arrayBufferCopy(
  source: Ref<u8[]>,
  target: Mut<u8[]>,
  targetStart: i64,
  sourceStart: i64,
  sourceEnd: i64,
): i64 throws RangeError {
  const size = source.length as i64;
  const name =
    targetStart < 0
      ? "targetStart"
      : sourceStart < 0 || sourceStart > size
        ? "sourceStart"
        : sourceEnd < 0
          ? "sourceEnd"
          : "";
  if (name.length > 0) {
    const bad =
      name === "targetStart"
        ? targetStart
        : name === "sourceStart"
          ? sourceStart
          : sourceEnd;
    let e = new RangeError(
      'The value of "' +
        name +
        '" is out of range. It must be >= 0' +
        (name === "sourceStart" ? " && <= " + String(size) : "") +
        ". Received " +
        String(bad),
    );
    e.code = "ERR_OUT_OF_RANGE";
    throw e;
  }
  const end = sourceEnd > size ? size : sourceEnd;
  const room = (target.length as i64) - targetStart;
  if (room <= 0 || sourceStart >= end) return 0;
  const n = end - sourceStart < room ? end - sourceStart : room;
  for (let i: i64 = 0; i < n; i++)
    target[(targetStart + i) as usize] = source[(sourceStart + i) as usize];
  return n;
}
// buf.swap16(), swap32() and swap64(): each group of size bytes reversed in place.
function __arrayBufferSwap(b: Mut<u8[]>, size: i64): void throws RangeError {
  const n = b.length as i64;
  if (n % size !== 0) {
    let e = new RangeError(
      "Buffer size must be a multiple of " + String(size * 8) + "-bits",
    );
    e.code = "ERR_INVALID_BUFFER_SIZE";
    throw e;
  }
  for (let at: i64 = 0; at < n; at += size) {
    for (let i: i64 = 0; i < size / 2; i++) {
      const x = b[(at + i) as usize];
      b[(at + i) as usize] = b[(at + size - 1 - i) as usize];
      b[(at + size - 1 - i) as usize] = x;
    }
  }
}
function __arrayBufferSwap16(b: Mut<u8[]>): void throws RangeError {
  __arrayBufferSwap(b, 2);
}
function __arrayBufferSwap32(b: Mut<u8[]>): void throws RangeError {
  __arrayBufferSwap(b, 4);
}
function __arrayBufferSwap64(b: Mut<u8[]>): void throws RangeError {
  __arrayBufferSwap(b, 8);
}
