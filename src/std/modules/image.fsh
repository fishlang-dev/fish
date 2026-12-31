declare function fsh_rt_image_decode(
  data: Ptr<u8>,
  length: i64,
  most: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_image_encode(
  format: i64,
  pixels: Ptr<u8>,
  width: i64,
  height: i64,
  quality: i64,
  lossless: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_image_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_image_resize(
  src: Ptr<u8>,
  width: i64,
  height: i64,
  out: MutPtr<u8>,
  toWidth: i64,
  toHeight: i64,
): void;
declare function fsh_rt_image_crop(
  src: Ptr<u8>,
  width: i64,
  x: i64,
  y: i64,
  w: i64,
  h: i64,
  out: MutPtr<u8>,
): void;

// What decoding or encoding throws: data that isn't an image, a malformed one, or one past the
// pixel limit.
export class ImageError extends Error {
  constructor(message: string) {
    super(message);
  }
}

export type ImageFormat = "jpeg" | "png" | "webp";

export type FlipDirection = "horizontal" | "vertical";

// opacity scales the overlaid image's alpha, clamped to 0..1, 1 by default.
export type OverlayOptions = { opacity?: f64 };

// maxPixels refuses an image whose header declares more pixels before any are allocated, as
// sharp's limitInputPixels does, with the same default.
export type DecodeOptions = { maxPixels?: i64 };

// quality is 1 to 100, for JPEG and lossy WebP, 80 by default; lossless picks WebP's lossless
// coding. PNG is always lossless, and JPEG drops alpha.
export type EncodeOptions = { quality?: i64; lossless?: boolean };

// The format data's first bytes say it is, or null.
export function formatOf(data: Ref<u8[]>): ImageFormat | null {
  if (
    data.length >= 3 &&
    data[0] === 0xff &&
    data[1] === 0xd8 &&
    data[2] === 0xff
  )
    return "jpeg";
  const png: u8[] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  if (data.length >= 8) {
    let same = true;
    for (let i: usize = 0; i < 8; i++) if (data[i] !== png[i]) same = false;
    if (same) return "png";
  }
  const riff =
    data.length >= 12 &&
    data[0] === 0x52 &&
    data[1] === 0x49 &&
    data[2] === 0x46 &&
    data[3] === 0x46;
  if (
    riff &&
    data[8] === 0x57 &&
    data[9] === 0x45 &&
    data[10] === 0x42 &&
    data[11] === 0x50
  )
    return "webp";
  return null;
}

// What a decode or encode run left: its bytes, or its message thrown.
function taken(run: Ptr<u8>, result: Ref<i64[]>): u8[] throws ImageError {
  let out: u8[] = new Array(result[3] === 0 ? 1 : result[3]).fill(0 as u8);
  unsafe {
    fsh_rt_image_take(run, mutPtrOf(out[0]));
  }
  if (result[3] === 0) out = [];
  if (result[0] !== 0) throw new ImageError(new TextDecoder().decode(out));
  return out;
}

// Whether width by height RGBA pixels, both sides positive, take more bytes than an i64 counts, asked
// before the sides are multiplied: a release build wraps an overflow.
function tooLarge(width: i64, height: i64): boolean {
  return width > 2305843009213693951 / height;
}

function clampByte(v: f64): u8 {
  if (v <= 0.0 || v !== v) return 0 as u8;
  if (v >= 255.0) return 255 as u8;
  return (v + 0.5) as u8;
}

function readU16(data: Ref<u8[]>, off: usize, little: boolean): i64 {
  const b0 = data[off] as i64;
  const b1 = data[off + 1] as i64;
  return little ? b0 | (b1 << 8) : (b0 << 8) | b1;
}

function readU32(data: Ref<u8[]>, off: usize, little: boolean): i64 {
  const b0 = data[off] as i64;
  const b1 = data[off + 1] as i64;
  const b2 = data[off + 2] as i64;
  const b3 = data[off + 3] as i64;
  return little
    ? b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    : (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

// Parses the TIFF header and IFD0 of an EXIF block for tag 0x0112 (Orientation). Returns 1 if
// missing or malformed.
function parseExifTiff(data: Ref<u8[]>, start: usize, len: usize): i64 {
  if (len < 8) return 1;
  let little = false;
  if (data[start] === 0x49 && data[start + 1] === 0x49) little = true;
  else if (data[start] === 0x4d && data[start + 1] === 0x4d) little = false;
  else return 1;
  if (readU16(data, start + 2, little) !== 42) return 1;
  const ifdOff = readU32(data, start + 4, little);
  if (ifdOff < 8 || ifdOff > (len as i64) - 2) return 1;
  const ifdPos = start + (ifdOff as usize);
  const rawCount = readU16(data, ifdPos, little);
  const count = rawCount > 256 ? 256 : rawCount;
  const entriesStart = ifdPos + 2;
  const limit = start + len;
  for (let i: i64 = 0; i < count; i++) {
    const entryOff = entriesStart + (i as usize) * 12;
    if (entryOff + 12 > limit) return 1;
    if (readU16(data, entryOff, little) === 0x0112) {
      const typ = readU16(data, entryOff + 2, little);
      const num = readU32(data, entryOff + 4, little);
      if (typ !== 3 || num !== 1) return 1;
      const val = readU16(data, entryOff + 8, little);
      return val >= 1 && val <= 8 ? val : 1;
    }
  }
  return 1;
}

// Reads the EXIF orientation tag (1..8) from a JPEG's APP1 segment, bounded in segment count,
// length and IFD entries. Malformed or absent blocks return 1.
function exifOrientation(data: Ref<u8[]>): i64 {
  if (data.length < 4 || data[0] !== 0xff || data[1] !== 0xd8) return 1;
  let pos: usize = 2;
  for (let seg = 0; seg < 64; seg++) {
    if (pos + 1 >= data.length || data[pos] !== 0xff) return 1;
    let fills = 0;
    while (pos < data.length && data[pos] === 0xff && fills < 16) {
      pos += 1;
      fills += 1;
    }
    if (pos >= data.length || data[pos] === 0xff) return 1;
    const marker = data[pos];
    pos += 1;
    if (marker === 0x00 || marker === 0xd9 || marker === 0xda) return 1;
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) continue;
    if (pos + 2 > data.length) return 1;
    const segLen = ((data[pos] as i64) << 8) | (data[pos + 1] as i64);
    if (segLen < 2 || segLen > 65536) return 1;
    const payloadStart = pos + 2;
    const payloadLen = (segLen - 2) as usize;
    if (payloadLen > data.length - payloadStart) return 1;
    if (
      marker === 0xe1 &&
      payloadLen >= 6 &&
      data[payloadStart] === 0x45 &&
      data[payloadStart + 1] === 0x78 &&
      data[payloadStart + 2] === 0x69 &&
      data[payloadStart + 3] === 0x66 &&
      data[payloadStart + 4] === 0x00 &&
      data[payloadStart + 5] === 0x00
    ) {
      return parseExifTiff(data, payloadStart + 6, payloadLen - 6);
    }
    pos = payloadStart + payloadLen;
  }
  return 1;
}

// An image as RGBA pixels, four bytes each, in rows from the top.
export class Image {
  readonly width: i64;
  readonly height: i64;
  readonly pixels: u8[];
  // A hidden field, so an object literal can't build an Image past the constructor's checks, which
  // the runtime's reads rely on.
  readonly #checked: boolean = true;

  // pixels must hold width * height * 4 bytes; any other length panics.
  constructor(width: i64, height: i64, pixels: u8[]) {
    if (width <= 0 || height <= 0)
      panic(`an image's sides must be positive, not ${width}x${height}`);
    if (tooLarge(width, height))
      panic(
        `a ${width}x${height} image takes more bytes of RGBA than an i64 counts`,
      );
    if ((pixels.length as i64) !== width * height * 4)
      panic(
        `a ${width}x${height} image holds ${width * height * 4} bytes of RGBA, not ${pixels.length}`,
      );
    this.width = width;
    this.height = height;
    this.pixels = pixels;
  }

  // A JPEG, PNG or WebP image, told apart by its first bytes. A JPEG with an EXIF orientation
  // tag is turned to match it; malformed EXIF blocks and other metadata are ignored.
  static decode(
    data: Ref<u8[]>,
    options: DecodeOptions = {},
  ): Image throws ImageError {
    if (data.length === 0)
      throw new ImageError("the data isn't a JPEG, PNG or WebP image");
    let result: i64[] = [0, 0, 0, 0];
    const run = unsafe {
      fsh_rt_image_decode(
        ptrOf(data[0]),
        data.length as i64,
        options.maxPixels ?? 268402689,
        mutPtrOf(result[0]),
      )
    };
    const pixels = taken(run, result);
    const img = new Image(result[1], result[2], pixels);
    if (formatOf(data) === "jpeg") {
      const orientation = exifOrientation(data);
      if (orientation === 2) return img.flip("horizontal");
      if (orientation === 3) return img.rotate(180);
      if (orientation === 4) return img.flip("vertical");
      if (orientation === 5) return img.rotate(90).flip("horizontal");
      if (orientation === 6) return img.rotate(90);
      if (orientation === 7) return img.rotate(270).flip("horizontal");
      if (orientation === 8) return img.rotate(270);
    }
    return img;
  }

  // The image scaled to width by height, with a triangle filter widened when shrinking so
  // detail averages rather than aliases. Sides below 1, or too large to hold, panic.
  resize(width: i64, height: i64): Image {
    if (width <= 0 || height <= 0 || tooLarge(width, height))
      panic(`an image can't be resized to ${width}x${height}`);
    let out: u8[] = new Array(width * height * 4).fill(0 as u8);
    unsafe {
      fsh_rt_image_resize(
        ptrOf(this.pixels[0]),
        this.width,
        this.height,
        mutPtrOf(out[0]),
        width,
        height,
      );
    }
    return new Image(width, height, out);
  }

  // The rectangle width by height whose top left is at x, y. One reaching outside the image panics.
  crop(x: i64, y: i64, width: i64, height: i64): Image {
    if (
      x < 0 ||
      y < 0 ||
      width <= 0 ||
      height <= 0 ||
      x > this.width - width ||
      y > this.height - height
    ) {
      panic(
        `the crop ${width}x${height} at ${x}, ${y} isn't inside the ${this.width}x${this.height} image`,
      );
    }
    let out: u8[] = new Array(width * height * 4).fill(0 as u8);
    unsafe {
      fsh_rt_image_crop(
        ptrOf(this.pixels[0]),
        this.width,
        x,
        y,
        width,
        height,
        mutPtrOf(out[0]),
      );
    }
    return new Image(width, height, out);
  }

  // The image rotated clockwise by a multiple of 90 degrees (negative angles rotate
  // counter-clockwise). Any angle that isn't a multiple of 90 panics.
  rotate(degrees: i64): Image {
    if (degrees % 90 !== 0)
      panic(
        `an image can only be rotated by a multiple of 90 degrees, not ${degrees}`,
      );
    const norm = ((degrees % 360) + 360) % 360;
    const w = this.width;
    const h = this.height;
    if (norm === 0) return new Image(w, h, this.pixels.clone());
    const outW = norm === 180 ? w : h;
    const outH = norm === 180 ? h : w;
    let out: u8[] = new Array(outW * outH * 4).fill(0 as u8);
    for (let y: i64 = 0; y < h; y++) {
      for (let x: i64 = 0; x < w; x++) {
        let dx: i64 = 0;
        let dy: i64 = 0;
        if (norm === 90) {
          dx = h - 1 - y;
          dy = x;
        } else if (norm === 180) {
          dx = w - 1 - x;
          dy = h - 1 - y;
        } else {
          dx = y;
          dy = w - 1 - x;
        }
        const srcOff = ((y * w + x) * 4) as usize;
        const dstOff = ((dy * outW + dx) * 4) as usize;
        out[dstOff] = this.pixels[srcOff];
        out[dstOff + 1] = this.pixels[srcOff + 1];
        out[dstOff + 2] = this.pixels[srcOff + 2];
        out[dstOff + 3] = this.pixels[srcOff + 3];
      }
    }
    return new Image(outW, outH, out);
  }

  // The image mirrored horizontally (left to right) or vertically (top to bottom).
  flip(direction: FlipDirection): Image {
    const w = this.width;
    const h = this.height;
    let out: u8[] = new Array(w * h * 4).fill(0 as u8);
    const horiz = direction === "horizontal";
    for (let y: i64 = 0; y < h; y++) {
      const dy = horiz ? y : h - 1 - y;
      for (let x: i64 = 0; x < w; x++) {
        const dx = horiz ? w - 1 - x : x;
        const srcOff = ((y * w + x) * 4) as usize;
        const dstOff = ((dy * w + dx) * 4) as usize;
        out[dstOff] = this.pixels[srcOff];
        out[dstOff + 1] = this.pixels[srcOff + 1];
        out[dstOff + 2] = this.pixels[srcOff + 2];
        out[dstOff + 3] = this.pixels[srcOff + 3];
      }
    }
    return new Image(w, h, out);
  }

  // Composites `top` over a copy of this image at (x, y) using straight-alpha Porter-Duff
  // source-over blending, clipping cleanly at the edges.
  overlay(
    top: Ref<Image>,
    x: i64,
    y: i64,
    options: OverlayOptions = {},
  ): Image {
    let out = this.pixels.clone();
    const rawOpacity = options.opacity ?? 1.0;
    const opacity =
      rawOpacity !== rawOpacity || rawOpacity <= 0.0
        ? 0.0
        : rawOpacity >= 1.0
          ? 1.0
          : rawOpacity;
    if (opacity === 0.0) return new Image(this.width, this.height, out);

    let srcX0: i64 = 0;
    let dstX0: i64 = 0;
    let availTopW: i64 = 0;
    let availDstW: i64 = 0;
    if (x < 0) {
      if (x + top.width <= 0) return new Image(this.width, this.height, out);
      srcX0 = -x;
      dstX0 = 0;
      availTopW = top.width - srcX0;
      availDstW = this.width;
    } else {
      if (x >= this.width) return new Image(this.width, this.height, out);
      srcX0 = 0;
      dstX0 = x;
      availTopW = top.width;
      availDstW = this.width - x;
    }
    const copyW = availTopW < availDstW ? availTopW : availDstW;

    let srcY0: i64 = 0;
    let dstY0: i64 = 0;
    let availTopH: i64 = 0;
    let availDstH: i64 = 0;
    if (y < 0) {
      if (y + top.height <= 0) return new Image(this.width, this.height, out);
      srcY0 = -y;
      dstY0 = 0;
      availTopH = top.height - srcY0;
      availDstH = this.height;
    } else {
      if (y >= this.height) return new Image(this.width, this.height, out);
      srcY0 = 0;
      dstY0 = y;
      availTopH = top.height;
      availDstH = this.height - y;
    }
    const copyH = availTopH < availDstH ? availTopH : availDstH;

    for (let row: i64 = 0; row < copyH; row++) {
      const sy = srcY0 + row;
      const dy = dstY0 + row;
      for (let col: i64 = 0; col < copyW; col++) {
        const srcOff = ((sy * top.width + (srcX0 + col)) * 4) as usize;
        const dstOff = ((dy * this.width + (dstX0 + col)) * 4) as usize;
        const srcA = ((top.pixels[srcOff + 3] as f64) / 255.0) * opacity;
        if (srcA <= 0.0) continue;
        if (srcA >= 1.0) {
          out[dstOff] = top.pixels[srcOff];
          out[dstOff + 1] = top.pixels[srcOff + 1];
          out[dstOff + 2] = top.pixels[srcOff + 2];
          out[dstOff + 3] = 255 as u8;
          continue;
        }
        const dstA = (out[dstOff + 3] as f64) / 255.0;
        const dstWeight = dstA * (1.0 - srcA);
        const outA = srcA + dstWeight;
        if (outA <= 0.0) {
          out[dstOff] = 0 as u8;
          out[dstOff + 1] = 0 as u8;
          out[dstOff + 2] = 0 as u8;
          out[dstOff + 3] = 0 as u8;
        } else {
          out[dstOff] = clampByte(
            ((top.pixels[srcOff] as f64) * srcA +
              (out[dstOff] as f64) * dstWeight) /
              outA,
          );
          out[dstOff + 1] = clampByte(
            ((top.pixels[srcOff + 1] as f64) * srcA +
              (out[dstOff + 1] as f64) * dstWeight) /
              outA,
          );
          out[dstOff + 2] = clampByte(
            ((top.pixels[srcOff + 2] as f64) * srcA +
              (out[dstOff + 2] as f64) * dstWeight) /
              outA,
          );
          out[dstOff + 3] = clampByte(outA * 255.0);
        }
      }
    }
    return new Image(this.width, this.height, out);
  }

  // The image encoded as format. A quality outside 1 to 100 panics.
  encode(
    format: ImageFormat,
    options: EncodeOptions = {},
  ): u8[] throws ImageError {
    const quality = options.quality ?? 80;
    if (quality < 1 || quality > 100)
      panic(`an image's quality is 1 to 100, not ${quality}`);
    let result: i64[] = [0, 0, 0, 0];
    const code = format === "jpeg" ? 0 : format === "png" ? 1 : 2;
    const run = unsafe {
      fsh_rt_image_encode(
        code,
        ptrOf(this.pixels[0]),
        this.width,
        this.height,
        quality,
        options.lossless === true ? 1 : 0,
        mutPtrOf(result[0]),
      )
    };
    return taken(run, result);
  }
}
