// C-ABI Fish runtime unit for Unicode normalization and UAX #29 extended grapheme clusters.
// Exports only the two symbols matching src/runtime/unicode.c so it compiles cleanly as a
// standalone runtime object (`--lib --runtime-unit-obj --emit-obj`).
import {
  graphemeBoundariesPointsFish,
  normalizeCodePointsFish,
} from "./unicode_core.fsh";

// Runtime allocation, string, and array helpers imported from the core runtime.
declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_str_points(s: MutPtr<u8>, n: MutPtr<i64>): MutPtr<u32>;
declare function fsh_rt_str_from_points(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8>;
declare function fsh_rt_array_reserve(a: MutPtr<u8>, size: i64): void;

// String.prototype.normalize in the form the runtime has already validated (0..3).
export function fsh_uni_normalize(s: MutPtr<u8>, form: i32): MutPtr<u8> {
  let n: i64 = 0;
  const rawIn = unsafe { fsh_rt_str_points(s, mutPtrOf(n)) };
  let points: u32[] = [];
  let isAscii = true;
  for (let i: i64 = 0; i < n; i++) {
    const cp = unsafe { rawIn.offset(i).read() };
    if (cp >= 0x80) isAscii = false;
    points.push(cp);
  }
  let emptyWhere: u8 = 0;
  if (isAscii) {
    const made = unsafe {
      fsh_rt_str_from_points(rawIn as Ptr<u32>, n, ptrOf(emptyWhere))
    };
    unsafe {
      fsh_rt_free(rawIn as MutPtr<u8>);
    }
    return made;
  }
  const out = normalizeCodePointsFish(points, form);
  const outLen = out.length as i64;
  let rawOut: MutPtr<u32> = unsafe { nullPtr<u32>() };
  if (outLen > 0) {
    rawOut = unsafe { fsh_rt_alloc(outLen * 4) as MutPtr<u32> };
    for (let i: i64 = 0; i < outLen; i++) {
      unsafe {
        rawOut.offset(i).write(out[i as usize]!);
      }
    }
  }
  const made = unsafe {
    fsh_rt_str_from_points(rawOut as Ptr<u32>, outLen, ptrOf(emptyWhere))
  };
  unsafe {
    if (outLen > 0) fsh_rt_free(rawOut as MutPtr<u8>);
    fsh_rt_free(rawIn as MutPtr<u8>);
  }
  return made;
}

// graphemes(): writes the string's extended grapheme clusters as fsh_str* elements into `out`.
export function fsh_uni_graphemes(out: MutPtr<u8>, s: MutPtr<u8>): void {
  const fields = unsafe { out as MutPtr<i64> };
  unsafe {
    fields.offset(0).write(0);
    fields.offset(1).write(0);
    fields.offset(2).write(0);
  }
  let n: i64 = 0;
  const rawPoints = unsafe { fsh_rt_str_points(s, mutPtrOf(n)) };
  let points: u32[] = [];
  for (let i: i64 = 0; i < n; i++) {
    points.push(unsafe { rawPoints.offset(i).read() });
  }
  const starts = graphemeBoundariesPointsFish(points);
  const k = starts.length;
  const elemSize = sizeOf<MutPtr<u8>>() as i64;
  const nullWhere = unsafe { nullPtr<u8>() as Ptr<u8> };
  for (let i: usize = 0; i < k; i++) {
    const start = starts[i]! as i64;
    const end = i + 1 < k ? (starts[i + 1]! as i64) : n;
    unsafe {
      fsh_rt_array_reserve(out, elemSize);
      const dataPtr = (out as MutPtr<MutPtr<u8>>).offset(0).read() as MutPtr<
        MutPtr<u8>
      >;
      const len = fields.offset(1).read();
      const cluster = fsh_rt_str_from_points(
        rawPoints.offset(start) as Ptr<u32>,
        end - start,
        nullWhere,
      );
      dataPtr.offset(len).write(cluster);
      fields.offset(1).write(len + 1);
    }
  }
  unsafe {
    fsh_rt_free(rawPoints as MutPtr<u8>);
  }
}
