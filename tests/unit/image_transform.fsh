// Rotation, flipping, alpha-composited overlays, and EXIF orientation on std:image's Image.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  Image,
  ImageError,
  type FlipDirection,
} from "../../src/std/modules/image.fsh";
import { fishcPath, read, removed, root, same, scratch, write } from "./support.fsh";

function pxAt(img: Ref<Image>, x: i64, y: i64): string {
  const off = ((y * img.width + x) * 4) as usize;
  return `${img.pixels[off]},${img.pixels[off + 1]},${img.pixels[off + 2]},${img.pixels[off + 3]}`;
}

function makeAsymmetric3x2(): Image {
  // 3x2 image with 6 distinct RGBA pixels:
  // (0,0)=A(10,20,30,40)   (1,0)=B(50,60,70,80)   (2,0)=C(90,100,110,120)
  // (0,1)=D(130,140,150,160) (1,1)=E(170,180,190,200) (2,1)=F(210,220,230,240)
  const px: u8[] = [
    10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120,
    130, 140, 150, 160, 170, 180, 190, 200, 210, 220, 230, 240,
  ];
  return new Image(3, 2, px);
}

function solid(w: i64, h: i64, r: u8, g: u8, b: u8, a: u8): Image {
  let px: u8[] = new Array(w * h * 4).fill(0 as u8);
  for (let i: i64 = 0; i < w * h; i++) {
    const off = (i * 4) as usize;
    px[off] = r;
    px[off + 1] = g;
    px[off + 2] = b;
    px[off + 3] = a;
  }
  return new Image(w, h, px);
}

function makeQuadrant16x8(): Image {
  const w: i64 = 16;
  const h: i64 = 8;
  let px: u8[] = new Array(w * h * 4).fill(0 as u8);
  for (let y: i64 = 0; y < h; y++) {
    for (let x: i64 = 0; x < w; x++) {
      const off = ((y * w + x) * 4) as usize;
      if (y < 4 && x < 8) {
        // Top-left: Red
        px[off] = 255 as u8;
        px[off + 1] = 0 as u8;
        px[off + 2] = 0 as u8;
      } else if (y < 4 && x >= 8) {
        // Top-right: Green
        px[off] = 0 as u8;
        px[off + 1] = 255 as u8;
        px[off + 2] = 0 as u8;
      } else if (y >= 4 && x < 8) {
        // Bottom-left: Blue
        px[off] = 0 as u8;
        px[off + 1] = 0 as u8;
        px[off + 2] = 255 as u8;
      } else {
        // Bottom-right: Yellow
        px[off] = 255 as u8;
        px[off + 1] = 255 as u8;
        px[off + 2] = 0 as u8;
      }
      px[off + 3] = 255 as u8;
    }
  }
  return new Image(w, h, px);
}

function assertCloseRgb(
  img: Ref<Image>,
  x: i64,
  y: i64,
  r: i64,
  g: i64,
  b: i64,
  label: string,
): void {
  const off = ((y * img.width + x) * 4) as usize;
  const dr = (img.pixels[off] as i64) - r;
  const dg = (img.pixels[off + 1] as i64) - g;
  const db = (img.pixels[off + 2] as i64) - b;
  const tol = 35;
  assert(
    dr >= -tol && dr <= tol && dg >= -tol && dg <= tol && db >= -tol && db <= tol,
    `${label}: got (${img.pixels[off]},${img.pixels[off + 1]},${img.pixels[off + 2]}), expected ~(${r},${g},${b})`,
  );
}

function assertQuadrants(img: Ref<Image>, label: string): void {
  same(`${img.width}x${img.height}`, "16x8", `${label} dimensions`);
  assertCloseRgb(img, 3, 1, 255, 0, 0, `${label} TL red`);
  assertCloseRgb(img, 12, 1, 0, 255, 0, `${label} TR green`);
  assertCloseRgb(img, 3, 6, 0, 0, 255, `${label} BL blue`);
  assertCloseRgb(img, 12, 6, 255, 255, 0, `${label} BR yellow`);
}

function spliceSegment(jpeg: Ref<u8[]>, marker: u8, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  // SOI
  out.push(jpeg[0]);
  out.push(jpeg[1]);
  // New segment
  const segLen = (payload.length as i64) + 2;
  out.push(0xff as u8);
  out.push(marker);
  out.push(((segLen >> 8) & 0xff) as u8);
  out.push((segLen & 0xff) as u8);
  for (let i: usize = 0; i < payload.length; i++) out.push(payload[i]);
  // Rest of JPEG
  for (let i: usize = 2; i < jpeg.length; i++) out.push(jpeg[i]);
  return out;
}

function buildExifPayload(orientation: i64, little: boolean): u8[] {
  // "Exif\0\0" + TIFF header (8 bytes) + IFD0 count (2) + 1 entry (12) + next IFD (4)
  let p: u8[] = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00];
  if (little) {
    // "II", 42, IFD offset = 8
    const tiff: u8[] = [
      0x49, 0x49, 0x2a, 0x00, 0x08, 0x00, 0x00, 0x00,
      // 1 entry
      0x01, 0x00,
      // tag 0x0112, type SHORT (3), count 1, value = orientation
      0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00,
      (orientation & 0xff) as u8, ((orientation >> 8) & 0xff) as u8, 0x00, 0x00,
      // next IFD offset = 0
      0x00, 0x00, 0x00, 0x00,
    ];
    for (let i: usize = 0; i < tiff.length; i++) p.push(tiff[i]);
  } else {
    // "MM", 42, IFD offset = 8
    const tiff: u8[] = [
      0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08,
      // 1 entry
      0x00, 0x01,
      // tag 0x0112, type SHORT (3), count 1, value = orientation (left-justified in 4-byte field)
      0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01,
      ((orientation >> 8) & 0xff) as u8, (orientation & 0xff) as u8, 0x00, 0x00,
      // next IFD offset = 0
      0x00, 0x00, 0x00, 0x00,
    ];
    for (let i: usize = 0; i < tiff.length; i++) p.push(tiff[i]);
  }
  return p;
}

test("rotate handles 0, 90, 180, 270, negative and >=360 multiples on asymmetric images", () => {
  const img = makeAsymmetric3x2();

  const r0 = img.rotate(0);
  same(`${r0.width}x${r0.height}`, "3x2", "rotate(0) size");
  same(pxAt(r0, 0, 0), "10,20,30,40", "r0 (0,0)");
  same(pxAt(r0, 2, 0), "90,100,110,120", "r0 (2,0)");
  same(pxAt(r0, 0, 1), "130,140,150,160", "r0 (0,1)");
  same(pxAt(r0, 2, 1), "210,220,230,240", "r0 (2,1)");

  const r360 = img.rotate(360);
  same(`${r360.width}x${r360.height}`, "3x2", "rotate(360) size");
  same(pxAt(r360, 0, 0), "10,20,30,40", "r360 (0,0)");

  // 90 CW: 2x3
  // D A
  // E B
  // F C
  const r90 = img.rotate(90);
  same(`${r90.width}x${r90.height}`, "2x3", "rotate(90) size");
  same(pxAt(r90, 0, 0), "130,140,150,160", "r90 (0,0)=D");
  same(pxAt(r90, 1, 0), "10,20,30,40", "r90 (1,0)=A");
  same(pxAt(r90, 0, 1), "170,180,190,200", "r90 (0,1)=E");
  same(pxAt(r90, 1, 1), "50,60,70,80", "r90 (1,1)=B");
  same(pxAt(r90, 0, 2), "210,220,230,240", "r90 (0,2)=F");
  same(pxAt(r90, 1, 2), "90,100,110,120", "r90 (1,2)=C");

  // 180: 3x2
  // F E D
  // C B A
  const r180 = img.rotate(180);
  same(`${r180.width}x${r180.height}`, "3x2", "rotate(180) size");
  same(pxAt(r180, 0, 0), "210,220,230,240", "r180 (0,0)=F");
  same(pxAt(r180, 1, 0), "170,180,190,200", "r180 (1,0)=E");
  same(pxAt(r180, 2, 0), "130,140,150,160", "r180 (2,0)=D");
  same(pxAt(r180, 0, 1), "90,100,110,120", "r180 (0,1)=C");
  same(pxAt(r180, 1, 1), "50,60,70,80", "r180 (1,1)=B");
  same(pxAt(r180, 2, 1), "10,20,30,40", "r180 (2,1)=A");

  // 270 CW (90 CCW): 2x3
  // C F
  // B E
  // A D
  const r270 = img.rotate(270);
  same(`${r270.width}x${r270.height}`, "2x3", "rotate(270) size");
  same(pxAt(r270, 0, 0), "90,100,110,120", "r270 (0,0)=C");
  same(pxAt(r270, 1, 0), "210,220,230,240", "r270 (1,0)=F");
  same(pxAt(r270, 0, 1), "50,60,70,80", "r270 (0,1)=B");
  same(pxAt(r270, 1, 1), "170,180,190,200", "r270 (1,1)=E");
  same(pxAt(r270, 0, 2), "10,20,30,40", "r270 (0,2)=A");
  same(pxAt(r270, 1, 2), "130,140,150,160", "r270 (1,2)=D");

  // -90 equals 270; -270 equals 90; 450 equals 90
  const rm90 = img.rotate(-90);
  same(`${rm90.width}x${rm90.height}`, "2x3", "rotate(-90) size");
  same(pxAt(rm90, 0, 0), pxAt(r270, 0, 0), "rotate(-90) matches 270 TL");
  same(pxAt(rm90, 1, 2), pxAt(r270, 1, 2), "rotate(-90) matches 270 BR");

  const r450 = img.rotate(450);
  same(pxAt(r450, 0, 0), pxAt(r90, 0, 0), "rotate(450) matches 90 TL");
  same(pxAt(r450, 1, 2), pxAt(r90, 1, 2), "rotate(450) matches 90 BR");
});

test("rotate rejects non-90-degree angles", () => {
  const tmp = scratch("fish-image-rot-");
  const modPath = join(root(), "src", "std", "modules", "image.fsh");
  write(join(tmp, "image.fsh"), read(modPath));
  const srcPath = join(tmp, "bad_rotate.fsh");
  const binPath = join(tmp, "bad_rotate");
  write(
    srcPath,
    `import { Image } from "./image.fsh";\nfunction main() {\n  const img = new Image(1, 1, [1, 2, 3, 4]);\n  img.rotate(45);\n}\n`,
  );
  const built = spawnSync(fishcPath(), ["build", srcPath, "-o", binPath]);
  const buildErr = new TextDecoder().decode(built.stderr);
  assert(built.status === 0, `build failed: ${buildErr}`);
  const ran = spawnSync(binPath, []);
  const runErr = new TextDecoder().decode(ran.stderr);
  assert(ran.status !== 0, "expected rotate(45) to fail");
  assert(
    runErr.includes("multiple of 90 degrees"),
    `unexpected stderr: ${runErr}`,
  );
  removed(tmp);
});

test("flip mirrors horizontally and vertically", () => {
  const img = makeAsymmetric3x2();

  // Horizontal:
  // C B A
  // F E D
  const h = img.flip("horizontal");
  same(`${h.width}x${h.height}`, "3x2", "flip horizontal size");
  same(pxAt(h, 0, 0), "90,100,110,120", "fh (0,0)=C");
  same(pxAt(h, 1, 0), "50,60,70,80", "fh (1,0)=B");
  same(pxAt(h, 2, 0), "10,20,30,40", "fh (2,0)=A");
  same(pxAt(h, 0, 1), "210,220,230,240", "fh (0,1)=F");
  same(pxAt(h, 1, 1), "170,180,190,200", "fh (1,1)=E");
  same(pxAt(h, 2, 1), "130,140,150,160", "fh (2,1)=D");

  // Vertical:
  // D E F
  // A B C
  const v = img.flip("vertical");
  same(`${v.width}x${v.height}`, "3x2", "flip vertical size");
  same(pxAt(v, 0, 0), "130,140,150,160", "fv (0,0)=D");
  same(pxAt(v, 1, 0), "170,180,190,200", "fv (1,0)=E");
  same(pxAt(v, 2, 0), "210,220,230,240", "fv (2,0)=F");
  same(pxAt(v, 0, 1), "10,20,30,40", "fv (0,1)=A");
  same(pxAt(v, 1, 1), "50,60,70,80", "fv (1,1)=B");
  same(pxAt(v, 2, 1), "90,100,110,120", "fv (2,1)=C");

  // Flipping twice restores the original
  const dir: FlipDirection = "horizontal";
  const round = h.flip(dir);
  same(pxAt(round, 0, 0), pxAt(img, 0, 0), "double flip restores (0,0)");
  same(pxAt(round, 2, 1), pxAt(img, 2, 1), "double flip restores (2,1)");
});

test("overlay composites opaque, semi-transparent, opacity-scaled and clipped images", () => {
  const base = solid(4, 4, 0 as u8, 0 as u8, 255 as u8, 255 as u8);
  const red = solid(2, 2, 255 as u8, 0 as u8, 0 as u8, 255 as u8);

  // Opaque interior overlay at (1, 1)
  const placed = base.overlay(red, 1, 1);
  same(pxAt(placed, 0, 0), "0,0,255,255", "outside overlay untouched");
  same(pxAt(placed, 1, 1), "255,0,0,255", "inside overlay replaced");
  same(pxAt(placed, 2, 2), "255,0,0,255", "inside overlay bottom-right");
  same(pxAt(placed, 3, 3), "0,0,255,255", "outside overlay bottom-right");
  // Base not mutated
  same(pxAt(base, 1, 1), "0,0,255,255", "base image not mutated");

  // Opacity 0.5: red over blue -> (128, 0, 128, 255)
  const half = base.overlay(red, 1, 1, { opacity: 0.5 });
  same(pxAt(half, 1, 1), "128,0,128,255", "half opacity blend");

  // Opacity 0 and negative/NaN clamped to 0 (no-op)
  const zero = base.overlay(red, 1, 1, { opacity: 0.0 });
  same(pxAt(zero, 1, 1), "0,0,255,255", "zero opacity");
  const neg = base.overlay(red, 1, 1, { opacity: -0.5 });
  same(pxAt(neg, 1, 1), "0,0,255,255", "negative opacity clamped to 0");
  const nanOp = base.overlay(red, 1, 1, { opacity: 0.0 / 0.0 });
  same(pxAt(nanOp, 1, 1), "0,0,255,255", "NaN opacity clamped to 0");
  const over1 = base.overlay(red, 1, 1, { opacity: 2.5 });
  same(pxAt(over1, 1, 1), "255,0,0,255", "opacity > 1 clamped to 1");

  // Semi-transparent pixel over transparent base preserves straight RGB and alpha without NaN
  const clear = solid(2, 2, 0 as u8, 0 as u8, 0 as u8, 0 as u8);
  const semi = new Image(2, 1, [200, 100, 50, 128, 0, 0, 0, 0]);
  const onClear = clear.overlay(semi, 0, 0);
  same(pxAt(onClear, 0, 0), "200,100,50,128", "semi over transparent");
  same(pxAt(onClear, 1, 0), "0,0,0,0", "transparent over transparent");

  // Clipping at negative coordinates (-1, -1) and past bottom-right (3, 3)
  const topLeft = base.overlay(red, -1, -1);
  same(pxAt(topLeft, 0, 0), "255,0,0,255", "clipped (-1,-1) hits (0,0)");
  same(pxAt(topLeft, 1, 0), "0,0,255,255", "clipped (-1,-1) misses (1,0)");
  same(pxAt(topLeft, 0, 1), "0,0,255,255", "clipped (-1,-1) misses (0,1)");

  const botRight = base.overlay(red, 3, 3);
  same(pxAt(botRight, 3, 3), "255,0,0,255", "clipped (3,3) hits (3,3)");
  same(pxAt(botRight, 2, 3), "0,0,255,255", "clipped (3,3) misses (2,3)");

  // Completely out of bounds, including extreme i64 coordinates
  const oob1 = base.overlay(red, -100, 0);
  same(pxAt(oob1, 0, 0), "0,0,255,255", "oob negative x");
  const oob2 = base.overlay(red, 100, 0);
  same(pxAt(oob2, 0, 0), "0,0,255,255", "oob positive x");
  const oob3 = base.overlay(red, -9223372036854775807, 9223372036854775807);
  same(pxAt(oob3, 0, 0), "0,0,255,255", "oob extreme i64");
});

test("Image.decode applies EXIF orientations 1..8 for both II and MM TIFF headers", () => {
  const upright = makeQuadrant16x8();
  for (let o: i64 = 1; o <= 8; o++) {
    let stored = upright.rotate(0);
    if (o === 2) stored = upright.flip("horizontal");
    else if (o === 3) stored = upright.rotate(180);
    else if (o === 4) stored = upright.flip("vertical");
    else if (o === 5) stored = upright.flip("horizontal").rotate(270);
    else if (o === 6) stored = upright.rotate(270);
    else if (o === 7) stored = upright.flip("horizontal").rotate(90);
    else if (o === 8) stored = upright.rotate(90);

    try {
      const jpg = stored.encode("jpeg", { quality: 95 });
      for (const little of [true, false]) {
        const exif = buildExifPayload(o, little);
        const withExif = spliceSegment(jpg, 0xe1 as u8, exif);
        const decoded = Image.decode(withExif);
        const endian = little ? "II" : "MM";
        assertQuadrants(decoded, `EXIF ${o} (${endian})`);
      }
    } catch (e) {
      assert(false, `EXIF ${o} threw: ${e.message}`);
    }
  }

  // Non-EXIF APP1 (e.g. XMP) before EXIF APP1 is skipped cleanly
  try {
    const stored6 = upright.rotate(270);
    const jpg = stored6.encode("jpeg", { quality: 95 });
    const withExif = spliceSegment(jpg, 0xe1 as u8, buildExifPayload(6, true));
    const xmp: u8[] = [0x68, 0x74, 0x74, 0x70, 0x3a, 0x2f, 0x2f, 0x00];
    const withXmpAndExif = spliceSegment(withExif, 0xe1 as u8, xmp);
    const decoded = Image.decode(withXmpAndExif);
    assertQuadrants(decoded, "XMP before EXIF 6");
  } catch (e) {
    assert(false, `XMP+EXIF threw: ${e.message}`);
  }
});

test("Image.decode silently ignores malformed EXIF APP1 blocks", () => {
  const upright = makeQuadrant16x8();
  try {
    const jpg = upright.encode("jpeg", { quality: 95 });

    // 1. Truncated TIFF header after "Exif\0\0"
    const truncTiff: u8[] = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x49, 0x49];
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, truncTiff)),
      "truncated TIFF",
    );

    // 2. Bad endianness ("XX")
    const badEndian: u8[] = [
      0x45, 0x78, 0x69, 0x66, 0x00, 0x00,
      0x58, 0x58, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08,
    ];
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, badEndian)),
      "bad endianness",
    );

    // 3. Bad TIFF magic (43 instead of 42)
    const badMagic: u8[] = [
      0x45, 0x78, 0x69, 0x66, 0x00, 0x00,
      0x49, 0x49, 0x2b, 0x00, 0x08, 0x00, 0x00, 0x00,
    ];
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, badMagic)),
      "bad magic",
    );

    // 4. Huge out-of-bounds IFD0 offset (0x7fffffff)
    const hugeOff: u8[] = [
      0x45, 0x78, 0x69, 0x66, 0x00, 0x00,
      0x49, 0x49, 0x2a, 0x00, 0xff, 0xff, 0xff, 0x7f,
    ];
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, hugeOff)),
      "huge IFD offset",
    );

    // 5. Huge IFD0 entry count (65535) with truncated entries
    const hugeCount: u8[] = [
      0x45, 0x78, 0x69, 0x66, 0x00, 0x00,
      0x49, 0x49, 0x2a, 0x00, 0x08, 0x00, 0x00, 0x00,
      0xff, 0xff, 0x00, 0x00,
    ];
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, hugeCount)),
      "huge IFD count",
    );

    // 6. Out-of-range orientation value (9 and 0)
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, buildExifPayload(9, true))),
      "orientation 9",
    );
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xe1 as u8, buildExifPayload(0, false))),
      "orientation 0",
    );

    // 7. Other metadata (COM comment segment) is ignored
    const comment: u8[] = [0x68, 0x65, 0x6c, 0x6c, 0x6f];
    assertQuadrants(
      Image.decode(spliceSegment(jpg, 0xfe as u8, comment)),
      "COM comment",
    );
  } catch (e) {
    assert(false, `malformed EXIF threw: ${e.message}`);
  }
});
