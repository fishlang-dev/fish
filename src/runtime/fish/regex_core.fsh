// Regex virtual machine in Fish, matching src/runtime/regex.c.
// Patterns without backreferences or lookaround run on a Pike VM in linear time
// O(n * m) over UTF-16 code units; patterns with backreferences or lookaround
// run on a backtracking VM over the same bytecode emitted by src/regex.fsh.

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_array_alloc(bytes: i64): MutPtr<u8>;
declare function fsh_rt_str_slice(
  s: MutPtr<u8>,
  start: i64,
  end: i64,
  ended: i32,
): MutPtr<u8>;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;
declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;

// Bytecode opcodes emitted by src/regex.fsh.
export const RX_MATCH: i32 = 0;
export const RX_CHAR: i32 = 1;
export const RX_ANY: i32 = 2;
export const RX_ANY_ALL: i32 = 3;
export const RX_SET: i32 = 4;
export const RX_SPLIT: i32 = 5;
export const RX_JUMP: i32 = 6;
export const RX_SAVE: i32 = 7;
export const RX_ASSERT: i32 = 8;
export const RX_RESET: i32 = 9;
export const RX_MARK: i32 = 10;
export const RX_CHECK: i32 = 11;
export const RX_BACKREF: i32 = 12;
export const RX_LOOK: i32 = 13;
export const RX_LOOK_END: i32 = 14;

export const RX_BACKWARD: i32 = 32;
export const RX_HEADER: i32 = 4;

// Program header flag bits (code[2]).
export const RX_FLAG_UNICODE: i32 = 1;
export const RX_FLAG_STICKY: i32 = 2;
export const RX_FLAG_BACKTRACKS: i32 = 4;
export const RX_FLAG_FOLDS: i32 = 8;
export const RX_FLAG_NAMED: i32 = 16;
export const RX_FLAG_GLOBAL: i32 = 32;

// C-compatible layout matching `struct fsh_str` in src/runtime/prelude.c (used for sizeOf).
@c
class RxFshStr {
  count: i64 = 0;
  length: i64 = 0;
  bytes: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  base: MutPtr<u8> = unsafe { nullPtr<u8>() };
  units: i64 = -1;
  crumbs: MutPtr<i64> = unsafe { nullPtr<i64>() };
  capacity: i64 = 0;
}

// C-compatible layout matching `struct fsh_array` (used for sizeOf).
@c
class RxFshArray {
  data: MutPtr<u8> = unsafe { nullPtr<u8>() };
  length: i64 = 0;
  capacity: i64 = 0;
}

// Internal RxScratch layout: 8 slots of 8 bytes each (64 bytes total).
// 0: work (MutPtr<i64>), 1: marks (MutPtr<i64>), 2: stamp (i64),
// 3: pcs0 (MutPtr<i32>), 4: pcs1 (MutPtr<i32>),
// 5: slots0 (MutPtr<i64>), 6: slots1 (MutPtr<i64>), 7: start (MutPtr<i64>).
const SCRATCH_BYTES: i64 = 64;
const SCRATCH_WORK: i64 = 0;
const SCRATCH_MARKS: i64 = 8;
const SCRATCH_STAMP: i64 = 16;
const SCRATCH_PCS0: i64 = 24;
const SCRATCH_PCS1: i64 = 32;
const SCRATCH_SLOTS0: i64 = 40;
const SCRATCH_SLOTS1: i64 = 48;
const SCRATCH_START: i64 = 56;

// Internal RxStack layout: 3 slots of 8 bytes each (24 bytes total).
// 0: at (MutPtr<i64>), 1: count (i64), 2: room (i64).
const STACK_AT: i64 = 0;
const STACK_COUNT: i64 = 8;
const STACK_ROOM: i64 = 16;

// Internal RxIter layout: 15 slots of 8 bytes each (120 bytes total).
const ITER_BYTES: i64 = 120;
const ITER_CODE: i64 = 0;
const ITER_IN_UNITS: i64 = 8;
const ITER_N: i64 = 16;
const ITER_UNICODE: i64 = 24;
const ITER_SLOTS: i64 = 32;
const ITER_SCRATCH: i64 = 40;
const ITER_STR: i64 = 48;
const ITER_OUT: i64 = 56;
const ITER_AT: i64 = 64;
const ITER_LAST: i64 = 72;
const ITER_GLOBAL: i64 = 80;
const ITER_DONE: i64 = 88;
const ITER_BUILT: i64 = 96;
const ITER_LENGTH: i64 = 104;
const ITER_ROOM: i64 = 112;

// View of an opened fsh_str*.
type OpenedStr = {
  ptr: Ptr<u8>;
  length: i64;
};

function rxSmallMax(): i64 {
  return (sizeOf<MutPtr<u8>>() as i64) - 1;
}

function rxPtrWidth(): i64 {
  return sizeOf<MutPtr<u8>>() as i64;
}

function rxStrHeaderSize(): i64 {
  return sizeOf<RxFshStr>() as i64;
}

function rxArrOffLength(): i64 {
  return (sizeOf<RxFshArray>() as i64) - 16;
}

function rxArrOffCapacity(): i64 {
  return (sizeOf<RxFshArray>() as i64) - 8;
}

function rxReadI64(base: MutPtr<u8>, off: i64): i64 {
  return unsafe { (base.offset(off) as Ptr<i64>).read() };
}

function rxWriteI64(base: MutPtr<u8>, off: i64, val: i64): void {
  unsafe {
    (base.offset(off) as MutPtr<i64>).write(val);
  }
}

function rxReadPtr(base: MutPtr<u8>, off: i64): MutPtr<u8> {
  return unsafe { (base.offset(off) as Ptr<MutPtr<u8>>).read() };
}

function rxWritePtr(base: MutPtr<u8>, off: i64, val: MutPtr<u8>): void {
  unsafe {
    (base.offset(off) as MutPtr<MutPtr<u8>>).write(val);
  }
}

function rxStrPtrWord(s: Ptr<u8>): u64 {
  const p = s;
  if (sizeOf<Ptr<u8>>() === 4) {
    return unsafe { (ptrOf(p) as Ptr<u32>).read() } as u64;
  }
  return unsafe { (ptrOf(p) as Ptr<u64>).read() };
}

function rxWordToStrPtr(w: u64): MutPtr<u8> {
  if (sizeOf<MutPtr<u8>>() === 4) {
    const w32 = w as u32;
    return unsafe { (ptrOf(w32) as Ptr<MutPtr<u8>>).read() };
  }
  const w64 = w;
  return unsafe { (ptrOf(w64) as Ptr<MutPtr<u8>>).read() };
}

function rxOpenStr(s: Ptr<u8>, smallBuf: MutPtr<u8>): OpenedStr {
  if (unsafe { s.isNull() }) {
    return {
      ptr: unsafe { nullPtr<u8>() as Ptr<u8> },
      length: 0,
    };
  }
  const w = rxStrPtrWord(s);
  if ((w & 1) !== 0) {
    const len = ((w >> 1) & 7) as i64;
    for (let i: i64 = 0; i < len; i++) {
      const b = ((w >> (8 * ((i as u64) + 1))) & 0xff) as u8;
      unsafe {
        smallBuf.offset(i).write(b);
      }
    }
    return {
      ptr: unsafe { smallBuf as Ptr<u8> },
      length: len,
    };
  }
  const length = unsafe { (s.offset(8) as Ptr<i64>).read() };
  const bytes = unsafe { (s.offset(16) as Ptr<Ptr<u8>>).read() };
  return { ptr: bytes, length };
}

function rxStrOf(bytes: Ptr<u8>, length: i64): MutPtr<u8> {
  if (length <= 0) return rxWordToStrPtr(1);
  if (length <= rxSmallMax()) {
    let w: u64 = 1 | ((length as u64) << 1);
    for (let i: i64 = 0; i < length; i++) {
      const b = unsafe { bytes.offset(i).read() } as u64;
      w = w | (b << (8 * ((i as u64) + 1)));
    }
    return rxWordToStrPtr(w);
  }
  const hdr = rxStrHeaderSize();
  const s = unsafe { fsh_rt_alloc(hdr + length) };
  const pw = rxPtrWidth();
  const own = unsafe { s.offset(hdr) };
  unsafe {
    (s.offset(0) as MutPtr<i64>).write(1);
    (s.offset(8) as MutPtr<i64>).write(length);
    (s.offset(16) as MutPtr<Ptr<u8>>).write(own as Ptr<u8>);
    (s.offset(16 + pw) as MutPtr<MutPtr<u8>>).write(nullPtr<u8>());
    (s.offset(16 + pw * 2) as MutPtr<i64>).write(-1);
    (s.offset(24 + pw * 2) as MutPtr<MutPtr<i64>>).write(nullPtr<i64>());
    (s.offset(hdr - 8) as MutPtr<i64>).write(length);
    memcpy(own, bytes, length as usize);
  }
  return s;
}

function rxSafeMemcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: i64): void {
  if (n > 0) {
    unsafe {
      memcpy(dst, src, n as usize);
    }
  }
}

function rxIsLine(c: u32): boolean {
  return c === 10 || c === 13 || c === 0x2028 || c === 0x2029;
}

// Reads the character at pos and packs (width << 32) | codePoint.
// A surrogate pair is read as one code point when unicode != 0.
function rxAt(inUnits: Ptr<u16>, n: i64, unicode: i32, pos: i64): u64 {
  const c = unsafe { inUnits.offset(pos).read() } as u32;
  if (unicode !== 0 && c >= 0xd800 && c <= 0xdbff && pos + 1 < n) {
    const low = unsafe { inUnits.offset(pos + 1).read() } as u32;
    if (low >= 0xdc00 && low <= 0xdfff) {
      const cp = 0x10000 + ((c - 0xd800) << 10) + (low - 0xdc00);
      return ((2 as u64) << 32) | (cp as u64);
    }
  }
  return ((1 as u64) << 32) | (c as u64);
}

// Reads the character ending at pos (inside a lookbehind) and packs (width << 32) | codePoint.
function rxBefore(inUnits: Ptr<u16>, unicode: i32, pos: i64): u64 {
  const c = unsafe { inUnits.offset(pos - 1).read() } as u32;
  if (unicode !== 0 && c >= 0xdc00 && c <= 0xdfff && pos >= 2) {
    const high = unsafe { inUnits.offset(pos - 2).read() } as u32;
    if (high >= 0xd800 && high <= 0xdbff) {
      const cp = 0x10000 + ((high - 0xd800) << 10) + (c - 0xdc00);
      return ((2 as u64) << 32) | (cp as u64);
    }
  }
  return ((1 as u64) << 32) | (c as u64);
}

function rxInSet(code: Ptr<i32>, rangesOff: i64, count: i32, c: u32): boolean {
  let lo: i32 = 0;
  let hi: i32 = count - 1;
  while (lo <= hi) {
    const mid: i32 = (lo + hi) >> 1;
    const base = rangesOff + (mid as i64) * 2;
    const start = unsafe { code.offset(base).read() } as u32;
    const end = unsafe { code.offset(base + 1).read() } as u32;
    if (c < start) hi = mid - 1;
    else if (c > end) lo = mid + 1;
    else return true;
  }
  return false;
}

function rxIsWord(inUnits: Ptr<u16>, n: i64, pos: i64, folds: i32): boolean {
  if (pos < 0 || pos >= n) return false;
  const c = unsafe { inUnits.offset(pos).read() } as u32;
  return (
    (c >= 48 && c <= 57) ||
    (c >= 65 && c <= 90) ||
    (c >= 97 && c <= 122) ||
    c === 95 ||
    (folds !== 0 && (c === 0x17f || c === 0x212a))
  );
}

function rxAssert(
  code: Ptr<i32>,
  inUnits: Ptr<u16>,
  n: i64,
  pc: i64,
  pos: i64,
): boolean {
  const which = unsafe { code.offset(pc + 1).read() };
  if (which === 0) {
    if (pos === 0) return true;
    const multi = unsafe { code.offset(pc + 2).read() };
    if (multi === 0) return false;
    return rxIsLine(unsafe { inUnits.offset(pos - 1).read() } as u32);
  }
  if (which === 1) {
    if (pos === n) return true;
    const multi = unsafe { code.offset(pc + 2).read() };
    if (multi === 0) return false;
    return rxIsLine(unsafe { inUnits.offset(pos).read() } as u32);
  }
  const folds = unsafe { code.offset(pc + 3).read() };
  const before = rxIsWord(inUnits, n, pos - 1, folds);
  const after = rxIsWord(inUnits, n, pos, folds);
  if (which === 2) return before !== after;
  return before === after;
}

// How many 32-bit words the instruction at pc occupies.
function rxSize(code: Ptr<i32>, pc: i64): i32 {
  const op = unsafe { code.offset(pc).read() } & ~RX_BACKWARD;
  if (
    op === RX_MATCH ||
    op === RX_ANY ||
    op === RX_ANY_ALL ||
    op === RX_LOOK_END
  ) {
    return 1;
  }
  if (
    op === RX_CHAR ||
    op === RX_JUMP ||
    op === RX_SAVE ||
    op === RX_MARK ||
    op === RX_CHECK
  ) {
    return 2;
  }
  if (op === RX_SPLIT || op === RX_RESET || op === RX_LOOK) {
    return 3;
  }
  if (op === RX_ASSERT) {
    return 4;
  }
  if (op === RX_SET) {
    return 2 + unsafe { code.offset(pc + 1).read() } * 2;
  }
  return 3 + unsafe { code.offset(pc + 2).read() };
}

// Whether a one-character instruction at pc accepts code point c.
function rxTakes(code: Ptr<i32>, pc: i64, c: u32): boolean {
  const op = unsafe { code.offset(pc).read() } & ~RX_BACKWARD;
  if (op === RX_CHAR) {
    return c === (unsafe { code.offset(pc + 1).read() } as u32);
  }
  if (op === RX_ANY) {
    return !rxIsLine(c);
  }
  if (op === RX_ANY_ALL) {
    return true;
  }
  const count = unsafe { code.offset(pc + 1).read() };
  return rxInSet(code, pc + 2, count, c);
}

// Writes one work-stack entry (3 x i64: pc, slot, old) at index idx.
function rxWorkSet(
  work: MutPtr<i64>,
  idx: i64,
  pc: i64,
  slot: i64,
  old: i64,
): void {
  const base = idx * 3;
  unsafe {
    work.offset(base).write(pc);
    work.offset(base + 1).write(slot);
    work.offset(base + 2).write(old);
  }
}

// Iterative epsilon-closure for the Pike VM.
function rxAdd(
  code: Ptr<i32>,
  inUnits: Ptr<u16>,
  n: i64,
  totalSlots: i64,
  listPcs: MutPtr<i32>,
  listSlots: MutPtr<i64>,
  listCount: MutPtr<i32>,
  listStamp: i64,
  marks: MutPtr<i64>,
  startPc: i32,
  pos: i64,
  slots: MutPtr<i64>,
  work: MutPtr<i64>,
): void {
  const groups2 = (unsafe { code.offset(0).read() } as i64) * 2;
  rxWorkSet(work, 0, startPc as i64, -1, 0);
  let top: i64 = 1;
  while (top > 0) {
    top--;
    const base = top * 3;
    const wPc = unsafe { work.offset(base).read() };
    const wSlot = unsafe { work.offset(base + 1).read() };
    const wOld = unsafe { work.offset(base + 2).read() };
    if (wSlot >= 0) {
      unsafe {
        slots.offset(wSlot).write(wOld);
      }
      continue;
    }
    const pc = wPc as i32;
    const pc64 = wPc;
    if (unsafe { marks.offset(pc64).read() } === listStamp) continue;
    unsafe {
      marks.offset(pc64).write(listStamp);
    }
    const op = unsafe { code.offset(pc64).read() };
    if (op === RX_JUMP) {
      const target = unsafe { code.offset(pc64 + 1).read() } as i64;
      rxWorkSet(work, top, target, -1, 0);
      top++;
    } else if (op === RX_SPLIT) {
      const second = unsafe { code.offset(pc64 + 2).read() } as i64;
      const first = unsafe { code.offset(pc64 + 1).read() } as i64;
      rxWorkSet(work, top, second, -1, 0);
      rxWorkSet(work, top + 1, first, -1, 0);
      top += 2;
    } else if (op === RX_SAVE || op === RX_MARK) {
      const arg = unsafe { code.offset(pc64 + 1).read() } as i64;
      const k = op === RX_SAVE ? arg : groups2 + arg;
      const old = unsafe { slots.offset(k).read() };
      rxWorkSet(work, top, 0, k, old);
      unsafe {
        slots.offset(k).write(pos);
      }
      rxWorkSet(work, top + 1, pc64 + 2, -1, 0);
      top += 2;
    } else if (op === RX_CHECK) {
      const arg = unsafe { code.offset(pc64 + 1).read() } as i64;
      if (unsafe { slots.offset(groups2 + arg).read() } !== pos) {
        rxWorkSet(work, top, pc64 + 2, -1, 0);
        top++;
      }
    } else if (op === RX_RESET) {
      const from = (unsafe { code.offset(pc64 + 1).read() } as i64) * 2;
      const to = (unsafe { code.offset(pc64 + 2).read() } as i64) * 2;
      for (let k = from; k < to; k++) {
        const old = unsafe { slots.offset(k).read() };
        rxWorkSet(work, top, 0, k, old);
        unsafe {
          slots.offset(k).write(-1);
        }
        top++;
      }
      rxWorkSet(work, top, pc64 + 3, -1, 0);
      top++;
    } else if (op === RX_ASSERT) {
      if (rxAssert(code, inUnits, n, pc64, pos)) {
        rxWorkSet(work, top, pc64 + 4, -1, 0);
        top++;
      }
    } else {
      const idx = unsafe { listCount.read() };
      unsafe {
        listPcs.offset(idx as i64).write(pc);
        rxSafeMemcpy(
          listSlots.offset((idx as i64) * totalSlots) as MutPtr<u8>,
          slots as Ptr<u8>,
          totalSlots * 8,
        );
        listCount.write(idx + 1);
      }
    }
  }
}

function rxScratchOf(
  code: Ptr<i32>,
  totalSlots: i32,
  scratchSlot: MutPtr<MutPtr<u8>>,
): MutPtr<u8> {
  const existing = unsafe { scratchSlot.read() };
  if (!unsafe { existing.isNull() }) return existing;
  const size = unsafe { code.offset(3).read() };
  let count: i32 = 0;
  let room: i64 = 1;
  let pc: i32 = RX_HEADER;
  while (pc < size) {
    const op = unsafe { code.offset(pc as i64).read() };
    if (op === RX_RESET) {
      const from = unsafe { code.offset((pc as i64) + 1).read() } as i64;
      const to = unsafe { code.offset((pc as i64) + 2).read() } as i64;
      room += (to - from) * 2 + 1;
    } else {
      room += 2;
    }
    count++;
    pc += rxSize(code, pc as i64);
  }
  const sc = unsafe { fsh_rt_alloc(SCRATCH_BYTES) };
  const work = unsafe { fsh_rt_alloc(room * 24) };
  const marks = unsafe { fsh_rt_alloc((size as i64) * 8) as MutPtr<i64> };
  for (let k: i64 = 0; k < (size as i64); k++) {
    unsafe {
      marks.offset(k).write(-1);
    }
  }
  const pcs0 = unsafe { fsh_rt_alloc((count as i64) * 4) };
  const pcs1 = unsafe { fsh_rt_alloc((count as i64) * 4) };
  const slotsBytes = (count as i64) * (totalSlots as i64) * 8;
  const slots0 = unsafe { fsh_rt_alloc(slotsBytes) };
  const slots1 = unsafe { fsh_rt_alloc(slotsBytes) };
  const start = unsafe { fsh_rt_alloc((totalSlots as i64) * 8) };
  rxWritePtr(sc, SCRATCH_WORK, work);
  rxWritePtr(sc, SCRATCH_MARKS, unsafe { marks as MutPtr<u8> });
  rxWriteI64(sc, SCRATCH_STAMP, 0);
  rxWritePtr(sc, SCRATCH_PCS0, pcs0);
  rxWritePtr(sc, SCRATCH_PCS1, pcs1);
  rxWritePtr(sc, SCRATCH_SLOTS0, slots0);
  rxWritePtr(sc, SCRATCH_SLOTS1, slots1);
  rxWritePtr(sc, SCRATCH_START, start);
  unsafe {
    scratchSlot.write(sc);
  }
  return sc;
}

function rxFreeScratch(sc: MutPtr<u8>): void {
  if (unsafe { sc.isNull() }) return;
  unsafe {
    fsh_rt_free(rxReadPtr(sc, SCRATCH_PCS0));
    fsh_rt_free(rxReadPtr(sc, SCRATCH_PCS1));
    fsh_rt_free(rxReadPtr(sc, SCRATCH_SLOTS0));
    fsh_rt_free(rxReadPtr(sc, SCRATCH_SLOTS1));
    fsh_rt_free(rxReadPtr(sc, SCRATCH_START));
    fsh_rt_free(rxReadPtr(sc, SCRATCH_MARKS));
    fsh_rt_free(rxReadPtr(sc, SCRATCH_WORK));
    fsh_rt_free(sc);
  }
}

// Pike VM matcher: linear O(n * m) time for all patterns without backreferences or lookaround.
function rxPike(
  code: Ptr<i32>,
  inUnits: Ptr<u16>,
  n: i64,
  unicode: i32,
  totalSlots: i32,
  scratchSlot: MutPtr<MutPtr<u8>>,
  from: i64,
  anchored: i32,
  out: MutPtr<i64>,
): i32 {
  const sc = rxScratchOf(code, totalSlots, scratchSlot);
  const work = unsafe { rxReadPtr(sc, SCRATCH_WORK) as MutPtr<i64> };
  const marks = unsafe { rxReadPtr(sc, SCRATCH_MARKS) as MutPtr<i64> };
  const start = unsafe { rxReadPtr(sc, SCRATCH_START) as MutPtr<i64> };
  const pcs0 = unsafe { rxReadPtr(sc, SCRATCH_PCS0) as MutPtr<i32> };
  const pcs1 = unsafe { rxReadPtr(sc, SCRATCH_PCS1) as MutPtr<i32> };
  const slots0 = unsafe { rxReadPtr(sc, SCRATCH_SLOTS0) as MutPtr<i64> };
  const slots1 = unsafe { rxReadPtr(sc, SCRATCH_SLOTS1) as MutPtr<i64> };
  const totalSlots64 = totalSlots as i64;
  const groupsBytes = (unsafe { code.offset(0).read() } as i64) * 2 * 8;

  let nowIdx: i32 = 0;
  let nowCount: i32 = 0;
  let nextCount: i32 = 0;
  let stamp: i64 = rxReadI64(sc, SCRATCH_STAMP);
  let nowStamp: i64 = stamp;
  stamp++;

  const sticky = anchored !== 0;
  let matched: i32 = 0;
  let pos: i64 = from;

  while (true) {
    const nowPcs = nowIdx === 0 ? pcs0 : pcs1;
    const nowSlots = nowIdx === 0 ? slots0 : slots1;
    const nextPcs = nowIdx === 0 ? pcs1 : pcs0;
    const nextSlots = nowIdx === 0 ? slots1 : slots0;

    if (matched === 0 && (pos === from || !sticky)) {
      for (let k: i64 = 0; k < totalSlots64; k++) {
        unsafe {
          start.offset(k).write(-1);
        }
      }
      rxAdd(
        code,
        inUnits,
        n,
        totalSlots64,
        nowPcs,
        nowSlots,
        unsafe { mutPtrOf(nowCount) },
        nowStamp,
        marks,
        RX_HEADER,
        pos,
        start,
        work,
      );
    }
    if (nowCount === 0 && (matched !== 0 || sticky || pos >= n)) break;

    let width: i64 = 1;
    let c: u32 = 0;
    if (pos < n) {
      const packed = rxAt(inUnits, n, unicode, pos);
      c = (packed & 0xffffffff) as u32;
      width = (packed >> 32) as i64;
    }

    nextCount = 0;
    const nextStamp = stamp;
    stamp++;

    for (let t: i32 = 0; t < nowCount; t++) {
      const pc = unsafe { nowPcs.offset(t as i64).read() };
      const tSlots = unsafe { nowSlots.offset((t as i64) * totalSlots64) };
      const op = unsafe { code.offset(pc as i64).read() };
      if (op === RX_MATCH) {
        matched = 1;
        rxSafeMemcpy(
          unsafe { out as MutPtr<u8> },
          unsafe { tSlots as Ptr<u8> },
          groupsBytes,
        );
        break;
      }
      if (pos < n && rxTakes(code, pc as i64, c)) {
        rxAdd(
          code,
          inUnits,
          n,
          totalSlots64,
          nextPcs,
          nextSlots,
          unsafe { mutPtrOf(nextCount) },
          nextStamp,
          marks,
          pc + rxSize(code, pc as i64),
          pos + width,
          tSlots,
          work,
        );
      }
    }

    nowIdx = 1 - nowIdx;
    nowCount = nextCount;
    nowStamp = nextStamp;
    if (pos >= n) break;
    pos += width;
  }

  rxWriteI64(sc, SCRATCH_STAMP, stamp);
  return matched;
}

function rxPush(s: MutPtr<u8>, pc: i64, pos: i64, slot: i64): void {
  let at = unsafe { rxReadPtr(s, STACK_AT) as MutPtr<i64> };
  const count = rxReadI64(s, STACK_COUNT);
  let room = rxReadI64(s, STACK_ROOM);
  if (count === room) {
    const newRoom = room > 0 ? room * 2 : 64;
    const grown = unsafe { fsh_rt_alloc(newRoom * 24) as MutPtr<i64> };
    if (!unsafe { at.isNull() }) {
      rxSafeMemcpy(
        unsafe { grown as MutPtr<u8> },
        unsafe { at as Ptr<u8> },
        count * 24,
      );
      unsafe {
        fsh_rt_free(at as MutPtr<u8>);
      }
    }
    at = grown;
    room = newRoom;
    rxWritePtr(s, STACK_AT, unsafe { at as MutPtr<u8> });
    rxWriteI64(s, STACK_ROOM, room);
  }
  const base = count * 3;
  unsafe {
    at.offset(base).write(pc);
    at.offset(base + 1).write(pos);
    at.offset(base + 2).write(slot);
  }
  rxWriteI64(s, STACK_COUNT, count + 1);
}

function rxFold(code: Ptr<i32>, hasFold: boolean, tableOff: i64, c: u32): u32 {
  if (!hasFold) return c;
  const count = unsafe { code.offset(tableOff).read() };
  let lo: i32 = 0;
  let hi: i32 = count - 1;
  while (lo <= hi) {
    const mid: i32 = (lo + hi) >> 1;
    const key = unsafe {
      code.offset(tableOff + 1 + (mid as i64) * 2).read()
    } as u32;
    if (c < key) hi = mid - 1;
    else if (c > key) lo = mid + 1;
    else
      return unsafe {
        code.offset(tableOff + 2 + (mid as i64) * 2).read()
      } as u32;
  }
  return c;
}

// Backtracking VM execution from (startPc, startPos) until RX_MATCH / RX_LOOK_END or exhaustion.
function rxRun(
  code: Ptr<i32>,
  inUnits: Ptr<u16>,
  n: i64,
  unicode: i32,
  s: MutPtr<u8>,
  slots: MutPtr<i64>,
  startPc: i64,
  startPos: i64,
): i32 {
  const floor = rxReadI64(s, STACK_COUNT);
  const flags = unsafe { code.offset(2).read() };
  const hasFold = (flags & RX_FLAG_FOLDS) !== 0;
  const tableOff = unsafe { code.offset(3).read() } as i64;
  const groups2 = (unsafe { code.offset(0).read() } as i64) * 2;

  let pc = startPc;
  let pos = startPos;

  while (true) {
    const rawOp = unsafe { code.offset(pc).read() };
    const back = (rawOp & RX_BACKWARD) !== 0;
    const op = rawOp & ~RX_BACKWARD;
    let fails = false;

    if (op === RX_MATCH || op === RX_LOOK_END) {
      return 1;
    } else if (
      op === RX_CHAR ||
      op === RX_ANY ||
      op === RX_ANY_ALL ||
      op === RX_SET
    ) {
      if (back ? pos <= 0 : pos >= n) {
        fails = true;
      } else {
        const packed = back
          ? rxBefore(inUnits, unicode, pos)
          : rxAt(inUnits, n, unicode, pos);
        const c = (packed & 0xffffffff) as u32;
        const width = (packed >> 32) as i64;
        if (rxTakes(code, pc, c)) {
          pos += back ? -width : width;
          pc += rxSize(code, pc) as i64;
        } else {
          fails = true;
        }
      }
    } else if (op === RX_JUMP) {
      pc = unsafe { code.offset(pc + 1).read() } as i64;
    } else if (op === RX_SPLIT) {
      const second = unsafe { code.offset(pc + 2).read() } as i64;
      const first = unsafe { code.offset(pc + 1).read() } as i64;
      rxPush(s, second, pos, 0);
      pc = first;
    } else if (op === RX_SAVE || op === RX_MARK) {
      const arg = unsafe { code.offset(pc + 1).read() } as i64;
      const k = op === RX_SAVE ? arg : groups2 + arg;
      const old = unsafe { slots.offset(k).read() };
      rxPush(s, -1, old, k);
      unsafe {
        slots.offset(k).write(pos);
      }
      pc += 2;
    } else if (op === RX_CHECK) {
      const arg = unsafe { code.offset(pc + 1).read() } as i64;
      if (unsafe { slots.offset(groups2 + arg).read() } === pos) {
        fails = true;
      } else {
        pc += 2;
      }
    } else if (op === RX_RESET) {
      const from = (unsafe { code.offset(pc + 1).read() } as i64) * 2;
      const to = (unsafe { code.offset(pc + 2).read() } as i64) * 2;
      for (let k = from; k < to; k++) {
        const old = unsafe { slots.offset(k).read() };
        rxPush(s, -1, old, k);
        unsafe {
          slots.offset(k).write(-1);
        }
      }
      pc += 3;
    } else if (op === RX_ASSERT) {
      if (rxAssert(code, inUnits, n, pc, pos)) {
        pc += 4;
      } else {
        fails = true;
      }
    } else if (op === RX_BACKREF) {
      const foldFlag = unsafe { code.offset(pc + 1).read() } !== 0;
      const groupCount = unsafe { code.offset(pc + 2).read() } as i64;
      let from: i64 = -1;
      let to: i64 = -1;
      for (let g: i64 = 0; g < groupCount; g++) {
        const grp = unsafe { code.offset(pc + 3 + g).read() } as i64;
        const gs = unsafe { slots.offset(grp * 2).read() };
        const ge = unsafe { slots.offset(grp * 2 + 1).read() };
        if (gs >= 0 && ge >= 0) {
          from = gs;
          to = ge;
        }
      }
      const length = from < 0 ? 0 : to - from;
      if (back ? pos - length < 0 : pos + length > n) {
        fails = true;
      } else {
        const at = back ? pos - length : pos;
        let k: i64 = 0;
        while (k < length && !fails) {
          let wa: i64 = 1;
          let wb: i64 = 1;
          let a = unsafe { inUnits.offset(from + k).read() } as u32;
          let b = unsafe { inUnits.offset(at + k).read() } as u32;
          if (foldFlag && unicode !== 0) {
            const pa = rxAt(inUnits, n, unicode, from + k);
            a = (pa & 0xffffffff) as u32;
            wa = (pa >> 32) as i64;
            const pb = rxAt(inUnits, n, unicode, at + k);
            b = (pb & 0xffffffff) as u32;
            wb = (pb >> 32) as i64;
          }
          if (
            wa !== wb ||
            (a !== b &&
              !(
                foldFlag &&
                rxFold(code, hasFold, tableOff, a) ===
                  rxFold(code, hasFold, tableOff, b)
              ))
          ) {
            fails = true;
          }
          k += wa;
        }
        if (!fails) {
          pos = back ? pos - length : pos + length;
          pc += rxSize(code, pc) as i64;
        }
      }
    } else if (op === RX_LOOK) {
      const negated = unsafe { code.offset(pc + 1).read() } !== 0;
      const afterPc = unsafe { code.offset(pc + 2).read() } as i64;
      const mark = rxReadI64(s, STACK_COUNT);
      let ok = rxRun(code, inUnits, n, unicode, s, slots, pc + 3, pos);
      const at = unsafe { rxReadPtr(s, STACK_AT) as MutPtr<i64> };
      let count = rxReadI64(s, STACK_COUNT);
      if (negated) {
        while (count > mark) {
          count--;
          const base = count * 3;
          const fPc = unsafe { at.offset(base).read() };
          if (fPc === -1) {
            const fPos = unsafe { at.offset(base + 1).read() };
            const fSlot = unsafe { at.offset(base + 2).read() };
            unsafe {
              slots.offset(fSlot).write(fPos);
            }
          }
        }
        rxWriteI64(s, STACK_COUNT, count);
        ok = ok !== 0 ? 0 : 1;
      } else if (ok !== 0) {
        let kept = mark;
        for (let k = mark; k < count; k++) {
          const base = k * 3;
          const fPc = unsafe { at.offset(base).read() };
          if (fPc === -1) {
            const dst = kept * 3;
            unsafe {
              at.offset(dst).write(fPc);
              at.offset(dst + 1).write(at.offset(base + 1).read());
              at.offset(dst + 2).write(at.offset(base + 2).read());
            }
            kept++;
          }
        }
        rxWriteI64(s, STACK_COUNT, kept);
      }
      if (ok !== 0) {
        pc = afterPc;
      } else {
        fails = true;
      }
    }

    if (!fails) continue;

    while (true) {
      let count = rxReadI64(s, STACK_COUNT);
      if (count === floor) return 0;
      count--;
      rxWriteI64(s, STACK_COUNT, count);
      const at = unsafe { rxReadPtr(s, STACK_AT) as MutPtr<i64> };
      const base = count * 3;
      const fPc = unsafe { at.offset(base).read() };
      const fPos = unsafe { at.offset(base + 1).read() };
      const fSlot = unsafe { at.offset(base + 2).read() };
      if (fPc === -1) {
        unsafe {
          slots.offset(fSlot).write(fPos);
        }
      } else {
        pc = fPc;
        pos = fPos;
        break;
      }
    }
  }
}

function rxBacktrack(
  code: Ptr<i32>,
  inUnits: Ptr<u16>,
  n: i64,
  unicode: i32,
  totalSlots: i32,
  from: i64,
  anchored: i32,
  out: MutPtr<i64>,
): i32 {
  const totalSlots64 = totalSlots as i64;
  const slots = unsafe { fsh_rt_alloc(totalSlots64 * 8) as MutPtr<i64> };
  let stackBuf: FixedArray<i64, 3> = [0, 0, 0];
  const stackPtr = unsafe { mutPtrOf(stackBuf[0]) as MutPtr<u8> };
  rxWritePtr(stackPtr, STACK_AT, unsafe { nullPtr<u8>() });
  rxWriteI64(stackPtr, STACK_COUNT, 0);
  rxWriteI64(stackPtr, STACK_ROOM, 0);

  let matched: i32 = 0;
  const sticky = anchored !== 0;
  let start = from;
  while (start <= n && matched === 0) {
    for (let k: i64 = 0; k < totalSlots64; k++) {
      unsafe {
        slots.offset(k).write(-1);
      }
    }
    matched = rxRun(
      code,
      inUnits,
      n,
      unicode,
      stackPtr,
      slots,
      RX_HEADER as i64,
      start,
    );
    rxWriteI64(stackPtr, STACK_COUNT, 0);
    if (sticky || start >= n) break;
    const packed = rxAt(inUnits, n, unicode, start);
    const width = (packed >> 32) as i64;
    start += width;
  }
  if (matched !== 0) {
    const groupsBytes = (unsafe { code.offset(0).read() } as i64) * 2 * 8;
    rxSafeMemcpy(
      unsafe { out as MutPtr<u8> },
      unsafe { slots as Ptr<u8> },
      groupsBytes,
    );
  }
  const finalAt = rxReadPtr(stackPtr, STACK_AT);
  if (!unsafe { finalAt.isNull() }) {
    unsafe {
      fsh_rt_free(finalAt);
    }
  }
  unsafe {
    fsh_rt_free(slots as MutPtr<u8>);
  }
  return matched;
}

// Decodes a fsh_str* (WTF-8 bytes) into a newly allocated UTF-16 code unit buffer.
function rxUnitsOf(s: MutPtr<u8>, countOut: MutPtr<i64>): MutPtr<u16> {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const opened = rxOpenStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const p = opened.ptr;
  const n = opened.length;
  const out = unsafe { fsh_rt_alloc((n + 1) * 2) as MutPtr<u16> };
  let k: i64 = 0;
  let i: i64 = 0;
  while (i < n) {
    let c = unsafe { p.offset(i).read() } as u32;
    let w: i64 = 1;
    if (c < 0x80) {
      w = 1;
    } else if (c < 0xe0) {
      w = 2;
      const b1 = unsafe { p.offset(i + 1).read() } as u32;
      c = ((c & 0x1f) << 6) | (b1 & 0x3f);
    } else if (c < 0xf0) {
      w = 3;
      const b1 = unsafe { p.offset(i + 1).read() } as u32;
      const b2 = unsafe { p.offset(i + 2).read() } as u32;
      c = ((c & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f);
    } else {
      w = 4;
      const b1 = unsafe { p.offset(i + 1).read() } as u32;
      const b2 = unsafe { p.offset(i + 2).read() } as u32;
      const b3 = unsafe { p.offset(i + 3).read() } as u32;
      c =
        ((c & 0x07) << 18) |
        ((b1 & 0x3f) << 12) |
        ((b2 & 0x3f) << 6) |
        (b3 & 0x3f);
    }
    i += w;
    if (c >= 0x10000) {
      const adj = c - 0x10000;
      unsafe {
        out.offset(k).write((0xd800 + (adj >> 10)) as u16);
        out.offset(k + 1).write((0xdc00 + (adj & 0x3ff)) as u16);
      }
      k += 2;
    } else {
      unsafe {
        out.offset(k).write(c as u16);
      }
      k++;
    }
  }
  unsafe {
    countOut.write(k);
  }
  return out;
}

function rxFind(
  code: Ptr<i32>,
  inUnits: Ptr<u16>,
  n: i64,
  unicode: i32,
  totalSlots: i32,
  scratchSlot: MutPtr<MutPtr<u8>>,
  from: i64,
  anchored: i32,
  out: MutPtr<i64>,
): i32 {
  const flags = unsafe { code.offset(2).read() };
  if ((flags & RX_FLAG_BACKTRACKS) !== 0) {
    return rxBacktrack(
      code,
      inUnits,
      n,
      unicode,
      totalSlots,
      from,
      anchored,
      out,
    );
  }
  return rxPike(
    code,
    inUnits,
    n,
    unicode,
    totalSlots,
    scratchSlot,
    from,
    anchored,
    out,
  );
}

function rxAdvance(inUnits: Ptr<u16>, n: i64, unicode: i32, i: i64): i64 {
  if (i >= n) return i + 1;
  const packed = rxAt(inUnits, n, unicode, i);
  const width = (packed >> 32) as i64;
  return i + width;
}

// --- Public runtime operations matching src/runtime/regex.c ---

export function regexMatchAt(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  from: i64,
  out: MutPtr<i64>,
): i32 {
  let n: i64 = 0;
  const inUnits = rxUnitsOf(s, unsafe { mutPtrOf(n) });
  const flags = unsafe { code.offset(2).read() };
  const unicode = flags & RX_FLAG_UNICODE;
  const totalSlots =
    unsafe { code.offset(0).read() } * 2 + unsafe { code.offset(1).read() };
  let scratch: MutPtr<u8> = unsafe { nullPtr<u8>() };
  const start = from < 0 ? 0 : from;
  let matched: i32 = 0;
  if (start <= n) {
    matched = rxFind(
      code,
      unsafe { inUnits as Ptr<u16> },
      n,
      unicode,
      totalSlots,
      unsafe { mutPtrOf(scratch) },
      start,
      flags & RX_FLAG_STICKY,
      out,
    );
  }
  rxFreeScratch(scratch);
  unsafe {
    fsh_rt_free(inUnits as MutPtr<u8>);
  }
  return matched;
}

export function regexMatch(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  out: MutPtr<i64>,
): i32 {
  return regexMatchAt(code, s, 0, out);
}

export function regexTestAt(code: Ptr<i32>, s: MutPtr<u8>, from: i64): i32 {
  const groups = unsafe { code.offset(0).read() } as i64;
  const out = unsafe { fsh_rt_alloc(groups * 2 * 8) as MutPtr<i64> };
  const matched = regexMatchAt(code, s, from, out);
  unsafe {
    fsh_rt_free(out as MutPtr<u8>);
  }
  return matched;
}

export function regexTest(code: Ptr<i32>, s: MutPtr<u8>): i32 {
  return regexTestAt(code, s, 0);
}

export function regexIter(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  global: i32,
): MutPtr<u8> {
  let n: i64 = 0;
  const inUnits = rxUnitsOf(s, unsafe { mutPtrOf(n) });
  const flags = unsafe { code.offset(2).read() };
  const groups = unsafe { code.offset(0).read() };
  const regs = unsafe { code.offset(1).read() };
  const out = unsafe { fsh_rt_alloc((groups as i64) * 2 * 8) };
  const it = unsafe { fsh_rt_alloc(ITER_BYTES) };
  const isGlobal: i64 =
    global < 0 ? ((flags & RX_FLAG_GLOBAL) !== 0 ? 1 : 0) : (global as i64);
  rxWritePtr(it, ITER_CODE, unsafe { code as MutPtr<u8> });
  rxWritePtr(it, ITER_IN_UNITS, unsafe { inUnits as MutPtr<u8> });
  rxWriteI64(it, ITER_N, n);
  rxWriteI64(it, ITER_UNICODE, (flags & RX_FLAG_UNICODE) as i64);
  rxWriteI64(it, ITER_SLOTS, (groups * 2 + regs) as i64);
  rxWritePtr(it, ITER_SCRATCH, unsafe { nullPtr<u8>() });
  rxWritePtr(it, ITER_STR, s);
  rxWritePtr(it, ITER_OUT, out);
  rxWriteI64(it, ITER_AT, 0);
  rxWriteI64(it, ITER_LAST, 0);
  rxWriteI64(it, ITER_GLOBAL, isGlobal);
  rxWriteI64(it, ITER_DONE, 0);
  rxWritePtr(it, ITER_BUILT, unsafe { nullPtr<u8>() });
  rxWriteI64(it, ITER_LENGTH, 0);
  rxWriteI64(it, ITER_ROOM, 0);
  return it;
}

export function regexNext(it: MutPtr<u8>): i32 {
  const done = rxReadI64(it, ITER_DONE);
  const at = rxReadI64(it, ITER_AT);
  const n = rxReadI64(it, ITER_N);
  if (done !== 0 || at > n) {
    rxWriteI64(it, ITER_DONE, 1);
    return 0;
  }
  const code = unsafe { rxReadPtr(it, ITER_CODE) as Ptr<i32> };
  const inUnits = unsafe { rxReadPtr(it, ITER_IN_UNITS) as Ptr<u16> };
  const unicode = rxReadI64(it, ITER_UNICODE) as i32;
  const totalSlots = rxReadI64(it, ITER_SLOTS) as i32;
  const out = unsafe { rxReadPtr(it, ITER_OUT) as MutPtr<i64> };
  const flags = unsafe { code.offset(2).read() };
  let scratch = rxReadPtr(it, ITER_SCRATCH);
  const found = rxFind(
    code,
    inUnits,
    n,
    unicode,
    totalSlots,
    unsafe { mutPtrOf(scratch) },
    at,
    flags & RX_FLAG_STICKY,
    out,
  );
  rxWritePtr(it, ITER_SCRATCH, scratch);
  if (found === 0) {
    rxWriteI64(it, ITER_DONE, 1);
    return 0;
  }
  const s0 = unsafe { out.offset(0).read() };
  const s1 = unsafe { out.offset(1).read() };
  const nextAt = s1 === s0 ? rxAdvance(inUnits, n, unicode, s1) : s1;
  rxWriteI64(it, ITER_AT, nextAt);
  if (rxReadI64(it, ITER_GLOBAL) === 0) {
    rxWriteI64(it, ITER_DONE, 1);
  }
  return 1;
}

export function regexSlots(it: MutPtr<u8>): MutPtr<i64> {
  return unsafe { rxReadPtr(it, ITER_OUT) as MutPtr<i64> };
}

export function regexCapture(it: MutPtr<u8>, group: i64): MutPtr<u8> {
  const out = unsafe { rxReadPtr(it, ITER_OUT) as MutPtr<i64> };
  const from = unsafe { out.offset(group * 2).read() };
  const to = unsafe { out.offset(group * 2 + 1).read() };
  if (from < 0) return unsafe { nullPtr<u8>() };
  const s = rxReadPtr(it, ITER_STR);
  return unsafe { fsh_rt_str_slice(s, from, to, 1) };
}

function rxIterAppend(it: MutPtr<u8>, bytes: Ptr<u8>, n: i64): void {
  if (n <= 0) return;
  let built = rxReadPtr(it, ITER_BUILT);
  const length = rxReadI64(it, ITER_LENGTH);
  const room = rxReadI64(it, ITER_ROOM);
  if (length + n > room) {
    const newRoom = (length + n) * 2 + 16;
    const grown = unsafe { fsh_rt_alloc(newRoom) };
    if (!unsafe { built.isNull() }) {
      rxSafeMemcpy(grown, unsafe { built as Ptr<u8> }, length);
      unsafe {
        fsh_rt_free(built);
      }
    }
    built = grown;
    rxWritePtr(it, ITER_BUILT, built);
    rxWriteI64(it, ITER_ROOM, newRoom);
  }
  rxSafeMemcpy(unsafe { built.offset(length) }, bytes, n);
  rxWriteI64(it, ITER_LENGTH, length + n);
}

function rxIterAppendByte(it: MutPtr<u8>, b: u8): void {
  const byte = b;
  rxIterAppend(it, unsafe { ptrOf(byte) }, 1);
}

function rxIterAppendStr(it: MutPtr<u8>, s: MutPtr<u8>): void {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const opened = rxOpenStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  if (opened.length > 0) {
    rxIterAppend(it, opened.ptr, opened.length);
  }
}

function rxIterAppendUnits(it: MutPtr<u8>, from: i64, to: i64): void {
  if (from >= to) return;
  const s = rxReadPtr(it, ITER_STR);
  const part = unsafe { fsh_rt_str_slice(s, from, to, 1) };
  rxIterAppendStr(it, part);
  unsafe {
    fsh_rt_str_release(part);
  }
}

export function regexPut(it: MutPtr<u8>, replacement: MutPtr<u8>): void {
  const out = unsafe { rxReadPtr(it, ITER_OUT) as MutPtr<i64> };
  const s0 = unsafe { out.offset(0).read() };
  const s1 = unsafe { out.offset(1).read() };
  const last = rxReadI64(it, ITER_LAST);
  rxIterAppendUnits(it, last, s0);
  rxIterAppendStr(it, replacement);
  rxWriteI64(it, ITER_LAST, s1);
}

function rxNamedGroup(
  code: Ptr<i32>,
  out: MutPtr<i64>,
  name: Ptr<u8>,
  n: i64,
): i64 {
  const flags = unsafe { code.offset(2).read() };
  if ((flags & RX_FLAG_NAMED) === 0) return -1;
  let off = unsafe { code.offset(3).read() } as i64;
  if ((flags & RX_FLAG_FOLDS) !== 0) {
    const foldCount = unsafe { code.offset(off).read() } as i64;
    off += 1 + foldCount * 2;
  }
  const count = unsafe { code.offset(off).read() } as i64;
  off++;
  let found: i64 = -1;
  for (let k: i64 = 0; k < count; k++) {
    const group = unsafe { code.offset(off).read() } as i64;
    const length = unsafe { code.offset(off + 1).read() } as i64;
    off += 2;
    let same = length === n;
    if (same) {
      for (let j: i64 = 0; j < length; j++) {
        const expected = unsafe { code.offset(off + j).read() };
        const actual = unsafe { name.offset(j).read() } as i32;
        if (expected !== actual) {
          same = false;
          break;
        }
      }
    }
    off += length;
    if (same && (found < 0 || unsafe { out.offset(group * 2).read() } >= 0)) {
      found = group;
    }
  }
  return found;
}

export function regexPutPattern(it: MutPtr<u8>, pattern: MutPtr<u8>): void {
  const code = unsafe { rxReadPtr(it, ITER_CODE) as Ptr<i32> };
  const out = unsafe { rxReadPtr(it, ITER_OUT) as MutPtr<i64> };
  const s0 = unsafe { out.offset(0).read() };
  const s1 = unsafe { out.offset(1).read() };
  const last = rxReadI64(it, ITER_LAST);
  const strN = rxReadI64(it, ITER_N);
  rxIterAppendUnits(it, last, s0);

  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const opened = rxOpenStr(
    unsafe { pattern as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const p = opened.ptr;
  const n = opened.length;
  const groups = (unsafe { code.offset(0).read() } as i64) - 1;
  const flags = unsafe { code.offset(2).read() };

  let i: i64 = 0;
  while (i < n) {
    const ch = unsafe { p.offset(i).read() };
    if (ch !== 36 || i + 1 >= n) {
      rxIterAppendByte(it, ch);
      i++;
      continue;
    }
    const c = unsafe { p.offset(i + 1).read() };
    if (c === 36) {
      rxIterAppendByte(it, 36);
      i += 2;
    } else if (c === 38) {
      rxIterAppendUnits(it, s0, s1);
      i += 2;
    } else if (c === 96) {
      rxIterAppendUnits(it, 0, s0);
      i += 2;
    } else if (c === 39) {
      rxIterAppendUnits(it, s1, strN);
      i += 2;
    } else if (c >= 48 && c <= 57) {
      const one = (c - 48) as i64;
      let two: i64 = -1;
      if (i + 2 < n) {
        const c2 = unsafe { p.offset(i + 2).read() };
        if (c2 >= 48 && c2 <= 57) {
          two = one * 10 + ((c2 - 48) as i64);
        }
      }
      const g =
        two >= 1 && two <= groups ? two : one >= 1 && one <= groups ? one : -1;
      if (g < 0) {
        rxIterAppendByte(it, 36);
        i++;
        continue;
      }
      const gs = unsafe { out.offset(g * 2).read() };
      const ge = unsafe { out.offset(g * 2 + 1).read() };
      if (gs >= 0) rxIterAppendUnits(it, gs, ge);
      i += g === two ? 3 : 2;
    } else if (c === 60 && (flags & RX_FLAG_NAMED) !== 0) {
      let close = i + 2;
      while (close < n && unsafe { p.offset(close).read() } !== 62) {
        close++;
      }
      if (close >= n) {
        rxIterAppendByte(it, 36);
        i++;
        continue;
      }
      const g = rxNamedGroup(
        code,
        out,
        unsafe { p.offset(i + 2) },
        close - i - 2,
      );
      if (g >= 0) {
        const gs = unsafe { out.offset(g * 2).read() };
        const ge = unsafe { out.offset(g * 2 + 1).read() };
        if (gs >= 0) rxIterAppendUnits(it, gs, ge);
      }
      i = close + 1;
    } else {
      rxIterAppendByte(it, 36);
      i++;
    }
  }

  rxWriteI64(it, ITER_LAST, s1);
}

export function regexFinish(it: MutPtr<u8>): MutPtr<u8> {
  const last = rxReadI64(it, ITER_LAST);
  const n = rxReadI64(it, ITER_N);
  rxIterAppendUnits(it, last, n);
  const built = rxReadPtr(it, ITER_BUILT);
  const length = rxReadI64(it, ITER_LENGTH);
  const made = rxStrOf(unsafe { built as Ptr<u8> }, length);
  if (!unsafe { built.isNull() }) {
    unsafe {
      fsh_rt_free(built);
    }
  }
  unsafe {
    fsh_rt_free(rxReadPtr(it, ITER_OUT));
  }
  rxFreeScratch(rxReadPtr(it, ITER_SCRATCH));
  unsafe {
    fsh_rt_free(rxReadPtr(it, ITER_IN_UNITS));
    fsh_rt_free(it);
  }
  return made;
}

export function regexClose(it: MutPtr<u8>): void {
  const built = rxReadPtr(it, ITER_BUILT);
  if (!unsafe { built.isNull() }) {
    unsafe {
      fsh_rt_free(built);
    }
  }
  unsafe {
    fsh_rt_free(rxReadPtr(it, ITER_OUT));
  }
  rxFreeScratch(rxReadPtr(it, ITER_SCRATCH));
  unsafe {
    fsh_rt_free(rxReadPtr(it, ITER_IN_UNITS));
    fsh_rt_free(it);
  }
}

export function regexSearch(code: Ptr<i32>, s: MutPtr<u8>): i64 {
  const groups = unsafe { code.offset(0).read() } as i64;
  const out = unsafe { fsh_rt_alloc(groups * 2 * 8) as MutPtr<i64> };
  const matched = regexMatch(code, s, out);
  const at = matched !== 0 ? unsafe { out.offset(0).read() } : -1;
  unsafe {
    fsh_rt_free(out as MutPtr<u8>);
  }
  return at;
}

function rxListPush(
  out: MutPtr<u8>,
  part: MutPtr<u8>,
  tagged: i32,
  nullTag: i32,
  stringTag: i32,
): void {
  const offLen = rxArrOffLength();
  const offCap = rxArrOffCapacity();
  let data = rxReadPtr(out, 0);
  const length = rxReadI64(out, offLen);
  const capacity = rxReadI64(out, offCap);
  const elemSize: i64 = tagged !== 0 ? 16 : 8;
  if (length === capacity) {
    const room = capacity * 2 + 4;
    const grown = unsafe { fsh_rt_array_alloc(room * elemSize) };
    if (length > 0) {
      rxSafeMemcpy(grown, unsafe { data as Ptr<u8> }, length * elemSize);
    }
    if (!unsafe { data.isNull() }) {
      unsafe {
        fsh_rt_free(data);
      }
    }
    data = grown;
    rxWritePtr(out, 0, data);
    rxWriteI64(out, offCap, room);
  }
  const slot = unsafe { data.offset(length * elemSize) };
  if (tagged !== 0) {
    const isNull = unsafe { part.isNull() };
    unsafe {
      (slot as MutPtr<i32>).write(isNull ? nullTag : stringTag);
      (slot.offset(8) as MutPtr<MutPtr<u8>>).write(part);
    }
  } else {
    unsafe {
      (slot as MutPtr<MutPtr<u8>>).write(part);
    }
  }
  rxWriteI64(out, offLen, length + 1);
}

export function regexSplit(
  out: MutPtr<u8>,
  code: Ptr<i32>,
  s: MutPtr<u8>,
  limit: i64,
  tagged: i32,
  nullTag: i32,
  stringTag: i32,
): void {
  const offLen = rxArrOffLength();
  const offCap = rxArrOffCapacity();
  rxWritePtr(out, 0, unsafe { nullPtr<u8>() });
  rxWriteI64(out, offLen, 0);
  rxWriteI64(out, offCap, 0);

  let n: i64 = 0;
  const inUnits = rxUnitsOf(s, unsafe { mutPtrOf(n) });
  const flags = unsafe { code.offset(2).read() };
  const unicode = flags & RX_FLAG_UNICODE;
  const groups = unsafe { code.offset(0).read() };
  const totalSlots = groups * 2 + unsafe { code.offset(1).read() };
  let scratch: MutPtr<u8> = unsafe { nullPtr<u8>() };
  const slots = unsafe { fsh_rt_alloc((groups as i64) * 2 * 8) as MutPtr<i64> };
  const lim: u64 = (limit as u64) & 0xffffffff;

  if (lim > 0) {
    if (n === 0) {
      const matched = rxFind(
        code,
        unsafe { inUnits as Ptr<u16> },
        n,
        unicode,
        totalSlots,
        unsafe { mutPtrOf(scratch) },
        0,
        1,
        slots,
      );
      if (matched === 0) {
        const empty = unsafe { fsh_rt_str_slice(s, 0, 0, 1) };
        rxListPush(out, empty, tagged, nullTag, stringTag);
      }
    } else {
      let p: i64 = 0;
      let q: i64 = 0;
      let hitLimit = false;
      while (q < n) {
        const matched = rxFind(
          code,
          unsafe { inUnits as Ptr<u16> },
          n,
          unicode,
          totalSlots,
          unsafe { mutPtrOf(scratch) },
          q,
          0,
          slots,
        );
        if (matched === 0) break;
        const s0 = unsafe { slots.offset(0).read() };
        const s1 = unsafe { slots.offset(1).read() };
        if (s0 >= n) break;
        q = s0;
        const e = s1 < n ? s1 : n;
        if (e === p) {
          q = rxAdvance(unsafe { inUnits as Ptr<u16> }, n, unicode, q);
          continue;
        }
        const piece = unsafe { fsh_rt_str_slice(s, p, q, 1) };
        rxListPush(out, piece, tagged, nullTag, stringTag);
        if ((rxReadI64(out, offLen) as u64) === lim) {
          hitLimit = true;
          break;
        }
        for (let g: i32 = 1; g < groups; g++) {
          const gs = unsafe { slots.offset((g as i64) * 2).read() };
          const ge = unsafe { slots.offset((g as i64) * 2 + 1).read() };
          const cap =
            gs < 0
              ? unsafe { nullPtr<u8>() }
              : unsafe { fsh_rt_str_slice(s, gs, ge, 1) };
          rxListPush(out, cap, tagged, nullTag, stringTag);
          if ((rxReadI64(out, offLen) as u64) === lim) {
            hitLimit = true;
            break;
          }
        }
        if (hitLimit) break;
        p = e;
        q = e;
      }
      if (!hitLimit) {
        const tail = unsafe { fsh_rt_str_slice(s, p, n, 1) };
        rxListPush(out, tail, tagged, nullTag, stringTag);
      }
    }
  }

  unsafe {
    fsh_rt_free(slots as MutPtr<u8>);
  }
  rxFreeScratch(scratch);
  unsafe {
    fsh_rt_free(inUnits as MutPtr<u8>);
  }
}

export function regexMatchAll(
  out: MutPtr<u8>,
  code: Ptr<i32>,
  s: MutPtr<u8>,
): i32 {
  const offLen = rxArrOffLength();
  const offCap = rxArrOffCapacity();
  rxWritePtr(out, 0, unsafe { nullPtr<u8>() });
  rxWriteI64(out, offLen, 0);
  rxWriteI64(out, offCap, 0);
  const it = regexIter(code, s, 1);
  while (regexNext(it) !== 0) {
    rxListPush(out, regexCapture(it, 0), 0, 0, 0);
  }
  regexClose(it);
  return rxReadI64(out, offLen) > 0 ? 1 : 0;
}

const RX_OBJ_COUNT: i64 = 0;
const RX_OBJ_SOURCE: i64 = 8;
const RX_OBJ_FLAGS: i64 = 16;
const RX_OBJ_HEADER_SIZE: i64 = 24;
const RX_OBJ_MAX_WORDS: i64 = (9223372036854775807 - RX_OBJ_HEADER_SIZE) / 4;

// Synchronizes runtime RegExp reference-count updates across threads.
const RX_RC_LOCK: Lock<i32> = new Lock<i32>(0);

export function regexNew(
  source: MutPtr<u8>,
  flags: MutPtr<u8>,
  code: Ptr<i32>,
  length: i64,
): MutPtr<u8> {
  if (length < 4 || length > RX_OBJ_MAX_WORDS) {
    panic("invalid regex program length");
  }
  const rx = unsafe { fsh_rt_alloc(RX_OBJ_HEADER_SIZE + length * 4) };
  rxWriteI64(rx, RX_OBJ_COUNT, 1);
  rxWritePtr(rx, RX_OBJ_SOURCE, source);
  rxWritePtr(rx, RX_OBJ_FLAGS, flags);
  rxSafeMemcpy(
    unsafe { rx.offset(RX_OBJ_HEADER_SIZE) },
    unsafe { code as Ptr<u8> },
    length * 4,
  );
  return rx;
}

export function regexRetain(rx: MutPtr<u8>): void {
  if (unsafe { rx.isNull() }) return;
  RX_RC_LOCK.update((_) => {
    const count = rxReadI64(rx, RX_OBJ_COUNT);
    if (count >= 0) {
      rxWriteI64(rx, RX_OBJ_COUNT, count + 1);
    }
  });
}

export function regexRelease(rx: MutPtr<u8>): void {
  if (unsafe { rx.isNull() }) return;
  const shouldFree = RX_RC_LOCK.update((_) => {
    const count = rxReadI64(rx, RX_OBJ_COUNT);
    if (count < 0) return false;
    const next = count - 1;
    rxWriteI64(rx, RX_OBJ_COUNT, next);
    return next === 0;
  });
  if (shouldFree) {
    const src = rxReadPtr(rx, RX_OBJ_SOURCE);
    const flg = rxReadPtr(rx, RX_OBJ_FLAGS);
    unsafe {
      fsh_rt_str_release(src);
      fsh_rt_str_release(flg);
      fsh_rt_free(rx);
    }
  }
}

export function regexCaptures(
  out: MutPtr<u8>,
  s: MutPtr<u8>,
  slots: Ptr<i64>,
  groups: i32,
  tagged: i32,
  nullTag: i32,
  stringTag: i32,
): void {
  const offLen = rxArrOffLength();
  const offCap = rxArrOffCapacity();
  rxWritePtr(out, 0, unsafe { nullPtr<u8>() });
  rxWriteI64(out, offLen, 0);
  rxWriteI64(out, offCap, 0);
  for (let g: i32 = 1; g < groups; g++) {
    const gs = unsafe { slots.offset((g as i64) * 2).read() };
    const ge = unsafe { slots.offset((g as i64) * 2 + 1).read() };
    const cap =
      gs < 0
        ? unsafe { nullPtr<u8>() }
        : unsafe { fsh_rt_str_slice(s, gs, ge, 1) };
    rxListPush(out, cap, tagged, nullTag, stringTag);
  }
}

export function regexMatchAny(
  out: MutPtr<u8>,
  code: Ptr<i32>,
  s: MutPtr<u8>,
  tagged: i32,
  nullTag: i32,
  stringTag: i32,
): i32 {
  const offLen = rxArrOffLength();
  const offCap = rxArrOffCapacity();
  rxWritePtr(out, 0, unsafe { nullPtr<u8>() });
  rxWriteI64(out, offLen, 0);
  rxWriteI64(out, offCap, 0);
  const flags = unsafe { code.offset(2).read() };
  if ((flags & RX_FLAG_GLOBAL) !== 0) {
    const it = regexIter(code, s, 1);
    while (regexNext(it) !== 0) {
      rxListPush(out, regexCapture(it, 0), tagged, nullTag, stringTag);
    }
    regexClose(it);
    return rxReadI64(out, offLen) > 0 ? 1 : 0;
  }
  const groups = unsafe { code.offset(0).read() };
  const slots = unsafe { fsh_rt_alloc((groups as i64) * 16) as MutPtr<i64> };
  const matched = regexMatch(code, s, slots);
  if (matched !== 0) {
    for (let g: i32 = 0; g < groups; g++) {
      const gs = unsafe { slots.offset((g as i64) * 2).read() };
      const ge = unsafe { slots.offset((g as i64) * 2 + 1).read() };
      const cap =
        gs < 0
          ? unsafe { nullPtr<u8>() }
          : unsafe { fsh_rt_str_slice(s, gs, ge, 1) };
      rxListPush(out, cap, tagged, nullTag, stringTag);
    }
  }
  unsafe {
    fsh_rt_free(slots as MutPtr<u8>);
  }
  return matched;
}
