// Thread-local statics: each OS thread gets its own independent copy of a
// `@threadLocal let` global, initialized from its compile-time constant.

// case: thread_local_isolation
// expect: main 10
// expect: workerA 100
// expect: workerB 200
// expect: mainAfter 10
@threadLocal
let slot: i64 = 10;

async function main(): Promise<void> {
  const ready = shared({
    aSet: new Atomic(0),
    bSet: new Atomic(0),
    check: new Atomic(0),
  });
  console.log("main", unsafe { slot });

  const r1 = ready.clone();
  const t1 = spawnBlocking(() => {
    unsafe {
      slot = 100;
    }
    r1.aSet.store(1);
    while (r1.bSet.load() === 0) {}
    const seen = unsafe { slot };
    r1.check.fetchAdd(1);
    return seen;
  });

  const r2 = ready.clone();
  const t2 = spawnBlocking(() => {
    unsafe {
      slot = 200;
    }
    r2.bSet.store(1);
    while (r2.aSet.load() === 0) {}
    const seen = unsafe { slot };
    r2.check.fetchAdd(1);
    return seen;
  });

  const a = await t1;
  const b = await t2;
  console.log("workerA", a);
  console.log("workerB", b);
  console.log("mainAfter", unsafe { slot });
}

// case: thread_local_ptr_and_fixed_array
// expect: 0 99 42
@threadLocal
let ptrSlot: MutPtr<u8> = nullPtr<u8>();

@threadLocal
let buf: FixedArray<u8, 4> = FixedArray.filled(0);

@threadLocal
let count: i64 = 42;

function main(): void {
  unsafe {
    const initialNull = ptrSlot === nullPtr<u8>() ? 0 : 1;
    buf[2] = 99 as u8;
    ptrSlot = mutPtrOf(buf[2]);
    const readBack = ptrSlot.read();
    console.log(initialNull, readBack, count);
  }
}
