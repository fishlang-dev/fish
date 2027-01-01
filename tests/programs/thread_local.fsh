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
    r1.check.add(1);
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
    r2.check.add(1);
    return seen;
  });

  const a = await t1;
  const b = await t2;
  console.log("workerA", a);
  console.log("workerB", b);
  console.log("mainAfter", unsafe { slot });
}

// case: thread_local_fixed_array_and_struct
// expect: 10 99 42
type Pair = { a: i64; b: i64 };

@threadLocal
let pair: Pair = { a: 10, b: 20 };

@threadLocal
let buf: FixedArray<u8, 4> = FixedArray.filled(0);

@threadLocal
let count: i64 = 42;

function main(): void {
  unsafe {
    buf[2] = 99 as u8;
    const cell = buf[2];
    console.log(pair.a, cell, count);
  }
}
