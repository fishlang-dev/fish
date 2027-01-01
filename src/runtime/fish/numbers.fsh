// C-ABI runtime unit for number parsing, shortest round-trip float printing,
// formatted float/integer conversion, float16 conversion, and template-literal
// numeric matching. Exports only the exact `fsh_rt_*` C-ABI symbols matching
// `src/runtime/numbers.c`.

import {
  f16Round,
  f16ToF64,
  f64ToF16,
  formatExponentialFish,
  formatF32Fish,
  formatF32SignedFish,
  formatFixedFish,
  formatFloatFish,
  formatFloatSignedFish,
  formatI128Fish,
  formatIntRadixFish,
  formatIntToFixedFish,
  formatPrecisionFish,
  formatRadixFish,
  formatU128Fish,
  parseFloatBytes,
  parseIntI64Bytes,
  parseNumberBytes,
  strFitsTemplateBytes,
} from "./numbers_core.fsh";

declare function fsh_rt_str_from_cstring(c: Ptr<u8>): MutPtr<u8>;

// Decodes a runtime `fsh_str *` (either tagged small string or heap block) into its raw bytes.
function readFshStrBytes(s: Ptr<u8>): u8[] {
  if (unsafe { s.isNull() }) return [];
  const word = unsafe { (ptrOf(s) as Ptr<u64>).read() };
  if ((word & 1) !== 0) {
    const len = ((word >> 1) & 7) as usize;
    let out: u8[] = [];
    for (let i: usize = 0; i < len; i++) {
      out.push(((word >> (8 * ((i as u64) + 1))) & 0xff) as u8);
    }
    return out;
  }
  const len = unsafe { (s as Ptr<i64>).offset(1).read() };
  if (len <= 0) return [];
  const bytesPtr = unsafe { (s as Ptr<Ptr<u8>>).offset(2).read() };
  let out: u8[] = [];
  for (let i: i64 = 0; i < len; i++) {
    out.push(unsafe { bytesPtr.offset(i).read() });
  }
  return out;
}

function readCStringBytes(p: Ptr<u8>): u8[] {
  if (unsafe { p.isNull() }) return [];
  let out: u8[] = [];
  let i: i64 = 0;
  while (true) {
    const b = unsafe { p.offset(i).read() };
    if (b === 0) break;
    out.push(b);
    i += 1;
  }
  return out;
}

function makeFshStrFromAscii(text: string): MutPtr<u8> {
  let buf: u8[] = [];
  for (let i: usize = 0; i < text.length; i++) {
    buf.push(text.charCodeAt(i) as u8);
  }
  buf.push(0);
  return unsafe { fsh_rt_str_from_cstring(ptrOf(buf[0])) };
}

function writeCString(out: MutPtr<u8>, text: string): MutPtr<u8> {
  for (let i: usize = 0; i < text.length; i++) {
    unsafe {
      out.offset(i as i64).write(text.charCodeAt(i) as u8);
    }
  }
  unsafe {
    out.offset(text.length as i64).write(0);
  }
  return out;
}

export function fsh_rt_f64_to_f16(x: f64): u16 {
  return f64ToF16(x);
}

export function fsh_rt_f16_to_f64(bits: u16): f64 {
  return f16ToF64(bits);
}

export function fsh_rt_f16round(x: f64): f64 {
  return f16Round(x);
}

export function fsh_rt_parse_int(
  s: Ptr<u8>,
  radix: i64,
  out: MutPtr<i64>,
): i32 {
  const bytes = readFshStrBytes(s);
  const res = parseIntI64Bytes(bytes, radix);
  if (!res.ok) return 0;
  unsafe {
    out.write(res.value);
  }
  return 1;
}

export function fsh_rt_parse_float(s: Ptr<u8>, out: MutPtr<f64>): i32 {
  const bytes = readFshStrBytes(s);
  const res = parseFloatBytes(bytes);
  if (!res.ok) return 0;
  unsafe {
    out.write(res.value);
  }
  return 1;
}

export function fsh_rt_parse_number(s: Ptr<u8>, out: MutPtr<f64>): i32 {
  const bytes = readFshStrBytes(s);
  const res = parseNumberBytes(bytes);
  if (!res.ok) return 0;
  unsafe {
    out.write(res.value);
  }
  return 1;
}

export function fsh_rt_str_fits(s: Ptr<u8>, typeDesc: Ptr<u8>): i32 {
  const sBytes = readFshStrBytes(s);
  const tBytes = readCStringBytes(typeDesc);
  return strFitsTemplateBytes(sBytes, tBytes) ? 1 : 0;
}

export function fsh_rt_format_f64(x: f64, out: MutPtr<u8>): MutPtr<u8> {
  return writeCString(out, formatFloatSignedFish(x));
}

export function fsh_rt_format_f32(x: f32, out: MutPtr<u8>): MutPtr<u8> {
  return writeCString(out, formatF32SignedFish(x));
}

export function fsh_rt_str_from_f64(x: f64): MutPtr<u8> {
  return makeFshStrFromAscii(formatFloatFish(x));
}

export function fsh_rt_str_from_f32(x: f32): MutPtr<u8> {
  return makeFshStrFromAscii(formatF32Fish(x));
}

export function fsh_rt_to_fixed(x: f64, f: i64): MutPtr<u8> {
  return makeFshStrFromAscii(formatFixedFish(x, f));
}

export function fsh_rt_int_to_fixed(
  v: i128,
  isSigned: i32,
  f: i64,
): MutPtr<u8> {
  return makeFshStrFromAscii(formatIntToFixedFish(v, isSigned !== 0, f));
}

export function fsh_rt_to_exponential(x: f64, f: i64): MutPtr<u8> {
  return makeFshStrFromAscii(formatExponentialFish(x, f));
}

export function fsh_rt_to_precision(x: f64, p: i64): MutPtr<u8> {
  return makeFshStrFromAscii(formatPrecisionFish(x, p));
}

export function fsh_rt_int_radix(
  v: i128,
  isSigned: i32,
  radix: i64,
): MutPtr<u8> {
  return makeFshStrFromAscii(formatIntRadixFish(v, isSigned !== 0, radix));
}

export function fsh_rt_float_radix(
  x: f64,
  single: i32,
  radix: i64,
): MutPtr<u8> {
  return makeFshStrFromAscii(formatRadixFish(x, single !== 0, radix));
}

export function fsh_rt_format_i128(v: i128, out: MutPtr<u8>): MutPtr<u8> {
  return writeCString(out, formatI128Fish(v));
}

export function fsh_rt_format_u128(v: u128, out: MutPtr<u8>): MutPtr<u8> {
  return writeCString(out, formatU128Fish(v));
}

export function fsh_rt_str_from_i128(v: i128): MutPtr<u8> {
  return makeFshStrFromAscii(formatI128Fish(v));
}

export function fsh_rt_str_from_u128(v: u128): MutPtr<u8> {
  return makeFshStrFromAscii(formatU128Fish(v));
}
