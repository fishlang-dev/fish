// Unit tests for saved std check images (src/std_image.fsh):
// 1. Building, serializing, and loading StdCheckImage with exact stdDigest verification and
//    clean rejection of corrupted, truncated, wrong-version, wrong-digest, and trailing-byte images.
// 2. Checking and compiling Fish programs using a loaded StdCheckImage produces identical
//    diagnostics and byte-identical LLVM IR compared to fresh std checking, while skipping
//    unused std section parses and leaking zero allocations under FISH_LEAKS=1.
import { createHash } from "std:crypto";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { VERSION } from "../../src/commands.fsh";
import { newCompilation, newSession } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { parse } from "../../src/parser.fsh";
import { stdSectionRanges } from "../../src/std.fsh";
import {
  attachStdImage,
  buildStdCheckImage,
  BUNDLED_STD_IMAGE_REL,
  bundledStdImagePath,
  computeStdDigest,
  currentTargetFingerprint,
  decodeStdCheckImage,
  encodeStdCheckImage,
  loadStdCheckImage,
  STD_IMAGE_FORMAT,
  writeStdCheckImage,
  type StdCheckImage,
} from "../../src/std_image.fsh";
import { removed, scratch } from "./support.fsh";

function writeFileBytes(path: string, bytes: Ref<u8[]>): void {
  try {
    writeFileSync(path, bytes.clone());
  } catch (e) {
    assert(false, `failed to write ${path}: ${e.message}`);
  }
}

function readFileBytes(path: string): u8[] {
  try {
    return readFileSync(path);
  } catch (e) {
    assert(false, `failed to read ${path}: ${e.message}`);
    return [];
  }
}

// Re-signs the trailing 64-byte hex SHA-256 of a mutated image buffer so tests can isolate
// structural / version / digest / trailing-byte checks from the outer integrity checksum.
function resignTrailer(raw: Ref<u8[]>): u8[] {
  assert(raw.length >= 64, "buffer too short to resign");
  const payloadEnd = raw.length - 64;
  let payload: u8[] = [];
  for (let i: usize = 0; i < payloadEnd; i++) payload.push(raw[i]!);
  const hex = createHash("sha256").update(payload.clone()).digest("hex");
  const trailer = new TextEncoder().encode(hex);
  for (let i: usize = 0; i < trailer.length; i++) payload.push(trailer[i]!);
  return payload;
}

function checkAndEmit(
  src: string,
  file: string,
  imagePath: string | undefined,
): { ir: string; parses: usize; imageUsed: boolean } {
  let session = newSession();
  session.stdImageChecked = true;
  let imageUsed = false;
  if (imagePath !== undefined) {
    imageUsed = attachStdImage(session, imagePath);
  }
  let ir = "";
  let parses: usize = 0;
  try {
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    parses = checked.tables.session.std.parses;
    const done = codegenChecked(checked, {
      src,
      file,
      release: false,
      panic: "unwind",
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `unexpected compile failure for ${file}: ${e.message}`);
  }
  return { ir, parses, imageUsed };
}

function checkDiagnostic(
  src: string,
  imagePath: string | undefined,
): { code: string; message: string; start: usize; end: usize } {
  let session = newSession();
  session.stdImageChecked = true;
  if (imagePath !== undefined) {
    const ok = attachStdImage(session, imagePath);
    assert(ok, "expected valid std image to attach");
  }
  try {
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
    assert(false, "expected check to throw CompileError");
    return { code: "", message: "", start: 0, end: 0 };
  } catch (e) {
    if (e instanceof CompileError) {
      return { code: e.code, message: e.message, start: e.start, end: e.end };
    }
    assert(false, `expected CompileError, got: ${e.message}`);
    return { code: "", message: "", start: 0, end: 0 };
  }
}

test("bundledStdImagePath resolves share/fishc/std.fshimg beside bin/fishc", () => {
  const exec = join("/opt", "fishc", "bin", "fishc");
  const expected = join("/opt", "fishc", BUNDLED_STD_IMAGE_REL);
  assert(
    bundledStdImagePath(exec) === expected,
    `expected ${expected}, got ${bundledStdImagePath(exec)}`,
  );
});

test("build, serialize, write, and load StdCheckImage with strict validation", () => {
  const dir = scratch("fish-std-image-roundtrip-");
  try {
    const imgPath = join(dir, "share", "fishc", "std.fshimg");
    let built: StdCheckImage | undefined = undefined;
    let byteLength: usize = 0;
    try {
      const written = writeStdCheckImage(imgPath);
      built = written.image;
      byteLength = written.byteLength;
    } catch (e) {
      assert(false, `writeStdCheckImage failed: ${e.message}`);
    }
    assert(existsSync(imgPath), "written std.fshimg should exist on disk");
    assert(byteLength > 100, `expected non-trivial image, got ${byteLength} bytes`);

    const loaded = loadStdCheckImage(imgPath);
    assert(
      loaded.ok && loaded.image !== undefined,
      `loadStdCheckImage failed: ${loaded.reason}`,
    );
    if (!loaded.ok) return;
    const img = loaded.image!;
    const orig = built!;

    assert(img.format === STD_IMAGE_FORMAT, "format version mismatch");
    assert(img.compilerVersion === VERSION, "compiler VERSION mismatch");
    assert(
      img.stdDigest === computeStdDigest(),
      "stdDigest should match live computeStdDigest()",
    );
    assert(
      img.targetFingerprint === currentTargetFingerprint(),
      "targetFingerprint should match host target",
    );
    assert(
      img.sections.length === stdSectionRanges().length,
      `expected ${stdSectionRanges().length} sections, got ${img.sections.length}`,
    );
    assert(
      img.symbols.length === orig.symbols.length && img.symbols.length > 0,
      "prelude symbol declarations should round-trip",
    );
    assert(
      img.types.length === orig.types.length && img.types.length > 0,
      "std class type records should round-trip",
    );
    assert(
      img.instances.length === orig.instances.length && img.instances.length > 0,
      "checked std instance summaries should round-trip",
    );
    assert(
      img.checkedMeta.instanceCount === orig.checkedMeta.instanceCount &&
        img.checkedMeta.bodyCount === orig.checkedMeta.bodyCount &&
        img.checkedMeta.classCount === orig.checkedMeta.classCount &&
        img.checkedMeta.localCount === orig.checkedMeta.localCount &&
        img.checkedMeta.idsLast === orig.checkedMeta.idsLast,
      "checked arena metadata should round-trip exactly",
    );
    assert(
      img.modules.length === orig.modules.length && img.modules.length > 0,
      "STD_MODULES summaries should round-trip",
    );

    // Verify rejection of missing and empty files.
    const missing = loadStdCheckImage(join(dir, "does-not-exist.fshimg"));
    assert(!missing.ok, "missing image file must be rejected");

    const emptyPath = join(dir, "empty.fshimg");
    writeFileBytes(emptyPath, []);
    const emptyRes = loadStdCheckImage(emptyPath);
    assert(!emptyRes.ok, "empty image file must be rejected");

    // Verify rejection of truncated bytes.
    const validBytes = readFileBytes(imgPath);
    let halfBytes: u8[] = [];
    for (let i: usize = 0; i < validBytes.length / 2; i++)
      halfBytes.push(validBytes[i]!);
    const truncRes = decodeStdCheckImage(halfBytes);
    assert(!truncRes.ok, "truncated image must be rejected");

    // Verify rejection of corrupted magic header.
    let badMagic = [...validBytes];
    badMagic[0] = 0x58; // 'X'
    const magicRes = decodeStdCheckImage(badMagic);
    assert(!magicRes.ok, "corrupted magic header must be rejected");

    // Verify rejection of single-bit payload corruption (checksum mismatch).
    let flipped = [...validBytes];
    const mid = validBytes.length / 3;
    flipped[mid] = (flipped[mid]! ^ 0x01) as u8;
    const flipRes = decodeStdCheckImage(flipped);
    assert(!flipRes.ok, "single-bit corrupted payload must be rejected");

    // Verify rejection of unsupported format version (even with valid checksum).
    let badFormat = [...validBytes];
    badFormat[8] = 99;
    const badFormatSigned = resignTrailer(badFormat);
    const fmtRes = decodeStdCheckImage(badFormatSigned);
    assert(!fmtRes.ok, "wrong format version must be rejected");

    // Verify rejection of wrong compiler version, wrong stdDigest, and wrong target.
    const wrongVer = decodeStdCheckImage(validBytes, "99.99.99");
    assert(!wrongVer.ok, "wrong compiler version must be rejected");

    const wrongDigest = decodeStdCheckImage(
      validBytes,
      VERSION,
      "0000000000000000000000000000000000000000000000000000000000000000",
    );
    assert(!wrongDigest.ok, "wrong stdDigest must be rejected");

    const wrongTarget = decodeStdCheckImage(
      validBytes,
      VERSION,
      computeStdDigest(),
      "unknown-os-unknown-arch",
    );
    assert(!wrongTarget.ok, "wrong targetFingerprint must be rejected");

    // Verify rejection of unexpected trailing bytes inside the signed payload.
    const payloadEnd = validBytes.length - 64;
    let withTrailing: u8[] = [];
    for (let i: usize = 0; i < payloadEnd; i++) withTrailing.push(validBytes[i]!);
    withTrailing.push(0x42);
    for (let i: usize = 0; i < 64; i++) withTrailing.push(0);
    const trailingSigned = resignTrailer(withTrailing);
    const trailingRes = decodeStdCheckImage(trailingSigned);
    assert(!trailingRes.ok, "trailing payload bytes must be rejected");

    // Verify rejection of mismatched per-section start/end range (even with valid checksum).
    let badRangeImg = img.clone();
    badRangeImg.sections[0]!.end = badRangeImg.sections[0]!.end + 1;
    const badRangeBytes = encodeStdCheckImage(badRangeImg);
    const badRangeRes = decodeStdCheckImage(badRangeBytes);
    assert(
      !badRangeRes.ok && badRangeRes.reason.includes("range mismatch"),
      `mismatched section range must be rejected, got ok=${badRangeRes.ok} reason=${badRangeRes.reason}`,
    );

    // Verify clean fallback via attachStdImage on a corrupted file on disk.
    const corruptPath = join(dir, "corrupt.fshimg");
    writeFileBytes(corruptPath, flipped);
    let fallbackSession = newSession();
    fallbackSession.stdImageChecked = true;
    const attachedCorrupt = attachStdImage(fallbackSession, corruptPath);
    assert(!attachedCorrupt, "attachStdImage must reject corrupted image");
    assert(
      fallbackSession.stdImage === undefined,
      "session.stdImage must remain undefined after failed load",
    );
  } finally {
    removed(dir);
  }
});

test("checking and compiling with a loaded StdCheckImage produces byte-identical LLVM IR", () => {
  const dir = scratch("fish-std-image-parity-");
  try {
    const imgPath = join(dir, "std.fshimg");
    try {
      const built = buildStdCheckImage();
      const bytes = encodeStdCheckImage(built);
      writeFileBytes(imgPath, bytes);
    } catch (e) {
      assert(false, `failed to prepare std image: ${e.message}`);
    }

    const helloSrc = `function add(a: i64, b: i64): i64 { return a + b; }
function main(): void {
  const x = add(20, 22);
  console.log(x);
}
`;
    const freshHello = checkAndEmit(helloSrc, "hello.fsh", undefined);
    const imagedHello = checkAndEmit(helloSrc, "hello.fsh", imgPath);
    assert(imagedHello.imageUsed, "std image should attach for hello.fsh");
    assert(
      imagedHello.ir === freshHello.ir,
      `LLVM IR mismatch for hello.fsh (fresh=${freshHello.ir.length} chars, imaged=${imagedHello.ir.length} chars)`,
    );
    assert(
      imagedHello.parses < freshHello.parses,
      `expected fewer std parses with std image for hello.fsh (imaged=${imagedHello.parses}, fresh=${freshHello.parses})`,
    );

    const jsonShadowSrc = `class Date {
  day: i64;
  constructor(day: i64) { this.day = day; }
}
function main(): void {
  const d = new Date(7);
  const s = JSON.stringify({ day: d.day, ok: true });
  console.log(s);
}
`;
    const freshJson = checkAndEmit(jsonShadowSrc, "json_shadow.fsh", undefined);
    const imagedJson = checkAndEmit(jsonShadowSrc, "json_shadow.fsh", imgPath);
    assert(imagedJson.imageUsed, "std image should attach for json_shadow.fsh");
    assert(
      imagedJson.ir === freshJson.ir,
      `LLVM IR mismatch for json_shadow.fsh (fresh=${freshJson.ir.length} chars, imaged=${imagedJson.ir.length} chars)`,
    );
    assert(
      imagedJson.parses < freshJson.parses,
      `expected fewer std parses with std image for json_shadow.fsh (imaged=${imagedJson.parses}, fresh=${freshJson.parses})`,
    );
  } finally {
    removed(dir);
  }
});

test("checking with a loaded StdCheckImage produces identical diagnostics", () => {
  const dir = scratch("fish-std-image-diag-");
  try {
    const imgPath = join(dir, "std.fshimg");
    try {
      const built = buildStdCheckImage();
      const bytes = encodeStdCheckImage(built);
      writeFileBytes(imgPath, bytes);
    } catch (e) {
      assert(false, `failed to prepare std image: ${e.message}`);
    }

    const badProgram = `function bad(x: i64): string {
  return x;
}
function main(): void {
  console.log(bad(1));
}
`;
    const freshDiag = checkDiagnostic(badProgram, undefined);
    const imagedDiag = checkDiagnostic(badProgram, imgPath);
    assert(
      freshDiag.code === imagedDiag.code &&
        freshDiag.message === imagedDiag.message &&
        freshDiag.start === imagedDiag.start &&
        freshDiag.end === imagedDiag.end,
      `diagnostic mismatch: fresh=${freshDiag.code}:${freshDiag.message} vs imaged=${imagedDiag.code}:${imagedDiag.message}`,
    );
  } finally {
    removed(dir);
  }
});
