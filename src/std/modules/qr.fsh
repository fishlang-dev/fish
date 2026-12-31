import { Image, ImageError } from "std:image";

export type QrLevel = "L" | "M" | "Q" | "H";

export type QrOptions = {
  level?: QrLevel;
  margin?: i64;
  scale?: i64;
  dark?: string;
  light?: string;
};

// Thrown when the input exceeds QR Code version 40 capacity or rendering options are invalid.
export class QrError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "QrError";
  }
}

// ISO/IEC 18004 Table 9: EC codewords per block, indexed by level (0=L, 1=M, 2=Q, 3=H) and
// version - 1 (0..39).
const __EC_PER_BLOCK: i64[][] = [
  // L
  [
    7, 10, 15, 20, 26, 18, 20, 24, 30, 18,
    20, 24, 26, 30, 22, 24, 28, 30, 28, 28,
    28, 28, 30, 30, 26, 28, 30, 30, 30, 30,
    30, 30, 30, 30, 30, 30, 30, 30, 30, 30,
  ],
  // M
  [
    10, 16, 26, 18, 24, 16, 18, 22, 22, 26,
    30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
    26, 28, 28, 28, 28, 28, 28, 28, 28, 28,
    28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
  ],
  // Q
  [
    13, 22, 18, 26, 18, 24, 18, 22, 20, 24,
    28, 26, 24, 20, 30, 24, 28, 28, 26, 30,
    28, 30, 30, 30, 30, 28, 30, 30, 30, 30,
    30, 30, 30, 30, 30, 30, 30, 30, 30, 30,
  ],
  // H
  [
    17, 28, 22, 16, 22, 28, 26, 26, 24, 28,
    24, 28, 22, 24, 24, 30, 28, 28, 26, 28,
    30, 24, 30, 30, 30, 30, 30, 30, 30, 30,
    30, 30, 30, 30, 30, 30, 30, 30, 30, 30,
  ],
];

// ISO/IEC 18004 Table 9: number of error correction blocks, indexed by level and version - 1.
const __NUM_EC_BLOCKS: i64[][] = [
  // L
  [
    1, 1, 1, 1, 1, 2, 2, 2, 2, 4,
    4, 4, 4, 4, 6, 6, 6, 6, 7, 8,
    8, 9, 9, 10, 12, 12, 12, 13, 14, 15,
    16, 17, 18, 19, 19, 20, 21, 22, 24, 25,
  ],
  // M
  [
    1, 1, 1, 2, 2, 4, 4, 4, 5, 5,
    5, 8, 9, 9, 10, 10, 11, 13, 14, 16,
    17, 17, 18, 20, 21, 23, 25, 26, 28, 29,
    31, 33, 35, 37, 38, 40, 43, 45, 47, 49,
  ],
  // Q
  [
    1, 1, 2, 2, 4, 4, 6, 6, 8, 8,
    8, 10, 12, 16, 12, 17, 16, 18, 21, 20,
    23, 23, 25, 27, 29, 34, 34, 35, 38, 40,
    43, 45, 48, 51, 53, 56, 59, 62, 65, 68,
  ],
  // H
  [
    1, 1, 2, 4, 4, 4, 5, 6, 8, 8,
    11, 11, 16, 16, 18, 16, 19, 21, 25, 25,
    25, 34, 30, 32, 35, 37, 40, 42, 45, 48,
    51, 54, 57, 60, 63, 66, 70, 74, 77, 81,
  ],
];

function __levelIndex(level: QrLevel): i64 {
  if (level === "L") return 0;
  if (level === "M") return 1;
  if (level === "Q") return 2;
  return 3;
}

// ISO/IEC 18004 Table 12: format info error correction level indicator bits.
function __formatLevelBits(level: QrLevel): i64 {
  if (level === "L") return 1;
  if (level === "M") return 0;
  if (level === "Q") return 3;
  return 2;
}

// Total raw data + EC modules (bits) available in a QR symbol of the given version (1..40).
function __rawDataModules(version: i64): i64 {
  let result: i64 = (16 * version + 128) * version + 64;
  if (version >= 2) {
    const numAlign = version / 7 + 2;
    result -= (25 * numAlign - 10) * numAlign - 55;
    if (version >= 7) result -= 36;
  }
  return result;
}

function __dataCodewords(version: i64, levelIdx: i64): i64 {
  const total = __rawDataModules(version) >> 3;
  const ecPer = __EC_PER_BLOCK[levelIdx as usize]![(version - 1) as usize]!;
  const blocks = __NUM_EC_BLOCKS[levelIdx as usize]![(version - 1) as usize]!;
  return total - ecPer * blocks;
}

function __byteCapacity(version: i64, levelIdx: i64): i64 {
  const dataBits = __dataCodewords(version, levelIdx) * 8;
  const countBits: i64 = version <= 9 ? 8 : 16;
  return (dataBits - 4 - countBits) / 8;
}

// Alignment pattern center coordinates along one axis for version 1..40.
function __alignmentPositions(version: i64): i64[] {
  if (version === 1) return [];
  const numAlign = version / 7 + 2;
  const step: i64 =
    version === 32
      ? 26
      : ((version * 4 + numAlign * 2 + 1) / (numAlign * 2 - 2)) * 2;
  let result: i64[] = new Array(numAlign).fill(0);
  result[0] = 6;
  let pos = version * 4 + 10;
  for (let i = numAlign - 1; i >= 1; i--) {
    result[i as usize] = pos;
    pos -= step;
  }
  return result;
}

// Multiplication in GF(2^8) modulo x^8 + x^4 + x^3 + x^2 + 1 (0x11d).
function __gfMul(x: i64, y: i64): i64 {
  let z: i64 = 0;
  for (let i: i64 = 7; i >= 0; i--) {
    z = (z << 1) ^ ((z >> 7) * 0x11d);
    z ^= ((y >> i) & 1) * x;
  }
  return z;
}

// Reed-Solomon generator polynomial coefficients of degree `degree` (excluding leading 1).
function __rsDivisor(degree: i64): u8[] {
  let result: u8[] = new Array(degree).fill(0 as u8);
  result[(degree - 1) as usize] = 1 as u8;
  let root: i64 = 1;
  for (let i: i64 = 0; i < degree; i++) {
    for (let j: i64 = 0; j < degree; j++) {
      let c = __gfMul(result[j as usize]! as i64, root);
      if (j + 1 < degree) c ^= result[(j + 1) as usize]! as i64;
      result[j as usize] = c as u8;
    }
    root = __gfMul(root, 2);
  }
  return result;
}

// Reed-Solomon remainder of `data` divided by generator `divisor`.
function __rsRemainder(data: Ref<u8[]>, divisor: Ref<u8[]>): u8[] {
  const deg = divisor.length as i64;
  let rem: u8[] = new Array(deg).fill(0 as u8);
  for (let i: i64 = 0; i < (data.length as i64); i++) {
    const factor = (data[i as usize]! as i64) ^ (rem[0]! as i64);
    for (let j: i64 = 0; j + 1 < deg; j++) {
      rem[j as usize] = rem[(j + 1) as usize]!;
    }
    rem[(deg - 1) as usize] = 0 as u8;
    for (let j: i64 = 0; j < deg; j++) {
      rem[j as usize] =
        ((rem[j as usize]! as i64) ^
          __gfMul(divisor[j as usize]! as i64, factor)) as u8;
    }
  }
  return rem;
}

function __appendBits(
  val: i64,
  len: i64,
  out: Mut<u8[]>,
  bitCount: Mut<i64[]>,
): void {
  for (let i = len - 1; i >= 0; i--) {
    const b = (val >> i) & 1;
    const idx = bitCount[0]!;
    const byteIdx = idx >> 3;
    if ((byteIdx as usize) >= out.length) out.push(0 as u8);
    if (b !== 0) {
      out[byteIdx as usize] =
        ((out[byteIdx as usize]! as i64) | (1 << (7 - (idx & 7)))) as u8;
    }
    bitCount[0] = idx + 1;
  }
}

// Encode payload bytes into padded data codewords, then add EC and interleave blocks.
function __buildCodewords(
  payload: Ref<u8[]>,
  version: i64,
  levelIdx: i64,
): u8[] {
  const dataCapacity = __dataCodewords(version, levelIdx);
  const dataBits = dataCapacity * 8;
  let data: u8[] = [];
  let bitCount: i64[] = [0];

  // Byte mode indicator (0100) + character count indicator (8 or 16 bits).
  __appendBits(4, 4, data, bitCount);
  __appendBits(payload.length as i64, version <= 9 ? 8 : 16, data, bitCount);
  for (let i: i64 = 0; i < (payload.length as i64); i++) {
    __appendBits(payload[i as usize]! as i64, 8, data, bitCount);
  }

  // Terminator (up to 4 zero bits) and byte alignment padding.
  const term = dataBits - bitCount[0]!;
  __appendBits(0, term < 4 ? term : 4, data, bitCount);
  const remBits = (8 - (bitCount[0]! & 7)) & 7;
  if (remBits > 0) __appendBits(0, remBits, data, bitCount);

  // Pad codewords alternating 0xEC and 0x11.
  let padByte: i64 = 0xec;
  while ((data.length as i64) < dataCapacity) {
    data.push(padByte as u8);
    padByte = padByte === 0xec ? 0x11 : 0xec;
  }

  const totalCodewords = __rawDataModules(version) >> 3;
  const numBlocks = __NUM_EC_BLOCKS[levelIdx as usize]![(version - 1) as usize]!;
  const ecLen = __EC_PER_BLOCK[levelIdx as usize]![(version - 1) as usize]!;
  const numLongBlocks = totalCodewords % numBlocks;
  const numShortBlocks = numBlocks - numLongBlocks;
  const shortBlockLen = totalCodewords / numBlocks;
  const shortDataLen = shortBlockLen - ecLen;
  const longDataLen = shortDataLen + 1;

  const divisor = __rsDivisor(ecLen);
  let dataBlocks: u8[][] = [];
  let ecBlocks: u8[][] = [];
  let offset: i64 = 0;

  for (let b: i64 = 0; b < numBlocks; b++) {
    const len = b < numShortBlocks ? shortDataLen : longDataLen;
    let block: u8[] = new Array(len).fill(0 as u8);
    for (let i: i64 = 0; i < len; i++) {
      block[i as usize] = data[(offset + i) as usize]!;
    }
    offset += len;
    const ec = __rsRemainder(block, divisor);
    dataBlocks.push(block);
    ecBlocks.push(ec);
  }

  // Interleave data codewords, then EC codewords.
  let result: u8[] = [];
  result.reserve(totalCodewords);
  for (let i: i64 = 0; i < longDataLen; i++) {
    for (let b: i64 = 0; b < numBlocks; b++) {
      if (i < (dataBlocks[b as usize]!.length as i64)) {
        result.push(dataBlocks[b as usize]![i as usize]!);
      }
    }
  }
  for (let i: i64 = 0; i < ecLen; i++) {
    for (let b: i64 = 0; b < numBlocks; b++) {
      result.push(ecBlocks[b as usize]![i as usize]!);
    }
  }
  return result;
}

function __setFunc(
  modules: Mut<u8[]>,
  isFunc: Mut<u8[]>,
  size: i64,
  x: i64,
  y: i64,
  dark: boolean,
): void {
  const idx = (y * size + x) as usize;
  modules[idx] = dark ? (1 as u8) : (0 as u8);
  isFunc[idx] = 1 as u8;
}

function __drawFinder(
  modules: Mut<u8[]>,
  isFunc: Mut<u8[]>,
  size: i64,
  cx: i64,
  cy: i64,
): void {
  for (let dy: i64 = -4; dy <= 4; dy++) {
    for (let dx: i64 = -4; dx <= 4; dx++) {
      const xx = cx + dx;
      const yy = cy + dy;
      if (xx >= 0 && xx < size && yy >= 0 && yy < size) {
        const ax = dx < 0 ? -dx : dx;
        const ay = dy < 0 ? -dy : dy;
        const dist = ax > ay ? ax : ay;
        __setFunc(modules, isFunc, size, xx, yy, dist !== 2 && dist !== 4);
      }
    }
  }
}

function __drawAlignment(
  modules: Mut<u8[]>,
  isFunc: Mut<u8[]>,
  size: i64,
  cx: i64,
  cy: i64,
): void {
  for (let dy: i64 = -2; dy <= 2; dy++) {
    for (let dx: i64 = -2; dx <= 2; dx++) {
      const ax = dx < 0 ? -dx : dx;
      const ay = dy < 0 ? -dy : dy;
      const dist = ax > ay ? ax : ay;
      __setFunc(modules, isFunc, size, cx + dx, cy + dy, dist !== 1);
    }
  }
}

function __drawFormatBits(
  modules: Mut<u8[]>,
  isFunc: Mut<u8[]>,
  size: i64,
  level: QrLevel,
  mask: i64,
): void {
  const data = (__formatLevelBits(level) << 3) | mask;
  let rem = data;
  for (let i: i64 = 0; i < 10; i++) {
    rem = (rem << 1) ^ ((rem >> 9) * 0x537);
  }
  const bits = ((data << 10) | rem) ^ 0x5412;

  for (let i: i64 = 0; i <= 5; i++) {
    __setFunc(modules, isFunc, size, 8, i, ((bits >> i) & 1) !== 0);
  }
  __setFunc(modules, isFunc, size, 8, 7, ((bits >> 6) & 1) !== 0);
  __setFunc(modules, isFunc, size, 8, 8, ((bits >> 7) & 1) !== 0);
  __setFunc(modules, isFunc, size, 7, 8, ((bits >> 8) & 1) !== 0);
  for (let i: i64 = 9; i < 15; i++) {
    __setFunc(modules, isFunc, size, 14 - i, 8, ((bits >> i) & 1) !== 0);
  }

  for (let i: i64 = 0; i < 8; i++) {
    __setFunc(modules, isFunc, size, size - 1 - i, 8, ((bits >> i) & 1) !== 0);
  }
  for (let i: i64 = 8; i < 15; i++) {
    __setFunc(modules, isFunc, size, 8, size - 15 + i, ((bits >> i) & 1) !== 0);
  }
  // Fixed dark module.
  __setFunc(modules, isFunc, size, 8, size - 8, true);
}

function __drawVersionBits(
  modules: Mut<u8[]>,
  isFunc: Mut<u8[]>,
  size: i64,
  version: i64,
): void {
  if (version < 7) return;
  let rem = version;
  for (let i: i64 = 0; i < 12; i++) {
    rem = (rem << 1) ^ ((rem >> 11) * 0x1f25);
  }
  const bits = (version << 12) | rem;
  for (let i: i64 = 0; i < 18; i++) {
    const dark = ((bits >> i) & 1) !== 0;
    const a = size - 11 + (i % 3);
    const b = i / 3;
    __setFunc(modules, isFunc, size, a, b, dark);
    __setFunc(modules, isFunc, size, b, a, dark);
  }
}

function __drawFunctionPatterns(
  modules: Mut<u8[]>,
  isFunc: Mut<u8[]>,
  size: i64,
  version: i64,
  level: QrLevel,
): void {
  // Timing patterns.
  for (let i: i64 = 0; i < size; i++) {
    __setFunc(modules, isFunc, size, 6, i, (i & 1) === 0);
    __setFunc(modules, isFunc, size, i, 6, (i & 1) === 0);
  }

  // Three finder patterns with separators.
  __drawFinder(modules, isFunc, size, 3, 3);
  __drawFinder(modules, isFunc, size, size - 4, 3);
  __drawFinder(modules, isFunc, size, 3, size - 4);

  // Alignment patterns.
  const align = __alignmentPositions(version);
  const numAlign = align.length as i64;
  for (let i: i64 = 0; i < numAlign; i++) {
    for (let j: i64 = 0; j < numAlign; j++) {
      if (
        !(
          (i === 0 && j === 0) ||
          (i === 0 && j === numAlign - 1) ||
          (i === numAlign - 1 && j === 0)
        )
      ) {
        __drawAlignment(
          modules,
          isFunc,
          size,
          align[i as usize]!,
          align[j as usize]!,
        );
      }
    }
  }

  // Reserve format info (placeholder mask 0) and draw version info.
  __drawFormatBits(modules, isFunc, size, level, 0);
  __drawVersionBits(modules, isFunc, size, version);
}

function __drawCodewords(
  modules: Mut<u8[]>,
  isFunc: Ref<u8[]>,
  size: i64,
  codewords: Ref<u8[]>,
): void {
  let bitIdx: i64 = 0;
  const totalBits = (codewords.length as i64) * 8;
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let vert: i64 = 0; vert < size; vert++) {
      for (let j: i64 = 0; j < 2; j++) {
        const x = right - j;
        const upward = ((right + 1) & 2) === 0;
        const y = upward ? size - 1 - vert : vert;
        const idx = (y * size + x) as usize;
        if (isFunc[idx]! === 0 && bitIdx < totalBits) {
          const byteVal = codewords[(bitIdx >> 3) as usize]! as i64;
          const bit = (byteVal >> (7 - (bitIdx & 7))) & 1;
          modules[idx] = bit as u8;
          bitIdx += 1;
        }
      }
    }
  }
}

function __maskBit(mask: i64, x: i64, y: i64): boolean {
  if (mask === 0) return ((x + y) & 1) === 0;
  if (mask === 1) return (y & 1) === 0;
  if (mask === 2) return x % 3 === 0;
  if (mask === 3) return (x + y) % 3 === 0;
  if (mask === 4) return ((y / 2 + x / 3) & 1) === 0;
  if (mask === 5) return (x * y) % 2 + (x * y) % 3 === 0;
  if (mask === 6) return (((x * y) % 2 + (x * y) % 3) & 1) === 0;
  return (((x + y) % 2 + (x * y) % 3) & 1) === 0;
}

function __applyMask(
  modules: Mut<u8[]>,
  isFunc: Ref<u8[]>,
  size: i64,
  mask: i64,
): void {
  for (let y: i64 = 0; y < size; y++) {
    for (let x: i64 = 0; x < size; x++) {
      const idx = (y * size + x) as usize;
      if (isFunc[idx]! === 0 && __maskBit(mask, x, y)) {
        modules[idx] = ((modules[idx]! as i64) ^ 1) as u8;
      }
    }
  }
}

// ISO/IEC 18004 Section 7.8.3.1: evaluate the 4 mask penalty rules.
function __penaltyScore(modules: Ref<u8[]>, size: i64): i64 {
  let penalty: i64 = 0;

  // Rule 1 (adjacent same-color runs >= 5) and Rule 3 (finder-like 1:1:3:1:1 with 4 light).
  // Rows:
  for (let y: i64 = 0; y < size; y++) {
    let runColor: i64 = -1;
    let runLen: i64 = 0;
    let bits: i64 = 0;
    for (let x: i64 = 0; x < size; x++) {
      const c = modules[(y * size + x) as usize]! as i64;
      if (c === runColor) {
        runLen += 1;
        if (runLen === 5) penalty += 3;
        else if (runLen > 5) penalty += 1;
      } else {
        runColor = c;
        runLen = 1;
      }
      bits = ((bits << 1) | c) & 0x7ff;
      if (x >= 10 && (bits === 0x5d0 || bits === 0x05d)) {
        penalty += 40;
      }
    }
  }

  // Columns:
  for (let x: i64 = 0; x < size; x++) {
    let runColor: i64 = -1;
    let runLen: i64 = 0;
    let bits: i64 = 0;
    for (let y: i64 = 0; y < size; y++) {
      const c = modules[(y * size + x) as usize]! as i64;
      if (c === runColor) {
        runLen += 1;
        if (runLen === 5) penalty += 3;
        else if (runLen > 5) penalty += 1;
      } else {
        runColor = c;
        runLen = 1;
      }
      bits = ((bits << 1) | c) & 0x7ff;
      if (y >= 10 && (bits === 0x5d0 || bits === 0x05d)) {
        penalty += 40;
      }
    }
  }

  // Rule 2: 2x2 blocks of same color.
  for (let y: i64 = 0; y + 1 < size; y++) {
    for (let x: i64 = 0; x + 1 < size; x++) {
      const c = modules[(y * size + x) as usize]!;
      if (
        c === modules[(y * size + x + 1) as usize]! &&
        c === modules[((y + 1) * size + x) as usize]! &&
        c === modules[((y + 1) * size + x + 1) as usize]!
      ) {
        penalty += 3;
      }
    }
  }

  // Rule 4: proportion of dark modules away from 50% in 5% steps.
  let dark: i64 = 0;
  const total = size * size;
  for (let i: i64 = 0; i < total; i++) {
    if (modules[i as usize]! !== 0) dark += 1;
  }
  const diff = dark * 20 - total * 10;
  const absDiff = diff < 0 ? -diff : diff;
  penalty += (absDiff / total) * 10;

  return penalty;
}

function __escapeXmlAttr(s: string): string {
  let out = "";
  for (const ch of s) {
    if (ch === "&") out += "&amp;";
    else if (ch === '"') out += "&quot;";
    else if (ch === "'") out += "&#39;";
    else if (ch === "<") out += "&lt;";
    else if (ch === ">") out += "&gt;";
    else out += ch;
  }
  return out;
}

function __validateSvgColor(color: string, label: string): string throws QrError {
  if (color.length === 0) {
    throw new QrError("QR " + label + " color must not be empty");
  }
  for (const b of new TextEncoder().encode(color)) {
    if ((b as i64) < 0x20 || (b as i64) === 0x7f) {
      throw new QrError("QR " + label + " color contains control characters");
    }
  }
  return __escapeXmlAttr(color);
}

function __hexDigit(b: i64): i64 {
  if (b >= 0x30 && b <= 0x39) return b - 0x30;
  if (b >= 0x41 && b <= 0x46) return b - 0x41 + 10;
  if (b >= 0x61 && b <= 0x66) return b - 0x61 + 10;
  return -1;
}

function __parseHexByte(a: i64, b: i64): i64 {
  const hi = __hexDigit(a);
  const lo = __hexDigit(b);
  if (hi < 0 || lo < 0) return -1;
  return (hi << 4) | lo;
}

function __parseRgba(color: string, label: string): u8[] throws QrError {
  const lower = color.trim().toLowerCase();
  if (lower === "black") return [0 as u8, 0 as u8, 0 as u8, 255 as u8];
  if (lower === "white") return [255 as u8, 255 as u8, 255 as u8, 255 as u8];
  if (lower === "transparent") return [0 as u8, 0 as u8, 0 as u8, 0 as u8];
  const bytes = new TextEncoder().encode(lower);
  const n = bytes.length as i64;
  if (n > 0 && bytes[0]! === 0x23) {
    if (n === 4 || n === 5) {
      const r = __hexDigit(bytes[1]! as i64);
      const g = __hexDigit(bytes[2]! as i64);
      const b = __hexDigit(bytes[3]! as i64);
      const a = n === 5 ? __hexDigit(bytes[4]! as i64) : 15;
      if (r >= 0 && g >= 0 && b >= 0 && a >= 0) {
        return [
          ((r << 4) | r) as u8,
          ((g << 4) | g) as u8,
          ((b << 4) | b) as u8,
          ((a << 4) | a) as u8,
        ];
      }
    } else if (n === 7 || n === 9) {
      const r = __parseHexByte(bytes[1]! as i64, bytes[2]! as i64);
      const g = __parseHexByte(bytes[3]! as i64, bytes[4]! as i64);
      const b = __parseHexByte(bytes[5]! as i64, bytes[6]! as i64);
      const a =
        n === 9 ? __parseHexByte(bytes[7]! as i64, bytes[8]! as i64) : 255;
      if (r >= 0 && g >= 0 && b >= 0 && a >= 0) {
        return [r as u8, g as u8, b as u8, a as u8];
      }
    }
  }
  throw new QrError(
    "QR " +
      label +
      " color for PNG must be a hex color (#RGB, #RGBA, #RRGGBB, #RRGGBBAA), 'black', 'white', or 'transparent'",
  );
}

// An encoded QR Code Model 2 symbol.
export class QrCode {
  readonly version: i64;
  readonly size: i64;
  readonly level: QrLevel;
  readonly modules: u8[];

  constructor(version: i64, size: i64, level: QrLevel, modules: u8[]) {
    this.version = version;
    this.size = size;
    this.level = level;
    this.modules = modules;
  }

  // Whether the module at (x, y) is dark; false outside the symbol bounds.
  get(x: i64, y: i64): boolean {
    if (x < 0 || y < 0 || x >= this.size || y >= this.size) return false;
    return this.modules[(y * this.size + x) as usize]! !== 0;
  }
}

// Encode UTF-8 text into the smallest ISO/IEC 18004 QR Code Model 2 symbol (versions 1..40)
// that fits at the chosen error correction level ("M" by default).
export function encode(
  text: string,
  level: QrLevel = "M",
): QrCode throws QrError {
  const payload = new TextEncoder().encode(text);
  const byteLen = payload.length as i64;
  const levelIdx = __levelIndex(level);

  let version: i64 = 0;
  for (let v: i64 = 1; v <= 40; v++) {
    if (byteLen <= __byteCapacity(v, levelIdx)) {
      version = v;
      break;
    }
  }
  if (version === 0) {
    const maxCap = __byteCapacity(40, levelIdx);
    throw new QrError(
      "QR payload of " +
        String(byteLen) +
        " bytes exceeds version 40 capacity (" +
        String(maxCap) +
        " bytes) at error correction level " +
        level,
    );
  }

  const size = version * 4 + 17;
  let modules: u8[] = new Array(size * size).fill(0 as u8);
  let isFunc: u8[] = new Array(size * size).fill(0 as u8);

  __drawFunctionPatterns(modules, isFunc, size, version, level);
  const codewords = __buildCodewords(payload, version, levelIdx);
  __drawCodewords(modules, isFunc, size, codewords);

  // Evaluate all 8 mask patterns and keep the one with the lowest penalty score.
  let bestMask: i64 = 0;
  let bestPenalty: i64 = 9223372036854775807;
  for (let mask: i64 = 0; mask < 8; mask++) {
    __applyMask(modules, isFunc, size, mask);
    __drawFormatBits(modules, isFunc, size, level, mask);
    const score = __penaltyScore(modules, size);
    if (score < bestPenalty) {
      bestPenalty = score;
      bestMask = mask;
    }
    // XOR is its own inverse, restoring unmasked data modules for the next trial.
    __applyMask(modules, isFunc, size, mask);
  }

  __applyMask(modules, isFunc, size, bestMask);
  __drawFormatBits(modules, isFunc, size, level, bestMask);

  return new QrCode(version, size, level, modules);
}

const __MAX_MARGIN: i64 = 256;
const __MAX_SCALE: i64 = 1024;

function __validateRenderBounds(margin: i64, scale: i64): void throws QrError {
  if (margin < 0 || margin > __MAX_MARGIN) {
    throw new QrError(
      "QR margin must be between 0 and " +
        String(__MAX_MARGIN) +
        ", not " +
        String(margin),
    );
  }
  if (scale <= 0 || scale > __MAX_SCALE) {
    throw new QrError(
      "QR scale must be between 1 and " +
        String(__MAX_SCALE) +
        ", not " +
        String(scale),
    );
  }
}

// Render text as a self-contained SVG QR code.
export function toSvg(
  text: string,
  options: QrOptions = {},
): string throws QrError {
  const level = options.level ?? "M";
  const margin = options.margin ?? 4;
  const scale = options.scale ?? 1;
  __validateRenderBounds(margin, scale);
  const dark = __validateSvgColor(options.dark ?? "#000000", "dark");
  const light = __validateSvgColor(options.light ?? "#ffffff", "light");

  const qr = encode(text, level);
  const total = qr.size + margin * 2;
  const px = total * scale;

  let pathParts: string[] = [];
  for (let y: i64 = 0; y < qr.size; y++) {
    let x: i64 = 0;
    while (x < qr.size) {
      if (qr.get(x, y)) {
        const start = x;
        while (x < qr.size && qr.get(x, y)) x += 1;
        const run = x - start;
        pathParts.push(
          "M" +
            String(start + margin) +
            " " +
            String(y + margin) +
            "h" +
            String(run) +
            "v1h-" +
            String(run) +
            "z",
        );
      } else {
        x += 1;
      }
    }
  }

  return (
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' +
    String(total) +
    " " +
    String(total) +
    '" width="' +
    String(px) +
    '" height="' +
    String(px) +
    '" shape-rendering="crispEdges"><rect width="100%" height="100%" fill="' +
    light +
    '"/><path fill="' +
    dark +
    '" d="' +
    pathParts.join("") +
    '"/></svg>'
  );
}

// Render text as a PNG QR code via std:image.
export function toPng(
  text: string,
  options: QrOptions = {},
): u8[] throws QrError | ImageError {
  const level = options.level ?? "M";
  const margin = options.margin ?? 4;
  const scale = options.scale ?? 4;
  __validateRenderBounds(margin, scale);
  const dark = __parseRgba(options.dark ?? "#000000", "dark");
  const light = __parseRgba(options.light ?? "#ffffff", "light");

  const qr = encode(text, level);
  const total = qr.size + margin * 2;
  if (total > 16384 / scale) {
    throw new QrError(
      "QR PNG dimensions (" +
        String(total) +
        " modules at scale " +
        String(scale) +
        ") exceed maximum image size",
    );
  }
  const dim = total * scale;
  let pixels: u8[] = new Array(dim * dim * 4).fill(0 as u8);

  const lr = light[0]!;
  const lg = light[1]!;
  const lb = light[2]!;
  const la = light[3]!;
  const dr = dark[0]!;
  const dg = dark[1]!;
  const db = dark[2]!;
  const da = dark[3]!;

  for (let i: i64 = 0; i < dim * dim; i++) {
    const off = (i * 4) as usize;
    pixels[off] = lr;
    pixels[off + 1] = lg;
    pixels[off + 2] = lb;
    pixels[off + 3] = la;
  }

  for (let my: i64 = 0; my < qr.size; my++) {
    for (let mx: i64 = 0; mx < qr.size; mx++) {
      if (!qr.get(mx, my)) continue;
      const py0 = (my + margin) * scale;
      const px0 = (mx + margin) * scale;
      for (let dy: i64 = 0; dy < scale; dy++) {
        const rowOff = (py0 + dy) * dim;
        for (let dx: i64 = 0; dx < scale; dx++) {
          const off = ((rowOff + px0 + dx) * 4) as usize;
          pixels[off] = dr;
          pixels[off + 1] = dg;
          pixels[off + 2] = db;
          pixels[off + 3] = da;
        }
      }
    }
  }

  const img = new Image(dim, dim, pixels);
  return img.encode("png");
}

// Render text as compact Unicode half-block lines for terminal output.
export function toTerminal(
  text: string,
  options: QrOptions = {},
): string throws QrError {
  const level = options.level ?? "M";
  const margin = options.margin ?? 2;
  const scale = options.scale ?? 1;
  __validateRenderBounds(margin, scale);

  const qr = encode(text, level);
  const total = qr.size + margin * 2;
  let lines: string[] = [];

  for (let y: i64 = 0; y < total; y += 2) {
    let row = "";
    for (let x: i64 = 0; x < total; x++) {
      const top = qr.get(x - margin, y - margin);
      const bot = y + 1 < total ? qr.get(x - margin, y + 1 - margin) : false;
      if (top && bot) row += "\u{2588}";
      else if (top) row += "\u{2580}";
      else if (bot) row += "\u{2584}";
      else row += " ";
    }
    lines.push(row);
  }

  return lines.join("\n");
}
