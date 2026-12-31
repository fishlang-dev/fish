// End-to-end tests for std:qr compiled via src/ and executed under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-std-qr-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    same(err, "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code: ${ran.status ?? -1}`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test(
  "std:qr encoding, ISO/IEC 18004 structure, round-trip verification, SVG, PNG, terminal, and errors",
  () => {
    const src = `
import { TotpError, totpUri } from "std:auth";
import { formatOf, Image, ImageError } from "std:image";
import {
  encode,
  QrCode,
  QrError,
  toPng,
  toSvg,
  toTerminal,
  type QrLevel,
} from "std:qr";

function gfMul(x: i64, y: i64): i64 {
  let z: i64 = 0;
  for (let i: i64 = 7; i >= 0; i--) {
    z = (z << 1) ^ ((z >> 7) * 0x11d);
    z ^= ((y >> i) & 1) * x;
  }
  return z;
}

function bchFormat(data: i64): i64 {
  let rem = data;
  for (let i: i64 = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
  return ((data << 10) | rem) ^ 0x5412;
}

function bchVersion(v: i64): i64 {
  let rem = v;
  for (let i: i64 = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1f25);
  return (v << 12) | rem;
}

function expectedFormatLevel(level: QrLevel): i64 {
  if (level === "L") return 1;
  if (level === "M") return 0;
  if (level === "Q") return 3;
  return 2;
}

function checkFinder(qr: Ref<QrCode>, ox: i64, oy: i64): void {
  for (let dy: i64 = 0; dy < 7; dy++) {
    for (let dx: i64 = 0; dx < 7; dx++) {
      const border = dx === 0 || dx === 6 || dy === 0 || dy === 6;
      const center = dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4;
      const want = border || center;
      assert(
        qr.get(ox + dx, oy + dy) === want,
        "finder mismatch at (" + String(ox + dx) + "," + String(oy + dy) + ")",
      );
    }
  }
}

function checkStructure(qr: Ref<QrCode>): i64 {
  const s = qr.size;
  assert(s === qr.version * 4 + 17, "size formula");
  assert((qr.modules.length as i64) === s * s, "modules length");

  // 3 finder patterns
  checkFinder(qr, 0, 0);
  checkFinder(qr, s - 7, 0);
  checkFinder(qr, 0, s - 7);

  // Separators around finders
  for (let i: i64 = 0; i < 8; i++) {
    assert(!qr.get(7, i), "top-left vertical separator");
    assert(!qr.get(i, 7), "top-left horizontal separator");
    assert(!qr.get(s - 8, i), "top-right vertical separator");
    assert(!qr.get(s - 8 + i, 7), "top-right horizontal separator");
    assert(!qr.get(7, s - 8 + i), "bottom-left vertical separator");
    assert(!qr.get(i, s - 8), "bottom-left horizontal separator");
  }

  // Timing patterns
  for (let i: i64 = 8; i < s - 8; i++) {
    const want = (i & 1) === 0;
    assert(qr.get(i, 6) === want, "horizontal timing at " + String(i));
    assert(qr.get(6, i) === want, "vertical timing at " + String(i));
  }

  // Fixed dark module
  assert(qr.get(8, s - 8), "fixed dark module");

  // Format info: read both copies and verify BCH + EC level
  let f1: i64 = 0;
  for (let i: i64 = 0; i <= 5; i++) if (qr.get(8, i)) f1 |= 1 << i;
  if (qr.get(8, 7)) f1 |= 1 << 6;
  if (qr.get(8, 8)) f1 |= 1 << 7;
  if (qr.get(7, 8)) f1 |= 1 << 8;
  for (let i: i64 = 9; i < 15; i++) if (qr.get(14 - i, 8)) f1 |= 1 << i;

  let f2: i64 = 0;
  for (let i: i64 = 0; i < 8; i++) if (qr.get(s - 1 - i, 8)) f2 |= 1 << i;
  for (let i: i64 = 8; i < 15; i++) if (qr.get(8, s - 15 + i)) f2 |= 1 << i;

  assert(f1 === f2, "format info copies match");
  const unmasked = f1 ^ 0x5412;
  const data5 = unmasked >> 10;
  assert(f1 === bchFormat(data5), "format info BCH valid");
  assert((data5 >> 3) === expectedFormatLevel(qr.level), "format level matches");

  // Version info for version >= 7
  if (qr.version >= 7) {
    const wantV = bchVersion(qr.version);
    let v1: i64 = 0;
    let v2: i64 = 0;
    for (let i: i64 = 0; i < 18; i++) {
      const a = s - 11 + (i % 3);
      const b = i / 3;
      if (qr.get(a, b)) v1 |= 1 << i;
      if (qr.get(b, a)) v2 |= 1 << i;
    }
    assert(v1 === wantV && v2 === wantV, "version info BCH valid");
  }

  return data5 & 7;
}

function maskBit(mask: i64, x: i64, y: i64): boolean {
  if (mask === 0) return ((x + y) & 1) === 0;
  if (mask === 1) return (y & 1) === 0;
  if (mask === 2) return x % 3 === 0;
  if (mask === 3) return (x + y) % 3 === 0;
  if (mask === 4) return ((y / 2 + x / 3) & 1) === 0;
  if (mask === 5) return (x * y) % 2 + (x * y) % 3 === 0;
  if (mask === 6) return (((x * y) % 2 + (x * y) % 3) & 1) === 0;
  return (((x + y) % 2 + (x * y) % 3) & 1) === 0;
}

// Independently decode a single-block Version 1 QR code and check RS syndromes + Byte payload.
function verifyVersion1Decode(qr: Ref<QrCode>, expectedText: string, ecLen: i64): void {
  assert(qr.version === 1 && qr.size === 21, "expected version 1");
  const mask = checkStructure(qr);
  const s = qr.size;

  // Build function-module mask for version 1
  let isFunc: u8[] = new Array(s * s).fill(0 as u8);
  for (let i: i64 = 0; i < s; i++) {
    isFunc[(6 * s + i) as usize] = 1 as u8;
    isFunc[(i * s + 6) as usize] = 1 as u8;
  }
  for (let y: i64 = 0; y < 9; y++) {
    for (let x: i64 = 0; x < 9; x++) isFunc[(y * s + x) as usize] = 1 as u8;
  }
  for (let y: i64 = 0; y < 9; y++) {
    for (let x: i64 = s - 8; x < s; x++) isFunc[(y * s + x) as usize] = 1 as u8;
  }
  for (let y: i64 = s - 8; y < s; y++) {
    for (let x: i64 = 0; x < 9; x++) isFunc[(y * s + x) as usize] = 1 as u8;
  }

  // Read 26 codewords in zigzag order, unmasking data modules
  let codewords: u8[] = new Array(26).fill(0 as u8);
  let bitIdx: i64 = 0;
  for (let right = s - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let vert: i64 = 0; vert < s; vert++) {
      for (let j: i64 = 0; j < 2; j++) {
        const x = right - j;
        const upward = ((right + 1) & 2) === 0;
        const y = upward ? s - 1 - vert : vert;
        if (isFunc[(y * s + x) as usize]! === 0 && bitIdx < 26 * 8) {
          let bit: i64 = qr.get(x, y) ? 1 : 0;
          if (maskBit(mask, x, y)) bit ^= 1;
          if (bit !== 0) {
            const bIdx = (bitIdx >> 3) as usize;
            codewords[bIdx] = ((codewords[bIdx]! as i64) | (1 << (7 - (bitIdx & 7)))) as u8;
          }
          bitIdx += 1;
        }
      }
    }
  }
  assert(bitIdx === 208, "version 1 bit count");

  // Verify Reed-Solomon syndromes S_0 .. S_(ecLen-1) are all 0
  let root: i64 = 1;
  for (let k: i64 = 0; k < ecLen; k++) {
    let evalVal: i64 = 0;
    for (let i: i64 = 0; i < 26; i++) {
      evalVal = gfMul(evalVal, root) ^ (codewords[i as usize]! as i64);
    }
    assert(evalVal === 0, "RS syndrome " + String(k) + " must be 0");
    root = gfMul(root, 2);
  }

  // Decode Byte mode payload
  const mode = (codewords[0]! as i64) >> 4;
  assert(mode === 4, "Byte mode indicator 0100");
  const len = (((codewords[0]! as i64) & 0x0f) << 4) | ((codewords[1]! as i64) >> 4);
  let out: u8[] = new Array(len).fill(0 as u8);
  for (let i: i64 = 0; i < len; i++) {
    const hi = ((codewords[(i + 1) as usize]! as i64) & 0x0f) << 4;
    const lo = (codewords[(i + 2) as usize]! as i64) >> 4;
    out[i as usize] = (hi | lo) as u8;
  }
  const decoded = new TextDecoder().decode(out);
  assert(decoded === expectedText, "decoded payload mismatch: " + decoded);
}

function main(): void throws QrError | ImageError | TotpError {
  // 1. Version 1 short text across all 4 EC levels with full RS + payload verification
  verifyVersion1Decode(encode("Hi!", "L"), "Hi!", 7);
  verifyVersion1Decode(encode("Hi!", "M"), "Hi!", 10);
  verifyVersion1Decode(encode("Hi!", "Q"), "Hi!", 13);
  verifyVersion1Decode(encode("Hi!", "H"), "Hi!", 17);

  // Empty string and UTF-8 text in Version 1
  verifyVersion1Decode(encode("", "M"), "", 10);
  verifyVersion1Decode(encode("café🐟", "L"), "café🐟", 7);

  // Out-of-bounds get returns false
  const v1 = encode("hello");
  assert(v1.version === 1 && v1.size === 21 && v1.level === "M", "default level M");
  assert(!v1.get(-1, 0) && !v1.get(0, -1) && !v1.get(21, 0) && !v1.get(0, 21), "oob get");

  // 2. totpUri from std:auth
  const uri = totpUri("JBSWY3DPEHPK3PXP", {
    issuer: "Fish App",
    account: "alice@example.com",
  });
  const totpQr = encode(uri, "M");
  checkStructure(totpQr);
  assert(totpQr.version >= 4 && totpQr.version <= 8, "totpUri version: " + String(totpQr.version));

  // 3. Larger text forcing Version 7+ (version info bits & multiple alignment patterns)
  let bigText = "";
  for (let i: i64 = 0; i < 160; i++) bigText += "A";
  const v7plus = encode(bigText, "M");
  assert(v7plus.version >= 7, "expected version >= 7, got " + String(v7plus.version));
  checkStructure(v7plus);

  // Check center alignment pattern for version 8 (size 49, positions 6, 24, 42) or version 7 (size 45, positions 6, 22, 38)
  const mid = (v7plus.size - 1) / 2;
  assert(v7plus.get(mid, mid), "center alignment center is dark");
  assert(!v7plus.get(mid - 1, mid), "center alignment inner ring is light");
  assert(v7plus.get(mid - 2, mid), "center alignment outer ring is dark");

  // All 4 levels on larger input
  const levels: QrLevel[] = ["L", "M", "Q", "H"];
  for (const lvl of levels) {
    const q = encode(bigText, lvl);
    checkStructure(q);
  }

  // 4. toSvg output validity and attribute escaping
  const svg = toSvg("hello", { level: "M", margin: 4, scale: 2 });
  assert(svg.startsWith('<svg xmlns="http://www.w3.org/2000/svg"'), "svg header");
  assert(svg.includes('viewBox="0 0 29 29"'), "svg viewBox");
  assert(svg.includes('width="58" height="58"'), "svg scaled dimensions");
  assert(svg.includes('<rect width="100%" height="100%" fill="#ffffff"/>'), "svg background rect");
  assert(svg.includes('<path fill="#000000" d="M'), "svg path");
  assert(svg.endsWith("</svg>"), "svg footer");

  const safeSvg = toSvg("hello", { dark: '"><script>', light: "#fff" });
  assert(!safeSvg.includes("<script>"), "svg escapes injection");
  assert(safeSvg.includes("&quot;&gt;&lt;script&gt;"), "svg escaped entities");

  // 5. toPng valid PNG header + decoded via std:image
  const png: Uint8Array = toPng(uri, {
    level: "M",
    margin: 4,
    scale: 3,
    dark: "#112233",
    light: "#ffeeaa",
  });
  assert(
    png.length > 8 &&
      png[0] === 0x89 &&
      png[1] === 0x50 &&
      png[2] === 0x4e &&
      png[3] === 0x47,
    "PNG magic header",
  );
  assert(formatOf(png) === "png", "formatOf png");
  const decodedImg = Image.decode(png);
  const wantDim = (totpQr.size + 8) * 3;
  assert(
    decodedImg.width === wantDim && decodedImg.height === wantDim,
    "PNG dimensions: " + String(decodedImg.width) + "x" + String(decodedImg.height),
  );
  // Top-left pixel is quiet zone (light #ffeeaa)
  assert(
    decodedImg.pixels[0] === 0xff &&
      decodedImg.pixels[1] === 0xee &&
      decodedImg.pixels[2] === 0xaa &&
      decodedImg.pixels[3] === 0xff,
    "PNG quiet zone pixel",
  );
  // Top-left module of finder at (margin*scale, margin*scale) is dark (#112233)
  const fOff = ((4 * 3) * decodedImg.width + 4 * 3) * 4;
  assert(
    decodedImg.pixels[fOff as usize] === 0x11 &&
      decodedImg.pixels[(fOff + 1) as usize] === 0x22 &&
      decodedImg.pixels[(fOff + 2) as usize] === 0x33 &&
      decodedImg.pixels[(fOff + 3) as usize] === 0xff,
    "PNG finder dark pixel",
  );

  // 6. toTerminal compact Unicode half-block output
  const term = toTerminal("hello", { level: "M", margin: 2 });
  const lines = term.split("\\n");
  // Version 1 (21) + 2*2 margin = 25 modules -> ceil(25/2) = 13 lines
  assert(lines.length === 13, "terminal line count: " + String(lines.length));
  // First line is top quiet zone (2 rows of light modules = all spaces)
  assert(lines[0] === "                         ", "terminal top quiet zone");
  // Check Unicode half-block characters are present
  assert(
    term.includes("\\u{2588}") &&
      (term.includes("\\u{2580}") || term.includes("\\u{2584}")),
    "terminal uses half-block characters",
  );

  // 7. Error handling: oversized payload and invalid options
  let tooBig = "";
  for (let i: i64 = 0; i < 3000; i++) tooBig += "x";
  let caughtOversize = false;
  try {
    encode(tooBig, "L");
  } catch (e) {
    if (e instanceof QrError) caughtOversize = true;
  }
  assert(caughtOversize, "oversized payload throws QrError");

  let tooBigH = "";
  for (let i: i64 = 0; i < 1274; i++) tooBigH += "y";
  let caughtOversizeH = false;
  try {
    encode(tooBigH, "H");
  } catch (e) {
    if (e instanceof QrError) caughtOversizeH = true;
  }
  assert(caughtOversizeH, "oversized H payload throws QrError");

  let caughtScale = false;
  try {
    toSvg("hi", { scale: 0 });
  } catch (e) {
    if (e instanceof QrError) caughtScale = true;
  }
  assert(caughtScale, "scale <= 0 throws QrError");

  let caughtMargin = false;
  try {
    toPng("hi", { margin: -1 });
  } catch (e) {
    if (e instanceof QrError) caughtMargin = true;
  }
  assert(caughtMargin, "margin < 0 throws QrError");

  let caughtTermMargin = false;
  try {
    toTerminal("hi", { margin: -2 });
  } catch (e) {
    if (e instanceof QrError) caughtTermMargin = true;
  }
  assert(caughtTermMargin, "terminal margin < 0 throws QrError");

  let caughtBadColor = false;
  try {
    toPng("hi", { dark: "not-a-color" });
  } catch (e) {
    if (e instanceof QrError) caughtBadColor = true;
  }
  assert(caughtBadColor, "invalid PNG color throws QrError");

  let caughtEmptyColor = false;
  try {
    toSvg("hi", { dark: "" });
  } catch (e) {
    if (e instanceof QrError) caughtEmptyColor = true;
  }
  assert(caughtEmptyColor, "empty SVG color throws QrError");

  // Upper-bound checks on margin and scale across all renderers (including i64 max overflow guard)
  const badMargins: i64[] = [257, 9223372036854775807];
  for (const m of badMargins) {
    let svgErr = false;
    try {
      toSvg("hi", { margin: m });
    } catch (e) {
      if (e instanceof QrError) svgErr = true;
    }
    assert(svgErr, "toSvg margin > MAX_MARGIN throws QrError: " + String(m));

    let pngErr = false;
    try {
      toPng("hi", { margin: m });
    } catch (e) {
      if (e instanceof QrError) pngErr = true;
    }
    assert(pngErr, "toPng margin > MAX_MARGIN throws QrError: " + String(m));

    let termErr = false;
    try {
      toTerminal("hi", { margin: m });
    } catch (e) {
      if (e instanceof QrError) termErr = true;
    }
    assert(termErr, "toTerminal margin > MAX_MARGIN throws QrError: " + String(m));
  }

  const badScales: i64[] = [1025, 9223372036854775807];
  for (const sc of badScales) {
    let svgErr = false;
    try {
      toSvg("hi", { scale: sc });
    } catch (e) {
      if (e instanceof QrError) svgErr = true;
    }
    assert(svgErr, "toSvg scale > MAX_SCALE throws QrError: " + String(sc));

    let pngErr = false;
    try {
      toPng("hi", { scale: sc });
    } catch (e) {
      if (e instanceof QrError) pngErr = true;
    }
    assert(pngErr, "toPng scale > MAX_SCALE throws QrError: " + String(sc));

    let termErr = false;
    try {
      toTerminal("hi", { scale: sc });
    } catch (e) {
      if (e instanceof QrError) termErr = true;
    }
    assert(termErr, "toTerminal scale > MAX_SCALE throws QrError: " + String(sc));
  }

  console.log("ALL_QR_OK");
}
`;
    const out = runCompiled("std_qr_e2e", src);
    same(out.trim(), "ALL_QR_OK", "std_qr_e2e stdout");
  },
  { timeout: 180_000 },
);
