// Standalone unit tests for the pure-Fish PNG/JPEG codecs and RGBA pixel operations
// (src/runtime/fish/image_core.fsh, image.fsh, and pixels.fsh).
import { expect } from "std:test";
import {
  fsh_rt_image_decode,
  fsh_rt_image_encode,
  fsh_rt_image_take,
} from "../../src/runtime/fish/image.fsh";
import {
  compositeRgbaOver,
  cropRgba,
  decodeImage,
  decodeJpeg,
  decodePng,
  detectImageFormat,
  encodeImage,
  encodeJpeg,
  encodePng,
  flipRgba,
  resizeRgba,
  resizeRgbaNearest,
  rotateRgba90,
} from "../../src/runtime/fish/image_core.fsh";
import {
  fsh_rt_image_crop,
  fsh_rt_image_resize,
} from "../../src/runtime/fish/pixels.fsh";
import { zlibCrc32, zlibRun } from "../../src/std/modules/zlib_fish.fsh";

function pushU16BE(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 8) & 0xff) as u8);
  out.push((v & 0xff) as u8);
}

function pushU32BE(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 24) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push((v & 0xff) as u8);
}

function appendPngChunk(
  out: Mut<u8[]>,
  t0: u8,
  t1: u8,
  t2: u8,
  t3: u8,
  payload: Ref<u8[]>,
): void {
  pushU32BE(out, payload.length as i64);
  let crcBuf: u8[] = [t0, t1, t2, t3];
  out.push(t0);
  out.push(t1);
  out.push(t2);
  out.push(t3);
  for (let i: usize = 0; i < payload.length; i++) {
    const b = payload[i]!;
    out.push(b);
    crcBuf.push(b);
  }
  pushU32BE(out, zlibCrc32(0, crcBuf));
}

function buildCustomPng(
  width: i64,
  height: i64,
  bitDepth: i64,
  colorType: i64,
  interlace: i64,
  rawScanlines: Ref<u8[]>,
  palette: Ref<u8[]>,
  trns: Ref<u8[]>,
  splitIdatBytes: i64 = 0,
): u8[] {
  let out: u8[] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  let ihdr: u8[] = [];
  pushU32BE(ihdr, width);
  pushU32BE(ihdr, height);
  ihdr.push(bitDepth as u8);
  ihdr.push(colorType as u8);
  ihdr.push(0 as u8);
  ihdr.push(0 as u8);
  ihdr.push(interlace as u8);
  appendPngChunk(out, 0x49, 0x48, 0x44, 0x52, ihdr);

  if (palette.length > 0) {
    appendPngChunk(out, 0x50, 0x4c, 0x54, 0x45, palette);
  }
  if (trns.length > 0) {
    appendPngChunk(out, 0x74, 0x52, 0x4e, 0x53, trns);
  }

  const emptyDict: u8[] = [];
  const z = zlibRun(false, 15, 6, 8, 0, emptyDict, rawScanlines, -1);
  expect(z.status).toBe(0);

  if (splitIdatBytes > 0 && (z.out.length as i64) > splitIdatBytes) {
    let pos: i64 = 0;
    const total = z.out.length as i64;
    while (pos < total) {
      let end = pos + splitIdatBytes;
      if (end > total) end = total;
      let part: u8[] = [];
      for (let i = pos; i < end; i++) part.push(z.out[i as usize]!);
      appendPngChunk(out, 0x49, 0x44, 0x41, 0x54, part);
      pos = end;
    }
  } else {
    appendPngChunk(out, 0x49, 0x44, 0x41, 0x54, z.out);
  }

  const empty: u8[] = [];
  appendPngChunk(out, 0x49, 0x45, 0x4e, 0x44, empty);
  return out;
}

function makeSolidRgba(w: i64, h: i64, r: u8, g: u8, b: u8, a: u8): u8[] {
  let px: u8[] = new Array(w * h * 4).fill(0 as u8);
  for (let i: i64 = 0; i < w * h; i++) {
    px[(i * 4) as usize] = r;
    px[(i * 4 + 1) as usize] = g;
    px[(i * 4 + 2) as usize] = b;
    px[(i * 4 + 3) as usize] = a;
  }
  return px;
}

function makeGradientRgba(w: i64, h: i64): u8[] {
  let px: u8[] = new Array(w * h * 4).fill(0 as u8);
  for (let y: i64 = 0; y < h; y++) {
    for (let x: i64 = 0; x < w; x++) {
      const o = (y * w + x) * 4;
      px[o as usize] = ((x * 255) / (w > 1 ? w - 1 : 1)) as u8;
      px[(o + 1) as usize] = ((y * 255) / (h > 1 ? h - 1 : 1)) as u8;
      px[(o + 2) as usize] = (((x + y) * 19) & 0xff) as u8;
      px[(o + 3) as usize] = ((x * 37 + y * 53) & 0xff) as u8;
    }
  }
  return px;
}

function expectBytesEqual(a: Ref<u8[]>, b: Ref<u8[]>): void {
  expect(a.length as i64).toBe(b.length as i64);
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) {
      expect(a[i]! as i64).toBe(b[i]! as i64);
      return;
    }
  }
}

function maxChannelDiffRgb(a: Ref<u8[]>, b: Ref<u8[]>): i64 {
  let maxD: i64 = 0;
  const n = (a.length as i64) / 4;
  for (let i: i64 = 0; i < n; i++) {
    for (let c: i64 = 0; c < 3; c++) {
      const d =
        (a[(i * 4 + c) as usize] as i64) - (b[(i * 4 + c) as usize] as i64);
      const ad = d < 0 ? -d : d;
      if (ad > maxD) maxD = ad;
    }
  }
  return maxD;
}

// ============================================================================
// PNG tests
// ============================================================================

test("PNG lossless RGBA round-trip: 1x1, odd sizes, gradients, and alpha", () => {
  // 1x1 semi-transparent pixel
  const px1 = makeSolidRgba(1, 1, 12, 34, 56, 78);
  const enc1 = encodePng(px1, 1, 1);
  expect(enc1.ok).toBe(true);
  expect(detectImageFormat(enc1.data)).toBe("png");
  const dec1 = decodePng(enc1.data);
  expect(dec1.ok).toBe(true);
  expect(dec1.width).toBe(1);
  expect(dec1.height).toBe(1);
  expectBytesEqual(dec1.pixels, px1);

  // Odd dimensions 13x11 gradient with full alpha variation
  const px2 = makeGradientRgba(13, 11);
  const enc2 = encodePng(px2, 13, 11);
  expect(enc2.ok).toBe(true);
  const dec2 = decodeImage(enc2.data);
  expect(dec2.ok).toBe(true);
  expect(dec2.width).toBe(13);
  expect(dec2.height).toBe(11);
  expectBytesEqual(dec2.pixels, px2);

  // Larger 33x27 image with horizontal, vertical, and diagonal structure
  let px3: u8[] = new Array(33 * 27 * 4).fill(0 as u8);
  for (let y: i64 = 0; y < 27; y++) {
    for (let x: i64 = 0; x < 33; x++) {
      const o = (y * 33 + x) * 4;
      px3[o as usize] = ((x * 7 + y * 3) & 0xff) as u8;
      px3[(o + 1) as usize] = ((y * 9) & 0xff) as u8;
      px3[(o + 2) as usize] = ((x * 11) & 0xff) as u8;
      px3[(o + 3) as usize] = (y % 2 === 0 ? 255 : 128) as u8;
    }
  }
  const enc3 = encodePng(px3, 33, 27);
  expect(enc3.ok).toBe(true);
  const dec3 = decodePng(enc3.data);
  expect(dec3.ok).toBe(true);
  expectBytesEqual(dec3.pixels, px3);
});

test("PNG decode exercises all 5 scanline filters explicitly and split IDAT chunks", () => {
  // 4x5 RGBA image, one row per filter type: 0=None, 1=Sub, 2=Up, 3=Avg, 4=Paeth.
  const w: i64 = 4;
  const h: i64 = 5;
  const expected = makeGradientRgba(w, h);
  const rowLen = w * 4;
  let raw: u8[] = [];
  for (let y: i64 = 0; y < h; y++) {
    const f = y; // filter 0, 1, 2, 3, 4
    raw.push(f as u8);
    for (let i: i64 = 0; i < rowLen; i++) {
      const x = expected[(y * rowLen + i) as usize] as i64;
      const a = i >= 4 ? (expected[(y * rowLen + i - 4) as usize] as i64) : 0;
      const b = y > 0 ? (expected[((y - 1) * rowLen + i) as usize] as i64) : 0;
      const c =
        y > 0 && i >= 4
          ? (expected[((y - 1) * rowLen + i - 4) as usize] as i64)
          : 0;
      let pred: i64 = 0;
      if (f === 1) pred = a;
      else if (f === 2) pred = b;
      else if (f === 3) pred = (a + b) >> 1;
      else if (f === 4) {
        const p = a + b - c;
        const pa = p - a < 0 ? a - p : p - a;
        const pb = p - b < 0 ? b - p : p - b;
        const pc = p - c < 0 ? c - p : p - c;
        pred = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      }
      raw.push(((x - pred) & 0xff) as u8);
    }
  }
  const empty: u8[] = [];
  // Split IDAT into 7-byte chunks to verify multi-IDAT concatenation.
  const png = buildCustomPng(w, h, 8, 6, 0, raw, empty, empty, 7);
  const dec = decodePng(png);
  expect(dec.ok).toBe(true);
  expect(dec.width).toBe(w);
  expect(dec.height).toBe(h);
  expectBytesEqual(dec.pixels, expected);
});

test("PNG decode supports grayscale, RGB, palette+tRNS, gray+alpha, and 16-bit depth", () => {
  const empty: u8[] = [];

  // Color type 0: 8-bit grayscale with tRNS (gray=42 transparent)
  const grayRaw: u8[] = [0, 10, 42, 0, 200, 255];
  const grayTrns: u8[] = [0, 42];
  const grayPng = buildCustomPng(2, 2, 8, 0, 0, grayRaw, empty, grayTrns);
  const grayDec = decodePng(grayPng);
  expect(grayDec.ok).toBe(true);
  const grayExp: u8[] = [
    10, 10, 10, 255, 42, 42, 42, 0, 200, 200, 200, 255, 255, 255, 255, 255,
  ];
  expectBytesEqual(grayDec.pixels, grayExp);

  // Color type 2: 8-bit RGB with tRNS
  const rgbRaw: u8[] = [0, 255, 0, 0, 0, 255, 0];
  const rgbTrns: u8[] = [0, 0, 0, 255, 0, 0]; // green is transparent
  const rgbPng = buildCustomPng(2, 1, 8, 2, 0, rgbRaw, empty, rgbTrns);
  const rgbDec = decodePng(rgbPng);
  expect(rgbDec.ok).toBe(true);
  const rgbExp: u8[] = [255, 0, 0, 255, 0, 255, 0, 0];
  expectBytesEqual(rgbDec.pixels, rgbExp);

  // Color type 3: 8-bit Indexed/Palette with PLTE + tRNS
  const plte: u8[] = [255, 0, 0, 0, 255, 0, 0, 0, 255];
  const palTrns: u8[] = [255, 100]; // entry 2 defaults to 255
  const palRaw: u8[] = [0, 0, 1, 2];
  const palPng = buildCustomPng(3, 1, 8, 3, 0, palRaw, plte, palTrns);
  const palDec = decodePng(palPng);
  expect(palDec.ok).toBe(true);
  const palExp: u8[] = [255, 0, 0, 255, 0, 255, 0, 100, 0, 0, 255, 255];
  expectBytesEqual(palDec.pixels, palExp);

  // Color type 4: 8-bit Grayscale + Alpha
  const gaRaw: u8[] = [0, 90, 180, 210, 40];
  const gaPng = buildCustomPng(2, 1, 8, 4, 0, gaRaw, empty, empty);
  const gaDec = decodePng(gaPng);
  expect(gaDec.ok).toBe(true);
  const gaExp: u8[] = [90, 90, 90, 180, 210, 210, 210, 40];
  expectBytesEqual(gaDec.pixels, gaExp);

  // Color type 6: 16-bit RGBA (high bytes preserved)
  const rgba16Raw: u8[] = [0, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0];
  const rgba16Png = buildCustomPng(1, 1, 16, 6, 0, rgba16Raw, empty, empty);
  const rgba16Dec = decodePng(rgba16Png);
  expect(rgba16Dec.ok).toBe(true);
  const rgba16Exp: u8[] = [0x12, 0x56, 0x9a, 0xde];
  expectBytesEqual(rgba16Dec.pixels, rgba16Exp);
});

test("PNG decode supports Adam7 interlacing on odd dimensions", () => {
  const w: i64 = 9;
  const h: i64 = 7;
  const expected = makeGradientRgba(w, h);
  const xs: i64[] = [0, 4, 0, 2, 0, 1, 0];
  const ys: i64[] = [0, 0, 4, 0, 2, 0, 1];
  const xstep: i64[] = [8, 8, 4, 4, 2, 2, 1];
  const ystep: i64[] = [8, 8, 8, 4, 4, 2, 2];

  let raw: u8[] = [];
  for (let p: i64 = 0; p < 7; p++) {
    const x0 = xs[p as usize]!;
    const y0 = ys[p as usize]!;
    const dx = xstep[p as usize]!;
    const dy = ystep[p as usize]!;
    if (w <= x0 || h <= y0) continue;
    const pw = (w - x0 + dx - 1) / dx;
    const ph = (h - y0 + dy - 1) / dy;
    for (let py: i64 = 0; py < ph; py++) {
      raw.push(0 as u8); // filter None
      const imgY = y0 + py * dy;
      for (let px: i64 = 0; px < pw; px++) {
        const imgX = x0 + px * dx;
        const o = (imgY * w + imgX) * 4;
        raw.push(expected[o as usize]!);
        raw.push(expected[(o + 1) as usize]!);
        raw.push(expected[(o + 2) as usize]!);
        raw.push(expected[(o + 3) as usize]!);
      }
    }
  }
  const empty: u8[] = [];
  const png = buildCustomPng(w, h, 8, 6, 1, raw, empty, empty);
  const dec = decodePng(png);
  expect(dec.ok).toBe(true);
  expect(dec.width).toBe(w);
  expect(dec.height).toBe(h);
  expectBytesEqual(dec.pixels, expected);
});

test("PNG rejects corrupt signature, bad CRC, truncation, and huge dimensions", () => {
  const px = makeSolidRgba(4, 4, 10, 20, 30, 255);
  const valid = encodePng(px, 4, 4);
  expect(valid.ok).toBe(true);

  // Bad signature
  let badSig: u8[] = [];
  for (let i: usize = 0; i < valid.data.length; i++)
    badSig.push(valid.data[i]!);
  badSig[0] = 0x00 as u8;
  expect(decodePng(badSig).ok).toBe(false);

  // Corrupt CRC (flip last byte of IHDR chunk CRC at offset 8 + 4 + 4 + 13 + 3 = 32)
  let badCrc: u8[] = [];
  for (let i: usize = 0; i < valid.data.length; i++)
    badCrc.push(valid.data[i]!);
  badCrc[32] = ((badCrc[32] as i64) ^ 0xff) as u8;
  expect(decodePng(badCrc).ok).toBe(false);

  // Truncated
  let trunc: u8[] = [];
  for (let i: usize = 0; i < valid.data.length - 6; i++)
    trunc.push(valid.data[i]!);
  expect(decodePng(trunc).ok).toBe(false);

  // Exceeds maxPixels cap (4x4 = 16 > 10)
  const overCap = decodePng(valid.data, 10);
  expect(overCap.ok).toBe(false);

  // Huge IHDR dimensions (100000 x 100000) refused before allocation
  let hugePng: u8[] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  let ihdr: u8[] = [];
  pushU32BE(ihdr, 100000);
  pushU32BE(ihdr, 100000);
  ihdr.push(8 as u8);
  ihdr.push(6 as u8);
  ihdr.push(0 as u8);
  ihdr.push(0 as u8);
  ihdr.push(0 as u8);
  appendPngChunk(hugePng, 0x49, 0x48, 0x44, 0x52, ihdr);
  const empty: u8[] = [];
  appendPngChunk(hugePng, 0x49, 0x45, 0x4e, 0x44, empty);
  expect(decodePng(hugePng).ok).toBe(false);
});

// ============================================================================
// JPEG tests
// ============================================================================

test("JPEG encode/decode round-trip for solid colors and gradients across qualities", () => {
  // Solid red 16x16 at quality 95
  const solid = makeSolidRgba(16, 16, 200, 60, 40, 123);
  const enc95 = encodeJpeg(solid, 16, 16, 95);
  expect(enc95.ok).toBe(true);
  expect(detectImageFormat(enc95.data)).toBe("jpeg");
  const dec95 = decodeJpeg(enc95.data);
  expect(dec95.ok).toBe(true);
  expect(dec95.width).toBe(16);
  expect(dec95.height).toBe(16);
  expect(maxChannelDiffRgb(dec95.pixels, solid) <= 4).toBe(true);
  // JPEG drops alpha, so decoded alpha must be 255
  expect(dec95.pixels[3]! as i64).toBe(255);

  // Smooth gradient 17x13 (non-multiple of 8) at quality 50, 85, 95
  let grad: u8[] = new Array(17 * 13 * 4).fill(0 as u8);
  for (let y: i64 = 0; y < 13; y++) {
    for (let x: i64 = 0; x < 17; x++) {
      const o = (y * 17 + x) * 4;
      grad[o as usize] = ((x * 240) / 16) as u8;
      grad[(o + 1) as usize] = ((y * 240) / 12) as u8;
      grad[(o + 2) as usize] = (128 + (x - y) * 3) as u8;
      grad[(o + 3) as usize] = 255 as u8;
    }
  }

  const j50 = encodeJpeg(grad, 17, 13, 50);
  const j85 = encodeJpeg(grad, 17, 13, 85);
  const j95 = encodeJpeg(grad, 17, 13, 95);
  expect(j50.ok).toBe(true);
  expect(j85.ok).toBe(true);
  expect(j95.ok).toBe(true);

  const d50 = decodeImage(j50.data);
  const d85 = decodeImage(j85.data);
  const d95 = decodeImage(j95.data);
  expect(d50.ok).toBe(true);
  expect(d85.ok).toBe(true);
  expect(d95.ok).toBe(true);
  expect(d50.width).toBe(17);
  expect(d50.height).toBe(13);

  const err50 = maxChannelDiffRgb(d50.pixels, grad);
  const err85 = maxChannelDiffRgb(d85.pixels, grad);
  const err95 = maxChannelDiffRgb(d95.pixels, grad);
  expect(err50 <= 25).toBe(true);
  expect(err85 <= 12).toBe(true);
  expect(err95 <= 6).toBe(true);
  expect(err95 <= err50).toBe(true);

  // 1x1 JPEG round-trip
  const px1 = makeSolidRgba(1, 1, 100, 150, 200, 255);
  const enc1 = encodeJpeg(px1, 1, 1, 90);
  expect(enc1.ok).toBe(true);
  const dec1 = decodeJpeg(enc1.data);
  expect(dec1.ok).toBe(true);
  expect(dec1.width).toBe(1);
  expect(dec1.height).toBe(1);
  expect(maxChannelDiffRgb(dec1.pixels, px1) <= 5).toBe(true);
});

test("JPEG rejects corrupt SOI, truncated scan, progressive SOF2, and huge dimensions", () => {
  const px = makeSolidRgba(8, 8, 80, 120, 160, 255);
  const valid = encodeJpeg(px, 8, 8, 80);
  expect(valid.ok).toBe(true);

  // Bad SOI
  let badSoi: u8[] = [0x00, 0xd8, 0xff, 0xe0];
  expect(decodeJpeg(badSoi).ok).toBe(false);

  // Truncated in middle of entropy scan
  let trunc: u8[] = [];
  for (let i: usize = 0; i < valid.data.length - 8; i++)
    trunc.push(valid.data[i]!);
  expect(decodeJpeg(trunc).ok).toBe(false);

  // Exceeds maxPixels cap (8x8 = 64 > 32)
  expect(decodeJpeg(valid.data, 32).ok).toBe(false);

  // Unsupported progressive SOF2 marker
  let sof2: u8[] = [
    0xff, 0xd8, 0xff, 0xc2, 0x00, 0x0b, 0x08, 0x00, 0x08, 0x00, 0x08, 0x01,
    0x01, 0x11, 0x00, 0xff, 0xd9,
  ];
  expect(decodeJpeg(sof2).ok).toBe(false);

  // Huge SOF0 dimensions (60000 x 60000) refused before allocation
  let huge: u8[] = [
    0xff, 0xd8, 0xff, 0xc0, 0x00, 0x0b, 0x08, 0xea, 0x60, 0xea, 0x60, 0x01,
    0x01, 0x11, 0x00, 0xff, 0xd9,
  ];
  expect(decodeJpeg(huge).ok).toBe(false);
});

// ============================================================================
// Pixel operation tests
// ============================================================================

test("Pixel operations: crop, resize, nearest, flip, rotate, and composite", () => {
  // 2x2 distinct RGBA pixels
  const img: u8[] = [
    10,
    20,
    30,
    255, // (0,0)
    40,
    50,
    60,
    255, // (1,0)
    70,
    80,
    90,
    255, // (0,1)
    100,
    110,
    120,
    255, // (1,1)
  ];

  // Crop bottom-right 1x1
  const cropped = cropRgba(img, 2, 2, 1, 1, 1, 1);
  const cropExp: u8[] = [100, 110, 120, 255];
  expectBytesEqual(cropped, cropExp);
  // Out-of-bounds crop rejected
  expect(cropRgba(img, 2, 2, 1, 1, 2, 1).length as i64).toBe(0);

  // Flip horizontal and double-flip identity
  const fh = flipRgba(img, 2, 2, true);
  const fhExp: u8[] = [
    40, 50, 60, 255, 10, 20, 30, 255, 100, 110, 120, 255, 70, 80, 90, 255,
  ];
  expectBytesEqual(fh, fhExp);
  expectBytesEqual(flipRgba(fh, 2, 2, true), img);

  // Flip vertical
  const fv = flipRgba(img, 2, 2, false);
  const fvExp: u8[] = [
    70, 80, 90, 255, 100, 110, 120, 255, 10, 20, 30, 255, 40, 50, 60, 255,
  ];
  expectBytesEqual(fv, fvExp);

  // Rotate 90 clockwise on non-square 2x1 -> 1x2
  const rect: u8[] = [1, 2, 3, 255, 4, 5, 6, 255];
  const r90 = rotateRgba90(rect, 2, 1, 1);
  expect(r90.width).toBe(1);
  expect(r90.height).toBe(2);
  expectBytesEqual(r90.pixels, rect);
  const r360 = rotateRgba90(img, 2, 2, 4);
  expectBytesEqual(r360.pixels, img);

  // Resize alpha-weighted: opaque red next to transparent green -> no green bleed
  const twoPx: u8[] = [200, 0, 0, 255, 0, 255, 0, 0];
  const down = resizeRgba(twoPx, 2, 1, 1, 1);
  expect(down[0]! as i64).toBe(200);
  expect(down[1]! as i64).toBe(0);
  expect(down[2]! as i64).toBe(0);
  expect(down[3]! as i64).toBe(128);

  // Nearest-neighbor resize 2x2 -> 4x4
  const near = resizeRgbaNearest(img, 2, 2, 4, 4);
  expect(near.length as i64).toBe(64);
  expect(near[0]! as i64).toBe(10);
  expect(near[(3 * 4 + 0) as usize]! as i64).toBe(40);
  expect(near[(3 * 4 * 4 + 3 * 4) as usize]! as i64).toBe(100);

  // Composite semi-transparent blue over opaque red
  const dst = makeSolidRgba(2, 2, 200, 0, 0, 255);
  const src = makeSolidRgba(1, 1, 0, 0, 200, 255);
  const comp = compositeRgbaOver(dst, 2, 2, src, 1, 1, 1, 0, 0.5);
  // (0,0) untouched
  expect(comp[0]! as i64).toBe(200);
  expect(comp[2]! as i64).toBe(0);
  // (1,0) blended 50% red + 50% blue
  expect(comp[4]! as i64).toBe(100);
  expect(comp[6]! as i64).toBe(100);
  expect(comp[7]! as i64).toBe(255);
});

// ============================================================================
// Direct C-ABI tests (zero leaks)
// ============================================================================

test("C-ABI fsh_rt_image_encode/decode/take round-trip for PNG and JPEG plus error path", () => {
  let px = makeGradientRgba(6, 5);
  let res: i64[] = [0, 0, 0, 0];

  // PNG encode via C-ABI (format = 1)
  const encRun = unsafe {
    fsh_rt_image_encode(1, ptrOf(px[0]), 6, 5, 80, 0, mutPtrOf(res[0]))
  };
  expect(res[0]!).toBe(0);
  expect(res[3]! > 0).toBe(true);
  let pngBytes: u8[] = new Array(res[3]!).fill(0 as u8);
  unsafe {
    fsh_rt_image_take(encRun, mutPtrOf(pngBytes[0]));
  }

  // PNG decode via C-ABI
  let decRes: i64[] = [0, 0, 0, 0];
  const decRun = unsafe {
    fsh_rt_image_decode(
      ptrOf(pngBytes[0]),
      pngBytes.length as i64,
      1000,
      mutPtrOf(decRes[0]),
    )
  };
  expect(decRes[0]!).toBe(0);
  expect(decRes[1]!).toBe(6);
  expect(decRes[2]!).toBe(5);
  expect(decRes[3]!).toBe(6 * 5 * 4);
  let decodedPx: u8[] = new Array(decRes[3]!).fill(0 as u8);
  unsafe {
    fsh_rt_image_take(decRun, mutPtrOf(decodedPx[0]));
  }
  expectBytesEqual(decodedPx, px);

  // JPEG encode + decode via C-ABI (format = 0)
  let solid = makeSolidRgba(8, 8, 50, 180, 90, 255);
  let jRes: i64[] = [0, 0, 0, 0];
  const jEncRun = unsafe {
    fsh_rt_image_encode(0, ptrOf(solid[0]), 8, 8, 90, 0, mutPtrOf(jRes[0]))
  };
  expect(jRes[0]!).toBe(0);
  expect(jRes[3]! > 0).toBe(true);
  let jpegBytes: u8[] = new Array(jRes[3]!).fill(0 as u8);
  unsafe {
    fsh_rt_image_take(jEncRun, mutPtrOf(jpegBytes[0]));
  }
  let jDecRes: i64[] = [0, 0, 0, 0];
  const jDecRun = unsafe {
    fsh_rt_image_decode(
      ptrOf(jpegBytes[0]),
      jpegBytes.length as i64,
      1000,
      mutPtrOf(jDecRes[0]),
    )
  };
  expect(jDecRes[0]!).toBe(0);
  expect(jDecRes[1]!).toBe(8);
  expect(jDecRes[2]!).toBe(8);
  let jDecoded: u8[] = new Array(jDecRes[3]!).fill(0 as u8);
  unsafe {
    fsh_rt_image_take(jDecRun, mutPtrOf(jDecoded[0]));
  }
  expect(maxChannelDiffRgb(jDecoded, solid) <= 5).toBe(true);

  // Error path via C-ABI (corrupt bytes)
  let junk: u8[] = [1, 2, 3, 4, 5];
  let errRes: i64[] = [0, 0, 0, 0];
  const errRun = unsafe {
    fsh_rt_image_decode(ptrOf(junk[0]), 5, 1000, mutPtrOf(errRes[0]))
  };
  expect(errRes[0]!).toBe(1);
  expect(errRes[3]! > 0).toBe(true);
  let errMsg: u8[] = new Array(errRes[3]!).fill(0 as u8);
  unsafe {
    fsh_rt_image_take(errRun, mutPtrOf(errMsg[0]));
  }
  expect(new TextDecoder().decode(errMsg).length > 0).toBe(true);
});

test("C-ABI fsh_rt_image_resize and fsh_rt_image_crop", () => {
  let src: u8[] = [
    10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255,
  ];
  let cropped: u8[] = new Array(4).fill(0 as u8);
  unsafe {
    fsh_rt_image_crop(ptrOf(src[0]), 2, 1, 0, 1, 1, mutPtrOf(cropped[0]));
  }
  const cropExp: u8[] = [40, 50, 60, 255];
  expectBytesEqual(cropped, cropExp);

  let solid = makeSolidRgba(4, 4, 77, 88, 99, 255);
  let resized: u8[] = new Array(2 * 2 * 4).fill(0 as u8);
  unsafe {
    fsh_rt_image_resize(ptrOf(solid[0]), 4, 4, mutPtrOf(resized[0]), 2, 2);
  }
  const resExp = makeSolidRgba(2, 2, 77, 88, 99, 255);
  expectBytesEqual(resized, resExp);
});

test("Crop overflow and extreme aspect-ratio resize rejection", () => {
  let img = makeSolidRgba(2, 2, 10, 20, 30, 255);
  const maxI64: i64 = 0x7fffffffffffffff;

  // Signed i64 overflow in cropRgba (x + w or y + h would wrap negative)
  expect(cropRgba(img, 2, 2, maxI64, 0, 1, 1).length as i64).toBe(0);
  expect(cropRgba(img, 2, 2, 0, maxI64, 1, 1).length as i64).toBe(0);
  expect(cropRgba(img, 2, 2, 1, 0, maxI64, 1).length as i64).toBe(0);
  expect(cropRgba(img, 2, 2, 0, 1, 1, maxI64).length as i64).toBe(0);

  // Signed i64 overflow in C-ABI fsh_rt_image_crop leaves output untouched
  let untouched: u8[] = [99, 99, 99, 99];
  unsafe {
    fsh_rt_image_crop(
      ptrOf(img[0]),
      2,
      maxI64,
      0,
      1,
      1,
      mutPtrOf(untouched[0]),
    );
    fsh_rt_image_crop(
      ptrOf(img[0]),
      2,
      0,
      maxI64,
      1,
      1,
      mutPtrOf(untouched[0]),
    );
  }
  const untouchedExp: u8[] = [99, 99, 99, 99];
  expectBytesEqual(untouched, untouchedExp);

  // Extreme aspect-ratio resize where toWidth * height > max pixels (even though
  // width * height and toWidth * toHeight are each small) is rejected cleanly.
  let tall = makeSolidRgba(1, 2000, 11, 22, 33, 255);
  expect(resizeRgba(tall, 1, 2000, 1000000, 1).length as i64).toBe(0);
  let outSentinel: u8[] = [42, 42, 42, 42];
  unsafe {
    fsh_rt_image_resize(
      ptrOf(tall[0]),
      1,
      2000,
      mutPtrOf(outSentinel[0]),
      1000000,
      1,
    );
  }
  const sentinelExp: u8[] = [42, 42, 42, 42];
  expectBytesEqual(outSentinel, sentinelExp);
});
