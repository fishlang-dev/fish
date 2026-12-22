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

  // A JPEG, PNG or WebP image, told apart by its first bytes.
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
    return new Image(result[1], result[2], pixels);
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
