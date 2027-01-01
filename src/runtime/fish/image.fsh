// C-ABI Fish runtime unit for PNG and JPEG decoding/encoding, matching src/runtime/image.c.
// Exports only fsh_rt_image_decode, fsh_rt_image_encode, and fsh_rt_image_take.
import { decodeImage, encodeImage } from "./image_core.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;

// Allocates a { uint8_t *data; int64_t length; } run handle matching src/runtime/image.c.
function makeImageRun(bytes: Ref<u8[]>): Ptr<u8> {
  const n = bytes.length as i64;
  const allocSize = n > 0 ? n : 1;
  const buf = unsafe { fsh_rt_alloc(allocSize) };
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      buf.offset(i).write(bytes[i as usize]!);
    }
  }
  const run = unsafe { fsh_rt_alloc(16) };
  unsafe {
    (run as MutPtr<MutPtr<u8>>).offset(0).write(buf);
    (run as MutPtr<i64>).offset(1).write(n);
  }
  return unsafe { run as Ptr<u8> };
}

function failImageRun(message: string, result: MutPtr<i64>): Ptr<u8> {
  const msgBytes = new TextEncoder().encode(message);
  const n = msgBytes.length as i64;
  if (!unsafe { result.isNull() }) {
    unsafe {
      result.offset(0).write(1);
      result.offset(1).write(0);
      result.offset(2).write(0);
      result.offset(3).write(n);
    }
  }
  return makeImageRun(msgBytes);
}

// Decodes a PNG or JPEG image to RGBA8888 rows.
// result is [failed, width, height, length]; a failed run's bytes are the UTF-8 error message.
export function fsh_rt_image_decode(
  data: Ptr<u8>,
  length: i64,
  most: i64,
  result: MutPtr<i64>,
): Ptr<u8> {
  if (!unsafe { result.isNull() }) {
    unsafe {
      result.offset(0).write(0);
      result.offset(1).write(0);
      result.offset(2).write(0);
      result.offset(3).write(0);
    }
  }
  if (length <= 0 || unsafe { data.isNull() }) {
    return failImageRun("the image data is empty", result);
  }
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < length; i++) {
    bytes.push(unsafe { data.offset(i).read() });
  }
  const res = decodeImage(bytes, most);
  if (!res.ok) {
    return failImageRun(res.error, result);
  }
  const byteLen = res.pixels.length as i64;
  if (!unsafe { result.isNull() }) {
    unsafe {
      result.offset(0).write(0);
      result.offset(1).write(res.width);
      result.offset(2).write(res.height);
      result.offset(3).write(byteLen);
    }
  }
  return makeImageRun(res.pixels);
}

// Encodes RGBA8888 rows as format 0 (JPEG) or 1 (PNG).
// quality is 1..100 for JPEG; lossless is reserved for formats that support it.
export function fsh_rt_image_encode(
  format: i64,
  pixels: Ptr<u8>,
  width: i64,
  height: i64,
  quality: i64,
  lossless: i64,
  result: MutPtr<i64>,
): Ptr<u8> {
  const _lossless = lossless;
  if (!unsafe { result.isNull() }) {
    unsafe {
      result.offset(0).write(0);
      result.offset(1).write(0);
      result.offset(2).write(0);
      result.offset(3).write(0);
    }
  }
  if (width <= 0 || height <= 0 || width > 536870911 / height) {
    return failImageRun(
      "the image's sides are invalid or too large to encode",
      result,
    );
  }
  if (unsafe { pixels.isNull() }) {
    return failImageRun("the pixel buffer is null", result);
  }
  const totalBytes = width * height * 4;
  let rgba: u8[] = [];
  for (let i: i64 = 0; i < totalBytes; i++) {
    rgba.push(unsafe { pixels.offset(i).read() });
  }
  const res = encodeImage(format, rgba, width, height, quality);
  if (!res.ok) {
    return failImageRun(res.error, result);
  }
  const byteLen = res.data.length as i64;
  if (!unsafe { result.isNull() }) {
    unsafe {
      result.offset(0).write(0);
      result.offset(3).write(byteLen);
    }
  }
  return makeImageRun(res.data);
}

// Copies bytes out of a run handle and frees both its buffer and the handle.
export function fsh_rt_image_take(r: Ptr<u8>, out: MutPtr<u8>): void {
  if (unsafe { r.isNull() }) return;
  const run = unsafe { r as MutPtr<u8> };
  const dataPtr = unsafe { (run as MutPtr<MutPtr<u8>>).offset(0).read() };
  const length = unsafe { (run as MutPtr<i64>).offset(1).read() };
  if (length > 0 && !unsafe { out.isNull() } && !unsafe { dataPtr.isNull() }) {
    for (let i: i64 = 0; i < length; i++) {
      unsafe {
        out.offset(i).write(dataPtr.offset(i).read());
      }
    }
  }
  if (!unsafe { dataPtr.isNull() }) {
    unsafe {
      fsh_rt_free(dataPtr);
    }
  }
  unsafe {
    fsh_rt_free(run);
  }
}
