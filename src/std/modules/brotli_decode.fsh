import { readBytes } from "std:comptime";

// RFC 7932 static dictionary (122,784 bytes), embedded in read-only data at comptime.
const BR_DICT = readBytes("src/std/brotli-dict.bin");

// Number of bits indexing dictionary words for each length 0..24 (RFC 7932 Section 8).
const BR_DICT_SIZE_BITS: i64[] = [
  0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6,
  5, 5,
];

// Byte offsets in BR_DICT for each word length 0..24.
const BR_DICT_OFFSETS: i64[] = [
  0, 0, 0, 0, 0, 4096, 9216, 21504, 35840, 44032, 53248, 63488, 74752, 87040,
  93696, 100864, 104704, 106752, 108928, 113536, 115968, 118528, 119872, 121280,
  122016,
];

// Code-length alphabet order (RFC 7932 Section 3.5).
const BR_CL_ORDER: i64[] = [
  1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15,
];

// Fixed Huffman lookup for code-length code lengths (4-bit LSB-first index -> value).
const BR_CL_VAL: i64[] = [0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5];
const BR_CL_BITS: i64[] = [2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4];

// Block length prefix codes (RFC 7932 Section 6).
const BR_BLOCK_LEN_BASE: i64[] = [
  1, 5, 9, 13, 17, 25, 33, 41, 49, 65, 81, 97, 113, 145, 177, 209, 241, 305,
  369, 497, 753, 1265, 2289, 4337, 8433, 16625,
];
const BR_BLOCK_LEN_EXTRA: i64[] = [
  2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13,
  24,
];

// Insert-and-copy length range offsets (RFC 7932 Section 5).
const BR_INSERT_RANGE_LUT: i64[] = [0, 0, 0, 0, 8, 8, 0, 16, 8, 16, 16];
const BR_COPY_RANGE_LUT: i64[] = [0, 8, 0, 8, 0, 8, 16, 0, 16, 8, 16];

// Insert length base and extra bits (RFC 7932 Section 5).
const BR_INSERT_BASE: i64[] = [
  0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578,
  1090, 2114, 6210, 22594,
];
const BR_INSERT_EXTRA: i64[] = [
  0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24,
];

// Copy length base and extra bits (RFC 7932 Section 5).
const BR_COPY_BASE: i64[] = [
  2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198,
  326, 582, 1094, 2118,
];
const BR_COPY_EXTRA: i64[] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24,
];

// Short distance codes 0..15 (RFC 7932 Section 4).
const BR_DIST_SHORT_IDX: i64[] = [
  0, 1, 2, 3, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1,
];
const BR_DIST_SHORT_OFF: i64[] = [
  0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3,
];

// Context lookup tables for UTF8 (LUT0, LUT1) and SIGNED (LUT2) modes (RFC 7932 Section 7.1).
const BR_LUT0: i64[] = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 8, 12, 16, 12, 12, 20, 12, 16, 24, 28, 12, 12, 32, 12, 36,
  12, 44, 44, 44, 44, 44, 44, 44, 44, 44, 44, 32, 32, 24, 40, 28, 12, 12, 48,
  52, 52, 52, 48, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52,
  48, 52, 52, 52, 52, 52, 24, 12, 28, 12, 12, 12, 56, 60, 60, 60, 56, 60, 60,
  60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60,
  24, 12, 28, 12, 0, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
  0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
  0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 2, 3, 2, 3, 2, 3, 2, 3,
  2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
  2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
  2, 3, 2, 3,
];

const BR_LUT1: i64[] = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2,
  2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
  2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 3, 3, 3, 3, 3, 3, 3,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 1, 1, 1, 1, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
  2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
];

const BR_LUT2: i64[] = [
  0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
  2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
  2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 7,
];

// RFC 7932 Section 8 static dictionary word transforms (121 entries).
// Op codes: 0 = Identity, 1..9 = OmitLast1..9, 10 = UppercaseFirst,
// 11 = UppercaseAll, 12..20 = OmitFirst1..9.
const BR_TF_PREFIX: string[] = [
  "",
  "",
  " ",
  "",
  "",
  "",
  " ",
  "s ",
  "",
  "",
  "",
  "",
  "",
  ", ",
  "",
  " ",
  "",
  "",
  "e ",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  " ",
  "",
  ".",
  " ",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  " the ",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  " ",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  "",
  " the ",
  "",
  "",
  " ",
  "",
  ".",
  "",
  "",
  "",
  " ",
  ".com/",
  " the ",
  "",
  "",
  "",
  ".",
  "",
  "",
  "",
  " ",
  "",
  " ",
  "",
  " ",
  "",
  "",
  "",
  " ",
  "",
  " ",
  "",
  "",
  "",
  "",
  " ",
  "",
  " ",
  "",
  "",
  "",
  "\u00a0",
  " ",
  "",
  "",
  "",
  "",
  "",
  " ",
  " ",
  " ",
  "",
  "",
  "",
  " ",
  "",
  " ",
  " ",
  " ",
  " ",
];

const BR_TF_OP: i64[] = [
  0, 0, 0, 12, 10, 0, 0, 0, 0, 10, 0, 13, 1, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 3,
  0, 0, 14, 2, 0, 0, 10, 0, 0, 0, 15, 0, 0, 0, 0, 16, 17, 0, 4, 0, 11, 0, 0, 0,
  7, 1, 0, 0, 0, 0, 20, 18, 6, 0, 10, 8, 0, 0, 0, 5, 9, 10, 10, 0, 11, 10, 0, 0,
  0, 0, 10, 0, 0, 0, 10, 10, 0, 0, 0, 11, 0, 11, 0, 11, 10, 0, 0, 10, 0, 0, 11,
  0, 10, 11, 0, 10, 0, 11, 0, 0, 10, 11, 0, 11, 10, 10, 11, 11, 11, 11, 11, 11,
  11, 11, 10, 11, 10,
];

const BR_TF_SUFFIX: string[] = [
  "",
  " ",
  " ",
  "",
  " ",
  " the ",
  "",
  " ",
  " of ",
  "",
  " and ",
  "",
  "",
  " ",
  ", ",
  " ",
  " in ",
  " to ",
  " ",
  '"',
  ".",
  '">',
  "\n",
  "",
  "]",
  " for ",
  "",
  "",
  " a ",
  " that ",
  "",
  ". ",
  "",
  ", ",
  "",
  " with ",
  "'",
  " from ",
  " by ",
  "",
  "",
  "",
  "",
  ". The ",
  "",
  " on ",
  " as ",
  " is ",
  "",
  "ing ",
  "\n\t",
  ":",
  ". ",
  "ed ",
  "",
  "",
  "",
  "(",
  ", ",
  "",
  " at ",
  "ly ",
  " of ",
  "",
  "",
  ", ",
  '"',
  "(",
  " ",
  '">',
  '="',
  ".",
  "",
  " of the ",
  "'",
  ". This ",
  ",",
  " ",
  "(",
  ".",
  " not ",
  '="',
  "er ",
  " ",
  "al ",
  "",
  "='",
  '"',
  ". ",
  "(",
  "ful ",
  ". ",
  "ive ",
  "less ",
  "'",
  "est ",
  ".",
  '">',
  "='",
  ",",
  "ize ",
  ".",
  "",
  ",",
  '="',
  '="',
  "ous ",
  ", ",
  "='",
  ",",
  '="',
  ", ",
  ",",
  "(",
  ". ",
  ".",
  "='",
  ". ",
  '="',
  "='",
  "='",
];

type BrBitState = {
  len: i64;
  bytePos: i64;
  bitBuf: i64;
  bitCount: i64;
  status: i64;
  errno: i64;
  code: string;
};

type BrTree = {
  table: i64[];
  rootBits: i64;
};

function brFail(
  st: Mut<BrBitState>,
  status: i64,
  errno: i64,
  code: string,
): void {
  if (st.status === 0) {
    st.status = status;
    st.errno = errno;
    st.code = code;
  }
}

function brFill(data: Ref<u8[]>, st: Mut<BrBitState>): void {
  while (st.bitCount <= 48 && st.bytePos < st.len) {
    st.bitBuf = st.bitBuf | ((data[st.bytePos as usize] as i64) << st.bitCount);
    st.bytePos += 1;
    st.bitCount += 8;
  }
}

function brReadBits(data: Ref<u8[]>, st: Mut<BrBitState>, n: i64): i64 {
  if (n === 0) return 0;
  if (st.bitCount < n) brFill(data, st);
  if (st.bitCount < n) {
    brFail(st, 3, -5, "Z_BUF_ERROR");
    return 0;
  }
  const v = st.bitBuf & ((1 << n) - 1);
  st.bitBuf = st.bitBuf >> n;
  st.bitCount -= n;
  return v;
}

function brAlignByte(data: Ref<u8[]>, st: Mut<BrBitState>): void {
  const rem = st.bitCount & 7;
  if (rem !== 0) {
    const pad = brReadBits(data, st, rem);
    if (st.status === 0 && pad !== 0) {
      brFail(st, 1, -12, "BROTLI_DECODER_ERROR_FORMAT_PADDING_1");
    }
  }
}

function brReadBytesExact(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  count: i64,
  out: Mut<u8[]>,
  writeOut: boolean,
): void {
  // Drain buffered whole bytes first (caller aligned to byte boundary).
  let rem = count;
  while (rem > 0 && st.bitCount >= 8) {
    const b = (st.bitBuf & 0xff) as u8;
    st.bitBuf = st.bitBuf >> 8;
    st.bitCount -= 8;
    if (writeOut) out.push(b);
    rem -= 1;
  }
  if (rem === 0) return;
  if (st.len - st.bytePos < rem) {
    brFail(st, 3, -5, "Z_BUF_ERROR");
    return;
  }
  if (writeOut) {
    const end = st.bytePos + rem;
    for (let i = st.bytePos; i < end; i++) out.push(data[i as usize]);
  }
  st.bytePos += rem;
}

function brBitReverse(code: i64, len: i64): i64 {
  let res: i64 = 0;
  let c = code;
  for (let i: i64 = 0; i < len; i++) {
    res = (res << 1) | (c & 1);
    c = c >> 1;
  }
  return res;
}

function brBuildTree(
  codeLengths: Ref<i64[]>,
  alphabetSize: i64,
  st: Mut<BrBitState>,
): BrTree {
  let counts: i64[] = new Array(16).fill(0);
  let maxLen: i64 = 0;
  for (let s: i64 = 0; s < alphabetSize; s++) {
    const l = codeLengths[s as usize];
    if (l > 0) {
      counts[l as usize] = counts[l as usize] + 1;
      if (l > maxLen) maxLen = l;
    }
  }
  if (maxLen === 0) {
    brFail(st, 1, -7, "BROTLI_DECODER_ERROR_FORMAT_HUFFMAN_SPACE");
    return { table: [0], rootBits: 0 };
  }
  // Check Kraft inequality: complete prefix code sums to 1 << maxLen.
  let space: i64 = 1 << maxLen;
  for (let l: i64 = 1; l <= maxLen; l++) {
    space -= counts[l as usize] << (maxLen - l);
  }
  if (space !== 0) {
    brFail(st, 1, -7, "BROTLI_DECODER_ERROR_FORMAT_HUFFMAN_SPACE");
    return { table: [0], rootBits: 0 };
  }

  // Sort symbols by (codeLength, symbol).
  let offsets: i64[] = new Array(16).fill(0);
  let total: i64 = 0;
  for (let l: i64 = 1; l <= maxLen; l++) {
    offsets[l as usize] = total;
    total += counts[l as usize];
  }
  let sorted: i64[] = new Array(total).fill(0);
  let sortedLens: i64[] = new Array(total).fill(0);
  for (let s: i64 = 0; s < alphabetSize; s++) {
    const l = codeLengths[s as usize];
    if (l > 0) {
      const idx = offsets[l as usize];
      offsets[l as usize] = idx + 1;
      sorted[idx as usize] = s;
      sortedLens[idx as usize] = l;
    }
  }

  const rootBits: i64 = maxLen < 8 ? maxLen : 8;
  const rootSize: i64 = 1 << rootBits;
  const rootMask: i64 = rootSize - 1;
  let table: i64[] = new Array(rootSize).fill(0);

  // First pass: assign canonical codes, fill root entries for len <= rootBits,
  // and record maximum length per root prefix for len > rootBits.
  let subMaxLen: i64[] = new Array(rootSize).fill(0);
  let codes: i64[] = new Array(total).fill(0);
  let code: i64 = 0;
  let prevLen: i64 = 0;
  for (let i: i64 = 0; i < total; i++) {
    const l = sortedLens[i as usize];
    if (l > prevLen) {
      code = code << (l - prevLen);
      prevLen = l;
    }
    const rev = brBitReverse(code, l);
    codes[i as usize] = rev;
    if (l <= rootBits) {
      const entry = (l << 16) | sorted[i as usize];
      const step: i64 = 1 << l;
      for (let pos = rev; pos < rootSize; pos += step) {
        table[pos as usize] = entry;
      }
    } else {
      const low = rev & rootMask;
      subMaxLen[low as usize] = l;
    }
    code += 1;
  }

  // Allocate subtables for root entries with codes longer than rootBits.
  if (maxLen > rootBits) {
    let subOffsets: i64[] = new Array(rootSize).fill(0);
    for (let low: i64 = 0; low < rootSize; low++) {
      const ml = subMaxLen[low as usize];
      if (ml > rootBits) {
        const subBits = ml - rootBits;
        const subSize: i64 = 1 << subBits;
        const subOff = table.length as i64;
        subOffsets[low as usize] = subOff;
        table[low as usize] = ((rootBits + subBits) << 16) | subOff;
        for (let k: i64 = 0; k < subSize; k++) table.push(0);
      }
    }
    for (let i: i64 = 0; i < total; i++) {
      const l = sortedLens[i as usize];
      if (l > rootBits) {
        const rev = codes[i as usize];
        const low = rev & rootMask;
        const subBits = subMaxLen[low as usize] - rootBits;
        const subSize: i64 = 1 << subBits;
        const subOff = subOffsets[low as usize];
        const subLen = l - rootBits;
        const entry = (subLen << 16) | sorted[i as usize];
        const step: i64 = 1 << subLen;
        for (let pos = rev >> rootBits; pos < subSize; pos += step) {
          table[(subOff + pos) as usize] = entry;
        }
      }
    }
  }

  return { table, rootBits };
}

function brDecodeSymbol(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  tree: Ref<BrTree>,
): i64 {
  const rb = tree.rootBits;
  if (rb === 0) return tree.table[0] & 0xffff;
  if (st.bitCount < 15) brFill(data, st);
  const idx = st.bitBuf & ((1 << rb) - 1);
  const entry = tree.table[idx as usize];
  const bits = entry >> 16;
  if (bits <= rb) {
    if (st.bitCount < bits) {
      brFail(st, 3, -5, "Z_BUF_ERROR");
      return 0;
    }
    st.bitBuf = st.bitBuf >> bits;
    st.bitCount -= bits;
    return entry & 0xffff;
  }
  // Two-level lookup.
  if (st.bitCount < rb) {
    brFail(st, 3, -5, "Z_BUF_ERROR");
    return 0;
  }
  const subOff = entry & 0xffff;
  const subBits = bits - rb;
  const subIdx = (st.bitBuf >> rb) & ((1 << subBits) - 1);
  const subEntry = tree.table[(subOff + subIdx) as usize];
  const subLen = subEntry >> 16;
  const totalBits = rb + subLen;
  if (st.bitCount < totalBits) {
    brFail(st, 3, -5, "Z_BUF_ERROR");
    return 0;
  }
  st.bitBuf = st.bitBuf >> totalBits;
  st.bitCount -= totalBits;
  return subEntry & 0xffff;
}

function brBitLength(n: i64): i64 {
  let v = n;
  let bits: i64 = 0;
  while (v > 0) {
    bits += 1;
    v = v >> 1;
  }
  return bits;
}

function brReadPrefixCode(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  alphabetSize: i64,
): BrTree {
  const hskip = brReadBits(data, st, 2);
  if (st.status !== 0) return { table: [0], rootBits: 0 };

  if (hskip === 1) {
    // Simple prefix code (1..4 symbols).
    const nsym = brReadBits(data, st, 2) + 1;
    const abits = brBitLength(alphabetSize - 1);
    let syms: i64[] = [];
    for (let i: i64 = 0; i < nsym; i++) {
      const sym = brReadBits(data, st, abits);
      if (st.status !== 0) return { table: [0], rootBits: 0 };
      if (sym >= alphabetSize) {
        brFail(
          st,
          1,
          -4,
          "BROTLI_DECODER_ERROR_FORMAT_SIMPLE_HUFFMAN_ALPHABET",
        );
        return { table: [0], rootBits: 0 };
      }
      for (let j: i64 = 0; j < i; j++) {
        if (syms[j as usize] === sym) {
          brFail(st, 1, -5, "BROTLI_DECODER_ERROR_FORMAT_SIMPLE_HUFFMAN_SAME");
          return { table: [0], rootBits: 0 };
        }
      }
      syms.push(sym);
    }
    if (nsym === 1) {
      return { table: [syms[0]], rootBits: 0 };
    }
    let lens: i64[] = new Array(alphabetSize).fill(0);
    if (nsym === 2) {
      lens[syms[0] as usize] = 1;
      lens[syms[1] as usize] = 1;
    } else if (nsym === 3) {
      lens[syms[0] as usize] = 1;
      lens[syms[1] as usize] = 2;
      lens[syms[2] as usize] = 2;
    } else {
      const treeSelect = brReadBits(data, st, 1);
      if (st.status !== 0) return { table: [0], rootBits: 0 };
      if (treeSelect === 0) {
        lens[syms[0] as usize] = 2;
        lens[syms[1] as usize] = 2;
        lens[syms[2] as usize] = 2;
        lens[syms[3] as usize] = 2;
      } else {
        lens[syms[0] as usize] = 1;
        lens[syms[1] as usize] = 2;
        lens[syms[2] as usize] = 3;
        lens[syms[3] as usize] = 3;
      }
    }
    return brBuildTree(lens, alphabetSize, st);
  }

  // Complex prefix code.
  let clLens: i64[] = new Array(18).fill(0);
  let clSpace: i64 = 32;
  let numNonZeroCl: i64 = 0;
  let singleClSym: i64 = 0;
  for (let i = hskip; i < 18 && clSpace > 0; i++) {
    if (st.bitCount < 4) brFill(data, st);
    const idx = st.bitBuf & 15;
    const clBits = BR_CL_BITS[idx as usize];
    if (st.bitCount < clBits) {
      brFail(st, 3, -5, "Z_BUF_ERROR");
      return { table: [0], rootBits: 0 };
    }
    const clVal = BR_CL_VAL[idx as usize];
    st.bitBuf = st.bitBuf >> clBits;
    st.bitCount -= clBits;
    const sym = BR_CL_ORDER[i as usize];
    clLens[sym as usize] = clVal;
    if (clVal !== 0) {
      clSpace -= 32 >> clVal;
      numNonZeroCl += 1;
      singleClSym = sym;
    }
  }
  if (clSpace < 0 || (numNonZeroCl !== 1 && clSpace !== 0)) {
    brFail(st, 1, -6, "BROTLI_DECODER_ERROR_FORMAT_CL_SPACE");
    return { table: [0], rootBits: 0 };
  }

  const clTree: BrTree =
    numNonZeroCl === 1
      ? { table: [singleClSym], rootBits: 0 }
      : brBuildTree(clLens, 18, st);
  if (st.status !== 0) return { table: [0], rootBits: 0 };

  let symLens: i64[] = new Array(alphabetSize).fill(0);
  let space: i64 = 32768;
  let symbol: i64 = 0;
  let prevCodeLen: i64 = 8;
  let repeat: i64 = 0;
  let repeatCodeLen: i64 = 0;

  while (symbol < alphabetSize && space > 0) {
    const codeLen = brDecodeSymbol(data, st, clTree);
    if (st.status !== 0) return { table: [0], rootBits: 0 };
    if (codeLen < 16) {
      repeat = 0;
      symLens[symbol as usize] = codeLen;
      symbol += 1;
      if (codeLen !== 0) {
        prevCodeLen = codeLen;
        space -= 32768 >> codeLen;
      }
    } else {
      const extraBits: i64 = codeLen - 14;
      const newLen: i64 = codeLen === 16 ? prevCodeLen : 0;
      if (repeatCodeLen !== newLen) {
        repeat = 0;
        repeatCodeLen = newLen;
      }
      const oldRepeat = repeat;
      if (repeat > 0) {
        repeat = (repeat - 2) << extraBits;
      }
      const extra = brReadBits(data, st, extraBits);
      if (st.status !== 0) return { table: [0], rootBits: 0 };
      repeat += extra + 3;
      const delta = repeat - oldRepeat;
      if (delta <= 0 || symbol + delta > alphabetSize) {
        brFail(st, 1, -7, "BROTLI_DECODER_ERROR_FORMAT_HUFFMAN_SPACE");
        return { table: [0], rootBits: 0 };
      }
      for (let k: i64 = 0; k < delta; k++) {
        symLens[(symbol + k) as usize] = repeatCodeLen;
      }
      symbol += delta;
      if (repeatCodeLen !== 0) {
        space -= delta << (15 - repeatCodeLen);
      }
    }
  }

  if (space !== 0) {
    brFail(st, 1, -7, "BROTLI_DECODER_ERROR_FORMAT_HUFFMAN_SPACE");
    return { table: [0], rootBits: 0 };
  }
  return brBuildTree(symLens, alphabetSize, st);
}

function brReadVarLenUint8(data: Ref<u8[]>, st: Mut<BrBitState>): i64 {
  if (brReadBits(data, st, 1) === 0) return 0;
  const nbits = brReadBits(data, st, 3);
  if (nbits === 0) return 1;
  return brReadBits(data, st, nbits) + (1 << nbits);
}

function brReadBlockLength(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  tree: Ref<BrTree>,
): i64 {
  const code = brDecodeSymbol(data, st, tree);
  if (st.status !== 0) return 0;
  return (
    BR_BLOCK_LEN_BASE[code as usize] +
    brReadBits(data, st, BR_BLOCK_LEN_EXTRA[code as usize])
  );
}

function brInverseMoveToFront(v: Mut<i64[]>): void {
  let mtf: i64[] = new Array(256).fill(0);
  for (let i: i64 = 0; i < 256; i++) mtf[i as usize] = i;
  const n = v.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const idx = v[i as usize];
    const val = mtf[idx as usize];
    v[i as usize] = val;
    for (let j = idx; j > 0; j--) {
      mtf[j as usize] = mtf[(j - 1) as usize];
    }
    mtf[0] = val;
  }
}

function brReadContextMap(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  mapSize: i64,
  numTrees: i64,
): i64[] {
  let cmap: i64[] = new Array(mapSize).fill(0);
  if (numTrees <= 1) return cmap;

  const useRle = brReadBits(data, st, 1);
  const rleMax = useRle === 1 ? brReadBits(data, st, 4) + 1 : 0;
  if (st.status !== 0) return cmap;

  const tree = brReadPrefixCode(data, st, numTrees + rleMax);
  if (st.status !== 0) return cmap;

  let i: i64 = 0;
  while (i < mapSize) {
    const sym = brDecodeSymbol(data, st, tree);
    if (st.status !== 0) return cmap;
    if (sym === 0) {
      cmap[i as usize] = 0;
      i += 1;
    } else if (sym <= rleMax) {
      const run = (1 << sym) + brReadBits(data, st, sym);
      if (st.status !== 0) return cmap;
      if (i + run > mapSize) {
        brFail(st, 1, -8, "BROTLI_DECODER_ERROR_FORMAT_CONTEXT_MAP_REPEAT");
        return cmap;
      }
      for (let k: i64 = 0; k < run; k++) {
        cmap[(i + k) as usize] = 0;
      }
      i += run;
    } else {
      cmap[i as usize] = sym - rleMax;
      i += 1;
    }
  }

  const imtf = brReadBits(data, st, 1);
  if (st.status !== 0) return cmap;
  if (imtf === 1) brInverseMoveToFront(cmap);
  return cmap;
}

function brReadWindowBits(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  largeWindow: boolean,
): { wbits: i64; isLarge: boolean } {
  if (brReadBits(data, st, 1) === 0) return { wbits: 16, isLarge: false };
  const n = brReadBits(data, st, 3);
  if (n !== 0) return { wbits: 17 + n, isLarge: false };
  const m = brReadBits(data, st, 3);
  if (m === 0) return { wbits: 17, isLarge: false };
  if (m === 1) {
    if (!largeWindow) {
      brFail(st, 1, -10, "BROTLI_DECODER_ERROR_FORMAT_WINDOW_BITS");
      return { wbits: 0, isLarge: false };
    }
    const zero = brReadBits(data, st, 1);
    if (st.status !== 0) return { wbits: 0, isLarge: false };
    if (zero !== 0) {
      brFail(st, 1, -10, "BROTLI_DECODER_ERROR_FORMAT_WINDOW_BITS");
      return { wbits: 0, isLarge: false };
    }
    const w = brReadBits(data, st, 6);
    if (st.status !== 0) return { wbits: 0, isLarge: false };
    if (w < 10 || w > 30) {
      brFail(st, 1, -10, "BROTLI_DECODER_ERROR_FORMAT_WINDOW_BITS");
      return { wbits: 0, isLarge: false };
    }
    return { wbits: w, isLarge: true };
  }
  return { wbits: 8 + m, isLarge: false };
}

function brSwitchBlock(
  data: Ref<u8[]>,
  st: Mut<BrBitState>,
  cat: i64,
  nbltypes: Ref<i64[]>,
  btype: Mut<i64[]>,
  prevBtype: Mut<i64[]>,
  blen: Mut<i64[]>,
  btypeTrees: Ref<BrTree[]>,
  bcountTrees: Ref<BrTree[]>,
): void {
  const cmd = brDecodeSymbol(data, st, btypeTrees[cat as usize]);
  if (st.status !== 0) return;
  let nextType: i64;
  if (cmd === 0) {
    nextType = prevBtype[cat as usize];
  } else if (cmd === 1) {
    nextType = btype[cat as usize] + 1;
    if (nextType === nbltypes[cat as usize]) nextType = 0;
  } else {
    nextType = cmd - 2;
  }
  prevBtype[cat as usize] = btype[cat as usize];
  btype[cat as usize] = nextType;
  blen[cat as usize] = brReadBlockLength(data, st, bcountTrees[cat as usize]);
}

function brContextId(mode: i64, p1: i64, p2: i64): i64 {
  if (mode === 0) return p1 & 0x3f;
  if (mode === 1) return p1 >> 2;
  if (mode === 2) return BR_LUT0[p1 as usize] | BR_LUT1[p2 as usize];
  return (BR_LUT2[p1 as usize] << 3) | BR_LUT2[p2 as usize];
}

function brUppercaseChar(buf: Mut<u8[]>, pos: i64, end: i64): i64 {
  const b0 = buf[pos as usize] as i64;
  if (b0 < 192) {
    if (b0 >= 97 && b0 <= 122) {
      buf[pos as usize] = (b0 ^ 32) as u8;
    }
    return 1;
  }
  if (b0 < 224) {
    if (pos + 1 < end) {
      buf[(pos + 1) as usize] = ((buf[(pos + 1) as usize] as i64) ^ 32) as u8;
    }
    return 2;
  }
  if (pos + 2 < end) {
    buf[(pos + 2) as usize] = ((buf[(pos + 2) as usize] as i64) ^ 5) as u8;
  }
  return 3;
}

function brAppendStringBytes(out: Mut<u8[]>, s: string): i64 {
  if (s.length === 0) return 0;
  const encoded = new TextEncoder().encode(s);
  const n = encoded.length as i64;
  for (let i: i64 = 0; i < n; i++) out.push(encoded[i as usize]);
  return n;
}

// Applies RFC 7932 Section 8 transform to a static dictionary word and appends to out.
// Returns the number of bytes appended, or -1 if limit would be exceeded.
function brApplyDictionaryWord(
  out: Mut<u8[]>,
  wordLen: i64,
  wordId: i64,
  transformId: i64,
  limit: i64,
): i64 {
  const prefix = BR_TF_PREFIX[transformId as usize];
  const op = BR_TF_OP[transformId as usize];
  const suffix = BR_TF_SUFFIX[transformId as usize];

  let startOff: i64 = 0;
  let coreLen: i64 = wordLen;
  if (op >= 1 && op <= 9) {
    coreLen = wordLen > op ? wordLen - op : 0;
  } else if (op >= 12 && op <= 20) {
    const skip = op - 11;
    if (skip >= wordLen) {
      startOff = wordLen;
      coreLen = 0;
    } else {
      startOff = skip;
      coreLen = wordLen - skip;
    }
  }

  // Upper bound check before writing. Prefix and suffix are tiny ASCII/UTF-8 strings.
  const prefixLen =
    prefix.length === 0 ? 0 : (new TextEncoder().encode(prefix).length as i64);
  const suffixLen =
    suffix.length === 0 ? 0 : (new TextEncoder().encode(suffix).length as i64);
  const totalAdd = prefixLen + coreLen + suffixLen;
  if ((out.length as i64) + totalAdd > limit) return -1;

  brAppendStringBytes(out, prefix);
  const wordStart = out.length as i64;
  const dictBase = BR_DICT_OFFSETS[wordLen as usize] + wordId * wordLen;
  for (let i: i64 = 0; i < coreLen; i++) {
    out.push(BR_DICT[(dictBase + startOff + i) as usize]);
  }
  const wordEnd = out.length as i64;
  if (op === 10 && coreLen > 0) {
    brUppercaseChar(out, wordStart, wordEnd);
  } else if (op === 11 && coreLen > 0) {
    let p = wordStart;
    while (p < wordEnd) {
      p += brUppercaseChar(out, p, wordEnd);
    }
  }
  brAppendStringBytes(out, suffix);
  return totalAdd;
}

// Decodes a complete RFC 7932 Brotli stream.
// Returns { status, errno, code, out } matching brotliRun's error conventions:
//   status 0: success
//   status 1: format error (errno, code = BROTLI_DECODER_ERROR_*)
//   status 2: output exceeded limit
//   status 3: unexpected end of file (Z_BUF_ERROR)
//   status 4: invalid decoder parameter (Initialization failed)
export function brotliDecode(
  input: Ref<u8[]>,
  params: Ref<i64[]>,
  limit: i64,
): { status: i64; errno: i64; code: string; out: u8[] } {
  let largeWindow = false;
  for (let i: i64 = 0; i < (params.length as i64); i++) {
    const v = params[i as usize];
    if (v < 0) continue;
    if (i === 0) {
      // BROTLI_DECODER_PARAM_DISABLE_RING_BUFFER_REALLOCATION: accepted.
      continue;
    } else if (i === 1) {
      // BROTLI_DECODER_PARAM_LARGE_WINDOW
      largeWindow = v !== 0;
    } else {
      return { status: 4, errno: 0, code: "", out: [] };
    }
  }

  let st: BrBitState = {
    len: input.length as i64,
    bytePos: 0,
    bitBuf: 0,
    bitCount: 0,
    status: 0,
    errno: 0,
    code: "",
  };

  let out: u8[] = [];
  const win = brReadWindowBits(input, st, largeWindow);
  if (st.status !== 0) {
    return { status: st.status, errno: st.errno, code: st.code, out: [] };
  }
  const wbits = win.wbits;
  const isLargeStream = win.isLarge;
  const maxBackwardDist: i64 = (1 << wbits) - 16;

  // Distance ring buffer initialized to [16, 15, 11, 4] with last = 4 at index 3.
  let distRing: i64[] = [16, 15, 11, 4];
  let distIdx: i64 = 3;

  while (true) {
    const isLast = brReadBits(input, st, 1);
    if (st.status !== 0) break;
    if (isLast === 1) {
      const isLastEmpty = brReadBits(input, st, 1);
      if (st.status !== 0) break;
      if (isLastEmpty === 1) {
        brAlignByte(input, st);
        break;
      }
    }

    const mnibblesRaw = brReadBits(input, st, 2);
    if (st.status !== 0) break;
    const mnibbles = mnibblesRaw + 4;

    if (mnibbles === 7) {
      // Metadata meta-block.
      const reserved = brReadBits(input, st, 1);
      if (st.status !== 0) break;
      if (reserved !== 0) {
        brFail(st, 1, -2, "BROTLI_DECODER_ERROR_FORMAT_RESERVED");
        break;
      }
      const mskipBytes = brReadBits(input, st, 2);
      if (st.status !== 0) break;
      let mskipLen: i64 = 0;
      if (mskipBytes > 0) {
        const raw = brReadBits(input, st, mskipBytes * 8);
        if (st.status !== 0) break;
        if (mskipBytes > 1 && raw >> ((mskipBytes - 1) * 8) === 0) {
          brFail(
            st,
            1,
            -1,
            "BROTLI_DECODER_ERROR_FORMAT_EXUBERANT_META_NIBBLE",
          );
          break;
        }
        mskipLen = raw + 1;
      }
      brAlignByte(input, st);
      if (st.status !== 0) break;
      brReadBytesExact(input, st, mskipLen, out, false);
      if (st.status !== 0) break;
      if (isLast === 1) {
        brAlignByte(input, st);
        break;
      }
      continue;
    }

    const mlenRaw = brReadBits(input, st, mnibbles * 4);
    if (st.status !== 0) break;
    if (mnibbles > 4 && mlenRaw >> ((mnibbles - 1) * 4) === 0) {
      brFail(st, 1, -1, "BROTLI_DECODER_ERROR_FORMAT_EXUBERANT_NIBBLE");
      break;
    }
    const mlen = mlenRaw + 1;

    if (isLast === 0) {
      const isUncompressed = brReadBits(input, st, 1);
      if (st.status !== 0) break;
      if (isUncompressed === 1) {
        brAlignByte(input, st);
        if (st.status !== 0) break;
        if ((out.length as i64) + mlen > limit) {
          return { status: 2, errno: 0, code: "", out: [] };
        }
        brReadBytesExact(input, st, mlen, out, true);
        if (st.status !== 0) break;
        continue;
      }
    }

    // Compressed meta-block header.
    let nbltypes: i64[] = [1, 1, 1];
    let btype: i64[] = [0, 0, 0];
    let prevBtype: i64[] = [1, 1, 1];
    let blen: i64[] = [1 << 24, 1 << 24, 1 << 24];
    let btypeTrees: BrTree[] = [
      { table: [0], rootBits: 0 },
      { table: [0], rootBits: 0 },
      { table: [0], rootBits: 0 },
    ];
    let bcountTrees: BrTree[] = [
      { table: [0], rootBits: 0 },
      { table: [0], rootBits: 0 },
      { table: [0], rootBits: 0 },
    ];

    for (let cat: i64 = 0; cat < 3; cat++) {
      const nb = brReadVarLenUint8(input, st) + 1;
      if (st.status !== 0) break;
      nbltypes[cat as usize] = nb;
      if (nb >= 2) {
        btypeTrees[cat as usize] = brReadPrefixCode(input, st, nb + 2);
        if (st.status !== 0) break;
        bcountTrees[cat as usize] = brReadPrefixCode(input, st, 26);
        if (st.status !== 0) break;
        blen[cat as usize] = brReadBlockLength(
          input,
          st,
          bcountTrees[cat as usize],
        );
        if (st.status !== 0) break;
      }
    }
    if (st.status !== 0) break;

    const npostfix = brReadBits(input, st, 2);
    const ndirect = brReadBits(input, st, 4) << npostfix;
    if (st.status !== 0) break;

    const nblLit = nbltypes[0];
    let ctxModes: i64[] = new Array(nblLit).fill(0);
    for (let i: i64 = 0; i < nblLit; i++) {
      ctxModes[i as usize] = brReadBits(input, st, 2);
    }
    if (st.status !== 0) break;

    const ntreesL = brReadVarLenUint8(input, st) + 1;
    if (st.status !== 0) break;
    const cmapL = brReadContextMap(input, st, nblLit * 64, ntreesL);
    if (st.status !== 0) break;

    const ntreesD = brReadVarLenUint8(input, st) + 1;
    if (st.status !== 0) break;
    const cmapD = brReadContextMap(input, st, nbltypes[2] * 4, ntreesD);
    if (st.status !== 0) break;

    let litTrees: BrTree[] = [];
    for (let i: i64 = 0; i < ntreesL; i++) {
      litTrees.push(brReadPrefixCode(input, st, 256));
      if (st.status !== 0) break;
    }
    if (st.status !== 0) break;

    const nblCmd = nbltypes[1];
    let cmdTrees: BrTree[] = [];
    for (let i: i64 = 0; i < nblCmd; i++) {
      cmdTrees.push(brReadPrefixCode(input, st, 704));
      if (st.status !== 0) break;
    }
    if (st.status !== 0) break;

    const maxDistExtra: i64 = isLargeStream ? 62 : 48;
    const distAlphabetSize = 16 + ndirect + (maxDistExtra << npostfix);
    let distTrees: BrTree[] = [];
    for (let i: i64 = 0; i < ntreesD; i++) {
      distTrees.push(brReadPrefixCode(input, st, distAlphabetSize));
      if (st.status !== 0) break;
    }
    if (st.status !== 0) break;

    // Decode compressed meta-block data.
    const postfixMask: i64 = (1 << npostfix) - 1;
    let metaRem = mlen;
    while (metaRem > 0) {
      if (nbltypes[1] > 1) {
        if (blen[1] === 0) {
          brSwitchBlock(
            input,
            st,
            1,
            nbltypes,
            btype,
            prevBtype,
            blen,
            btypeTrees,
            bcountTrees,
          );
          if (st.status !== 0) break;
        }
        blen[1] = blen[1] - 1;
      }
      const cmdSym = brDecodeSymbol(input, st, cmdTrees[btype[1] as usize]);
      if (st.status !== 0) break;

      const rangeIdx = cmdSym >> 6;
      const insertCode =
        BR_INSERT_RANGE_LUT[rangeIdx as usize] + ((cmdSym >> 3) & 7);
      const copyCode = BR_COPY_RANGE_LUT[rangeIdx as usize] + (cmdSym & 7);
      const insertLen =
        BR_INSERT_BASE[insertCode as usize] +
        brReadBits(input, st, BR_INSERT_EXTRA[insertCode as usize]);
      const copyLen =
        BR_COPY_BASE[copyCode as usize] +
        brReadBits(input, st, BR_COPY_EXTRA[copyCode as usize]);
      if (st.status !== 0) break;

      if (insertLen > metaRem) {
        brFail(st, 1, -13, "BROTLI_DECODER_ERROR_FORMAT_BLOCK_LENGTH_1");
        break;
      }
      if ((out.length as i64) + insertLen > limit) {
        return { status: 2, errno: 0, code: "", out: [] };
      }

      // Decode literals.
      for (let i: i64 = 0; i < insertLen; i++) {
        if (nbltypes[0] > 1) {
          if (blen[0] === 0) {
            brSwitchBlock(
              input,
              st,
              0,
              nbltypes,
              btype,
              prevBtype,
              blen,
              btypeTrees,
              bcountTrees,
            );
            if (st.status !== 0) break;
          }
          blen[0] = blen[0] - 1;
        }
        const outLen = out.length as i64;
        const p1: i64 = outLen >= 1 ? (out[(outLen - 1) as usize] as i64) : 0;
        const p2: i64 = outLen >= 2 ? (out[(outLen - 2) as usize] as i64) : 0;
        const litBt = btype[0];
        const cid = brContextId(ctxModes[litBt as usize], p1, p2);
        const treeIdx = cmapL[(litBt * 64 + cid) as usize];
        const lit = brDecodeSymbol(input, st, litTrees[treeIdx as usize]);
        if (st.status !== 0) break;
        out.push(lit as u8);
      }
      if (st.status !== 0) break;

      metaRem -= insertLen;
      if (metaRem === 0) break;

      // Decode distance.
      let dcode: i64 = 0;
      if (cmdSym >= 128) {
        if (nbltypes[2] > 1) {
          if (blen[2] === 0) {
            brSwitchBlock(
              input,
              st,
              2,
              nbltypes,
              btype,
              prevBtype,
              blen,
              btypeTrees,
              bcountTrees,
            );
            if (st.status !== 0) break;
          }
          blen[2] = blen[2] - 1;
        }
        const distCtx: i64 = copyLen < 5 ? copyLen - 2 : 3;
        const distTreeIdx = cmapD[(btype[2] * 4 + distCtx) as usize];
        dcode = brDecodeSymbol(input, st, distTrees[distTreeIdx as usize]);
        if (st.status !== 0) break;
      }

      let dist: i64;
      if (dcode < 16) {
        const ringOff = BR_DIST_SHORT_IDX[dcode as usize];
        const delta = BR_DIST_SHORT_OFF[dcode as usize];
        dist = distRing[((distIdx - ringOff) & 3) as usize] + delta;
        if (dist <= 0) {
          brFail(st, 1, -11, "BROTLI_DECODER_ERROR_FORMAT_DISTANCE");
          break;
        }
      } else if (dcode < 16 + ndirect) {
        dist = dcode - 15;
      } else {
        const hcode = dcode - 16 - ndirect;
        const nbits = 1 + (hcode >> (npostfix + 1));
        const offset = ((2 + ((hcode >> npostfix) & 1)) << nbits) - 4;
        const extra = brReadBits(input, st, nbits);
        if (st.status !== 0) break;
        dist =
          ((offset + extra) << npostfix) + (hcode & postfixMask) + ndirect + 1;
      }

      const curOutLen = out.length as i64;
      const maxAllowedDist =
        curOutLen < maxBackwardDist ? curOutLen : maxBackwardDist;

      if (dist <= maxAllowedDist) {
        // Backward copy from decoded output.
        if (dcode !== 0) {
          distIdx = (distIdx + 1) & 3;
          distRing[distIdx as usize] = dist;
        }
        if (copyLen > metaRem) {
          brFail(st, 1, -14, "BROTLI_DECODER_ERROR_FORMAT_BLOCK_LENGTH_2");
          break;
        }
        if (curOutLen + copyLen > limit) {
          return { status: 2, errno: 0, code: "", out: [] };
        }
        for (let i: i64 = 0; i < copyLen; i++) {
          out.push(out[(curOutLen - dist + i) as usize]);
        }
        metaRem -= copyLen;
      } else {
        // Static dictionary lookup + transform.
        if (copyLen < 4 || copyLen > 24) {
          brFail(st, 1, -11, "BROTLI_DECODER_ERROR_FORMAT_DISTANCE");
          break;
        }
        const wordIdx = dist - maxAllowedDist - 1;
        const sizeBits = BR_DICT_SIZE_BITS[copyLen as usize];
        const wordId = wordIdx & ((1 << sizeBits) - 1);
        const transformId = wordIdx >> sizeBits;
        if (transformId < 0 || transformId >= 121) {
          brFail(st, 1, -15, "BROTLI_DECODER_ERROR_FORMAT_TRANSFORM");
          break;
        }
        const written = brApplyDictionaryWord(
          out,
          copyLen,
          wordId,
          transformId,
          limit,
        );
        if (written < 0) {
          return { status: 2, errno: 0, code: "", out: [] };
        }
        if (written > metaRem) {
          brFail(st, 1, -14, "BROTLI_DECODER_ERROR_FORMAT_BLOCK_LENGTH_2");
          break;
        }
        metaRem -= written;
      }
    }
    if (st.status !== 0) break;

    if (isLast === 1) {
      brAlignByte(input, st);
      break;
    }
  }

  if (st.status !== 0) {
    return { status: st.status, errno: st.errno, code: st.code, out: [] };
  }
  return { status: 0, errno: 0, code: "", out };
}
