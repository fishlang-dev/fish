// case: image_round_trip
// expect: png 80x60 true
// expect: 40x30 4800
// expect: 20x10 62 42 128 255
// expect: jpeg 20x10
// expect: webp 40x30
// expect: lossless true
import { formatOf, Image, ImageError, type ImageFormat } from "std:image";
function show(f: ImageFormat | null): string {
  return f === null ? "none" : f;
}
function main() throws ImageError {
  let px: u8[] = [];
  for (let y = 0; y < 60; y++) {
    for (let x = 0; x < 80; x++) {
      px.push((x * 3) as u8);
      px.push((y * 4) as u8);
      px.push(128 as u8);
      px.push(255 as u8);
    }
  }
  const img = new Image(80, 60, px.clone());
  const png = img.encode("png");
  const back = Image.decode(png);
  let same = back.pixels.length === px.length;
  for (let i: usize = 0; i < px.length; i++) if (back.pixels[i] !== px[i]) same = false;
  console.log(`${show(formatOf(png))} ${back.width}x${back.height} ${same}`);
  const small = back.resize(40, 30);
  console.log(`${small.width}x${small.height} ${small.pixels.length}`);
  const part = small.crop(10, 5, 20, 10);
  console.log(`${part.width}x${part.height} ${part.pixels[0]} ${part.pixels[1]} ${part.pixels[2]} ${part.pixels[3]}`);
  const jpg = part.encode("jpeg", { quality: 90 });
  const fromJpg = Image.decode(jpg);
  console.log(`${show(formatOf(jpg))} ${fromJpg.width}x${fromJpg.height}`);
  const webp = small.encode("webp");
  const fromWebp = Image.decode(webp);
  console.log(`${show(formatOf(webp))} ${fromWebp.width}x${fromWebp.height}`);
  const exact = Image.decode(small.encode("webp", { lossless: true }));
  let kept = true;
  for (let i: usize = 0; i < small.pixels.length; i++) if (exact.pixels[i] !== small.pixels[i]) kept = false;
  console.log(`lossless ${kept}`);
}
// case: image_decode_errors
// expect: the data isn't a JPEG, PNG or WebP image
// expect: the data isn't a JPEG, PNG or WebP image
// expect: the image is 4x4, 16 pixels, past the limit of 10
// expect: none
import { formatOf, Image, ImageError } from "std:image";
function main() throws ImageError {
  const empty: u8[] = [];
  const text: u8[] = [104, 105, 33];
  for (const data of [empty, text.clone()]) {
    try {
      Image.decode(data);
    } catch (e) {
      console.log(e.message);
    }
  }
  const png = new Image(4, 4, new Array(64).fill(255 as u8)).encode("png");
  try {
    Image.decode(png, { maxPixels: 10 });
  } catch (e) {
    console.log(e.message);
  }
  console.log(formatOf(text) === null ? "none" : "some");
}
// case: image_resize_alpha
// expect: 1x1 255 0 0 128
import { Image } from "std:image";
function main() {
  const px: u8[] = [255, 0, 0, 255, 0, 255, 0, 0];
  const out = new Image(2, 1, px).resize(1, 1);
  console.log(`${out.width}x${out.height} ${out.pixels[0]} ${out.pixels[1]} ${out.pixels[2]} ${out.pixels[3]}`);
}
// case: image_crop_outside
// panic: the crop 3x3 at 2, 2 isn't inside the 4x4 image
import { Image } from "std:image";
function main() {
  const img = new Image(4, 4, new Array(64).fill(0 as u8));
  img.crop(2, 2, 3, 3);
}
// case: image_wrong_length
// panic: a 2x2 image holds 16 bytes of RGBA, not 12
import { Image } from "std:image";
function main() {
  const px: u8[] = new Array(12).fill(0 as u8);
  new Image(2, 2, px);
}
