// expect: checksums: ok
// expect: basic formats: ok
// expect: edge inputs and rle: ok
// expect: binary and large payloads: ok
// expect: levels 0..9 and strategies: ok
// expect: gzip headers and multi-member: ok
// expect: dictionary: ok
// expect: cross-compat with system zlib: ok
// expect: errors and zip-bomb: ok
import {
  crc32,
  deflateRawSync,
  deflateSync,
  gunzipSync,
  gzipSync,
  inflateRawSync,
  inflateSync,
  unzipSync,
  ZlibError,
} from "node:zlib";
import {
  zlibAdler32,
  zlibCrc32,
  zlibRun,
} from "../../src/std/modules/zlib_fish.fsh";

const MAX_LIMIT: i64 = 9007199254740991;
const EMPTY_DICT: u8[] = [];

function bytesEqual(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function fishCompressDict(
  bits: i64,
  data: Ref<u8[]>,
  level: i64,
  strategy: i64,
  dict: Ref<u8[]>,
): u8[] {
  const res = zlibRun(false, bits, level, 8, strategy, dict, data, MAX_LIMIT);
  assert(
    res.status === 0,
    "fishCompress failed: status=" +
      String(res.status) +
      " errno=" +
      String(res.errno) +
      " msg=" +
      res.message,
  );
  return res.out;
}

function fishCompress(
  bits: i64,
  data: Ref<u8[]>,
  level: i64 = -1,
  strategy: i64 = 0,
): u8[] {
  return fishCompressDict(bits, data, level, strategy, EMPTY_DICT);
}

function fishDecompressDict(
  bits: i64,
  data: Ref<u8[]>,
  dict: Ref<u8[]>,
  limit: i64 = MAX_LIMIT,
): u8[] {
  const res = zlibRun(true, bits, -1, 8, 0, dict, data, limit);
  assert(
    res.status === 0,
    "fishDecompress failed: status=" +
      String(res.status) +
      " errno=" +
      String(res.errno) +
      " msg=" +
      res.message,
  );
  return res.out;
}

function fishDecompress(
  bits: i64,
  data: Ref<u8[]>,
  limit: i64 = MAX_LIMIT,
): u8[] {
  return fishDecompressDict(bits, data, EMPTY_DICT, limit);
}

function makePseudoRandom(count: i64): u8[] {
  let out: u8[] = [];
  out.reserve(count);
  let state: i64 = 0x12345678;
  for (let i: i64 = 0; i < count; i++) {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    out.push(((state >> 16) & 0xff) as u8);
  }
  return out;
}

function main() throws ZlibError {
  const enc = new TextEncoder();

  // 1. Checksums: CRC-32 and Adler-32.
  const digits = enc.encode("123456789");
  assert(zlibCrc32(0, digits) === 0xcbf43926, "CRC-32 test vector");
  const part1 = enc.encode("123");
  const part2 = enc.encode("456789");
  assert(
    zlibCrc32(zlibCrc32(0, part1), part2) === 0xcbf43926,
    "CRC-32 incremental",
  );
  const emptyBytes: u8[] = [];
  assert(zlibCrc32(5, emptyBytes) === 5, "CRC-32 empty");
  const a1000 = enc.encode("a".repeat(1000));
  assert(zlibCrc32(0, a1000) === crc32(a1000.clone()), "CRC-32 matches system");
  assert(zlibAdler32(1, emptyBytes) === 1, "Adler-32 empty");
  const wiki = enc.encode("Wikipedia");
  assert(zlibAdler32(1, wiki) === 0x11e60398, "Adler-32 Wikipedia vector");
  const bigA = enc.encode("a".repeat(12000));
  const bigAdler = zlibAdler32(1, bigA);
  // Verify Adler-32 on > 5552 bytes matches system zlib trailer.
  const sysBigZlib = deflateSync(bigA.clone());
  const sysLen = sysBigZlib.length as i64;
  const sysAdler =
    ((sysBigZlib[(sysLen - 4) as usize] as i64) << 24) |
    ((sysBigZlib[(sysLen - 3) as usize] as i64) << 16) |
    ((sysBigZlib[(sysLen - 2) as usize] as i64) << 8) |
    (sysBigZlib[(sysLen - 1) as usize] as i64);
  assert(bigAdler === sysAdler, "Adler-32 matches system on >5552 bytes");
  console.log("checksums: ok");

  // 2. Basic formats: raw, zlib, gzip, unzip auto-detect.
  const hello = enc.encode("Hello, Fish zlib world! Hello, Fish zlib world!");
  const rawPacked = fishCompress(-15, hello);
  assert(bytesEqual(fishDecompress(-15, rawPacked), hello), "raw round-trip");
  const zlibPacked = fishCompress(15, hello);
  assert(bytesEqual(fishDecompress(15, zlibPacked), hello), "zlib round-trip");
  const gzipPacked = fishCompress(31, hello);
  assert(bytesEqual(fishDecompress(31, gzipPacked), hello), "gzip round-trip");
  assert(
    bytesEqual(fishDecompress(47, zlibPacked), hello),
    "unzip detects zlib",
  );
  assert(
    bytesEqual(fishDecompress(47, gzipPacked), hello),
    "unzip detects gzip",
  );
  console.log("basic formats: ok");

  // 3. Edge inputs: empty, 1-byte, RLE overlap dist=1 and dist=3.
  for (const bits of [-15, 15, 31]) {
    const pEmpty = fishCompress(bits, emptyBytes);
    assert(
      bytesEqual(fishDecompress(bits, pEmpty), emptyBytes),
      "empty round-trip",
    );
    const oneByte: u8[] = [0x42 as u8];
    const pOne = fishCompress(bits, oneByte);
    assert(
      bytesEqual(fishDecompress(bits, pOne), oneByte),
      "1-byte round-trip",
    );
  }
  const rle1 = enc.encode("Z".repeat(20000));
  const rle1Packed = fishCompress(15, rle1);
  assert((rle1Packed.length as i64) < 200, "RLE dist=1 compresses well");
  assert(bytesEqual(fishDecompress(15, rle1Packed), rle1), "RLE dist=1 decode");
  assert(
    bytesEqual(inflateSync(rle1Packed.clone()), rle1),
    "RLE dist=1 system inflate",
  );

  const rle3 = enc.encode("abc".repeat(5000));
  const rle3Packed = fishCompress(31, rle3);
  assert((rle3Packed.length as i64) < 200, "RLE dist=3 compresses well");
  assert(bytesEqual(fishDecompress(31, rle3Packed), rle3), "RLE dist=3 decode");
  assert(
    bytesEqual(gunzipSync(rle3Packed.clone()), rle3),
    "RLE dist=3 system gunzip",
  );
  console.log("edge inputs and rle: ok");

  // 4. Binary/incompressible data and large multi-block payloads (> 64KB).
  const randBytes = makePseudoRandom(40000);
  const randPacked = fishCompress(15, randBytes);
  // Stored fallback ensures overhead is tiny on incompressible data.
  assert(
    (randPacked.length as i64) < (randBytes.length as i64) + 64,
    "incompressible data stays near original size",
  );
  assert(
    bytesEqual(fishDecompress(15, randPacked), randBytes),
    "incompressible fish round-trip",
  );
  assert(
    bytesEqual(inflateSync(randPacked.clone()), randBytes),
    "incompressible system inflate",
  );

  const sampleText =
    "The quick brown fox jumps over the lazy dog. 0123456789\n" +
    "function deflate(input: u8[]): u8[] { return compress(input); }\n";
  const largeText = enc.encode(sampleText.repeat(900));
  assert((largeText.length as i64) > 100000, "large payload > 100KB");
  const largePacked = fishCompress(31, largeText);
  assert(
    (largePacked.length as i64) < 2000,
    "large repetitive text compresses well",
  );
  assert(
    bytesEqual(fishDecompress(31, largePacked), largeText),
    "large fish round-trip",
  );
  assert(
    bytesEqual(gunzipSync(largePacked.clone()), largeText),
    "large system gunzip",
  );
  console.log("binary and large payloads: ok");

  // 5. All compression levels 0..9 and strategies.
  const medium = enc.encode("fish swim in schools ".repeat(400));
  for (let lvl: i64 = 0; lvl <= 9; lvl++) {
    const pZlib = fishCompress(15, medium, lvl, 0);
    assert(
      bytesEqual(fishDecompress(15, pZlib), medium),
      "level fish round-trip " + String(lvl),
    );
    assert(
      bytesEqual(inflateSync(pZlib.clone()), medium),
      "level system inflate " + String(lvl),
    );
    const pGzip = fishCompress(31, medium, lvl, 0);
    assert(
      bytesEqual(gunzipSync(pGzip.clone()), medium),
      "level system gunzip " + String(lvl),
    );
  }
  for (const strat of [0, 1, 2, 3, 4]) {
    const pStrat = fishCompress(15, medium, 6, strat);
    assert(
      bytesEqual(fishDecompress(15, pStrat), medium),
      "strategy fish round-trip " + String(strat),
    );
    assert(
      bytesEqual(inflateSync(pStrat.clone()), medium),
      "strategy system inflate " + String(strat),
    );
  }
  const huffOnly = fishCompress(15, medium, 6, 2);
  const defStrat = fishCompress(15, medium, 6, 0);
  assert(
    huffOnly.length > defStrat.length,
    "Z_HUFFMAN_ONLY produces larger output than default",
  );
  // Smaller windowBits.
  const smallWin = fishCompress(10, medium, 6, 0);
  assert(
    bytesEqual(fishDecompress(10, smallWin), medium),
    "windowBits=10 round-trip",
  );
  assert(
    bytesEqual(fishDecompress(0, smallWin), medium),
    "windowBits=0 auto from header",
  );
  console.log("levels 0..9 and strategies: ok");

  // 6. Gzip optional headers (FEXTRA, FNAME, FCOMMENT, FHCRC) and multi-member gzip.
  const payloadA = enc.encode("first member ");
  const payloadB = enc.encode("second member!");
  const rawA = fishCompress(-15, payloadA);
  let customGz: u8[] = [
    0x1f as u8,
    0x8b as u8,
    0x08 as u8,
    0x1e as u8, // FHCRC | FEXTRA | FNAME | FCOMMENT
    0x00 as u8,
    0x00 as u8,
    0x00 as u8,
    0x00 as u8,
    0x00 as u8,
    0x03 as u8,
    // FEXTRA: xlen=2, bytes 0xaa 0xbb
    0x02 as u8,
    0x00 as u8,
    0xaa as u8,
    0xbb as u8,
    // FNAME: "a.txt\0"
    97 as u8,
    46 as u8,
    116 as u8,
    120 as u8,
    116 as u8,
    0 as u8,
    // FCOMMENT: "hi\0"
    104 as u8,
    105 as u8,
    0 as u8,
  ];
  const hcrc = zlibCrc32(0, customGz) & 0xffff;
  customGz.push((hcrc & 0xff) as u8);
  customGz.push(((hcrc >> 8) & 0xff) as u8);
  for (const b of rawA) customGz.push(b);
  const crcA = zlibCrc32(0, payloadA);
  const lenA = payloadA.length as i64;
  customGz.push((crcA & 0xff) as u8);
  customGz.push(((crcA >> 8) & 0xff) as u8);
  customGz.push(((crcA >> 16) & 0xff) as u8);
  customGz.push(((crcA >> 24) & 0xff) as u8);
  customGz.push((lenA & 0xff) as u8);
  customGz.push(((lenA >> 8) & 0xff) as u8);
  customGz.push(((lenA >> 16) & 0xff) as u8);
  customGz.push(((lenA >> 24) & 0xff) as u8);
  assert(
    bytesEqual(fishDecompress(31, customGz), payloadA),
    "gzip optional headers with FHCRC",
  );
  // Multi-member gzip.
  const memberB = fishCompress(31, payloadB);
  let multiGz = customGz.clone();
  for (const b of memberB) multiGz.push(b);
  const expectedAB = enc.encode("first member second member!");
  assert(
    bytesEqual(fishDecompress(31, multiGz), expectedAB),
    "multi-member gunzip",
  );
  assert(
    bytesEqual(fishDecompress(47, multiGz), expectedAB),
    "multi-member unzip",
  );
  console.log("gzip headers and multi-member: ok");

  // 7. Preset dictionary (zlib + raw, plus missing/bad dictionary errors).
  const dict = enc.encode("fish swim in schools");
  const dictMsg = enc.encode("fish swim in schools, fish swim");
  const dictZlib = fishCompressDict(15, dictMsg, 6, 0, dict);
  assert(
    bytesEqual(fishDecompressDict(15, dictZlib, dict), dictMsg),
    "zlib dictionary fish round-trip",
  );
  assert(
    bytesEqual(
      inflateSync(dictZlib.clone(), { dictionary: dict.clone() }),
      dictMsg,
    ),
    "zlib dictionary system inflate",
  );
  const sysDictZlib = deflateSync(dictMsg.clone(), {
    dictionary: dict.clone(),
  });
  assert(
    bytesEqual(fishDecompressDict(15, sysDictZlib, dict), dictMsg),
    "system zlib dictionary -> fish inflate",
  );
  const missingDictRes = zlibRun(
    true,
    15,
    -1,
    8,
    0,
    EMPTY_DICT,
    dictZlib,
    MAX_LIMIT,
  );
  assert(
    missingDictRes.status === 1 && missingDictRes.errno === 2,
    "missing dictionary returns Z_NEED_DICT",
  );
  const badDict = enc.encode("other");
  const badDictRes = zlibRun(true, 15, -1, 8, 0, badDict, dictZlib, MAX_LIMIT);
  assert(
    badDictRes.status === 1 && badDictRes.errno === 2,
    "bad dictionary returns Z_NEED_DICT",
  );
  const dictRaw = fishCompressDict(-15, dictMsg, 6, 0, dict);
  assert(
    bytesEqual(fishDecompressDict(-15, dictRaw, dict), dictMsg),
    "raw dictionary fish round-trip",
  );
  assert(
    bytesEqual(
      inflateRawSync(dictRaw.clone(), { dictionary: dict.clone() }),
      dictMsg,
    ),
    "raw dictionary system inflateRaw",
  );
  console.log("dictionary: ok");

  // 8. Cross-compatibility: decode system zlib 1.3.1 output across levels & formats.
  const mixed = enc.encode(
    '{"name":"fish","items":[1,2,3,4,5],"desc":"A compiled language with ownership"}'.repeat(
      120,
    ),
  );
  for (let lvl: i64 = 0; lvl <= 9; lvl++) {
    const sZlib = deflateSync(mixed.clone(), { level: lvl });
    assert(
      bytesEqual(fishDecompress(15, sZlib), mixed),
      "system zlib -> fish inflate level " + String(lvl),
    );
    const sGzip = gzipSync(mixed.clone(), { level: lvl });
    assert(
      bytesEqual(fishDecompress(31, sGzip), mixed),
      "system gzip -> fish gunzip level " + String(lvl),
    );
    const sRaw = deflateRawSync(mixed.clone(), { level: lvl });
    assert(
      bytesEqual(fishDecompress(-15, sRaw), mixed),
      "system raw -> fish inflateRaw level " + String(lvl),
    );
  }
  const fZlib = fishCompress(15, mixed);
  const fGzip = fishCompress(31, mixed);
  const fRaw = fishCompress(-15, mixed);
  assert(
    bytesEqual(unzipSync(fZlib.clone()), mixed),
    "fish zlib -> system unzip",
  );
  assert(
    bytesEqual(unzipSync(fGzip.clone()), mixed),
    "fish gzip -> system unzip",
  );
  assert(
    bytesEqual(inflateRawSync(fRaw.clone()), mixed),
    "fish raw -> system inflateRaw",
  );
  console.log("cross-compat with system zlib: ok");

  // 9. Error handling and zip-bomb maxOutputLength protection.
  const bombPacked = gzipSync(new Array(4 * 1024 * 1024).fill(0 as u8));
  const bombRes = zlibRun(true, 31, -1, 8, 0, EMPTY_DICT, bombPacked, 100);
  assert(bombRes.status === 2, "zip bomb rejected by maxOutputLength");

  const exactRes = zlibRun(
    true,
    15,
    -1,
    8,
    0,
    EMPTY_DICT,
    zlibPacked,
    hello.length as i64,
  );
  assert(
    exactRes.status === 0 && bytesEqual(exactRes.out, hello),
    "exact maxOutputLength succeeds",
  );

  // Corrupt zlib header.
  const badZlibHdr: u8[] = [0x78 as u8, 0x00 as u8, 0x03 as u8, 0x00 as u8];
  const rBadHdr = zlibRun(
    true,
    15,
    -1,
    8,
    0,
    EMPTY_DICT,
    badZlibHdr,
    MAX_LIMIT,
  );
  assert(rBadHdr.status === 1 && rBadHdr.errno === -3, "bad zlib header");

  // Corrupt Adler-32 trailer.
  let badAdler = zlibPacked.clone();
  const baLen = badAdler.length;
  badAdler[baLen - 1] = ((badAdler[baLen - 1] as i64) ^ 0xff) as u8;
  const rBadAdler = zlibRun(
    true,
    15,
    -1,
    8,
    0,
    EMPTY_DICT,
    badAdler,
    MAX_LIMIT,
  );
  assert(rBadAdler.status === 1 && rBadAdler.errno === -3, "bad adler32");

  // Corrupt gzip CRC-32 trailer.
  let badGzipCrc = gzipPacked.clone();
  const bgLen = badGzipCrc.length;
  badGzipCrc[bgLen - 6] = ((badGzipCrc[bgLen - 6] as i64) ^ 0xff) as u8;
  const rBadCrc = zlibRun(
    true,
    31,
    -1,
    8,
    0,
    EMPTY_DICT,
    badGzipCrc,
    MAX_LIMIT,
  );
  assert(rBadCrc.status === 1 && rBadCrc.errno === -3, "bad gzip crc32");

  // Corrupt stored block LEN/NLEN mismatch.
  const badStored: u8[] = [
    0x01 as u8,
    0x05 as u8,
    0x00 as u8,
    0x00 as u8,
    0x00 as u8,
  ];
  const rBadStored = zlibRun(
    true,
    -15,
    -1,
    8,
    0,
    EMPTY_DICT,
    badStored,
    MAX_LIMIT,
  );
  assert(
    rBadStored.status === 1 && rBadStored.errno === -3,
    "bad stored LEN/NLEN",
  );

  // Invalid BTYPE=3.
  const badBtype: u8[] = [0x07 as u8, 0x00 as u8];
  const rBadBtype = zlibRun(
    true,
    -15,
    -1,
    8,
    0,
    EMPTY_DICT,
    badBtype,
    MAX_LIMIT,
  );
  assert(rBadBtype.status === 1 && rBadBtype.errno === -3, "invalid BTYPE=3");

  // Truncated stream.
  const trunc = zlibPacked.slice(0, 4);
  const rTrunc = zlibRun(true, 15, -1, 8, 0, EMPTY_DICT, trunc, MAX_LIMIT);
  assert(rTrunc.status === 1 && rTrunc.errno === -5, "truncated stream");

  console.log("errors and zip-bomb: ok");
}
