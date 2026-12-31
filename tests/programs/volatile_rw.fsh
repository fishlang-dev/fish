// case: volatile_rw_basic
// mode: release
function main() {
  let x: u32 = 7;
  const mp = mutPtrOf(x);
  const rp = ptrOf(x);
  unsafe {
    volatileWrite(mp, volatileRead(rp) + 35);
    volatileWrite<u32>(mp, volatileRead<u32>(mp) + 8);
  }
  console.log(x, unsafe { volatileRead(rp) });

  let flag = false;
  const fp = mutPtrOf(flag);
  unsafe {
    volatileWrite(fp, true);
  }
  console.log(flag, unsafe { volatileRead(fp) });

  let target: i64 = 99;
  let slot: Ptr<i64> = unsafe { nullPtr<i64>() };
  const sp = mutPtrOf(slot);
  unsafe {
    volatileWrite(sp, ptrOf(target));
    const got = volatileRead(sp);
    console.log(volatileRead(got));
  }
}
// expect: 50 50
// expect: true true
// expect: 99
// case: volatile_rw_ir
// mode: llvm
function main() {
  let x: u32 = 1;
  const p = mutPtrOf(x);
  unsafe {
    volatileWrite(p, 2);
    volatileWrite(p, 3);
    const a = volatileRead(p);
    const b = volatileRead(p);
    console.log(a, b);
  }
}
// ir: store volatile i32 2, ptr
// ir: store volatile i32 3, ptr
// ir: load volatile i32, ptr
// case: volatile_read_outside_unsafe
function main() {
  let x: i64 = 1;
  const p = ptrOf(x);
  console.log(volatileRead(p));
}
// error: unsafe
// case: volatile_write_outside_unsafe
function main() {
  let x: i64 = 1;
  const p = mutPtrOf(x);
  volatileWrite(p, 2);
}
// error: unsafe
// case: volatile_write_through_ptr
function main() {
  let x: i64 = 1;
  const p = ptrOf(x);
  unsafe {
    volatileWrite(p, 2);
  }
}
// error: 'volatileWrite' needs a 'MutPtr'; a 'Ptr' only reads what it points at
// case: volatile_non_pointer
function main() {
  let x: i64 = 1;
  unsafe {
    console.log(volatileRead(x));
  }
}
// error: needs a raw pointer
// case: volatile_non_plain
function main() {
  let s = "hi";
  const p = ptrOf(s);
  unsafe {
    const _v = volatileRead(p);
  }
}
// error: raw
