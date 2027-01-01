// expect: empty: ok
// expect: uncompressed: ok
// expect: metadata: ok
// expect: text qualities 0..11: ok
// expect: modes: ok
// expect: windows: ok
// expect: postfix and direct: ok
// expect: binary and rle: ok
// expect: multi metablock: ok
// expect: dictionary words and transforms: ok
// expect: large window: ok
// expect: errors: ok
import { brotliCompressSync, constants, ZlibError } from "node:zlib";
import { brotliDecode } from "../../src/std/modules/brotli_decode.fsh";

const NO_PARAMS: i64[] = [-1, -1, -1, -1, -1, -1, -1, -1, -1];
const MAX_LIMIT: i64 = 9007199254740991;

function bytesEqual(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function decodeOk(
  compressed: Ref<u8[]>,
  expected: Ref<u8[]>,
  label: string,
): void {
  const res = brotliDecode(compressed, NO_PARAMS, MAX_LIMIT);
  assert(
    res.status === 0,
    "decode failed for " +
      label +
      ": status=" +
      String(res.status) +
      " errno=" +
      String(res.errno) +
      " code=" +
      res.code,
  );
  assert(
    bytesEqual(res.out, expected),
    "mismatch for " +
      label +
      ": got " +
      String(res.out.length) +
      " bytes, expected " +
      String(expected.length),
  );
}

function main() throws ZlibError {
  const enc = new TextEncoder();

  // 1. Empty input compressed by libbrotli.
  const emptyPacked = brotliCompressSync("");
  const emptyExpected: u8[] = [];
  decodeOk(emptyPacked, emptyExpected, "empty");
  console.log("empty: ok");

  // 2. Hand-crafted uncompressed meta-block:
  // WBITS=16 (bit 0 = 0), ISLAST=0 (bit 1 = 0), MNIBBLES=4 (bits 2..3 = 00),
  // MLEN-1=4 (bits 4..19 = 0x0004), ISUNCOMPRESSED=1 (bit 20 = 1), padding 3 zero bits (bits 21..23 = 000).
  // Byte 0: 0b0100_0000 = 0x40, Byte 1: 0x00, Byte 2: 0b0001_0000 = 0x10.
  // Payload: "hello" (5 bytes), then ISLAST=1, ISLASTEMPTY=1 (bits 0..1 = 11 -> 0x03).
  const uncompStream: u8[] = [
    0x40 as u8,
    0x00 as u8,
    0x10 as u8,
    104 as u8,
    101 as u8,
    108 as u8,
    108 as u8,
    111 as u8,
    0x03 as u8,
  ];
  decodeOk(uncompStream, enc.encode("hello"), "uncompressed-manual");
  console.log("uncompressed: ok");

  // 3. Hand-crafted metadata meta-block (3 bytes of metadata) followed by empty last block:
  // WBITS=16 (0), ISLAST=0 (0), MNIBBLES=7 (11 -> bits 2..3), RESERVED=0 (bit 4),
  // MSKIPBYTES=1 (01 -> bits 5..6), MSKIP_LEN=2 (3 bytes -> bits 7..14 = 0x02), pad bit 15 = 0.
  // Byte 0: 0b0_01_0_11_0_0 = 0x2c? Let's pack LSB-first:
  // bit 0: 0 (WBITS=16)
  // bit 1: 0 (ISLAST=0)
  // bits 2..3: 11 (MNIBBLES=7) -> 0x0c
  // bit 4: 0 (RESERVED=0)
  // bits 5..6: 01 (MSKIPBYTES=1) -> 0x20
  // bit 7: 0 (LSB of mskipLenRaw=2 = 0b00000010)
  // Byte 0 = 0x0c | 0x20 = 0x2c.
  // Byte 1: bits 0..6 = upper 7 bits of mskipLenRaw (0b0000001 = 0x01), bit 7 = 0 (padding).
  // Byte 1 = 0x01.
  // Metadata bytes: 0xaa, 0xbb, 0xcc.
  // Then ISLAST=1, ISLASTEMPTY=1 -> 0x03.
  const metaStream: u8[] = [
    0x2c as u8,
    0x01 as u8,
    0xaa as u8,
    0xbb as u8,
    0xcc as u8,
    0x03 as u8,
  ];
  decodeOk(metaStream, emptyExpected, "metadata-manual");
  console.log("metadata: ok");

  // 4. Round-trip text across all quality levels 0..11.
  const sampleText =
    "The quick brown fox jumps over the lazy dog. " +
    'In HTML and JavaScript, function components return <div class="content">value</div> ' +
    "from the server with standard dictionary words, Capitalized Words, and UPPERCASE TERMS. " +
    "https://example.com/index.html?page=1&sort=asc\n\t";
  const repeatedText = sampleText.repeat(40);
  const repeatedBytes = enc.encode(repeatedText);
  for (let q: i64 = 0; q <= 11; q++) {
    const packed = brotliCompressSync(repeatedBytes.clone(), {
      params: { [constants.BROTLI_PARAM_QUALITY]: q },
    });
    decodeOk(packed, repeatedBytes, "text-q" + String(q));
  }
  console.log("text qualities 0..11: ok");

  // 5. All compression modes (GENERIC, TEXT, FONT).
  const modes: i64[] = [
    constants.BROTLI_MODE_GENERIC,
    constants.BROTLI_MODE_TEXT,
    constants.BROTLI_MODE_FONT,
  ];
  for (const mode of modes) {
    const packed = brotliCompressSync(repeatedBytes.clone(), {
      params: {
        [constants.BROTLI_PARAM_MODE]: mode,
        [constants.BROTLI_PARAM_QUALITY]: 6,
      },
    });
    decodeOk(packed, repeatedBytes, "mode-" + String(mode));
  }
  console.log("modes: ok");

  // 6. Window sizes WBITS 10, 12, 16, 17, 18, 22, 24.
  const windows: i64[] = [10, 12, 16, 17, 18, 22, 24];
  for (const w of windows) {
    const packed = brotliCompressSync(repeatedBytes.clone(), {
      params: {
        [constants.BROTLI_PARAM_LGWIN]: w,
        [constants.BROTLI_PARAM_QUALITY]: 5,
      },
    });
    decodeOk(packed, repeatedBytes, "lgwin-" + String(w));
  }
  console.log("windows: ok");

  // 7. Varying NPOSTFIX (0..3) and NDIRECT.
  for (let np: i64 = 0; np <= 3; np++) {
    const nd = 4 << np;
    const packed = brotliCompressSync(repeatedBytes.clone(), {
      params: {
        [constants.BROTLI_PARAM_NPOSTFIX]: np,
        [constants.BROTLI_PARAM_NDIRECT]: nd,
        [constants.BROTLI_PARAM_QUALITY]: 9,
      },
    });
    decodeOk(packed, repeatedBytes, "np-" + String(np));
  }
  console.log("postfix and direct: ok");

  // 8. Binary data (all 256 byte values, pseudo-random, and overlapping RLE copies).
  let binData: u8[] = [];
  for (let i: i64 = 0; i < 256; i++) binData.push(i as u8);
  // Overlapping RLE runs.
  for (let i: i64 = 0; i < 500; i++) binData.push(0x41 as u8);
  for (let i: i64 = 0; i < 300; i++) {
    binData.push(0xde as u8);
    binData.push(0xad as u8);
    binData.push(0xbe as u8);
  }
  // Pseudo-random incompressible bytes (LCG).
  let seed: i64 = 123456789;
  for (let i: i64 = 0; i < 4096; i++) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    binData.push(((seed >> 16) & 0xff) as u8);
  }
  for (const q of [0, 1, 4, 8, 11] as i64[]) {
    const packed = brotliCompressSync(binData.clone(), {
      params: { [constants.BROTLI_PARAM_QUALITY]: q },
    });
    decodeOk(packed, binData, "binary-q" + String(q));
  }
  console.log("binary and rle: ok");

  // 9. Multi-meta-block stream (large input with LGBLOCK=16 -> multiple 64KB meta-blocks).
  let bigChunks: string[] = [];
  for (let i: i64 = 0; i < 1200; i++) {
    bigChunks.push(
      "record-" +
        String(i) +
        ": the quick brown fox and the lazy dog in the forest of Fish Lang; value=" +
        String((i * 7919) % 10000) +
        "\n",
    );
  }
  const bigBytes = enc.encode(bigChunks.join(""));
  const bigPacked = brotliCompressSync(bigBytes.clone(), {
    params: {
      [constants.BROTLI_PARAM_QUALITY]: 5,
      [constants.BROTLI_PARAM_LGBLOCK]: 16,
    },
  });
  decodeOk(bigPacked, bigBytes, "multi-metablock");
  console.log("multi metablock: ok");

  // 10. Short phrases heavily using RFC 7932 static dictionary words and transforms.
  const dictPhrases =
    "<html><head><title>Welcome to the Documentation</title></head>" +
    '<body><div class="container"><h1>Introduction</h1>' +
    "<p>This is a complete implementation of the Brotli compressed data format " +
    "from RFC 7932 with all static dictionary words and transforms, including " +
    "UPPERCASE, Capitalized, .com/index, and non-breaking\u00a0spaces.</p>" +
    '<script type="text/javascript">function initialize(options) { return true; }</script>' +
    "</body></html>";
  const dictBytes = enc.encode(dictPhrases);
  const dictPacked = brotliCompressSync(dictBytes.clone(), {
    params: {
      [constants.BROTLI_PARAM_QUALITY]: 11,
      [constants.BROTLI_PARAM_MODE]: constants.BROTLI_MODE_TEXT,
    },
  });
  decodeOk(dictPacked, dictBytes, "dict-words-q11");
  console.log("dictionary words and transforms: ok");

  // 11. Large window (WBITS=26) requires BROTLI_DECODER_PARAM_LARGE_WINDOW=1.
  const largeWinPacked = brotliCompressSync(repeatedBytes.clone(), {
    params: {
      [constants.BROTLI_PARAM_LARGE_WINDOW]: 1,
      [constants.BROTLI_PARAM_LGWIN]: 26,
      [constants.BROTLI_PARAM_QUALITY]: 4,
    },
  });
  assert(
    brotliDecode(largeWinPacked, NO_PARAMS, MAX_LIMIT).status === 1,
    "expected status 1 for large window without decoder flag",
  );
  const largeWinParams: i64[] = [-1, 1, -1, -1, -1, -1, -1, -1, -1];
  const largeWinRes = brotliDecode(largeWinPacked, largeWinParams, MAX_LIMIT);
  assert(
    largeWinRes.status === 0 && bytesEqual(largeWinRes.out, repeatedBytes),
    "expected large window decode to succeed",
  );
  console.log("large window: ok");

  // 12. Error handling: empty buffer, truncated, maxOutputLength, zip-bomb cap, invalid param, corrupt headers.
  const zeros: u8[] = new Array(100000).fill(0 as u8);
  const bomb = brotliCompressSync(zeros);
  assert(
    brotliDecode(bomb, NO_PARAMS, 1024).status === 2,
    "expected status 2 for zip-bomb maxOutputLength",
  );
  const emptyRaw: u8[] = [];
  assert(
    brotliDecode(emptyRaw, NO_PARAMS, MAX_LIMIT).status === 3,
    "expected status 3 for 0-byte input",
  );
  const trunc = dictPacked.slice(0, 10);
  assert(
    brotliDecode(trunc, NO_PARAMS, MAX_LIMIT).status === 3,
    "expected status 3 for truncated input",
  );
  assert(
    brotliDecode(dictPacked, NO_PARAMS, 50).status === 2,
    "expected status 2 for maxOutputLength",
  );
  const badParams: i64[] = [-1, -1, -1, -1, -1, -1, -1, -1, 1];
  assert(
    brotliDecode(dictPacked, badParams, MAX_LIMIT).status === 4,
    "expected status 4 for invalid decoder param",
  );
  // Non-zero trailing padding bits on empty stream: WBITS=16 (0), ISLAST=1 (1), ISLASTEMPTY=1 (1), pad bit 3 = 1 -> 0x0e.
  const badPad: u8[] = [0x0e as u8];
  assert(
    brotliDecode(badPad, NO_PARAMS, MAX_LIMIT).status === 1,
    "expected status 1 for non-zero padding",
  );
  // Metadata block with RESERVED bit = 1: WBITS=16 (0), ISLAST=0 (0), MNIBBLES=7 (11), RESERVED=1 (1) -> 0x1c.
  const badReserved: u8[] = [0x1c as u8, 0x00 as u8];
  assert(
    brotliDecode(badReserved, NO_PARAMS, MAX_LIMIT).status === 1,
    "expected status 1 for reserved bit",
  );
  console.log("errors: ok");
}
