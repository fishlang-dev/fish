// case: image_crop_wrapping_x
// panic: the crop 60x1 at 9223372036854775757, 0 isn't inside the 100x100 image
import { Image } from "std:image";
function main() {
  const img = new Image(100, 100, new Array(40000).fill(7 as u8));
  const part = img.crop(9223372036854775757, 0, 60, 1);
  console.log(`${part.pixels[0]}`);
}
// case: image_crop_wrapping_x_release
// mode: release
// panic: the crop 60x1 at 9223372036854775757, 0 isn't inside the 100x100 image
import { Image } from "std:image";
function main() {
  const img = new Image(100, 100, new Array(40000).fill(7 as u8));
  const part = img.crop(9223372036854775757, 0, 60, 1);
  console.log(`${part.pixels[0]}`);
}
// case: image_crop_wrapping_y_release
// mode: release
// panic: the crop 1x60 at 0, 9223372036854775757 isn't inside the 100x100 image
import { Image } from "std:image";
function main() {
  const img = new Image(100, 100, new Array(40000).fill(7 as u8));
  const part = img.crop(0, 9223372036854775757, 1, 60);
  console.log(`${part.pixels[0]}`);
}
// case: image_resize_wrapping_release
// mode: release
// panic: an image can't be resized to 1x4611686018427387905
import { Image } from "std:image";
function main() {
  const img = new Image(100, 100, new Array(40000).fill(7 as u8));
  const out = img.resize(1, 4611686018427387905);
  console.log(`${out.height}`);
}
// case: image_resize_wrapping_both_release
// mode: release
// panic: an image can't be resized to 4294967296x4294967297
import { Image } from "std:image";
function main() {
  const img = new Image(2, 2, new Array(16).fill(7 as u8));
  const out = img.resize(4294967296, 4294967297);
  console.log(`${out.height}`);
}
// case: image_constructor_wrapping_release
// mode: release
// panic: a 4611686018427387905x1 image takes more bytes of RGBA than an i64 counts
import { Image } from "std:image";
function main() {
  const img = new Image(4611686018427387905, 1, new Array(4).fill(7 as u8));
  console.log(`${img.width}`);
}
// case: image_literal
// error: an object literal can't build 'Image'
import { Image } from "std:image";
function main() {
  const img: Image = { width: 1000000, height: 1, pixels: [1, 2, 3, 4] };
  console.log(`${img.crop(500000, 0, 10, 1).pixels[0]}`);
}
// case: image_literal_spread
// error: an object literal can't build 'Image'
import { Image } from "std:image";
function main() {
  const good = new Image(1, 1, [1, 2, 3, 4]);
  const img: Image = { ...good, width: 1000000 };
  console.log(`${img.crop(500000, 0, 10, 1).pixels[0]}`);
}
// case: image_literal_subclass
// error: an object literal can't build 'Photo'
import { Image } from "std:image";
class Photo extends Image {
  constructor() {
    super(1, 1, [1, 2, 3, 4]);
  }
}
function main() {
  const img: Photo = { width: 1000000, height: 1, pixels: [1, 2, 3, 4] };
  console.log(`${img.crop(500000, 0, 10, 1).pixels[0]}`);
}
