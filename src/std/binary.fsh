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
  // How many values being read hold this one, which a derived Binary codec counts.
  depth: i64 = 0;
  // How many values that take no bytes have been read.
  empties: i64 = 0;
  constructor(at: i64, end: i64) {
    this.at = at;
    this.end = end;
  }
}

// Fails when the stack may not hold another value inside this one: a class of many fields can fill it
// well before the limit on nesting.
function __binRoom(at: Ref<BinaryCursor>): void throws BinaryError {
  if (__stackShort())
    throw new BinaryError(
      "the value at offset " +
        String(at.at) +
        " nests deeper than the stack holds",
    );
}

// Counts a value of a class with nothing to read, so that an array's length, which the bytes left
// don't bound then, can't ask for billions of them.
function __binEmpty(at: Mut<BinaryCursor>): void throws BinaryError {
  at.empties++;
  if (at.empties > 1048576)
    throw new BinaryError(
      "over 1048576 values that take no bytes, at offset " + String(at.at),
    );
}

// The offset of the next n bytes, which the cursor moves past.
function __binTake(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  n: i64,
): i64 throws BinaryError {
  const end = at.end < 0 ? (bytes.length as i64) : at.end;
  if (n > end - at.at)
    throw new BinaryError(
      "needs " +
        String(n) +
        " bytes at offset " +
        String(at.at) +
        ", but " +
        String(end - at.at) +
        " are left",
    );
  const start = at.at;
  at.at = start + n;
  return start;
}

function __binWriteUint(
  out: Mut<u8[]>,
  v: u64,
  size: i64,
  little: boolean,
): void {
  for (let i = 0; i < size; i++)
    out.push(((v >> ((8 * (little ? i : size - 1 - i)) as u64)) & 255) as u8);
}

function __binReadUint(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
  little: boolean,
): u64 throws BinaryError {
  const start = __binTake(bytes, at, size);
  let v: u64 = 0;
  for (let i = 0; i < size; i++)
    v =
      (v << 8) | (bytes[(start + (little ? size - 1 - i : i)) as usize] as u64);
  return v;
}

function __binWriteF64(out: Mut<u8[]>, value: f64, little: boolean): void {
  __binWriteUint(out, unsafe { (ptrOf(value) as Ptr<u64>).read() }, 8, little);
}

function __binReadF64(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  little: boolean,
): f64 throws BinaryError {
  const bits = __binReadUint(bytes, at, 8, little);
  return unsafe { (ptrOf(bits) as Ptr<f64>).read() };
}

function __binWriteF32(out: Mut<u8[]>, value: f32, little: boolean): void {
  __binWriteUint(
    out,
    unsafe { (ptrOf(value) as Ptr<u32>).read() } as u64,
    4,
    little,
  );
}

function __binReadF32(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  little: boolean,
): f32 throws BinaryError {
  const bits = __binReadUint(bytes, at, 4, little) as u32;
  return unsafe { (ptrOf(bits) as Ptr<f32>).read() };
}

function __binReadBool(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): boolean throws BinaryError {
  const v = __binReadUint(bytes, at, 1, false);
  if (v > 1)
    throw new BinaryError(
      "a boolean is 0 or 1, not " +
        String(v) +
        ", at offset " +
        String(at.at - 1),
    );
  return v === 1;
}

// A length as its prefix of size bytes, which must hold it.
function __binWriteLength(
  out: Mut<u8[]>,
  n: usize,
  size: i64,
  little: boolean,
): void {
  assert(
    size >= 8 || (n as u64) < (1 as u64) << ((8 * size) as u64),
    "BinaryError: a length of " +
      String(n) +
      " doesn't fit a " +
      String(size) +
      "-byte prefix",
  );
  __binWriteUint(out, n as u64, size, little);
}

function __binReadLength(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
  little: boolean,
): i64 throws BinaryError {
  return __binReadUint(bytes, at, size, little) as i64;
}

function __binWriteBytes(
  out: Mut<u8[]>,
  b: Ref<u8[]>,
  size: i64,
  little: boolean,
): void {
  __binWriteLength(out, b.length, size, little);
  for (const x of b) out.push(x);
}

function __binReadBytes(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
  little: boolean,
): u8[] throws BinaryError {
  const n = __binReadLength(bytes, at, size, little);
  const start = __binTake(bytes, at, n);
  return bytes.slice(start, start + n);
}

function __binWriteString(
  out: Mut<u8[]>,
  s: Ref<string>,
  size: i64,
  little: boolean,
): void {
  const b = new TextEncoder().encode(s);
  __binWriteBytes(out, b, size, little);
}

function __binReadString(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
  little: boolean,
): string throws BinaryError {
  const from = at.at;
  const b = __binReadBytes(bytes, at, size, little);
  const s = new TextDecoder().__decodeIn(b, false, true);
  if (s === null)
    throw new BinaryError(
      "the string at offset " + String(from) + " isn't UTF-8",
    );
  return s;
}

// Throws unless the cursor stopped at its end.
function __binDone(
  bytes: Ref<u8[]>,
  at: Ref<BinaryCursor>,
): void throws BinaryError {
  const end = at.end < 0 ? (bytes.length as i64) : at.end;
  if (at.at !== end)
    throw new BinaryError(
      String(end - at.at) + " bytes are left over at offset " + String(at.at),
    );
}

// out's payload after its first 4 bytes, framed by writing its length there.
function __binFramed(out: Mut<u8[]>): void {
  const n = (out.length - 4) as u64;
  assert(
    n < (1 as u64) << 32,
    "BinaryError: a frame of " +
      String(n) +
      " bytes doesn't fit its 4-byte length",
  );
  for (let i: usize = 0; i < 4; i++)
    out[i] = ((n >> ((8 * (3 - i)) as u64)) & 255) as u8;
}

// The length of the frame at the front of buffer, or -1 while it isn't all there.
function __binFrame(buffer: Ref<u8[]>, maxBytes: i64): i64 throws BinaryError {
  if (buffer.length < 4) return -1;
  let at = new BinaryCursor(0, -1);
  const n = __binReadUint(buffer, at, 4, false) as i64;
  if (n > maxBytes)
    throw new BinaryError(
      "a frame of " +
        String(n) +
        " bytes is over the limit of " +
        String(maxBytes),
    );
  return (buffer.length as i64) - 4 < n ? -1 : n;
}

// MessagePack and CBOR, which derived MessagePack and Cbor codecs read and write. Their decoders
// throw BinaryError too, and read an integer of any width as its sign and bits, which
// __packUnsigned and __packSigned then fit to the field.
type PackedInt = { negative: boolean; bits: u64 };

function __packUnsigned(
  n: Ref<PackedInt>,
  size: i64,
  from: i64,
): u64 throws BinaryError {
  if (n.negative || (size < 8 && n.bits >= (1 as u64) << ((8 * size) as u64)))
    throw new BinaryError(
      "the integer at offset " +
        String(from) +
        " doesn't fit a " +
        String(size) +
        "-byte unsigned field",
    );
  return n.bits;
}

function __packSigned(
  n: Ref<PackedInt>,
  size: i64,
  from: i64,
): i64 throws BinaryError {
  const v = n.bits as i64;
  const half = size < 8 ? (1 as i64) << (8 * size - 1) : 0;
  const fits = n.negative
    ? size === 8 || v >= -half
    : n.bits < (1 as u64) << 63 && (size === 8 || v < half);
  if (!fits)
    throw new BinaryError(
      "the integer at offset " +
        String(from) +
        " doesn't fit a " +
        String(size) +
        "-byte signed field",
    );
  return v;
}

function __packText(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  n: i64,
  from: i64,
): string throws BinaryError {
  const start = __binTake(bytes, at, n);
  const s = new TextDecoder().__decodeIn(
    bytes.slice(start, start + n),
    false,
    true,
  );
  if (s === null)
    throw new BinaryError(
      "the string at offset " + String(from) + " isn't UTF-8",
    );
  return s;
}

// Throws unless n items, each at least a byte, can follow.
function __packCount(
  bytes: Ref<u8[]>,
  at: Ref<BinaryCursor>,
  n: i64,
  from: i64,
): i64 throws BinaryError {
  const end = at.end < 0 ? (bytes.length as i64) : at.end;
  if (n > end - at.at)
    throw new BinaryError(
      "the " +
        String(n) +
        " items at offset " +
        String(from) +
        " can't fit the " +
        String(end - at.at) +
        " bytes left",
    );
  return n;
}

function __packWrong(what: string, from: i64): BinaryError {
  return new BinaryError("expected " + what + " at offset " + String(from));
}

// A value's first byte and the length or integer its header gives: size bytes after it.
function __mpWriteHead(
  out: Mut<u8[]>,
  n: u64,
  small: u64,
  smallBase: u64,
  codes: Ref<u8[]>,
): void {
  if (n < small) out.push((smallBase | n) as u8);
  else if (codes[0] !== 0 && n < 256) {
    out.push(codes[0]);
    __binWriteUint(out, n, 1, false);
  } else if (n < 65536) {
    out.push(codes[1]);
    __binWriteUint(out, n, 2, false);
  } else {
    out.push(codes[2]);
    __binWriteUint(out, n, 4, false);
  }
}

function __mpWriteUnsigned(out: Mut<u8[]>, v: u64): void {
  if (v < 128) out.push(v as u8);
  else if (v < 256) {
    out.push(0xcc);
    __binWriteUint(out, v, 1, false);
  } else if (v < 65536) {
    out.push(0xcd);
    __binWriteUint(out, v, 2, false);
  } else if (v < 4294967296) {
    out.push(0xce);
    __binWriteUint(out, v, 4, false);
  } else {
    out.push(0xcf);
    __binWriteUint(out, v, 8, false);
  }
}

function __mpWriteSigned(out: Mut<u8[]>, v: i64): void {
  if (v >= 0) __mpWriteUnsigned(out, v as u64);
  else if (v >= -32) out.push(((v as u64) & 255) as u8);
  else if (v >= -128) {
    out.push(0xd0);
    __binWriteUint(out, v as u64, 1, false);
  } else if (v >= -32768) {
    out.push(0xd1);
    __binWriteUint(out, v as u64, 2, false);
  } else if (v >= -2147483648) {
    out.push(0xd2);
    __binWriteUint(out, v as u64, 4, false);
  } else {
    out.push(0xd3);
    __binWriteUint(out, v as u64, 8, false);
  }
}

function __mpWriteF64(out: Mut<u8[]>, v: f64): void {
  out.push(0xcb);
  __binWriteF64(out, v, false);
}

function __mpWriteF32(out: Mut<u8[]>, v: f32): void {
  out.push(0xca);
  __binWriteF32(out, v, false);
}

function __mpWriteBool(out: Mut<u8[]>, v: boolean): void {
  out.push(v ? 0xc3 : 0xc2);
}

function __mpWriteString(out: Mut<u8[]>, s: Ref<string>): void {
  const b = new TextEncoder().encode(s);
  __mpWriteHead(out, b.length as u64, 32, 0xa0, [0xd9, 0xda, 0xdb]);
  for (const x of b) out.push(x);
}

function __mpWriteBytes(out: Mut<u8[]>, b: Ref<u8[]>): void {
  __mpWriteHead(out, b.length as u64, 0, 0, [0xc4, 0xc5, 0xc6]);
  for (const x of b) out.push(x);
}

function __mpWriteArray(out: Mut<u8[]>, n: usize): void {
  __mpWriteHead(out, n as u64, 16, 0x90, [0, 0xdc, 0xdd]);
}

function __mpWriteMap(out: Mut<u8[]>, n: usize): void {
  __mpWriteHead(out, n as u64, 16, 0x80, [0, 0xde, 0xdf]);
}

function __mpByte(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): u64 throws BinaryError {
  return __binReadUint(bytes, at, 1, false);
}

function __mpInt(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  b: u64,
  from: i64,
): PackedInt throws BinaryError {
  if (b < 0x80) return { negative: false, bits: b };
  if (b >= 0xe0) return { negative: true, bits: ((b as i64) - 256) as u64 };
  if (b >= 0xcc && b <= 0xcf)
    return {
      negative: false,
      bits: __binReadUint(bytes, at, 1 << ((b - 0xcc) as i64), false),
    };
  if (b >= 0xd0 && b <= 0xd3) {
    const size = 1 << ((b - 0xd0) as i64);
    const raw = __binReadUint(bytes, at, size, false);
    const shift = (64 - 8 * size) as u64;
    const v = ((raw << shift) as i64) >> (shift as i64);
    return { negative: v < 0, bits: v as u64 };
  }
  throw __packWrong("an integer", from);
}

function __mpReadUnsigned(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
): u64 throws BinaryError {
  const from = at.at;
  const b = __mpByte(bytes, at);
  const n = __mpInt(bytes, at, b, from);
  return __packUnsigned(n, size, from);
}

function __mpReadSigned(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
): i64 throws BinaryError {
  const from = at.at;
  const b = __mpByte(bytes, at);
  const n = __mpInt(bytes, at, b, from);
  return __packSigned(n, size, from);
}

function __mpReadF64(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): f64 throws BinaryError {
  const from = at.at;
  const b = __mpByte(bytes, at);
  if (b === 0xcb) return __binReadF64(bytes, at, false);
  if (b === 0xca) return __binReadF32(bytes, at, false) as f64;
  const n = __mpInt(bytes, at, b, from);
  return n.negative ? (n.bits as i64 as f64) : (n.bits as f64);
}

function __mpReadF32(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): f32 throws BinaryError {
  return __mpReadF64(bytes, at) as f32;
}

function __mpReadBool(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): boolean throws BinaryError {
  const from = at.at;
  const b = __mpByte(bytes, at);
  if (b !== 0xc2 && b !== 0xc3) throw __packWrong("a boolean", from);
  return b === 0xc3;
}

// The length a header gives, for a header of the given fixed range or one of the three codes
// whose lengths follow in 1, 2 and 4 bytes; a code of 0 has no form.
function __mpLength(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  what: string,
  fixBase: u64,
  fixCount: u64,
  codes: Ref<u64[]>,
): i64 throws BinaryError {
  const from = at.at;
  const b = __mpByte(bytes, at);
  if (fixCount > 0 && b >= fixBase && b < fixBase + fixCount)
    return (b - fixBase) as i64;
  for (let i: usize = 0; i < 3; i++) {
    if (codes[i] !== 0 && b === codes[i])
      return __binReadUint(bytes, at, 1 << (i as i64), false) as i64;
  }
  throw __packWrong(what, from);
}

function __mpReadString(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): string throws BinaryError {
  const from = at.at;
  const n = __mpLength(bytes, at, "a string", 0xa0, 32, [0xd9, 0xda, 0xdb]);
  return __packText(bytes, at, n, from);
}

function __mpReadBytes(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): u8[] throws BinaryError {
  const n = __mpLength(bytes, at, "binary data", 0, 0, [0xc4, 0xc5, 0xc6]);
  const start = __binTake(bytes, at, n);
  return bytes.slice(start, start + n);
}

function __mpReadArray(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): i64 throws BinaryError {
  const from = at.at;
  const n = __mpLength(bytes, at, "an array", 0x90, 16, [0, 0xdc, 0xdd]);
  return __packCount(bytes, at, n, from);
}

function __mpReadMap(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): i64 throws BinaryError {
  const from = at.at;
  const n = __mpLength(bytes, at, "a map", 0x80, 16, [0, 0xde, 0xdf]);
  return __packCount(bytes, at, n, from);
}

// Moves past one value of any type, under a nesting limit untrusted input can't blow the stack past.
function __mpSkip(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  depth: i64,
): void throws BinaryError {
  const from = at.at;
  if (depth > 512)
    throw new BinaryError(
      "the value at offset " + String(from) + " nests over 512 deep",
    );
  const b = __mpByte(bytes, at);
  let items: i64 = 0;
  if (b < 0x80 || b >= 0xe0 || b === 0xc0 || b === 0xc2 || b === 0xc3) return;
  if (b < 0x90) items = 2 * ((b - 0x80) as i64);
  else if (b < 0xa0) items = (b - 0x90) as i64;
  else if (b < 0xc0) __binTake(bytes, at, (b - 0xa0) as i64);
  else if (b >= 0xc4 && b <= 0xc9) {
    const n = __binReadUint(
      bytes,
      at,
      1 << (((b - 0xc4) % 3) as i64),
      false,
    ) as i64;
    __binTake(bytes, at, b >= 0xc7 ? n + 1 : n);
  } else if (b === 0xca || b === 0xcb) __binTake(bytes, at, b === 0xca ? 4 : 8);
  else if (b >= 0xcc && b <= 0xd3)
    __binTake(bytes, at, 1 << (((b - 0xcc) & 3) as i64));
  else if (b >= 0xd4 && b <= 0xd8)
    __binTake(bytes, at, (1 << ((b - 0xd4) as i64)) + 1);
  else if (b >= 0xd9 && b <= 0xdb) {
    const n = __binReadUint(bytes, at, 1 << ((b - 0xd9) as i64), false) as i64;
    __binTake(bytes, at, n);
  } else if (b >= 0xdc && b <= 0xdf) {
    const n = __binReadUint(bytes, at, (b & 1) === 0 ? 2 : 4, false) as i64;
    items = (b >= 0xde ? 2 : 1) * __packCount(bytes, at, n, from);
  } else
    throw new BinaryError(
      "0xc1 at offset " + String(from) + " is no MessagePack value",
    );
  for (let i: i64 = 0; i < items; i++) __mpSkip(bytes, at, depth + 1);
}

// A CBOR head: its major type and argument, the additional information kept to tell the
// floats and simple values apart.
type CborHead = { major: u64; info: u64; arg: u64 };

function __cborWriteHead(out: Mut<u8[]>, major: u64, n: u64): void {
  const m = major << 5;
  if (n < 24) out.push((m | n) as u8);
  else if (n < 256) {
    out.push((m | 24) as u8);
    __binWriteUint(out, n, 1, false);
  } else if (n < 65536) {
    out.push((m | 25) as u8);
    __binWriteUint(out, n, 2, false);
  } else if (n < 4294967296) {
    out.push((m | 26) as u8);
    __binWriteUint(out, n, 4, false);
  } else {
    out.push((m | 27) as u8);
    __binWriteUint(out, n, 8, false);
  }
}

function __cborWriteUnsigned(out: Mut<u8[]>, v: u64): void {
  __cborWriteHead(out, 0, v);
}

function __cborWriteSigned(out: Mut<u8[]>, v: i64): void {
  if (v >= 0) __cborWriteHead(out, 0, v as u64);
  else __cborWriteHead(out, 1, (-1 - v) as u64);
}

function __cborWriteF64(out: Mut<u8[]>, v: f64): void {
  out.push(0xfb);
  __binWriteF64(out, v, false);
}

function __cborWriteF32(out: Mut<u8[]>, v: f32): void {
  out.push(0xfa);
  __binWriteF32(out, v, false);
}

function __cborWriteBool(out: Mut<u8[]>, v: boolean): void {
  out.push(v ? 0xf5 : 0xf4);
}

function __cborWriteString(out: Mut<u8[]>, s: Ref<string>): void {
  const b = new TextEncoder().encode(s);
  __cborWriteHead(out, 3, b.length as u64);
  for (const x of b) out.push(x);
}

function __cborWriteBytes(out: Mut<u8[]>, b: Ref<u8[]>): void {
  __cborWriteHead(out, 2, b.length as u64);
  for (const x of b) out.push(x);
}

function __cborWriteArray(out: Mut<u8[]>, n: usize): void {
  __cborWriteHead(out, 4, n as u64);
}

function __cborWriteMap(out: Mut<u8[]>, n: usize): void {
  __cborWriteHead(out, 5, n as u64);
}

function __cborHead(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): CborHead throws BinaryError {
  const from = at.at;
  const b = __binReadUint(bytes, at, 1, false);
  const info = b & 31;
  if (info === 31)
    throw new BinaryError(
      "the CBOR item at offset " +
        String(from) +
        " has an indefinite length, which isn't read",
    );
  if (info >= 28)
    throw new BinaryError(
      "the CBOR item at offset " + String(from) + " is malformed",
    );
  const arg =
    info < 24
      ? info
      : __binReadUint(bytes, at, 1 << ((info - 24) as i64), false);
  return { major: b >> 5, info, arg };
}

function __cborInt(h: Ref<CborHead>, from: i64): PackedInt throws BinaryError {
  if (h.major === 0) return { negative: false, bits: h.arg };
  if (h.major !== 1) throw __packWrong("an integer", from);
  if (h.arg >= (1 as u64) << 63)
    throw new BinaryError(
      "the integer at offset " + String(from) + " is below any field's range",
    );
  return { negative: true, bits: (-1 - (h.arg as i64)) as u64 };
}

function __cborReadUnsigned(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
): u64 throws BinaryError {
  const from = at.at;
  const h = __cborHead(bytes, at);
  return __packUnsigned(__cborInt(h, from), size, from);
}

function __cborReadSigned(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  size: i64,
): i64 throws BinaryError {
  const from = at.at;
  const h = __cborHead(bytes, at);
  return __packSigned(__cborInt(h, from), size, from);
}

// A half-precision float's bits widened to a double's.
function __cborHalf(h: u64): f64 {
  const sign = (h >> 15) << 63;
  const e = (h >> 10) & 31;
  const m = h & 1023;
  if (e === 0) {
    const v = (m as f64) * 5.9604644775390625e-8;
    return sign !== 0 ? -v : v;
  }
  const bits = sign | ((e === 31 ? 2047 : e + 1008) << 52) | (m << 42);
  return unsafe { (ptrOf(bits) as Ptr<f64>).read() };
}

function __cborReadF64(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): f64 throws BinaryError {
  const from = at.at;
  const h = __cborHead(bytes, at);
  const raw = h.arg;
  if (h.major === 7 && h.info === 27)
    return unsafe { (ptrOf(raw) as Ptr<f64>).read() };
  if (h.major === 7 && h.info === 26) {
    const bits = h.arg as u32;
    return unsafe { (ptrOf(bits) as Ptr<f32>).read() } as f64;
  }
  if (h.major === 7 && h.info === 25) return __cborHalf(h.arg);
  const n = __cborInt(h, from);
  return n.negative ? (n.bits as i64 as f64) : (n.bits as f64);
}

function __cborReadF32(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): f32 throws BinaryError {
  return __cborReadF64(bytes, at) as f32;
}

function __cborReadBool(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): boolean throws BinaryError {
  const from = at.at;
  const h = __cborHead(bytes, at);
  if (h.major !== 7 || (h.info !== 20 && h.info !== 21))
    throw __packWrong("a boolean", from);
  return h.info === 21;
}

function __cborLength(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  major: u64,
  what: string,
): i64 throws BinaryError {
  const from = at.at;
  const h = __cborHead(bytes, at);
  if (h.major !== major) throw __packWrong(what, from);
  if (h.arg >= (1 as u64) << 62)
    throw new BinaryError(
      "the length at offset " + String(from) + " is too large",
    );
  return h.arg as i64;
}

function __cborReadString(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): string throws BinaryError {
  const from = at.at;
  const n = __cborLength(bytes, at, 3, "a text string");
  return __packText(bytes, at, n, from);
}

function __cborReadBytes(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): u8[] throws BinaryError {
  const n = __cborLength(bytes, at, 2, "a byte string");
  const start = __binTake(bytes, at, n);
  return bytes.slice(start, start + n);
}

function __cborReadArray(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): i64 throws BinaryError {
  const from = at.at;
  const n = __cborLength(bytes, at, 4, "an array");
  return __packCount(bytes, at, n, from);
}

function __cborReadMap(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
): i64 throws BinaryError {
  const from = at.at;
  const n = __cborLength(bytes, at, 5, "a map");
  return __packCount(bytes, at, n, from);
}

// Moves past one data item of any type, a tag with the item it tags, under a nesting limit.
function __cborSkip(
  bytes: Ref<u8[]>,
  at: Mut<BinaryCursor>,
  depth: i64,
): void throws BinaryError {
  const from = at.at;
  if (depth > 512)
    throw new BinaryError(
      "the item at offset " + String(from) + " nests over 512 deep",
    );
  const h = __cborHead(bytes, at);
  if (h.arg >= (1 as u64) << 62 && h.major >= 2 && h.major <= 5)
    throw new BinaryError(
      "the length at offset " + String(from) + " is too large",
    );
  let items: i64 = 0;
  if (h.major === 2 || h.major === 3) __binTake(bytes, at, h.arg as i64);
  else if (h.major === 4) items = __packCount(bytes, at, h.arg as i64, from);
  else if (h.major === 5)
    items = 2 * __packCount(bytes, at, h.arg as i64, from);
  else if (h.major === 6) items = 1;
  for (let i: i64 = 0; i < items; i++) __cborSkip(bytes, at, depth + 1);
}
