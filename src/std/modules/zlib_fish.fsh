// Pure-Fish RFC 1950 (zlib), RFC 1951 (DEFLATE), and RFC 1952 (gzip)
// inflate, deflate, CRC-32, and Adler-32 implementation.

export type ZlibResult = {
  status: i64;
  errno: i64;
  message: string;
  out: u8[];
};

const ZF_Z_NEED_DICT: i64 = 2;
const ZF_Z_STREAM_ERROR: i64 = -2;
const ZF_Z_DATA_ERROR: i64 = -3;
const ZF_Z_BUF_ERROR: i64 = -5;

// IEEE 802.3 CRC-32 lookup table (reflected polynomial 0xEDB88320).
const ZF_CRC_TABLE: i64[] = [
  0x00000000, 0x77073096, 0xee0e612c, 0x990951ba, 0x076dc419, 0x706af48f,
  0xe963a535, 0x9e6495a3, 0x0edb8832, 0x79dcb8a4, 0xe0d5e91e, 0x97d2d988,
  0x09b64c2b, 0x7eb17cbd, 0xe7b82d07, 0x90bf1d91, 0x1db71064, 0x6ab020f2,
  0xf3b97148, 0x84be41de, 0x1adad47d, 0x6ddde4eb, 0xf4d4b551, 0x83d385c7,
  0x136c9856, 0x646ba8c0, 0xfd62f97a, 0x8a65c9ec, 0x14015c4f, 0x63066cd9,
  0xfa0f3d63, 0x8d080df5, 0x3b6e20c8, 0x4c69105e, 0xd56041e4, 0xa2677172,
  0x3c03e4d1, 0x4b04d447, 0xd20d85fd, 0xa50ab56b, 0x35b5a8fa, 0x42b2986c,
  0xdbbbc9d6, 0xacbcf940, 0x32d86ce3, 0x45df5c75, 0xdcd60dcf, 0xabd13d59,
  0x26d930ac, 0x51de003a, 0xc8d75180, 0xbfd06116, 0x21b4f4b5, 0x56b3c423,
  0xcfba9599, 0xb8bda50f, 0x2802b89e, 0x5f058808, 0xc60cd9b2, 0xb10be924,
  0x2f6f7c87, 0x58684c11, 0xc1611dab, 0xb6662d3d, 0x76dc4190, 0x01db7106,
  0x98d220bc, 0xefd5102a, 0x71b18589, 0x06b6b51f, 0x9fbfe4a5, 0xe8b8d433,
  0x7807c9a2, 0x0f00f934, 0x9609a88e, 0xe10e9818, 0x7f6a0dbb, 0x086d3d2d,
  0x91646c97, 0xe6635c01, 0x6b6b51f4, 0x1c6c6162, 0x856530d8, 0xf262004e,
  0x6c0695ed, 0x1b01a57b, 0x8208f4c1, 0xf50fc457, 0x65b0d9c6, 0x12b7e950,
  0x8bbeb8ea, 0xfcb9887c, 0x62dd1ddf, 0x15da2d49, 0x8cd37cf3, 0xfbd44c65,
  0x4db26158, 0x3ab551ce, 0xa3bc0074, 0xd4bb30e2, 0x4adfa541, 0x3dd895d7,
  0xa4d1c46d, 0xd3d6f4fb, 0x4369e96a, 0x346ed9fc, 0xad678846, 0xda60b8d0,
  0x44042d73, 0x33031de5, 0xaa0a4c5f, 0xdd0d7cc9, 0x5005713c, 0x270241aa,
  0xbe0b1010, 0xc90c2086, 0x5768b525, 0x206f85b3, 0xb966d409, 0xce61e49f,
  0x5edef90e, 0x29d9c998, 0xb0d09822, 0xc7d7a8b4, 0x59b33d17, 0x2eb40d81,
  0xb7bd5c3b, 0xc0ba6cad, 0xedb88320, 0x9abfb3b6, 0x03b6e20c, 0x74b1d29a,
  0xead54739, 0x9dd277af, 0x04db2615, 0x73dc1683, 0xe3630b12, 0x94643b84,
  0x0d6d6a3e, 0x7a6a5aa8, 0xe40ecf0b, 0x9309ff9d, 0x0a00ae27, 0x7d079eb1,
  0xf00f9344, 0x8708a3d2, 0x1e01f268, 0x6906c2fe, 0xf762575d, 0x806567cb,
  0x196c3671, 0x6e6b06e7, 0xfed41b76, 0x89d32be0, 0x10da7a5a, 0x67dd4acc,
  0xf9b9df6f, 0x8ebeeff9, 0x17b7be43, 0x60b08ed5, 0xd6d6a3e8, 0xa1d1937e,
  0x38d8c2c4, 0x4fdff252, 0xd1bb67f1, 0xa6bc5767, 0x3fb506dd, 0x48b2364b,
  0xd80d2bda, 0xaf0a1b4c, 0x36034af6, 0x41047a60, 0xdf60efc3, 0xa867df55,
  0x316e8eef, 0x4669be79, 0xcb61b38c, 0xbc66831a, 0x256fd2a0, 0x5268e236,
  0xcc0c7795, 0xbb0b4703, 0x220216b9, 0x5505262f, 0xc5ba3bbe, 0xb2bd0b28,
  0x2bb45a92, 0x5cb36a04, 0xc2d7ffa7, 0xb5d0cf31, 0x2cd99e8b, 0x5bdeae1d,
  0x9b64c2b0, 0xec63f226, 0x756aa39c, 0x026d930a, 0x9c0906a9, 0xeb0e363f,
  0x72076785, 0x05005713, 0x95bf4a82, 0xe2b87a14, 0x7bb12bae, 0x0cb61b38,
  0x92d28e9b, 0xe5d5be0d, 0x7cdcefb7, 0x0bdbdf21, 0x86d3d2d4, 0xf1d4e242,
  0x68ddb3f8, 0x1fda836e, 0x81be16cd, 0xf6b9265b, 0x6fb077e1, 0x18b74777,
  0x88085ae6, 0xff0f6a70, 0x66063bca, 0x11010b5c, 0x8f659eff, 0xf862ae69,
  0x616bffd3, 0x166ccf45, 0xa00ae278, 0xd70dd2ee, 0x4e048354, 0x3903b3c2,
  0xa7672661, 0xd06016f7, 0x4969474d, 0x3e6e77db, 0xaed16a4a, 0xd9d65adc,
  0x40df0b66, 0x37d83bf0, 0xa9bcae53, 0xdebb9ec5, 0x47b2cf7f, 0x30b5ffe9,
  0xbdbdf21c, 0xcabac28a, 0x53b39330, 0x24b4a3a6, 0xbad03605, 0xcdd70693,
  0x54de5729, 0x23d967bf, 0xb3667a2e, 0xc4614ab8, 0x5d681b02, 0x2a6f2b94,
  0xb40bbe37, 0xc30c8ea1, 0x5a05df1b, 0x2d02ef8d,
];

function zfCrc32Range(crc: i64, data: Ref<u8[]>, start: i64, end: i64): i64 {
  let c = (crc ^ 0xffffffff) & 0xffffffff;
  for (let i = start; i < end; i++) {
    const idx = (c ^ (data[i as usize] as i64)) & 0xff;
    c = ZF_CRC_TABLE[idx as usize] ^ ((c >> 8) & 0x00ffffff);
  }
  return (c ^ 0xffffffff) & 0xffffffff;
}

export function zlibCrc32(crc: i64, data: Ref<u8[]>): i64 {
  const n = data.length as i64;
  if (n === 0) return crc & 0xffffffff;
  return zfCrc32Range(crc, data, 0, n);
}

export function zlibAdler32(adler: i64, data: Ref<u8[]>): i64 {
  let s1: i64 = adler & 0xffff;
  let s2: i64 = (adler >> 16) & 0xffff;
  const n = data.length as i64;
  let pos: i64 = 0;
  while (pos < n) {
    let chunk = n - pos;
    if (chunk > 5552) chunk = 5552;
    const end = pos + chunk;
    for (let i = pos; i < end; i++) {
      s1 += data[i as usize] as i64;
      s2 += s1;
    }
    s1 = s1 % 65521;
    s2 = s2 % 65521;
    pos = end;
  }
  return ((s2 & 0xffff) << 16) | (s1 & 0xffff);
}

// RFC 1951 Section 3.2.5 length and distance tables.
const ZF_LEN_BASE: i64[] = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67,
  83, 99, 115, 131, 163, 195, 227, 258,
];

const ZF_LEN_EXTRA: i64[] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5,
  5, 5, 0,
];

const ZF_DIST_BASE: i64[] = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
  1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
];

const ZF_DIST_EXTRA: i64[] = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11,
  11, 12, 12, 13, 13,
];

// RFC 1951 Section 3.2.7 code-length alphabet order.
const ZF_CL_ORDER: i64[] = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
];

// ---------------------------------------------------------------------------
// Inflate (RFC 1951, RFC 1950, RFC 1952)
// ---------------------------------------------------------------------------

type ZfBitReader = {
  bytePos: i64;
  len: i64;
  bitBuf: i64;
  bitCount: i64;
  status: i64;
  errno: i64;
  message: string;
};

type ZfHuff = {
  table: i64[];
  rootBits: i64;
  empty: boolean;
};

function zfFail(
  br: Mut<ZfBitReader>,
  status: i64,
  errno: i64,
  message: string,
): void {
  if (br.status === 0) {
    br.status = status;
    br.errno = errno;
    br.message = message;
  }
}

function zfFill(data: Ref<u8[]>, br: Mut<ZfBitReader>): void {
  while (br.bitCount <= 48 && br.bytePos < br.len) {
    br.bitBuf = br.bitBuf | ((data[br.bytePos as usize] as i64) << br.bitCount);
    br.bytePos += 1;
    br.bitCount += 8;
  }
}

function zfReadBits(data: Ref<u8[]>, br: Mut<ZfBitReader>, n: i64): i64 {
  if (n === 0) return 0;
  if (br.bitCount < n) zfFill(data, br);
  if (br.bitCount < n) {
    zfFail(br, 1, ZF_Z_BUF_ERROR, "unexpected end of file");
    return 0;
  }
  const v = br.bitBuf & ((1 << n) - 1);
  br.bitBuf = br.bitBuf >> n;
  br.bitCount -= n;
  return v;
}

function zfAlignByte(br: Mut<ZfBitReader>): void {
  const drop = br.bitCount & 7;
  if (drop !== 0) {
    br.bitBuf = br.bitBuf >> drop;
    br.bitCount -= drop;
  }
}

function zfRewindBufferedBytes(br: Mut<ZfBitReader>): void {
  zfAlignByte(br);
  const wholeBytes = br.bitCount >> 3;
  br.bytePos -= wholeBytes;
  br.bitBuf = 0;
  br.bitCount = 0;
}

function zfBitReverse(code: i64, len: i64): i64 {
  let res: i64 = 0;
  let c = code;
  for (let i: i64 = 0; i < len; i++) {
    res = (res << 1) | (c & 1);
    c = c >> 1;
  }
  return res;
}

function zfBuildHuff(
  lengths: Ref<i64[]>,
  numSyms: i64,
  maxAllowedBits: i64,
  allowEmpty: boolean,
  allowSingle: boolean,
  br: Mut<ZfBitReader>,
): ZfHuff {
  let counts: i64[] = new Array(16).fill(0);
  let maxLen: i64 = 0;
  let nonZero: i64 = 0;
  for (let s: i64 = 0; s < numSyms; s++) {
    const l = lengths[s as usize];
    if (l < 0 || l > maxAllowedBits) {
      zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid code lengths set");
      return { table: [0], rootBits: 0, empty: true };
    }
    if (l > 0) {
      counts[l as usize] = counts[l as usize] + 1;
      if (l > maxLen) maxLen = l;
      nonZero += 1;
    }
  }
  if (nonZero === 0) {
    if (allowEmpty) {
      return { table: [0], rootBits: 0, empty: true };
    }
    zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid code lengths set");
    return { table: [0], rootBits: 0, empty: true };
  }

  // Validate Kraft inequality.
  let left: i64 = 1;
  for (let l: i64 = 1; l <= maxLen; l++) {
    left = (left << 1) - counts[l as usize];
    if (left < 0) {
      zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid code lengths set");
      return { table: [0], rootBits: 0, empty: true };
    }
  }
  if (left > 0) {
    if (!(allowSingle && maxLen === 1 && counts[1] === 1)) {
      zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid code lengths set");
      return { table: [0], rootBits: 0, empty: true };
    }
  }

  let offsets: i64[] = new Array(16).fill(0);
  let total: i64 = 0;
  for (let l: i64 = 1; l <= maxLen; l++) {
    offsets[l as usize] = total;
    total += counts[l as usize];
  }
  let sorted: i64[] = new Array(total).fill(0);
  let sortedLens: i64[] = new Array(total).fill(0);
  for (let s: i64 = 0; s < numSyms; s++) {
    const l = lengths[s as usize];
    if (l > 0) {
      const idx = offsets[l as usize];
      offsets[l as usize] = idx + 1;
      sorted[idx as usize] = s;
      sortedLens[idx as usize] = l;
    }
  }

  const rootBits: i64 = maxLen < 9 ? maxLen : 9;
  const rootSize: i64 = 1 << rootBits;
  const rootMask: i64 = rootSize - 1;
  let table: i64[] = new Array(rootSize).fill(0);
  let subMax: i64[] = new Array(rootSize).fill(0);

  // First pass: assign canonical codes, fill direct root entries, and track subtable sizes.
  let code: i64 = 0;
  let prevLen: i64 = 0;
  let revCodes: i64[] = new Array(total).fill(0);
  for (let i: i64 = 0; i < total; i++) {
    const l = sortedLens[i as usize];
    if (l > prevLen) {
      code = code << (l - prevLen);
      prevLen = l;
    }
    const rev = zfBitReverse(code, l);
    revCodes[i as usize] = rev;
    if (l <= rootBits) {
      const entry = (sorted[i as usize] << 8) | l;
      const step = 1 << l;
      for (let slot = rev; slot < rootSize; slot += step) {
        table[slot as usize] = entry;
      }
    } else {
      const prefix = rev & rootMask;
      const extra = l - rootBits;
      if (extra > subMax[prefix as usize]) {
        subMax[prefix as usize] = extra;
      }
    }
    code += 1;
  }

  // Allocate subtables for prefixes that have codes longer than rootBits.
  if (maxLen > rootBits) {
    for (let p: i64 = 0; p < rootSize; p++) {
      const sb = subMax[p as usize];
      if (sb > 0) {
        const subOff = table.length as i64;
        const subSize = 1 << sb;
        table[p as usize] = -((subOff << 8) | sb);
        for (let k: i64 = 0; k < subSize; k++) table.push(0);
      }
    }
    for (let i: i64 = 0; i < total; i++) {
      const l = sortedLens[i as usize];
      if (l > rootBits) {
        const rev = revCodes[i as usize];
        const prefix = rev & rootMask;
        const link = -table[prefix as usize];
        const subOff = link >> 8;
        const sb = link & 0xff;
        const subSize = 1 << sb;
        const extra = l - rootBits;
        const subIdx = rev >> rootBits;
        const entry = (sorted[i as usize] << 8) | extra;
        const step = 1 << extra;
        for (let slot = subIdx; slot < subSize; slot += step) {
          table[(subOff + slot) as usize] = entry;
        }
      }
    }
  }

  return { table, rootBits, empty: false };
}

function zfDecodeSym(
  data: Ref<u8[]>,
  br: Mut<ZfBitReader>,
  huff: Ref<ZfHuff>,
): i64 {
  if (huff.empty) {
    zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid distance code");
    return 0;
  }
  if (br.bitCount < 15) zfFill(data, br);
  const rootMask = (1 << huff.rootBits) - 1;
  const entry = huff.table[(br.bitBuf & rootMask) as usize];
  if (entry > 0) {
    const bits = entry & 0xff;
    if (br.bitCount < bits) {
      zfFail(br, 1, ZF_Z_BUF_ERROR, "unexpected end of file");
      return 0;
    }
    br.bitBuf = br.bitBuf >> bits;
    br.bitCount -= bits;
    return entry >> 8;
  }
  if (entry === 0) {
    zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid literal/length code");
    return 0;
  }
  const link = -entry;
  const subOff = link >> 8;
  const sb = link & 0xff;
  if (br.bitCount < huff.rootBits) {
    zfFail(br, 1, ZF_Z_BUF_ERROR, "unexpected end of file");
    return 0;
  }
  const subIdx = (br.bitBuf >> huff.rootBits) & ((1 << sb) - 1);
  const subEntry = huff.table[(subOff + subIdx) as usize];
  if (subEntry <= 0) {
    zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid literal/length code");
    return 0;
  }
  const totalBits = huff.rootBits + (subEntry & 0xff);
  if (br.bitCount < totalBits) {
    zfFail(br, 1, ZF_Z_BUF_ERROR, "unexpected end of file");
    return 0;
  }
  br.bitBuf = br.bitBuf >> totalBits;
  br.bitCount -= totalBits;
  return subEntry >> 8;
}

function zfBuildFixedLitLen(br: Mut<ZfBitReader>): ZfHuff {
  let lens: i64[] = new Array(288).fill(0);
  for (let i: i64 = 0; i <= 143; i++) lens[i as usize] = 8;
  for (let i: i64 = 144; i <= 255; i++) lens[i as usize] = 9;
  for (let i: i64 = 256; i <= 279; i++) lens[i as usize] = 7;
  for (let i: i64 = 280; i <= 287; i++) lens[i as usize] = 8;
  return zfBuildHuff(lens, 288, 15, false, false, br);
}

function zfBuildFixedDist(br: Mut<ZfBitReader>): ZfHuff {
  let lens: i64[] = new Array(32).fill(5);
  return zfBuildHuff(lens, 32, 15, false, false, br);
}

function zfInflateHuffmanBlock(
  data: Ref<u8[]>,
  br: Mut<ZfBitReader>,
  litHuff: Ref<ZfHuff>,
  distHuff: Ref<ZfHuff>,
  dict: Ref<u8[]>,
  dictStart: i64,
  dictLen: i64,
  memberOutStart: i64,
  windowSize: i64,
  limit: i64,
  out: Mut<u8[]>,
): void {
  while (true) {
    const sym = zfDecodeSym(data, br, litHuff);
    if (br.status !== 0) return;
    if (sym < 256) {
      if ((out.length as i64) + 1 > limit) {
        zfFail(br, 2, 0, "");
        return;
      }
      out.push(sym as u8);
    } else if (sym === 256) {
      return;
    } else if (sym <= 285) {
      const lenIdx = sym - 257;
      const extraLenBits = ZF_LEN_EXTRA[lenIdx as usize];
      const matchLen =
        ZF_LEN_BASE[lenIdx as usize] + zfReadBits(data, br, extraLenBits);
      if (br.status !== 0) return;
      const distSym = zfDecodeSym(data, br, distHuff);
      if (br.status !== 0) return;
      if (distSym > 29) {
        zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid distance code");
        return;
      }
      const extraDistBits = ZF_DIST_EXTRA[distSym as usize];
      const dist =
        ZF_DIST_BASE[distSym as usize] + zfReadBits(data, br, extraDistBits);
      if (br.status !== 0) return;
      if (windowSize > 0 && dist > windowSize) {
        zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid distance too far back");
        return;
      }
      const curOutLen = out.length as i64;
      const memberProduced = curOutLen - memberOutStart;
      if (dist > memberProduced + dictLen) {
        zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid distance too far back");
        return;
      }
      if (curOutLen + matchLen > limit) {
        zfFail(br, 2, 0, "");
        return;
      }
      if (dist <= memberProduced) {
        const srcBase = curOutLen - dist;
        for (let i: i64 = 0; i < matchLen; i++) {
          out.push(out[(srcBase + i) as usize]);
        }
      } else {
        // Back-reference reaches into preset dictionary before memberOutStart.
        for (let i: i64 = 0; i < matchLen; i++) {
          const back = dist - i;
          if (back > memberProduced) {
            const dIdx = dictStart + dictLen - (back - memberProduced);
            out.push(dict[dIdx as usize]);
          } else {
            out.push(out[(curOutLen - back) as usize]);
          }
        }
      }
    } else {
      zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid literal/length code");
      return;
    }
  }
}

function zfInflateDeflate(
  data: Ref<u8[]>,
  br: Mut<ZfBitReader>,
  dict: Ref<u8[]>,
  dictStart: i64,
  dictLen: i64,
  memberOutStart: i64,
  windowSize: i64,
  limit: i64,
  out: Mut<u8[]>,
): void {
  let fixedReady = false;
  let fixedLit: ZfHuff = { table: [0], rootBits: 0, empty: true };
  let fixedDist: ZfHuff = { table: [0], rootBits: 0, empty: true };

  while (true) {
    const bfinal = zfReadBits(data, br, 1);
    const btype = zfReadBits(data, br, 2);
    if (br.status !== 0) return;

    if (btype === 0) {
      // Stored block.
      zfAlignByte(br);
      const len = zfReadBits(data, br, 16);
      const nlen = zfReadBits(data, br, 16);
      if (br.status !== 0) return;
      if ((len ^ nlen) !== 0xffff) {
        zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid stored block lengths");
        return;
      }
      if ((out.length as i64) + len > limit) {
        zfFail(br, 2, 0, "");
        return;
      }
      zfRewindBufferedBytes(br);
      if (br.len - br.bytePos < len) {
        zfFail(br, 1, ZF_Z_BUF_ERROR, "unexpected end of file");
        return;
      }
      const end = br.bytePos + len;
      for (let i = br.bytePos; i < end; i++) {
        out.push(data[i as usize]);
      }
      br.bytePos = end;
    } else if (btype === 1) {
      // Fixed Huffman block.
      if (!fixedReady) {
        fixedLit = zfBuildFixedLitLen(br);
        fixedDist = zfBuildFixedDist(br);
        if (br.status !== 0) return;
        fixedReady = true;
      }
      zfInflateHuffmanBlock(
        data,
        br,
        fixedLit,
        fixedDist,
        dict,
        dictStart,
        dictLen,
        memberOutStart,
        windowSize,
        limit,
        out,
      );
      if (br.status !== 0) return;
    } else if (btype === 2) {
      // Dynamic Huffman block.
      const hlit = zfReadBits(data, br, 5) + 257;
      const hdist = zfReadBits(data, br, 5) + 1;
      const hclen = zfReadBits(data, br, 4) + 4;
      if (br.status !== 0) return;
      if (hlit > 286 || hdist > 30) {
        zfFail(br, 1, ZF_Z_DATA_ERROR, "too many length or distance symbols");
        return;
      }
      let clLens: i64[] = new Array(19).fill(0);
      for (let i: i64 = 0; i < hclen; i++) {
        clLens[ZF_CL_ORDER[i as usize] as usize] = zfReadBits(data, br, 3);
      }
      if (br.status !== 0) return;
      const clHuff = zfBuildHuff(clLens, 19, 7, false, true, br);
      if (br.status !== 0) return;

      const totalCodes = hlit + hdist;
      let codeLens: i64[] = new Array(totalCodes).fill(0);
      let idx: i64 = 0;
      while (idx < totalCodes) {
        const sym = zfDecodeSym(data, br, clHuff);
        if (br.status !== 0) return;
        if (sym < 16) {
          codeLens[idx as usize] = sym;
          idx += 1;
        } else if (sym === 16) {
          if (idx === 0) {
            zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid bit length repeat");
            return;
          }
          const repeat = zfReadBits(data, br, 2) + 3;
          if (br.status !== 0) return;
          if (idx + repeat > totalCodes) {
            zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid bit length repeat");
            return;
          }
          const prev = codeLens[(idx - 1) as usize];
          for (let k: i64 = 0; k < repeat; k++) {
            codeLens[idx as usize] = prev;
            idx += 1;
          }
        } else if (sym === 17) {
          const repeat = zfReadBits(data, br, 3) + 3;
          if (br.status !== 0) return;
          if (idx + repeat > totalCodes) {
            zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid bit length repeat");
            return;
          }
          idx += repeat;
        } else if (sym === 18) {
          const repeat = zfReadBits(data, br, 7) + 11;
          if (br.status !== 0) return;
          if (idx + repeat > totalCodes) {
            zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid bit length repeat");
            return;
          }
          idx += repeat;
        } else {
          zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid code lengths set");
          return;
        }
      }

      if (codeLens[256] === 0) {
        zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid code -- missing end-of-block");
        return;
      }

      let litLens: i64[] = new Array(hlit).fill(0);
      for (let i: i64 = 0; i < hlit; i++)
        litLens[i as usize] = codeLens[i as usize];
      let distLens: i64[] = new Array(hdist).fill(0);
      for (let i: i64 = 0; i < hdist; i++) {
        distLens[i as usize] = codeLens[(hlit + i) as usize];
      }

      const litHuff = zfBuildHuff(litLens, hlit, 15, false, true, br);
      if (br.status !== 0) return;
      const distHuff = zfBuildHuff(distLens, hdist, 15, true, true, br);
      if (br.status !== 0) return;

      zfInflateHuffmanBlock(
        data,
        br,
        litHuff,
        distHuff,
        dict,
        dictStart,
        dictLen,
        memberOutStart,
        windowSize,
        limit,
        out,
      );
      if (br.status !== 0) return;
    } else {
      zfFail(br, 1, ZF_Z_DATA_ERROR, "invalid block type");
      return;
    }

    if (bfinal === 1) break;
  }
}

function zfReadU16LE(data: Ref<u8[]>, pos: i64): i64 {
  return (data[pos as usize] as i64) | ((data[(pos + 1) as usize] as i64) << 8);
}

function zfReadU32LE(data: Ref<u8[]>, pos: i64): i64 {
  return (
    (data[pos as usize] as i64) |
    ((data[(pos + 1) as usize] as i64) << 8) |
    ((data[(pos + 2) as usize] as i64) << 16) |
    ((data[(pos + 3) as usize] as i64) << 24)
  );
}

function zfReadU32BE(data: Ref<u8[]>, pos: i64): i64 {
  return (
    ((data[pos as usize] as i64) << 24) |
    ((data[(pos + 1) as usize] as i64) << 16) |
    ((data[(pos + 2) as usize] as i64) << 8) |
    (data[(pos + 3) as usize] as i64)
  );
}

function zfInflateRaw(
  input: Ref<u8[]>,
  windowBits: i64,
  dictionary: Ref<u8[]>,
  limit: i64,
): ZlibResult {
  const windowSize: i64 = windowBits > 0 ? 1 << windowBits : 32768;
  const fullDictLen = dictionary.length as i64;
  const dictLen = fullDictLen > windowSize ? windowSize : fullDictLen;
  const dictStart = fullDictLen - dictLen;
  let br: ZfBitReader = {
    bytePos: 0,
    len: input.length as i64,
    bitBuf: 0,
    bitCount: 0,
    status: 0,
    errno: 0,
    message: "",
  };
  let out: u8[] = [];
  zfInflateDeflate(
    input,
    br,
    dictionary,
    dictStart,
    dictLen,
    0,
    windowSize,
    limit,
    out,
  );
  if (br.status !== 0) {
    return { status: br.status, errno: br.errno, message: br.message, out: [] };
  }
  return { status: 0, errno: 0, message: "", out };
}

function zfInflateZlib(
  input: Ref<u8[]>,
  reqWindowBits: i64,
  dictionary: Ref<u8[]>,
  limit: i64,
): ZlibResult {
  const n = input.length as i64;
  if (n < 2) {
    return {
      status: 1,
      errno: ZF_Z_BUF_ERROR,
      message: "unexpected end of file",
      out: [],
    };
  }
  const cmf = input[0] as i64;
  const flg = input[1] as i64;
  if (((cmf << 8) | flg) % 31 !== 0) {
    return {
      status: 1,
      errno: ZF_Z_DATA_ERROR,
      message: "incorrect header check",
      out: [],
    };
  }
  if ((cmf & 0x0f) !== 8) {
    return {
      status: 1,
      errno: ZF_Z_DATA_ERROR,
      message: "unknown compression method",
      out: [],
    };
  }
  const cinfo = (cmf >> 4) & 0x0f;
  if (cinfo > 7) {
    return {
      status: 1,
      errno: ZF_Z_DATA_ERROR,
      message: "invalid window size",
      out: [],
    };
  }
  const streamWbits = cinfo + 8;
  if (reqWindowBits > 0 && streamWbits > reqWindowBits) {
    return {
      status: 1,
      errno: ZF_Z_DATA_ERROR,
      message: "invalid window size",
      out: [],
    };
  }
  const windowSize: i64 = 1 << streamWbits;
  let pos: i64 = 2;
  let dictStart: i64 = 0;
  let dictLen: i64 = 0;
  if ((flg & 0x20) !== 0) {
    if (n < 6) {
      return {
        status: 1,
        errno: ZF_Z_BUF_ERROR,
        message: "unexpected end of file",
        out: [],
      };
    }
    const dictId = zfReadU32BE(input, 2);
    pos = 6;
    if (dictionary.length === 0) {
      return {
        status: 1,
        errno: ZF_Z_NEED_DICT,
        message: "Missing dictionary",
        out: [],
      };
    }
    const actualId = zlibAdler32(1, dictionary);
    if (actualId !== dictId) {
      return {
        status: 1,
        errno: ZF_Z_NEED_DICT,
        message: "Bad dictionary",
        out: [],
      };
    }
    const fullDictLen = dictionary.length as i64;
    dictLen = fullDictLen > windowSize ? windowSize : fullDictLen;
    dictStart = fullDictLen - dictLen;
  }

  let br: ZfBitReader = {
    bytePos: pos,
    len: n,
    bitBuf: 0,
    bitCount: 0,
    status: 0,
    errno: 0,
    message: "",
  };
  let out: u8[] = [];
  zfInflateDeflate(
    input,
    br,
    dictionary,
    dictStart,
    dictLen,
    0,
    windowSize,
    limit,
    out,
  );
  if (br.status !== 0) {
    return { status: br.status, errno: br.errno, message: br.message, out: [] };
  }
  zfRewindBufferedBytes(br);
  if (n - br.bytePos < 4) {
    return {
      status: 1,
      errno: ZF_Z_BUF_ERROR,
      message: "unexpected end of file",
      out: [],
    };
  }
  const expectedAdler = zfReadU32BE(input, br.bytePos);
  const actualAdler = zlibAdler32(1, out);
  if (actualAdler !== expectedAdler) {
    return {
      status: 1,
      errno: ZF_Z_DATA_ERROR,
      message: "incorrect data check",
      out: [],
    };
  }
  return { status: 0, errno: 0, message: "", out };
}

function zfInflateGzip(
  input: Ref<u8[]>,
  reqWindowBits: i64,
  limit: i64,
): ZlibResult {
  const n = input.length as i64;
  if (n === 0) {
    return {
      status: 1,
      errno: ZF_Z_BUF_ERROR,
      message: "unexpected end of file",
      out: [],
    };
  }
  const windowSize: i64 = reqWindowBits > 0 ? 1 << reqWindowBits : 32768;
  const emptyDict: u8[] = [];
  let out: u8[] = [];
  let pos: i64 = 0;

  while (pos < n) {
    const headerStart = pos;
    if (n - pos < 10) {
      return {
        status: 1,
        errno: ZF_Z_BUF_ERROR,
        message: "unexpected end of file",
        out: [],
      };
    }
    const id1 = input[pos as usize] as i64;
    const id2 = input[(pos + 1) as usize] as i64;
    if (id1 !== 0x1f || id2 !== 0x8b) {
      return {
        status: 1,
        errno: ZF_Z_DATA_ERROR,
        message: "incorrect header check",
        out: [],
      };
    }
    const cm = input[(pos + 2) as usize] as i64;
    if (cm !== 8) {
      return {
        status: 1,
        errno: ZF_Z_DATA_ERROR,
        message: "unknown compression method",
        out: [],
      };
    }
    const flg = input[(pos + 3) as usize] as i64;
    if ((flg & 0xe0) !== 0) {
      return {
        status: 1,
        errno: ZF_Z_DATA_ERROR,
        message: "unknown header flags set",
        out: [],
      };
    }
    pos += 10;

    // FEXTRA
    if ((flg & 0x04) !== 0) {
      if (n - pos < 2) {
        return {
          status: 1,
          errno: ZF_Z_BUF_ERROR,
          message: "unexpected end of file",
          out: [],
        };
      }
      const xlen = zfReadU16LE(input, pos);
      pos += 2;
      if (n - pos < xlen) {
        return {
          status: 1,
          errno: ZF_Z_BUF_ERROR,
          message: "unexpected end of file",
          out: [],
        };
      }
      pos += xlen;
    }

    // FNAME (NUL-terminated)
    if ((flg & 0x08) !== 0) {
      while (pos < n && input[pos as usize] !== (0 as u8)) pos += 1;
      if (pos >= n) {
        return {
          status: 1,
          errno: ZF_Z_BUF_ERROR,
          message: "unexpected end of file",
          out: [],
        };
      }
      pos += 1;
    }

    // FCOMMENT (NUL-terminated)
    if ((flg & 0x10) !== 0) {
      while (pos < n && input[pos as usize] !== (0 as u8)) pos += 1;
      if (pos >= n) {
        return {
          status: 1,
          errno: ZF_Z_BUF_ERROR,
          message: "unexpected end of file",
          out: [],
        };
      }
      pos += 1;
    }

    // FHCRC
    if ((flg & 0x02) !== 0) {
      if (n - pos < 2) {
        return {
          status: 1,
          errno: ZF_Z_BUF_ERROR,
          message: "unexpected end of file",
          out: [],
        };
      }
      const expectedHcrc = zfReadU16LE(input, pos);
      const actualHcrc = zfCrc32Range(0, input, headerStart, pos) & 0xffff;
      if (actualHcrc !== expectedHcrc) {
        return {
          status: 1,
          errno: ZF_Z_DATA_ERROR,
          message: "header crc mismatch",
          out: [],
        };
      }
      pos += 2;
    }

    const memberOutStart = out.length as i64;
    let br: ZfBitReader = {
      bytePos: pos,
      len: n,
      bitBuf: 0,
      bitCount: 0,
      status: 0,
      errno: 0,
      message: "",
    };
    zfInflateDeflate(
      input,
      br,
      emptyDict,
      0,
      0,
      memberOutStart,
      windowSize,
      limit,
      out,
    );
    if (br.status !== 0) {
      return {
        status: br.status,
        errno: br.errno,
        message: br.message,
        out: [],
      };
    }
    zfRewindBufferedBytes(br);
    pos = br.bytePos;
    if (n - pos < 8) {
      return {
        status: 1,
        errno: ZF_Z_BUF_ERROR,
        message: "unexpected end of file",
        out: [],
      };
    }
    const expectedCrc = zfReadU32LE(input, pos);
    const expectedIsize = zfReadU32LE(input, pos + 4);
    pos += 8;

    const memberOutEnd = out.length as i64;
    const actualCrc = zfCrc32Range(0, out, memberOutStart, memberOutEnd);
    if (actualCrc !== expectedCrc) {
      return {
        status: 1,
        errno: ZF_Z_DATA_ERROR,
        message: "incorrect data check",
        out: [],
      };
    }
    const actualIsize = (memberOutEnd - memberOutStart) & 0xffffffff;
    if (actualIsize !== expectedIsize) {
      return {
        status: 1,
        errno: ZF_Z_DATA_ERROR,
        message: "incorrect length check",
        out: [],
      };
    }

    // Trailing zero bytes are padding; any non-zero byte starts another gzip member.
    if (pos >= n || input[pos as usize] === (0 as u8)) break;
  }

  return { status: 0, errno: 0, message: "", out };
}

// ---------------------------------------------------------------------------
// Deflate (RFC 1951, RFC 1950, RFC 1952)
// ---------------------------------------------------------------------------

type ZfBitWriter = {
  out: u8[];
  bitBuf: i64;
  bitCount: i64;
};

function zfWriteBits(bw: Mut<ZfBitWriter>, val: i64, n: i64): void {
  if (n === 0) return;
  bw.bitBuf = bw.bitBuf | ((val & ((1 << n) - 1)) << bw.bitCount);
  bw.bitCount += n;
  while (bw.bitCount >= 8) {
    bw.out.push((bw.bitBuf & 0xff) as u8);
    bw.bitBuf = bw.bitBuf >> 8;
    bw.bitCount -= 8;
  }
}

function zfFlushBits(bw: Mut<ZfBitWriter>): void {
  if (bw.bitCount > 0) {
    bw.out.push((bw.bitBuf & 0xff) as u8);
    bw.bitBuf = 0;
    bw.bitCount = 0;
  }
}

function zfWriteU16LE(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
}

function zfWriteU32LE(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 24) & 0xff) as u8);
}

function zfWriteU32BE(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 24) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push((v & 0xff) as u8);
}

function zfLenCode(len: i64): i64 {
  if (len === 258) return 28;
  let lo: i64 = 0;
  let hi: i64 = 27;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (ZF_LEN_BASE[mid as usize] <= len) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

function zfDistCode(dist: i64): i64 {
  let lo: i64 = 0;
  let hi: i64 = 29;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (ZF_DIST_BASE[mid as usize] <= dist) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

// Compute length-limited canonical Huffman code lengths from symbol frequencies.
function zfBuildCodeLengths(
  freqs: Ref<i64[]>,
  numSyms: i64,
  maxBits: i64,
): i64[] {
  let lens: i64[] = new Array(numSyms).fill(0);
  let activeSyms: i64[] = [];
  for (let s: i64 = 0; s < numSyms; s++) {
    if (freqs[s as usize] > 0) activeSyms.push(s);
  }
  const n = activeSyms.length as i64;
  if (n === 0) return lens;
  if (n === 1) {
    lens[activeSyms[0] as usize] = 1;
    return lens;
  }

  // Min-heap of node indices ordered by (weight, depth) using a 1-based heap.
  const totalNodes = 2 * n - 1;
  let weight: i64[] = new Array(totalNodes).fill(0);
  let depth: i64[] = new Array(totalNodes).fill(0);
  let parent: i64[] = new Array(totalNodes).fill(-1);
  let heap: i64[] = new Array(n + 1).fill(0);
  let heapSize: i64 = 0;

  for (let i: i64 = 0; i < n; i++) {
    weight[i as usize] = freqs[activeSyms[i as usize] as usize];
    heapSize += 1;
    let cur = heapSize;
    heap[cur as usize] = i;
    while (cur > 1) {
      const p = cur >> 1;
      const a = heap[cur as usize];
      const b = heap[p as usize];
      if (
        weight[a as usize] < weight[b as usize] ||
        (weight[a as usize] === weight[b as usize] &&
          depth[a as usize] < depth[b as usize])
      ) {
        heap[cur as usize] = b;
        heap[p as usize] = a;
        cur = p;
      } else {
        break;
      }
    }
  }

  let nextNode = n;
  while (heapSize > 1) {
    // Pop smallest (a).
    const a = heap[1];
    heap[1] = heap[heapSize as usize];
    heapSize -= 1;
    let cur: i64 = 1;
    while (true) {
      const l = cur << 1;
      const r = l + 1;
      let best = cur;
      if (l <= heapSize) {
        const nl = heap[l as usize];
        const nb = heap[best as usize];
        if (
          weight[nl as usize] < weight[nb as usize] ||
          (weight[nl as usize] === weight[nb as usize] &&
            depth[nl as usize] < depth[nb as usize])
        ) {
          best = l;
        }
      }
      if (r <= heapSize) {
        const nr = heap[r as usize];
        const nb = heap[best as usize];
        if (
          weight[nr as usize] < weight[nb as usize] ||
          (weight[nr as usize] === weight[nb as usize] &&
            depth[nr as usize] < depth[nb as usize])
        ) {
          best = r;
        }
      }
      if (best === cur) break;
      const tmp = heap[cur as usize];
      heap[cur as usize] = heap[best as usize];
      heap[best as usize] = tmp;
      cur = best;
    }

    // Pop second smallest (b).
    const b = heap[1];
    heap[1] = heap[heapSize as usize];
    heapSize -= 1;
    cur = 1;
    while (true) {
      const l = cur << 1;
      const r = l + 1;
      let best = cur;
      if (l <= heapSize) {
        const nl = heap[l as usize];
        const nb = heap[best as usize];
        if (
          weight[nl as usize] < weight[nb as usize] ||
          (weight[nl as usize] === weight[nb as usize] &&
            depth[nl as usize] < depth[nb as usize])
        ) {
          best = l;
        }
      }
      if (r <= heapSize) {
        const nr = heap[r as usize];
        const nb = heap[best as usize];
        if (
          weight[nr as usize] < weight[nb as usize] ||
          (weight[nr as usize] === weight[nb as usize] &&
            depth[nr as usize] < depth[nb as usize])
        ) {
          best = r;
        }
      }
      if (best === cur) break;
      const tmp = heap[cur as usize];
      heap[cur as usize] = heap[best as usize];
      heap[best as usize] = tmp;
      cur = best;
    }

    weight[nextNode as usize] = weight[a as usize] + weight[b as usize];
    const da = depth[a as usize];
    const db = depth[b as usize];
    depth[nextNode as usize] = (da > db ? da : db) + 1;
    parent[a as usize] = nextNode;
    parent[b as usize] = nextNode;

    // Push combined node.
    heapSize += 1;
    cur = heapSize;
    heap[cur as usize] = nextNode;
    while (cur > 1) {
      const p = cur >> 1;
      const ca = heap[cur as usize];
      const cb = heap[p as usize];
      if (
        weight[ca as usize] < weight[cb as usize] ||
        (weight[ca as usize] === weight[cb as usize] &&
          depth[ca as usize] < depth[cb as usize])
      ) {
        heap[cur as usize] = cb;
        heap[p as usize] = ca;
        cur = p;
      } else {
        break;
      }
    }
    nextNode += 1;
  }

  // Compute leaf depths and clamp to maxBits.
  let leafLen: i64[] = new Array(n).fill(0);
  let overflowed = false;
  for (let i: i64 = 0; i < n; i++) {
    let d: i64 = 0;
    let p = parent[i as usize];
    while (p >= 0) {
      d += 1;
      p = parent[p as usize];
    }
    if (d > maxBits) {
      d = maxBits;
      overflowed = true;
    }
    leafLen[i as usize] = d;
  }

  if (overflowed) {
    const target: i64 = 1 << maxBits;
    let kraft: i64 = 0;
    for (let i: i64 = 0; i < n; i++) {
      kraft += 1 << (maxBits - leafLen[i as usize]);
    }
    // Reduce over-subscribed tree by lengthening the longest code < maxBits.
    while (kraft > target) {
      let bestIdx: i64 = -1;
      let bestLen: i64 = 0;
      let bestFreq: i64 = 0;
      for (let i: i64 = 0; i < n; i++) {
        const l = leafLen[i as usize];
        if (l < maxBits) {
          const f = weight[i as usize];
          if (bestIdx < 0 || l > bestLen || (l === bestLen && f < bestFreq)) {
            bestIdx = i;
            bestLen = l;
            bestFreq = f;
          }
        }
      }
      if (bestIdx < 0) break;
      leafLen[bestIdx as usize] = bestLen + 1;
      kraft -= 1 << (maxBits - bestLen - 1);
    }
    // Fill any remaining Kraft slack by shortening the highest-frequency eligible code.
    while (kraft < target) {
      let bestIdx: i64 = -1;
      let bestFreq: i64 = -1;
      let bestLen: i64 = 0;
      for (let i: i64 = 0; i < n; i++) {
        const l = leafLen[i as usize];
        if (l > 1) {
          const add = 1 << (maxBits - l);
          if (kraft + add <= target) {
            const f = weight[i as usize];
            if (bestIdx < 0 || f > bestFreq) {
              bestIdx = i;
              bestFreq = f;
              bestLen = l;
            }
          }
        }
      }
      if (bestIdx < 0) break;
      leafLen[bestIdx as usize] = bestLen - 1;
      kraft += 1 << (maxBits - bestLen);
    }
  }

  for (let i: i64 = 0; i < n; i++) {
    lens[activeSyms[i as usize] as usize] = leafLen[i as usize];
  }
  return lens;
}

// Assign bit-reversed canonical Huffman codes from code lengths.
function zfCanonicalCodes(lens: Ref<i64[]>, numSyms: i64): i64[] {
  let counts: i64[] = new Array(16).fill(0);
  let maxLen: i64 = 0;
  for (let s: i64 = 0; s < numSyms; s++) {
    const l = lens[s as usize];
    if (l > 0) {
      counts[l as usize] = counts[l as usize] + 1;
      if (l > maxLen) maxLen = l;
    }
  }
  let nextCode: i64[] = new Array(16).fill(0);
  let code: i64 = 0;
  for (let bits: i64 = 1; bits <= maxLen; bits++) {
    code = (code + counts[(bits - 1) as usize]) << 1;
    nextCode[bits as usize] = code;
  }
  let codes: i64[] = new Array(numSyms).fill(0);
  for (let s: i64 = 0; s < numSyms; s++) {
    const l = lens[s as usize];
    if (l > 0) {
      const c = nextCode[l as usize];
      nextCode[l as usize] = c + 1;
      codes[s as usize] = zfBitReverse(c, l);
    }
  }
  return codes;
}

function zfFixedLitLenLengths(): i64[] {
  let lens: i64[] = new Array(288).fill(0);
  for (let i: i64 = 0; i <= 143; i++) lens[i as usize] = 8;
  for (let i: i64 = 144; i <= 255; i++) lens[i as usize] = 9;
  for (let i: i64 = 256; i <= 279; i++) lens[i as usize] = 7;
  for (let i: i64 = 280; i <= 287; i++) lens[i as usize] = 8;
  return lens;
}

function zfFixedDistLengths(): i64[] {
  return new Array(30).fill(5);
}

function zfEmitStoredBlocks(
  bw: Mut<ZfBitWriter>,
  buf: Ref<u8[]>,
  start: i64,
  end: i64,
  isFinal: boolean,
): void {
  let pos = start;
  if (pos === end) {
    zfWriteBits(bw, isFinal ? 1 : 0, 1);
    zfWriteBits(bw, 0, 2);
    zfFlushBits(bw);
    zfWriteU16LE(bw.out, 0);
    zfWriteU16LE(bw.out, 0xffff);
    return;
  }
  while (pos < end) {
    let chunk = end - pos;
    if (chunk > 65535) chunk = 65535;
    const last = isFinal && pos + chunk === end;
    zfWriteBits(bw, last ? 1 : 0, 1);
    zfWriteBits(bw, 0, 2);
    zfFlushBits(bw);
    zfWriteU16LE(bw.out, chunk);
    zfWriteU16LE(bw.out, chunk ^ 0xffff);
    const stop = pos + chunk;
    for (let i = pos; i < stop; i++) {
      bw.out.push(buf[i as usize]);
    }
    pos = stop;
  }
}

function zfEmitTokens(
  bw: Mut<ZfBitWriter>,
  symBuf: Ref<i64[]>,
  distBuf: Ref<i64[]>,
  litCodes: Ref<i64[]>,
  litLens: Ref<i64[]>,
  distCodes: Ref<i64[]>,
  distLens: Ref<i64[]>,
): void {
  const count = symBuf.length as i64;
  for (let i: i64 = 0; i < count; i++) {
    const d = distBuf[i as usize];
    const s = symBuf[i as usize];
    if (d === 0) {
      zfWriteBits(bw, litCodes[s as usize], litLens[s as usize]);
    } else {
      const lIdx = zfLenCode(s);
      const lSym = 257 + lIdx;
      zfWriteBits(bw, litCodes[lSym as usize], litLens[lSym as usize]);
      const lExtra = ZF_LEN_EXTRA[lIdx as usize];
      if (lExtra > 0) {
        zfWriteBits(bw, s - ZF_LEN_BASE[lIdx as usize], lExtra);
      }
      const dIdx = zfDistCode(d);
      zfWriteBits(bw, distCodes[dIdx as usize], distLens[dIdx as usize]);
      const dExtra = ZF_DIST_EXTRA[dIdx as usize];
      if (dExtra > 0) {
        zfWriteBits(bw, d - ZF_DIST_BASE[dIdx as usize], dExtra);
      }
    }
  }
  // End-of-block symbol 256.
  zfWriteBits(bw, litCodes[256], litLens[256]);
}

function zfFlushDeflateBlock(
  bw: Mut<ZfBitWriter>,
  buf: Ref<u8[]>,
  rawStart: i64,
  rawEnd: i64,
  symBuf: Ref<i64[]>,
  distBuf: Ref<i64[]>,
  strategy: i64,
  isFinal: boolean,
  fixedLitLens: Ref<i64[]>,
  fixedLitCodes: Ref<i64[]>,
  fixedDistLens: Ref<i64[]>,
  fixedDistCodes: Ref<i64[]>,
): void {
  const rawLen = rawEnd - rawStart;
  const count = symBuf.length as i64;

  // Count literal/length and distance frequencies, plus extra bits.
  let litFreq: i64[] = new Array(286).fill(0);
  let distFreq: i64[] = new Array(30).fill(0);
  litFreq[256] = 1;
  let extraBitsTotal: i64 = 0;
  let anyDist = false;

  for (let i: i64 = 0; i < count; i++) {
    const d = distBuf[i as usize];
    const s = symBuf[i as usize];
    if (d === 0) {
      litFreq[s as usize] = litFreq[s as usize] + 1;
    } else {
      const lIdx = zfLenCode(s);
      const lSym = 257 + lIdx;
      litFreq[lSym as usize] = litFreq[lSym as usize] + 1;
      extraBitsTotal += ZF_LEN_EXTRA[lIdx as usize];
      const dIdx = zfDistCode(d);
      distFreq[dIdx as usize] = distFreq[dIdx as usize] + 1;
      extraBitsTotal += ZF_DIST_EXTRA[dIdx as usize];
      anyDist = true;
    }
  }

  // Compute fixed Huffman block bit cost (excluding 3-bit header).
  let fixedBits: i64 = extraBitsTotal;
  for (let s: i64 = 0; s < 286; s++) {
    if (litFreq[s as usize] > 0) {
      fixedBits += litFreq[s as usize] * fixedLitLens[s as usize];
    }
  }
  for (let s: i64 = 0; s < 30; s++) {
    if (distFreq[s as usize] > 0) {
      fixedBits += distFreq[s as usize] * 5;
    }
  }

  // Stored block bit cost (if block fits in 65535 bytes and strategy != Z_FIXED).
  const padBits = (8 - ((bw.bitCount + 3) & 7)) & 7;
  const storedBits: i64 =
    strategy !== 4 && rawLen <= 65535
      ? padBits + 32 + rawLen * 8
      : 9007199254740991;

  // Build dynamic Huffman trees unless strategy === Z_FIXED (4).
  let dynBits: i64 = 9007199254740991;
  let dynLitLens: i64[] = [];
  let dynDistLens: i64[] = [];
  let hlit: i64 = 257;
  let hdist: i64 = 1;
  let hclen: i64 = 4;
  let clLens: i64[] = [];
  let rleSyms: i64[] = [];
  let rleExtra: i64[] = [];

  if (strategy !== 4 && count > 0) {
    if (!anyDist) distFreq[0] = 1;
    dynLitLens = zfBuildCodeLengths(litFreq, 286, 15);
    dynDistLens = zfBuildCodeLengths(distFreq, 30, 15);

    hlit = 286;
    while (hlit > 257 && dynLitLens[(hlit - 1) as usize] === 0) hlit -= 1;
    hdist = 30;
    while (hdist > 1 && dynDistLens[(hdist - 1) as usize] === 0) hdist -= 1;

    // Combine code lengths and RLE-encode with symbols 0..18.
    const combLen = hlit + hdist;
    let combined: i64[] = new Array(combLen).fill(0);
    for (let i: i64 = 0; i < hlit; i++) {
      combined[i as usize] = dynLitLens[i as usize];
    }
    for (let i: i64 = 0; i < hdist; i++) {
      combined[(hlit + i) as usize] = dynDistLens[i as usize];
    }

    let clFreq: i64[] = new Array(19).fill(0);
    let i: i64 = 0;
    while (i < combLen) {
      const val = combined[i as usize];
      let run: i64 = 1;
      while (i + run < combLen && combined[(i + run) as usize] === val) {
        run += 1;
      }
      if (val === 0) {
        while (run >= 11) {
          const take = run > 138 ? 138 : run;
          rleSyms.push(18);
          rleExtra.push(take - 11);
          clFreq[18] = clFreq[18] + 1;
          run -= take;
        }
        while (run >= 3) {
          const take = run > 10 ? 10 : run;
          rleSyms.push(17);
          rleExtra.push(take - 3);
          clFreq[17] = clFreq[17] + 1;
          run -= take;
        }
        while (run > 0) {
          rleSyms.push(0);
          rleExtra.push(0);
          clFreq[0] = clFreq[0] + 1;
          run -= 1;
        }
      } else {
        rleSyms.push(val);
        rleExtra.push(0);
        clFreq[val as usize] = clFreq[val as usize] + 1;
        run -= 1;
        while (run >= 3) {
          const take = run > 6 ? 6 : run;
          rleSyms.push(16);
          rleExtra.push(take - 3);
          clFreq[16] = clFreq[16] + 1;
          run -= take;
        }
        while (run > 0) {
          rleSyms.push(val);
          rleExtra.push(0);
          clFreq[val as usize] = clFreq[val as usize] + 1;
          run -= 1;
        }
      }
      i += 1;
      while (i < combLen && combined[i as usize] === val) i += 1;
    }

    let clActive: i64 = 0;
    for (let k: i64 = 0; k < 19; k++) {
      if (clFreq[k as usize] > 0) clActive += 1;
    }
    if (clActive >= 2) {
      clLens = zfBuildCodeLengths(clFreq, 19, 7);
      hclen = 19;
      while (
        hclen > 4 &&
        clLens[ZF_CL_ORDER[(hclen - 1) as usize] as usize] === 0
      ) {
        hclen -= 1;
      }

      let treeBits: i64 = 14 + hclen * 3;
      const rleCount = rleSyms.length as i64;
      for (let k: i64 = 0; k < rleCount; k++) {
        const sym = rleSyms[k as usize];
        treeBits += clLens[sym as usize];
        if (sym === 16) treeBits += 2;
        else if (sym === 17) treeBits += 3;
        else if (sym === 18) treeBits += 7;
      }
      let dataBits: i64 = extraBitsTotal;
      for (let s: i64 = 0; s < 286; s++) {
        if (litFreq[s as usize] > 0) {
          dataBits += litFreq[s as usize] * dynLitLens[s as usize];
        }
      }
      if (anyDist) {
        for (let s: i64 = 0; s < 30; s++) {
          if (distFreq[s as usize] > 0) {
            dataBits += distFreq[s as usize] * dynDistLens[s as usize];
          }
        }
      }
      dynBits = treeBits + dataBits;
    }
  }

  if (storedBits <= fixedBits && storedBits <= dynBits) {
    zfEmitStoredBlocks(bw, buf, rawStart, rawEnd, isFinal);
    return;
  }

  if (fixedBits <= dynBits) {
    zfWriteBits(bw, isFinal ? 1 : 0, 1);
    zfWriteBits(bw, 1, 2);
    zfEmitTokens(
      bw,
      symBuf,
      distBuf,
      fixedLitCodes,
      fixedLitLens,
      fixedDistCodes,
      fixedDistLens,
    );
    return;
  }

  // Emit dynamic Huffman block.
  const clCodes = zfCanonicalCodes(clLens, 19);
  const dynLitCodes = zfCanonicalCodes(dynLitLens, 286);
  const dynDistCodes = zfCanonicalCodes(dynDistLens, 30);

  zfWriteBits(bw, isFinal ? 1 : 0, 1);
  zfWriteBits(bw, 2, 2);
  zfWriteBits(bw, hlit - 257, 5);
  zfWriteBits(bw, hdist - 1, 5);
  zfWriteBits(bw, hclen - 4, 4);
  for (let k: i64 = 0; k < hclen; k++) {
    zfWriteBits(bw, clLens[ZF_CL_ORDER[k as usize] as usize], 3);
  }
  const rleCount = rleSyms.length as i64;
  for (let k: i64 = 0; k < rleCount; k++) {
    const sym = rleSyms[k as usize];
    zfWriteBits(bw, clCodes[sym as usize], clLens[sym as usize]);
    if (sym === 16) zfWriteBits(bw, rleExtra[k as usize], 2);
    else if (sym === 17) zfWriteBits(bw, rleExtra[k as usize], 3);
    else if (sym === 18) zfWriteBits(bw, rleExtra[k as usize], 7);
  }
  zfEmitTokens(
    bw,
    symBuf,
    distBuf,
    dynLitCodes,
    dynLitLens,
    dynDistCodes,
    dynDistLens,
  );
}

const ZF_HASH_SIZE: i64 = 32768;
const ZF_HASH_MASK: i64 = 32767;
const ZF_WIN_MASK: i64 = 32767;

function zfHash3(buf: Ref<u8[]>, pos: i64): i64 {
  const b0 = buf[pos as usize] as i64;
  const b1 = buf[(pos + 1) as usize] as i64;
  const b2 = buf[(pos + 2) as usize] as i64;
  return ((b0 << 10) ^ (b1 << 5) ^ b2) & ZF_HASH_MASK;
}

type ZfMatch = {
  len: i64;
  dist: i64;
};

function zfFindBestMatch(
  buf: Ref<u8[]>,
  pos: i64,
  end: i64,
  headPos: i64,
  prev: Ref<i64[]>,
  maxDist: i64,
  maxChain: i64,
  niceLen: i64,
  prevBestLen: i64,
): ZfMatch {
  const maxLen = end - pos < 258 ? end - pos : 258;
  if (maxLen < 3 || maxLen <= prevBestLen) return { len: 0, dist: 0 };
  const minPos = pos - maxDist > 0 ? pos - maxDist : 0;
  let bestLen = prevBestLen;
  let bestDist: i64 = 0;
  let cur = headPos;
  let chain = maxChain;
  const b0 = buf[pos as usize];
  const b1 = buf[(pos + 1) as usize];
  const b2 = buf[(pos + 2) as usize];
  let bestEndByte =
    bestLen < maxLen ? buf[(pos + bestLen) as usize] : (0 as u8);

  while (cur >= minPos && chain > 0) {
    chain -= 1;
    if (
      buf[(cur + bestLen) as usize] === bestEndByte &&
      buf[cur as usize] === b0 &&
      buf[(cur + 1) as usize] === b1 &&
      buf[(cur + 2) as usize] === b2
    ) {
      let l: i64 = 3;
      while (
        l < maxLen &&
        buf[(cur + l) as usize] === buf[(pos + l) as usize]
      ) {
        l += 1;
      }
      if (l > bestLen) {
        bestLen = l;
        bestDist = pos - cur;
        if (bestLen >= niceLen || bestLen >= maxLen) break;
        bestEndByte = buf[(pos + bestLen) as usize];
      }
    }
    const next = prev[(cur & ZF_WIN_MASK) as usize];
    if (next >= cur) break;
    cur = next;
  }
  return { len: bestLen, dist: bestDist };
}

function zfDeflateStream(
  bw: Mut<ZfBitWriter>,
  input: Ref<u8[]>,
  level: i64,
  windowBits: i64,
  strategy: i64,
  dictionary: Ref<u8[]>,
): void {
  const effLevel = level < 0 ? 6 : level;
  const inLen = input.length as i64;
  if (effLevel === 0 || inLen === 0) {
    zfEmitStoredBlocks(bw, input, 0, inLen, true);
    zfFlushBits(bw);
    return;
  }

  const windowSize: i64 = 1 << windowBits;
  const maxDist: i64 = windowSize > 32768 ? 32768 : windowSize;

  // Build combined buffer with dictionary prefix if present.
  const fullDictLen = dictionary.length as i64;
  const dictLen = fullDictLen > maxDist ? maxDist : fullDictLen;
  const dictOffset = fullDictLen - dictLen;
  let buf: u8[] = [];
  buf.reserve(dictLen + inLen);
  for (let i: i64 = 0; i < dictLen; i++) {
    buf.push(dictionary[(dictOffset + i) as usize]);
  }
  for (let i: i64 = 0; i < inLen; i++) {
    buf.push(input[i as usize]);
  }

  const startPos = dictLen;
  const endPos = dictLen + inLen;

  const fixedLitLens = zfFixedLitLenLengths();
  const fixedLitCodes = zfCanonicalCodes(fixedLitLens, 288);
  const fixedDistLens = zfFixedDistLengths();
  const fixedDistCodes = zfCanonicalCodes(fixedDistLens, 30);

  let symBuf: i64[] = [];
  let distBuf: i64[] = [];
  const blockMaxSyms: i64 = 32768;
  let blockRawStart = startPos;

  // Z_HUFFMAN_ONLY (2): literals only, no LZ77 matching.
  if (strategy === 2) {
    for (let pos = startPos; pos < endPos; pos++) {
      symBuf.push(buf[pos as usize] as i64);
      distBuf.push(0);
      if ((symBuf.length as i64) >= blockMaxSyms || pos + 1 === endPos) {
        zfFlushDeflateBlock(
          bw,
          buf,
          blockRawStart,
          pos + 1,
          symBuf,
          distBuf,
          strategy,
          pos + 1 === endPos,
          fixedLitLens,
          fixedLitCodes,
          fixedDistLens,
          fixedDistCodes,
        );
        symBuf = [];
        distBuf = [];
        blockRawStart = pos + 1;
      }
    }
    zfFlushBits(bw);
    return;
  }

  // Z_RLE (3): only distance-1 matches.
  if (strategy === 3) {
    let pos = startPos;
    while (pos < endPos) {
      let runLen: i64 = 0;
      if (pos > 0 && endPos - pos >= 3) {
        const prevByte = buf[(pos - 1) as usize];
        const maxLen = endPos - pos < 258 ? endPos - pos : 258;
        while (runLen < maxLen && buf[(pos + runLen) as usize] === prevByte) {
          runLen += 1;
        }
      }
      if (runLen >= 3) {
        symBuf.push(runLen);
        distBuf.push(1);
        pos += runLen;
      } else {
        symBuf.push(buf[pos as usize] as i64);
        distBuf.push(0);
        pos += 1;
      }
      if ((symBuf.length as i64) >= blockMaxSyms || pos >= endPos) {
        zfFlushDeflateBlock(
          bw,
          buf,
          blockRawStart,
          pos,
          symBuf,
          distBuf,
          strategy,
          pos >= endPos,
          fixedLitLens,
          fixedLitCodes,
          fixedDistLens,
          fixedDistCodes,
        );
        symBuf = [];
        distBuf = [];
        blockRawStart = pos;
      }
    }
    zfFlushBits(bw);
    return;
  }

  // Hash-chain LZ77 parameters by compression level 1..9.
  const chainTable: i64[] = [0, 4, 8, 16, 32, 64, 128, 256, 512, 1024];
  const niceTable: i64[] = [0, 8, 16, 32, 64, 128, 128, 258, 258, 258];
  const lazyTable: i64[] = [0, 0, 0, 0, 4, 16, 32, 64, 128, 258];
  const maxChain = chainTable[effLevel as usize];
  const niceLen = niceTable[effLevel as usize];
  const maxLazy = lazyTable[effLevel as usize];

  let head: i64[] = new Array(ZF_HASH_SIZE).fill(-1);
  let prev: i64[] = new Array(ZF_HASH_SIZE).fill(-1);

  // Seed hash table with dictionary bytes.
  if (dictLen >= 3) {
    const dictStop = dictLen - 2;
    for (let i: i64 = 0; i < dictStop; i++) {
      const h = zfHash3(buf, i);
      prev[(i & ZF_WIN_MASK) as usize] = head[h as usize];
      head[h as usize] = i;
    }
  }

  let pos = startPos;
  while (pos < endPos) {
    let matchLen: i64 = 0;
    let matchDist: i64 = 0;

    if (pos + 2 < endPos) {
      const h = zfHash3(buf, pos);
      const headPos = head[h as usize];
      prev[(pos & ZF_WIN_MASK) as usize] = headPos;
      head[h as usize] = pos;

      if (headPos >= 0) {
        const m = zfFindBestMatch(
          buf,
          pos,
          endPos,
          headPos,
          prev,
          maxDist,
          maxChain,
          niceLen,
          2,
        );
        matchLen = m.len;
        matchDist = m.dist;
      }

      // Lazy matching for levels 4..9: check if pos + 1 has a strictly longer match.
      if (matchDist > 0 && matchLen < maxLazy && pos + 3 < endPos) {
        const hNext = zfHash3(buf, pos + 1);
        const headNext = head[hNext as usize];
        if (headNext >= 0) {
          const mNext = zfFindBestMatch(
            buf,
            pos + 1,
            endPos,
            headNext,
            prev,
            maxDist,
            maxChain >> 2 > 1 ? maxChain >> 2 : 1,
            niceLen,
            matchLen,
          );
          if (mNext.dist > 0 && mNext.len > matchLen) {
            // Emit current byte as literal and take the better match on the next iteration.
            matchLen = 0;
            matchDist = 0;
          }
        }
      }
    }

    if (matchDist > 0 && matchLen >= 3) {
      symBuf.push(matchLen);
      distBuf.push(matchDist);
      // Insert skipped positions into the hash table.
      const nextPos = pos + matchLen;
      const insertStop = nextPos < endPos - 2 ? nextPos : endPos - 2;
      for (let k = pos + 1; k < insertStop; k++) {
        const hk = zfHash3(buf, k);
        prev[(k & ZF_WIN_MASK) as usize] = head[hk as usize];
        head[hk as usize] = k;
      }
      pos = nextPos;
    } else {
      symBuf.push(buf[pos as usize] as i64);
      distBuf.push(0);
      pos += 1;
    }

    if ((symBuf.length as i64) >= blockMaxSyms || pos >= endPos) {
      zfFlushDeflateBlock(
        bw,
        buf,
        blockRawStart,
        pos,
        symBuf,
        distBuf,
        strategy,
        pos >= endPos,
        fixedLitLens,
        fixedLitCodes,
        fixedDistLens,
        fixedDistCodes,
      );
      symBuf = [];
      distBuf = [];
      blockRawStart = pos;
    }
  }

  zfFlushBits(bw);
}

function zfDeflate(
  bits: i64,
  level: i64,
  strategy: i64,
  dictionary: Ref<u8[]>,
  input: Ref<u8[]>,
  limit: i64,
): ZlibResult {
  const isRaw = bits < 0;
  const isGzip = bits >= 16 && bits <= 31;
  const wbits: i64 = isRaw ? -bits : isGzip ? bits - 16 : bits;
  const effWbits: i64 = wbits < 8 ? 8 : wbits > 15 ? 15 : wbits;
  const effLevel: i64 = level < 0 ? 6 : level;

  let bw: ZfBitWriter = { out: [], bitBuf: 0, bitCount: 0 };
  const emptyDict: u8[] = [];

  if (isGzip) {
    // RFC 1952 gzip header (10 bytes).
    bw.out.push(0x1f as u8);
    bw.out.push(0x8b as u8);
    bw.out.push(0x08 as u8);
    bw.out.push(0x00 as u8);
    bw.out.push(0x00 as u8);
    bw.out.push(0x00 as u8);
    bw.out.push(0x00 as u8);
    bw.out.push(0x00 as u8);
    const xfl: i64 = effLevel >= 9 ? 2 : effLevel <= 1 ? 4 : 0;
    bw.out.push(xfl as u8);
    bw.out.push(0xff as u8);

    zfDeflateStream(bw, input, effLevel, effWbits, strategy, emptyDict);

    const crc = zlibCrc32(0, input);
    const isize = (input.length as i64) & 0xffffffff;
    zfWriteU32LE(bw.out, crc);
    zfWriteU32LE(bw.out, isize);
  } else if (!isRaw) {
    // RFC 1950 zlib header (2 bytes, plus 4-byte DICTID if dictionary present).
    const cinfo = effWbits - 8;
    const cmf = 8 | (cinfo << 4);
    const flevel: i64 =
      effLevel === 0
        ? 0
        : effLevel <= 2
          ? 0
          : effLevel <= 5
            ? 1
            : effLevel <= 8
              ? 2
              : 3;
    const fdict: i64 = dictionary.length > 0 ? 1 : 0;
    let flg = (flevel << 6) | (fdict << 5);
    const rem = ((cmf << 8) | flg) % 31;
    if (rem !== 0) flg += 31 - rem;
    bw.out.push(cmf as u8);
    bw.out.push(flg as u8);
    if (fdict === 1) {
      const dictAdler = zlibAdler32(1, dictionary);
      zfWriteU32BE(bw.out, dictAdler);
    }

    zfDeflateStream(bw, input, effLevel, effWbits, strategy, dictionary);

    const adler = zlibAdler32(1, input);
    zfWriteU32BE(bw.out, adler);
  } else {
    // Raw DEFLATE (RFC 1951).
    zfDeflateStream(bw, input, effLevel, effWbits, strategy, dictionary);
  }

  if (limit >= 0 && (bw.out.length as i64) > limit) {
    return { status: 2, errno: 0, message: "", out: [] };
  }
  return { status: 0, errno: 0, message: "", out: bw.out };
}

// Entry point matching std:zlib's checked() contract.
export function zlibRun(
  inflating: boolean,
  bits: i64,
  level: i64,
  memLevel: i64,
  strategy: i64,
  dictionary: Ref<u8[]>,
  input: Ref<u8[]>,
  limit: i64,
): ZlibResult {
  const _memLevel = memLevel;
  if (!inflating) {
    return zfDeflate(bits, level, strategy, dictionary, input, limit);
  }
  if (bits < 0) {
    return zfInflateRaw(input, -bits, dictionary, limit);
  }
  if (bits >= 32) {
    const reqWbits = bits - 32;
    if (input.length === 0) {
      return {
        status: 1,
        errno: ZF_Z_BUF_ERROR,
        message: "unexpected end of file",
        out: [],
      };
    }
    if (
      input.length >= 2 &&
      input[0] === (0x1f as u8) &&
      input[1] === (0x8b as u8)
    ) {
      return zfInflateGzip(input, reqWbits, limit);
    }
    return zfInflateZlib(input, reqWbits, dictionary, limit);
  }
  if (bits >= 16) {
    return zfInflateGzip(input, bits - 16, limit);
  }
  return zfInflateZlib(input, bits, dictionary, limit);
}
