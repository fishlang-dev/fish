// C-ABI Fish runtime unit for RGBA8888 resize and crop, matching src/runtime/pixels.c.
// Exports only fsh_rt_image_resize and fsh_rt_image_crop.
import { resizeRgba } from "./image_core.fsh";

const PIXELS_MAX_COUNT: i64 = 536870912;

// Resizes RGBA `src`, width by height, into `out`, toWidth by toHeight.
export function fsh_rt_image_resize(
  src: Ptr<u8>,
  width: i64,
  height: i64,
  out: MutPtr<u8>,
  toWidth: i64,
  toHeight: i64,
): void {
  if (
    unsafe { src.isNull() } ||
    unsafe { out.isNull() } ||
    width <= 0 ||
    height <= 0 ||
    toWidth <= 0 ||
    toHeight <= 0 ||
    width > PIXELS_MAX_COUNT / height ||
    toWidth > PIXELS_MAX_COUNT / toHeight ||
    toWidth > PIXELS_MAX_COUNT / height
  ) {
    return;
  }
  const srcLen = width * height * 4;
  let srcBuf: u8[] = [];
  for (let i: i64 = 0; i < srcLen; i++) {
    srcBuf.push(unsafe { src.offset(i).read() });
  }
  const resized = resizeRgba(srcBuf, width, height, toWidth, toHeight);
  const outLen = resized.length as i64;
  for (let i: i64 = 0; i < outLen; i++) {
    unsafe {
      out.offset(i).write(resized[i as usize]!);
    }
  }
}

// Copies the RGBA rectangle at (x, y) of size (w, h) from `src` (stride `width` pixels) into `out`.
export function fsh_rt_image_crop(
  src: Ptr<u8>,
  width: i64,
  x: i64,
  y: i64,
  w: i64,
  h: i64,
  out: MutPtr<u8>,
): void {
  if (
    unsafe { src.isNull() } ||
    unsafe { out.isNull() } ||
    width <= 0 ||
    x < 0 ||
    y < 0 ||
    w <= 0 ||
    h <= 0 ||
    x > width ||
    w > width - x ||
    w > PIXELS_MAX_COUNT / h ||
    width > PIXELS_MAX_COUNT ||
    y > PIXELS_MAX_COUNT / width ||
    h > PIXELS_MAX_COUNT / width - y
  ) {
    return;
  }
  const rowBytes = w * 4;
  for (let row: i64 = 0; row < h; row++) {
    const srcOff = ((y + row) * width + x) * 4;
    const dstOff = row * rowBytes;
    for (let i: i64 = 0; i < rowBytes; i++) {
      unsafe {
        out.offset(dstOff + i).write(src.offset(srcOff + i).read());
      }
    }
  }
}
