// Pure-Fish image codecs (PNG per RFC 2083 and baseline JPEG per ITU-T T.81 / JFIF)
// and RGBA8888 pixel operations (resize, crop, flip, rotate, alpha-over composite).
// Reuses the pure-Fish zlib/CRC-32 implementation in src/std/modules/zlib_fish.fsh.

import { zlibCrc32, zlibRun } from "../../std/modules/zlib_fish.fsh";

export type ImageFormatKind = "png" | "jpeg" | "unknown";

export type ImageDecodeResult = {
  ok: boolean;
  width: i64;
  height: i64;
  pixels: u8[];
  error: string;
};

export type ImageEncodeResult = {
  ok: boolean;
  data: u8[];
  error: string;
};

export type ImageRotateResult = {
  width: i64;
  height: i64;
  pixels: u8[];
};

export const IMAGE_DEFAULT_MAX_PIXELS: i64 = 268402689;
const IMAGE_HARD_MAX_PIXELS: i64 = 536870912;
const IMAGE_MAX_PNG_DIM: i64 = 1000000;
const IMAGE_MAX_JPEG_DIM: i64 = 65535;

// ============================================================================
// Binary & numeric helpers
// ============================================================================

function readU16BE(data: Ref<u8[]>, off: i64): i64 {
  const b0 = data[off as usize] as i64;
  const b1 = data[(off + 1) as usize] as i64;
  return (b0 << 8) | b1;
}

function readU32BE(data: Ref<u8[]>, off: i64): i64 {
  const b0 = data[off as usize] as i64;
  const b1 = data[(off + 1) as usize] as i64;
  const b2 = data[(off + 2) as usize] as i64;
  const b3 = data[(off + 3) as usize] as i64;
  return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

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

function clampByteF64(v: f64): u8 {
  if (v <= 0.0 || v !== v) return 0 as u8;
  if (v >= 255.0) return 255 as u8;
  return (v + 0.5) as u8;
}

function clampI64(v: i64, lo: i64, hi: i64): i64 {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

function absI64(v: i64): i64 {
  return v < 0 ? -v : v;
}

function roundF64ToI64(v: f64): i64 {
  if (v >= 0.0) return Math.floor(v + 0.5) as i64;
  return Math.ceil(v - 0.5) as i64;
}

function effectiveMaxPixels(maxPixels: i64): i64 {
  if (maxPixels <= 0) return 0;
  if (maxPixels > IMAGE_HARD_MAX_PIXELS) return IMAGE_HARD_MAX_PIXELS;
  return maxPixels;
}

function decodeFail(msg: string): ImageDecodeResult {
  return { ok: false, width: 0, height: 0, pixels: [], error: msg };
}

function encodeFail(msg: string): ImageEncodeResult {
  return { ok: false, data: [], error: msg };
}

function checkDimensions(
  width: i64,
  height: i64,
  maxDim: i64,
  maxPixels: i64,
): string {
  if (width <= 0 || height <= 0) {
    return "image dimensions must be positive";
  }
  if (width > maxDim || height > maxDim) {
    return `image dimensions ${width}x${height} exceed maximum ${maxDim}`;
  }
  const limit = effectiveMaxPixels(maxPixels);
  if (limit <= 0 || width > limit / height) {
    return `the image is ${width}x${height}, past the limit of ${maxPixels} pixels`;
  }
  return "";
}

// ============================================================================
// Format detection & top-level dispatch
// ============================================================================

export function detectImageFormat(data: Ref<u8[]>): ImageFormatKind {
  const n = data.length as i64;
  if (
    n >= 8 &&
    data[0] === (0x89 as u8) &&
    data[1] === (0x50 as u8) &&
    data[2] === (0x4e as u8) &&
    data[3] === (0x47 as u8) &&
    data[4] === (0x0d as u8) &&
    data[5] === (0x0a as u8) &&
    data[6] === (0x1a as u8) &&
    data[7] === (0x0a as u8)
  ) {
    return "png";
  }
  if (
    n >= 3 &&
    data[0] === (0xff as u8) &&
    data[1] === (0xd8 as u8) &&
    data[2] === (0xff as u8)
  ) {
    return "jpeg";
  }
  return "unknown";
}

export function decodeImage(
  data: Ref<u8[]>,
  maxPixels: i64 = IMAGE_DEFAULT_MAX_PIXELS,
): ImageDecodeResult {
  const kind = detectImageFormat(data);
  if (kind === "png") return decodePng(data, maxPixels);
  if (kind === "jpeg") return decodeJpeg(data, maxPixels);
  return decodeFail("the data is not a supported PNG or JPEG image");
}

// format: 0 = JPEG, 1 = PNG
export function encodeImage(
  format: i64,
  pixels: Ref<u8[]>,
  width: i64,
  height: i64,
  quality: i64 = 80,
): ImageEncodeResult {
  if (format === 0) return encodeJpeg(pixels, width, height, quality);
  if (format === 1) return encodePng(pixels, width, height);
  return encodeFail(`unsupported image encode format ${format}`);
}

// ============================================================================
// PNG decoder & encoder (RFC 2083)
// ============================================================================

const PNG_SIG: u8[] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

const ADAM7_X_START: i64[] = [0, 4, 0, 2, 0, 1, 0];
const ADAM7_Y_START: i64[] = [0, 0, 4, 0, 2, 0, 1];
const ADAM7_X_STEP: i64[] = [8, 8, 4, 4, 2, 2, 1];
const ADAM7_Y_STEP: i64[] = [8, 8, 8, 4, 4, 2, 2];

function pngSamplesPerPixel(colorType: i64): i64 {
  if (colorType === 0) return 1;
  if (colorType === 2) return 3;
  if (colorType === 3) return 1;
  if (colorType === 4) return 2;
  if (colorType === 6) return 4;
  return 0;
}

function pngValidColorAndDepth(colorType: i64, bitDepth: i64): boolean {
  if (colorType === 0) {
    return (
      bitDepth === 1 ||
      bitDepth === 2 ||
      bitDepth === 4 ||
      bitDepth === 8 ||
      bitDepth === 16
    );
  }
  if (colorType === 2 || colorType === 4 || colorType === 6) {
    return bitDepth === 8 || bitDepth === 16;
  }
  if (colorType === 3) {
    return bitDepth === 1 || bitDepth === 2 || bitDepth === 4 || bitDepth === 8;
  }
  return false;
}

function pngRowBytes(width: i64, colorType: i64, bitDepth: i64): i64 {
  const spp = pngSamplesPerPixel(colorType);
  const bits = width * spp * bitDepth;
  return (bits + 7) / 8;
}

function pngFilterBpp(colorType: i64, bitDepth: i64): i64 {
  const spp = pngSamplesPerPixel(colorType);
  const bpp = (spp * bitDepth + 7) / 8;
  return bpp < 1 ? 1 : bpp;
}

function paethPredictor(a: i64, b: i64, c: i64): i64 {
  const p = a + b - c;
  const pa = absI64(p - a);
  const pb = absI64(p - b);
  const pc = absI64(p - c);
  if (pa <= pb && pa <= pc) return a;
  if (pb <= pc) return b;
  return c;
}

function pngUnfilterRow(
  filterType: i64,
  raw: Ref<u8[]>,
  rawOff: i64,
  prev: Ref<u8[]>,
  recon: Mut<u8[]>,
  rowLen: i64,
  bpp: i64,
): boolean {
  if (filterType === 0) {
    for (let i: i64 = 0; i < rowLen; i++) {
      recon[i as usize] = raw[(rawOff + i) as usize]!;
    }
    return true;
  }
  if (filterType === 1) {
    for (let i: i64 = 0; i < rowLen; i++) {
      const a = i >= bpp ? (recon[(i - bpp) as usize] as i64) : 0;
      const x = raw[(rawOff + i) as usize] as i64;
      recon[i as usize] = ((x + a) & 0xff) as u8;
    }
    return true;
  }
  if (filterType === 2) {
    for (let i: i64 = 0; i < rowLen; i++) {
      const b = prev[i as usize] as i64;
      const x = raw[(rawOff + i) as usize] as i64;
      recon[i as usize] = ((x + b) & 0xff) as u8;
    }
    return true;
  }
  if (filterType === 3) {
    for (let i: i64 = 0; i < rowLen; i++) {
      const a = i >= bpp ? (recon[(i - bpp) as usize] as i64) : 0;
      const b = prev[i as usize] as i64;
      const x = raw[(rawOff + i) as usize] as i64;
      recon[i as usize] = ((x + ((a + b) >> 1)) & 0xff) as u8;
    }
    return true;
  }
  if (filterType === 4) {
    for (let i: i64 = 0; i < rowLen; i++) {
      const a = i >= bpp ? (recon[(i - bpp) as usize] as i64) : 0;
      const b = prev[i as usize] as i64;
      const c = i >= bpp ? (prev[(i - bpp) as usize] as i64) : 0;
      const x = raw[(rawOff + i) as usize] as i64;
      recon[i as usize] = ((x + paethPredictor(a, b, c)) & 0xff) as u8;
    }
    return true;
  }
  return false;
}

function pngScaleSubByte(val: i64, bitDepth: i64): u8 {
  if (bitDepth === 1) return (val !== 0 ? 255 : 0) as u8;
  if (bitDepth === 2) return (val * 85) as u8;
  if (bitDepth === 4) return (val * 17) as u8;
  return (val & 0xff) as u8;
}

function pngUnpackRowToRgba(
  recon: Ref<u8[]>,
  passW: i64,
  colorType: i64,
  bitDepth: i64,
  palette: Ref<u8[]>,
  paletteEntries: i64,
  trns: Ref<u8[]>,
  hasTrns: boolean,
  out: Mut<u8[]>,
  imgW: i64,
  xStart: i64,
  xStep: i64,
  dstY: i64,
): boolean {
  const rowBase = dstY * imgW;
  if (colorType === 6) {
    if (bitDepth === 8) {
      for (let x: i64 = 0; x < passW; x++) {
        const s = x * 4;
        const d = (rowBase + xStart + x * xStep) * 4;
        out[d as usize] = recon[s as usize]!;
        out[(d + 1) as usize] = recon[(s + 1) as usize]!;
        out[(d + 2) as usize] = recon[(s + 2) as usize]!;
        out[(d + 3) as usize] = recon[(s + 3) as usize]!;
      }
      return true;
    }
    // 16-bit RGBA
    for (let x: i64 = 0; x < passW; x++) {
      const s = x * 8;
      const d = (rowBase + xStart + x * xStep) * 4;
      out[d as usize] = recon[s as usize]!;
      out[(d + 1) as usize] = recon[(s + 2) as usize]!;
      out[(d + 2) as usize] = recon[(s + 4) as usize]!;
      out[(d + 3) as usize] = recon[(s + 6) as usize]!;
    }
    return true;
  }

  if (colorType === 2) {
    const trnsR = hasTrns && trns.length >= 6 ? readU16BE(trns, 0) : -1;
    const trnsG = hasTrns && trns.length >= 6 ? readU16BE(trns, 2) : -1;
    const trnsB = hasTrns && trns.length >= 6 ? readU16BE(trns, 4) : -1;
    if (bitDepth === 8) {
      for (let x: i64 = 0; x < passW; x++) {
        const s = x * 3;
        const r = recon[s as usize]!;
        const g = recon[(s + 1) as usize]!;
        const b = recon[(s + 2) as usize]!;
        const a: u8 =
          hasTrns &&
          (r as i64) === trnsR &&
          (g as i64) === trnsG &&
          (b as i64) === trnsB
            ? (0 as u8)
            : (255 as u8);
        const d = (rowBase + xStart + x * xStep) * 4;
        out[d as usize] = r;
        out[(d + 1) as usize] = g;
        out[(d + 2) as usize] = b;
        out[(d + 3) as usize] = a;
      }
      return true;
    }
    // 16-bit RGB
    for (let x: i64 = 0; x < passW; x++) {
      const s = x * 6;
      const r16 = readU16BE(recon, s);
      const g16 = readU16BE(recon, s + 2);
      const b16 = readU16BE(recon, s + 4);
      const a: u8 =
        hasTrns && r16 === trnsR && g16 === trnsG && b16 === trnsB
          ? (0 as u8)
          : (255 as u8);
      const d = (rowBase + xStart + x * xStep) * 4;
      out[d as usize] = recon[s as usize]!;
      out[(d + 1) as usize] = recon[(s + 2) as usize]!;
      out[(d + 2) as usize] = recon[(s + 4) as usize]!;
      out[(d + 3) as usize] = a;
    }
    return true;
  }

  if (colorType === 4) {
    if (bitDepth === 8) {
      for (let x: i64 = 0; x < passW; x++) {
        const s = x * 2;
        const g = recon[s as usize]!;
        const a = recon[(s + 1) as usize]!;
        const d = (rowBase + xStart + x * xStep) * 4;
        out[d as usize] = g;
        out[(d + 1) as usize] = g;
        out[(d + 2) as usize] = g;
        out[(d + 3) as usize] = a;
      }
      return true;
    }
    // 16-bit Grayscale + Alpha
    for (let x: i64 = 0; x < passW; x++) {
      const s = x * 4;
      const g = recon[s as usize]!;
      const a = recon[(s + 2) as usize]!;
      const d = (rowBase + xStart + x * xStep) * 4;
      out[d as usize] = g;
      out[(d + 1) as usize] = g;
      out[(d + 2) as usize] = g;
      out[(d + 3) as usize] = a;
    }
    return true;
  }

  if (colorType === 0) {
    const trnsGray = hasTrns && trns.length >= 2 ? readU16BE(trns, 0) : -1;
    if (bitDepth === 8) {
      for (let x: i64 = 0; x < passW; x++) {
        const g = recon[x as usize]!;
        const a: u8 =
          hasTrns && (g as i64) === trnsGray ? (0 as u8) : (255 as u8);
        const d = (rowBase + xStart + x * xStep) * 4;
        out[d as usize] = g;
        out[(d + 1) as usize] = g;
        out[(d + 2) as usize] = g;
        out[(d + 3) as usize] = a;
      }
      return true;
    }
    if (bitDepth === 16) {
      for (let x: i64 = 0; x < passW; x++) {
        const s = x * 2;
        const g16 = readU16BE(recon, s);
        const g = recon[s as usize]!;
        const a: u8 = hasTrns && g16 === trnsGray ? (0 as u8) : (255 as u8);
        const d = (rowBase + xStart + x * xStep) * 4;
        out[d as usize] = g;
        out[(d + 1) as usize] = g;
        out[(d + 2) as usize] = g;
        out[(d + 3) as usize] = a;
      }
      return true;
    }
    // 1, 2, or 4-bit Grayscale
    const mask = (1 << bitDepth) - 1;
    const perByte = 8 / bitDepth;
    for (let x: i64 = 0; x < passW; x++) {
      const byteIdx = x / perByte;
      const shift = 8 - bitDepth - (x % perByte) * bitDepth;
      const rawVal = ((recon[byteIdx as usize] as i64) >> shift) & mask;
      const g = pngScaleSubByte(rawVal, bitDepth);
      const a: u8 = hasTrns && rawVal === trnsGray ? (0 as u8) : (255 as u8);
      const d = (rowBase + xStart + x * xStep) * 4;
      out[d as usize] = g;
      out[(d + 1) as usize] = g;
      out[(d + 2) as usize] = g;
      out[(d + 3) as usize] = a;
    }
    return true;
  }

  if (colorType === 3) {
    const mask = (1 << bitDepth) - 1;
    const perByte = 8 / bitDepth;
    const trnsLen = trns.length as i64;
    for (let x: i64 = 0; x < passW; x++) {
      const idx =
        bitDepth === 8
          ? (recon[x as usize] as i64)
          : ((recon[(x / perByte) as usize] as i64) >>
              (8 - bitDepth - (x % perByte) * bitDepth)) &
            mask;
      if (idx < 0 || idx >= paletteEntries) return false;
      const p = idx * 3;
      const d = (rowBase + xStart + x * xStep) * 4;
      out[d as usize] = palette[p as usize]!;
      out[(d + 1) as usize] = palette[(p + 1) as usize]!;
      out[(d + 2) as usize] = palette[(p + 2) as usize]!;
      out[(d + 3) as usize] =
        hasTrns && idx < trnsLen ? trns[idx as usize]! : (255 as u8);
    }
    return true;
  }

  return false;
}

export function decodePng(
  data: Ref<u8[]>,
  maxPixels: i64 = IMAGE_DEFAULT_MAX_PIXELS,
): ImageDecodeResult {
  const n = data.length as i64;
  if (n < 8) return decodeFail("PNG data is too short for signature");
  for (let i: i64 = 0; i < 8; i++) {
    if (data[i as usize] !== PNG_SIG[i as usize]) {
      return decodeFail("invalid PNG signature");
    }
  }

  let hasIhdr = false;
  let hasIend = false;
  let hasPlte = false;
  let hasTrns = false;
  let width: i64 = 0;
  let height: i64 = 0;
  let bitDepth: i64 = 0;
  let colorType: i64 = 0;
  let interlace: i64 = 0;
  let palette: u8[] = [];
  let paletteEntries: i64 = 0;
  let trns: u8[] = [];
  let idat: u8[] = [];
  let maxIdatBytes: i64 = 0;

  let pos: i64 = 8;
  while (pos < n) {
    if (pos + 12 > n) return decodeFail("truncated PNG chunk header");
    const chunkLen = readU32BE(data, pos);
    if (chunkLen < 0 || chunkLen > 0x7fffffff) {
      return decodeFail("invalid PNG chunk length");
    }
    const payloadStart = pos + 8;
    const payloadEnd = payloadStart + chunkLen;
    if (payloadEnd + 4 > n) return decodeFail("truncated PNG chunk payload");

    // Verify chunk CRC-32 over chunk type (4 bytes) + payload.
    let crcBytes: u8[] = [];
    for (let i = pos + 4; i < payloadEnd; i++) {
      crcBytes.push(data[i as usize]!);
    }
    const expectedCrc = readU32BE(data, payloadEnd);
    const actualCrc = zlibCrc32(0, crcBytes);
    if (actualCrc !== expectedCrc) {
      return decodeFail("PNG chunk CRC mismatch");
    }

    const t0 = data[(pos + 4) as usize] as i64;
    const t1 = data[(pos + 5) as usize] as i64;
    const t2 = data[(pos + 6) as usize] as i64;
    const t3 = data[(pos + 7) as usize] as i64;
    const chunkType = (t0 << 24) | (t1 << 16) | (t2 << 8) | t3;

    // "IHDR" = 0x49484452
    if (chunkType === 0x49484452) {
      if (hasIhdr) return decodeFail("duplicate PNG IHDR chunk");
      if (chunkLen !== 13) return decodeFail("invalid PNG IHDR length");
      width = readU32BE(data, payloadStart);
      height = readU32BE(data, payloadStart + 4);
      bitDepth = data[(payloadStart + 8) as usize] as i64;
      colorType = data[(payloadStart + 9) as usize] as i64;
      const compression = data[(payloadStart + 10) as usize] as i64;
      const filterMethod = data[(payloadStart + 11) as usize] as i64;
      interlace = data[(payloadStart + 12) as usize] as i64;

      const dimErr = checkDimensions(
        width,
        height,
        IMAGE_MAX_PNG_DIM,
        maxPixels,
      );
      if (dimErr !== "") return decodeFail(dimErr);
      if (!pngValidColorAndDepth(colorType, bitDepth)) {
        return decodeFail(
          `unsupported PNG color type ${colorType} and bit depth ${bitDepth}`,
        );
      }
      if (compression !== 0 || filterMethod !== 0) {
        return decodeFail("unsupported PNG compression or filter method");
      }
      if (interlace !== 0 && interlace !== 1) {
        return decodeFail("unsupported PNG interlace method");
      }
      hasIhdr = true;
      maxIdatBytes = width * height * 8 + 1048576;
    } else if (!hasIhdr) {
      return decodeFail("PNG must begin with an IHDR chunk");
    } else if (chunkType === 0x504c5445) {
      // "PLTE"
      if (chunkLen === 0 || chunkLen % 3 !== 0 || chunkLen > 768) {
        return decodeFail("invalid PNG PLTE chunk length");
      }
      palette = [];
      for (let i = payloadStart; i < payloadEnd; i++) {
        palette.push(data[i as usize]!);
      }
      paletteEntries = chunkLen / 3;
      hasPlte = true;
    } else if (chunkType === 0x74524e53) {
      // "tRNS"
      if (colorType === 0 && chunkLen !== 2) {
        return decodeFail("invalid PNG tRNS chunk for grayscale");
      }
      if (colorType === 2 && chunkLen !== 6) {
        return decodeFail("invalid PNG tRNS chunk for RGB");
      }
      if (colorType === 3 && (!hasPlte || chunkLen > paletteEntries)) {
        return decodeFail("invalid PNG tRNS chunk for palette");
      }
      trns = [];
      for (let i = payloadStart; i < payloadEnd; i++) {
        trns.push(data[i as usize]!);
      }
      hasTrns = true;
    } else if (chunkType === 0x49444154) {
      // "IDAT"
      if ((idat.length as i64) + chunkLen > maxIdatBytes) {
        return decodeFail("PNG IDAT stream exceeds maximum size");
      }
      for (let i = payloadStart; i < payloadEnd; i++) {
        idat.push(data[i as usize]!);
      }
    } else if (chunkType === 0x49454e44) {
      // "IEND"
      if (chunkLen !== 0) return decodeFail("invalid PNG IEND length");
      hasIend = true;
      break;
    }

    pos = payloadEnd + 4;
  }

  if (!hasIhdr) return decodeFail("missing PNG IHDR chunk");
  if (!hasIend) return decodeFail("missing PNG IEND chunk");
  if (colorType === 3 && !hasPlte) return decodeFail("missing PNG PLTE chunk");
  if (idat.length === 0) return decodeFail("missing PNG IDAT chunk");

  // Compute exact expected decompressed byte count to guard against decompression bombs.
  let expectedRaw: i64 = 0;
  if (interlace === 0) {
    expectedRaw = height * (1 + pngRowBytes(width, colorType, bitDepth));
  } else {
    for (let p: i64 = 0; p < 7; p++) {
      const xs = ADAM7_X_START[p as usize]!;
      const ys = ADAM7_Y_START[p as usize]!;
      const xstep = ADAM7_X_STEP[p as usize]!;
      const ystep = ADAM7_Y_STEP[p as usize]!;
      if (width > xs && height > ys) {
        const pw = (width - xs + xstep - 1) / xstep;
        const ph = (height - ys + ystep - 1) / ystep;
        expectedRaw += ph * (1 + pngRowBytes(pw, colorType, bitDepth));
      }
    }
  }

  const emptyDict: u8[] = [];
  const inflated = zlibRun(true, 15, 0, 8, 0, emptyDict, idat, expectedRaw);
  if (inflated.status !== 0) {
    const msg =
      inflated.message !== ""
        ? `PNG inflate failed: ${inflated.message}`
        : "PNG inflate failed";
    return decodeFail(msg);
  }
  if ((inflated.out.length as i64) !== expectedRaw) {
    return decodeFail("PNG decompressed image data length mismatch");
  }

  const bpp = pngFilterBpp(colorType, bitDepth);
  let outPixels: u8[] = new Array(width * height * 4).fill(0 as u8);
  let rawPos: i64 = 0;

  if (interlace === 0) {
    const rowLen = pngRowBytes(width, colorType, bitDepth);
    let prev: u8[] = new Array(rowLen).fill(0 as u8);
    let recon: u8[] = new Array(rowLen).fill(0 as u8);
    for (let y: i64 = 0; y < height; y++) {
      const filterType = inflated.out[rawPos as usize] as i64;
      rawPos += 1;
      if (
        !pngUnfilterRow(
          filterType,
          inflated.out,
          rawPos,
          prev,
          recon,
          rowLen,
          bpp,
        )
      ) {
        return decodeFail(`invalid PNG scanline filter ${filterType}`);
      }
      rawPos += rowLen;
      if (
        !pngUnpackRowToRgba(
          recon,
          width,
          colorType,
          bitDepth,
          palette,
          paletteEntries,
          trns,
          hasTrns,
          outPixels,
          width,
          0,
          1,
          y,
        )
      ) {
        return decodeFail("invalid PNG palette index");
      }
      for (let i: i64 = 0; i < rowLen; i++) {
        prev[i as usize] = recon[i as usize]!;
      }
    }
  } else {
    for (let p: i64 = 0; p < 7; p++) {
      const xs = ADAM7_X_START[p as usize]!;
      const ys = ADAM7_Y_START[p as usize]!;
      const xstep = ADAM7_X_STEP[p as usize]!;
      const ystep = ADAM7_Y_STEP[p as usize]!;
      if (width <= xs || height <= ys) continue;
      const pw = (width - xs + xstep - 1) / xstep;
      const ph = (height - ys + ystep - 1) / ystep;
      const rowLen = pngRowBytes(pw, colorType, bitDepth);
      let prev: u8[] = new Array(rowLen).fill(0 as u8);
      let recon: u8[] = new Array(rowLen).fill(0 as u8);
      for (let py: i64 = 0; py < ph; py++) {
        const filterType = inflated.out[rawPos as usize] as i64;
        rawPos += 1;
        if (
          !pngUnfilterRow(
            filterType,
            inflated.out,
            rawPos,
            prev,
            recon,
            rowLen,
            bpp,
          )
        ) {
          return decodeFail(`invalid PNG scanline filter ${filterType}`);
        }
        rawPos += rowLen;
        if (
          !pngUnpackRowToRgba(
            recon,
            pw,
            colorType,
            bitDepth,
            palette,
            paletteEntries,
            trns,
            hasTrns,
            outPixels,
            width,
            xs,
            xstep,
            ys + py * ystep,
          )
        ) {
          return decodeFail("invalid PNG palette index");
        }
        for (let i: i64 = 0; i < rowLen; i++) {
          prev[i as usize] = recon[i as usize]!;
        }
      }
    }
  }

  return { ok: true, width, height, pixels: outPixels, error: "" };
}

function pngWriteChunk(
  out: Mut<u8[]>,
  t0: u8,
  t1: u8,
  t2: u8,
  t3: u8,
  payload: Ref<u8[]>,
): void {
  const len = payload.length as i64;
  pushU32BE(out, len);
  let crcBuf: u8[] = [t0, t1, t2, t3];
  out.push(t0);
  out.push(t1);
  out.push(t2);
  out.push(t3);
  for (let i: i64 = 0; i < len; i++) {
    const b = payload[i as usize]!;
    out.push(b);
    crcBuf.push(b);
  }
  const crc = zlibCrc32(0, crcBuf);
  pushU32BE(out, crc);
}

function pngApplyFilterRow(
  filterType: i64,
  pixels: Ref<u8[]>,
  rowOff: i64,
  hasPrev: boolean,
  prevOff: i64,
  rowLen: i64,
  dst: Mut<u8[]>,
): i64 {
  const bpp: i64 = 4;
  let score: i64 = 0;
  for (let i: i64 = 0; i < rowLen; i++) {
    const x = pixels[(rowOff + i) as usize] as i64;
    const a = i >= bpp ? (pixels[(rowOff + i - bpp) as usize] as i64) : 0;
    const b = hasPrev ? (pixels[(prevOff + i) as usize] as i64) : 0;
    const c =
      hasPrev && i >= bpp ? (pixels[(prevOff + i - bpp) as usize] as i64) : 0;
    let pred: i64 = 0;
    if (filterType === 1) pred = a;
    else if (filterType === 2) pred = b;
    else if (filterType === 3) pred = (a + b) >> 1;
    else if (filterType === 4) pred = paethPredictor(a, b, c);
    const v = (x - pred) & 0xff;
    dst[i as usize] = v as u8;
    score += v < 128 ? v : 256 - v;
  }
  return score;
}

export function encodePng(
  pixels: Ref<u8[]>,
  width: i64,
  height: i64,
): ImageEncodeResult {
  const dimErr = checkDimensions(
    width,
    height,
    IMAGE_MAX_PNG_DIM,
    IMAGE_HARD_MAX_PIXELS,
  );
  if (dimErr !== "") return encodeFail(dimErr);
  if ((pixels.length as i64) !== width * height * 4) {
    return encodeFail("RGBA pixel buffer size does not match dimensions");
  }

  const rowLen = width * 4;
  let filtered: u8[] = [];
  let cand: u8[] = new Array(rowLen).fill(0 as u8);
  let bestBuf: u8[] = new Array(rowLen).fill(0 as u8);

  for (let y: i64 = 0; y < height; y++) {
    const rowOff = y * rowLen;
    const prevOff = (y - 1) * rowLen;
    const hasPrev = y > 0;
    let bestFilter: i64 = 0;
    let bestScore: i64 = 0x7fffffffffffffff;

    for (let f: i64 = 0; f < 5; f++) {
      const s = pngApplyFilterRow(
        f,
        pixels,
        rowOff,
        hasPrev,
        prevOff,
        rowLen,
        cand,
      );
      if (s < bestScore) {
        bestScore = s;
        bestFilter = f;
        for (let i: i64 = 0; i < rowLen; i++) {
          bestBuf[i as usize] = cand[i as usize]!;
        }
      }
    }

    filtered.push(bestFilter as u8);
    for (let i: i64 = 0; i < rowLen; i++) {
      filtered.push(bestBuf[i as usize]!);
    }
  }

  const emptyDict: u8[] = [];
  const compressed = zlibRun(false, 15, 6, 8, 0, emptyDict, filtered, -1);
  if (compressed.status !== 0) {
    return encodeFail("PNG deflate compression failed");
  }

  let out: u8[] = [];
  for (let i: i64 = 0; i < 8; i++) out.push(PNG_SIG[i as usize]!);

  let ihdr: u8[] = [];
  pushU32BE(ihdr, width);
  pushU32BE(ihdr, height);
  ihdr.push(8 as u8); // bit depth
  ihdr.push(6 as u8); // RGBA
  ihdr.push(0 as u8); // compression
  ihdr.push(0 as u8); // filter
  ihdr.push(0 as u8); // interlace
  pngWriteChunk(out, 0x49, 0x48, 0x44, 0x52, ihdr);
  pngWriteChunk(out, 0x49, 0x44, 0x41, 0x54, compressed.out);
  const emptyPayload: u8[] = [];
  pngWriteChunk(out, 0x49, 0x45, 0x4e, 0x44, emptyPayload);

  return { ok: true, data: out, error: "" };
}

// ============================================================================
// Baseline JPEG decoder & encoder (ITU-T T.81 / JFIF)
// ============================================================================

// Maps zig-zag index 0..63 to natural 8x8 block index (row * 8 + col).
const JPEG_ZIGZAG: i64[] = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40,
  48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29,
  22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54,
  47, 55, 62, 63,
];

// Orthonormal 8x8 DCT-II basis matrix C[u * 8 + x] = alpha(u) * cos((2x+1)*u*pi/16).
// FDCT: (C * block) * C^T. IDCT: (C^T * coeff) * C.
const JPEG_DCT_C: f64[] = [
  0.35355339059327373, 0.35355339059327373, 0.35355339059327373,
  0.35355339059327373, 0.35355339059327373, 0.35355339059327373,
  0.35355339059327373, 0.35355339059327373, 0.4903926402016152,
  0.4157348061512726, 0.27778511650980114, 0.09754516100806417,
  -0.09754516100806417, -0.27778511650980114, -0.4157348061512726,
  -0.4903926402016152, 0.46193976625564337, 0.19134171618254492,
  -0.19134171618254492, -0.46193976625564337, -0.46193976625564337,
  -0.19134171618254492, 0.19134171618254492, 0.46193976625564337,
  0.4157348061512726, -0.09754516100806417, -0.4903926402016152,
  -0.27778511650980114, 0.27778511650980114, 0.4903926402016152,
  0.09754516100806417, -0.4157348061512726, 0.3535533905932738,
  -0.3535533905932738, -0.3535533905932738, 0.3535533905932738,
  0.3535533905932738, -0.3535533905932738, -0.3535533905932738,
  0.3535533905932738, 0.27778511650980114, -0.4903926402016152,
  0.09754516100806417, 0.4157348061512726, -0.4157348061512726,
  -0.09754516100806417, 0.4903926402016152, -0.27778511650980114,
  0.19134171618254492, -0.46193976625564337, 0.46193976625564337,
  -0.19134171618254492, -0.19134171618254492, 0.46193976625564337,
  -0.46193976625564337, 0.19134171618254492, 0.09754516100806417,
  -0.27778511650980114, 0.4157348061512726, -0.4903926402016152,
  0.4903926402016152, -0.4157348061512726, 0.27778511650980114,
  -0.09754516100806417,
];

// Standard ITU-T T.81 Annex K luminance quantization table (natural order).
const JPEG_STD_LUM_QUANT: i64[] = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16,
  24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109,
  103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101,
  72, 92, 95, 98, 112, 100, 103, 99,
];

// Standard ITU-T T.81 Annex K chrominance quantization table (natural order).
const JPEG_STD_CHR_QUANT: i64[] = [
  17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56,
  99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99,
];

// Standard ITU-T T.81 Annex K Huffman tables.
const JPEG_DC_LUM_BITS: i64[] = [
  0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0,
];
const JPEG_DC_LUM_VALS: i64[] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

const JPEG_DC_CHR_BITS: i64[] = [
  0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0,
];
const JPEG_DC_CHR_VALS: i64[] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

const JPEG_AC_LUM_BITS: i64[] = [
  0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125,
];
const JPEG_AC_LUM_VALS: i64[] = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13,
  0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42,
  0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a,
  0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35,
  0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a,
  0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67,
  0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84,
  0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98,
  0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3,
  0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7,
  0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1,
  0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4,
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];

const JPEG_AC_CHR_BITS: i64[] = [
  0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119,
];
const JPEG_AC_CHR_VALS: i64[] = [
  0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51,
  0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1,
  0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24,
  0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a,
  0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
  0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66,
  0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82,
  0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96,
  0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa,
  0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
  0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9,
  0xda, 0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4,
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];

type JpegHuffDec = {
  defined: boolean;
  minCode: i64[];
  maxCode: i64[];
  valPtr: i64[];
  vals: i64[];
};

type JpegHuffEnc = {
  codes: i64[];
  sizes: i64[];
};

type JpegComp = {
  id: i64;
  hSamp: i64;
  vSamp: i64;
  qtId: i64;
  dcId: i64;
  acId: i64;
};

type JpegBitReader = {
  pos: i64;
  len: i64;
  bitBuf: i64;
  bitCount: i64;
  eof: boolean;
  marker: i64;
};

type JpegBitWriter = {
  out: u8[];
  bitBuf: i64;
  bitCount: i64;
};

function emptyHuffDec(): JpegHuffDec {
  return {
    defined: false,
    minCode: new Array(17).fill(0),
    maxCode: new Array(17).fill(-1),
    valPtr: new Array(17).fill(0),
    vals: [],
  };
}

function buildHuffDec(bits: Ref<i64[]>, vals: Ref<i64[]>): JpegHuffDec {
  let minCode: i64[] = new Array(17).fill(0);
  let maxCode: i64[] = new Array(17).fill(-1);
  let valPtr: i64[] = new Array(17).fill(0);
  let valsCopy: i64[] = [];
  for (let i: usize = 0; i < vals.length; i++) valsCopy.push(vals[i]!);

  let code: i64 = 0;
  let k: i64 = 0;
  for (let len: i64 = 1; len <= 16; len++) {
    const count = bits[(len - 1) as usize]!;
    if (count > 0) {
      valPtr[len as usize] = k;
      minCode[len as usize] = code;
      code += count;
      maxCode[len as usize] = code - 1;
      k += count;
    } else {
      maxCode[len as usize] = -1;
    }
    code = code << 1;
  }
  return { defined: true, minCode, maxCode, valPtr, vals: valsCopy };
}

function buildHuffEnc(bits: Ref<i64[]>, vals: Ref<i64[]>): JpegHuffEnc {
  let codes: i64[] = new Array(256).fill(0);
  let sizes: i64[] = new Array(256).fill(0);
  let code: i64 = 0;
  let k: i64 = 0;
  for (let len: i64 = 1; len <= 16; len++) {
    const count = bits[(len - 1) as usize]!;
    for (let i: i64 = 0; i < count; i++) {
      const sym = vals[k as usize]!;
      codes[sym as usize] = code;
      sizes[sym as usize] = len;
      code += 1;
      k += 1;
    }
    code = code << 1;
  }
  return { codes, sizes };
}

function jpegReadBit(br: Mut<JpegBitReader>, data: Ref<u8[]>): i64 {
  if (br.bitCount === 0) {
    if (br.pos >= br.len) {
      br.eof = true;
      return -1;
    }
    const b = data[br.pos as usize] as i64;
    br.pos += 1;
    if (b === 0xff) {
      if (br.pos >= br.len) {
        br.eof = true;
        return -1;
      }
      let next = data[br.pos as usize] as i64;
      while (next === 0xff && br.pos + 1 < br.len) {
        br.pos += 1;
        next = data[br.pos as usize] as i64;
      }
      if (next === 0x00) {
        br.pos += 1;
        br.bitBuf = 0xff;
        br.bitCount = 8;
      } else {
        // Reached a marker in the entropy stream.
        br.marker = next;
        br.pos += 1;
        br.eof = true;
        return -1;
      }
    } else {
      br.bitBuf = b;
      br.bitCount = 8;
    }
  }
  br.bitCount -= 1;
  return (br.bitBuf >> br.bitCount) & 1;
}

function jpegReadBits(
  br: Mut<JpegBitReader>,
  data: Ref<u8[]>,
  count: i64,
): i64 {
  let v: i64 = 0;
  for (let i: i64 = 0; i < count; i++) {
    const bit = jpegReadBit(br, data);
    if (bit < 0) return -1;
    v = (v << 1) | bit;
  }
  return v;
}

function jpegExtend(v: i64, s: i64): i64 {
  if (s === 0) return 0;
  const threshold = 1 << (s - 1);
  if (v < threshold) return v - ((1 << s) - 1);
  return v;
}

function jpegDecodeHuff(
  br: Mut<JpegBitReader>,
  data: Ref<u8[]>,
  huff: Ref<JpegHuffDec>,
): i64 {
  let code: i64 = 0;
  for (let len: i64 = 1; len <= 16; len++) {
    const bit = jpegReadBit(br, data);
    if (bit < 0) return -1;
    code = (code << 1) | bit;
    const maxC = huff.maxCode[len as usize]!;
    if (maxC >= 0 && code <= maxC) {
      const idx =
        huff.valPtr[len as usize]! + (code - huff.minCode[len as usize]!);
      if (idx < 0 || idx >= (huff.vals.length as i64)) return -1;
      return huff.vals[idx as usize]!;
    }
  }
  return -1;
}

function jpegIdct8x8(
  coeff: Ref<f64[]>,
  tmp: Mut<f64[]>,
  out: Mut<f64[]>,
): void {
  // tmp = C^T * coeff
  for (let y: i64 = 0; y < 8; y++) {
    for (let v: i64 = 0; v < 8; v++) {
      let sum: f64 = 0.0;
      for (let u: i64 = 0; u < 8; u++) {
        sum += JPEG_DCT_C[(u * 8 + y) as usize]! * coeff[(u * 8 + v) as usize]!;
      }
      tmp[(y * 8 + v) as usize] = sum;
    }
  }
  // out = tmp * C
  for (let y: i64 = 0; y < 8; y++) {
    for (let x: i64 = 0; x < 8; x++) {
      let sum: f64 = 0.0;
      for (let v: i64 = 0; v < 8; v++) {
        sum += tmp[(y * 8 + v) as usize]! * JPEG_DCT_C[(v * 8 + x) as usize]!;
      }
      out[(y * 8 + x) as usize] = sum + 128.0;
    }
  }
}

function jpegFdct8x8(
  block: Ref<f64[]>,
  tmp: Mut<f64[]>,
  out: Mut<f64[]>,
): void {
  // tmp = C * block
  for (let u: i64 = 0; u < 8; u++) {
    for (let x: i64 = 0; x < 8; x++) {
      let sum: f64 = 0.0;
      for (let y: i64 = 0; y < 8; y++) {
        sum += JPEG_DCT_C[(u * 8 + y) as usize]! * block[(y * 8 + x) as usize]!;
      }
      tmp[(u * 8 + x) as usize] = sum;
    }
  }
  // out = tmp * C^T
  for (let u: i64 = 0; u < 8; u++) {
    for (let v: i64 = 0; v < 8; v++) {
      let sum: f64 = 0.0;
      for (let x: i64 = 0; x < 8; x++) {
        sum += tmp[(u * 8 + x) as usize]! * JPEG_DCT_C[(v * 8 + x) as usize]!;
      }
      out[(u * 8 + v) as usize] = sum;
    }
  }
}

export function decodeJpeg(
  data: Ref<u8[]>,
  maxPixels: i64 = IMAGE_DEFAULT_MAX_PIXELS,
): ImageDecodeResult {
  const n = data.length as i64;
  if (n < 4 || data[0] !== (0xff as u8) || data[1] !== (0xd8 as u8)) {
    return decodeFail("invalid JPEG SOI marker");
  }

  // 4 quantization tables (64 entries each in zig-zag order), 4 DC + 4 AC Huffman tables.
  let qtables: i64[][] = [
    new Array(64).fill(0),
    new Array(64).fill(0),
    new Array(64).fill(0),
    new Array(64).fill(0),
  ];
  let qtDefined: boolean[] = [false, false, false, false];
  let dcHuff: JpegHuffDec[] = [
    emptyHuffDec(),
    emptyHuffDec(),
    emptyHuffDec(),
    emptyHuffDec(),
  ];
  let acHuff: JpegHuffDec[] = [
    emptyHuffDec(),
    emptyHuffDec(),
    emptyHuffDec(),
    emptyHuffDec(),
  ];

  let hasSof = false;
  let width: i64 = 0;
  let height: i64 = 0;
  let numComp: i64 = 0;
  let comps: JpegComp[] = [];
  let maxH: i64 = 1;
  let maxV: i64 = 1;
  let restartInterval: i64 = 0;

  let pos: i64 = 2;
  while (pos < n) {
    // Advance to next marker.
    if (data[pos as usize] !== (0xff as u8)) {
      return decodeFail("expected JPEG marker");
    }
    while (pos < n && data[pos as usize] === (0xff as u8)) pos += 1;
    if (pos >= n) return decodeFail("truncated JPEG marker");
    const marker = data[pos as usize] as i64;
    pos += 1;

    if (marker === 0xd9) {
      return decodeFail("JPEG ended before scan data");
    }
    if (marker === 0x00 || (marker >= 0xd0 && marker <= 0xd8)) {
      continue;
    }

    if (pos + 2 > n) return decodeFail("truncated JPEG segment length");
    const segLen = readU16BE(data, pos);
    if (segLen < 2 || pos + segLen > n) {
      return decodeFail("invalid JPEG segment length");
    }
    const segStart = pos + 2;
    const segEnd = pos + segLen;

    if (marker === 0xdb) {
      // DQT: Quantization table(s)
      let p = segStart;
      while (p < segEnd) {
        const info = data[p as usize] as i64;
        p += 1;
        const pq = (info >> 4) & 0x0f;
        const tq = info & 0x0f;
        if (tq < 0 || tq > 3 || (pq !== 0 && pq !== 1)) {
          return decodeFail("invalid JPEG DQT table header");
        }
        const entryBytes = pq === 0 ? 64 : 128;
        if (p + entryBytes > segEnd) {
          return decodeFail("truncated JPEG DQT table");
        }
        for (let i: i64 = 0; i < 64; i++) {
          const val =
            pq === 0
              ? (data[(p + i) as usize] as i64)
              : readU16BE(data, p + i * 2);
          if (val <= 0)
            return decodeFail("invalid zero JPEG quantization value");
          qtables[tq as usize]![i as usize] = val;
        }
        qtDefined[tq as usize] = true;
        p += entryBytes;
      }
    } else if (marker === 0xc4) {
      // DHT: Huffman table(s)
      let p = segStart;
      while (p < segEnd) {
        const info = data[p as usize] as i64;
        p += 1;
        const tc = (info >> 4) & 0x0f;
        const th = info & 0x0f;
        if ((tc !== 0 && tc !== 1) || th < 0 || th > 3) {
          return decodeFail("invalid JPEG DHT table header");
        }
        if (p + 16 > segEnd) return decodeFail("truncated JPEG DHT counts");
        let bits: i64[] = [];
        let total: i64 = 0;
        for (let i: i64 = 0; i < 16; i++) {
          const c = data[(p + i) as usize] as i64;
          bits.push(c);
          total += c;
        }
        p += 16;
        if (total > 256 || p + total > segEnd) {
          return decodeFail("invalid JPEG DHT symbol table");
        }
        let vals: i64[] = [];
        for (let i: i64 = 0; i < total; i++) {
          vals.push(data[(p + i) as usize] as i64);
        }
        p += total;
        const tbl = buildHuffDec(bits, vals);
        if (tc === 0) dcHuff[th as usize] = tbl;
        else acHuff[th as usize] = tbl;
      }
    } else if (marker === 0xdd) {
      // DRI: Restart interval
      if (segLen !== 4) return decodeFail("invalid JPEG DRI length");
      restartInterval = readU16BE(data, segStart);
    } else if (marker === 0xc0) {
      // SOF0: Baseline DCT
      if (hasSof) return decodeFail("duplicate JPEG SOF marker");
      if (segLen < 8) return decodeFail("truncated JPEG SOF0");
      const precision = data[segStart as usize] as i64;
      if (precision !== 8) {
        return decodeFail(`unsupported JPEG sample precision ${precision}`);
      }
      height = readU16BE(data, segStart + 1);
      width = readU16BE(data, segStart + 3);
      numComp = data[(segStart + 5) as usize] as i64;
      const dimErr = checkDimensions(
        width,
        height,
        IMAGE_MAX_JPEG_DIM,
        maxPixels,
      );
      if (dimErr !== "") return decodeFail(dimErr);
      if (numComp !== 1 && numComp !== 3) {
        return decodeFail(`unsupported JPEG component count ${numComp}`);
      }
      if (segLen !== 8 + numComp * 3) {
        return decodeFail("invalid JPEG SOF0 component table length");
      }
      comps = [];
      maxH = 1;
      maxV = 1;
      for (let c: i64 = 0; c < numComp; c++) {
        const off = segStart + 6 + c * 3;
        const id = data[off as usize] as i64;
        const samp = data[(off + 1) as usize] as i64;
        const hSamp = (samp >> 4) & 0x0f;
        const vSamp = samp & 0x0f;
        const qtId = data[(off + 2) as usize] as i64;
        if (
          hSamp < 1 ||
          hSamp > 4 ||
          vSamp < 1 ||
          vSamp > 4 ||
          qtId < 0 ||
          qtId > 3
        ) {
          return decodeFail("invalid JPEG component sampling or quant table");
        }
        if (hSamp > maxH) maxH = hSamp;
        if (vSamp > maxV) maxV = vSamp;
        comps.push({ id, hSamp, vSamp, qtId, dcId: 0, acId: 0 });
      }
      hasSof = true;
    } else if (
      marker === 0xc1 ||
      marker === 0xc2 ||
      marker === 0xc3 ||
      marker === 0xc5 ||
      marker === 0xc6 ||
      marker === 0xc7 ||
      marker === 0xc9 ||
      marker === 0xca ||
      marker === 0xcb ||
      marker === 0xcd ||
      marker === 0xce ||
      marker === 0xcf
    ) {
      return decodeFail("only baseline DCT (SOF0) JPEG is supported");
    } else if (marker === 0xda) {
      // SOS: Start of Scan
      if (!hasSof) return decodeFail("JPEG SOS before SOF0");
      if (segLen < 6) return decodeFail("truncated JPEG SOS");
      const ns = data[segStart as usize] as i64;
      if (ns !== numComp || segLen !== 6 + ns * 2) {
        return decodeFail("invalid JPEG SOS component count");
      }
      let scanOrder: i64[] = [];
      for (let i: i64 = 0; i < ns; i++) {
        const cid = data[(segStart + 1 + i * 2) as usize] as i64;
        const tdta = data[(segStart + 2 + i * 2) as usize] as i64;
        const dcId = (tdta >> 4) & 0x0f;
        const acId = tdta & 0x0f;
        if (dcId < 0 || dcId > 3 || acId < 0 || acId > 3) {
          return decodeFail("invalid JPEG Huffman table selector");
        }
        let found: i64 = -1;
        for (let c: i64 = 0; c < numComp; c++) {
          if (comps[c as usize]!.id === cid) {
            found = c;
            break;
          }
        }
        if (found < 0) return decodeFail("unknown component ID in JPEG SOS");
        comps[found as usize]!.dcId = dcId;
        comps[found as usize]!.acId = acId;
        scanOrder.push(found);
      }
      const ss = data[(segStart + 1 + ns * 2) as usize] as i64;
      const se = data[(segStart + 2 + ns * 2) as usize] as i64;
      const ahal = data[(segStart + 3 + ns * 2) as usize] as i64;
      if (ss !== 0 || se !== 63 || ahal !== 0) {
        return decodeFail("unsupported JPEG spectral selection parameters");
      }

      // Verify all referenced quantization and Huffman tables are defined.
      for (let c: i64 = 0; c < numComp; c++) {
        const comp = comps[c as usize]!.clone();
        if (!qtDefined[comp.qtId as usize]!) {
          return decodeFail("JPEG references undefined quantization table");
        }
        if (!dcHuff[comp.dcId as usize]!.defined) {
          return decodeFail("JPEG references undefined DC Huffman table");
        }
        if (!acHuff[comp.acId as usize]!.defined) {
          return decodeFail("JPEG references undefined AC Huffman table");
        }
      }

      const mcuW = maxH * 8;
      const mcuH = maxV * 8;
      const mcusX = (width + mcuW - 1) / mcuW;
      const mcusY = (height + mcuH - 1) / mcuH;

      let outPixels: u8[] = new Array(width * height * 4).fill(0 as u8);
      let dcPred: i64[] = new Array(numComp).fill(0);
      let coeff: f64[] = new Array(64).fill(0.0);
      let idctTmp: f64[] = new Array(64).fill(0.0);
      let idctOut: f64[] = new Array(64).fill(0.0);

      // Per-component MCU plane buffers (at most 4*8 * 4*8 = 1024 samples each).
      let mcuPlanes: f64[][] = [];
      for (let c: i64 = 0; c < numComp; c++) {
        const comp = comps[c as usize]!.clone();
        mcuPlanes.push(new Array(comp.hSamp * 8 * comp.vSamp * 8).fill(128.0));
      }

      let br: JpegBitReader = {
        pos: segEnd,
        len: n,
        bitBuf: 0,
        bitCount: 0,
        eof: false,
        marker: 0,
      };

      let mcuCount: i64 = 0;
      for (let my: i64 = 0; my < mcusY; my++) {
        for (let mx: i64 = 0; mx < mcusX; mx++) {
          if (
            restartInterval > 0 &&
            mcuCount > 0 &&
            mcuCount % restartInterval === 0
          ) {
            for (let c: i64 = 0; c < numComp; c++) dcPred[c as usize] = 0;
            br.bitBuf = 0;
            br.bitCount = 0;
            if (br.marker >= 0xd0 && br.marker <= 0xd7) {
              br.marker = 0;
              br.eof = false;
            } else if (
              br.pos < br.len &&
              data[br.pos as usize] === (0xff as u8)
            ) {
              let scan = br.pos;
              while (scan < br.len && data[scan as usize] === (0xff as u8)) {
                scan += 1;
              }
              if (scan < br.len) {
                const rst = data[scan as usize] as i64;
                if (rst >= 0xd0 && rst <= 0xd7) {
                  br.pos = scan + 1;
                }
              }
            }
          }

          for (let si: i64 = 0; si < ns; si++) {
            const cIdx = scanOrder[si as usize]!;
            const comp = comps[cIdx as usize]!.clone();
            const planeW = comp.hSamp * 8;
            for (let bv: i64 = 0; bv < comp.vSamp; bv++) {
              for (let bh: i64 = 0; bh < comp.hSamp; bh++) {
                for (let k: i64 = 0; k < 64; k++) coeff[k as usize] = 0.0;

                const dcSym = jpegDecodeHuff(
                  br,
                  data,
                  dcHuff[comp.dcId as usize]!,
                );
                if (dcSym < 0 || dcSym > 11) {
                  return decodeFail("invalid JPEG DC Huffman code");
                }
                const dcBits = dcSym > 0 ? jpegReadBits(br, data, dcSym) : 0;
                if (dcBits < 0)
                  return decodeFail("truncated JPEG DC coefficient");
                const dcDiff = jpegExtend(dcBits, dcSym);
                const dcVal = dcPred[cIdx as usize]! + dcDiff;
                dcPred[cIdx as usize] = dcVal;
                coeff[0] = (dcVal * qtables[comp.qtId as usize]![0]!) as f64;

                let k: i64 = 1;
                while (k < 64) {
                  const rs = jpegDecodeHuff(
                    br,
                    data,
                    acHuff[comp.acId as usize]!,
                  );
                  if (rs < 0) return decodeFail("invalid JPEG AC Huffman code");
                  const run = (rs >> 4) & 0x0f;
                  const size = rs & 0x0f;
                  if (size === 0) {
                    if (run === 15) {
                      k += 16;
                    } else {
                      break;
                    }
                  } else {
                    k += run;
                    if (k >= 64) {
                      return decodeFail("JPEG AC run exceeds 8x8 block");
                    }
                    const acBits = jpegReadBits(br, data, size);
                    if (acBits < 0) {
                      return decodeFail("truncated JPEG AC coefficient");
                    }
                    const acVal = jpegExtend(acBits, size);
                    const nat = JPEG_ZIGZAG[k as usize]!;
                    coeff[nat as usize] = (acVal *
                      qtables[comp.qtId as usize]![k as usize]!) as f64;
                    k += 1;
                  }
                }

                jpegIdct8x8(coeff, idctTmp, idctOut);
                for (let by: i64 = 0; by < 8; by++) {
                  const py = bv * 8 + by;
                  for (let bx: i64 = 0; bx < 8; bx++) {
                    const px = bh * 8 + bx;
                    mcuPlanes[cIdx as usize]![(py * planeW + px) as usize] =
                      idctOut[(by * 8 + bx) as usize]!;
                  }
                }
              }
            }
          }

          // Convert MCU to RGBA8888.
          const baseY = my * mcuH;
          const baseX = mx * mcuW;
          if (numComp === 1) {
            const p0 = comps[0]!.clone();
            const pw0 = p0.hSamp * 8;
            for (let dy: i64 = 0; dy < mcuH; dy++) {
              const py = baseY + dy;
              if (py >= height) break;
              const sy = (dy * p0.vSamp) / maxV;
              for (let dx: i64 = 0; dx < mcuW; dx++) {
                const px = baseX + dx;
                if (px >= width) break;
                const sx = (dx * p0.hSamp) / maxH;
                const yVal = clampByteF64(
                  mcuPlanes[0]![(sy * pw0 + sx) as usize]!,
                );
                const d = (py * width + px) * 4;
                outPixels[d as usize] = yVal;
                outPixels[(d + 1) as usize] = yVal;
                outPixels[(d + 2) as usize] = yVal;
                outPixels[(d + 3) as usize] = 255 as u8;
              }
            }
          } else {
            const c0 = comps[0]!.clone();
            const c1 = comps[1]!.clone();
            const c2 = comps[2]!.clone();
            const pw0 = c0.hSamp * 8;
            const pw1 = c1.hSamp * 8;
            const pw2 = c2.hSamp * 8;
            for (let dy: i64 = 0; dy < mcuH; dy++) {
              const py = baseY + dy;
              if (py >= height) break;
              const sy0 = (dy * c0.vSamp) / maxV;
              const sy1 = (dy * c1.vSamp) / maxV;
              const sy2 = (dy * c2.vSamp) / maxV;
              for (let dx: i64 = 0; dx < mcuW; dx++) {
                const px = baseX + dx;
                if (px >= width) break;
                const sx0 = (dx * c0.hSamp) / maxH;
                const sx1 = (dx * c1.hSamp) / maxH;
                const sx2 = (dx * c2.hSamp) / maxH;
                const yv = mcuPlanes[0]![(sy0 * pw0 + sx0) as usize]!;
                const cb = mcuPlanes[1]![(sy1 * pw1 + sx1) as usize]! - 128.0;
                const cr = mcuPlanes[2]![(sy2 * pw2 + sx2) as usize]! - 128.0;
                const r = yv + 1.402 * cr;
                const g = yv - 0.344136 * cb - 0.714136 * cr;
                const b = yv + 1.772 * cb;
                const d = (py * width + px) * 4;
                outPixels[d as usize] = clampByteF64(r);
                outPixels[(d + 1) as usize] = clampByteF64(g);
                outPixels[(d + 2) as usize] = clampByteF64(b);
                outPixels[(d + 3) as usize] = 255 as u8;
              }
            }
          }

          mcuCount += 1;
        }
      }

      return { ok: true, width, height, pixels: outPixels, error: "" };
    }

    pos = segEnd;
  }

  return decodeFail("JPEG image missing scan data");
}

function jpegWriteBits(bw: Mut<JpegBitWriter>, code: i64, size: i64): void {
  for (let i = size - 1; i >= 0; i--) {
    bw.bitBuf = (bw.bitBuf << 1) | ((code >> i) & 1);
    bw.bitCount += 1;
    if (bw.bitCount === 8) {
      const byte = (bw.bitBuf & 0xff) as u8;
      bw.out.push(byte);
      if (byte === (0xff as u8)) bw.out.push(0x00 as u8);
      bw.bitBuf = 0;
      bw.bitCount = 0;
    }
  }
}

function jpegFlushBits(bw: Mut<JpegBitWriter>): void {
  if (bw.bitCount > 0) {
    const pad = 8 - bw.bitCount;
    const ones = (1 << pad) - 1;
    jpegWriteBits(bw, ones, pad);
  }
}

function jpegBitLength(v: i64): i64 {
  let a = v < 0 ? -v : v;
  let bits: i64 = 0;
  while (a > 0) {
    bits += 1;
    a = a >> 1;
  }
  return bits;
}

function jpegWriteDht(
  out: Mut<u8[]>,
  tableClassAndId: u8,
  bits: Ref<i64[]>,
  vals: Ref<i64[]>,
): void {
  out.push(0xff as u8);
  out.push(0xc4 as u8);
  pushU16BE(out, 2 + 1 + 16 + (vals.length as i64));
  out.push(tableClassAndId);
  for (let i: i64 = 0; i < 16; i++) out.push(bits[i as usize]! as u8);
  for (let i: usize = 0; i < vals.length; i++) out.push(vals[i]! as u8);
}

function jpegEncodeBlock(
  bw: Mut<JpegBitWriter>,
  block: Ref<f64[]>,
  tmp: Mut<f64[]>,
  dct: Mut<f64[]>,
  qtableNatural: Ref<i64[]>,
  dcEnc: Ref<JpegHuffEnc>,
  acEnc: Ref<JpegHuffEnc>,
  prevDc: i64,
): i64 {
  jpegFdct8x8(block, tmp, dct);

  let zz: i64[] = new Array(64).fill(0);
  for (let k: i64 = 0; k < 64; k++) {
    const nat = JPEG_ZIGZAG[k as usize]!;
    zz[k as usize] = roundF64ToI64(
      dct[nat as usize]! / (qtableNatural[nat as usize]! as f64),
    );
  }

  // DC coefficient
  const dc = zz[0]!;
  const diff = dc - prevDc;
  const dcSize = jpegBitLength(diff);
  jpegWriteBits(
    bw,
    dcEnc.codes[dcSize as usize]!,
    dcEnc.sizes[dcSize as usize]!,
  );
  if (dcSize > 0) {
    const dcCode = diff < 0 ? diff + ((1 << dcSize) - 1) : diff;
    jpegWriteBits(bw, dcCode, dcSize);
  }

  // AC coefficients
  let lastNonZero: i64 = 63;
  while (lastNonZero > 0 && zz[lastNonZero as usize]! === 0) {
    lastNonZero -= 1;
  }
  if (lastNonZero === 0) {
    jpegWriteBits(bw, acEnc.codes[0]!, acEnc.sizes[0]!);
    return dc;
  }

  let zeroRun: i64 = 0;
  for (let k: i64 = 1; k <= lastNonZero; k++) {
    const val = zz[k as usize]!;
    if (val === 0) {
      zeroRun += 1;
      if (zeroRun === 16) {
        jpegWriteBits(bw, acEnc.codes[0xf0]!, acEnc.sizes[0xf0]!);
        zeroRun = 0;
      }
    } else {
      const acSize = jpegBitLength(val);
      const sym = (zeroRun << 4) | acSize;
      jpegWriteBits(bw, acEnc.codes[sym as usize]!, acEnc.sizes[sym as usize]!);
      const acCode = val < 0 ? val + ((1 << acSize) - 1) : val;
      jpegWriteBits(bw, acCode, acSize);
      zeroRun = 0;
    }
  }
  if (lastNonZero < 63) {
    jpegWriteBits(bw, acEnc.codes[0]!, acEnc.sizes[0]!);
  }
  return dc;
}

export function encodeJpeg(
  pixels: Ref<u8[]>,
  width: i64,
  height: i64,
  quality: i64 = 80,
): ImageEncodeResult {
  const dimErr = checkDimensions(
    width,
    height,
    IMAGE_MAX_JPEG_DIM,
    IMAGE_HARD_MAX_PIXELS,
  );
  if (dimErr !== "") return encodeFail(dimErr);
  if ((pixels.length as i64) !== width * height * 4) {
    return encodeFail("RGBA pixel buffer size does not match dimensions");
  }

  const q = clampI64(quality, 1, 100);
  const scale = q < 50 ? 5000 / q : 200 - q * 2;
  let lumQ: i64[] = new Array(64).fill(1);
  let chrQ: i64[] = new Array(64).fill(1);
  for (let i: i64 = 0; i < 64; i++) {
    lumQ[i as usize] = clampI64(
      (JPEG_STD_LUM_QUANT[i as usize]! * scale + 50) / 100,
      1,
      255,
    );
    chrQ[i as usize] = clampI64(
      (JPEG_STD_CHR_QUANT[i as usize]! * scale + 50) / 100,
      1,
      255,
    );
  }

  const dcLumEnc = buildHuffEnc(JPEG_DC_LUM_BITS, JPEG_DC_LUM_VALS);
  const dcChrEnc = buildHuffEnc(JPEG_DC_CHR_BITS, JPEG_DC_CHR_VALS);
  const acLumEnc = buildHuffEnc(JPEG_AC_LUM_BITS, JPEG_AC_LUM_VALS);
  const acChrEnc = buildHuffEnc(JPEG_AC_CHR_BITS, JPEG_AC_CHR_VALS);

  let bw: JpegBitWriter = { out: [], bitBuf: 0, bitCount: 0 };

  // SOI
  bw.out.push(0xff as u8);
  bw.out.push(0xd8 as u8);

  // APP0 (JFIF 1.01)
  bw.out.push(0xff as u8);
  bw.out.push(0xe0 as u8);
  pushU16BE(bw.out, 16);
  bw.out.push(0x4a as u8); // J
  bw.out.push(0x46 as u8); // F
  bw.out.push(0x49 as u8); // I
  bw.out.push(0x46 as u8); // F
  bw.out.push(0x00 as u8);
  bw.out.push(0x01 as u8); // major version 1
  bw.out.push(0x01 as u8); // minor version 1
  bw.out.push(0x00 as u8); // units: aspect ratio
  pushU16BE(bw.out, 1); // Xdensity
  pushU16BE(bw.out, 1); // Ydensity
  bw.out.push(0x00 as u8); // Xthumbnail
  bw.out.push(0x00 as u8); // Ythumbnail

  // DQT (table 0 = luminance, table 1 = chrominance, in zig-zag order)
  bw.out.push(0xff as u8);
  bw.out.push(0xdb as u8);
  pushU16BE(bw.out, 2 + 65 + 65);
  bw.out.push(0x00 as u8);
  for (let k: i64 = 0; k < 64; k++) {
    bw.out.push(lumQ[JPEG_ZIGZAG[k as usize]! as usize]! as u8);
  }
  bw.out.push(0x01 as u8);
  for (let k: i64 = 0; k < 64; k++) {
    bw.out.push(chrQ[JPEG_ZIGZAG[k as usize]! as usize]! as u8);
  }

  // SOF0 (8-bit baseline DCT, 3 components, 4:4:4 sampling)
  bw.out.push(0xff as u8);
  bw.out.push(0xc0 as u8);
  pushU16BE(bw.out, 17);
  bw.out.push(8 as u8);
  pushU16BE(bw.out, height);
  pushU16BE(bw.out, width);
  bw.out.push(3 as u8);
  // Y: id=1, samp=1x1 (0x11), qt=0
  bw.out.push(1 as u8);
  bw.out.push(0x11 as u8);
  bw.out.push(0 as u8);
  // Cb: id=2, samp=1x1 (0x11), qt=1
  bw.out.push(2 as u8);
  bw.out.push(0x11 as u8);
  bw.out.push(1 as u8);
  // Cr: id=3, samp=1x1 (0x11), qt=1
  bw.out.push(3 as u8);
  bw.out.push(0x11 as u8);
  bw.out.push(1 as u8);

  // DHT (4 standard tables)
  jpegWriteDht(bw.out, 0x00 as u8, JPEG_DC_LUM_BITS, JPEG_DC_LUM_VALS);
  jpegWriteDht(bw.out, 0x10 as u8, JPEG_AC_LUM_BITS, JPEG_AC_LUM_VALS);
  jpegWriteDht(bw.out, 0x01 as u8, JPEG_DC_CHR_BITS, JPEG_DC_CHR_VALS);
  jpegWriteDht(bw.out, 0x11 as u8, JPEG_AC_CHR_BITS, JPEG_AC_CHR_VALS);

  // SOS
  bw.out.push(0xff as u8);
  bw.out.push(0xda as u8);
  pushU16BE(bw.out, 12);
  bw.out.push(3 as u8);
  bw.out.push(1 as u8);
  bw.out.push(0x00 as u8); // Y: DC 0, AC 0
  bw.out.push(2 as u8);
  bw.out.push(0x11 as u8); // Cb: DC 1, AC 1
  bw.out.push(3 as u8);
  bw.out.push(0x11 as u8); // Cr: DC 1, AC 1
  bw.out.push(0 as u8); // Ss
  bw.out.push(63 as u8); // Se
  bw.out.push(0 as u8); // Ah/Al

  let yBlock: f64[] = new Array(64).fill(0.0);
  let cbBlock: f64[] = new Array(64).fill(0.0);
  let crBlock: f64[] = new Array(64).fill(0.0);
  let dctTmp: f64[] = new Array(64).fill(0.0);
  let dctOut: f64[] = new Array(64).fill(0.0);

  let prevDcY: i64 = 0;
  let prevDcCb: i64 = 0;
  let prevDcCr: i64 = 0;

  for (let by: i64 = 0; by < height; by += 8) {
    for (let bx: i64 = 0; bx < width; bx += 8) {
      for (let dy: i64 = 0; dy < 8; dy++) {
        const py = by + dy < height ? by + dy : height - 1;
        for (let dx: i64 = 0; dx < 8; dx++) {
          const px = bx + dx < width ? bx + dx : width - 1;
          const off = (py * width + px) * 4;
          const r = pixels[off as usize] as f64;
          const g = pixels[(off + 1) as usize] as f64;
          const b = pixels[(off + 2) as usize] as f64;
          const idx = (dy * 8 + dx) as usize;
          yBlock[idx] = 0.299 * r + 0.587 * g + 0.114 * b - 128.0;
          cbBlock[idx] = -0.168736 * r - 0.331264 * g + 0.5 * b;
          crBlock[idx] = 0.5 * r - 0.418688 * g - 0.081312 * b;
        }
      }
      prevDcY = jpegEncodeBlock(
        bw,
        yBlock,
        dctTmp,
        dctOut,
        lumQ,
        dcLumEnc,
        acLumEnc,
        prevDcY,
      );
      prevDcCb = jpegEncodeBlock(
        bw,
        cbBlock,
        dctTmp,
        dctOut,
        chrQ,
        dcChrEnc,
        acChrEnc,
        prevDcCb,
      );
      prevDcCr = jpegEncodeBlock(
        bw,
        crBlock,
        dctTmp,
        dctOut,
        chrQ,
        dcChrEnc,
        acChrEnc,
        prevDcCr,
      );
    }
  }

  jpegFlushBits(bw);

  // EOI
  bw.out.push(0xff as u8);
  bw.out.push(0xd9 as u8);

  return { ok: true, data: bw.out, error: "" };
}

// ============================================================================
// Pixel operations (matching src/runtime/pixels.c plus flip/rotate/composite)
// ============================================================================

type PixelsAxis = {
  first: i64[];
  count: i64[];
  weights: f64[];
  span: i64;
};

function pixelsBuildAxis(from: i64, to: i64): PixelsAxis {
  const scale = (from as f64) / (to as f64);
  const support = scale > 1.0 ? scale : 1.0;
  const span = (Math.ceil(support) as i64) * 2 + 1;
  let first: i64[] = new Array(to).fill(0);
  let count: i64[] = new Array(to).fill(0);
  let weights: f64[] = new Array(to * span).fill(0.0);

  for (let i: i64 = 0; i < to; i++) {
    const center = ((i as f64) + 0.5) * scale;
    let lo = Math.floor(center - support) as i64;
    let hi = Math.ceil(center + support) as i64;
    if (lo < 0) lo = 0;
    if (hi > from) hi = from;
    if (hi - lo > span) hi = lo + span;

    let total: f64 = 0.0;
    let n: i64 = 0;
    for (let j = lo; j < hi; j++) {
      let d = (j as f64) + 0.5 - center;
      if (d < 0.0) d = -d;
      let w = 1.0 - d / support;
      if (w < 0.0) w = 0.0;
      weights[(i * span + n) as usize] = w;
      total += w;
      n += 1;
    }

    if (total <= 0.0) {
      lo = (center as i64) < from ? (center as i64) : from - 1;
      if (lo < 0) lo = 0;
      n = 1;
      weights[(i * span) as usize] = 1.0;
      total = 1.0;
    }
    for (let k: i64 = 0; k < n; k++) {
      weights[(i * span + k) as usize] =
        weights[(i * span + k) as usize]! / total;
    }
    first[i as usize] = lo;
    count[i as usize] = n;
  }

  return { first, count, weights, span };
}

// Alpha-weighted separable triangle filter resize, matching src/runtime/pixels.c.
export function resizeRgba(
  src: Ref<u8[]>,
  width: i64,
  height: i64,
  toWidth: i64,
  toHeight: i64,
): u8[] {
  if (
    width <= 0 ||
    height <= 0 ||
    toWidth <= 0 ||
    toHeight <= 0 ||
    width > IMAGE_HARD_MAX_PIXELS / height ||
    toWidth > IMAGE_HARD_MAX_PIXELS / toHeight ||
    toWidth > IMAGE_HARD_MAX_PIXELS / height ||
    (src.length as i64) < width * height * 4
  ) {
    return [];
  }

  const xs = pixelsBuildAxis(width, toWidth);
  const ys = pixelsBuildAxis(height, toHeight);
  let rows: f64[] = new Array(toWidth * height * 4).fill(0.0);

  for (let y: i64 = 0; y < height; y++) {
    const lineOff = y * width * 4;
    for (let x: i64 = 0; x < toWidth; x++) {
      let a0: f64 = 0.0;
      let a1: f64 = 0.0;
      let a2: f64 = 0.0;
      let a3: f64 = 0.0;
      const firstX = xs.first[x as usize]!;
      const countX = xs.count[x as usize]!;
      const wBase = x * xs.span;
      for (let k: i64 = 0; k < countX; k++) {
        const p = lineOff + (firstX + k) * 4;
        const w = xs.weights[(wBase + k) as usize]!;
        const a = (src[(p + 3) as usize] as f64) * w;
        a0 += (src[p as usize] as f64) * a;
        a1 += (src[(p + 1) as usize] as f64) * a;
        a2 += (src[(p + 2) as usize] as f64) * a;
        a3 += a;
      }
      const dst = (y * toWidth + x) * 4;
      rows[dst as usize] = a0;
      rows[(dst + 1) as usize] = a1;
      rows[(dst + 2) as usize] = a2;
      rows[(dst + 3) as usize] = a3;
    }
  }

  let out: u8[] = new Array(toWidth * toHeight * 4).fill(0 as u8);
  for (let y: i64 = 0; y < toHeight; y++) {
    const firstY = ys.first[y as usize]!;
    const countY = ys.count[y as usize]!;
    const wBase = y * ys.span;
    for (let x: i64 = 0; x < toWidth; x++) {
      let a0: f64 = 0.0;
      let a1: f64 = 0.0;
      let a2: f64 = 0.0;
      let a3: f64 = 0.0;
      for (let k: i64 = 0; k < countY; k++) {
        const p = ((firstY + k) * toWidth + x) * 4;
        const w = ys.weights[(wBase + k) as usize]!;
        a0 += rows[p as usize]! * w;
        a1 += rows[(p + 1) as usize]! * w;
        a2 += rows[(p + 2) as usize]! * w;
        a3 += rows[(p + 3) as usize]! * w;
      }
      const o = (y * toWidth + x) * 4;
      if (a3 > 0.0) {
        out[o as usize] = clampByteF64(a0 / a3);
        out[(o + 1) as usize] = clampByteF64(a1 / a3);
        out[(o + 2) as usize] = clampByteF64(a2 / a3);
      } else {
        out[o as usize] = 0 as u8;
        out[(o + 1) as usize] = 0 as u8;
        out[(o + 2) as usize] = 0 as u8;
      }
      out[(o + 3) as usize] = clampByteF64(a3);
    }
  }
  return out;
}

export function resizeRgbaNearest(
  src: Ref<u8[]>,
  width: i64,
  height: i64,
  toWidth: i64,
  toHeight: i64,
): u8[] {
  if (
    width <= 0 ||
    height <= 0 ||
    toWidth <= 0 ||
    toHeight <= 0 ||
    width > IMAGE_HARD_MAX_PIXELS / height ||
    toWidth > IMAGE_HARD_MAX_PIXELS / toHeight ||
    toWidth > IMAGE_HARD_MAX_PIXELS / height ||
    (src.length as i64) < width * height * 4
  ) {
    return [];
  }
  let out: u8[] = new Array(toWidth * toHeight * 4).fill(0 as u8);
  for (let y: i64 = 0; y < toHeight; y++) {
    let sy = (y * height) / toHeight;
    if (sy >= height) sy = height - 1;
    for (let x: i64 = 0; x < toWidth; x++) {
      let sx = (x * width) / toWidth;
      if (sx >= width) sx = width - 1;
      const s = (sy * width + sx) * 4;
      const d = (y * toWidth + x) * 4;
      out[d as usize] = src[s as usize]!;
      out[(d + 1) as usize] = src[(s + 1) as usize]!;
      out[(d + 2) as usize] = src[(s + 2) as usize]!;
      out[(d + 3) as usize] = src[(s + 3) as usize]!;
    }
  }
  return out;
}

export function cropRgba(
  src: Ref<u8[]>,
  width: i64,
  height: i64,
  x: i64,
  y: i64,
  w: i64,
  h: i64,
): u8[] {
  if (
    width <= 0 ||
    height <= 0 ||
    x < 0 ||
    y < 0 ||
    w <= 0 ||
    h <= 0 ||
    x > width ||
    w > width - x ||
    y > height ||
    h > height - y ||
    width > IMAGE_HARD_MAX_PIXELS / height ||
    (src.length as i64) < width * height * 4
  ) {
    return [];
  }
  let out: u8[] = new Array(w * h * 4).fill(0 as u8);
  const rowBytes = w * 4;
  for (let row: i64 = 0; row < h; row++) {
    const srcOff = ((y + row) * width + x) * 4;
    const dstOff = row * rowBytes;
    for (let i: i64 = 0; i < rowBytes; i++) {
      out[(dstOff + i) as usize] = src[(srcOff + i) as usize]!;
    }
  }
  return out;
}

export function flipRgba(
  src: Ref<u8[]>,
  width: i64,
  height: i64,
  horizontal: boolean,
): u8[] {
  if (
    width <= 0 ||
    height <= 0 ||
    width > IMAGE_HARD_MAX_PIXELS / height ||
    (src.length as i64) < width * height * 4
  ) {
    return [];
  }
  let out: u8[] = new Array(width * height * 4).fill(0 as u8);
  for (let y: i64 = 0; y < height; y++) {
    const sy = horizontal ? y : height - 1 - y;
    for (let x: i64 = 0; x < width; x++) {
      const sx = horizontal ? width - 1 - x : x;
      const s = (sy * width + sx) * 4;
      const d = (y * width + x) * 4;
      out[d as usize] = src[s as usize]!;
      out[(d + 1) as usize] = src[(s + 1) as usize]!;
      out[(d + 2) as usize] = src[(s + 2) as usize]!;
      out[(d + 3) as usize] = src[(s + 3) as usize]!;
    }
  }
  return out;
}

export function rotateRgba90(
  src: Ref<u8[]>,
  width: i64,
  height: i64,
  times: i64,
): ImageRotateResult {
  if (
    width <= 0 ||
    height <= 0 ||
    width > IMAGE_HARD_MAX_PIXELS / height ||
    (src.length as i64) < width * height * 4
  ) {
    return { width: 0, height: 0, pixels: [] };
  }
  const turns = ((times % 4) + 4) % 4;
  const outW = turns === 1 || turns === 3 ? height : width;
  const outH = turns === 1 || turns === 3 ? width : height;
  let out: u8[] = new Array(outW * outH * 4).fill(0 as u8);

  for (let y: i64 = 0; y < height; y++) {
    for (let x: i64 = 0; x < width; x++) {
      let dx = x;
      let dy = y;
      if (turns === 1) {
        dx = height - 1 - y;
        dy = x;
      } else if (turns === 2) {
        dx = width - 1 - x;
        dy = height - 1 - y;
      } else if (turns === 3) {
        dx = y;
        dy = width - 1 - x;
      }
      const s = (y * width + x) * 4;
      const d = (dy * outW + dx) * 4;
      out[d as usize] = src[s as usize]!;
      out[(d + 1) as usize] = src[(s + 1) as usize]!;
      out[(d + 2) as usize] = src[(s + 2) as usize]!;
      out[(d + 3) as usize] = src[(s + 3) as usize]!;
    }
  }
  return { width: outW, height: outH, pixels: out };
}

export function compositeRgbaOver(
  dst: Ref<u8[]>,
  dstW: i64,
  dstH: i64,
  src: Ref<u8[]>,
  srcW: i64,
  srcH: i64,
  dx: i64,
  dy: i64,
  opacity: f64 = 1.0,
): u8[] {
  if (
    dstW <= 0 ||
    dstH <= 0 ||
    dstW > IMAGE_HARD_MAX_PIXELS / dstH ||
    (dst.length as i64) < dstW * dstH * 4
  ) {
    return [];
  }
  const total = dstW * dstH * 4;
  let out: u8[] = new Array(total).fill(0 as u8);
  for (let i: i64 = 0; i < total; i++) out[i as usize] = dst[i as usize]!;

  if (
    srcW <= 0 ||
    srcH <= 0 ||
    srcW > IMAGE_HARD_MAX_PIXELS / srcH ||
    (src.length as i64) < srcW * srcH * 4
  ) {
    return out;
  }

  let op = opacity;
  if (op < 0.0 || op !== op) op = 0.0;
  if (op > 1.0) op = 1.0;
  if (op === 0.0) return out;

  for (let sy: i64 = 0; sy < srcH; sy++) {
    const ty = dy + sy;
    if (ty < 0 || ty >= dstH) continue;
    for (let sx: i64 = 0; sx < srcW; sx++) {
      const tx = dx + sx;
      if (tx < 0 || tx >= dstW) continue;
      const s = (sy * srcW + sx) * 4;
      const d = (ty * dstW + tx) * 4;
      const sa = ((src[(s + 3) as usize] as f64) / 255.0) * op;
      if (sa <= 0.0) continue;
      const da = (out[(d + 3) as usize] as f64) / 255.0;
      const outA = sa + da * (1.0 - sa);
      if (outA <= 0.0) {
        out[d as usize] = 0 as u8;
        out[(d + 1) as usize] = 0 as u8;
        out[(d + 2) as usize] = 0 as u8;
        out[(d + 3) as usize] = 0 as u8;
      } else {
        const sr = src[s as usize] as f64;
        const sg = src[(s + 1) as usize] as f64;
        const sb = src[(s + 2) as usize] as f64;
        const dr = out[d as usize] as f64;
        const dg = out[(d + 1) as usize] as f64;
        const db = out[(d + 2) as usize] as f64;
        const invSa = 1.0 - sa;
        out[d as usize] = clampByteF64((sr * sa + dr * da * invSa) / outA);
        out[(d + 1) as usize] = clampByteF64(
          (sg * sa + dg * da * invSa) / outA,
        );
        out[(d + 2) as usize] = clampByteF64(
          (sb * sa + db * da * invSa) / outA,
        );
        out[(d + 3) as usize] = clampByteF64(outA * 255.0);
      }
    }
  }
  return out;
}
