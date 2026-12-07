
// What a derived Binary codec's reads throw: a buffer too short, a byte no boolean has, text that
// isn't UTF-8, or bytes left over, each at its offset.
class BinaryError {
  name: string = "BinaryError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

// Where a derived decoder reads next, and where it must stop: -1 is the buffer's end.
class BinaryCursor {
  at: i64;
  end: i64;
  constructor(at: i64, end: i64) {
    this.at = at;
    this.end = end;
  }
}

// The offset of the next n bytes, which the cursor moves past.
function __binTake(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, n: i64): i64 throws BinaryError {
  const end = at.end < 0 ? (bytes.length as i64) : at.end;
  if (n > end - at.at) throw new BinaryError("needs " + String(n) + " bytes at offset " + String(at.at) + ", but " + String(end - at.at) + " are left");
  const start = at.at;
  at.at = start + n;
  return start;
}

function __binWriteUint(out: Mut<u8[]>, v: u64, size: i64, little: boolean): void {
  for (let i = 0; i < size; i++) out.push(((v >> ((8 * (little ? i : size - 1 - i)) as u64)) & 255) as u8);
}

function __binReadUint(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, size: i64, little: boolean): u64 throws BinaryError {
  const start = __binTake(bytes, at, size);
  let v: u64 = 0;
  for (let i = 0; i < size; i++) v = (v << 8) | (bytes[(start + (little ? size - 1 - i : i)) as usize] as u64);
  return v;
}

function __binWriteF64(out: Mut<u8[]>, value: f64, little: boolean): void {
  __binWriteUint(out, unsafe { (ptrOf(value) as Ptr<u64>).read() }, 8, little);
}

function __binReadF64(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, little: boolean): f64 throws BinaryError {
  const bits = __binReadUint(bytes, at, 8, little);
  return unsafe { (ptrOf(bits) as Ptr<f64>).read() };
}

function __binWriteF32(out: Mut<u8[]>, value: f32, little: boolean): void {
  __binWriteUint(out, unsafe { (ptrOf(value) as Ptr<u32>).read() } as u64, 4, little);
}

function __binReadF32(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, little: boolean): f32 throws BinaryError {
  const bits = __binReadUint(bytes, at, 4, little) as u32;
  return unsafe { (ptrOf(bits) as Ptr<f32>).read() };
}

function __binReadBool(bytes: Ref<u8[]>, at: Mut<BinaryCursor>): boolean throws BinaryError {
  const v = __binReadUint(bytes, at, 1, false);
  if (v > 1) throw new BinaryError("a boolean is 0 or 1, not " + String(v) + ", at offset " + String(at.at - 1));
  return v === 1;
}

// A length as its prefix of size bytes, which must hold it.
function __binWriteLength(out: Mut<u8[]>, n: usize, size: i64, little: boolean): void {
  assert(size >= 8 || (n as u64) < ((1 as u64) << ((8 * size) as u64)), "BinaryError: a length of " + String(n) + " doesn't fit a " + String(size) + "-byte prefix");
  __binWriteUint(out, n as u64, size, little);
}

function __binReadLength(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, size: i64, little: boolean): i64 throws BinaryError {
  return __binReadUint(bytes, at, size, little) as i64;
}

function __binWriteBytes(out: Mut<u8[]>, b: Ref<u8[]>, size: i64, little: boolean): void {
  __binWriteLength(out, b.length, size, little);
  for (const x of b) out.push(x);
}

function __binReadBytes(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, size: i64, little: boolean): u8[] throws BinaryError {
  const n = __binReadLength(bytes, at, size, little);
  const start = __binTake(bytes, at, n);
  return bytes.slice(start, start + n);
}

function __binWriteString(out: Mut<u8[]>, s: Ref<string>, size: i64, little: boolean): void {
  const b = new TextEncoder().encode(s);
  __binWriteBytes(out, b, size, little);
}

function __binReadString(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, size: i64, little: boolean): string throws BinaryError {
  const from = at.at;
  const b = __binReadBytes(bytes, at, size, little);
  const s = new TextDecoder().__decodeIn(b, false, true);
  if (s === null) throw new BinaryError("the string at offset " + String(from) + " isn't UTF-8");
  return s;
}

// Throws unless the cursor stopped at its end.
function __binDone(bytes: Ref<u8[]>, at: Ref<BinaryCursor>): void throws BinaryError {
  const end = at.end < 0 ? (bytes.length as i64) : at.end;
  if (at.at !== end) throw new BinaryError(String(end - at.at) + " bytes are left over at offset " + String(at.at));
}

// out's payload after its first 4 bytes, framed by writing its length there.
function __binFramed(out: Mut<u8[]>): void {
  const n = (out.length - 4) as u64;
  assert(n < (1 as u64) << 32, "BinaryError: a frame of " + String(n) + " bytes doesn't fit its 4-byte length");
  for (let i: usize = 0; i < 4; i++) out[i] = ((n >> ((8 * (3 - i)) as u64)) & 255) as u8;
}

// The length of the frame at the front of buffer, or -1 while it isn't all there.
function __binFrame(buffer: Ref<u8[]>, maxBytes: i64): i64 throws BinaryError {
  if (buffer.length < 4) return -1;
  let at = new BinaryCursor(0, -1);
  const n = __binReadUint(buffer, at, 4, false) as i64;
  if (n > maxBytes) throw new BinaryError("a frame of " + String(n) + " bytes is over the limit of " + String(maxBytes));
  return (buffer.length as i64) - 4 < n ? -1 : n;
}
